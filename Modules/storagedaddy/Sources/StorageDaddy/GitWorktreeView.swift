import AppKit
import DiskCore
import SaaSMakerUI
import SwiftUI

@MainActor
final class GitWorktreeReviewModel: ObservableObject {
    @Published var presented = false
    @Published private(set) var review: GitWorktreeReview?
    @Published private(set) var managed: FleetManagedCheckout.Preview?
    private var refreshOnClose = false
    @Published private(set) var working = false
    @Published private(set) var message: String?
    private let manager = GitWorktreeManager()
    private var task: Task<Void, Never>?
    private weak var explorer: ExplorerModel?

    func inspect(_ candidate: GitWorktreeCandidate, explorer: ExplorerModel, within sheet: NSWindow? = nil) {
        guard !working else { return }
        let interrupted = explorer.measuringCulprits
        guard explorer.storageOperationBlockReason(scheduled: false, allowingDiscovery: true, allowingAttachedSheet: sheet) == nil else { return }
        if interrupted { explorer.freezeCleanupReview() }
        self.explorer = explorer; explorer.busy = true
        review = nil; managed = nil; refreshOnClose = interrupted; message = nil; presented = true; working = true
        let exclusions = explorer.currentExcludedFolders
        task = Task {
            do {
                if FleetManagedCheckout.manages(candidate.url) {
                    managed = try await Task.detached(priority: .userInitiated) {
                        try FleetManagedCheckout.inspect(candidate, exclusions: exclusions)
                    }.value
                } else { review = try await manager.inspect(candidate: candidate, excludedFolders: exclusions) }
            }
            catch { message = error.localizedDescription }
            working = false; task = nil
        }
    }
    func remove() {
        guard !working, let explorer, review?.canRemove == true || managed?.eligible == true else { return }
        working = true
        let exclusions = explorer.currentExcludedFolders
        task = Task {
            do {
                if let managed {
                    try await Task.detached(priority: .userInitiated) { try FleetManagedCheckout.remove(managed, exclusions: exclusions) }.value
                } else if let review { try await manager.remove(reviewed: review, excludedFolders: exclusions) }
                refreshOnClose = true
                if let id = managed?.candidate.id ?? review?.candidate.id {
                    explorer.noteRemovedWorktrees([id])
                }
                self.review = nil; self.managed = nil
                message = "Worktree removed. Its branch remains in the repository. Rescan for current totals."
                explorer.progress = message!
            } catch { self.review = nil; self.managed = nil; message = error.localizedDescription }
            working = false; task = nil
        }
    }

    struct BatchResult {
        var removed: Set<String> = []
        var kept: [String: String] = [:]
        var cancelled = false
    }

    func removeSelected(_ candidates: [GitWorktreeCandidate], explorer: ExplorerModel) async -> BatchResult? {
        guard await ExplorerModel.waitForCleanupConfirmation(), !working, !candidates.isEmpty,
              explorer.storageOperationBlockReason(scheduled: false) == nil else { return nil }
        working = true
        explorer.busy = true
        defer { working = false; explorer.busy = false }
        var result = BatchResult()
        for (index, candidate) in candidates.enumerated() {
            guard !Task.isCancelled else { break }
            explorer.progress = "Checking worktree \(index + 1) of \(candidates.count)…"
            let exclusions = explorer.currentExcludedFolders
            do {
                if FleetManagedCheckout.manages(candidate.url) {
                    let checked = try await Task.detached(priority: .utility) {
                        try FleetManagedCheckout.inspect(candidate, exclusions: exclusions)
                    }.value
                    guard checked.eligible else {
                        result.kept[candidate.id] = checked.status
                        continue
                    }
                    try Task.checkCancellation()
                    let current = explorer.currentExcludedFolders
                    try await Task.detached(priority: .utility) {
                        try FleetManagedCheckout.remove(checked, exclusions: current)
                    }.value
                } else {
                    let checked = try await manager.inspect(candidate: candidate, excludedFolders: exclusions, requiringMerge: true)
                    guard checked.canRemove else {
                        result.kept[candidate.id] = checked.removalBlockers.joined(separator: " ")
                        continue
                    }
                    try Task.checkCancellation()
                    // Finish the current removal before honouring Stop on the next checkout.
                    let current = explorer.currentExcludedFolders
                    try await Task.detached(priority: .utility) { [manager] in
                        try await manager.remove(reviewed: checked, excludedFolders: current)
                    }.value
                }
                result.removed.insert(candidate.id)
            } catch is CancellationError { break }
            catch { result.kept[candidate.id] = error.localizedDescription }
        }
        result.cancelled = Task.isCancelled
        explorer.noteRemovedWorktrees(result.removed)
        explorer.progress = "\(result.removed.count) worktrees removed · \(result.kept.count) kept"
        return result
    }

