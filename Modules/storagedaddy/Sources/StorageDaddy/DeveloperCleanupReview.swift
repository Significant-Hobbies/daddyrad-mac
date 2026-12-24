import Darwin
import DiskCore
import Foundation

struct DeveloperCleanupReview: Sendable {
    struct Item: Identifiable, Sendable {
        struct ID: Hashable, Sendable {
            let scope: Int
            let node: Int
        }

        let id: ID
        let path: String
        let allocatedBytes: Int64
        let keptReason: String?
        let canDeletePermanently: Bool
        let device: UInt64
        let inode: UInt64
        var recoveryPath: String? = nil
        var verifiedPackages = 0
    }

    struct SelectionKey: Hashable {
        let scopePath: String
        let folderPath: String
        let device: UInt64
        let inode: UInt64
    }

    func selectionKey(for item: Item) -> SelectionKey? {
        guard item.device != 0, item.inode != 0 else { return nil }
        return SelectionKey(scopePath: scopes[item.id.scope].path, folderPath: item.path,
                            device: item.device, inode: item.inode)
    }

    struct Scope: Identifiable, Sendable {
        fileprivate let url: URL
        fileprivate let plan: DeveloperCleanupPlan?
        var linked: GitWorktreeReview?
        let worktree: FleetManagedCheckout.Preview?
        let cache: SpaceTargetCache?
        let generated: GeneratedCacheCandidate?
        let error: String?
        var path: String { url.standardizedFileURL.path }
        var id: String { path }

        init(url: URL, plan: DeveloperCleanupPlan? = nil, cache: SpaceTargetCache? = nil, generated: GeneratedCacheCandidate? = nil, worktree: FleetManagedCheckout.Preview? = nil, error: String? = nil) {
            self.url = url
            self.plan = plan
            self.cache = cache
            self.generated = generated
            self.worktree = worktree
            self.error = error
        }
    }

    func reclaimable(on device: UInt64?, caches: [SpaceTargetCache] = [], exclusions: [String] = [],
                     cachePreviewBlockers: [String: String]? = nil) -> Self {
        var locations = scopes
        var ready = items.filter {
            $0.device == device && $0.device != 0 && $0.keptReason == nil && $0.canDeletePermanently && $0.allocatedBytes > 0
        }
        let readyIDs = Set(ready.map(\.id))
        var withheld = items.filter { !readyIDs.contains($0.id) }.map { item in
            let reason = item.keptReason ?? (item.device != device || device == 0 ?
                "Outside the verified startup disk." : item.allocatedBytes == 0 ?
                "No measured allocation." : "Requires a separate Trash review.")
            return Withheld(item: item, reason: reason)
        }
        for cache in caches where cache.device == device && device != 0 {
            let policy = FolderExclusions(paths: [cache.measured.path])
            guard !ready.contains(where: { policy.blocksCleanup(URL(fileURLWithPath: $0.path)) }) else { continue }
            let id = Item.ID(scope: locations.count, node: 0)
            locations.append(Scope(url: cache.directory, cache: cache))
            let reason: String?
            if let cachePreviewBlockers { reason = cache.deferredReason ?? cachePreviewBlockers[cache.measured.path] }
            else { reason = cache.lockReason }
            let item = Item(id: id, path: cache.measured.path, allocatedBytes: cache.bytes, keptReason: reason,
                            canDeletePermanently: true, device: cache.device, inode: cache.inode)
            if let reason { withheld.append(Withheld(item: item, reason: reason)) }
            else { ready.append(item) }
        }
        return Self(scopes: locations, items: ready.sorted { $0.allocatedBytes > $1.allocatedBytes }, withheld: withheld,
                    exclusions: exclusions, startupDevice: device)
    }

    var recommendedItems: [Item] {
        items.filter { item in
            guard item.keptReason == nil, let cache = scopes[item.id.scope].cache else { return false }
            return [.npm, .pip, .go].contains(cache.tool)
        }
    }

    func addingGenerated(_ candidates: [GeneratedCacheCandidate]) -> Self {
        var locations = scopes
        var ready = items
        for cache in candidates where cache.device == startupDevice && cache.device != 0 && cache.allocatedBytes > 0 {
            let path = FolderExclusions(paths: [cache.url.path])
            guard !ready.contains(where: { path.blocksCleanup(URL(fileURLWithPath: $0.path)) }),
                  !withheld.contains(where: { path.blocksCleanup(URL(fileURLWithPath: $0.item.path)) }) else { continue }
            let id = Item.ID(scope: locations.count, node: 0)
            locations.append(Scope(url: cache.url, generated: cache))
            ready.append(Item(id: id, path: cache.url.path, allocatedBytes: cache.allocatedBytes, keptReason: nil,
                              canDeletePermanently: true, device: cache.device, inode: cache.inode))
        }
        return Self(scopes: locations, items: ready.sorted { $0.allocatedBytes > $1.allocatedBytes },
                    withheld: withheld, exclusions: exclusions, checkedWorktrees: checkedWorktrees,
                    projectsMeasured: projectsMeasured, managedInventory: managedInventory, startupDevice: startupDevice)
    }

