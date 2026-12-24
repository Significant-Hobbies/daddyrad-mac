import Combine
import DiskCore
import Foundation

struct CleanupSummary: Codable, Sendable {
    struct Category: Codable, Identifiable {
        let id: String
        let title: String
        let bytes: Int64
        let count: Int
        let readyBytes: Int64
        let status: String
    }
    struct Receipt: Codable {
        let date: String
        let changeBytes: Int64
        let items: Int
    }
    var version = 1
    var updatedAt = ""
    var scanning = false
    var freeBytes: Int64 = 0
    var totalBytes: Int64 = 0
    var targetPercent = 75
    var autoEnabled = false
    var categories: [Category] = []
    var history: [Receipt] = []

    static func grouped(_ rows: [CleanupRow]) -> [Category] {
        Dictionary(grouping: rows, by: \.group).map { key, group in
            let ready = group.filter(\.inBatch).reduce(Int64(0)) { $0 + $1.bytes }
            let review = group.contains { [.review, .trash].contains($0.action(unchecked: [])) }
            return Category(id: key.rawValue, title: key.title, bytes: group.reduce(0) { $0 + $1.bytes },
                            count: group.count, readyBytes: ready, status: ready > 0 ? "ready" : review ? "review" : "protected")
        }.sorted { $0.bytes > $1.bytes }
    }