    func close() {
        guard !working else { return }
        presented = false; review = nil; managed = nil; explorer?.busy = false
        if refreshOnClose, let explorer, let home = explorer.culpritSearchHome {
            explorer.dashboard.refresh()
            explorer.openSpaceTarget(explorer.spaceTarget, home: home, preservingSelection: true, rescan: true,
                                     measureReviewFolders: explorer.measuringReviewFolders)
        }
        explorer = nil
    }
}

struct GitWorktreeView: View {
    @EnvironmentObject private var m: ExplorerModel
    @StateObject private var reviewModel = GitWorktreeReviewModel()
    var includeFleet = false
    @State private var inventory: [GitWorktreeCandidate] = []
    @State private var checks: [String: Readiness] = [:]
    @State private var selected = Set<String>()
    @State private var confirming: [GitWorktreeCandidate]?
    @State private var outcome: GitWorktreeReviewModel.BatchResult?
    @State private var loading = false
    @State private var error: String?
    @State private var revision = 0
    @State private var paused = false
    @State private var filter = Filter.all

    private enum Filter: String, CaseIterable {
        case all = "All", ready = "Ready", kept = "Protected"
    }

    private enum Readiness: Sendable {
        case ready
        case kept(String)

        var isReady: Bool { if case .ready = self { return true }; return false }
        var message: String {
            switch self {
            case .ready: "Merged · ready to review"
            case .kept(let reason): reason
            }
        }
    }

    private struct InventoryInput: Equatable {
        let scanStarted: Date?
        let exclusions: [String]
        let revision: Int
        let paused: Bool
    }

    private var input: InventoryInput {
        InventoryInput(scanStarted: m.scan?.started, exclusions: m.currentExcludedFolders, revision: revision, paused: paused)
    }

    private var candidates: [GitWorktreeCandidate] {
        inventory.filter { !m.cleanedWorktreePaths.contains($0.id) }
            .sorted { $0.allocatedBytes == $1.allocatedBytes ? $0.id < $1.id : $0.allocatedBytes > $1.allocatedBytes }
    }

    private func readiness(_ candidate: GitWorktreeCandidate) -> Readiness? {
        if let kept = outcome?.kept[candidate.id] { return .kept(kept) }
        return checks[candidate.id]
    }

    private func total(_ candidates: [GitWorktreeCandidate]) -> String {
        let measured = candidates.filter { $0.allocatedBytes > 0 }
        if measured.isEmpty && !candidates.isEmpty { return "\(candidates.count) unmeasured" }
        let bytes = measured.reduce(Int64(0)) { sum, candidate in
            sum.addingReportingOverflow(candidate.allocatedBytes).overflow ? Int64.max : sum + candidate.allocatedBytes
        }
        let unavailable = candidates.count - measured.count
        return DiskFormat.bytes(bytes) + (unavailable == 0 ? "" : " · \(unavailable) unmeasured")
    }

