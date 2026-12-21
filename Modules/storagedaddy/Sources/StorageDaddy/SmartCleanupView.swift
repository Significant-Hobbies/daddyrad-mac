import SwiftUI

private func space(_ value: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
}

private extension CleanupSummary.Category {
    var tint: Color {
        switch CleanupGroup(rawValue: id) {
        case .packages: .mint
        case .builds: .orange
        case .dependencies: .cyan
        case .fleet: .indigo
        case .images: .pink
        case .evidence: .purple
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
    @State private var tab = "List"
    @State private var review: Review?
    private let details: () -> Void
    private var summary: CleanupSummary { smart.summary }
    private var ready: Int64 { smart.rows.filter(\.recommended).reduce(0) { $0 + $1.bytes } }
    private var used: Double { 1 - Double(summary.freeBytes) / Double(max(1, summary.totalBytes)) }
    private var cached: Bool { smart.rows.isEmpty && !summary.categories.isEmpty }
    struct Review: Identifiable {
        let id = UUID()
        let title: String
        let rows: [CleanupRow]
        let plan: UUID?
    }

    public init(session: StorageWorkspaceSession, details: @escaping () -> Void) {
        _smart = ObservedObject(wrappedValue: session.smart)
        _model = ObservedObject(wrappedValue: session.model)
        self.details = details
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Smart Cleanup").font(.largeTitle.bold())
                Spacer()
                Picker("View", selection: $tab) {
                    ForEach(["List", "Map", "Activity"], id: \.self) { Text($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(width: 218)
                Button("Refresh", systemImage: "arrow.clockwise") { smart.scan(force: true) }
                    .labelStyle(.iconOnly).disabled(!model.canStartDeveloperCleanup || smart.maintaining)
            }
            capacity
            if let notice = smart.notice ?? model.developerCleanupError {
                Text(notice).foregroundStyle(.secondary).lineLimit(2).help(notice)
            }
            if tab == "Activity" { activity }
            else {
                HStack {
                    Text("What’s taking space").font(.title3.bold())
                    Spacer()
                    if summary.scanning {
                        ProgressView().controlSize(.small)
                        Text(cached ? "Checking last scan…" : "Scanning…").foregroundStyle(.secondary)
                        Button("Stop") {
                            if model.measuringCulprits { model.freezeCleanupReview() }
                            model.cancelCulpritInventory()
                        }
                    } else if model.busy { Text(model.progress).lineLimit(1) }
                    else if cached { Text("Last scan · Refresh to review").foregroundStyle(.secondary) }
                    else { Button("Detailed review", action: details) }
                }
                if summary.categories.isEmpty {
                    ContentUnavailableView(summary.scanning ? "Measuring storage" : "No results yet",
                        systemImage: "internaldrive", description: Text(summary.scanning ? "Results appear as they’re measured." : "Refresh or open Detailed review to check your folders."))
                } else {
                    ScrollView {
                        if tab == "Map" { map.frame(height: 245) }
                        LazyVStack(spacing: 0) {
                            ForEach(summary.categories) { category in
                                Button { show(category) } label: { row(category) }
                                    .buttonStyle(.plain).disabled(cached || smart.maintaining)
                                Divider()
                            }
                        }
                    }
                }
                footer
            }
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { smart.scan() }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(900)) } catch { return }
                if !smart.reviewing && !model.measuringCulpritInventory { smart.scan() }
            }
        }
        .sheet(item: $review, onDismiss: { smart.reviewing = false }) { snapshot in
            CleanupSheet(review: snapshot, model: model, smart: smart, details: details)
        }
    }

