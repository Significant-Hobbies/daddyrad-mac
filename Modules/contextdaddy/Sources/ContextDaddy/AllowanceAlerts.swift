import ContextCore
import Foundation
import Observation
@preconcurrency import UserNotifications

@MainActor
@Observable
final class AllowanceAlerts {
    static let lowThreshold = 20.0
    private static let recoveryThreshold = 25.0
    private static let enabledKey = "contextDaddyAllowanceAlertsEnabled"
    private static let windowStateKey = "contextDaddyAllowanceAlertWindows"
    nonisolated static let notificationPrefix = "contextdaddy.allowance."

    struct Alert {
        let id: String
        let title: String
        let body: String
    }

    private enum Level: Int, Codable {
        case low, exhausted
    }

    private struct WindowState: Codable {
        let level: Level
        let reset: Int64?
    }

    private(set) var enabled: Bool
    private(set) var authorization: UNAuthorizationStatus?
    var canNotify: Bool { authorization == .authorized || authorization == .provisional }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var windows: [String: WindowState]
    @ObservationIgnored private let readAuthorization: () async -> UNAuthorizationStatus?
    @ObservationIgnored private let requestAuthorization: () async -> Void
    @ObservationIgnored private let deliver: (Alert) async throws -> Void

    init(defaults: UserDefaults = .standard,
         readAuthorization: (() async -> UNAuthorizationStatus?)? = nil,
         requestAuthorization: (() async -> Void)? = nil,
         deliver: ((Alert) async throws -> Void)? = nil) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: Self.enabledKey)
        windows = defaults.data(forKey: Self.windowStateKey).flatMap {
            try? JSONDecoder().decode([String: WindowState].self, from: $0)
        } ?? [:]
        self.readAuthorization = readAuthorization ?? {
            await Self.notificationCenter?.notificationSettings().authorizationStatus
        }
        self.requestAuthorization = requestAuthorization ?? {
            _ = try? await Self.notificationCenter?.requestAuthorization(options: [.alert, .sound])
        }
        self.deliver = deliver ?? { alert in
            guard let center = Self.notificationCenter else { return }
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = .default
            try await center.add(UNNotificationRequest(identifier: alert.id, content: content, trigger: nil))
        }
    }

    private static var notificationCenter: UNUserNotificationCenter? {
        guard Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil else { return nil }
        return UNUserNotificationCenter.current()
    }

    func setEnabled(_ enabled: Bool) {
        self.enabled = enabled
        defaults.set(enabled, forKey: Self.enabledKey)
    }

    func allowNotifications() async {
        guard enabled else { return }
        await refreshAuthorization()
        if enabled, authorization == .notDetermined {
            await requestAuthorization()
            await refreshAuthorization()
        }
    }

    func refreshAuthorization() async {
        guard enabled else { return }
        authorization = await readAuthorization()
    }

    func check(_ status: ProviderQuotaStatus, now: Date = Date()) async {
        guard enabled, canNotify, status.status == "ready",
              let checked = AllowanceAutoCheckPolicy.checkDate(status.checkedAt),
              now >= checked, now.timeIntervalSince(checked) < AllowanceAutoCheckPolicy.minimumInterval else { return }

        let timestamp = now.timeIntervalSince1970
        for window in status.windows {
            guard enabled, canNotify else { return }
            let remaining = window.remainingPercent
            guard (0...100).contains(remaining),
                  window.resetsAtUnix.map({ Double($0) > timestamp }) ?? true else { continue }

            let key = "\(status.provider).\(window.id)"
            let previous = windows[key]
            let stillInWindow = previous?.reset.map { Double($0) > timestamp } ?? true
            if remaining >= Self.recoveryThreshold {
                if windows.removeValue(forKey: key) != nil { saveWindows() }
                continue
            }
            guard remaining <= Self.lowThreshold else { continue }
            let level: Level = remaining == 0 ? .exhausted : .low
            if stillInWindow, let previous, previous.level.rawValue >= level.rawValue {
                if previous.reset == nil, let reset = window.resetsAtUnix {
                    windows[key] = WindowState(level: previous.level, reset: reset)
                    saveWindows()
                }
                continue
            }

            let provider = UsageService.allCases.first { $0.quotaKey == status.provider }?.menuTitle
                ?? status.provider.capitalized
            let title = level == .exhausted ? "\(provider) allowance exhausted" : "\(provider) allowance running low"
            let percentage = remaining > 0 && remaining < 1 ? "Less than 1%" : "\(Int(remaining))%"
            var body = "\(window.label) · \(percentage) remaining."
            if let reset = window.resetsAtUnix {
                let date = Date(timeIntervalSince1970: TimeInterval(reset))
                body += " Resets \(date.formatted(date: .abbreviated, time: .shortened))."
            }

            do {
                try await deliver(Alert(id: Self.notificationPrefix + key, title: title, body: body))
            } catch {
                continue
            }
            windows[key] = WindowState(level: level, reset: window.resetsAtUnix ?? (stillInWindow ? previous?.reset : nil))
            saveWindows()
        }
    }

    private func saveWindows() {
        if let data = try? JSONEncoder().encode(windows) { defaults.set(data, forKey: Self.windowStateKey) }
    }
}