    var body: some View {
        let rows = candidates
        let ready = rows.filter { readiness($0)?.isReady == true }
        let kept = rows.filter { readiness($0)?.isReady == false }
        let selection = ready.filter { selected.contains($0.id) }
        let displayed = switch filter {
        case .all: rows
        case .ready: ready
        case .kept: kept
        }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SMSectionHeader("Git worktrees", size: 22)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Menu("Scan folder") {
                    Button("Choose folder…") { m.chooseFolder(destination: .developer) }
                    if m.scan != nil { Button("Rescan folder", action: m.rescan) }
                }.disabled(loading || m.busy)
                if loading {
                    Button("Stop") { paused = true }
                } else {
                    Button("Refresh") { paused = false; revision += 1 }.disabled(m.busy)
                }
                Button("Remove selected…") { confirming = selection }
                    .disabled(selection.isEmpty || loading || m.busy)
            }
            Text(includeFleet ? "Fleet workspaces and linked Git worktrees in your scanned folder."
                              : "Linked Git worktrees in your scanned folder.")
                .font(.callout).foregroundStyle(Tints.secondaryText)
            if let scan = m.scan {
                Text("Scanned folder: \(StorageLabels.location(scan.rootPath)) · \(DiskFormat.bytes(scan.nodes.first?.allocatedBytes ?? 0)) in all files")
                    .font(.caption).foregroundStyle(Tints.secondaryText).lineLimit(1).truncationMode(.middle)
            }
            if !rows.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(rows.count) worktrees · \(total(rows))").font(.callout.weight(.medium))
                    Text("\(ready.count) ready · \(total(ready))   •   \(kept.count) protected · \(total(kept))")
                        .font(.caption).foregroundStyle(Tints.secondaryText)
                    let pending = rows.count - ready.count - kept.count
                    if pending > 0 {
                        Text("\(pending) awaiting an activity and Git check")
                            .font(.caption).foregroundStyle(Tints.secondaryText)
                    }
                    Text("Storage measured on disk. Shared blocks and snapshots can reduce the amount freed.")
                        .font(.caption).foregroundStyle(Tints.secondaryText)
                    HStack {
                        Picker("Show", selection: $filter) {
                            ForEach(Filter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden().fixedSize()
                        Spacer()
                        Button(selection.isEmpty ? "Select all ready" : "Clear selection") {
                            selected = selection.isEmpty ? Set(ready.map(\.id)) : []
                        }.disabled(ready.isEmpty || loading || m.busy)
                    }
                    if !selection.isEmpty {
                        Text("\(selection.count) selected · \(total(selection))").font(.caption.weight(.medium))
                    }
                }
            }
            if let error { Text(error).foregroundStyle(Tints.yellow) }
            if let outcome {
                Text((outcome.cancelled ? "Stopped · " : "") + "\(outcome.removed.count) removed · \(outcome.kept.count) kept")
                    .font(.callout.weight(.medium))
            }
            if !loading && rows.isEmpty { Text("No Git checkouts found in this scan.").foregroundStyle(Tints.secondaryText) }
            if !loading && !rows.isEmpty && displayed.isEmpty {
                Text(filter == .ready ? "No checked worktrees are ready to remove." : "No checked worktrees need protection.")
                    .foregroundStyle(Tints.secondaryText)
            }
            LazyVStack(spacing: 0) {
                ForEach(displayed) { candidate in
                    let check = readiness(candidate)
                    HStack(alignment: .top, spacing: 12) {
                        Toggle(isOn: Binding(get: { selected.contains(candidate.id) }, set: { enabled in
                            if enabled { selected.insert(candidate.id) } else { selected.remove(candidate.id) }
                        })) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(candidate.url.lastPathComponent).font(.callout.weight(.semibold))
                                Text(StorageLabels.location(candidate.id)).font(.caption).foregroundStyle(Tints.secondaryText)
                                    .lineLimit(1).truncationMode(.middle)
                                Text(check?.message ?? (loading ? "Checking activity and Git status…" : "Activity and Git status unchecked"))
                                    .font(.caption).foregroundStyle(Tints.secondaryText)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .toggleStyle(.checkbox)
                        .accessibilityLabel("Select " + candidate.url.lastPathComponent)
                        .help(candidate.id)
                        .disabled(check?.isReady != true || loading || m.busy)
                        Text(candidate.allocatedBytes > 0 ? DiskFormat.bytes(candidate.allocatedBytes) : (loading ? "Measuring…" : "Size unavailable"))
                            .monospacedDigit().font(.callout)
                    }
                    .padding(.vertical, 9).padding(.horizontal, 12)
                    .contentShape(Rectangle())
                    .contextMenu {
                        Button("Remove Worktree…", role: .destructive) { confirming = [candidate] }
                            .disabled(check?.isReady != true || loading || m.busy)
                        if FleetManagedCheckout.manages(candidate.url),
                           candidate.url.deletingLastPathComponent().lastPathComponent == "retired" {
                            Button("Review Fleet workspace…") { reviewModel.inspect(candidate, explorer: m) }
                                .disabled(loading || m.busy)
                        }
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([candidate.url])
                        }
                    }
                    Divider()
                }
            }.storagePanel()
        }
        .alert(confirming?.count == 1 ? "Remove this worktree?" : "Remove selected worktrees?", isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } }
        ), presenting: confirming) { candidates in
            Button("Check and Remove", role: .destructive) {
                m.worktreeRemovalTask = Task {
                    defer { m.worktreeRemovalTask = nil }
                    guard let result = await reviewModel.removeSelected(candidates, explorer: m) else {
                        error = m.storageOperationBlockReason(scheduled: false) ?? "Worktree cleanup could not start."
                        return
                    }
                    selected.subtract(candidates.map(\.id))
                    outcome = result
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { candidates in
            let selection = candidates.count == 1 ? candidates[0].id : "\(candidates.count) selected worktrees"
            Text("\(selection)\n\nGit checks for active use, local changes and unique commits. It permanently removes eligible checkouts and their ignored files. Branches stay in the repository.")
        }
        .sheet(isPresented: $reviewModel.presented) {
            GitWorktreeReviewSheet(model: reviewModel)
        }
        .task(id: input) { await discover(input) }
    }

    private func discover(_ request: InventoryInput) async {
        guard !request.paused else { loading = false; return }
        loading = true; error = nil; outcome = nil; checks = [:]
        defer { if input == request { loading = false } }
        let scan = m.scan
        let existing = m.developerCleanupPlan?.idleWorktrees ?? []
        let includeFleet = includeFleet
        let worker = Task.detached(priority: .utility) {
            let scanned = try scan.map { try GitWorktreeManager.discover(in: $0, linkedOnly: true) } ?? []
            let fleet = includeFleet ? try FleetManagedCheckout.inventory(
                home: FileManager.default.homeDirectoryForCurrentUser, exclusions: request.exclusions
            ) : []
            var paths = Set<String>()
            let excluded = FolderExclusions(paths: request.exclusions)
            return (scanned + existing + fleet).filter {
                !excluded.contains($0.id) && paths.insert($0.id).inserted
            }
        }
        do {
            let found = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            guard input == request else { return }
            inventory = found
            selected.removeAll()
            let removed = m.cleanedWorktreePaths
            let active = found.filter { !removed.contains($0.id) }
            let activity = Task.detached(priority: .utility) { try? CleanupActiveUse.worktreeUsers(active) }
            let users = await withTaskCancellationHandler { await activity.value } onCancel: { activity.cancel() }
            try Task.checkCancellation()
            guard input == request else { return }
            async let sizing: Void = updateSizes(active, request: request)
            async let checking: Void = updateChecks(active, users: users, request: request)
            _ = try await (sizing, checking)
        } catch is CancellationError {
            return
        } catch {
            if input == request { self.error = error.localizedDescription }
        }
    }

    private func updateSizes(_ candidates: [GitWorktreeCandidate], request: InventoryInput) async throws {
        let excluded = FolderExclusions(paths: request.exclusions)
        let needsSize = candidates.filter { $0.allocatedBytes <= 0 && !excluded.blocksCleanup($0.url) }
        for start in stride(from: 0, to: needsSize.count, by: 16) {
            let batch = Array(needsSize[start..<min(start + 16, needsSize.count)])
            let worker = Task.detached(priority: .utility) { try GitWorktreeManager.measure(batch) }
            let measured = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            try Task.checkCancellation()
            guard input == request else { return }
            let sizes = Dictionary(uniqueKeysWithValues: measured.map { ($0.id, $0) })
            inventory = inventory.map { sizes[$0.id] ?? $0 }
        }
    }

    private func updateChecks(_ candidates: [GitWorktreeCandidate], users: [String: String]?, request: InventoryInput) async {
        guard let users else {
            checks = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, .kept("Current activity could not be checked.")) })
            return
        }
        let worker = Task.detached(priority: .utility) {
            await Self.check(candidates, users: users, exclusions: request.exclusions) { batch in
                guard !Task.isCancelled, self.input == request else { return }
                self.checks.merge(batch, uniquingKeysWith: { _, latest in latest })
            }
        }
        await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }

    nonisolated private static func check(_ candidates: [GitWorktreeCandidate], users: [String: String], exclusions: [String],
                                          publish: @MainActor @Sendable ([String: Readiness]) -> Void) async {
        let excluded = FolderExclusions(paths: exclusions)
        await withTaskGroup(of: (String, Readiness).self) { group in
            func enqueue(_ candidate: GitWorktreeCandidate) {
                group.addTask {
                    do {
                        try Task.checkCancellation()
                        if excluded.blocksCleanup(candidate.url) { return (candidate.id, .kept("Contains a protected folder.")) }
                        if let user = users[candidate.id] { return (candidate.id, .kept("In use by " + user)) }
                        let blocker: String?
                        if FleetManagedCheckout.manages(candidate.url) {
                            blocker = try FleetManagedCheckout.inventoryBlocker(candidate, exclusions: exclusions)
                        } else {
                            blocker = try await GitWorktreeManager().inventoryBlocker(candidate: candidate, excludedFolders: exclusions)
                        }
                        return (candidate.id, blocker.map(Readiness.kept) ?? .ready)
                    } catch {
                        return (candidate.id, .kept(error.localizedDescription))
                    }
                }
            }
            var next = candidates.makeIterator()
            for _ in 0..<3 { if let candidate = next.next() { enqueue(candidate) } }
            var batch: [String: Readiness] = [:]
            for await (id, status) in group {
                guard !Task.isCancelled else { group.cancelAll(); break }
                batch[id] = status
                if let candidate = next.next() { enqueue(candidate) }
                if batch.count >= 8 {
                    await publish(batch)
                    batch.removeAll(keepingCapacity: true)
                }
            }
            if !Task.isCancelled, !batch.isEmpty { await publish(batch) }
        }
    }
}

