import DiskCore
import SaaSMakerUI
import SwiftUI

struct DeveloperCleanupView: View {
    var embedded = false
    @EnvironmentObject private var model: ExplorerModel
    @StateObject private var worktreeReview = GitWorktreeReviewModel()
    @State private var showScanDetails = false
    @State private var showOtherItems = false
    @State private var showReviewItems = false
    @State private var scanPreview: ScanPreview?
    @State private var trashedPaths = Set<String>()
    @State private var searchDetails = false
    @State private var fileOutcome: String?
    @State private var presentedOutcome = false
    @State private var largeItemReview: LargeStorageReviewSheet.Presentation?
    @State private var explanation: StorageFindingExplanation?
    @State private var uvReview: LargeStorageEntry?
    private struct TargetSelection {
        let planID: UUID
        let ids: Set<DeveloperCleanupReview.Item.ID>
        let summary: String
    }
    @State private var targetSelection: TargetSelection?
    @State private var batchToTrash: LargeStorageEntry?
    @State private var inspectAfterDismissal: URL?
    private var inventory: LargeStorageEntry.Inventory? { model.culpritInventory }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !(embedded && model.isFindingStorageCulprits && model.developerCleanupOutcome != nil) {
                SMWorkspaceHeader(cleanupTitle, subtitle: subtitle) {
                    HStack(spacing: 10) {
                        if model.isFindingStorageCulprits && model.developerCleanupOutcome == nil {
                            Button("Scan details") { showScanDetails = true }
                                .disabled(model.developerCleanupPlan == nil && inventory == nil)
                        }
                        Button("Quick Cleanup", action: model.openQuickCleanup)
                            .disabled(model.busy)
                    }
                }
            }
            if model.isFindingStorageCulprits {
                culpritResults
            } else {
                HStack(spacing: 10) {
                    if !model.developerCleanupFolders.isEmpty {
                        Button("Scan Again", action: model.rescanDeveloperCleanup)
                    }
                    Button(model.developerCleanupFolders.isEmpty ? "Choose Folders…" : "Add Folders…",
                           action: model.chooseDeveloperCleanupFolder)
                        .buttonStyle(SMMacButtonStyle(model.developerCleanupFolders.isEmpty ? .primary : .secondary))
                }.disabled(!model.canStartDeveloperCleanup)

                if !model.developerCleanupFolders.isEmpty {
                    let unavailable = model.developerCleanupPlan?.scopes.filter { $0.error != nil }.count ?? 0
                    DisclosureGroup(unavailable == 0 ? "Scan locations" : "Scan locations · \(unavailable) unavailable") {
                        ForEach(model.developerCleanupFolders, id: \.self) { path in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(StorageLabels.location(path)).lineLimit(1).truncationMode(.middle).help(path)
                                    if let reason = model.developerCleanupPlan?.scopes.first(where: { $0.path == path })?.error {
                                        Text(reason).font(.caption).foregroundStyle(Tints.yellow)
                                    }
                                }
                                Spacer(minLength: 8)
                                Button("Remove") { model.removeDeveloperCleanupFolder(path) }
                                    .accessibilityLabel("Remove \(path) from scan locations")
                                    .disabled(!model.canStartDeveloperCleanup)
                            }.padding(.top, 5)
                        }
                    }
                }
                if let error = model.developerCleanupError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Tints.yellow)
                }
                if let plan = model.developerCleanupPlan {
                    if plan.skipped > 0 {
                        Text("\(plan.skipped.formatted()) locations skipped. Excluded, protected and unreadable locations stay untouched.")
                            .font(.caption).foregroundStyle(Tints.secondaryText)
                    }
                    if !plan.items.isEmpty, model.developerCleanupOutcome == nil {
                        let ready = plan.items.filter { $0.keptReason == nil }
                        let kept = plan.items.filter { $0.keptReason != nil }
                        Text("\(ready.count.formatted()) ready · \(bytes(ready))  |  \(kept.count.formatted()) kept · \(bytes(kept))")
                            .font(.callout.weight(.semibold))
                            .help("These are measured folder allocations. Shared blocks and items sent to Trash can reduce the space actually reclaimed.")
                    }
                    if let outcome = model.developerCleanupOutcome {
                        result(outcome).onAppear { presentedOutcome = true }
                    }
                    if plan.items.isEmpty {
                        let reason = plan.scopes.allSatisfy { $0.error != nil } ? plan.scopes.first?.error : nil
                        StorageEmptyView(reason == nil ? "No supported developer folders found" : "Scan location unavailable",
                            systemImage: "folder", description:
                                Text(reason ?? "Add the locations that hold your projects, linked worktrees, or developer caches."))
                    } else {
                        if model.developerCleanupOutcome == nil { selectionControls(plan) }
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(plan.items) { item in
                                    row(item, planID: plan.id)
                                    Divider().padding(.leading, 16)
                                }
                            }.storagePanel()
                        }
                        if model.developerCleanupOutcome == nil { confirmation(plan) }
                    }
                } else if model.busy {
                    Spacer(minLength: 0)
                } else {
                    StorageEmptyView("Choose where to look", systemImage: "folder.badge.gearshape",
                        description: Text("Add project and worktree locations, including any worktrees stored outside your projects folder."))
                }
            }
        }
        .padding(32)
        .frame(maxWidth: 1150, maxHeight: .infinity, alignment: .topLeading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppColors.canvas)
        .buttonStyle(SMMacButtonStyle(.secondary))
        .onChange(of: model.developerCleanupPlan?.id, initial: true) { _, _ in
            presentedOutcome = false
        }
        .sheet(item: $explanation) { StorageFindingExplanationSheet(finding: $0) }
        .sheet(item: $uvReview) { entry in
            UVCacheReviewSheet(entry: entry)
                .environmentObject(model)
        }
        .alert("Permanently clean selected items?", isPresented: Binding(
            get: { targetSelection != nil }, set: { if !$0 { targetSelection = nil } }
        ), presenting: targetSelection) { selection in
            Button("Delete permanently", role: .destructive) {
                model.cleanToward75Percent(planID: selection.planID, ids: selection.ids)
            }
            Button("Cancel", role: .cancel) {}
        } message: { selection in
            Text(selection.summary + " The largest selected items will be deleted first until disk usage reaches 75%. This skips Trash and cannot be undone.")
        }
        .alert("Move reviewed items to Trash?", isPresented: Binding(
            get: { batchToTrash != nil }, set: { if !$0 { batchToTrash = nil } }
        ), presenting: batchToTrash) { entry in
            Button("Move to Trash", role: .destructive) { moveToTrash(entry) }
            Button("Cancel", role: .cancel) {}
        } message: { entry in
            Text(entry.explanation + " You can restore the reviewed items from Trash until you empty it.")
        }
        .sheet(isPresented: $showScanDetails) {
            if worktreeReview.presented {
                GitWorktreeReviewSheet(model: worktreeReview)
            } else {
                scanDetails
            }
        }
        .sheet(item: $largeItemReview, onDismiss: {
            if let url = inspectAfterDismissal {
                inspectAfterDismissal = nil
                inspectFindingFolder(url)
            }
        }) { presentation in
            LargeStorageReviewSheet(presentation: presentation, onScan: { inspectAfterDismissal = $0 })
                .environmentObject(model)
        }
        .onDisappear {
            if presentedOutcome { model.finishViewingDeveloperCleanupResult() }
        }
    }

    private enum Culprit: Identifiable {
        case ready(DeveloperCleanupReview.Item), review(LargeStorageEntry)
        var id: String {
            switch self { case .ready(let item): item.path; case .review(let entry): entry.id }
        }
        var bytes: Int64 {
            switch self { case .ready(let item): item.allocatedBytes; case .review(let entry): entry.bytes }
        }
        var inCleanupPlan: Bool {
            if case .ready = self { return true }
            return false
        }
        var canReviewTrash: Bool {
            if case .review(let entry) = self { return entry.trashBatch != nil }
            return false
        }
        var isUnmeasuredLocation: Bool {
            if case .review(let entry) = self { return entry.bytes == 0 }
            return false
        }
    }

    private struct ScanPreview: Equatable {
        let runID: UUID
        let paths: [String]
    }

    private func rankedCulprits(ready: [DeveloperCleanupReview.Item], includeInventory: Bool) -> [Culprit] {
        let covered = FolderExclusions(paths: ready.map(\.path), resolveAliases: false)
        var knownPaths = Set<String>()
        let review = (includeInventory ? inventory?.entries ?? [] : []).compactMap { entry -> Culprit? in
            let paths = entry.trashBatch?.paths ?? [entry.id]
            guard !trashedPaths.contains(entry.id),
                  !paths.contains(where: { covered.blocksCleanup(URL(fileURLWithPath: $0)) }),
                  knownPaths.insert(entry.id).inserted else { return nil }
            return .review(entry)
        }.sorted { a, b in
            if a.bytes == b.bytes { return a.id < b.id }
            return a.bytes > b.bytes
        }
        return ready.map(Culprit.ready) + review
    }

    private var culpritResults: some View {
        let plan = model.developerCleanupPlan
        let cancelled = model.culpritInventoryCancelled
        let measuringNewInventory = model.measuringCulpritInventory && !model.retainingCulpritInventory
        let scanning = model.culpritScanStage != nil || measuringNewInventory
        let liveItems = plan?.items ?? []
        let recommended = Set(plan?.recommendedItems.map(\.path) ?? [])
        let preview = scanPreview?.runID == model.culpritScanRunID ? scanPreview : nil
        let availableLargeItems = inventory?.entries.contains {
            $0.trashBatch != nil || (!measuringNewInventory && ($0.bytes == 0 || $0.bytes >= 1_000_000_000))
        } == true
        let candidatePreview: ScanPreview? = {
            guard scanning, preview == nil else { return nil }
            let paths = liveItems.filter { $0.allocatedBytes >= 1_000_000_000 || recommended.contains($0.path) }
                .sorted { a, b in
                    if a.allocatedBytes == b.allocatedBytes { return a.path < b.path }
                    return a.allocatedBytes > b.allocatedBytes
                }.map(\.path)
            let canShowLargeItems = availableLargeItems && (model.retainingCulpritInventory || model.culpritScanStage != .caches)
            guard !paths.isEmpty || canShowLargeItems else { return nil }
            return ScanPreview(runID: model.culpritScanRunID, paths: paths)
        }()
        let includedReady: [DeveloperCleanupReview.Item] = {
            if scanning {
                let liveByPath = Dictionary(liveItems.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
                return (preview?.paths ?? []).compactMap { liveByPath[$0] }
            }
            return liveItems.sorted { a, b in
                if a.allocatedBytes == b.allocatedBytes { return a.path < b.path }
                return a.allocatedBytes > b.allocatedBytes
            }
        }()
        let ranked = rankedCulprits(ready: includedReady, includeInventory: !scanning || (preview != nil && availableLargeItems))
        let largest = scanning ? nil : ranked.map(\.bytes).max()
        let includedIDs = Set(includedReady.map(\.id))
        let recommendedRows = ranked.filter { $0.inCleanupPlan && recommended.contains($0.id) }
        let otherRows = ranked.filter { $0.inCleanupPlan && !recommended.contains($0.id) }
        let individual = ranked.filter { !$0.inCleanupPlan && (!scanning || $0.bytes >= 1_000_000_000) }
        let selectedOther = otherRows.reduce(0) { count, row in
            guard case .ready(let item) = row, model.developerCleanupSelectedIDs.contains(item.id) else { return count }
            return count + 1
        }
        let limitedAccess = inventory?.skippedProtectedRoots.isEmpty == false
        let scanIncomplete = inventory?.errors.isEmpty == false || plan?.scopes.contains { $0.error != nil } == true
        let target = model.spaceTarget.flatMap { $0.apfsDataDevice == nil ? nil : $0 }
        let showTarget = !searchDetails && !cancelled && target != nil && plan != nil
        return VStack(alignment: .leading, spacing: 12) {
            if let error = model.developerCleanupError { Text(error).foregroundStyle(Tints.yellow) }
            if let fileOutcome { Text(fileOutcome).font(.callout) }
            if let outcome = model.developerCleanupOutcome {
                result(outcome)
                    .padding(20).frame(maxWidth: .infinity, alignment: .leading).storagePanel()
                    .onAppear { presentedOutcome = true }
                HStack {
                    if model.canReuseCleanupReview {
                        Button("Review remaining items") {
                            model.openSpaceTarget(model.spaceTargetResult ?? model.spaceTarget,
                                                  home: model.culpritSearchHome ?? FileManager.default.homeDirectoryForCurrentUser,
                                                  measureReviewFolders: model.measuringReviewFolders)
                        }.disabled(!model.canStartDeveloperCleanup)
                    }
                    repeatSearch
                    recoveryButton
                }
                if let plan {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(plan.items.filter { outcome.deleted.contains($0.id) || outcome.trashed.contains($0.id) || outcome.kept[$0.id] != nil }) { item in
                                row(item, planID: plan.id)
                                Divider()
                            }
                        }
                    }
                }
            } else {
                if let stage = model.culpritScanStage {
                    CulpritScanStatus(stage: stage, stopping: cancelled, stop: model.cancel)
                } else if cancelled {
                    Text("Scan stopped. Only items measured before cancellation are shown.")
                        .font(.callout).foregroundStyle(Tints.secondaryText)
                } else if !model.busy && measuringNewInventory {
                    CulpritScanStatus(stage: .largeFiles, stopping: false, stop: model.cancelCulpritInventory)
                }
                if !scanning && (limitedAccess || scanIncomplete) {
                    HStack(spacing: 8) {
                        Label(scanIncomplete ? "Some locations could not be fully checked" : "Some folders need macOS access",
                              systemImage: scanIncomplete ? "info.circle" : "lock")
                            .font(.caption).foregroundStyle(Tints.secondaryText)
                        if limitedAccess {
                            Spacer()
                            Button("Scan a folder…", action: model.chooseFolder)
                                .disabled(!model.canStartDeveloperCleanup)
                        }
                    }
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if !recommendedRows.isEmpty {
                            Text("Recommended caches").font(.system(size: 21, weight: .semibold))
                                .accessibilityAddTraits(.isHeader).padding(.bottom, 6)
                            culpritRows(recommendedRows, plan: plan, largest: largest)
                        }
                        if !otherRows.isEmpty {
                            if recommendedRows.isEmpty {
                                Text("Available to clean").font(.system(size: 21, weight: .semibold))
                                    .accessibilityAddTraits(.isHeader)
                                culpritRows(otherRows, plan: plan, largest: largest)
                            } else {
                                DisclosureGroup(isExpanded: $showOtherItems) {
                                    culpritRows(otherRows, plan: plan, largest: largest)
                                } label: {
                                    Text("Other cleanup items (\(otherRows.count))").font(.system(size: 18, weight: .semibold))
                                    if selectedOther > 0 { Text("· \(selectedOther) selected").font(.system(size: 16)) }
                                }.padding(.vertical, 14)
                                Divider()
                            }
                        }
                        if !individual.isEmpty {
                            DisclosureGroup(isExpanded: $showReviewItems) {
                                culpritRows(individual, plan: plan, largest: largest)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text("Review individually (\(individual.count))").font(.system(size: 18, weight: .semibold))
                                    Text("Outside the cleanup selection. Each item has its own review.")
                                        .font(.system(size: 15)).foregroundStyle(AppColors.ink.opacity(0.85))
                                }
                            }.padding(.vertical, 14)
                                .onAppear { if includedReady.isEmpty { showReviewItems = true } }
                            Divider()
                        }
                        if !cancelled && ranked.isEmpty && plan != nil && model.developerCleanupError == nil && !model.busy && !model.measuringCulpritInventory && inventory != nil {
                            Text("No cleanup candidates or large files found in the locations scanned.")
                                .foregroundStyle(Tints.secondaryText).padding(.vertical)
                        }
                        if !model.busy && !scanning {
                            repeatSearch
                        }
                        DisclosureGroup("Selection and recovery options", isExpanded: $searchDetails) {
                            VStack(alignment: .leading, spacing: 8) {
                                if let plan, !includedReady.isEmpty {
                                    HStack {
                                        Button("Select recommended") {
                                            let recommended = Set(plan.recommendedItems.map(\.id))
                                            let selected = scanning
                                                ? recommended.intersection(includedIDs).union(model.developerCleanupSelectedIDs.subtracting(includedIDs))
                                                : recommended
                                            model.setDeveloperCleanupSelection(selected, planID: plan.id)
                                        }
                                        Button(scanning ? "Deselect shown" : "Deselect all") {
                                            let remaining = scanning ? model.developerCleanupSelectedIDs.subtracting(includedIDs) : []
                                            model.setDeveloperCleanupSelection(remaining, planID: plan.id)
                                        }
                                    }.disabled(!model.canEditCleanupReview)
                                }
                                recoveryButton
                                Button("Other developer folders", action: model.openDeveloperCleanup)
                                    .disabled(!model.canStartDeveloperCleanup)
                                Button("Find more with Codex…") {
                                    openLargeReview(.discovery(model.culpritSearchHome ?? FileManager.default.homeDirectoryForCurrentUser))
                                }.disabled(!model.canEditCleanupReview)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.padding(.vertical, 8)
                    }
                }
                if showTarget, let plan, let target {
                    Divider()
                    targetConfirmation(plan, capacity: target, selectableIDs: scanning ? includedIDs : nil)
                } else if scanning || !includedReady.isEmpty {
                    Divider()
                    Group {
                        if let plan, !includedReady.isEmpty {
                            confirmation(plan, selectableIDs: scanning ? includedIDs : nil)
                        } else {
                            Text(preview == nil ? "Looking for cleanup candidates…" : "Cleanup choices appear when the scan finishes.")
                                .font(.callout).foregroundStyle(Tints.secondaryText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.frame(minHeight: 64)
                }
            }
        }.frame(maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: candidatePreview, initial: true) { _, candidate in
            if let candidate { scanPreview = candidate }
        }
        .onChange(of: scanning) { _, active in
            if !active { scanPreview = nil }
        }
        .onChange(of: model.culpritSearchID) { _, _ in
            trashedPaths.removeAll()
            fileOutcome = nil
            showOtherItems = false
            showReviewItems = false
        }
    }

    private func culpritRows(_ rows: [Culprit], plan: DeveloperCleanupReview?, largest: Int64?) -> some View {
        ForEach(rows) { culprit in
            switch culprit {
            case .ready(let item):
                if let plan { row(item, planID: plan.id, largest: largest) }
            case .review(let entry):
                reviewRow(entry, largest: largest)
            }
            Divider()
        }
    }

    private var repeatSearch: some View {
        Button("Rescan disk") {
            model.openSpaceTarget(model.spaceTargetResult ?? model.spaceTarget,
                                  home: model.culpritSearchHome ?? FileManager.default.homeDirectoryForCurrentUser,
                                  rescan: true, measureReviewFolders: true)
        }.disabled(!model.canStartDeveloperCleanup)
    }

    @ViewBuilder private var recoveryButton: some View {
        let folder = (model.culpritSearchHome ?? FileManager.default.homeDirectoryForCurrentUser)
            .appendingPathComponent("Library/Application Support/StorageDaddy/Cleanup Recovery")
        if FileManager.default.fileExists(atPath: folder.path) {
            Button("Open Cleanup Recovery") { NSWorkspace.shared.open(folder) }
        }
    }

    private func reviewRow(_ entry: LargeStorageEntry, largest: Int64?) -> some View {
        let reviewOnly = entry.knownKind != .uv && entry.trashBatch == nil && entry.releaseFolder == nil && entry.ordinaryFile == nil && entry.manualTarget == nil
            && entry.vm == nil && entry.ordinaryFile == nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "eye").foregroundStyle(AppColors.ink.opacity(0.83)).frame(width: 18)
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title).font(.system(size: 18, weight: .semibold))
                    Text(entry.explanation).font(.system(size: 15))
                    Text(StorageLabels.location(entry.url.path)).font(.system(size: 15))
                        .foregroundStyle(AppColors.ink.opacity(0.83))
                        .lineLimit(1).truncationMode(.middle).help(entry.url.path)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 4) {
                    if entry.bytes > 0 {
                        measuredSize(entry.bytes, largest: largest)
                    } else {
                        Text("Size unchecked").font(.caption).foregroundStyle(Tints.secondaryText)
                    }
                    if reviewOnly { Text("Review only").font(.caption).foregroundStyle(Tints.secondaryText) }
                }.fixedSize(horizontal: true, vertical: false)
            }
            HStack(spacing: 8) {
                if entry.knownKind == .uv {
                    Button("Review uv cache…") { uvReview = entry }
                        .disabled(!model.canEditCleanupReview)
                } else if entry.trashBatch != nil || entry.releaseFolder != nil || entry.manualTarget != nil || entry.retiredBuild != nil || entry.fleetMedia {
                    Button("Move to Trash…") { batchToTrash = entry }
                        .accessibilityLabel("Move " + entry.title + " to Trash")
                        .disabled(!model.canEditCleanupReview)
                } else if let vm = entry.vm {
                    Button("Review VM…") { openLargeReview(.virtualMachine(entry)) }
                        .accessibilityLabel("Review " + vm.name)
                        .disabled(!model.canEditCleanupReview)
                } else if entry.ordinaryFile != nil {
                    Button("Move to Trash") { moveToTrash(entry) }.disabled(!model.canEditCleanupReview)
                        .accessibilityLabel("Move " + entry.title + " to Trash")
                } else if entry.knownKind == .containerStorage,
                          let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "dev.kdrag0n.MacVirt") {
                    Button("Open OrbStack") { NSWorkspace.shared.open(application) }
                } else if (entry.knownKind == .history || entry.knownKind == .backup),
                          (try? entry.url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    Button("Inspect items") { inspectFindingFolder(entry.url) }
                        .disabled(!model.canEditCleanupReview)
                } else {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
                }
                Button("Explain with Codex", systemImage: "sparkle") { explanation = entry.finding }
                    .labelStyle(.iconOnly).help("Explain with Codex")
                    .accessibilityLabel("Explain " + entry.title + " with Codex")
            }.padding(.leading, 30)
        }.padding(.vertical, 14).padding(.horizontal, 12).modifier(StorageRowHover())
    }

    private func moveToTrash(_ entry: LargeStorageEntry) {
        Task {
            do {
                try await model.trashLargeItem(entry)
                trashedPaths.insert(entry.id)
                fileOutcome = "\(entry.title) moved to Trash. Empty Trash to reclaim space."
            } catch { fileOutcome = error.localizedDescription }
        }
    }

    private func inspectFindingFolder(_ url: URL) {
        guard model.storageOperationBlockReason(scheduled: false, allowingDiscovery: true) == nil else { return }
        model.freezeCleanupReview()
        model.start(url)
    }

    private var scanDetails: some View {
        VStack(alignment: .leading, spacing: 12) {
            SMWorkspaceHeader("Scan details", subtitle: "Locations checked, items kept, and Git worktrees to review.") {
                Button("Done") { showScanDetails = false }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if let inventory {
                        if !inventory.skippedProtectedRoots.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Folders needing macOS access").font(.headline)
                                Text(inventory.skippedProtectedRoots.joined(separator: ", "))
                                Text("You can use Scan a folder to check one directly.")
                                    .foregroundStyle(Tints.secondaryText)
                            }
                        }
                        ForEach(inventory.errors, id: \.self) { Text($0).foregroundStyle(Tints.yellow) }
                    }
                    if let plan = model.developerCleanupPlan { scanPlanDetails(plan) }
                }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(24).frame(width: 660, height: 480)
        .background(AppColors.canvas)
        .buttonStyle(SMMacButtonStyle(.secondary))
    }

    @ViewBuilder private func scanPlanDetails(_ plan: DeveloperCleanupReview) -> some View {
        let worktrees = plan.idleWorktrees
        if !worktrees.isEmpty {
            DisclosureGroup("Git worktrees (\(worktrees.count.formatted()))") {
                LazyVStack(alignment: .leading, spacing: 10) {
                    Text("No open files were detected during the scan. Right-click for details, or open Git worktrees to measure all sizes.")
                        .foregroundStyle(Tints.secondaryText)
                    ForEach(worktrees) { candidate in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(StorageLabels.location(candidate.url.path)).lineLimit(1).truncationMode(.middle)
                                    .help(candidate.url.path)
                                if let preview = plan.checkedWorktrees[candidate.url.path] {
                                    Text(preview.status).font(.caption).foregroundStyle(Tints.secondaryText)
                                }
                            }
                            Spacer()
                            if candidate.allocatedBytes > 0 { Text(DiskFormat.bytes(candidate.allocatedBytes)).monospacedDigit() }
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                        .contextMenu {
                            Button("Review Worktree…") {
                                Task { @MainActor in
                                    let sheets = NSApplication.shared.windows.compactMap(\.attachedSheet)
                                    let scanSheet = sheets.count == 1 ? sheets.first : nil
                                    worktreeReview.inspect(candidate, explorer: model, within: scanSheet)
                                }
                            }.disabled(!model.canEditCleanupReview)
                            Button("Show in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([candidate.url])
                            }
                        }
                    }
                }.padding(.vertical, 8)
            }
        }
        if !plan.withheld.isEmpty {
            DisclosureGroup("Folders and caches kept (\(plan.withheld.count.formatted()))") {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(plan.withheld) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(StorageLabels.location(entry.item.path)).lineLimit(1).truncationMode(.middle)
                                    .help(entry.item.path)
                                Spacer()
                                if entry.item.allocatedBytes > 0 { Text(DiskFormat.bytes(entry.item.allocatedBytes)).monospacedDigit() }
                            }
                            Text(entry.reason).font(.caption).foregroundStyle(Tints.secondaryText)
                        }
                    }
                }.padding(.vertical, 8)
            }
        }
        if !plan.scopes.isEmpty || plan.skipped > 0 {
            DisclosureGroup("Scan locations") {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if plan.skipped > 0 {
                        Text("\(plan.skipped.formatted()) locations skipped because they were excluded, protected or unreadable.")
                            .foregroundStyle(Tints.secondaryText)
                    }
                    ForEach(plan.scopes) { scope in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(StorageLabels.location(scope.path)).lineLimit(1).truncationMode(.middle).help(scope.path)
                            if let error = scope.error { Text(error).font(.caption).foregroundStyle(Tints.yellow) }
                        }
                    }
                }.padding(.vertical, 8)
            }
        }
    }

    private func openLargeReview(_ presentation: LargeStorageReviewSheet.Presentation) {
        guard model.storageOperationBlockReason(scheduled: false, allowingDiscovery: true) == nil else { return }
        largeItemReview = presentation
    }

    private var cleanupTitle: String {
        guard model.isFindingStorageCulprits else { return "Developer Cleanup" }
        guard model.developerCleanupOutcome == nil,
              let caches = model.developerCleanupPlan?.recommendedItems, !caches.isEmpty else { return "Free up space" }
        return "\(bytes(caches)) in recommended caches"
    }

    private var subtitle: String {
        if model.isFindingStorageCulprits {
            let capacity = model.spaceTarget.map { "\(DiskFormat.bytes($0.available)) available · " } ?? ""
            if let date = model.reusedCleanupReviewDate {
                return capacity + "Last checked \(date.formatted(.dateTime.month().day().hour().minute())). Cleanup rechecks each item."
            }
            return capacity + "Measured in the folders checked."
        }
        if let root = model.developerCleanupFolders.first, model.developerCleanupFolders.count == 1 {
            return StorageLabels.location(root)
        }
        return model.developerCleanupFolders.isEmpty ? "Find rebuildable developer files." :
            "Review developer files across \(model.developerCleanupFolders.count) folders."
    }

    private func selectionControls(_ plan: DeveloperCleanupReview) -> some View {
        HStack(spacing: 12) {
            Button("Select All") {
                model.setDeveloperCleanupSelection(Set(plan.items.filter { $0.keptReason == nil }.map(\.id)), planID: plan.id)
            }
            Button("Clear") { model.setDeveloperCleanupSelection([], planID: plan.id) }
            Spacer()
            Toggle("Permanently delete eligible dependencies", isOn: Binding(
                get: { model.developerCleanupDeletesPermanently },
                set: { model.setDeveloperCleanupDeletesPermanently($0, planID: plan.id) }
            ))
        }.disabled(model.busy)
    }

    private func row(_ item: DeveloperCleanupReview.Item, planID: UUID, largest: Int64? = nil) -> some View {
        let outcome = model.developerCleanupOutcome
        let reason = outcome?.kept[item.id] ?? item.keptReason
        let url = URL(fileURLWithPath: item.path)
        let cache = model.developerCleanupPlan.flatMap { plan in
            plan.id == planID && plan.scopes.indices.contains(item.id.scope) ? plan.scopes[item.id.scope].cache : nil
        }
        let isWorktree = model.developerCleanupPlan.map { plan in
            guard plan.id == planID, plan.scopes.indices.contains(item.id.scope) else { return false }
            let scope = plan.scopes[item.id.scope]
            return scope.worktree != nil || scope.linked != nil
        } ?? false
        let name: String
        if let plan = model.developerCleanupPlan, plan.id == planID, plan.scopes.indices.contains(item.id.scope),
           let generated = plan.scopes[item.id.scope].generated { name = generated.title }
        else if isWorktree { name = "Merged worktree · " + url.lastPathComponent }
        else if let cache { name = cache.displayName }
        else if model.isFindingStorageCulprits {
            let parent = url.deletingLastPathComponent()
            switch url.lastPathComponent {
            case "Intermediates.noindex": name = parent.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent + " · Swift build intermediates"
            case "cache" where parent.lastPathComponent == ".next": name = parent.deletingLastPathComponent().lastPathComponent + " · Next.js cache"
            case "node_modules" where parent.deletingLastPathComponent().lastPathComponent == "_npx": name = "npx tool dependencies · " + parent.lastPathComponent
            default: name = parent.lastPathComponent + " / " + url.lastPathComponent
            }
        } else { name = url.lastPathComponent }
        let deletesPermanently = model.developerCleanupDeletesPermanently && item.canDeletePermanently
        let method = deletesPermanently ? "Delete permanently" : "Move to Trash"
        let kind: StorageFindingExplanation.Kind = if isWorktree { .worktree }
            else if cache?.tool == .uv { .uv }
            else if url.lastPathComponent == "node_modules" { .dependencies }
            else { .cache }
        let details =
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.system(size: 18, weight: .semibold))
                Text(StorageLabels.location(item.path)).font(.system(size: 15)).foregroundStyle(AppColors.ink.opacity(0.83))
                    .lineLimit(1).truncationMode(.middle).help(item.path)
                if let recovery = item.recoveryPath {
                    Text("\(item.verifiedPackages) lockfile-listed packages · Remaining files move to Cleanup Recovery")
                        .font(.system(size: 15)).foregroundStyle(AppColors.ink.opacity(0.83)).help(recovery)
                    if outcome != nil && FileManager.default.fileExists(atPath: recovery + "/node_modules") {
                        Button("Show retained files") { NSWorkspace.shared.open(URL(fileURLWithPath: recovery)) }
                    }
                }
                if let cache, cache.tool == .pnpm || cache.tool == .lume {
                    Text(cache.tool.consequence).font(.system(size: 15)).foregroundStyle(AppColors.ink.opacity(0.83))
                }
                if let cache, !model.isFindingStorageCulprits {
                    Text(cache.tool.command).font(.caption.monospaced()).foregroundStyle(AppColors.ink.opacity(0.83))
                }
                if let reason { Text(reason).font(.system(size: 15)).foregroundStyle(Tints.yellow) }
            }
        return HStack(alignment: .top, spacing: 12) {
            let showSelection = !model.isFindingStorageCulprits || searchDetails ||
                model.spaceTarget?.apfsDataDevice == nil || model.culpritInventoryCancelled
            if outcome == nil && reason == nil && showSelection {
                Toggle(isOn: Binding(get: {
                    model.developerCleanupSelectedIDs.contains(item.id)
                }, set: { include in
                    var selected = model.developerCleanupSelectedIDs
                    if include { selected.insert(item.id) }
                    else { selected.remove(item.id) }
                    model.setDeveloperCleanupSelection(selected, planID: planID)
                })) {
                    details.frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .toggleStyle(.checkbox)
                .accessibilityLabel(name)
                .accessibilityHint("Include in cleanup. " + StorageLabels.location(item.path))
                .disabled(!model.canEditCleanupReview)
            } else {
                Image(systemName: reason != nil ? "lock" : "folder")
                    .foregroundStyle(AppColors.ink.opacity(0.83)).frame(width: 18)
                details
                Spacer(minLength: 8)
            }
            if outcome == nil, model.isFindingStorageCulprits {
                Button("Explain with Codex", systemImage: "sparkle") {
                    let detail = reason ?? cache?.tool.consequence ?? (item.recoveryPath == nil
                        ? "This item is in the cleanup plan. Review the selected action before proceeding."
                        : "Cleanup removes verified packages. Remaining files move to Cleanup Recovery.")
                    explanation = StorageFindingExplanation(title: name, bytes: item.allocatedBytes, detail: detail,
                        kind: kind)
                }
                .labelStyle(.iconOnly)
                .help("Explain with Codex")
                .accessibilityLabel("Explain " + name + " with Codex")
            }
            VStack(alignment: .trailing, spacing: 4) {
                measuredSize(item.allocatedBytes, largest: largest)
                if reason != nil { Text((cache != nil || item.recoveryPath != nil) && outcome != nil ? "Check result" : "Kept").foregroundStyle(Tints.yellow).font(.system(size: 15)) }
                else if let outcome {
                    Text(outcome.deleted.contains(item.id) ? (item.recoveryPath == nil ? "Deleted" : "Packages cleaned") : outcome.trashed.contains(item.id) ? "In Trash" : outcome.uncertain.contains(item.id) ? "Check worktree" : "Unchanged")
                        .foregroundStyle(Tints.secondaryText).font(.caption)
                } else {
                    Text(method).foregroundStyle(deletesPermanently ? Tints.coral : Tints.secondaryText).font(.system(size: 15))
                }
            }
        }.padding(.vertical, 14).padding(.horizontal, 12).modifier(StorageRowHover())
    }

    private func measuredSize(_ bytes: Int64, largest: Int64?) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(DiskFormat.bytes(bytes)).font(.system(size: 17, weight: .semibold)).monospacedDigit()
            if let largest, largest > 0 {
                ZStack(alignment: .leading) {
                    Capsule().fill(Tints.electricBlue.opacity(0.18))
                    Capsule().fill(Tints.electricBlue)
                        .frame(width: 74 * CGFloat(bytes) / CGFloat(largest))
                }.frame(width: 74, height: 3).accessibilityHidden(true)
            }
        }
    }

    private func bytes(_ items: [DeveloperCleanupReview.Item]) -> String {
        DiskFormat.bytes(items.reduce(0) { $0 + $1.allocatedBytes })
    }

    static func selectionConsequence(count: Int, permanentCount: Int) -> String {
        if count == 0 { return "Select an item to clean up." }
        if permanentCount == 0 { return "You can restore items from Trash. Empty Trash to free space." }
        if permanentCount == count { return "Permanent deletion skips Trash and cannot be undone." }
        return "\(permanentCount) to delete permanently · \(count - permanentCount) to Trash. Empty Trash to free its space."
    }

    private func targetConfirmation(_ plan: DeveloperCleanupReview, capacity: StartupCapacity,
                                    selectableIDs: Set<DeveloperCleanupReview.Item.ID>?) -> some View {
        let items = plan.targetItems.filter { model.developerCleanupSelectedIDs.contains($0.id) }.filter { selectableIDs?.contains($0.id) ?? true }
        let gap = capacity.bytesTo75Percent
        let allocation = items.reduce(Int64(0)) { $0 + $1.allocatedBytes }
        let count = items.count == 1 ? "1 verified item" : "\(items.count.formatted()) verified items"
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(gap == 0 ? "Startup disk is already at 75% used or lower" :
                    "\(DiskFormat.bytes(gap)) more free space needed to reach 75% used")
                    .font(.callout.weight(.semibold))
                if gap > 0 {
                    if items.isEmpty {
                        Text(selectableIDs == nil ? "Select verified items to clean toward 75%." : "Checking for items to clean…")
                    } else {
                        Text("\(count) · \(DiskFormat.bytes(allocation)) on disk")
                        Text("Permanently cleans the verified items, largest first.")
                        if allocation < gap {
                            Text(selectableIDs == nil ? "You’ll still need to free more space." :
                                "More items may appear as the scan continues.")
                        } else {
                            Text("Shared storage can reduce the space recovered.")
                        }
                    }
                }
            }.font(.caption).foregroundStyle(Tints.secondaryText)
            Spacer(minLength: 8)
            if gap > 0 && !items.isEmpty {
                Button("Clean toward 75%…") {
                    targetSelection = TargetSelection(planID: plan.id, ids: Set(items.map(\.id)),
                                                      summary: "\(count) · \(DiskFormat.bytes(allocation)).")
                }
                    .buttonStyle(SMMacButtonStyle(.primary))
                    .environment(\.smPalette, DaddyTheme.palette.brand(Tints.coral, foreground: .black))
                    .disabled(!model.canEditCleanupReview)
            }
        }.frame(minHeight: 64)
    }

    private func confirmation(_ plan: DeveloperCleanupReview, selectableIDs: Set<DeveloperCleanupReview.Item.ID>? = nil) -> some View {
        let selected = selectableIDs.map { model.developerCleanupSelectedIDs.intersection($0) } ?? model.developerCleanupSelectedIDs
        let items = plan.items.filter { selected.contains($0.id) }
        let permanently = model.developerCleanupDeletesPermanently
        let permanentCount = permanently ? items.filter(\.canDeletePermanently).count : 0
        let count = items.count
        let onlyRecommended = model.isFindingStorageCulprits && count > 0 && permanentCount == count
            && selected.isSubset(of: Set(plan.recommendedItems.map(\.id)))
        let allocation = bytes(items)
        let countLabel = model.isFindingStorageCulprits ? (count == 1 ? "1 Item" : "\(count) Items") :
            (count == 1 ? "1 Folder" : "\(count) Folders")
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(onlyRecommended ? "\(allocation) in selected caches" :
                    model.isFindingStorageCulprits && count == 0 ? "Select items to review for cleanup" : "\(count) selected · \(allocation) on disk")
                    .font(.system(size: 21, weight: .semibold))
                if onlyRecommended {
                    let names = items.compactMap { plan.scopes[$0.id.scope].cache?.displayName }
                    Text(names.joined(separator: " · ")).lineLimit(1)
                }
                if count > 0 || !model.isFindingStorageCulprits {
                    Text(onlyRecommended ? "Permanent deletion skips Trash and cannot be undone. Tools can rebuild or download the caches." :
                        Self.selectionConsequence(count: count, permanentCount: permanentCount))
                        .foregroundStyle(permanentCount > 0 ? Tints.coral : AppColors.ink)
                }
            }.font(.system(size: 15)).foregroundStyle(AppColors.ink)
            Spacer(minLength: 8)
            Button(count == 0 ? "Clean up" : onlyRecommended ? "Clean recommended caches" :
                    permanentCount == 0 ? "Move \(countLabel) to Trash" :
                    permanentCount == count ? "Delete \(countLabel) Permanently" : "Clean Up \(countLabel)") {
                model.confirmDeveloperCleanup(planID: plan.id, ids: selected, permanently: permanently)
            }.buttonStyle(SMMacButtonStyle(.primary))
                .environment(\.smPalette, count == 0 ? DaddyTheme.palette :
                    DaddyTheme.palette.brand(permanentCount > 0 ? Tints.coral : Tints.electricBlue, foreground: .black))
                .disabled(count == 0 || !model.canEditCleanupReview)
        }
    }

    private func result(_ outcome: DeveloperCleanupReview.Outcome) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            let stopped = outcome.cancelled || outcome.target?.stoppedWithoutCapacity == true
            let hasIssues = stopped || !outcome.kept.isEmpty
            Label(stopped ? "Cleanup stopped" : outcome.kept.isEmpty ? "Cleanup complete" : "Cleanup finished with issues",
                  systemImage: hasIssues ? "exclamationmark.circle" : "checkmark.circle.fill")
                .foregroundStyle(hasIssues ? Tints.yellow : Tints.mint)
                .font(.headline)
            if model.isFindingStorageCulprits, let capacity = model.spaceTargetResult {
                if let before = model.capacityBeforeCleanup, before.total == capacity.total {
                    let delta = capacity.available - before.available
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(DiskFormat.bytes(abs(delta))).font(.system(size: 40, weight: .semibold)).monospacedDigit()
                        Text(delta < 0 ? "less free space" : "more free space").foregroundStyle(Tints.secondaryText)
                    }
                }
                Text("\(DiskFormat.bytes(capacity.available)) free on startup disk · \((capacity.usedFraction).formatted(.percent.precision(.fractionLength(1)))) used")
                    .font(.callout).foregroundStyle(Tints.secondaryText)
            } else if model.isFindingStorageCulprits {
                Text("Current startup disk usage is unavailable.")
            }
            if outcome.target?.stoppedWithoutCapacity == true {
                Text("Cleanup paused when the startup disk’s free space could not be verified.")
                    .font(.callout).foregroundStyle(Tints.secondaryText)
            }
            if let current = outcome.target?.latest {
                Text(current.bytesTo75Percent == 0 ? "75% target reached" :
                    "\(DiskFormat.bytes(current.bytesTo75Percent)) more free space needed to reach 75% used")
                    .font(.callout.weight(.medium))
            }
            Text([
                outcome.deleted.isEmpty ? nil : "\(outcome.deleted.count) deleted",
                outcome.trashed.isEmpty ? nil : "\(outcome.trashed.count) moved to Trash",
                outcome.kept.isEmpty ? nil : "\(outcome.kept.count) skipped or incomplete"
            ].compactMap { $0 }.joined(separator: " · ")).font(.callout.weight(.medium))
            if !outcome.trashed.isEmpty {
                Text("Review and empty Trash in Finder when you’re ready to reclaim that space.")
                    .font(.caption).foregroundStyle(Tints.secondaryText)
            }
        }
    }
}
