import AppKit
import BrowserCore
import SwiftUI
import SaaSMakerUI

private struct ExplainBrowserProtectionKey: EnvironmentKey {
    static let defaultValue: (@MainActor (String) -> Void)? = nil
}

extension EnvironmentValues {
    var explainBrowserProtection: (@MainActor (String) -> Void)? {
        get { self[ExplainBrowserProtectionKey.self] }
        set { self[ExplainBrowserProtectionKey.self] = newValue }
    }
}

struct BlockingView: View {
    @Environment(\.explainBrowserProtection) private var onExplain
    private enum RuleEditor: Identifiable, Hashable {
        case newSchedule, schedule(ScheduledSiteBlock), newWebsite, website(BlockingHostname)
        var id: Self { self }
    }

    @StateObject private var controller: BlockingController
    @StateObject private var protectionCheck: ProtectionCheckModel
    @State private var showProtectionCheck = false
    @State private var editor: RuleEditor?

    init(controller: BlockingController = .shared, protectionCheck: ProtectionCheckModel = ProtectionCheckModel()) {
        _controller = StateObject(wrappedValue: controller)
        _protectionCheck = StateObject(wrappedValue: protectionCheck)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                pageHeading
                SMCard { filterStatus }
                websiteRules
                schedules
                protectionDetails
            }
            .frame(maxWidth: 960, alignment: .leading)
            .padding(30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(BrowserTheme.palette.background)
        .buttonStyle(SMMacButtonStyle(.secondary))
        .sheet(item: $editor) { editor in
            switch editor {
            case .newSchedule:
                BlockingScheduleSheet(controller: controller)
            case .schedule(let original):
                BlockingScheduleSheet(controller: controller, original: original)
            case .newWebsite:
                BlockingWebsiteSheet(controller: controller)
            case .website(let original):
                BlockingWebsiteSheet(controller: controller, original: original)
            }
        }
        .onAppear {
            protectionCheck.startObservingNetwork()
            if controller.ready { controller.refresh() }
        }
        .onDisappear { protectionCheck.stopObservingNetwork() }
        .onChange(of: controller.configuration) { _, _ in protectionCheck.invalidate() }
        .onChange(of: controller.enabled) { _, _ in protectionCheck.invalidate() }
        .onChange(of: controller.ready) { _, _ in protectionCheck.invalidate() }
        .onChange(of: controller.busy) { _, _ in protectionCheck.invalidate() }
        .onChange(of: controller.status) { _, _ in protectionCheck.invalidate() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            controller.refresh()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in
            protectionCheck.invalidate()
        }
    }

    private var pageHeading: some View {
        VStack(alignment: .leading, spacing: 14) {
            BrowserPageHeader(title: "Website blocking", subtitle: "Manage the sites this Mac blocks and when.", icon: "shield.lefthalf.filled")
            HStack(spacing: 8) {
                Button("Add schedule", systemImage: "calendar.badge.plus") { editor = .newSchedule }
                    .buttonStyle(SMMacButtonStyle(.primary))
                    .disabled(!controller.ready || controller.busy || controller.pendingApproval || scheduleLimitReached)
                    .accessibilityIdentifier("add-schedule")
                Button("Block website", systemImage: "plus") { editor = .newWebsite }
                    .disabled(!controller.ready || controller.busy || controller.pendingApproval)
            }
        }
    }