    static let location = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/daddyrad/SmartCleanup/summary.json")
    func save(to url: URL = location) throws {
        let base = url.deletingLastPathComponent()
        guard base.path == base.resolvingSymlinksInPath().path else { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: base.path)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

@MainActor final class SmartCleanup: ObservableObject {
    private let model: ExplorerModel
    @Published private(set) var summary = CleanupSummary()
    @Published private(set) var rows: [CleanupRow] = []
    private(set) var rowPlanID: UUID?
    @Published private(set) var previous: [CleanupSummary.Category] = []
    @Published var notice: String?
    @Published var reviewing = false
    @Published var folders = CleanupFolders()
    @Published private(set) var maintaining = false
    private var observers = Set<AnyCancellable>()
    private var started = false
    private var lastScan = Date.distantPast
    private let home: URL
    @Published private(set) var needsExclusionRefresh = false
    private var enabled: Bool { UserDefaults.standard.bool(forKey: "smartCleanupIdleCaches") }
    private var target: Int {
        let value = UserDefaults.standard.integer(forKey: "smartCleanupTarget")
        return (50...95).contains(value) ? value : 75
    }

    init(model: ExplorerModel, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.model = model
        self.home = home
        // A → B → A also clears the plan, even when the model starts its own
        // discovery or a review temporarily prevents starting another one.
        model.$excludedFolders.removeDuplicates().dropFirst().sink { [weak self] _ in
            self?.needsExclusionRefresh = true
        }.store(in: &observers)
    }

    func endReview() {
        model.releaseCleanupReview()
        reviewing = false
        resumeAfterExclusionChange()
    }

    func resumeAfterExclusionChange() {
        guard needsExclusionRefresh, model.workspace == .cleanup else { return }
        scan()
    }

    func start() {
        guard !started else { return }
        started = true
        let url = CleanupSummary.location
        if url.resolvingSymlinksInPath().path == url.path, let data = try? Data(contentsOf: url),
           let stored = try? JSONDecoder().decode(CleanupSummary.self, from: data), stored.version == 1 {
            summary = stored
            previous = stored.categories
        }
        summary.scanning = false
        summary.autoEnabled = enabled
        summary.targetPercent = target
        model.$developerCleanupPlan.map { _ in () }
            .merge(with: model.$culpritInventory.map { _ in () }, model.$busy.map { _ in () },
                   model.$measuringCulpritInventory.map { _ in () })
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] in self?.refresh() }.store(in: &observers)
        model.$developerCleanupOutcome.compactMap { $0 }.sink { [weak self] outcome in
            guard let self, model.isFindingStorageCulprits else { return }
            var change = "Disk change unavailable"
            if let before = model.capacityBeforeCleanup, let after = model.spaceTargetResult, before.total == after.total {
                record(before, after, outcome.deleted.count)
                let delta = after.available - before.available
                let formatted = ByteCountFormatter.string(fromByteCount: delta, countStyle: .file)
                change = (delta > 0 ? "+" : "") + formatted + " free space"
            }
            let skipped = outcome.uncertain.isEmpty ? "kept" : "skipped or incomplete"
            notice = "\(outcome.deleted.count) cleaned · \(outcome.kept.count) \(skipped) · \(change)" +
                (outcome.kept.values.first.map { " · " + $0 } ?? "")
        }.store(in: &observers)
        Task { [weak self] in
            await self?.capacity()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(900))
                guard let self else { break }
                await self.capacity()
                await self.maintain()
            }
        }
    }

    var unchecked: Set<String> { model.uncheckedCleanupPaths }
    var quickSelection: [CleanupRow] { rows.filter { $0.action(unchecked: unchecked) == .clean } }

    func rememberChoices(_ rows: [CleanupRow], selected: Set<String>) {
        let paths = Set(rows.filter(\.quickClean).map(\.id))
        model.rememberCleanupChoices(paths, selected: selected)
    }

    func cleanNow(_ selection: [CleanupRow], snapshot: UUID?) {
        guard model.isFindingStorageCulprits, !reviewing, !maintaining, !model.measuringCulprits,
              model.canEditCleanupReview,
              let plan = model.developerCleanupPlan, model.developerCleanupOutcome == nil,
              selection.allSatisfy({ $0.quickClean && !unchecked.contains($0.id) }),
              let ids = CleanupRow.selectionIDs(selection, in: plan, snapshot: snapshot),
              ids.allSatisfy({ id in
                  let scope = plan.scopes[id.scope]
                  return scope.linked == nil && scope.worktree == nil &&
                      (scope.generated != nil || plan.recommendedItems.contains { $0.id == id })
              })
        else {
            notice = "Results changed. Refresh to check what’s safe to delete."
            return
        }
        model.setDeveloperCleanupSelection(ids, planID: plan.id, fromReview: false)
        model.setDeveloperCleanupDeletesPermanently(true, planID: plan.id)
        guard model.confirmDeveloperCleanup(planID: plan.id, ids: ids, permanently: true) else {
            notice = model.developerCleanupError ?? "Cleanup couldn’t start. Refresh and try again."
            return
        }
        // The independent large-file search never supplies quick-clean IDs.
        // Stop it only after the reviewed plan has been accepted.
        if model.measuringCulpritInventory { model.cancelCulpritInventory() }
        notice = nil
    }

    func trashMedia(_ files: [LargeStorageEntry]) async {
        guard await ExplorerModel.waitForCleanupConfirmation(), model.canEditCleanupReview,
              files.allSatisfy({ $0.fleetMedia && $0.ordinaryFile != nil }) else {
            notice = "Couldn’t start. Review the current results."
            return
        }
        model.freezeCleanupReview()
        model.cancelCulpritInventory()
        var moved = 0
        for file in files {
            guard !Task.isCancelled, model.canStartDeveloperCleanup else { break }
            do { try await model.trashLargeItem(file); moved += 1 }
            catch { continue }
        }
        notice = "\(moved) moved to Trash · \(files.count - moved) kept. Trash still occupies disk space."
        lastScan = .distantPast
    }

    func configure(enabled: Bool, percent: Int) {
        UserDefaults.standard.set(enabled, forKey: "smartCleanupIdleCaches")
        UserDefaults.standard.set(percent, forKey: "smartCleanupTarget")
        summary.autoEnabled = self.enabled
        summary.targetPercent = target
        persist()
    }

    func enter() {
        // Returning from the read-only browser can reuse a plan, but its actions
        // still require the cleanup workspace and the current exclusion policy.
        model.workspace = .cleanup
        model.refreshExcludedFolders()
        scan()
    }

    func scan(force: Bool = false, keepNotice: Bool = false) {
        let rescan = force || needsExclusionRefresh || Date().timeIntervalSince(lastScan) > 900
        guard !maintaining, !reviewing, model.canStartDeveloperCleanup,
              rescan || !model.isFindingStorageCulprits else { return }
        if !summary.categories.isEmpty && !summary.scanning { previous = summary.categories }
        lastScan = .now
        if !keepNotice { notice = nil }
        model.refreshExcludedFolders()
        guard model.canStartDeveloperCleanup else { return }
        needsExclusionRefresh = false
        model.openSpaceTarget(nil, home: home, rescan: rescan, measureReviewFolders: true)
        summary.scanning = true
        rows = []
        Task { await capacity() }
    }

    func refresh() {
        guard model.isFindingStorageCulprits else { rows = []; return }
        let scanning = model.measuringCulprits || model.measuringCulpritInventory
        rowPlanID = model.developerCleanupPlan?.id
        rows = CleanupRow.ranked(plan: model.developerCleanupPlan, outcome: model.developerCleanupOutcome,
                                 entries: model.culpritInventory?.entries ?? [])
        summary.scanning = scanning
        if !rows.isEmpty || !scanning {
            summary.categories = CleanupSummary.grouped(rows)
            summary.updatedAt = Date().ISO8601Format()
        }
        persist()
    }

    private func persist() {
        // Only the session that loaded the saved receipts may replace them.
        guard started else { return }
        do { try summary.save() }
        catch { notice = "Couldn’t update the local cleanup summary." }
    }

    private func capacity() async {
        if let disk = await StorageWorkspaceSession.measureCapacity() {
            summary.totalBytes = disk.totalBytes
            summary.freeBytes = disk.freeBytes
            persist()
        }
    }

    private func record(_ before: StartupCapacity, _ after: StartupCapacity, _ count: Int) {
        guard before.total == after.total else { notice = "Disk changed. Recovery could not be measured."; return }
        summary.freeBytes = after.available
        summary.totalBytes = after.total
        summary.history.insert(.init(date: Date().ISO8601Format(), changeBytes: after.available - before.available, items: count), at: 0)
        summary.history = Array(summary.history.prefix(30))
        persist()
    }

    static func shouldMaintain(_ disk: StartupCapacity, enabled: Bool, target: Int, idle: Double) -> Bool {
        enabled && (50...95).contains(target) && Double(disk.total - disk.available) / Double(disk.total) > Double(target) / 100 &&
            SystemIdlePolicy.allows(requireIdle: true, minutes: 15, idleSeconds: idle)
    }

    // Never use persisted sizes or paths as authority. Discover fresh manager-owned
    // caches and recheck exclusions, user activity and capacity before each tool.
    private func maintain() async {
        guard enabled, !reviewing, model.storageOperationBlockReason(scheduled: true) == nil, model.canStartDeveloperCleanup, !model.measuringCulpritInventory,
              let disk = StartupCapacity(total: summary.totalBytes, available: summary.freeBytes),
              Self.shouldMaintain(disk, enabled: enabled, target: target, idle: SystemIdlePolicy.idleSeconds) else { return }
        let exclusions = model.currentExcludedFolders
        maintaining = true
        defer { maintaining = false }
        let caches = await Task.detached(priority: .utility) {
            try? SpaceTargetCache.discover(home: FileManager.default.homeDirectoryForCurrentUser, exclusions: exclusions, includeUV: false)
        }.value
        guard let caches, !reviewing, model.storageOperationBlockReason(scheduled: true) == nil, model.canStartDeveloperCleanup, !model.measuringCulpritInventory else { return }
        model.busy = true
        defer { model.busy = false }
        for cache in caches.sorted(by: { $0.bytes > $1.bytes }) where [.go, .npm, .pip].contains(cache.tool) {
            guard let before = await Task.detached(operation: { StartupCapacity.measure() }).value,
                  Self.shouldMaintain(before, enabled: enabled, target: target, idle: SystemIdlePolicy.idleSeconds),
                  exclusions == model.currentExcludedFolders, !reviewing else { break }
            let cleaned = await Task.detached(priority: .utility) { () -> Bool in
                var data = stat()
                guard stat("/System/Volumes/Data", &data) == 0, UInt64(UInt32(bitPattern: data.st_dev)) == cache.device else { return false }
                do { try cache.clean(); return true } catch { return false }
            }.value
            guard cleaned else { notice = "Skipped \(cache.displayName). Review it manually."; continue }
            lastScan = .distantPast
            if let after = await Task.detached(operation: { StartupCapacity.measure() }).value { record(before, after, 1) }
        }
    }
}
