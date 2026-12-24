import SwiftUI
import SaaSMakerUI

func space(_ value: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
}

extension CleanupSummary.Category {
    var tint: Color {
        switch CleanupGroup(rawValue: id) {
        case .packages: .mint
        case .builds: .orange
        case .dependencies: .cyan
        case .fleet: .teal
        case .images: .pink
        case .evidence: .green
        default: .blue
        }
    }
    var icon: String {
        switch CleanupGroup(rawValue: id) {
        case .packages: "shippingbox"
        case .builds: "hammer"
        case .dependencies: "square.stack.3d.up"
        case .fleet: "arrow.triangle.branch"
        case .images: "desktopcomputer"
        case .evidence: "photo.stack"
        default: "doc.on.doc"
        }
    }
}

@MainActor public struct SmartCleanupView: View {
    @ObservedObject private var smart: SmartCleanup
    @ObservedObject private var model: ExplorerModel
    @ObservedObject private var survey: DiskSurvey
    private let openFolder: () -> Void
    @State private var tab = "Overview"
    @State private var diskFocus: SpaceKind?
    @State private var review: Review?
    @State private var added = false
    @State private var confirmedFolder: LargeStorageEntry?
    private let details: () -> Void
    private var summary: CleanupSummary { smart.summary }
    private var ready: Int64 { smart.rows.filter(\.inBatch).reduce(0) { $0 + $1.bytes } }
    private var used: Double { 1 - Double(summary.freeBytes) / Double(max(1, summary.totalBytes)) }
    private var cached: Bool { smart.rows.isEmpty && !summary.categories.isEmpty }
    struct Review: Identifiable {
        let id = UUID()
        let title: String
        let rows: [CleanupRow]
        let plan: UUID?
        let combined: Bool
    }

    public init(session: StorageWorkspaceSession, openFolder: @escaping () -> Void = {}, details: @escaping () -> Void) {
        _survey = ObservedObject(wrappedValue: session.survey)
        self.openFolder = openFolder
        _smart = ObservedObject(wrappedValue: session.smart)
        _model = ObservedObject(wrappedValue: session.model)
        self.details = details
    }

    public var body: some View {
        GeometryReader { bounds in content(compact: bounds.size.width < 700) }
            .environment(\.smPalette, Ember.palette)
            .foregroundStyle(Ember.palette.foreground)
            .background(Ember.canvas)
            .tint(Ember.accent)
            .environment(\.colorScheme, .dark)
    }

