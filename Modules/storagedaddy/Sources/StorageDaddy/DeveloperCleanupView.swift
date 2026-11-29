import DiskCore
import SaaSMakerUI
import SwiftUI

struct DeveloperCleanupView: View {
    var embedded = false
    @EnvironmentObject private var model: ExplorerModel
    @StateObject private var worktreeReview = GitWorktreeReviewModel()
    @State private var showScanDetails = false
    @State private var showSmallerFindings = false
    @State private var inventory: LargeStorageEntry.Inventory?
    @State private var measuringLargeItems = false
    @State private var trashedPaths = Set<String>()
    @State private var searchDetails = false
    @State private var fileOutcome: String?
    @State private var presentedOutcome = false
    @State private var showingLargeItems = false
    @State private var startWithCodex = false
    @State private var explanation: StorageFindingExplanation?
    @State private var uvReview: LargeStorageEntry?
    @State private var rescanAfterUVReview = false
    @State private var capacityAfterLargeReview: StartupCapacity?
    @State private var resumeAfterLargeReview = false
    @State private var inspectAfterDismissal: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if !(embedded && model.isFindingStorageCulprits && model.developerCleanupOutcome != nil) {
                SMWorkspaceHeader(model.isFindingStorageCulprits ? "Storage culprits" : "Developer Cleanup", subtitle: subtitle) {
                    if model.isFindingStorageCulprits && model.developerCleanupOutcome == nil {
                        Button("Scan details") { showScanDetails = true }
                            .disabled(model.developerCleanupPlan == nil && inventory == nil)
                    }
                    Button("Other Cleanup", action: model.openQuickCleanup)
                        .disabled(model.busy)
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
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AppColors.canvas)
        .buttonStyle(SMMacButtonStyle(.secondary))
        .onChange(of: model.developerCleanupPlan?.id, initial: true) { _, _ in
            presentedOutcome = false
        }
        .sheet(item: $explanation) { StorageFindingExplanationSheet(finding: $0) }
        .sheet(item: $uvReview, onDismiss: {
            guard rescanAfterUVReview, let home = model.culpritSearchHome else { return }
            rescanAfterUVReview = false
            model.openSpaceTarget(model.spaceTarget, home: home, preservingSelection: true, retainingUnaffectedPlan: true)
        }) { entry in
            UVCacheReviewSheet(entry: entry, onPrune: { rescanAfterUVReview = true })
                .environmentObject(model)
        }
        .sheet(isPresented: $showScanDetails) {
            if worktreeReview.presented {
                GitWorktreeReviewSheet(model: worktreeReview)
            } else {
                scanDetails
            }
        }
        .sheet(isPresented: $showingLargeItems, onDismiss: {
            model.busy = false
            if let url = inspectAfterDismissal {
                inspectAfterDismissal = nil
                model.start(url)
            } else if resumeAfterLargeReview, let home = model.culpritSearchHome {
                inventory = nil
                model.openSpaceTarget(capacityAfterLargeReview ?? model.spaceTarget, home: home, preservingSelection: true)
            }
        }) {
            LargeStorageReviewSheet(home: model.culpritSearchHome ?? FileManager.default.homeDirectoryForCurrentUser, measured: measuringLargeItems ? nil : inventory, startWithCodex: startWithCodex, onScan: { inspectAfterDismissal = $0 },
                                    onChange: { capacity in
                                        capacityAfterLargeReview = capacity
                                        resumeAfterLargeReview = true
                                        model.dashboard.refresh()
                                    })
                .environmentObject(model)
        }
        .onDisappear {
            if presentedOutcome { model.finishViewingDeveloperCleanupResult() }
        }
    }

    private struct SearchScope: Equatable {
        let searchID: UUID
        let home: URL?
        let exclusions: [String]
        let projects: [String]
        let outcome: Bool
        let cancelled: Bool
        let showingSheet: Bool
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
    }

