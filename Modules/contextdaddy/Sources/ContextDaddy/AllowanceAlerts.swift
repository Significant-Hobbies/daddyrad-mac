import ContextCore
import Foundation
import Observation
@preconcurrency import UserNotifications

@MainActor
@Observable
final class AllowanceAlerts {
    static let providers: [UsageService] = [.codex, .claude, .grok]
    private static let defaultThresholds = [10, 20, 50]
    private static let enabledKey = "contextDaddyAllowanceAlertsEnabled"
    private static let thresholdsKey = "contextDaddyAllowanceAlertThresholds"
    private static let weeklyAndFiveHourOnlyKey = "contextDaddyAllowanceAlertsWeeklyAndFiveHourOnly"
    private static let hiddenProvidersKey = "contextDaddyHiddenAllowanceProviders"
    private static let windowStateKey = "contextDaddyAllowanceAlertWindows"
    nonisolated static let notificationPrefix = "contextdaddy.allowance."

    struct Alert {
        let id: String
        let title: String
        let body: String
    }

    private struct WindowState: Codable {
        let threshold: Int
        let reset: Int64?
    }

    private(set) var enabled: Bool
    private(set) var thresholds: [Int]
    private(set) var weeklyAndFiveHourOnly: Bool
    private(set) var hiddenProviders: Set<String>
    private(set) var authorization: UNAuthorizationStatus?
    var canNotify: Bool { authorization == .authorized || authorization == .provisional }
    var visibleProviders: [UsageService] {
        Self.providers.filter { service in
            service.quotaKey.map { !hiddenProviders.contains($0) } ?? false
        }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var windows: [String: WindowState]
    @ObservationIgnored private let readAuthorization: () async -> UNAuthorizationStatus?
    @ObservationIgnored private let requestAuthorization: () async -> Void
    @ObservationIgnored private let deliver: (Alert) async throws -> Void
    @ObservationIgnored private var isRequestingAuthorization = false

    init(defaults: UserDefaults = .standard,
         readAuthorization: (() async -> UNAuthorizationStatus?)? = nil,
         requestAuthorization: (() async -> Void)? = nil,
         deliver: ((Alert) async throws -> Void)? = nil) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: Self.enabledKey)
        thresholds = (defaults.array(forKey: Self.thresholdsKey) as? [Int]).map(Self.normalized)
            ?? Self.defaultThresholds
        weeklyAndFiveHourOnly = defaults.bool(forKey: Self.weeklyAndFiveHourOnlyKey)
        hiddenProviders = Set(defaults.stringArray(forKey: Self.hiddenProvidersKey) ?? [])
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

    func setThresholds(_ values: [Int]) {
        thresholds = Self.normalized(values)
        defaults.set(thresholds, forKey: Self.thresholdsKey)
    }

    func setWeeklyAndFiveHourOnly(_ enabled: Bool) {
        weeklyAndFiveHourOnly = enabled
        defaults.set(enabled, forKey: Self.weeklyAndFiveHourOnlyKey)
    }

    func setProviderVisible(_ provider: String, _ visible: Bool) {
        if visible { hiddenProviders.remove(provider) }
        else { hiddenProviders.insert(provider) }
        defaults.set(hiddenProviders.sorted(), forKey: Self.hiddenProvidersKey)
    }

    static func parseThresholds(_ text: String) -> [Int]? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        var values: [Int] = []
        for component in text.split(separator: ",", omittingEmptySubsequences: false) {
            let token = component.trimmingCharacters(in: .whitespacesAndNewlines)
            let number = token.hasSuffix("%") ? String(token.dropLast()) : token
            guard let value = Int(number.trimmingCharacters(in: .whitespaces)), (0...99).contains(value) else { return nil }
            values.append(value)
        }
        return normalized(values)
    }

    private static func normalized(_ values: [Int]) -> [Int] {
        Set(values.filter { (1...99).contains($0) }).sorted()
    }

    func allowNotifications() async {
        guard enabled, !isRequestingAuthorization else { return }
        isRequestingAuthorization = true
        defer { isRequestingAuthorization = false }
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
        guard enabled, canNotify, !hiddenProviders.contains(status.provider), status.status == "ready",
              let checked = AllowanceAutoCheckPolicy.checkDate(status.checkedAt),
              now >= checked, now.timeIntervalSince(checked) < AllowanceAutoCheckPolicy.minimumInterval else { return }

        let timestamp = now.timeIntervalSince1970
        for window in status.windows {
            guard enabled, canNotify, !hiddenProviders.contains(status.provider) else { return }
            if weeklyAndFiveHourOnly, window.allowanceKind == .other, !window.id.hasPrefix("weekly_model_") { continue }
            let remaining = window.remainingPercent
            guard (0...100).contains(remaining),
                  window.resetsAtUnix.map({ Double($0) > timestamp }) ?? true else { continue }

            let key = "\(status.provider).\(window.id)"
            let previous = windows[key]
            let stillInWindow = previous?.reset.map { Double($0) > timestamp } ?? true
            let highestThreshold = max(thresholds.last ?? 0, previous?.threshold ?? 0)
            if previous != nil, remaining >= Double(min(100, highestThreshold + 5)) {
                windows[key] = nil
                saveWindows()
                continue
            }
            // When a check crosses several thresholds, send only the most urgent alert.
            guard let threshold = ([0] + thresholds).first(where: { remaining <= Double($0) }) else { continue }
            if stillInWindow, let previous, previous.threshold <= threshold {
                if previous.reset == nil, let reset = window.resetsAtUnix {
                    windows[key] = WindowState(threshold: previous.threshold, reset: reset)
                    saveWindows()
                }
                continue
            }

            let provider = UsageService.allCases.first { $0.quotaKey == status.provider }?.menuTitle
                ?? status.provider.capitalized
            let title = threshold == 0 ? "\(provider) allowance exhausted" : "\(provider) allowance at or below \(threshold)%"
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
            windows[key] = WindowState(threshold: threshold, reset: window.resetsAtUnix ?? (stillInWindow ? previous?.reset : nil))
            saveWindows()
        }
    }

    private func saveWindows() {
        if let data = try? JSONEncoder().encode(windows) { defaults.set(data, forKey: Self.windowStateKey) }
    }
}

enum AllowanceWindowKind: String {
    case short, weekly, other
}

extension ProviderQuotaWindow {
    var allowanceKind: AllowanceWindowKind {
        if windowDurationMinutes == 300 || id == "current" || label == "5-hour window" { return .short }
        if windowDurationMinutes == 10_080 || id == "weekly" || label == "Weekly window" { return .weekly }
        return .other
    }
}
