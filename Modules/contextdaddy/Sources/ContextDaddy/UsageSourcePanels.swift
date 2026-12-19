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
    var illustrated = false
    var explain: (() -> Void)?
    @State private var preferencesOpen = false
    @State private var expandedProviders: Set<String> = []
    @State private var datesOpen = false
    @AppStorage("contextDaddyTrackGlobalCodexResets") private var tracking = false
    private let cream = Color(red: 0.97, green: 0.93, blue: 0.82)

    var body: some View {
        @Bindable var model = model
        let providers = model.allowanceAlerts.visibleProviders.compactMap(\.quotaKey)
        let read = providers.filter { model.quotaStatus(for: $0) != nil }
        let unread = providers.filter { model.quotaStatus(for: $0) == nil }
        VStack(alignment: .leading, spacing: 12) {
            if illustrated {
                HStack(spacing: 20) {
                    VStack(alignment: .leading, spacing: 15) {
                        Text("AGENTS   /   USAGE & ALLOWANCES")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .tracking(1.2).foregroundStyle(DaddyTheme.mint)
                        TimelineView(.everyMinute) { tick in
                            let grant = read.contains("codex") && model.quotaErrors["codex"] == nil
                                ? Self.highlight(readyStatus("codex"), now: tick.date) : nil
                            VStack(alignment: .leading, spacing: 12) {
                                Text(grant?.title ?? "Agent usage")
                                    .font(.custom("Georgia", size: 56)).foregroundStyle(cream)
                                    .lineLimit(1).minimumScaleFactor(0.6).accessibilityAddTraits(.isHeader)
                                Text(grant?.detail ?? "Allowances come from your providers. Local usage is tracked separately.")
                                    .font(.system(size: 17)).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        HStack(spacing: 18) {
                            Button("Upcoming dates  →") { datesOpen = true }
                                .buttonStyle(.plain).font(.system(size: 14, weight: .semibold))
                                .padding(.horizontal, 18).padding(.vertical, 11)
                                .foregroundStyle(Color.black).background(DaddyTheme.mint, in: Capsule())
                                .disabled(providers.isEmpty)
                            checkAllControl
                            providerControl
                            if let explain { Button("Explain usage", systemImage: "sparkle", action: explain) }
                        }.padding(.top, 8)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    ContextDoodleArt(topic: .telemetry).frame(width: 252, height: 252)
                }
                separator
                Text("Allowances").font(.custom("Georgia-Bold", size: 26))
                    .foregroundStyle(cream).padding(.vertical, 12)
            } else {
                let header = stacked ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                header {
                    Text("Agent usage").font(.custom("Georgia", size: 32)).foregroundStyle(cream)
                    if !stacked { Spacer() }
                    HStack {
                        if let explain { Button("Explain usage", systemImage: "sparkle", action: explain) }
                        providerControl
                        checkAllControl
                    }
                }
            }
            VStack(alignment: .leading, spacing: 14) {
                if providers.isEmpty {
                    Text("Choose a provider to show its allowance and resume checks.")
                }
                ForEach(read, id: \.self) { provider in
                    if illustrated, let ready = readyStatus(provider), let window = Self.focalWindow(ready) {
                        allowanceLine(ready, window: window)
                        separator
                    } else {
                        Panel { providerReading(provider) }
                    }
                }
                if providers.contains("claude") { ClaudeHoursView() }
                ForEach(unread, id: \.self) { unreadRow($0) }
                DisclosureGroup(isExpanded: $preferencesOpen) {
                    VStack(alignment: .leading, spacing: 12) {
                        notificationControl
                        Toggle("Refresh while viewing usage", isOn: $model.autoCheckAllowance)
                            .toggleStyle(.switch).controlSize(.small)
                        Text("Checks every 15 minutes while Usage is visible and the app is active.")
                            .foregroundStyle(DaddyTheme.muted)
                    }.font(.caption).padding(.top, 8)
                } label: {
                    HStack {
                        Label("Allowance alerts & refresh", systemImage: "bell")
                        Spacer()
                        if model.allowanceAlerts.enabled || model.autoCheckAllowance {
                            Text("Every 15 min").foregroundStyle(DaddyTheme.muted)
                        }
                    }.font(.callout)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if !providers.isEmpty && !illustrated {
                AllowanceDatesView(providers: providers)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $datesOpen) {
            VStack(alignment: .trailing) {
                Button("Done") { datesOpen = false }.keyboardShortcut(.cancelAction)
                ScrollView { AllowanceDatesView(providers: providers) }
            }.padding(20).frame(width: 460, height: 520)
        }
        .background(SessionTimeWindowReader(view: visibility).frame(width: 0, height: 0))
        .task(id: tracking && providers.contains("codex") && scenePhase == .active) {
            guard tracking, providers.contains("codex"), scenePhase == .active else { return }
            while !Task.isCancelled {
                await model.refreshCodexResetFeedIfNeeded()
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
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

    static func highlight(_ status: ProviderQuotaStatus?, now: Date) -> (title: String, detail: String)? {
        guard let status, status.provider == "codex", status.status == "ready",
              !AllowanceAutoCheckPolicy.isStale(checkedAt: status.checkedAt, now: now),
              let count = status.resetCredits, count > 0,
              let unix = status.earliestReportedResetCreditExpiryUnix else { return nil }
        let expiry = Date(timeIntervalSince1970: Double(unix))
        guard expiry > now else { return nil }
        let title = count == 1 ? "1 full reset left." : "\(count) full resets left."
        let label = count == 1 ? "Your Codex reset grant expires on" : "First reported Codex reset grant expiry on"
        return (title, "\(label) \(expiry.formatted(date: .abbreviated, time: .shortened)) \(TimeZone.current.abbreviation(for: expiry) ?? TimeZone.current.identifier).")
    }

    private func allowanceLine(_ status: ProviderQuotaStatus, window: ProviderQuotaWindow) -> some View {
        let provider = status.provider
        let open = expandedProviders.contains(provider)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 26) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(provider.capitalized).font(DaddyTheme.heading(21))
                    if let plan = status.plan { Text(plan.capitalized).foregroundStyle(DaddyTheme.muted) }
                    TimelineView(.everyMinute) { tick in
                        Text(stateText(provider, now: tick.date).capitalized)
                            .foregroundStyle(stateColor(provider, now: tick.date)).font(.caption)
                    }
                }.frame(width: 130, alignment: .leading)
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Self.visibleWindows(status), id: \.id) { current in
                        let color = health(current.remainingPercent).1
                        Text("\(Self.windowName(current).capitalized) · \(Int(current.remainingPercent.rounded()))% left")
                            .font(.system(size: 17, weight: .semibold)).foregroundStyle(color)
                        GeometryReader { proxy in
                            Capsule().fill(DaddyTheme.line).overlay(alignment: .leading) {
                                Capsule().fill(color).frame(width: proxy.size.width * min(100, max(0, current.remainingPercent)) / 100)
                            }
                        }.frame(height: 8)
                        if current.id != window.id {
                            Text(Self.windowResetText(current) ?? "Reset time not reported")
                                .font(.system(size: 14)).foregroundStyle(DaddyTheme.muted)
                        } else if let pace = paceLabel(current) {
                            Text(pace).font(.caption).foregroundStyle(DaddyTheme.muted)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                balance(status).frame(width: 198, alignment: .leading)
                VStack(alignment: .leading, spacing: 8) {
                    Text((Self.visibleWindows(status).count > 1 ? "Weekly · " : "") + (Self.windowResetText(window) ?? "Reset time not reported"))
                        .font(.system(size: 15, weight: .medium))
                    TimelineView(.everyMinute) { tick in
                        Text(Self.freshnessText(status, now: tick.date)).font(.caption).foregroundStyle(DaddyTheme.muted)
                    }
                    Button(open ? "Hide details  ↑" : "Usage details  ↓") {
                        if open { expandedProviders.remove(provider) } else { expandedProviders.insert(provider) }
                    }.buttonStyle(.plain).foregroundStyle(DaddyTheme.mint)
                        .accessibilityLabel("\(open ? "Hide" : "Show") \(provider) usage details")
                }.frame(width: 203, alignment: .leading)
            }
            if let error = model.quotaErrors[provider] {
                Text("Latest check failed. Showing the saved reading. \(error)").foregroundStyle(DaddyTheme.amber)
            }
            if open {
                details(status, shown: Self.visibleWindows(status))
                readingDetails(provider)
            }
        }.padding(.vertical, 8)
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
        } else if illustrated && !model.allowanceAlerts.visibleProviders.isEmpty {
            Button("Check all providers") { Task { await model.refreshAllQuotas() } }
                .buttonStyle(.plain).font(.callout.weight(.semibold))
        } else if !model.allowanceAlerts.visibleProviders.isEmpty {
            Button {
                Task { await model.refreshAllQuotas() }
            } label: {
                Label("Check all", systemImage: "arrow.clockwise")
                    .font(.callout.weight(.semibold)).foregroundStyle(.black)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(DaddyTheme.mint, in: RoundedRectangle(cornerRadius: 7))
            }.buttonStyle(.plain)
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
                HStack(spacing: 10) {
                    let tint = provider == "claude" ? DaddyTheme.amber : DaddyTheme.mint
                    Image(systemName: provider == "claude" ? "asterisk" : provider == "codex" ? "terminal" : "bolt")
                        .font(.title3).foregroundStyle(tint).frame(width: 36, height: 36)
                        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(provider.capitalized).font(DaddyTheme.heading(21))
                        if let plan = status?.plan {
                            Text(plan == "pro" ? "Pro" : plan).font(.caption).foregroundStyle(DaddyTheme.muted)
                        }
                    }
                    Spacer()
                    let color = stateColor(provider, now: context.date)
                    Text(stateText(provider, now: context.date).capitalized)
                        .font(.caption.weight(.semibold)).foregroundStyle(color)
                        .padding(.horizontal, 10).padding(.vertical, 5).background(color.opacity(0.1), in: Capsule())
                }
            }
            if let ready {
                if sideBySide {
                    HStack(alignment: .top, spacing: 20) {
                        focal(ready).frame(maxWidth: .infinity, alignment: .leading)
                        Divider()
                        balance(ready).frame(width: 196, alignment: .leading)
                    }.fixedSize(horizontal: false, vertical: true)
                } else {
                    focal(ready)
                    balance(ready)
                }
                details(ready, shown: [Self.focalWindow(ready)].compactMap { $0 })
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
            separator
            HStack(alignment: .firstTextBaseline) {
                if let status {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        Text(Self.freshnessText(status, now: context.date))
                            .font(.caption).foregroundStyle(DaddyTheme.muted)
                    }
                }
                Spacer()
                readingDetails(provider)
            }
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
                HStack(alignment: .firstTextBaseline) {
                    Text("\(Int(window.remainingPercent.rounded()))%")
                        .font(DaddyTheme.heading(42)).monospacedDigit().foregroundStyle(health(window.remainingPercent).1)
                    Text("\(Self.windowName(window)) left").foregroundStyle(DaddyTheme.muted)
                }
                GeometryReader { bounds in
                    Capsule().fill(DaddyTheme.line).overlay(alignment: .leading) {
                        Capsule().fill(health(window.remainingPercent).1)
                            .frame(width: bounds.size.width * min(100, max(0, window.remainingPercent)) / 100)
                    }
                }.frame(height: 7).padding(.vertical, 5)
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

    private func balance(_ status: ProviderQuotaStatus) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(status.provider == "claude" ? "Usage limit remaining" : status.provider == "grok" ? "Prepaid USD" : "Codex credits")
                .font(.callout).foregroundStyle(DaddyTheme.muted)
            let amount = Self.creditText(status, compact: true) ?? "Not reported"
            Text(amount).font(DaddyTheme.heading(amount.count > 14 ? 16 : illustrated ? 20 : 26)).monospacedDigit()
            if status.provider != "grok" {
                Label(status.provider == "claude" ? "Credit expiry unavailable" : "Balance expiry unavailable", systemImage: "clock")
                    .font(.caption).foregroundStyle(DaddyTheme.muted)
                Link(status.provider == "claude" ? "View Claude usage ↗" : "View credit settings ↗",
                     destination: status.provider == "claude" ? Self.claudeUsageURL : URL(string: "https://chatgpt.com/settings/usage")!)
                    .buttonStyle(.plain).font(.caption.weight(.semibold)).foregroundStyle(DaddyTheme.mint)
            }
        }
    }

    static func visibleWindows(_ status: ProviderQuotaStatus) -> [ProviderQuotaWindow] {
        guard let primary = focalWindow(status) else { return [] }
        guard status.provider == "claude", windowKind(primary) == "weekly",
              let short = status.windows.first(where: { windowKind($0) == "short" }) else { return [primary] }
        return [primary, short]
    }

    private func details(_ status: ProviderQuotaStatus, shown: [ProviderQuotaWindow]) -> some View {
        let visible = Set(shown.map(\.id))
        return VStack(alignment: .leading, spacing: 11) {
            ForEach(status.windows.filter { !visible.contains($0.id) }, id: \.id) { window in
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

    static func creditText(_ status: ProviderQuotaStatus, compact: Bool = false) -> String? {
        let units = compact ? "" : status.provider == "codex" ? " credits remaining" : " credits"
        if status.provider == "grok" {
            return status.grokBilling?.prepaidUSD.map { $0.formatted(.currency(code: "USD")) } ?? "Not reported"
        }
        if status.provider == "codex" {
            guard let credits = status.credits else { return "Credit balance not reported" }
            if credits.unlimited == true { return "Unlimited credits" }
            if let balance = credits.balance {
                if balance > 0, balance < Decimal(1) / 100 {
                    return "<\((Decimal(1) / 100).formatted(.number))\(units)"
                }
                return "\(balance.formatted(.number.precision(.fractionLength(0...2))))\(units)"
            }
            if credits.hasCredits == false { return "No credits available" }
            if credits.hasCredits == true { return "Credits available · balance not reported" }
            return "Credit balance not reported"
        }
        guard let credits = status.credits else { return nil }
        if let limit = credits.limitAmount, let used = credits.usedAmount {
            return "\(max(0, limit - used).formatted(.currency(code: "USD")))\(units)"
        }
        if let remaining = credits.remainingPercent {
            return "\(Int(remaining.rounded()))% credits"
        }
        return nil
    }

    static let claudeUsageURL = URL(string: "https://claude.ai/settings/usage")!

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

struct AllowanceDatesView: View {
    @Environment(ContextDaddyModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("contextDaddyTrackGlobalCodexResets") private var tracking = false
    @State private var historyOpen = false
    let providers: [String]

    struct Event {
        let date: Date
        let title: String
        let detail: String
        let color: Color
    }

    static func events(_ status: ProviderQuotaStatus, now: Date) -> [Event] {
        guard status.status == "ready" else { return [] }
        var rows = status.windows.compactMap { window -> Event? in
            guard let unix = window.resetsAtUnix else { return nil }
            return Event(date: Date(timeIntervalSince1970: Double(unix)),
                         title: "\(status.provider.capitalized) \(UsageAllowanceView.windowName(window)) reset",
                         detail: "\(Int(window.remainingPercent.rounded()))% left at last check", color: DaddyTheme.mint)
        }
        if status.provider == "codex", (status.resetCredits ?? 0) > 0 {
            let first = status.earliestReportedResetCreditExpiryUnix
            let last = status.latestReportedResetCreditExpiryUnix
            // Older receipts store only the bounds of the reported expiry list.
            let dates = status.reportedResetExpiriesUnix ?? Array(Set([first, last].compactMap { $0 }))
            for (unix, grants) in Dictionary(grouping: dates, by: { $0 }) {
                let date = Date(timeIntervalSince1970: Double(unix))
                let scope = status.reportedResetExpiriesUnix == nil && status.resetCredits != 1
                    ? (unix == first ? "First reported expiry" : "Last reported expiry")
                    : "\(grants.count) full \(grants.count == 1 ? "reset" : "resets")"
                let minutes = max(0, Int(date.timeIntervalSince(now) / 60))
                let countdown = minutes >= 1440 ? "\(minutes / 1440)d \(minutes / 60 % 24)h left" : "\(minutes / 60)h \(minutes % 60)m left"
                rows.append(Event(date: date, title: "Codex reset grant expiry",
                                  detail: "\(scope) · \(countdown)", color: DaddyTheme.amber))
            }
        }
        for grant in status.claudeResetGrants?.grants ?? [] where grant.count > 0 {
            let kind = grant.kind == "full" ? "full" : "5-hour"
            let state = grant.paused ? " · Paused" : grant.usableNow ? "" : " · Unavailable"
            rows.append(Event(date: Date(timeIntervalSince1970: Double(grant.expiresAtUnix)),
                              title: "Claude reset grant expiry", detail: "\(grant.count) \(kind) \(grant.count == 1 ? "reset" : "resets")\(state)",
                              color: DaddyTheme.amber))
        }
        return rows.filter { $0.date > now }
    }

    private var trackingVisible: Bool { providers.contains("codex") && tracking }

    private func upcoming(_ now: Date) -> [Event] {
        var rows = providers.flatMap { provider -> [Event] in
            guard let status = model.quotaStatus(for: provider) else { return [] }
            let stale = model.quotaErrors[provider] != nil || AllowanceAutoCheckPolicy.isStale(checkedAt: status.checkedAt, now: now)
            return Self.events(status, now: now).map {
                Event(date: $0.date, title: $0.title, detail: stale ? "Stale · \($0.detail)" : $0.detail, color: $0.color)
            }
        }
        if trackingVisible, !model.codexResetFeedUnavailable, let feed = model.codexResetFeed,
           now.timeIntervalSince(feed.updatedAt) < 900, let window = feed.nextWindow, window.end > now {
            let phase = window.start <= now ? "In progress" : "Scheduled"
            rows.append(Event(date: window.deadline ? window.end : window.start,
                              title: "Global Codex reset",
                              detail: window.deadline ? "Announced deadline" : "\(phase) · Ends \(localTime(window.end))",
                              color: DaddyTheme.blue))
        }
        return rows.sorted { $0.date < $1.date }
    }

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Upcoming dates").font(DaddyTheme.heading(21))
                    Spacer()
                    Image(systemName: "calendar").foregroundStyle(DaddyTheme.muted)
                }
                Text("Local time · \(TimeZone.current.identifier)").font(.caption).foregroundStyle(DaddyTheme.muted)
                Divider()
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    let events = upcoming(context.date)
                    VStack(alignment: .leading, spacing: 0) {
                        if events.isEmpty { Text("No upcoming dates reported").foregroundStyle(DaddyTheme.muted) }
                        ForEach(events.indices, id: \.self) { index in
                            let event = events[index]
                            HStack(alignment: .top, spacing: 12) {
                                VStack(spacing: 3) {
                                    Circle().fill(event.color).frame(width: 8, height: 8).padding(.top, 4)
                                    if index < events.count - 1 { Rectangle().fill(DaddyTheme.line).frame(width: 1) }
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(localTime(event.date)).font(.caption.weight(.semibold)).foregroundStyle(event.color)
                                    Text(event.title).font(DaddyTheme.heading(15))
                                    Text(event.detail).font(.caption).foregroundStyle(DaddyTheme.muted)
                                }.padding(.bottom, 14)
                            }.fixedSize(horizontal: false, vertical: true)
                        }
                        if trackingVisible {
                            if !events.contains(where: { $0.title == "Global Codex reset" }) {
                                Text(nextResetText(now: context.date)).font(.caption)
                            }
                            if let last = model.codexResetFeed?.lastReset {
                                Text("Last global reset · \(localTime(last))").font(.caption).foregroundStyle(DaddyTheme.muted)
                            }
                        }
                    }
                }
                if providers.contains("codex") {
                    Divider()
                    Toggle("Track global Codex resets", isOn: $tracking).toggleStyle(.switch).controlSize(.small)
                    HStack {
                        Button("Past resets") { historyOpen = true }
                        Link("codex-reset.com ↗", destination: CodexResetFeed.source)
                    }.font(.caption)
                }
            }
        }
        .sheet(isPresented: $historyOpen) { CodexResetHistorySheet() }
        .task(id: historyOpen && !trackingVisible && scenePhase == .active) {
            guard historyOpen, !trackingVisible, scenePhase == .active else { return }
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
