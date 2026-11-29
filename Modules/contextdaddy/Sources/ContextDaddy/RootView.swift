import AppKit
import ContextCore
import SwiftUI
import SaaSMakerUI

struct RootView: View {
    @Environment(ContextDaddyModel.self) private var model
    /// Disable automatic refresh for a supplied, already-loaded preview model.
    var refreshOnAppear = true
    var embedded = false
    var onExplainUsage: ((String) -> Void)? = nil

    /// Supplied only by the isolated native review host.
    var memorySnapshot: MemoryInventory?
    var memoryManager = MemoryDocumentManager()
    var memorySelection: MemoryEntry?

    var body: some View {
        if embedded {
            content.contextTheme(DaddyTheme.palette, setsWindowAppearance: false)
        } else {
            content.smWorkspaceWindowChrome().contextTheme(DaddyTheme.palette).toolbar(.hidden, for: .windowToolbar)
        }
    }

    private var content: some View {
        GeometryReader { viewport in
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    if !embedded {
                    SMWorkspaceSidebar(width: 198) {
                        BrandMark()
                    } navigation: {
                        ForEach(AppSection.allCases.filter { $0 != .projects }) { section in
                            SMWorkspaceNavigationItem(section.label.capitalized, systemImage: section.icon,
                                isSelected: model.section == section && !model.evidenceOpen) {
                                model.show(section)
                            }
                        }
                        Rectangle().fill(DaddyTheme.line).frame(height: 1).padding(.vertical, 16)
                        Text("WORKSPACE")
                            .font(DaddyTheme.type(10, .medium)).tracking(1.3)
                            .foregroundStyle(DaddyTheme.muted).padding(.horizontal, 11).padding(.bottom, 6)
                        SMWorkspaceNavigationItem("Project files", systemImage: "folder",
                            isSelected: model.section == .projects && !model.evidenceOpen) { model.show(.projects) }
                        SMWorkspaceNavigationItem("Diagnostics", systemImage: "checkmark.shield",
                            isSelected: model.evidenceOpen) { model.showEvidence(.diagnostics) }
                            .accessibilityLabel(model.configurationHealth.issues.isEmpty ? "Diagnostics"
                                : "Diagnostics, \(model.configurationHealth.issues.count) configuration \(model.configurationHealth.issues.count == 1 ? "issue" : "issues")")
                        if !model.configurationHealth.issues.isEmpty {
                            Text("\(model.configurationHealth.issues.count.formatted()) configuration \(model.configurationHealth.issues.count == 1 ? "issue" : "issues")")
                                .font(DaddyTheme.type(11)).foregroundStyle(model.configurationHealth.errorCount > 0 ? DaddyTheme.coral : DaddyTheme.amber)
                                .padding(.leading, 40).padding(.top, 2)
                                .accessibilityHidden(true)
                        }
                    } footer: {
                        PrivacyFooter()
                    }
                    }
                    VStack(spacing: 0) {
                        if !embedded {
                            SMWorkspaceScopeBar(pageTitle, systemImage: pageIcon, detail: "Local to this Mac") { EmptyView() }
                        }
                        Group {
                            if model.evidenceOpen {
                                SourcesHubView()
                            } else {
                                switch model.section ?? .overview {
                                case .overview: LiveRunsView(onExplain: onExplainUsage)
                                case .skills: SkillsLedgerView()
                                case .memory: MemoryLibraryView(snapshot: memorySnapshot, manager: memoryManager, initialSelection: memorySelection)
                                case .projects: ProjectsContextView()
                                case .telemetry: TelemetryView()
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                HStack(spacing: 8) {
                    if !embedded {
                        Label("Private by design. Changes stay in your control.", systemImage: "lock.shield")
                    } else if !model.configurationHealth.issues.isEmpty {
                        Button {
                            model.showEvidence(.diagnostics)
                        } label: {
                            Label("\(model.configurationHealth.issues.count.formatted()) configuration \(model.configurationHealth.issues.count == 1 ? "issue" : "issues")", systemImage: "exclamationmark.triangle")
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(model.configurationHealth.errorCount > 0 ? DaddyTheme.coral : DaddyTheme.amber)
                    }
                    Spacer(minLength: 12)
                    if model.isLoading { ProgressView().controlSize(.mini) }
                    Text(model.contextMenuStatus).lineLimit(1)
                }
                .font(DaddyTheme.type(10)).foregroundStyle(DaddyTheme.muted)
                .padding(.horizontal, 24).frame(height: 30)
                .overlay(alignment: .top) { Rectangle().fill(DaddyTheme.line).frame(height: 1) }
            }
            .frame(width: viewport.size.width, height: viewport.size.height)
        }
        .task { if refreshOnAppear && !ContextStartupCheck.enabled { await model.refresh() } }
        .font(DaddyTheme.type(14))
        .buttonStyle(SMMacButtonStyle())
    }

    private var pageTitle: String { model.evidenceOpen ? "Files & diagnostics" : (model.section ?? .overview).label.capitalized }
    private var pageIcon: String { model.evidenceOpen ? "checkmark.shield" : (model.section ?? .overview).icon }
}

private struct BrandMark: View {
    var body: some View {
        HStack(spacing: 9) {
            ContextDoodleArt(topic: .skills).frame(width: 32, height: 36)
            Text("contextdaddy")
                .font(DaddyTheme.type(16, .semibold)).tracking(-0.5)
                .foregroundStyle(DaddyTheme.ink).fixedSize()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityLabel("ContextDaddy")
    }
}

private struct PrivacyFooter: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Local & redacted", systemImage: "lock.shield")
                .font(DaddyTheme.type(11, .medium)).foregroundStyle(DaddyTheme.mint)
            Text("Discovery stays on this Mac. Document reads and changes are explicit.")
                .font(DaddyTheme.type(11)).foregroundStyle(DaddyTheme.muted)
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ScreenHeader: View {
    let eyebrow: String
    let title: String
    let subtitle: String
    let art: ContextDoodleTopic
    var hero = false
    var compact = false

    var body: some View {
        Group {
            if compact {
                compactHeader
            } else {
                ViewThatFits(in: .horizontal) {
                    horizontalHeader
                    compactHeader
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var horizontalHeader: some View {
        HStack(alignment: .center, spacing: 28) {
            headerText(size: 30)
            Spacer(minLength: 16)
            if hero {
                ContextHeroArt().frame(width: 174, height: 96)
            } else {
                ContextDoodleArt(topic: art).frame(width: 88, height: 88)
            }
        }
    }

    private var compactHeader: some View {
        HStack(alignment: .top, spacing: 18) {
            headerText(size: 28)
            Spacer(minLength: 8)
            ContextDoodleArt(topic: art).frame(width: 64, height: 64)
        }
    }

    private func headerText(size: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if !eyebrow.isEmpty {
                Text(eyebrow.uppercased()).font(DaddyTheme.type(10, .medium))
                    .tracking(1.2).foregroundStyle(DaddyTheme.mint)
            }
            Text(title.prefix(1).uppercased() + title.dropFirst())
                .font(DaddyTheme.heading(size)).tracking(-0.7)
                .foregroundStyle(DaddyTheme.ink).fixedSize(horizontal: false, vertical: true)
            Text(subtitle).font(DaddyTheme.type(13)).foregroundStyle(DaddyTheme.muted)
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

}

struct LiveRunsView: View {
    var onExplain: ((String) -> Void)? = nil
    var body: some View { FocusDeskView(onExplain: onExplain) }
}

struct SourcesHubView: View {
    @Environment(ContextDaddyModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if model.evidenceOpen {
                    Button {
                        model.evidenceOpen = false
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                }
                ContextModeToggle(
                    title: "View", selection: $model.sourcesMode,
                    choices: SourcesMode.allCases.map { ContextChoice($0, $0.rawValue) }
                )
                .frame(maxWidth: 300)
                Spacer(minLength: 8)
                Button {
                    Task { await model.refresh() }
                } label: {
                    Label(model.isLoading ? "Refreshing…" : model.sourcesMode == .diagnostics ? "Recheck setup" : "Refresh inventory", systemImage: "arrow.clockwise")
                }
                .disabled(model.isLoading)
            }
            .padding(.horizontal, 32)
            .padding(.top, 16)
            .padding(.bottom, 5)
            if model.sourcesMode == .inventory {
                SourceInventoryView()
            } else {
                CoverageView()
            }
        }
    }
}

struct SkillsLedgerView: View {
    @Environment(ContextDaddyModel.self) private var model

    var body: some View { content }

    @ViewBuilder private var content: some View {
        @Bindable var model = model
        if model.skillsMode == .plugins {
            PluginInventoryView()
        } else if model.skillsMode == .cleanup {
            SkillCleanupWorkbench()
        } else if model.skillsMode == .library {
            SkillLibraryView()
        } else {
        GeometryReader { proxy in
            let compact = proxy.size.height < 720 || proxy.size.width < 850
            ScrollView {
                VStack(alignment: .leading, spacing: compact ? 11 : 16) {
                ScreenHeader(
                    eyebrow: model.skillsMode == .ledger ? "Skill access" : "Decision support",
                    title: model.skillsMode == .ledger ? "Can \(model.selectedRuntime.rawValue) use these skills?" : "Redundancy review",
                    subtitle: model.skillsMode == .ledger
                        ? "See what \(model.selectedRuntime.rawValue) may load automatically, what you invoke manually, and what it cannot discover."
                        : "Evidence-ranked consolidation candidates across agents, with false-positive boundaries left visible.",
                    art: .skills,
                    compact: compact
                )
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        skillsModePicker
                        Spacer()
                        inventoryTimestamp
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        skillsModePicker
                        inventoryTimestamp
                    }
                }
                if model.skillsMode == .ledger {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            runtimePicker
                            Spacer()
                        }
                        runtimePicker
                    }
                    SkillsGovernanceView(
                        runtime: model.selectedRuntime,
                        summary: model.governanceSummary,
                        sharing: model.sharingSummary,
                        selectedFilter: model.filter,
                        selectFilter: { model.filter = model.filter == $0 ? .all : $0 },
                        compact: compact
                    )
                    if let reviewCount = model.redundancySummary?.reviewCount, reviewCount > 0 {
                        Button {
                            model.skillsMode = .redundancy
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: "sparkle.magnifyingglass")
                                Text("Review \(reviewCount.formatted()) evidence-backed skill opportunities")
                                Spacer()
                                Image(systemName: "arrow.right")
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DaddyTheme.mint)
                            .padding(12)
                            .background(DaddyTheme.mint.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(DaddyTheme.mint.opacity(0.2)))
                        }
                        .buttonStyle(.plain)
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            skillSearch
                            policyPicker
                            Spacer(minLength: 8)
                            matchCount
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            skillSearch
                            HStack(spacing: 10) {
                                policyPicker
                                Spacer(minLength: 8)
                                matchCount
                            }
                        }
                    }
                    LazyVStack(spacing: 8) {
                        ForEach(model.visibleSkills) { skill in SkillRow(skill: skill, selectedRuntime: model.selectedRuntime) }
                        if model.visibleSkills.isEmpty {
                            ContentUnavailableView("No matching skills", systemImage: "square.stack.3d.up.slash", description: Text(model.isLoading ? "Scanning bounded local roots…" : "Change the search or policy filter."))
                                .padding(.top, 80)
                        }
                    }
                } else {
                    RedundancyReviewView(compact: compact)
                }
                }
                .padding(compact ? 24 : 32)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }
    }

    private var skillsModePicker: some View {
        ViewThatFits(in: .horizontal) {
            ContextModeToggle(
                title: "Skills view",
                selection: Bindable(model).skillsMode,
                choices: SkillsMode.allCases.map { ContextChoice($0, $0.rawValue) }
            )
            .frame(width: 680)
            ContextChoiceMenu(
                title: "Skills view",
                selection: Bindable(model).skillsMode,
                choices: SkillsMode.allCases.map { ContextChoice($0, $0.rawValue) },
                width: 260
            )
        }
    }

    private var runtimePicker: some View {
        ContextChoiceMenu(
            title: "Agent",
            selection: Bindable(model).selectedRuntime,
            choices: AgentRuntime.allCases.map { ContextChoice($0, $0.rawValue) },
            width: 180
        )
    }

    @ViewBuilder private var inventoryTimestamp: some View {
        if let generated = model.catalog?.generatedAt {
            Text("Inventory \(generated.formatted(date: .omitted, time: .shortened))")
                .font(.caption).foregroundStyle(DaddyTheme.muted)
        }
    }

    private var skillSearch: some View {
        TextField("Search skill, path, or description", text: Bindable(model).search)
            .textFieldStyle(.roundedBorder)
            .frame(minWidth: 220, maxWidth: 340)
    }

    private var policyPicker: some View {
        ContextChoiceMenu(
            title: "Status",
            selection: Bindable(model).filter,
            choices: SkillFilter.allCases.map { ContextChoice($0, $0.rawValue) },
            width: 170
        )
    }

    private var matchCount: some View {
        Text("\(model.visibleSkills.count) matching · \(model.selectedRuntime.rawValue)")
            .font(.caption).foregroundStyle(DaddyTheme.muted)
            .fixedSize()
    }
}

private struct SkillRow: View {
    let skill: SkillRecord
    let selectedRuntime: AgentRuntime
    @State private var expanded = false

    var body: some View {
        Panel {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 14) {
                    Button { expanded.toggle() } label: {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").frame(width: 16)
                    }.buttonStyle(.plain).foregroundStyle(DaddyTheme.muted)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(skill.name).font(.headline)
                        Text(skill.description).font(.caption).foregroundStyle(DaddyTheme.muted).lineLimit(expanded ? 4 : 1)
                        HStack(spacing: 6) {
                            Text(skill.exposures.first?.source ?? "Unknown source")
                            Text("·")
                            Text(abbreviated(skill.id)).lineLimit(1).truncationMode(.middle)
                        }
                        .font(.caption2.monospaced()).foregroundStyle(DaddyTheme.muted.opacity(0.8))
                    }
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: skill.logicalBytes, countStyle: .file)).font(.caption.monospacedDigit()).foregroundStyle(DaddyTheme.muted)
                    if skill.hasDefinitionConflict {
                        Text("\(skill.definitionConflictCount) definitions").font(.caption2.weight(.semibold)).foregroundStyle(DaddyTheme.amber)
                    }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(skill.policies) { policy in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(policy.runtime.rawValue)
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                                .foregroundStyle(policy.runtime == selectedRuntime ? DaddyTheme.mint : DaddyTheme.muted)
                            PolicyBadge(policy: policy)
                        }
                        .padding(5)
                        .background(policy.runtime == selectedRuntime ? DaddyTheme.mint.opacity(0.07) : .clear, in: RoundedRectangle(cornerRadius: 7))
                    }
                }
                Text("\(skill.exposures.count) exposure\(skill.exposures.count == 1 ? "" : "s")")
                    .font(.caption2).foregroundStyle(DaddyTheme.muted)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                if expanded {
                    Divider().overlay(DaddyTheme.line)
                    ForEach(skill.policies) { policy in
                        ViewThatFits(in: .horizontal) {
                            policyDetail(policy, compact: false)
                            policyDetail(policy, compact: true)
                        }
                    }
                    ForEach(skill.exposures) { exposure in
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                Image(systemName: "link").foregroundStyle(DaddyTheme.blue)
                                Text(exposure.logicalPath).font(.caption.monospaced()).textSelection(.enabled)
                                Spacer()
                                Text(exposure.source).font(.caption2).foregroundStyle(DaddyTheme.muted)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Label(exposure.logicalPath, systemImage: "link")
                                    .font(.caption.monospaced()).foregroundStyle(DaddyTheme.blue).textSelection(.enabled)
                                Text(exposure.source).font(.caption2).foregroundStyle(DaddyTheme.muted)
                            }
                        }
                    }
                }
            }
        }
    }

    private func policyDetail(_ policy: SkillRuntimePolicy, compact: Bool) -> some View {
        Group {
            if compact {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        policyName(policy)
                        Spacer()
                        EvidenceBadge(quality: policy.evidence)
                    }
                    policyReason(policy)
                    invocationButton(policy)
                }
            } else {
                HStack(alignment: .firstTextBaseline) {
                    policyName(policy)
                    policyReason(policy)
                    Spacer()
                    invocationButton(policy)
                    EvidenceBadge(quality: policy.evidence)
                }
            }
        }
    }

    private func policyName(_ policy: SkillRuntimePolicy) -> some View {
        Text(policy.runtime.rawValue)
            .frame(width: 54, alignment: .leading)
            .font(.caption.weight(.semibold))
            .foregroundStyle(policy.runtime == selectedRuntime ? DaddyTheme.mint : .primary)
    }

    private func policyReason(_ policy: SkillRuntimePolicy) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(policy.reason).font(.caption).foregroundStyle(DaddyTheme.muted)
            if policy.runtime == selectedRuntime, !policy.isExposed {
                Text("Expected root: \(expectedRoot(for: policy.runtime))")
                    .font(.caption2.monospaced()).foregroundStyle(DaddyTheme.muted)
                    .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder private func invocationButton(_ policy: SkillRuntimePolicy) -> some View {
        if policy.runtime == selectedRuntime,
           policy.isExposed,
           policy.mode != .modelOnly,
           policy.mode != .disabled {
            Button {
                copy(policy.invocation)
            } label: {
                Label(policy.invocation, systemImage: "doc.on.doc")
            }
            .buttonStyle(SMMacButtonStyle())
            .help("Copy the exact \(policy.runtime.rawValue) invocation")
        }
    }

    private func abbreviated(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    private func expectedRoot(for runtime: AgentRuntime) -> String {
        switch runtime {
        case .codex: "~/.codex/skills or ~/.agents/skills"
        case .claude: "~/.claude/skills"
        case .cursor: "~/.cursor/skills"
        case .devin: "~/.config/devin/skills"
        case .grok: "~/.grok/skills"
        }
    }
}

struct CoverageView: View {
    @Environment(ContextDaddyModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ScreenHeader(eyebrow: "Read-only setup review", title: "Diagnostics",
                    subtitle: "Find broken agent setup, see its impact, and copy a fix to your agent.", art: .cleanup)
                HStack {
                    Label(model.discoveryStatus, systemImage: model.isLoading ? "arrow.triangle.2.circlepath" : model.discoveryReport == nil ? "questionmark.circle" : "checkmark.circle")
                        .font(.caption).foregroundStyle(model.isLoading ? DaddyTheme.blue : DaddyTheme.muted)
                    Spacer()
                    Button("add folder…", systemImage: "folder.badge.plus", action: addFolders).accessibilityLabel("Add folder…")
                }
                if model.isLoading {
                    RefreshContinuityBanner(started: model.loadStarted, hasPreviousResults: model.discoveryReport != nil)
                }
                AgentDiagnosticsView()
                if let catalog = model.catalog {
                    DisclosureGroup("Scan coverage and evidence") {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(minimum: 120), spacing: 10), count: 4),
                        spacing: 10
                    ) {
                        fact("Physical skills", "\(catalog.physicalSkillCount)")
                        fact("Exposures", "\(catalog.exposureCount)")
                        fact("Visited entries", "\(catalog.coverage.visitedEntries)")
                        fact("Coverage", catalog.coverage.isPartial ? "Partial" : "Complete")
                        fact("Projects", "\(model.projects.count)")
                        fact("Unreadable", "\(catalog.coverage.unreadableCount)")
                        fact("Links skipped", "\(catalog.coverage.skippedLinks)")
                        fact("Roots", "\(catalog.coverage.roots.count)")
                    }
                    Panel {
                        VStack(alignment: .leading, spacing: 10) {
                            SMDisplay("scanned roots", size: 13).accessibilityLabel("Scanned roots")
                            ForEach(catalog.coverage.roots, id: \.self) { root in
                                Label(root, systemImage: "folder").font(.caption.monospaced()).foregroundStyle(DaddyTheme.muted).textSelection(.enabled)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Panel {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    SMDisplay("added folders", size: 13).accessibilityLabel("Added folders")
                                    Text("Persisted locally and included in future bounded discovery runs.")
                                        .font(.caption).foregroundStyle(DaddyTheme.muted)
                                }
                                Spacer()
                                if model.extraRoots.isEmpty { Text("None").font(.caption).foregroundStyle(DaddyTheme.muted) }
                            }
                            ForEach(model.extraRoots, id: \.self) { path in
                                HStack {
                                    Label(path, systemImage: "folder.badge.plus").font(.caption.monospaced())
                                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                                    Spacer()
                                    Button("remove") {
                                        model.removeExtraRoot(path)
                                        Task { await model.refresh() }
                                    }.accessibilityLabel("Remove").controlSize(.small)
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Panel {
                        VStack(alignment: .leading, spacing: 10) {
                            SMDisplay("coverage notes", size: 13).accessibilityLabel("Coverage notes")
                            let notes = catalog.coverage.notes + catalog.coverage.limitReasons
                            if notes.isEmpty {
                                Label("No discovery limits were reported.", systemImage: "checkmark.circle.fill")
                                    .font(.caption).foregroundStyle(DaddyTheme.mint)
                            }
                            ForEach(notes, id: \.self) { note in
                                Label(note, systemImage: "info.circle").font(.caption).foregroundStyle(DaddyTheme.muted)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Panel {
                        VStack(alignment: .leading, spacing: 12) {
                            SMDisplay("runtime evidence boundaries", size: 13).accessibilityLabel("Runtime evidence boundaries")
                            adapter("Codex", "Prometheus aggregates + Tempo sessions + named skill injection", .measured)
                            adapter("Claude", "OTEL metrics when routed to the collector; tool/API events not yet verified", .partial)
                            adapter("Cursor", "Skills and rules discovered; run telemetry unavailable", .partial)
                            adapter("Devin", "Indexed local usage history; live OTEL unavailable", .partial)
                            adapter("Grok", "Local skill exposure only", .partial)
                            Divider().overlay(DaddyTheme.line)
                            Text("Discovery reads bounded metadata. Text bodies are read only when you explicitly preview an eligible file. MCP configuration bodies, prompts, responses, commands, credentials, and tool results are not inventoried.")
                                .font(.caption).foregroundStyle(DaddyTheme.muted).fixedSize(horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    }
                } else if model.isLoading {
                    ProgressView("Scanning bounded local roots…").padding(40)
                } else {
                    Text("Use Recheck setup to scan supported local configuration.").font(.caption).foregroundStyle(DaddyTheme.muted)
                }
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        Panel(padding: 12) { VStack(alignment: .leading, spacing: 3) { Text(value).font(.title3.bold()); Text(label).font(.caption).foregroundStyle(DaddyTheme.muted) }.frame(maxWidth: .infinity, alignment: .leading) }
    }

    private func adapter(_ name: String, _ detail: String, _ quality: EvidenceQuality) -> some View {
        HStack {
            Text(name).font(.subheadline.weight(.semibold)).frame(width: 70, alignment: .leading)
            Text(detail).font(.caption).foregroundStyle(DaddyTheme.muted)
            Spacer()
            EvidenceBadge(quality: quality)
        }
    }

    private func addFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.message = "Choose project folders to include in bounded context discovery."
        guard panel.runModal() == .OK else { return }
        model.addExtraRoots(panel.urls)
        Task { await model.refresh() }
    }
}