    private func content(compact: Bool) -> some View {
        let header = compact ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        return VStack(alignment: .leading, spacing: 16) {
            header {
                Text("Smart Cleanup").font(.system(size: 32, weight: .semibold)).tracking(-0.8)
                if !compact { Spacer() }
                HStack {
                Picker("View", selection: $tab) {
                    ForEach(["Overview", "Disk", "Map", "Activity"], id: \.self) { Text($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 350)
                Menu {
                    Button("Advanced cleanup…", action: details)
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("More options")
                Button("Refresh", systemImage: "arrow.clockwise") { smart.scan(force: true); survey.load(model.currentExcludedFolders, force: true) }
                    .labelStyle(.iconOnly).disabled(!model.canStartDeveloperCleanup || smart.maintaining)
                }
            }
            if tab != "Overview" { capacity(compact: compact) }
            if !smart.folders.paths.isEmpty {
                HStack {
                    Label("\(smart.folders.paths.count) added to Cleanup", systemImage: "folder.badge.plus")
                    Spacer()
                    Button("Review added…") { smart.reviewing = true; added = true }
                        .disabled(smart.maintaining || smart.reviewing)
                }
            }
            if let notice = smart.notice ?? model.developerCleanupError {
                Text(notice).foregroundStyle(.secondary).lineLimit(2).help(notice)
            }
            if tab == "Overview" {
                overview(compact: compact)
                footer
            } else if tab == "Activity" { activity }
            else {
                HStack {
                    Text("Storage breakdown").font(.title3.bold())
                    Spacer()
                    if summary.scanning {
                        ProgressView().controlSize(.small)
                        Text(cached ? "Checking last scan…" : model.culpritScanStage?.detail ?? "Checking large files…")
                            .lineLimit(1).foregroundStyle(.secondary)
                        Button("Stop checks") {
                            if model.measuringCulprits { model.freezeCleanupReview() }
                            model.cancelCulpritInventory()
                        }
                    } else if model.busy { Text(model.progress).lineLimit(1) }
                    else if cached { Text("Last scan · Refresh to review").foregroundStyle(.secondary) }
                }
                if survey.scanning || survey.error != nil || survey.result == nil {
                    HStack {
                        if survey.scanning {
                            ProgressView().controlSize(.small)
                            Text("Measuring disk · " + survey.count.formatted() + " files")
                            Button("Stop disk scan") { survey.stop() }.buttonStyle(.link)
                        } else {
                            Text(survey.error ?? "Disk scan paused")
                            Button("Scan disk") { survey.load(model.currentExcludedFolders, force: true) }
                        }
                    }.font(.callout).foregroundStyle(.secondary)
                }
                if let disk = survey.result {
                    DiskSpaceTable(disk: disk, survey: survey, compact: compact, rows: smart.rows, unchecked: smart.unchecked, map: tab == "Map", folders: $smart.folders, initialKind: diskFocus) { path in
                        survey.folder = path
                        openFolder()
                    } review: { title, rows in
                        guard !smart.maintaining, !smart.reviewing else { return }
                        model.holdCleanupReview()
                        smart.reviewing = true
                        review = Review(title: title, rows: rows, plan: smart.rowPlanID, combined: false)
                    }
                } else if summary.categories.isEmpty {
                    if survey.includesPersonal { stopPersonalMeasurement }
                    Spacer()
                } else {
                    if survey.includesPersonal { stopPersonalMeasurement }
                    Text("Cleanup candidates so far").foregroundStyle(.secondary)
                    candidateList
                }
                footer
            }
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { smart.enter(); survey.load(model.currentExcludedFolders) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshExcludedFolders()
            survey.load(model.currentExcludedFolders)
        }
        .onChange(of: tab) { _, next in if next != "Disk" { diskFocus = nil } }
        .onChange(of: model.excludedFolders) { _, paths in survey.load(paths) }
        .onChange(of: smart.needsExclusionRefresh) { _, pending in
            if pending {
                survey.load(model.currentExcludedFolders)
                smart.resumeAfterExclusionChange()
            }
        }
        .onChange(of: smart.maintaining) { _, active in
            if !active { smart.resumeAfterExclusionChange() }
        }
        .onChange(of: model.busy) { _, busy in
            if !busy { smart.resumeAfterExclusionChange() }
            if !busy && model.developerCleanupOutcome != nil && !smart.maintaining && !smart.reviewing {
                smart.scan(force: true, keepNotice: true)
                survey.load(model.currentExcludedFolders, force: true)
            }
        }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(900)) } catch { return }
                if !smart.reviewing && !model.measuringCulpritInventory { smart.scan(); survey.load(model.currentExcludedFolders) }
            }
        }
        .sheet(isPresented: $added, onDismiss: finishAddedReview) {
            AddedFoldersSheet(smart: smart, model: model, survey: survey) { confirmedFolder = $0 }
        }
        .sheet(item: $review, onDismiss: { smart.endReview() }) { snapshot in
            CleanupSheet(review: snapshot, model: model, smart: smart, survey: survey, details: details) {
                model.releaseCleanupReview()
                show(nil)
            }.id(snapshot.id)
        }
    }