    func addingWorktrees(_ worktrees: [FleetManagedCheckout.Preview], linked: [GitWorktreeReview] = []) -> Self {
        var ready = items
        var locations = scopes
        for preview in worktrees where preview.eligible {
            let candidate = preview.candidate
            guard candidate.device == startupDevice, candidate.allocatedBytes > 0 else { continue }
            let parent = FolderExclusions(paths: [candidate.url.path])
            // A checkout and the dependencies inside it represent the same bytes.
            ready.removeAll { parent.contains($0.path) }
            let id = Item.ID(scope: locations.count, node: 0)
            locations.append(Scope(url: candidate.url, worktree: preview))
            ready.append(Item(id: id, path: candidate.url.path, allocatedBytes: candidate.allocatedBytes,
                              keptReason: nil, canDeletePermanently: true, device: candidate.device, inode: candidate.inode))
        }
        for review in linked where review.canRemove {
            let candidate = review.candidate
            guard candidate.device == startupDevice, candidate.allocatedBytes > 0,
                  !ready.contains(where: { candidate.id.hasPrefix($0.path + "/") }) else { continue }
            let parent = FolderExclusions(paths: [candidate.id])
            ready.removeAll { parent.contains($0.path) }
            var scope = Scope(url: candidate.url)
            scope.linked = review
            let id = Item.ID(scope: locations.count, node: 0)
            locations.append(scope)
            ready.append(Item(id: id, path: candidate.id, allocatedBytes: candidate.allocatedBytes,
                              keptReason: nil, canDeletePermanently: true, device: candidate.device, inode: candidate.inode))
        }
        let checked = Dictionary(uniqueKeysWithValues: worktrees.map { ($0.candidate.id, $0) })
        return Self(scopes: locations, items: ready.sorted { $0.allocatedBytes > $1.allocatedBytes }, withheld: withheld,
                    exclusions: exclusions, checkedWorktrees: checked, projectsMeasured: projectsMeasured,
                    managedInventory: managedInventory.map { checked[$0.id]?.candidate ?? $0 }, startupDevice: startupDevice)

    }

    struct Outcome: Sendable {
        var deleted: Set<Item.ID> = []
        var trashed: Set<Item.ID> = []
        var kept: [Item.ID: String] = [:]
        var uncertain: Set<Item.ID> = []
        var cancelled = false
        var target: TargetResult?
    }

    struct TargetResult: Sendable {
        var latest: StartupCapacity? = nil
        var stoppedWithoutCapacity = false
    }

    let id = UUID()
    let scopes: [Scope]
    var items: [Item]
    struct Withheld: Identifiable, Sendable {
        let item: Item
        let reason: String
        var id: Item.ID { item.id }
    }
    var withheld: [Withheld] = []
    var exclusions: [String] = []
    var checkedWorktrees: [String: FleetManagedCheckout.Preview] = [:]
    var projectsMeasured = false
    var managedInventory: [GitWorktreeCandidate] = []
    var startupDevice: UInt64?
    var removedLocations: Set<String> = []
    var idleWorktrees: [GitWorktreeCandidate] {
        let rows: [GitWorktreeCandidate] = scopes.compactMap(\.plan).flatMap(\.idleWorktrees)
        var paths = Set<String>()
        return (managedInventory + rows).filter { !removedLocations.contains($0.id) &&
            paths.insert($0.id).inserted && (startupDevice == nil || $0.device == startupDevice) }.sorted { first, second in
            if first.allocatedBytes == second.allocatedBytes { return first.url.path < second.url.path }
            return first.allocatedBytes > second.allocatedBytes
        }
    }
    func omittingRemovedLocations(_ paths: Set<String>) -> Self {
        let removed = FolderExclusions(paths: Array(paths), resolveAliases: false)
        var result = Self(scopes: scopes, items: items.filter { !removed.contains($0.path) },
            withheld: withheld.filter { !removed.contains($0.item.path) }, exclusions: exclusions,
            checkedWorktrees: checkedWorktrees.filter { !removed.contains($0.key) },
            projectsMeasured: projectsMeasured, managedInventory: managedInventory.filter { !removed.contains($0.id) },
            startupDevice: startupDevice)
        result.removedLocations = removedLocations.union(paths)
        return result
    }
    var skipped: Int { scopes.reduce(0) { $0 + ($1.plan?.skipped ?? 0) } }