    private var schedules: some View {
        VStack(alignment: .leading, spacing: 18) {
            SMSectionHeader("Scheduled blocks", size: 20)
            if scheduleLimitReached {
                Text("The limit of \(ScheduledSiteBlock.maximumCount) saved schedules has been reached.")
                    .font(.callout).foregroundStyle(BrowserTheme.palette.mutedForeground)
            }
            if !controller.ready {
                SMCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(controller.loadError.isEmpty ? "Loading schedules…" : "Schedules could not load")
                            .font(.headline)
                        Text(controller.loadError.isEmpty
                             ? "Your saved schedules will appear when loading completes."
                             : "Saved data is preserved. Use Refresh status to retry.")
                            .foregroundStyle(BrowserTheme.palette.mutedForeground)
                    }
                }
            } else if scheduleGroups.isEmpty {
                SMCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("No scheduled blocks", systemImage: "calendar")
                            .font(.headline)
                        Text("Add a website and choose the hours and days to block it.")
                            .foregroundStyle(BrowserTheme.palette.mutedForeground)
                    }
                }
            } else {
                VStack(spacing: 16) {
                    ForEach(scheduleGroups) { group in
                        BlockingScheduleCard(group: group, editingEnabled: controller.ready && !controller.busy && !controller.pendingApproval,
                                             filterEnabled: controller.enabled, edit: { editor = .schedule($0) },
                                             controller: controller)
                    }
                }
            }
        }
    }

    private var protectionDetails: some View {
        VStack(alignment: .leading, spacing: 16) {
            DisclosureGroup("Coverage, privacy & list sources") { coverageDetails.padding(.top, 12) }
        }
        .font(.callout)
    }

    private var scheduleLimitReached: Bool {
        controller.configuration.scheduledSites.count >= ScheduledSiteBlock.maximumCount
    }

    private var scheduleGroups: [BlockingScheduleGroup] {
        BlockingScheduleGroup.grouping(controller.configuration.scheduledSites)
    }

    private var filterStatus: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "shield.lefthalf.filled")
                    .foregroundStyle(controller.enabled ? BrowserTheme.palette.brand : BrowserTheme.palette.mutedForeground)
                VStack(alignment: .leading, spacing: 4) {
                    Text(!controller.ready ? "Website blocking" : controller.enabled ? "Blocking on" : "Blocking off")
                        .font(.callout.weight(.semibold))
                    Text(controller.nativeRulesMatch && !controller.busy ? "Rules synced with macOS" : controller.status)
                        .font(.caption).foregroundStyle(BrowserTheme.palette.mutedForeground)
                }
                Spacer(minLength: 8)
                if controller.busy { ProgressView().controlSize(.small) }
                if controller.extensionBundled {
                    Toggle("Website blocking", isOn: Binding(get: { controller.enabled }, set: { controller.setEnabled($0) }))
                        .toggleStyle(.switch).tint(BrowserTheme.palette.brand).labelsHidden()
                        .disabled(controller.busy || !controller.ready || controller.pendingApproval)
                        .accessibilityIdentifier("website-blocking-switch")
                }
            }
            if controller.showsRuleDeliveryRetry {
                Button("Retry sync") { controller.sync() }
                    .disabled(controller.busy || controller.pendingApproval)
            } else if filterNeedsRefresh {
                Button("Refresh status") { controller.refresh() }.disabled(controller.busy)
            }
            DisclosureGroup("Check protection", isExpanded: $showProtectionCheck) {
                TimelineView(.everyMinute) { _ in
                    TimelineView(.explicit(breakUpdates)) { _ in protectionCheckBand.padding(.top, 10) }
                }
            }
            .font(.callout)
            DisclosureGroup("Filter settings") {
                HStack(spacing: 8) {
                    if !filterNeedsRefresh {
                        Button("Refresh status") { controller.refresh() }.disabled(controller.busy)
                    }
                    if let onExplain {
                        Button("Explain protection", systemImage: "sparkle") { onExplain(controller.status) }
                    }
                }
                .padding(.top, 10)
            }
            .font(.callout)
            if !controller.extensionBundled {
                Text("Rules are saved locally. This build needs the signed network filter before it can block connections.")
                    .font(.caption).foregroundStyle(BrowserTheme.palette.mutedForeground)
            }
            ForEach(warnings, id: \.self) { warning in
                Text(warning).font(.callout).foregroundStyle(BrowserTheme.palette.destructive).textSelection(.enabled)
            }
            if !controller.nativeRecoveryNote.isEmpty {
                Text(controller.nativeRecoveryNote).font(.callout).foregroundStyle(BrowserTheme.palette.mutedForeground)
            }
        }
    }

    private var filterNeedsRefresh: Bool {
        !controller.loadError.isEmpty || !controller.error.isEmpty
    }

    private var warnings: [String] {
        var result: [String] = []
        for value in [controller.error, controller.loadError, controller.nativeRepairWarning] where !value.isEmpty {
            if !result.contains(value) { result.append(value) }
        }
        return result
    }

    private var websiteRules: some View {
        VStack(alignment: .leading, spacing: 10) {
            SMSectionHeader("Website rules", size: 20)
            let config = controller.configuration
            if !controller.ready {
                Text(controller.loadError.isEmpty ? "Loading saved rules…" : "Saved rules could not load.")
                    .font(.callout).foregroundStyle(BrowserTheme.palette.mutedForeground)
            } else {
                Text(controller.enabled
                    ? "Changes sync automatically. Other rules can still block the same site."
                    : "Changes are saved for the next time you turn blocking on.")
                    .font(.callout).foregroundStyle(BrowserTheme.palette.mutedForeground)
                ForEach(config.visibleSites.sorted { $0.value < $1.value }, id: \.self) { host in
                    websiteRow(host.value, icon: "globe") {
                        RulePauseControl(controller: controller, rule: .site(host), name: host.value,
                                         edit: { editor = .website(host) })
                    }
                }
                ForEach(BlockingCategory.allCases.filter { config.categories.contains($0) && !config.removedDefaults.contains(.category($0)) }, id: \.self) { category in
                    websiteRow(category.title, icon: "shield") {
                        RulePauseControl(controller: controller, rule: .category(category), name: category.title)
                    }
                }
                if !config.removedDefaults.isEmpty {
                    Menu("Restore a default rule") {
                        ForEach(CommittedBlockingRules.protectedSites.sorted { $0.value < $1.value }, id: \.self) { host in
                            if config.removedDefaults.contains(.site(host)) {
                                Button(host.value) { controller.setPause(.site(host), until: nil) }
                            }
                        }
                        ForEach(BlockingCategory.allCases, id: \.self) { category in
                            if config.removedDefaults.contains(.category(category)) {
                                Button(category.title) { controller.setPause(.category(category), until: nil) }
                            }
                        }
                    }.fixedSize().disabled(controller.busy || controller.pendingApproval)
                }
            }
        }
    }

    private func websiteRow<Accessory: View>(_ title: String, icon: String,
                                             @ViewBuilder accessory: () -> Accessory) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 12))
                .foregroundStyle(BrowserTheme.secondaryInk).frame(width: 18)
            Text(title).font(.callout.weight(.medium))
            Spacer(minLength: 16)
            accessory()
        }
        .textSelection(.enabled)
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) { Rectangle().fill(BrowserTheme.divider).frame(height: 1) }
    }

    private var coverageDetails: some View {
        SMCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("How domain protection works").font(.headline)
                Text("The filter checks domain names supplied by macOS without inspecting page content or looking up categories online. Connections without an identifiable domain, including IP-only and local app connections, pass through. Existing connections may continue until closed.")
                Text("The filter applies to identifiable connections in regular and private windows, and other apps. It does not save visited domains, URLs or a blocked-visit log.")
                Text("Sites missing from the category lists, and adult content on shared sites, may remain accessible. Unidentified destinations are allowed so ordinary networking keeps working. Encrypted DNS, browser networking, VPNs and connection reuse can limit coverage.")
                Text("A device administrator can disable or remove the system extension through macOS or Recovery. These operating-system controls remain available.")
                Text("Cross-browser protection has not been verified on this Mac. Saved rule changes are sent to macOS when the filter is configured. Delivery and enforcement require runtime verification.")
                Divider()
                Text("Schedules follow this Mac’s local clock and time zone. Days identify the start of a window; overnight windows end the following day. After adding a rule, close and reopen existing tabs or connections so the filter can track them. Active scheduled connections are checked every second.")
                Text("macOS will ask you to approve the system extension and network filter when enabling it. If new rules cannot load, the running filter keeps its last valid rules. If it restarts without valid rules, only its built-in website rules are available until valid rules load.")
                Divider()
                Text("Bundled lists: ShadowWhisperer/BlockLists · snapshot d2f4083 · Unlicense. Both complete lists stay on this Mac and do not update automatically.")
                ForEach(BlockingCategory.allCases.filter { controller.configuration.categories.contains($0) }, id: \.self) { category in
                    Text("\(category.title): \((controller.configuration.lists[category]?.count ?? 0).formatted()) domains")
                }
            }
        }
        .foregroundStyle(BrowserTheme.secondaryInk)
    }

    private var protectionCheckBand: some View {
        SMCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("Only when you click Check protection, the app sends one HTTPS HEAD request to each destination below. These hosts receive your IP address and standard connection metadata. No browsing history is read or sent; responses are not saved.")
                    .font(.callout).foregroundStyle(BrowserTheme.palette.mutedForeground)
                ForEach(ProtectionCheckTarget.allCases) { target in
                    HStack {
                        Text(target.rawValue).font(.callout.monospaced())
                        Text(target.isProtected ? "Protected sample" : "Allowed control")
                            .font(.caption).foregroundStyle(BrowserTheme.palette.mutedForeground)
                        Spacer()
                        Text(protectionCheck.observations[target]?.label ?? (protectionCheck.isRunning ? "Checking…" : "—"))
                            .font(.caption).foregroundStyle(BrowserTheme.palette.mutedForeground)
                    }
                }
                if controller.configuration.blocks(hostname: ProtectionCheckTarget.allowed.rawValue, outgoing: true) {
                    Text("Your rules block example.com. The allowed control will be inconclusive.")
                        .font(.callout).foregroundStyle(BrowserTheme.palette.mutedForeground)
                }
                if hasPausedSample {
                    Text("Turn on the sample sites to check protection. Use Restore a default rule for any you removed.")
                        .font(.callout).foregroundStyle(BrowserTheme.palette.mutedForeground)
                }
                HStack {
                    Button("Check protection") {
                        protectionCheck.start(configuration: controller.configuration, eligible: canCheckProtection)
                    }.disabled(!canCheckProtection || protectionCheck.isRunning)
                    if protectionCheck.isRunning {
                        ProgressView().controlSize(.small)
                        Button("Cancel") { protectionCheck.cancel() }
                    }
                }
                protectionCheckResult
                Text("A failed request never proves blocking. This checks requests from this app. Other browsers and private windows require separate checks. Results can change as rules, connections and networks change.")
                    .font(.caption).foregroundStyle(BrowserTheme.palette.mutedForeground)
            }
        }
    }

    private var breakUpdates: [Date] {
        let now = Date()
        return [now] + controller.configuration.pauses.values.filter { $0 > now && $0 != .distantFuture }.sorted()
    }

    private var hasPausedSample: Bool {
        controller.ready && ProtectionCheckTarget.allCases.contains {
            $0.isProtected && !controller.configuration.blocks(hostname: $0.rawValue, outgoing: true)
        }
    }

    private var canCheckProtection: Bool {
        controller.nativeRulesMatch && !hasPausedSample && controller.ready && !controller.busy && controller.enabled && controller.extensionBundled
    }

    @ViewBuilder private var protectionCheckResult: some View {
        switch protectionCheck.state {
        case .idle:
            if controller.enabled && !controller.nativeRulesMatch {
                Text("Check protection is unavailable until macOS confirms the saved rules.")
                    .font(.callout).foregroundStyle(BrowserTheme.palette.mutedForeground)
            } else if !canCheckProtection && !hasPausedSample {
                Text("Enable the bundled protected filter before checking.")
                    .font(.callout).foregroundStyle(BrowserTheme.palette.mutedForeground)
            }
        case .running:
            Text("Checking four destinations · up to 8 seconds")
                .font(.callout).foregroundStyle(BrowserTheme.palette.mutedForeground)
        case .finished(let report):
            Text(report.summary).font(.callout)
                .foregroundStyle(report.assessment == .protectedReachable ? BrowserTheme.palette.destructive : BrowserTheme.palette.mutedForeground)
            Text("Checked \(report.checkedAt.formatted(date: .abbreviated, time: .standard))")
                .font(.caption).foregroundStyle(BrowserTheme.palette.mutedForeground)
        case .cancelled:
            Text("Check cancelled. No conclusion was recorded.")
                .font(.callout).foregroundStyle(BrowserTheme.palette.mutedForeground)
        case .stale:
            Text("The previous check is stale. Run a new check for current observations.")
                .font(.callout).foregroundStyle(BrowserTheme.palette.mutedForeground)
        }
    }

}