    private func rankedCulprits(plan: DeveloperCleanupReview?) -> [Culprit] {
        let ready = plan?.items ?? []
        let covered = FolderExclusions(paths: ready.map(\.path), resolveAliases: false)
        var knownPaths = Set<String>()
        var rows: [Culprit] = ready.map { .ready($0) }
        for entry in inventory?.entries ?? [] where !trashedPaths.contains(entry.id) && !covered.blocksCleanup(entry.url) && knownPaths.insert(entry.id).inserted {
            rows.append(.review(entry))
        }
        return rows.sorted { a, b in
            if a.inCleanupPlan != b.inCleanupPlan { return a.inCleanupPlan }
            if a.bytes == b.bytes { return a.id < b.id }
            return a.bytes > b.bytes
        }
    }

    private var culpritResults: some View {
        let plan = model.developerCleanupPlan
        let scope = SearchScope(searchID: model.culpritSearchID, home: model.culpritSearchHome, exclusions: model.excludedFolders,
                                projects: model.developerCleanupFolders, outcome: model.developerCleanupOutcome != nil,
                                cancelled: model.culpritInventoryCancelled, showingSheet: showingLargeItems || uvReview != nil)
        let ranked = rankedCulprits(plan: plan)
        let largest = ranked.map(\.bytes).max()
        let recommended = Set(plan?.recommendedItems.map(\.path) ?? [])
        let featured = ranked.filter { $0.bytes >= 1_000_000_000 || recommended.contains($0.id) }
        let smaller = ranked.filter { $0.bytes < 1_000_000_000 && !recommended.contains($0.id) }
        let limitedAccess = inventory?.skippedProtectedRoots.isEmpty == false
        let scanIncomplete = inventory?.errors.isEmpty == false || plan?.scopes.contains { $0.error != nil } == true
        return VStack(alignment: .leading, spacing: 12) {
            if let error = model.developerCleanupError { Text(error).foregroundStyle(Tints.yellow) }
            if let fileOutcome { Text(fileOutcome).font(.callout) }
            if let outcome = model.developerCleanupOutcome {
                result(outcome)
                    .padding(20).frame(maxWidth: .infinity, alignment: .leading).storagePanel()
                    .onAppear { presentedOutcome = true }
                HStack { repeatSearch; recoveryButton }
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
                if scope.cancelled {
                    Text("Scan stopped. Only items measured before cancellation are shown.")
                        .font(.callout).foregroundStyle(Tints.secondaryText)
                }
                if !model.busy && !scope.cancelled && (measuringLargeItems || inventory == nil) {
                    HStack {
                        ProgressView().controlSize(.small).tint(Tints.cyan)
                        Text("Checking large files…")
                        Button("Cancel", action: model.cancelCulpritInventory)
                    }
                        .font(.callout).foregroundStyle(Tints.secondaryText)
                }
                if limitedAccess || scanIncomplete {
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
                        culpritRows(featured, plan: plan, largest: largest)
                        if !smaller.isEmpty {
                            DisclosureGroup("Smaller findings (\(smaller.count.formatted()))", isExpanded: $showSmallerFindings) {
                                LazyVStack(alignment: .leading, spacing: 0) {
                                    culpritRows(smaller, plan: plan, largest: largest)
                                }.padding(.top, 8)
                            }
                            .font(.callout)
                            .padding(.vertical, 12)
                        }
                        if !scope.cancelled && ranked.isEmpty && plan != nil && model.developerCleanupError == nil && !model.busy && !measuringLargeItems && inventory != nil {
                            Text("No cleanup candidates or large files found in the locations scanned.")
                                .foregroundStyle(Tints.secondaryText).padding(.vertical)
                        }
                        if !model.busy {
                            repeatSearch
                        }
                        DisclosureGroup("Other cleanup options", isExpanded: $searchDetails) {
                            VStack(alignment: .leading, spacing: 8) {
                                if let plan, !plan.items.isEmpty {
                                    HStack {
                                        Button("Select recommended") {
                                            model.setDeveloperCleanupSelection(Set(plan.recommendedItems.map(\.id)), planID: plan.id)
                                        }
                                        Button("Deselect all") { model.setDeveloperCleanupSelection([], planID: plan.id) }
                                    }.disabled(!model.canEditCleanupReview)
                                }
                                recoveryButton
                                Button("Other developer folders", action: model.openDeveloperCleanup)
                                    .disabled(!model.canStartDeveloperCleanup)
                                Button("Find more with Codex…") { openLargeReview(usingCodex: true) }.disabled(!model.canEditCleanupReview)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.padding(.vertical, 8)
                    }
                }
                if let plan, !plan.items.isEmpty { Divider(); confirmation(plan) }
            }
        }.frame(maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: model.culpritSearchID) { _, _ in
            trashedPaths.removeAll()
            fileOutcome = nil
            showSmallerFindings = false
        }
        .task(id: scope) {
            guard let home = scope.home, !scope.outcome, !scope.showingSheet, !scope.cancelled else {
                measuringLargeItems = false
                return
            }
            inventory = nil
            measuringLargeItems = true
            let result = await LargeStorageEntry.inventory(home: home, projectFolders: scope.projects, exclusions: scope.exclusions) { partial in
                if !Task.isCancelled { inventory = partial }
            }
            guard !Task.isCancelled else { return }
            inventory = result
            measuringLargeItems = false
        }
    }

    private func culpritRows(_ rows: [Culprit], plan: DeveloperCleanupReview?, largest: Int64?) -> some View {
        let firstID = rows.first?.id
        let firstReviewID = rows.first { !$0.inCleanupPlan }?.id
        return ForEach(rows) { culprit in
            if culprit.id == firstID || culprit.id == firstReviewID {
                Text(culprit.inCleanupPlan ? "Available to clean" : "Review separately")
                    .font(.callout.weight(.semibold))
                    .padding(.top, culprit.id == firstID ? 0 : 18)
                    .padding(.bottom, 6)
                    .accessibilityAddTraits(.isHeader)
            }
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
        Button("Scan again") {
            model.openSpaceTarget(model.spaceTargetResult ?? model.spaceTarget,
                                  home: model.culpritSearchHome ?? FileManager.default.homeDirectoryForCurrentUser)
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
        let reviewOnly = entry.knownKind != .uv && entry.vm == nil && entry.ordinaryFile == nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "eye").foregroundStyle(Tints.secondaryText).frame(width: 18)
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title).font(.callout.weight(.semibold))
                    Text(entry.explanation).font(.caption)
                    Text(StorageLabels.location(entry.url.path)).font(.caption)
                        .foregroundStyle(Tints.secondaryText)
                        .lineLimit(1).truncationMode(.middle).help(entry.url.path)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 4) {
                    measuredSize(entry.bytes, largest: largest)
                    if reviewOnly { Text("Review only").font(.caption).foregroundStyle(Tints.secondaryText) }
                }.fixedSize(horizontal: true, vertical: false)
            }
            HStack(spacing: 8) {
                if entry.knownKind == .uv {
                    Button("Review uv cache…") { uvReview = entry }
                        .disabled(!model.canEditCleanupReview)
                } else if entry.vm != nil {
                    Button("Review VM…") { openLargeReview(usingCodex: false) }
                        .disabled(!model.canEditCleanupReview)
                } else if entry.ordinaryFile != nil {
                    Button("Move to Trash") {
                        Task {
                            do {
                                try await model.trashLargeFile(entry)
                                trashedPaths.insert(entry.id)
                                fileOutcome = "\(entry.title) moved to Trash. Empty Trash to reclaim space."
                            } catch { fileOutcome = error.localizedDescription }
                        }
                    }.disabled(!model.canEditCleanupReview)
                        .accessibilityLabel("Move " + entry.title + " to Trash")
                } else {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
                }
                Button("Explain with Codex", systemImage: "sparkle") { explanation = entry.finding }
                    .labelStyle(.iconOnly).help("Explain with Codex")
                    .accessibilityLabel("Explain " + entry.title + " with Codex")
            }.padding(.leading, 30)
        }.padding(.vertical, 10).padding(.horizontal, 16)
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
            DisclosureGroup("Git worktrees to review (\(worktrees.count.formatted()))") {
                LazyVStack(alignment: .leading, spacing: 10) {
                    Text("No open files were detected in these checkouts during the scan. Review a worktree to check whether Git can remove it.")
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
                            Button("Review") {
                                let window = NSApplication.shared.keyWindow ?? NSApplication.shared.mainWindow
                                let sheet = window?.sheetParent == nil ? window?.attachedSheet : window
                                worktreeReview.inspect(candidate, explorer: model, within: sheet)
                            }.disabled(!model.canEditCleanupReview)
                                .accessibilityLabel("Review worktree " + candidate.url.lastPathComponent)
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

    private func openLargeReview(usingCodex: Bool) {
        guard model.storageOperationBlockReason(scheduled: false, allowingDiscovery: true) == nil else { return }
        capacityAfterLargeReview = nil
        resumeAfterLargeReview = model.measuringCulprits
        if resumeAfterLargeReview { model.freezeCleanupReview() }
        model.busy = true
        startWithCodex = usingCodex
        showingLargeItems = true
    }

    private var subtitle: String {
        if model.isFindingStorageCulprits {
            let capacity = model.spaceTarget.map { "\(DiskFormat.bytes($0.available)) available · " } ?? ""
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
        let isWorktree = model.developerCleanupPlan.flatMap { plan in
            plan.id == planID && plan.scopes.indices.contains(item.id.scope) ? plan.scopes[item.id.scope].worktree : nil
        } != nil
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
        return HStack(alignment: .top, spacing: 12) {
            if outcome == nil && reason == nil {
                Toggle("Include \(item.path)", isOn: Binding(get: {
                    model.developerCleanupSelectedIDs.contains(item.id)
                }, set: { include in
                    var selected = model.developerCleanupSelectedIDs
                    if include { selected.insert(item.id) }
                    else { selected.remove(item.id) }
                    model.setDeveloperCleanupSelection(selected, planID: planID)
                })).labelsHidden().disabled(!model.canEditCleanupReview)
            } else {
                Image(systemName: reason != nil ? "lock" : "folder")
                    .foregroundStyle(Tints.secondaryText).frame(width: 18)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.callout.weight(.semibold))
                Text(StorageLabels.location(item.path)).font(.caption).foregroundStyle(Tints.secondaryText)
                    .lineLimit(1).truncationMode(.middle).help(item.path)
                if let recovery = item.recoveryPath {
                    Text("\(item.verifiedPackages) lockfile-listed packages · Remaining files move to Cleanup Recovery")
                        .font(.caption).foregroundStyle(Tints.secondaryText).help(recovery)
                    if outcome != nil && FileManager.default.fileExists(atPath: recovery + "/node_modules") {
                        Button("Show retained files") { NSWorkspace.shared.open(URL(fileURLWithPath: recovery)) }
                    }
                }
                if let cache, cache.tool == .pnpm || cache.tool == .lume {
                    Text(cache.tool.consequence).font(.caption).foregroundStyle(Tints.secondaryText)
                }
                if let cache, !model.isFindingStorageCulprits {
                    Text(cache.tool.command).font(.caption.monospaced()).foregroundStyle(Tints.secondaryText)
                }
                if let reason { Text(reason).font(.caption).foregroundStyle(Tints.yellow) }
            }
            Spacer(minLength: 8)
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
                if reason != nil { Text((cache != nil || item.recoveryPath != nil) && outcome != nil ? "Check result" : "Kept").foregroundStyle(Tints.yellow).font(.caption) }
                else if let outcome {
                    Text(outcome.deleted.contains(item.id) ? (item.recoveryPath == nil ? "Deleted" : "Packages cleaned") : outcome.trashed.contains(item.id) ? "In Trash" : "Unchanged")
                        .foregroundStyle(Tints.secondaryText).font(.caption)
                } else {
                    Text(method).foregroundStyle(deletesPermanently ? Tints.coral : Tints.secondaryText).font(.caption)
                }
            }
        }.padding(.vertical, 10).padding(.horizontal, 16)
    }

    private func measuredSize(_ bytes: Int64, largest: Int64?) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            Text(DiskFormat.bytes(bytes)).monospacedDigit()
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

    private func confirmation(_ plan: DeveloperCleanupReview) -> some View {
        let selected = model.developerCleanupSelectedIDs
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
                Text(onlyRecommended ? "Recommended caches · \(allocation) on disk" :
                    model.isFindingStorageCulprits && count == 0 ? "Select items to review for cleanup" : "\(count) selected · \(allocation) on disk")
                    .font(.callout.weight(.semibold))
                if onlyRecommended {
                    let names = items.compactMap { plan.scopes[$0.id.scope].cache?.displayName }
                    Text(names.joined(separator: " · ")).lineLimit(1)
                }
                Text(onlyRecommended ? "Permanent deletion skips Trash and cannot be undone. Tools can rebuild or download the caches." :
                    Self.selectionConsequence(count: count, permanentCount: permanentCount))
            }.font(.caption).foregroundStyle(Tints.secondaryText)
            Spacer(minLength: 8)
            Button(onlyRecommended ? "Clean recommended caches" :
                    permanentCount == 0 ? "Move \(countLabel) to Trash" :
                    permanentCount == count ? "Delete \(countLabel) Permanently" : "Clean Up \(countLabel)") {
                model.confirmDeveloperCleanup(planID: plan.id, ids: selected, permanently: permanently)
            }.buttonStyle(SMMacButtonStyle(.primary))
                .environment(\.smPalette, DaddyTheme.palette.brand(permanentCount > 0 ? Tints.coral : Tints.electricBlue, foreground: .black))
                .disabled(count == 0 || !model.canEditCleanupReview)
        }
    }

    private func result(_ outcome: DeveloperCleanupReview.Outcome) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(outcome.cancelled ? "Cleanup stopped" : outcome.kept.isEmpty ? "Cleanup complete" : "Cleanup finished with issues",
                  systemImage: outcome.cancelled || !outcome.kept.isEmpty ? "exclamationmark.circle" : "checkmark.circle.fill")
                .foregroundStyle(outcome.cancelled || !outcome.kept.isEmpty ? Tints.yellow : Tints.mint)
                .font(.headline)
            if model.isFindingStorageCulprits, let capacity = model.spaceTargetResult {
                if let before = model.capacityBeforeCleanup, before.total == capacity.total {
                    let delta = capacity.available - before.available
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(DiskFormat.bytes(abs(delta))).font(.system(size: 40, weight: .semibold)).monospacedDigit()
                        Text(delta < 0 ? "less free space" : "more free space").foregroundStyle(Tints.secondaryText)
                    }
                }
                Text("\(DiskFormat.bytes(capacity.available)) free on startup disk · \(capacity.usedPercent)% used")
                    .font(.callout).foregroundStyle(Tints.secondaryText)
            } else if model.isFindingStorageCulprits {
                Text("Current startup disk usage is unavailable.")
            }
            Text([
                outcome.deleted.isEmpty ? nil : "\(outcome.deleted.count) deleted",
                outcome.trashed.isEmpty ? nil : "\(outcome.trashed.count) moved to Trash",
                outcome.kept.isEmpty ? nil : "\(outcome.kept.count) kept"
            ].compactMap { $0 }.joined(separator: " · ")).font(.callout.weight(.medium))
            if !outcome.trashed.isEmpty {
                Text("Review and empty Trash in Finder when you’re ready to reclaim that space.")
                    .font(.caption).foregroundStyle(Tints.secondaryText)
            }
        }
    }
}