    var targetItems: [Item] {
        guard let startupDevice, startupDevice != 0 else { return [] }
        return items.filter {
            $0.device == startupDevice && $0.keptReason == nil && $0.canDeletePermanently && $0.allocatedBytes > 0
        }.sorted { first, second in
            if first.allocatedBytes == second.allocatedBytes { return first.path < second.path }
            return first.allocatedBytes > second.allocatedBytes
        }
    }

    private struct FolderIdentity: Hashable {
        let device: dev_t
        let inode: ino_t

        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
            device = info.st_dev
            inode = info.st_ino
        }
    }

    /// Each plan owns its original scan and validates only items from that scan.
    /// Treat overlapping inputs as an invalid scope so no artifact is selected twice.
    static func prepare(roots: [URL], excludedFolders: [String], promptAvoidance: [String], quickCleanup: Bool = false,
                        home: String = FileManager.default.homeDirectoryForCurrentUser.path,
                        measureLinkedWorktrees: Bool = true) async throws -> Self {
        let canonical = roots.map { $0.resolvingSymlinksInPath().standardizedFileURL }
        let identities = canonical.map(FolderIdentity.init)
        for (index, root) in canonical.enumerated() {
            let otherPaths = canonical.indices.filter { $0 != index }
            var conflict = otherPaths.first {
                FolderExclusions(paths: [canonical[$0].path], resolveAliases: false).contains(root.path)
            }
            let otherIdentities = Set(otherPaths.compactMap { identities[$0] })
            var ancestor = root
            while conflict == nil, !otherIdentities.isEmpty, !ancestor.path.isEmpty {
                if let identity = FolderIdentity(ancestor), otherIdentities.contains(identity) {
                    conflict = otherPaths.first { identities[$0] == identity }
                    break
                }
                if ancestor.path == "/" { break }
                ancestor.deleteLastPathComponent()
            }
            if let conflict {
                throw NSError(domain: "DeveloperCleanupReview", code: 1, userInfo: [NSLocalizedDescriptionKey:
                    "Choose separate folders. \(StorageLabels.location(root.path)) overlaps \(StorageLabels.location(canonical[conflict].path))."])
            }
        }
        let linked = quickCleanup ? try GitWorktreeManager.additionalProjectRoots(for: roots, exclusions: excludedFolders, promptAvoidance: promptAvoidance) : []
        @Sendable func inspect(_ root: URL) async throws -> Scope {
            try Task.checkCancellation()
            let path = root.standardizedFileURL.path
            let access = root.startAccessingSecurityScopedResource()
            defer { if access { root.stopAccessingSecurityScopedResource() } }
            let avoidance = promptAvoidance.filter { path != $0 && !path.hasPrefix($0 + "/") }
            do {
                let plan = try await DeveloperCleanupPlan.prepare(root: root, excluding: excludedFolders,
                                                                   promptAvoidanceFolders: avoidance, home: home, quickCleanup: quickCleanup, measureLinked: !quickCleanup && measureLinkedWorktrees)
                return Scope(url: root, plan: plan, error: nil)
            } catch is CancellationError { throw CancellationError() }
            catch { return Scope(url: root, plan: nil, error: error.localizedDescription) }
        }
        // Keep scope IDs deterministic even when independent roots finish out of order.
        let locations = roots + linked
        let scopes = try await withThrowingTaskGroup(of: (Int, Scope).self) { group in
            var pending = locations.enumerated().makeIterator()
            var results: [Int: Scope] = [:]
            func submit() {
                if let (index, root) = pending.next() {
                    group.addTask { (index, try await inspect(root)) }
                }
            }
            for _ in 0..<(quickCleanup ? 3 : 1) { submit() }
            while let (index, scope) = try await group.next() {
                results[index] = scope
                submit()
            }
            return locations.indices.compactMap { results[$0] }
        }
        return projectScopes(scopes)
    }

    static func projectScopes(_ scopes: [Scope]) -> Self {
        let items = scopes.enumerated().flatMap { scope, entry in
            (entry.plan?.items ?? []).map { artifact in
                Item(id: .init(scope: scope, node: artifact.id), path: artifact.path, allocatedBytes: artifact.allocatedBytes,
                     keptReason: artifact.keptReason, canDeletePermanently: artifact.canDeletePermanently,
                     device: artifact.device, inode: artifact.inode, recoveryPath: artifact.recoveryPath, verifiedPackages: artifact.verifiedPackages)
            }
        }.sorted {
            if ($0.keptReason == nil) != ($1.keptReason == nil) { return $0.keptReason == nil }
            if $0.allocatedBytes != $1.allocatedBytes { return $0.allocatedBytes > $1.allocatedBytes }
            return $0.path < $1.path
        }
        return Self(scopes: scopes, items: items)
    }

    func clean(ids: Set<Item.ID>, permanently: Bool, toward75Percent start: StartupCapacity? = nil,
               measureCapacity: @Sendable () -> StartupCapacity? = StartupCapacity.measure,
               progress: @escaping @Sendable (Int, Int) -> Void) async -> Outcome {
        let eligible = Set(items.filter { $0.keptReason == nil }.map(\.id))
        var outcome = Outcome()
        guard ids.isSubset(of: eligible) else { return outcome }
        let batches: [(index: Int, batch: [Item.ID])]
        if start != nil {
            let ordered = targetItems.filter { ids.contains($0.id) }
            guard permanently, ordered.count == ids.count else { return outcome }
            outcome.target = TargetResult()
            batches = ordered.map { ($0.id.scope, [$0.id]) }
        } else {
            let selection = Dictionary(grouping: ids, by: \.scope)
            batches = scopes.indices.compactMap { index in selection[index].map { (index, $0) } }
        }
        var processed = 0
        for (index, batch) in batches {
            if Task.isCancelled { outcome.cancelled = true; break }
            if let start {
                guard let capacity = measureCapacity(), start.matchesAPFSDevice(capacity) else {
                    outcome.target?.stoppedWithoutCapacity = true
                    break
                }
                if capacity.bytesTo75Percent == 0 { break }
                if Task.isCancelled { outcome.cancelled = true; break }
            }
            let scope = scopes[index]
            if let generated = scope.generated, let id = batch.first {
                guard permanently else { outcome.kept[id] = "This cache requires permanent cleanup."; continue }
                progress(processed + 1, ids.count)
                do {
                    try await generated.clean(excludedFolders: exclusions)
                    outcome.deleted.insert(id)
                } catch is CancellationError {
                    outcome.cancelled = true
                    break
                } catch { outcome.kept[id] = error.localizedDescription }
                processed += 1
                continue
            }
            if scope.worktree != nil || scope.linked != nil, let id = batch.first {
                guard permanently else { outcome.kept[id] = "Worktree removal requires explicit permanent cleanup."; continue }
                progress(processed + 1, ids.count)
                do {
                    if let linked = scope.linked {
                        try await GitWorktreeManager().removeMaximum(linked, exclusions: exclusions)
                    } else if let preview = scope.worktree {
                        try FleetManagedCheckout.remove(preview, exclusions: exclusions)
                    }
                    outcome.deleted.insert(id)
                } catch {
                    outcome.uncertain.insert(id)
                    outcome.kept[id] = "Removal unconfirmed. Check this worktree and its Git registration. " + error.localizedDescription
                    if error is CancellationError { outcome.cancelled = true; break }
                }
                processed += 1
                continue
            }
            if let cache = scope.cache, let id = batch.first {
                guard permanently else { outcome.kept[id] = "Package cache cleaning requires permanent deletion."; continue }
                progress(processed + 1, ids.count)
                do {
                    try cache.clean()
                    outcome.deleted.insert(id)
                } catch is CancellationError {
                    outcome.kept[id] = "Cleaner stopped. Some cached files may already have been removed. Scan again to measure."
                    outcome.cancelled = true
                    break
                } catch { outcome.kept[id] = error.localizedDescription }
                processed += 1
                continue
            }
            guard let plan = scope.plan else { continue }
            let access = scope.url.startAccessingSecurityScopedResource()
            defer { if access { scope.url.stopAccessingSecurityScopedResource() } }
            let offset = processed
            let result = await plan.clean(ids: Set(batch.map(\.node)), permanently: permanently) {
                item, _ in progress(offset + item, ids.count)
            }
            outcome.deleted.formUnion(result.deleted.map { Item.ID(scope: index, node: $0) })
            outcome.trashed.formUnion(result.trashed.map { Item.ID(scope: index, node: $0) })
            for (node, reason) in result.kept { outcome.kept[Item.ID(scope: index, node: node)] = reason }
            if result.cancelled { outcome.cancelled = true; break }
            processed += batch.count
        }
        if let start, let latest = measureCapacity(), start.matchesAPFSDevice(latest) {
            outcome.target?.latest = latest
        }
        return outcome
    }
}