struct GitWorktreeReviewSheet: View {
    @ObservedObject var model: GitWorktreeReviewModel
    @State private var acknowledged = false
    @State private var confirming = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Review Git worktree").font(.title2.weight(.semibold))
            if model.working { ProgressView("Checking Git and current files…") }
            if let managed = model.managed {
                Text(managed.candidate.url.path).font(.callout).textSelection(.enabled)
                Text("Retired Fleet workspace" + (managed.candidate.allocatedBytes > 0 ? " · " + DiskFormat.bytes(managed.candidate.allocatedBytes) : ""))
                if managed.eligible {
                    Text("Fleet verified merged history and checked for leases, changes and unrecognized ignored files.")
                    Toggle("I reviewed this checkout and its generated files", isOn: $acknowledged)
                    Button("Remove Worktree…", role: .destructive) { confirming = true }.disabled(!acknowledged || model.working)
                } else {
                    Text(managed.status).foregroundStyle(Tints.yellow)
                    ForEach(Array(managed.blockers.dropFirst()), id: \.self) { reason in
                        Text(reason.replacingOccurrences(of: "-", with: " ")).font(.caption)
                    }
                    if !managed.ignoredPaths.isEmpty {
                        DisclosureGroup("Ignored paths kept (\(managed.ignoredPaths.count))") {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 4) {
                                    ForEach(managed.ignoredPaths, id: \.self) { Text($0).textSelection(.enabled) }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.frame(maxHeight: 150).font(.caption)
                        }
                    }
                    Button("Show checkout in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([managed.candidate.url])
                    }
                }
            }
            if let review = model.review {
                Text(review.candidate.url.path).font(.callout).textSelection(.enabled)
                LabeledContent("Repository", value: review.commonDirectory.path)
                LabeledContent("Branch", value: review.branch ?? "Detached HEAD")
                LabeledContent("Changes", value: review.changedEntries.map(String.init) ?? "Unknown")
                LabeledContent("Ahead of upstream", value: review.aheadOfUpstream.map(String.init) ?? "Unknown / no upstream")
                LabeledContent("Commits only here", value: review.commitsOnlyHere.map(String.init) ?? "Unknown")
                ForEach(review.removalBlockers, id: \.self) { Text($0).font(.callout).foregroundStyle(Tints.yellow) }
                if review.canRemove {
                    Text("Git permanently removes this checkout and its ignored files. This does not use Trash. The branch stays in the repository; recreating a checkout does not restore ignored files.")
                        .font(.callout).foregroundStyle(Tints.yellow)
                    Toggle("I reviewed this checkout and its ignored files", isOn: $acknowledged)
                    Button("Remove Worktree…", role: .destructive) { confirming = true }.disabled(!acknowledged || model.working)
                }
            }
            if let message = model.message { Text(message).textSelection(.enabled).font(.callout) }
            HStack { Spacer(); Button("Done", action: model.close).disabled(model.working) }
        }.padding(28).frame(width: 620).fixedSize(horizontal: false, vertical: true)
            .background(AppColors.canvas).foregroundStyle(AppColors.ink).buttonStyle(SMMacButtonStyle(.secondary))
            .interactiveDismissDisabled(true)
            .confirmationDialog("Permanently remove this Git worktree?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Remove Worktree", role: .destructive, action: model.remove)
            } message: { Text("Git status, commit reachability, active use and the exact reviewed files are checked again. No force removal is used.") }
    }
}
