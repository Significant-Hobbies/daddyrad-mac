import ContextCore
import SwiftUI
import SaaSMakerUI

/// Account allowance, one provider at a time. A provider with a reading gets
/// one focal number; providers without one collapse to a single quiet line.
struct UsageAllowanceView: View {
    @Environment(ContextDaddyModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var visibility = SessionTimeVisibility()
    @State private var editingThresholds = false
    let stacked: Bool
    /// Focal number beside its detail list; below it when the page is narrow.
    var sideBySide = true

    var body: some View {
        @Bindable var model = model
        let providers = model.allowanceAlerts.visibleProviders.compactMap(\.quotaKey)
        let read = providers.filter { model.quotaStatus(for: $0) != nil }
        let unread = providers.filter { model.quotaStatus(for: $0) == nil }
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                UsageSectionTitle(title: "allowance", detail: "What each provider says is left on your account.")
                Spacer(minLength: 12)
                providerControl
                checkAllControl
            }
            notificationControl
            if providers.contains("codex") { CodexGlobalResetView() }
            Panel(padding: stacked ? 16 : 22) {
                VStack(alignment: .leading, spacing: 0) {
                    if providers.isEmpty {
                        Text("Choose a provider to show its allowance and resume checks.")
                            .font(.callout).foregroundStyle(DaddyTheme.muted)
                    }
                    ForEach(Array(read.enumerated()), id: \.element) { index, provider in
                        if index > 0 { separator }
                        providerReading(provider)
                            .padding(.top, index == 0 ? 0 : 18)
                            .padding(.bottom, 18)
                    }
                    if !unread.isEmpty {
                        if !read.isEmpty { separator }
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(unread, id: \.self) { unreadRow($0) }
                        }
                        .padding(.top, read.isEmpty ? 0 : 16)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("keep allowances current while viewing usage", isOn: $model.autoCheckAllowance)
                    .font(.caption).toggleStyle(.switch).controlSize(.small)
                Text("Usage-page checks run at most every 15 minutes while this page is visible and the app is active.")
                    .font(.caption2).foregroundStyle(DaddyTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SessionTimeWindowReader(view: visibility).frame(width: 0, height: 0))
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await model.checkForAllowanceAlertsIfNeeded() } }
        }
        .task(id: model.autoCheckAllowance && scenePhase == .active) {
            guard model.autoCheckAllowance, scenePhase == .active else { return }
            while !Task.isCancelled {
                await model.autoRefreshQuotasIfNeeded(isVisible: visibility.allowsAutomaticRead,
                                                     isActive: scenePhase == .active)
                do { try await Task.sleep(for: .seconds(60)) }
                catch { return }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { _ in
            Task {
                await model.autoRefreshQuotasIfNeeded(isVisible: visibility.allowsAutomaticRead,
                                                     isActive: scenePhase == .active)
            }
        }
    }

    private var notificationControl: some View {
        let alerts = model.allowanceAlerts
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 14) {
                Toggle("Notify me when allowance runs low", isOn: Binding(
                    get: { alerts.enabled },
                    set: { enabled in
                        alerts.setEnabled(enabled)
                        if enabled { Task { await model.enableAllowanceNotifications() } }
                    }
                ))
                .font(.caption).toggleStyle(.switch).controlSize(.small)
                Button("Edit thresholds…") { editingThresholds = true }
                    .font(.caption)
                    .popover(isPresented: $editingThresholds) {
                        AllowanceThresholdEditor(alerts: alerts)
                    }
            }
            Text("Checks signed-in providers every 15 minutes while the app is running.")
                .font(.caption2).foregroundStyle(DaddyTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            if alerts.enabled {
                if alerts.authorization == .denied {
                    Text("Notifications are off in macOS.")
                        .font(.caption).foregroundStyle(DaddyTheme.amber)
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                        Link("Open Notification Settings", destination: url)
                            .font(.caption)
                    }
                } else if alerts.authorization == .notDetermined {
                    Button("Allow notifications") { Task { await model.enableAllowanceNotifications() } }
                        .font(.caption)
                }
            }
        }
    }

    private var providerControl: some View {
        let alerts = model.allowanceAlerts
        return Menu("Providers") {
            ForEach(AllowanceAlerts.providers) { service in
                if let key = service.quotaKey {
                    Toggle(service.menuTitle, isOn: Binding(
                        get: { !alerts.hiddenProviders.contains(key) },
                        set: { alerts.setProviderVisible(key, $0) }
                    ))
                }
            }
        }
        .fixedSize()
        .help("Hide a provider to pause its allowance checks and alerts.")
    }

    @ViewBuilder private var checkAllControl: some View {
        if model.isQuotaLoading {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("checking…").font(.caption).foregroundStyle(DaddyTheme.muted)
            }
        } else if !model.allowanceAlerts.visibleProviders.isEmpty {
            Button("check all") { Task { await model.refreshAllQuotas() } }
        }
    }

    private var separator: some View {
        Rectangle().fill(DaddyTheme.line).frame(height: 1)
    }

    // MARK: Provider with a reading

    private func providerReading(_ provider: String) -> some View {
        let status = model.quotaStatus(for: provider)
        let ready = readyStatus(provider)
        let error = model.quotaErrors[provider]
        return VStack(alignment: .leading, spacing: 14) {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(provider).font(.system(size: 17, weight: .bold, design: .rounded))
                        if let plan = status?.plan {
                            Text(plan).font(.caption).foregroundStyle(DaddyTheme.muted).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text(stateText(provider, now: context.date)).font(.caption.weight(.semibold))
                            .foregroundStyle(stateColor(provider, now: context.date))
                    }
                    if let status {
                        Text(Self.freshnessText(status, now: context.date))
                            .font(.caption).foregroundStyle(DaddyTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let ready {
                if sideBySide {
                    HStack(alignment: .top, spacing: 32) {
                        focal(ready).frame(width: 210, alignment: .leading)
                        details(ready).frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        focal(ready)
                        details(ready)
                    }
                }
            } else {
                Text(status?.message ?? "The provider did not return an allowance reading.")
                    .font(.callout).foregroundStyle(DaddyTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error {
                Text("Latest check failed; showing the saved reading. \(error)")
                    .font(.caption).foregroundStyle(DaddyTheme.amber)
                    .fixedSize(horizontal: false, vertical: true)
            }
            readingDetails(provider)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(provider.capitalized) allowance")
    }

    /// The single number this provider is judged by: the weekly window when
    /// reported, otherwise the tightest window.
    static func focalWindow(_ status: ProviderQuotaStatus) -> ProviderQuotaWindow? {
        status.windows.first { windowKind($0) == "weekly" }
            ?? status.windows.min { $0.remainingPercent < $1.remainingPercent }
    }

    @ViewBuilder private func focal(_ status: ProviderQuotaStatus) -> some View {
        if let window = Self.focalWindow(status) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(Int(window.remainingPercent.rounded()))%")
                    .font(.system(size: stacked ? 40 : 48, weight: .bold, design: .rounded))
                    .monospacedDigit().foregroundStyle(health(window.remainingPercent).1)
                Text("\(Self.windowName(window)) left")
                    .font(.callout.weight(.semibold))
                if let pace = paceLabel(window) {
                    Text(pace).font(.caption).foregroundStyle(DaddyTheme.muted)
                }
                Text(Self.windowResetText(window) ?? "Reset time not reported")
                    .font(.caption).foregroundStyle(DaddyTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        } else {
            Text("No usage windows reported")
                .font(.callout).foregroundStyle(DaddyTheme.muted)
        }
    }

    private func details(_ status: ProviderQuotaStatus) -> some View {
        let focalID = Self.focalWindow(status)?.id
        return VStack(alignment: .leading, spacing: 11) {
            ForEach(status.windows.filter { $0.id != focalID }, id: \.id) { window in
                detailRow(Self.windowName(window)) {
                    Text("\(Int(window.remainingPercent.rounded()))% left")
                        .foregroundStyle(health(window.remainingPercent).1).monospacedDigit()
                    Text([paceLabel(window), Self.windowResetText(window) ?? "Reset time not reported"]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(DaddyTheme.muted)
                }
            }
            if status.windows.isEmpty, let end = status.grokBilling?.periodEnd {
                detailRow("period") { Text("Resets · \(end)") }
            }
            detailRow("credits") {
                Text(Self.creditText(status) ?? "Not reported")
                Text(status.provider == "claude" ? "Paid usage credits" : status.provider == "grok" ? "Prepaid balance · USD" : "Codex credit units")
                    .font(.caption).foregroundStyle(DaddyTheme.muted)
            }
            detailRow("reset grants") {
                if let grants = status.claudeResetGrants, status.provider == "claude" {
                    claudeGrantRows(grants)
                } else {
                    Text(Self.resetCountText(status))
                }
                if status.provider == "codex", status.resetCredits != nil { resetExpiry(status) }
                if let error = status.resetGrantError {
                    Text(error).font(.caption).foregroundStyle(DaddyTheme.amber)
                }
                if status.provider == "claude", status.claudeResetGrants == nil, status.resetCredits == nil {
                    claudeUsageLink
                }
            }
            if let billing = status.grokBilling {
                detailRow("pay as you go") {
                    Text(billing.onDemandEnabled.map { $0 ? "Enabled" : "Disabled" } ?? "Not reported")
                    let spend = [billing.onDemandUsedUSD.map { "Used \($0.formatted(.currency(code: "USD")))" },
                                 billing.onDemandCapUSD.map { "cap \($0.formatted(.currency(code: "USD")))" }]
                        .compactMap { $0 }
                    if !spend.isEmpty {
                        Text(spend.joined(separator: " · ")).font(.caption).foregroundStyle(DaddyTheme.muted)
                    }
                }
            }
        }
    }

    private func detailRow<Value: View>(_ label: String, @ViewBuilder value: () -> Value) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(label).font(.callout).foregroundStyle(DaddyTheme.muted)
                .frame(width: 112, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) { value() }
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Provider without a reading

    private func unreadRow(_ provider: String) -> some View {
        let error = model.quotaErrors[provider]
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(provider).font(.system(size: 15, weight: .semibold, design: .rounded))
                .frame(width: 64, alignment: .leading)
            Text(error.map { "Check failed. \($0)" } ?? "Not checked yet")
                .font(.caption).foregroundStyle(error == nil ? DaddyTheme.muted : DaddyTheme.amber)
                .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            if !model.isQuotaLoading, let service = UsageService.allCases.first(where: { $0.quotaKey == provider }) {
                Button("check") { Task { await model.refreshQuotas(for: [service]) } }
                    .buttonStyle(.plain).font(.callout.weight(.semibold)).foregroundStyle(DaddyTheme.mint)
                    .accessibilityLabel("Check \(provider.capitalized) allowance")
            }
        }
    }

    // MARK: Shared pieces

    private func readyStatus(_ provider: String) -> ProviderQuotaStatus? {
        guard let status = model.quotaStatus(for: provider), status.status == "ready" else { return nil }
        return status
    }

    private func stateText(_ provider: String, now: Date) -> String {
        let remaining = readyStatus(provider).flatMap { Self.focalWindow($0)?.remainingPercent }
        if model.quotaErrors[provider] != nil { return readyStatus(provider) == nil ? "unavailable" : "stale" }
        if let status = readyStatus(provider), AllowanceAutoCheckPolicy.isStale(checkedAt: status.checkedAt, now: now) { return "stale" }
        if readyStatus(provider) == nil { return "no reading" }
        return remaining.map { health($0).0 } ?? "ready"
    }

    private func stateColor(_ provider: String, now: Date) -> Color {
        if model.quotaErrors[provider] != nil { return DaddyTheme.amber }
        if let status = readyStatus(provider), AllowanceAutoCheckPolicy.isStale(checkedAt: status.checkedAt, now: now) { return DaddyTheme.amber }
        let remaining = readyStatus(provider).flatMap { Self.focalWindow($0)?.remainingPercent }
        return remaining.map { health($0).1 } ?? DaddyTheme.muted
    }

    static func freshnessText(_ status: ProviderQuotaStatus, now: Date) -> String {
        let checked = AllowanceAutoCheckPolicy.checkDate(status.checkedAt)
        let label = checked.map { "Checked \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Check time unavailable"
        return AllowanceAutoCheckPolicy.isStale(checkedAt: status.checkedAt, now: now) ? "\(label) · refresh needed" : label
    }

    static func windowKind(_ window: ProviderQuotaWindow) -> String {
        window.allowanceKind.rawValue
    }

    static func windowName(_ window: ProviderQuotaWindow) -> String {
        switch windowKind(window) {
        case "short": "5-hour"
        case "weekly": "weekly"
        default: window.label.lowercased()
        }
    }

    @ViewBuilder private func readingDetails(_ provider: String) -> some View {
        if let status = model.quotaStatus(for: provider) {
            DisclosureGroup("source & details") {
                VStack(alignment: .leading, spacing: 5) {
                    Text(status.source)
                    Text("Checked · \(status.checkedAt)")
                    if model.quotaErrors[provider] != nil { Text("Saved reading may be stale.").foregroundStyle(DaddyTheme.amber) }
                    if let message = status.message { Text(message) }
                    if let grants = status.claudeResetGrants { Text("Reset grants checked · \(grants.checkedAt)") }
                    if let latest = status.latestReportedResetCreditExpiryUnix {
                        Text("Latest reported grant expiry · \(Date(timeIntervalSince1970: TimeInterval(latest)).formatted(date: .abbreviated, time: .shortened))")
                    }
                    if let count = status.resetCreditsWithoutExpiryCount, count > 0 {
                        Text("\(count) reported grants have no expiry.")
                    }
                    if let billing = status.grokBilling {
                        if let unified = billing.unifiedBilling { Text(unified ? "Shared usage pool" : "Legacy billing") }
                        if let start = billing.periodStart { Text("Period start · \(start)") }
                        if let end = billing.periodEnd { Text("Period end · \(end)") }
                        if let type = billing.periodType { Text("Reported period · \(type)") }
                        if let used = billing.includedUsedUSD { Text("Included used · \(used.formatted(.currency(code: "USD")))") }
                        if let limit = billing.includedLimitUSD { Text("Included limit · \(limit.formatted(.currency(code: "USD")))") }
                    }
                }
                .font(.caption).foregroundStyle(DaddyTheme.muted).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
            }
            .font(.caption).foregroundStyle(DaddyTheme.muted)
        }
    }

    private func health(_ remaining: Double) -> (String, Color) {
        if remaining <= 20 { return ("low", DaddyTheme.coral) }
        if remaining <= 40 { return ("watch", DaddyTheme.amber) }
        return ("healthy", DaddyTheme.mint)
    }

    private func paceLabel(_ window: ProviderQuotaWindow) -> String? {
        guard let minutes = window.windowDurationMinutes, minutes > 0, let reset = window.resetsAtUnix else { return nil }
        let remaining = (Double(reset) - Date().timeIntervalSince1970) / (Double(minutes) * 60)
        guard remaining > 0, remaining <= 1 else { return nil }
        let delta = window.remainingPercent - remaining * 100
        if abs(delta) < 1 { return "On even-use pace" }
        return "\(delta > 0 ? "+" : "")\(Int(delta.rounded())) pts \(delta > 0 ? "ahead of" : "behind") even pace"
    }

    static func creditText(_ status: ProviderQuotaStatus) -> String? {
        if status.provider == "grok" {
            return status.grokBilling?.prepaidUSD.map { $0.formatted(.currency(code: "USD")) } ?? "Not reported"
        }
        if status.provider == "codex" {
            guard let credits = status.credits else { return "Credit balance not reported" }
            if credits.unlimited == true { return "Unlimited credits" }
            if let balance = credits.balance {
                if balance > 0, balance < Decimal(1) / 100 {
                    return "<\((Decimal(1) / 100).formatted(.number)) credits remaining"
                }
                return "\(balance.formatted(.number.precision(.fractionLength(0...2)))) credits remaining"
            }
            if credits.hasCredits == false { return "No credits available" }
            if credits.hasCredits == true { return "Credits available · balance not reported" }
            return "Credit balance not reported"
        }
        guard let credits = status.credits else { return nil }
        if let limit = credits.limitAmount, let used = credits.usedAmount {
            return "\(max(0, limit - used).formatted(.currency(code: "USD"))) credits"
        }
        if let remaining = credits.remainingPercent {
            return "\(Int(remaining.rounded()))% credits"
        }
        return nil
    }

    static let claudeUsageURL = URL(string: "https://claude.ai/settings/usage")!

    private var claudeUsageLink: some View {
        Link(destination: Self.claudeUsageURL) {
            HStack(spacing: 3) {
                Text("View Claude Usage")
                Image(systemName: "arrow.up.right")
            }.font(.caption2)
        }
        .buttonStyle(.plain).foregroundStyle(DaddyTheme.mint)
    }

    static func resetCountText(_ status: ProviderQuotaStatus) -> String {
        guard let count = status.resetCredits else { return "Not reported" }
        return "\(count) \(status.provider == "claude" ? "usage" : "full") \(count == 1 ? "reset" : "resets") available"
    }

    static func claudeGrantCountText(_ count: UInt64, kind: String) -> String {
        "\(kind == "full" ? "Full resets" : "5-hour resets") · \(count == 0 ? "None" : "\(count) left")"
    }

    @ViewBuilder private func claudeGrantRows(_ summary: ClaudeResetGrantSummary) -> some View {
        ForEach(["full", "five-hour"], id: \.self) { kind in
            VStack(alignment: .leading, spacing: 4) {
                Text(Self.claudeGrantCountText(kind == "full" ? summary.fullCount : summary.fiveHourCount, kind: kind))
                    .font(.callout).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(summary.grants.indices.filter { summary.grants[$0].kind == kind }, id: \.self) { index in
                    let grant = summary.grants[index]
                    Text("\(grant.count == 1 ? "Expires" : "\(grant.count) expire") · \(Date(timeIntervalSince1970: TimeInterval(grant.expiresAtUnix)).formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption).foregroundStyle(DaddyTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    if grant.paused || !grant.usableNow {
                        Text(grant.paused ? "Paused" : "Not usable right now")
                            .font(.caption).foregroundStyle(DaddyTheme.amber)
                    }
                }
            }
        }
    }

    static func windowResetText(_ window: ProviderQuotaWindow) -> String? {
        if let description = window.resetDescription { return "Resets \(description)" }
        guard let unix = window.resetsAtUnix else { return nil }
        return "Resets \(Date(timeIntervalSince1970: TimeInterval(unix)).formatted(date: .abbreviated, time: .shortened))"
    }

    @ViewBuilder private func resetExpiry(_ status: ProviderQuotaStatus) -> some View {
        if let unix = status.earliestReportedResetCreditExpiryUnix {
            Text("First reported expiry · \(Date(timeIntervalSince1970: TimeInterval(unix)).formatted(date: .abbreviated, time: .shortened))")
                .font(.caption).foregroundStyle(DaddyTheme.muted)
        } else if (status.resetCredits ?? 0) > 0 {
            Text(status.resetCreditsWithoutExpiryCount == status.resetCredits
                 ? "Reported reset grants do not expire" : "Reset-grant expiry unavailable")
                .font(.caption2).foregroundStyle(DaddyTheme.muted)
        }
        if let details = status.resetCreditDetailsCount, details < (status.resetCredits ?? 0) {
            Text("Only \(details) of \(status.resetCredits ?? 0) grant details reported; an earlier expiry may exist.")
                .font(.caption2).foregroundStyle(DaddyTheme.amber)
        }
    }
}

struct CodexGlobalResetView: View {
    @Environment(ContextDaddyModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("contextDaddyTrackGlobalCodexResets") private var tracking = false
    @State private var historyOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Toggle("Track global Codex resets", isOn: $tracking)
                    .toggleStyle(.switch).controlSize(.small)
                Button("Past resets") { historyOpen = true }
                Link("Data: codex-reset.com", destination: CodexResetFeed.source)
            }
            .font(.caption)
            if tracking {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(nextResetText(now: context.date))
                            .font(.callout)
                        if let last = model.codexResetFeed?.lastReset {
                            Text("Last reported global reset · \(localTime(last))")
                                .font(.caption).foregroundStyle(DaddyTheme.muted)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .sheet(isPresented: $historyOpen) { CodexResetHistorySheet() }
        .task(id: (tracking || historyOpen) && scenePhase == .active) {
            guard tracking || historyOpen, scenePhase == .active else { return }
            while !Task.isCancelled {
                await model.refreshCodexResetFeedIfNeeded()
                do { try await Task.sleep(for: .seconds(60)) }
                catch { return }
            }
        }
    }

    private func nextResetText(now: Date) -> String {
        if model.codexResetFeedUnavailable { return "Global reset feed unavailable" }
        guard let feed = model.codexResetFeed else { return "Checking for a global reset…" }
        guard now.timeIntervalSince(feed.updatedAt) < 15 * 60 else { return "Global reset feed is out of date" }
        guard let window = feed.nextWindow, window.end > now else { return "No upcoming global reset announced" }
        if window.deadline { return "Global reset announced by \(localTime(window.end))" }
        return "Global reset window · \(localTime(window.start)) to \(localTime(window.end))"
    }

    private func localTime(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}

struct CodexResetHistorySheet: View {
    @Environment(ContextDaddyModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Past global Codex resets").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Group {
                if let resets = model.codexResetFeed?.pastResets, !resets.isEmpty {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(resets) { reset in
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(reset.date.formatted(date: .abbreviated, time: .shortened))
                                            .font(.callout.weight(.medium))
                                        Text(reset.wasObserved ? "Observed reset" : "Announcement time")
                                            .font(.caption).foregroundStyle(DaddyTheme.muted)
                                    }
                                    Spacer()
                                    if let url = reset.postURL {
                                        Link("View post", destination: url)
                                            .font(.caption)
                                            .accessibilityLabel("View post for \(reset.date.formatted(date: .abbreviated, time: .shortened))")
                                    }
                                }
                                .padding(.vertical, 9)
                                Divider()
                            }
                        }
                    }
                } else if model.codexResetFeedUnavailable {
                    Text("Reset history is unavailable.").foregroundStyle(DaddyTheme.muted)
                } else if model.codexResetFeed != nil {
                    Text("No past global resets reported.").foregroundStyle(DaddyTheme.muted)
                } else {
                    ProgressView("Loading reset history…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Link("Data: codex-reset.com", destination: CodexResetFeed.source).font(.caption)
        }
        .padding(24)
        .frame(width: 500, height: 390)
    }
}

struct AllowanceThresholdEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String
    @State private var weeklyAndFiveHourOnly: Bool
    let alerts: AllowanceAlerts

    init(alerts: AllowanceAlerts) {
        self.alerts = alerts
        _draft = State(initialValue: alerts.thresholds.reversed().map(String.init).joined(separator: ", "))
        _weeklyAndFiveHourOnly = State(initialValue: alerts.weeklyAndFiveHourOnly)
    }

    var body: some View {
        let values = AllowanceAlerts.parseThresholds(draft)
        VStack(alignment: .leading, spacing: 10) {
            Text("Allowance alert thresholds").font(.headline)
            Text("Enter the percentages remaining that should trigger an alert. Separate values with commas.")
                .font(.callout).foregroundStyle(DaddyTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Percentages remaining", text: $draft, prompt: Text("50, 20, 10"))
                .textFieldStyle(.roundedBorder)
            if values == nil {
                Text("Use whole percentages from 0% to 99%.")
                    .font(.caption).foregroundStyle(DaddyTheme.coral)
            }
            Text("An exhaustion alert at 0% is always included.")
                .font(.caption).foregroundStyle(DaddyTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("5-hour and weekly limits only", isOn: $weeklyAndFiveHourOnly)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.bordered).keyboardShortcut(.cancelAction)
                Button("Save thresholds") {
                    guard let values else { return }
                    alerts.setThresholds(values)
                    alerts.setWeeklyAndFiveHourOnly(weeklyAndFiveHourOnly)
                    dismiss()
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(values == nil)
            }
        }
        .frame(width: 320)
        .padding(16)
    }
}

/// Quiet lowercase section heading shared by the Usage page sections.
struct UsageSectionTitle: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            SMDisplay(title, size: 20).accessibilityLabel(title)
            Text(detail).font(.caption).foregroundStyle(DaddyTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
