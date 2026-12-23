import Darwin
import DiskCore
import Foundation

extension LargeStorageEntry {
    static let assetFolders: Set<String> = [
        "sources", "source", "src", "resources", "assets", "public", "vendor", "node_modules",
        "fixtures", "tests", "static", "native-proof", "appicon", "icons", "packages"
    ]

    static func isProjectAsset(_ name: String) -> Bool {
        assetFolders.contains(name.lowercased()) || ["xcassets", "imageset", "appiconset", "app", "bundle"].contains(
            (name.lowercased() as NSString).pathExtension)
    }

    static let evidenceRoots = [".fleet/task-evidence", "Library/Application Support/Fleet/Agent Workspaces.noindex/evidence"]

    // Never infer that a whole evidence directory is disposable. Only present
    // old, individual media files for reversible, explicit review.
    static func evidence(home: URL, exclusions: [String], now: Date = .now) -> Inventory {
        let policy = FolderExclusions(paths: exclusions)
        var result = Inventory()
        var disk = stat()
        guard lstat(home.path, &disk) == 0 else { return result }
        let cutoff = now.addingTimeInterval(-7 * 86400).timeIntervalSince1970
        for relative in evidenceRoots {
            let root = home.appendingPathComponent(relative)
            var info = stat()
            guard root.resolvingSymlinksInPath().path == root.path, !policy.contains(root.path),
                  lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_uid == getuid(), info.st_dev == disk.st_dev,
                  let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            var other: Int64 = 0
            for case let url as URL in walker {
                if Task.isCancelled { return Inventory() }
                let name = url.lastPathComponent.lowercased()
                guard !policy.contains(url.standardizedFileURL.path), !policy.contains(url.resolvingSymlinksInPath().path), !isSensitiveComponent(name),
                      !["backup","recovery","review","receipt","preserv","rollback"].contains(where: name.contains),
                      lstat(url.path, &info) == 0, info.st_uid == getuid(), info.st_dev == disk.st_dev else {
                    walker.skipDescendants()
                    continue
                }
                if info.st_mode & S_IFMT == S_IFDIR {
                    if isProjectAsset(name) || FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) {
                        walker.skipDescendants()
                    }
                    continue
                }
                guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { continue }
                let bytes = Int64(info.st_blocks) * 512
                let stamp = info.st_mtimespec
                guard ["png","jpg","jpeg","mov","mp4","webm","gif"].contains(url.pathExtension.lowercased()),
                      Double(max(stamp.tv_sec, info.st_ctimespec.tv_sec)) < cutoff, bytes > 0 else {
                    other += bytes
                    continue
                }
                let modified = Date(timeIntervalSince1970: Double(stamp.tv_sec) + Double(stamp.tv_nsec) / 1e9)
                let node = DiskNode(id: 1, parent: 0, name: url.lastPathComponent, isDirectory: false,
                    logicalBytes: Int64(info.st_size), allocatedBytes: bytes, modified: modified,
                    device: UInt64(UInt32(bitPattern: info.st_dev)), inode: info.st_ino)
                result.entries.append(Self(url: url, title: url.lastPathComponent,
                    explanation: "Fleet media older than a week. Check the task before moving it to Trash.",
                    bytes: bytes, ordinaryFile: ReviewedFile(root: url.deletingLastPathComponent(), node: node), fleetMedia: true))
            }
            if other > 0 {
                result.entries.append(Self(url: root, title: "Recent and non-media evidence",
                    explanation: "Protected. Includes recent files and documents.", bytes: other, fleetMedia: true))
            }
        }
        return result
    }
}

enum CleanupGroup: String, CaseIterable, Codable {
    case packages, builds, dependencies, fleet, evidence, images, other
    var title: String {
        switch self {
        case .packages: "Package caches"
        case .builds: "Build artifacts"
        case .dependencies: "Installed dependencies"
        case .fleet: "Fleet workspaces"
        case .evidence: "Fleet evidence"
        case .images: "VM images"
        case .other: "Large files"
        }
    }
}

struct CleanupRow: Identifiable {
    let group: CleanupGroup
    let title: String
    let id: String
    let bytes: Int64
    var item: DeveloperCleanupReview.Item?
    var file: LargeStorageEntry?
    var recommended = false
    var reason: String?
    // Combined review is limited to rebuildable items already approved by the
    // native plan. Worktrees, VM images and personal files stay separate.
    var inBatch: Bool {
        guard let item, item.keptReason == nil, item.canDeletePermanently, item.allocatedBytes > 0 else { return false }
        switch group {
        case .packages: return recommended
        case .builds, .dependencies: return true
        default: return false
        }
    }

    /// Select only rebuildable rows, starting with idle package caches.
    /// The target is an estimate. Never fill a gap with a VM, Trash or user data.
    static func selection(for target: Int64, rows: [Self]) -> Set<String> {
        var remaining = target
        var result = Set<String>()
        let eligible = rows.filter(\.inBatch).sorted {
            if $0.recommended != $1.recommended { return $0.recommended }
            if $0.group != $1.group { return $0.group == .builds }
            return $0.bytes > $1.bytes
        }
        for row in eligible where remaining > 0 {
            if result.insert(row.id).inserted { remaining -= row.bytes }
        }
        return result
    }

