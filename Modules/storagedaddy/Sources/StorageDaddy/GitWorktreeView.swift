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
                    let checked = try await manager.inspect(candidate: candidate, excludedFolders: exclusions)
                    guard checked.canRemove else {
                        result.kept[candidate.id] = checked.removalBlockers.joined(separator: " ")
                        continue
                    }
                    try Task.checkCancellation()
                    try await manager.remove(reviewed: checked, excludedFolders: explorer.currentExcludedFolders)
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
            explorer.openSpaceTarget(explorer.spaceTarget, home: home, preservingSelection: true)
        }
        explorer = nil
    }
}

struct GitWorktreeView: View {
    @EnvironmentObject private var m: ExplorerModel
    @StateObject private var reviewModel = GitWorktreeReviewModel()
    @State private var scanned: [GitWorktreeCandidate] = []
    @State private var measurements: [String: Int64] = [:]
    @State private var selected = Set<String>()
    @State private var confirming: [GitWorktreeCandidate]?
    @State private var outcome: GitWorktreeReviewModel.BatchResult?
    @State private var loading = false
    @State private var error: String?

    private var candidates: [GitWorktreeCandidate] {
        var paths = Set<String>()
        return (scanned + (m.developerCleanupPlan?.idleWorktrees ?? []))
            .filter { !m.cleanedWorktreePaths.contains($0.id) && paths.insert($0.id).inserted }
            .sorted { $0.allocatedBytes == $1.allocatedBytes ? $0.id < $1.id : $0.allocatedBytes > $1.allocatedBytes }
    }

    var body: some View {
        let rows = candidates
        let selection = rows.filter { selected.contains($0.id) }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SMSectionHeader("Git worktrees", size: 22)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button("Refresh") { Task { await discover() } }.disabled(loading || m.busy)
                Button("Remove selected…") { confirming = selection }
                    .disabled(selection.isEmpty || loading || m.busy)
            }
            Text("Largest first. Select worktrees to remove. Git checks each one and keeps worktrees with active use or unsaved work.")
                .font(.callout).foregroundStyle(Tints.secondaryText)
            if let error { Text(error).foregroundStyle(Tints.yellow) }
            if let outcome {
                Text((outcome.cancelled ? "Stopped · " : "") + "\(outcome.removed.count) removed · \(outcome.kept.count) kept")
                    .font(.callout.weight(.medium))
            }
            if !loading && rows.isEmpty { Text("No Git checkouts found in this scan.").foregroundStyle(Tints.secondaryText) }
            LazyVStack(spacing: 0) {
                ForEach(rows) { candidate in
                    let check = m.developerCleanupPlan?.checkedWorktrees[candidate.id]
                    HStack(alignment: .top, spacing: 12) {
                        Toggle(isOn: Binding(get: { selected.contains(candidate.id) }, set: { enabled in
                            if enabled { selected.insert(candidate.id) } else { selected.remove(candidate.id) }
                        })) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(candidate.url.lastPathComponent).font(.callout.weight(.semibold))
                                Text(StorageLabels.location(candidate.id)).font(.caption).foregroundStyle(Tints.secondaryText)
                                    .lineLimit(1).truncationMode(.middle)
                                if let reason = outcome?.kept[candidate.id] ?? check?.status {
                                    Text(reason).font(.caption).foregroundStyle(Tints.secondaryText)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }
                        .toggleStyle(.checkbox)
                        .accessibilityLabel("Select " + candidate.url.lastPathComponent)
                        .help(candidate.id)
                        .disabled(m.busy)
                        let size = candidate.allocatedBytes > 0 ? candidate.allocatedBytes : measurements[candidate.id]
                        Text(size.map { DiskFormat.bytes($0) } ?? "—").monospacedDigit().font(.callout)
                    }
                    .padding(.vertical, 9).padding(.horizontal, 12)
                    .contentShape(Rectangle())
                    .contextMenu {
                        Button("Remove Worktree…", role: .destructive) { confirming = [candidate] }
                            .disabled(loading || m.busy)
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
        .task(id: rows.filter { $0.allocatedBytes == 0 }.map(\.id)) {
            let pending = rows.filter { $0.allocatedBytes == 0 }
            measurements = [:]
            let result = await Task.detached(priority: .utility) { try? GitWorktreeManager.measure(pending) }.value
            if !Task.isCancelled, let result {
                measurements = Dictionary(uniqueKeysWithValues: result.filter { $0.allocatedBytes > 0 }.map { ($0.id, $0.allocatedBytes) })
            }
        }
        .task(id: m.scan?.started) { await discover() }
    }
    private func discover() async {
        guard let scan = m.scan, !loading else { return }
        loading = true; error = nil
        defer { loading = false }
        do {
            let found = try await Task.detached(priority: .utility) { try GitWorktreeManager.discover(in: scan, linkedOnly: true) }.value
            guard m.scan?.started == scan.started else { return }
            scanned = found
            selected.formIntersection(candidates.map(\.id))
        } catch { self.error = error.localizedDescription }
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