private struct BlockingWebsiteSheet: View {
    @ObservedObject var controller: BlockingController
    let original: BlockingHostname?
    @Environment(\.dismiss) private var dismiss
    @State private var website: String
    @State private var submission = BlockingRuleSubmission<BlockingHostname>.idle
    @FocusState private var websiteFocused: Bool

    init(controller: BlockingController, original: BlockingHostname? = nil) {
        self.controller = controller
        self.original = original
        _website = State(initialValue: original?.value ?? "")
    }

    private var replacement: BlockingHostname? {
        WebsiteRuleInput.hostname(website)
    }

    private var saved: Set<BlockingHostname> { controller.configuration.visibleSites }

    private var canSave: Bool {
        guard let replacement else { return false }
        return controller.ready && !controller.busy && !submission.isSaving
            && (original.map { saved.contains($0) } ?? true) && !saved.contains(replacement)
    }

    private var validationMessage: String? {
        if let original, !saved.contains(original) { return "This rule changed. Reopen it to edit the latest version." }
        guard let replacement else { return "Enter a domain or an HTTP(S) link." }
        if replacement != original && saved.contains(replacement) { return "This website is already saved." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SMSectionHeader(original == nil ? "Block website" : "Edit website", size: 22)
            TextField("Website domain", text: $website, prompt: Text("Domain or website link"))
                .textFieldStyle(.roundedBorder)
                .focused($websiteFocused)
                .disabled(submission.isSaving)
            Text(validationMessage ?? "Blocks \(replacement?.value ?? "") and its subdomains.")
                .font(.callout).foregroundStyle(BrowserTheme.palette.mutedForeground)
            if let message = submission.error {
                Text(message).font(.callout).foregroundStyle(BrowserTheme.palette.destructive)
            }
            HStack {
                if submission.isSaving {
                    ProgressView().controlSize(.small)
                    Text("Saving website…").font(.callout).foregroundStyle(BrowserTheme.palette.mutedForeground)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(submission.isSaving)
                Button(original == nil ? "Block website" : "Save changes", action: save)
                    .buttonStyle(SMMacButtonStyle(.primary))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(24)
        .frame(width: 440)
        .background(BrowserTheme.palette.background)
        .browserTheme(BrowserTheme.palette)
        .buttonStyle(SMMacButtonStyle(.secondary))
        .interactiveDismissDisabled(submission.isSaving)
        .onAppear { websiteFocused = true }
        .onChange(of: saved) { _, _ in resolveSave() }
        .onChange(of: controller.busy) { _, busy in if !busy { resolveSave() } }
    }

    private func save() {
        guard canSave, let replacement else { return }
        submission = .saving(replacement)
        let accepted = original.map { controller.editSite($0, replacement: replacement) }
            ?? controller.addSite(replacement.value)
        if !accepted {
            submission = .failed("The website could not be saved. Refresh the filter status and try again.")
        }
    }

    private func resolveSave() {
        if submission.resolve(saved: saved, busy: controller.busy, error: controller.error, replacing: original) {
            dismiss()
        }
    }
}

struct RulePauseControl: View {
    @ObservedObject var controller: BlockingController
    let rule: BlockingRule
    let name: String
    var edit: (() -> Void)?
    @State private var confirmingRemoval = false

    var body: some View {
        let now = Date()
        let end = controller.configuration.pauseEnd(for: rule, at: now)
        TimelineView(.explicit([now] + (end.flatMap { $0 == .distantFuture ? nil : [$0] } ?? []))) { context in
            let pause = controller.configuration.pauseEnd(for: rule, at: context.date)
            HStack(spacing: 10) {
                if controller.enabled && !controller.busy && controller.pauseUnconfirmed {
                    Text("Unconfirmed").font(.caption).foregroundStyle(.orange)
                } else if let pause, pause != .distantFuture {
                    Text("Off until \(pause.formatted(date: .omitted, time: .shortened))")
                        .font(.caption).foregroundStyle(BrowserTheme.palette.mutedForeground)
                }
                Menu {
                    if let edit { Button("Edit website…", action: edit) }
                    if pause != nil { Button("Resume blocking") { controller.setPause(rule, until: nil) } }
                    Menu("Pause for") {
                        ForEach([5, 15, 30, 60], id: \.self) { minutes in
                            Button("\(minutes) minutes") {
                                controller.setPause(rule, until: Date().addingTimeInterval(Double(minutes * 60)))
                            }
                        }
                    }
                    Divider()
                    Button("Remove rule…", role: .destructive) { confirmingRemoval = true }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Options for \(name)")
                .confirmationDialog("Remove this rule for \(name)?", isPresented: $confirmingRemoval) {
                    Button("Remove rule", role: .destructive) { controller.removeRule(rule) }
                }
                Toggle("Block \(name)", isOn: Binding(get: { pause == nil }, set: { active in
                    controller.setPause(rule, until: active ? nil : .distantFuture)
                }))
                .toggleStyle(.switch).tint(BrowserTheme.palette.brand).controlSize(.small).labelsHidden()
            }
        }
        .disabled(controller.busy || !controller.ready || controller.pendingApproval)
    }
}
