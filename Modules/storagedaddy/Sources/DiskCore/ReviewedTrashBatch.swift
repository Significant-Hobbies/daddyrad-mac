import Darwin
import Foundation

/// A Trash action over exact reviewed children. Other files in the containing
/// folder can continue to change while the user reviews the batch.
package struct ReviewedTrashBatch: Sendable {
    struct Item: Sendable {
        let node: DiskNode
        let tree: ScanResult?
    }

    package let root: URL
    let items: [Item]
    private let device: UInt64
    private let inode: UInt64
    package var count: Int { items.count }
    package var bytes: Int64 { items.reduce(0) { $0 + $1.node.allocatedBytes } }
    package var paths: [String] { items.map { root.appendingPathComponent($0.node.name).path } }

    private init?(root: URL, items: [Item]) {
        var metadata = stat()
        guard !items.isEmpty, GeneratedCacheCandidate.physicalDirectory(root, owned: true),
              lstat(root.path, &metadata) == 0 else { return nil }
        self.root = root
        self.items = items
        device = UInt64(metadata.st_dev)
        inode = metadata.st_ino
    }

    package static func wranglerLogs(home: URL, exclusions: [String], now: Date = .now) throws -> Self? {
        try oldDownloadsOrLogs(in: home.appendingPathComponent("Library/Preferences/.wrangler/logs"),
                               exclusions: exclusions, now: now) {
            $0.wholeMatch(of: /wrangler-[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}_[0-9]+\.log/) != nil
        }
    }

    package static func homebrewDownloads(home: URL, exclusions: [String], now: Date = .now) throws -> Self? {
        try oldDownloadsOrLogs(in: home.appendingPathComponent("Library/Caches/Homebrew/downloads"),
                               exclusions: exclusions, now: now) {
            $0.wholeMatch(of: /[0-9a-f]{64}--.+/) != nil && !$0.hasSuffix(".incomplete")
        }
    }

    private static func oldDownloadsOrLogs(in root: URL, exclusions: [String], now: Date,
                                           matches: (String) -> Bool) throws -> Self? {
        let excluded = FolderExclusions(paths: exclusions)
        guard !excluded.contains(root.path), GeneratedCacheCandidate.physicalDirectory(root, owned: true),
              let children = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        else { return nil }
        let cutoff = now.addingTimeInterval(-7 * 86_400)
        var items: [Item] = []
        for url in children {
            try Task.checkCancellation()
            let name = url.lastPathComponent
            guard matches(name), !excluded.blocksCleanup(url) else { continue }
            var metadata = stat()
            guard lstat(url.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG,
                  metadata.st_uid == getuid(), metadata.st_nlink == 1 else { continue }
            let modified = Date(timeIntervalSince1970: Double(metadata.st_mtimespec.tv_sec)
                                + Double(metadata.st_mtimespec.tv_nsec) / 1_000_000_000)
            guard modified < cutoff else { continue }
            items.append(Item(node: DiskNode(id: 0, parent: nil, name: name, isDirectory: false,
                logicalBytes: metadata.st_size, allocatedBytes: Int64(metadata.st_blocks) * 512, modified: modified,
                device: UInt64(metadata.st_dev), inode: metadata.st_ino), tree: nil))
        }
        return Self(root: root, items: items)
    }

    package static func buildFolders(root: URL, folders: [URL], exclusions: [String]) async throws -> Self? {
        let excluded = FolderExclusions(paths: exclusions)
        var items: [Item] = []
        for folder in folders {
            try Task.checkCancellation()
            do {
                guard folder.deletingLastPathComponent().path == root.path, !excluded.blocksCleanup(folder),
                      GeneratedCacheCandidate.physicalDirectory(folder, owned: true),
                      GeneratedCacheCandidate.untrackedIfInCheckout(folder, reviewedFolder: true) else { continue }
                let scan = try await DiskScanner.scan(root: folder, excludedFolders: exclusions)
                guard validBuildTree(scan), let node = scan.nodes.first, node.allocatedBytes > 0 else { continue }
                items.append(Item(node: node, tree: scan))
            } catch is CancellationError { throw CancellationError() }
            catch { continue }
        }
        return Self(root: root, items: items)
    }

    private static func validBuildTree(_ scan: ScanResult) -> Bool {
        scan.skipped == 0 && scan.errors.isEmpty && scan.nodes.first?.isScanIncomplete != true &&
            !scan.nodes.contains { CleanupGuidance.isGitCheckoutMarker($0.name) }
    }

    package struct Staged: Sendable {
        package let url: URL
        fileprivate let root: URL
        fileprivate let device: UInt64
        fileprivate let inode: UInt64
        fileprivate var names: [String] = []

        package func validate() throws {
            try validateIdentity()
            guard Set(try FileManager.default.contentsOfDirectory(atPath: url.path)) == Set(names) else {
                throw CleanupPreflightError.changedRecord(path: url.path)
            }
        }

        private func validateIdentity() throws {
            var state = stat()
            guard GeneratedCacheCandidate.physicalDirectory(url, owned: true), lstat(url.path, &state) == 0,
                  UInt64(state.st_dev) == device, state.st_ino == inode else {
                throw CleanupPreflightError.changedRecord(path: url.path)
            }
        }

        package func restore() throws {
            try validateIdentity()
            for name in names.reversed() {
                let original = root.appendingPathComponent(name)
                let claimed = url.appendingPathComponent(name)
                guard renamex_np(claimed.path, original.path, UInt32(RENAME_EXCL)) == 0 else {
                    throw DiskAnalysisError.unsafePath(path: url.path, reason: "Remaining reviewed items are kept here because their original paths could not be restored.")
                }
            }
            guard rmdir(url.path) == 0 else {
                throw DiskAnalysisError.unsafePath(path: url.path, reason: "New items in the temporary folder were kept.")
            }
        }
    }

    package func stage(exclusions: [String]) async throws -> Staged {
        let excluded = FolderExclusions(paths: exclusions)
        guard !excluded.contains(root.path), GeneratedCacheCandidate.physicalDirectory(root, owned: true),
              !FleetManagedCheckout.containsReservedProject(root) else {
            throw CleanupPreflightError.excludedFolder(root.path)
        }
        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        let source = open(root.path, flags)
        guard source >= 0 else { throw CleanupPreflightError.changedRecord(path: root.path) }
        defer { close(source) }
        var metadata = stat()
        guard fstat(source, &metadata) == 0, UInt64(metadata.st_dev) == device, metadata.st_ino == inode else {
            throw CleanupPreflightError.changedRecord(path: root.path)
        }

        let urls = items.map { root.appendingPathComponent($0.node.name) }
        for (item, url) in zip(items, urls) {
            guard !excluded.blocksCleanup(url), item.node.device == device else {
                throw CleanupPreflightError.excludedFolder(url.path)
            }
            try CleanupSafety.validate(url: url, expected: item.node, root: root)
            if item.tree != nil, !GeneratedCacheCandidate.untrackedIfInCheckout(url, reviewedFolder: true) {
                throw CleanupPreflightError.changedRecord(path: url.path)
            }
        }
        try CleanupActiveUse.validate(urls: urls)
        try Task.checkCancellation()

        let staging = root.appendingPathComponent("StorageDaddy reviewed cleanup " + UUID().uuidString)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let destination = openat(source, staging.lastPathComponent, flags)
        guard destination >= 0 else { throw CleanupPreflightError.changedRecord(path: staging.path) }
        guard fstat(destination, &metadata) == 0 else {
            close(destination)
            throw CleanupPreflightError.changedRecord(path: staging.path)
        }
        var result = Staged(url: staging, root: root, device: UInt64(metadata.st_dev), inode: metadata.st_ino)
        do {
            do {
                defer { close(destination) }
                for item in items {
                    try Task.checkCancellation()
                    let name = item.node.name
                    let started = renameatx_np(source, name, destination, name, UInt32(RENAME_EXCL))
                    guard started == 0 else { throw CleanupPreflightError.changedRecord(path: root.appendingPathComponent(name).path) }
                    result.names.append(name)
                    let claimed = staging.appendingPathComponent(name)
                    try CleanupSafety.validate(url: claimed, expected: item.node, root: staging)
                    if let reviewed = item.tree {
                        let fresh = try await DiskScanner.scan(root: claimed, excludedFolders: exclusions)
                        guard Self.validBuildTree(fresh) else { throw CleanupPreflightError.changedRecord(path: claimed.path) }
                        try CleanupPreflight.validateUnchangedTree(reviewed: reviewed, current: fresh)
                    }
                }
            }
            try CleanupActiveUse.validate(urls: [staging])
            try Task.checkCancellation()
            return result
        } catch {
            try result.restore()
            throw error
        }
    }
}