    private var capacity: some View {
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .firstTextBaseline) {
                    Text(space(summary.freeBytes) + " free").font(.title2.bold())
                    Spacer()
                    Text(used.formatted(.percent.precision(.fractionLength(0))) + " used").foregroundStyle(.secondary)
                }
                GeometryReader { proxy in
                    Capsule().fill(.quaternary)
                    Capsule().fill(Color.blue).frame(width: proxy.size.width * used)
                    Rectangle().fill(.primary).frame(width: 2, height: 14).offset(x: proxy.size.width * Double(summary.targetPercent) / 100, y: -3)
                }.frame(height: 8)
                let gap = summary.totalBytes - summary.freeBytes - summary.totalBytes * Int64(summary.targetPercent) / 100
                Text(gap > 0 ? "\(space(gap)) to reach \(summary.targetPercent)% used" : "Within your \(summary.targetPercent)% target")
                    .foregroundStyle(.secondary)
            }
            Button(ready > 0 ? "Review \(space(ready))" : "Review caches") {
                show(nil)
            }.buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(ready == 0 || !model.canEditCleanupReview || smart.maintaining)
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
            } else { Text("Only idle download and Go caches are preselected.") }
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
            Text(cached ? "Cached" : category.status.capitalized)
                .foregroundStyle(category.readyBytes > 0 && !cached ? Color.mint : .secondary).frame(width: 72)
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }.padding(.vertical, 12).contentShape(Rectangle())
    }

    private var map: some View {
        GeometryReader { proxy in
            let categories = summary.categories
            let tiles = SquarifiedMap.layout(weights: categories.map { Double($0.bytes) }, in: CGRect(origin: .zero, size: proxy.size))
            ForEach(tiles.indices, id: \.self) { i in
                let tile = tiles[i]
                let category = categories[i]
                Button { show(category) } label: {
                    RoundedRectangle(cornerRadius: 9).fill(category.tint.opacity(0.78))
                        .overlay {
                            if tile.width > 76 && tile.height > 48 {
                                VStack {
                                    Text(category.title).lineLimit(2)
                                    Text(space(category.bytes)).bold()
                                }.foregroundStyle(.black).padding(5)
                            }
                        }.frame(width: max(0, tile.width - 4), height: max(0, tile.height - 4)).clipped()
                }.buttonStyle(.plain).position(x: tile.midX, y: tile.midY)
                    .help(category.title + " · " + space(category.bytes)).disabled(cached || smart.maintaining)
            }
        }
    }

    private func show(_ category: CleanupSummary.Category?) {
        let rows = smart.rows.filter { row in category.map { $0.id == row.group.rawValue } ?? row.recommended }
        guard !rows.isEmpty else { return }
        smart.reviewing = true
        review = Review(title: category?.title ?? "Recommended caches", rows: rows, plan: model.developerCleanupPlan?.id)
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
    let details: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection = Set<String>()
    @State private var trash: LargeStorageEntry?
    @State private var focused: LargeStorageEntry?
    private var media: Bool { review.rows.first?.group == .evidence }
    @State private var query = ""
    @State private var message: String?

    private var selected: [CleanupRow] { review.rows.filter { selection.contains($0.id) } }
    private var filtered: [CleanupRow] {
        query.isEmpty ? review.rows : review.rows.filter { $0.id.localizedCaseInsensitiveContains(query) || $0.title.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(review.title).font(.title.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            TextField("Filter by name or path", text: $query)
            if review.rows.contains(where: { $0.item != nil || (media && $0.trashable) }) {
                HStack {
                    Button("Select eligible") { selection.formUnion(filtered.filter { $0.item != nil || (media && $0.trashable) }.map(\.id)) }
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
            if let message { Text(message).foregroundStyle(.orange) }
            if !selected.isEmpty && media {
                Text("Check the selected evidence before moving it to Trash. Restore from Trash if needed.")
            } else if !selected.isEmpty {
                Text("Permanent deletion skips Trash. Packages may need reinstalling and builds may need recompiling. Selected worktrees are removed from disk.").foregroundStyle(.secondary)
            }
            HStack {
                Button("Detailed review") { dismiss(); details() }
                Spacer()
                if !selected.isEmpty && media {
                    Button("Move \(selection.count) to Trash", role: .destructive) {
                        let files = selected.compactMap(\.file)
                        dismiss()
                        Task { await smart.trashMedia(files) }
                    }.disabled(!model.canEditCleanupReview)
                } else if !selected.isEmpty {
                    Button("Permanently delete \(space(selected.reduce(0) { $0 + $1.bytes }))", role: .destructive) { clean() }
                        .disabled(!model.canEditCleanupReview)
                }
            }
        }.padding(22).frame(width: 650, height: 510)
        .onAppear { selection = Set(review.rows.filter(\.recommended).map(\.id)) }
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
                        smart.notice = "Moved to Trash. Space is released when the item is permanently removed."
                    } catch { smart.notice = "Kept · " + error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { file in Text(file.id + "\nThis will still occupy disk space.") }
    }

    private func clean() {
        guard let plan = model.developerCleanupPlan, plan.id == review.plan, model.canEditCleanupReview else {
            message = "Results changed. Reopen the group to check the latest selection."
            return
        }
        let ids = Set(selected.compactMap { $0.item?.id })
        guard !ids.isEmpty, ids.count == selected.count else { return }
        model.setDeveloperCleanupSelection(ids, planID: plan.id)
        model.setDeveloperCleanupDeletesPermanently(true, planID: plan.id)
        model.confirmDeveloperCleanup(planID: plan.id, ids: ids, permanently: true)
        dismiss()
    }
}