    static func selectionIDs(_ rows: [Self], in plan: DeveloperCleanupReview, snapshot: UUID?) -> Set<DeveloperCleanupReview.Item.ID>? {
        guard snapshot == plan.id, !rows.isEmpty else { return nil }
        let current = Dictionary(uniqueKeysWithValues: plan.items.map { ($0.id, $0) })
        var ids = Set<DeveloperCleanupReview.Item.ID>()
        for row in rows {
            guard let prior = row.item, let item = current[prior.id], item.path == row.id,
                  item.device == prior.device, item.inode == prior.inode, item.allocatedBytes == row.bytes,
                  item.keptReason == nil, item.canDeletePermanently, ids.insert(item.id).inserted else { return nil }
        }
        return ids
    }

    var trashable: Bool { file?.ordinaryFile != nil || file?.releaseFolder != nil }

    static func ranked(plan: DeveloperCleanupReview?, outcome: DeveloperCleanupReview.Outcome?,
                       entries: [LargeStorageEntry]) -> [Self] {
        var rows: [Self] = []
        if let plan, let device = plan.startupDevice, device != 0 {
            let ready = Set(plan.recommendedItems.map(\.id))
            for item in plan.items where item.device == device && item.canDeletePermanently &&
                item.keptReason == nil && item.allocatedBytes > 0 && outcome?.deleted.contains(item.id) != true &&
                outcome?.trashed.contains(item.id) != true {
                let scope = plan.scopes[item.id.scope]
                let url = URL(fileURLWithPath: item.path)
                let group: CleanupGroup
                if scope.worktree != nil { group = .fleet }
                else if let cache = scope.cache { group = cache.tool == .lume ? .images : .packages }
                else { group = url.lastPathComponent == "node_modules" ? .dependencies : .builds }
                let reason = outcome?.kept[item.id]
                rows.append(Self(group: group, title: scope.generated?.title ?? scope.cache?.displayName ??
                    (group == .fleet ? url.lastPathComponent : url.deletingLastPathComponent().lastPathComponent + " / " + url.lastPathComponent),
                    id: item.path, bytes: item.allocatedBytes, item: outcome == nil ? item : nil,
                    recommended: outcome == nil && ready.contains(item.id), reason: reason))
            }
            let covered = FolderExclusions(paths: rows.map(\.id), resolveAliases: false)
            for tree in plan.idleWorktrees where tree.allocatedBytes > 0 && FleetManagedCheckout.manages(tree.url) &&
                !covered.blocksCleanup(tree.url) {
                let report = plan.checkedWorktrees[tree.id]
                var remaining = tree.allocatedBytes
                if let build = report?.output, let root = build.scan.nodes.first, root.allocatedBytes <= remaining {
                    remaining -= root.allocatedBytes
                    if !plan.removedLocations.contains(build.url.path) {
                        let entry = LargeStorageEntry(url: build.url, title: tree.url.lastPathComponent + " / dist",
                            explanation: "Ignored Astro build output. Moving it to Trash keeps the checkout and its source files.",
                            bytes: root.allocatedBytes, retiredBuild: build, releaseFolder: .init(root: tree.url, node: root))
                        rows.append(Self(group: .fleet, title: entry.title, id: entry.id, bytes: entry.bytes,
                                         file: entry, reason: entry.explanation))
                    }
                }
                let fallback = plan.projectsMeasured ? "No verified removal available" : "Awaiting eligibility checks"
                rows.append(Self(group: .fleet, title: tree.url.lastPathComponent, id: tree.id,
                    bytes: remaining, reason: report?.status ?? fallback))
            }
            let measured = FolderExclusions(paths: rows.map(\.id), resolveAliases: false)
            for held in plan.withheld where held.item.device == device && held.item.allocatedBytes > 0 &&
                !measured.blocksCleanup(URL(fileURLWithPath: held.item.path)) {
                let url = URL(fileURLWithPath: held.item.path)
                let cache = plan.scopes[held.item.id.scope].cache
                rows.append(Self(group: cache != nil ? .packages : url.lastPathComponent == "node_modules" ? .dependencies : .builds,
                    title: cache?.displayName ?? url.lastPathComponent, id: held.item.path, bytes: held.item.allocatedBytes, reason: held.reason))
            }
        }
        let covered = FolderExclusions(paths: rows.map(\.id), resolveAliases: false)
        for file in entries {
            if file.knownKind == .releaseBuild && !covered.contains(file.id) {
                let nested = rows.filter { $0.id.hasPrefix(file.id + "/") }.reduce(Int64(0)) { $0 + $1.bytes }
                let note = nested > 0 ? " Cache bytes are listed separately. Trash moves the entire backup." : ""
                rows.append(Self(group: .other, title: file.title, id: file.id, bytes: max(0, file.bytes - nested),
                                 file: file, reason: file.explanation + note))
                continue
            }
            guard !covered.blocksCleanup(file.url) else { continue }
            let group: CleanupGroup = file.fleetMedia ? .evidence : file.vm != nil ? .images : file.knownKind == .uv ? .packages : .other
            rows.append(Self(group: group, title: file.title, id: file.id, bytes: file.bytes, file: file, reason: file.explanation))
        }
        var seen = Set<String>()
        return rows.filter { seen.insert($0.id).inserted }.sorted { $0.bytes > $1.bytes }
    }
}