    private func overview(compact: Bool) -> some View {
        let total = survey.result?.total ?? summary.totalBytes
        let free = survey.result?.free ?? summary.freeBytes
        let selection = smart.quickSelection
        let bytes = selection.reduce(Int64.zero) { $0 + $1.bytes }
        let snapshot = smart.rowPlanID
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        return VStack(alignment: .leading, spacing: 16) {
            layout {
                if total > 0 {
                    Text(space(free) + " free").fontWeight(.semibold) + Text(" of " + space(total)).foregroundColor(.secondary)
                }
                if !compact { Spacer() }
                if summary.scanning || survey.scanning {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(survey.scanning ? "Measuring disk · " + survey.count.formatted() + " files"
                            : model.culpritScanStage?.detail ?? "Checking storage…").lineLimit(1)
                        Button("Stop checks") {
                            if model.measuringCulprits { model.freezeCleanupReview() }
                            if summary.scanning || model.measuringCulpritInventory { model.cancelCulpritInventory() }
                            survey.stop()
                        }.buttonStyle(.link)
                    }
                } else if model.busy { Text(model.progress).lineLimit(1) }
            }
            if let error = survey.error {
                Text(error).foregroundStyle(.secondary).lineLimit(2).help(error)
            }
            CleanupOverview(survey: survey, inspect: { kind in diskFocus = kind; tab = "Disk" },
                            categories: summary.categories, cached: cached, scanning: summary.scanning,
                            interrupted: model.culpritInventoryCancelled,
                            disabled: !model.canEditCleanupReview || smart.maintaining || smart.reviewing,
                            breakdown: CleanupRow.breakdown(smart.rows, unchecked: smart.unchecked),
                            inspectAction: inspectAction, review: show) {
                if !cached {
                    VStack(alignment: .leading, spacing: 8) {
                        Button(model.measuringCulprits ? "Checking files…" : bytes > 0 ? "Clean now" : "Nothing selected", role: .destructive) {
                            smart.cleanNow(selection, snapshot: snapshot)
                        }.buttonStyle(SMMacButtonStyle(.primary))
                            .disabled(model.measuringCulprits || bytes == 0 || !model.canEditCleanupReview || smart.maintaining || smart.reviewing)
                        Text("Permanently deletes selected idle caches and build files.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if ready > 0 {
                            Button("Edit selection…") { show(nil) }.buttonStyle(.link)
                                .disabled(!model.canEditCleanupReview || smart.maintaining || smart.reviewing)
                        }
                    }
                }
            }
        }
    }

    private func finishAddedReview() {
        guard let file = confirmedFolder else { smart.endReview(); return }
        confirmedFolder = nil
        Task {
            defer { smart.endReview() }
            do {
                try await model.trashLargeItem(file)
                let removed = DiskBreakdown.root + file.id
                smart.folders.moved(removed)
                if survey.folder == removed || survey.folder.hasPrefix(removed + "/") {
                    survey.folder = DiskBreakdown.root
                }
                survey.result = nil
                smart.notice = file.title + " moved to Trash"
                survey.rescan()
            } catch { smart.notice = "Folder kept · " + error.localizedDescription }
        }
    }

    private var stopPersonalMeasurement: some View {
        Button("Stop including personal folders when access is limited") { survey.setPersonalMeasurement(false) }
            .buttonStyle(.link).font(.caption)
    }

    private func capacity(compact: Bool) -> some View {
        let selection = smart.quickSelection
        let bytes = selection.reduce(Int64.zero) { $0 + $1.bytes }
        let snapshot = smart.rowPlanID
        let layout = compact ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 24))
        let info = compact ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        let actions = compact ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 6))
        let total = survey.result?.total ?? summary.totalBytes
        let free = survey.result?.free ?? summary.freeBytes
        return layout {
            VStack(alignment: .leading, spacing: 9) {
                info {
                    Text(total > 0 ? space(max(0, total - free)) + " used" : "Measuring capacity…").font(.title2.bold())
                    if !compact { Spacer() }
                    Text(total > 0 ? space(free) + " free of " + space(total) : "").foregroundStyle(.secondary)
                }
                if let disk = survey.result { DiskMeter(survey: survey, disk: disk) }
                else { ProgressView(value: min(1, max(0, used))) }
                Text("Clean now permanently deletes verified idle caches and build files. Review dependencies and worktrees separately.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            actions {
                Button(model.measuringCulprits ? "Checking storage…" : bytes > 0 ? "Clean now · \(space(bytes))" : "Nothing ready", role: .destructive) {
                    smart.cleanNow(selection, snapshot: snapshot)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(model.measuringCulprits || bytes == 0)
                .help("Permanently delete verified idle caches and build files.")
                Button("Edit selection…") { show(nil) }.buttonStyle(.link)
            }.disabled(ready == 0 || !model.canEditCleanupReview || smart.maintaining)
        }.padding(18).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
    }

    private var footer: some View {
        HStack {
            let inventory = model.culpritInventory
            if let text = inventory?.errors.first {
                Text(text).lineLimit(2).help(text)
            } else if let skipped = inventory?.skippedProtectedRoots, !skipped.isEmpty {
                Text("Skipped protected folders · " + skipped.joined(separator: ", ")).lineLimit(1)
            } else if let last = summary.history.first {
                Text("Last cleanup · " + delta(last.changeBytes))
            } else { Text("Eligible sizes are estimates. Activity shows the actual disk change.") }
            Spacer()
            Button(summary.autoEnabled ? "Auto cleanup on" : "Auto cleanup off") { tab = "Activity" }
                .buttonStyle(.link)
        }.font(.callout).foregroundStyle(.secondary)
    }

    private func row(_ category: CleanupSummary.Category) -> some View {
        HStack(spacing: 14) {
            Image(systemName: category.icon).font(.title3).foregroundStyle(category.tint)
                .frame(width: 36, height: 36).background(category.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text(category.title).font(.headline)
                HStack(spacing: 6) {
                    Text("\(category.count) " + (category.count == 1 ? "item" : "items"))
                    if !cached && !summary.scanning, let old = smart.previous.first(where: { $0.id == category.id }),
                       category.bytes > old.bytes { Text("+\(space(category.bytes - old.bytes))").foregroundStyle(.orange) }
                }.font(.callout).foregroundStyle(.secondary)
            }.frame(width: 175, alignment: .leading)
            GeometryReader { proxy in
                Capsule().fill(.quaternary)
                Capsule().fill(category.tint).frame(width: max(2, proxy.size.width * Double(category.bytes) / Double(max(1, summary.categories.first?.bytes ?? 1))))
            }.frame(height: 6)
            Text(space(category.bytes)).font(.headline.monospacedDigit()).frame(width: 92, alignment: .trailing)
            VStack(alignment: .trailing, spacing: 2) {
                if cached { Text("Cached") }
                else if category.readyBytes > 0 {
                    Text(space(category.readyBytes)).monospacedDigit().foregroundStyle(.mint)
                    Text("eligible").font(.caption)
                } else if category.id == "evidence" || (category.id == "fleet" && category.status == "review" && !smart.rows.contains { $0.group == .fleet && $0.item != nil }) {
                    let media = smart.rows.filter { $0.group.rawValue == category.id && $0.trashable }.reduce(Int64(0)) { $0 + $1.bytes }
                    Text(media > 0 ? space(media) : "Protected")
                    if media > 0 { Text("to Trash").font(.caption) }
                } else { Text(category.status.capitalized) }
            }.foregroundStyle(.secondary).frame(width: 90, alignment: .trailing)
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }.padding(.vertical, 12).contentShape(Rectangle())
    }

    private var candidateList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(summary.categories) { category in
                    Button { show(category) } label: { row(category) }
                        .buttonStyle(.plain).disabled(cached || smart.maintaining)
                    Divider()
                }
            }
        }
    }

    private func inspectAction(_ action: CleanupAction) {
        guard !smart.maintaining, !smart.reviewing else { return }
        let rows = smart.rows.filter { $0.action(unchecked: smart.unchecked) == action }
        guard !rows.isEmpty else { return }
        model.holdCleanupReview()
        smart.reviewing = true
        review = Review(title: action == .clean ? "Selected for Clean now" : action.rawValue,
                        rows: rows, plan: smart.rowPlanID, combined: false)
    }

    private func show(_ category: CleanupSummary.Category?) {
        smart.refresh()
        let rows = smart.rows.filter { row in category.map { $0.id == row.group.rawValue } ?? row.inBatch }
        guard !rows.isEmpty else { return }
        if category == nil || rows.contains(where: { $0.item != nil }) { model.holdCleanupReview() }
        smart.reviewing = true
        review = Review(title: category?.title ?? "Review cleanup", rows: rows, plan: smart.rowPlanID, combined: category == nil)
    }

    private func delta(_ value: Int64) -> String {
        (value > 0 ? "+" : "") + space(value) + " free space"
    }

    private var activity: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Stepper("Disk usage target · \(summary.targetPercent)%", value: Binding(get: { summary.targetPercent },
                    set: { smart.configure(enabled: summary.autoEnabled, percent: $0) }), in: 50...95, step: 5)
                Toggle("Automatically clear idle caches", isOn: Binding(get: { summary.autoEnabled },
                    set: { smart.configure(enabled: $0, percent: summary.targetPercent) })).toggleStyle(.switch)
                Text("Every 15 minutes while the app is running, if your Mac has been idle for 15 minutes and usage exceeds the target, permanently clear idle npm, pip and Go caches. Downloads and builds may take longer next time.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Divider()
                Text("Cleanup history").font(.title3.bold())
                Text("Changes in free space across the disk include other apps’ activity. Trash still occupies space.").foregroundStyle(.secondary)
                if summary.history.isEmpty { Text("No measured cleanups yet.") }
                ForEach(summary.history.indices, id: \.self) { index in
                    let receipt = summary.history[index]
                    HStack {
                        Text((try? Date(receipt.date, strategy: .iso8601))?.formatted() ?? receipt.date)
                        Text("· \(receipt.items) cleaned").foregroundStyle(.secondary)
                        Spacer()
                        Text(delta(receipt.changeBytes)).bold()
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct CleanupSheet: View {
    let review: SmartCleanupView.Review
    @ObservedObject var model: ExplorerModel
    @ObservedObject var smart: SmartCleanup
    let survey: DiskSurvey
    let details: () -> Void
    let updateChoices: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection = Set<String>()
    @State private var trash: LargeStorageEntry?
    @State private var focused: LargeStorageEntry?
    private var workspaces: Bool { !review.combined && !review.rows.isEmpty && review.rows.allSatisfy { $0.group == .fleet } }
    private var media: Bool { review.rows.allSatisfy { $0.group == .evidence } }
    @State private var query = ""
    @State private var message: String?

    private var batchControls: some View {
        HStack(spacing: 10) {
            ForEach([CleanupGroup.packages, .builds, .dependencies, .fleet], id: \.self) { group in
                let entries = review.rows.filter { $0.group == group }
                if !entries.isEmpty {
                    let ids = Set(entries.map(\.id))
                    let count = selection.intersection(ids).count
                    Button {
                        if count == ids.count { selection.subtract(ids) }
                        else { selection.formUnion(ids) }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Image(systemName: count == 0 ? "circle" : count == ids.count ? "checkmark.circle.fill" : "minus.circle.fill")
                                    .foregroundStyle(count == 0 ? Color.secondary : .mint)
                                Text(group == .fleet ? "Worktrees" : group == .dependencies ? "Dependencies" : group == .builds ? "Builds" : "Caches")
                                    .font(.headline)
                            }
                            Text(space(entries.reduce(0) { $0 + $1.bytes })).font(.title3.bold())
                            Text("\(count) of \(ids.count) selected").font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                            .background(count == 0 ? Color.white.opacity(0.055) : Color.mint.opacity(0.1),
                                        in: RoundedRectangle(cornerRadius: 10))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    private var selected: [CleanupRow] { review.rows.filter { selection.contains($0.id) } }
    private var selectedBytes: Int64 { selected.reduce(0) { $0 + $1.bytes } }

    @ViewBuilder private var reviewControls: some View {
        Text("Review local changes before including dependencies or workspaces.")
            .font(.callout).foregroundStyle(.secondary)
        if selected.contains(where: { $0.group == .fleet }) {
            Text("Selected worktrees and their ignored build outputs will be permanently removed. Git branches stay intact.")
                .font(.callout.bold()).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        if model.pendingReview != nil {
            Button("Review newer scan results and reset selection", action: updateChoices)
                .buttonStyle(.link)
        } else if smart.summary.scanning {
            Text("Still scanning. Your current selection stays fixed.").font(.caption).foregroundStyle(.secondary)
        }
        let separate = smart.rows.compactMap(\.file).filter { $0.vm != nil || $0.knownKind == .uv }
        if !separate.isEmpty {
            HStack {
                Text("Review separately").foregroundStyle(.secondary)
                ForEach(separate) { file in
                    Button((file.vm == nil ? "Python cache" : "Stopped VM") + " · " + space(file.bytes)) { focused = file }
                        .help(file.explanation)
                }
            }
        }
    }

    private var filtered: [CleanupRow] {
        query.isEmpty ? review.rows : review.rows.filter { $0.id.localizedCaseInsensitiveContains(query) || $0.title.localizedCaseInsensitiveContains(query) || ($0.reason?.localizedCaseInsensitiveContains(query) ?? false) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(review.title).font(.title.bold())
                Text(space(review.rows.reduce(Int64.zero) { $0 + $1.bytes })).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(SMMacButtonStyle(.secondary))
            }
            if review.rows.allSatisfy({ $0.action(unchecked: []) == .trash }) {
                Text("Moving files to Trash keeps them recoverable. Space is released when they are permanently removed.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if workspaces {
                WorkspaceBreakdownView(rows: review.rows, selection: $selection) { trash = $0 }
            } else {
                if review.combined {
                    batchControls
                    reviewControls
                }
                TextField("Filter by name, path or reason", text: $query).textFieldStyle(.roundedBorder)
                if review.rows.contains(where: { $0.item != nil || (media && $0.trashable) }) {
                    HStack {
                        if !review.combined && Set(review.rows.map(\.group)).count > 1 {
                            Menu("Select group") {
                                ForEach(CleanupGroup.allCases, id: \.self) { group in
                                    let candidates = filtered.filter { $0.group == group && $0.item != nil }
                                    if !candidates.isEmpty {
                                        Button(group.title + " · " + space(candidates.reduce(0) { $0 + $1.bytes })) {
                                            selection.formUnion(candidates.map(\.id))
                                        }
                                    }
                                }
                            }.fixedSize()
                        } else {
                            Button(query.isEmpty ? "Select eligible" : "Select matching") {
                                selection.formUnion(filtered.filter { $0.item != nil || (media && $0.trashable) }.map(\.id))
                            }
                        }
                        Button("Clear") { selection.removeAll() }
                        Spacer()
                        Text("\(selection.count) selected · \(space(selected.reduce(0) { $0 + $1.bytes }))")
                    }
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(filtered) { row in
                            HStack {
                                if row.item != nil || (media && row.trashable) {
                                    Toggle(row.title, isOn: Binding(get: { selection.contains(row.id) }, set: {
                                        if $0 { selection.insert(row.id) } else { selection.remove(row.id) }
                                    })).toggleStyle(.checkbox).labelsHidden()
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(row.title).bold().lineLimit(1)
                                    Text((row.id as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).help(row.id)
                                    if let reason = row.reason { Text(reason).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                                }
                                Spacer()
                                Text(space(row.bytes)).monospacedDigit()
                                Button("Reveal", systemImage: "folder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.id)])
                                }.labelStyle(.iconOnly)
                                if row.file?.vm != nil || row.file?.knownKind == .uv {
                                    Button("Review…") { focused = row.file }
                                } else if row.trashable && !media {
                                    Button("Trash…") { trash = row.file }
                                }
                            }
                            Divider()
                        }
                    }
                }
            }
            if let message { Text(message).foregroundStyle(.orange) }
            if !selected.isEmpty && media {
                Text("Check the selected evidence before moving it to Trash. Restore from Trash if needed.")
            } else if !selected.isEmpty && review.combined {
                Text("Permanent deletion skips Trash. The total includes selections hidden by filters.").foregroundStyle(.secondary)
            } else if workspaces && !selected.isEmpty {
                Text("Permanently removes the selected workspaces and their ignored files. Git branches stay intact.")
                    .foregroundStyle(Ember.accent)
            } else if !selected.isEmpty {
                Text("Permanent deletion skips Trash. Packages may need reinstalling and builds may need recompiling. Selected worktrees are removed from disk.").foregroundStyle(.secondary)
            }
            HStack {
                Button("Advanced cleanup…") { dismiss(); details() }.buttonStyle(.link)
                Spacer()
                if !selected.isEmpty && media {
                    Button("Move \(selection.count) to Trash", role: .destructive) {
                        let files = selected.compactMap(\.file)
                        dismiss()
                        Task {
                            await smart.trashMedia(files)
                            survey.result = nil
                            survey.rescan()
                        }
                    }.disabled(!model.canEditCleanupReview)
                } else if !selected.isEmpty {
                    Button("Permanently delete \(space(selected.reduce(0) { $0 + $1.bytes }))", role: .destructive) { clean() }
                        .disabled(!model.canEditCleanupReview)
                }
            }
        }.padding(22).frame(width: workspaces ? 840 : 700, height: workspaces ? 580 : review.combined ? 640 : 540)
        .background(Ember.canvas)
        .environment(\.smPalette, Ember.palette)
        .environment(\.colorScheme, .dark)
        .tint(Ember.accent)
        .onAppear {
            selection = Set(review.rows.filter { $0.quickClean && !smart.unchecked.contains($0.id) }.map(\.id))
        }
        .onDisappear {
            smart.rememberChoices(review.rows, selected: selection)
        }
        .sheet(item: $focused) { file in
            if file.vm != nil {
                LargeStorageReviewSheet(presentation: .virtualMachine(file), onScan: { _ in }).environmentObject(model)
            } else {
                UVCacheReviewSheet(entry: file).environmentObject(model)
            }
        }
        .alert("Move to Trash?", isPresented: Binding(get: { trash != nil }, set: { if !$0 { trash = nil } }), presenting: trash) { file in
            Button("Move to Trash", role: .destructive) {
                dismiss()
                Task {
                    do {
                        guard await ExplorerModel.waitForCleanupConfirmation() else { throw CocoaError(.userCancelled) }
                        try await model.trashLargeItem(file)
                        survey.result = nil
                        survey.rescan()
                        smart.notice = "Moved to Trash. Space is released when the item is permanently removed."
                    } catch { smart.notice = "Kept · " + error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { file in
            if let batch = file.trashBatch {
                Text("\(batch.count) reviewed items in \(file.id) will move to Trash. Other contents stay in place. Empty Trash to free space.")
            } else {
                Text(file.id + "\nThis will still occupy disk space.")
            }
        }
    }

    private func clean() {
        guard let plan = model.developerCleanupPlan, model.canEditCleanupReview,
              let ids = CleanupRow.selectionIDs(selected, in: plan, snapshot: review.plan) else {
            message = "Results changed. Reopen the group to check the latest selection."
            return
        }
        model.setDeveloperCleanupSelection(ids, planID: plan.id, fromReview: false)
        model.setDeveloperCleanupDeletesPermanently(true, planID: plan.id)
        guard model.confirmDeveloperCleanup(planID: plan.id, ids: ids, permanently: true) else {
            message = model.developerCleanupError ?? "Cleanup could not start. Refresh your selection."
            return
        }
        smart.notice = nil
        dismiss()
    }
}
