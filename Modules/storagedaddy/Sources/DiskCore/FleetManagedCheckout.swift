import Darwin
import Foundation

/// Fleet's registry owns leases and deletion receipts for managed checkouts.
public enum FleetManagedCheckout {
    private struct Record: Decodable {
        let id: String
        let path: String
        let state: String
        let repo: String?
    }

    public struct Preview: Sendable {
        public let candidate: GitWorktreeCandidate
        public let head: String
        public let blockers: [String]
        public let ignoredPaths: [String]
        public let eligible: Bool
        package var output: RetiredBuild? = nil

        package func measured(_ tree: GitWorktreeCandidate) -> Self? {
            guard tree.id == candidate.id, tree.device == candidate.device, tree.inode == candidate.inode else { return nil }
            return Self(candidate: tree, head: head, blockers: blockers, ignoredPaths: ignoredPaths, eligible: eligible, output: output)
        }

        public var status: String {
            if eligible { return "Merged · ready to remove" }
            switch blockers.first {
            case "unknown-ignored-data": return "Kept · contains unrecognized ignored files"
            case "merge-not-verified": return "Kept · merge unverified"
            case "command-running", "open-files", "workspace-in-use": return "Kept · in use"
            case "dirty-or-untracked": return "Kept · local changes"
            default: return "Kept · " + (blockers.first?.replacingOccurrences(of: "-", with: " ") ?? "owner verification incomplete")
            }
        }
    }

    private struct Response: Decodable {
        let id: String?
        let path: String?
        let state: String?
        let action: String
        let head: String?
        let blockers: [String]?
        let unknownIgnored: [String]?
    }

    package static func registry(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Fleet/Agent Workspaces.noindex")
    }

    public static func manages(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let root = registry(home: home)
        let parent = url.deletingLastPathComponent()
        return parent.deletingLastPathComponent().standardizedFileURL.path == root.path &&
            ["retired", "worktrees"].contains(parent.lastPathComponent)
    }

    private static func closedRecord(_ url: URL, home: URL) -> Record? {
        let root = registry(home: home)
        guard manages(url, home: home), url.deletingLastPathComponent().lastPathComponent == "retired" else { return nil }
        let id = url.lastPathComponent
        let file = root.appendingPathComponent("manifests").appendingPathComponent(id + ".json")
        guard let meta = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              meta.isRegularFile == true, meta.isSymbolicLink == false, let size = meta.fileSize, size <= 1_048_576,
              let data = try? Data(contentsOf: file), let record = try? JSONDecoder().decode(Record.self, from: data),
              record.id == id, record.path == url.path, record.state == "closed" else { return nil }
        return record
    }

    private static func closed(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        closedRecord(url, home: home) != nil
    }

    /// Inventory only the direct retired checkout directories. One local Git
    /// listing per repository verifies the registrations without walking their contents.
    public static func idleRetired(home: URL, roots: [URL], exclusions: [String]) throws -> [GitWorktreeCandidate] {
        let directory = registry(home: home).appendingPathComponent("retired")
        let excluded = FolderExclusions(paths: exclusions)
        guard FolderExclusions(paths: roots.map(\.path)).contains(directory.path),
              directory.resolvingSymlinksInPath().path == directory.path,
              !excluded.contains(directory.path),
              let children = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        else { return [] }
        var registered: [String: Set<String>] = [:]
        var candidates: [GitWorktreeCandidate] = []
        for child in children.sorted(by: { $0.path < $1.path }) {
            try Task.checkCancellation()
            let url = directory.appendingPathComponent(child.lastPathComponent)
            var metadata = stat(), marker = stat()
            guard !excluded.blocksCleanup(url), lstat(url.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFDIR,
                  lstat(url.appendingPathComponent(".git").path, &marker) == 0, marker.st_mode & S_IFMT == S_IFREG,
                  let repo = closedRecord(url, home: home)?.repo else { continue }
            if registered[repo] == nil, let paths = GitWorktreeManager.registeredLinks(at: url) { registered[repo] = paths }
            guard registered[repo]?.contains(GitWorktreeManager.systemAliases(url.path)) == true else { continue }
            candidates.append(.init(url: url, allocatedBytes: 0, device: UInt64(metadata.st_dev), inode: UInt64(metadata.st_ino)))
        }
        guard !candidates.isEmpty else { return [] }
        let openFiles = try CleanupActiveUse.captureOpenFiles(for: candidates.map { $0.url.path })
        return candidates.filter { openFiles.user(of: $0.url.path) == nil }
    }

    /// Show live and retired checkouts, including pinned, dirty and busy rows.
    /// Only inspect the direct Fleet registry containers during discovery.
    package static func inventory(home: URL, exclusions: [String]) throws -> [GitWorktreeCandidate] {
        let excluded = FolderExclusions(paths: exclusions)
        var candidates: [GitWorktreeCandidate] = []
        for name in ["worktrees", "retired"] {
            let directory = registry(home: home).appendingPathComponent(name)
            guard directory.resolvingSymlinksInPath().path == directory.path, !excluded.contains(directory.path) else { continue }
            let children: [URL]
            do { children = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) }
            catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { continue }
            for child in children.sorted(by: { $0.path < $1.path }) {
                try Task.checkCancellation()
                let url = directory.appendingPathComponent(child.lastPathComponent)
                var root = stat(), marker = stat()
                guard !excluded.contains(url.path), lstat(url.path, &root) == 0, root.st_mode & S_IFMT == S_IFDIR,
                      lstat(url.appendingPathComponent(".git").path, &marker) == 0, marker.st_mode & S_IFMT == S_IFREG
                else { continue }
                // The registry path is enough to show storage and keep it protected.
                // The owner CLI verifies the registration before it can be removed.
                candidates.append(.init(url: url, allocatedBytes: 0, device: UInt64(root.st_dev), inode: UInt64(root.st_ino)))
            }
        }
        return candidates
    }

    package static func inventoryBlocker(_ candidate: GitWorktreeCandidate, exclusions: [String]) throws -> String? {
        if candidate.url.deletingLastPathComponent().lastPathComponent == "worktrees" {
            return "Fleet workspace is open."
        }
        let review = try inspect(candidate, exclusions: exclusions)
        return review.eligible ? nil : review.status
    }

    static func isReserved(_ url: URL) -> Bool { manages(url) && !closed(url) }

    private struct Lease: Decodable {
        let id: String?
        let repo: String?
    }

    private static func hasWorkspaceLease(_ checkout: URL, registry: URL) -> Bool {
        let directory = registry.appendingPathComponent("jobs")
        guard let entries = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return true }
        for file in entries where file.pathExtension == "json" {
            guard let meta = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  meta.isRegularFile == true, meta.isSymbolicLink == false, let size = meta.fileSize, size <= 65_536,
                  let data = try? Data(contentsOf: file), let lease = try? JSONDecoder().decode(Lease.self, from: data),
                  lease.repo != nil || lease.id != nil else { return true }
            if lease.id == checkout.lastPathComponent || lease.repo == checkout.path ||
                lease.repo?.hasPrefix(checkout.path + "/") == true { return true }
        }
        return false
    }

    static func containsReservedProject(_ url: URL) -> Bool {
        let root = registry(home: FileManager.default.homeDirectoryForCurrentUser)
        guard url.path.hasPrefix(root.path + "/") else { return false }
        var ancestor = url
        while ancestor.path != root.path && ancestor.path != "/" {
            if manages(ancestor) { return isReserved(ancestor) || hasWorkspaceLease(ancestor, registry: root) }
            ancestor.deleteLastPathComponent()
        }
        return false
    }

    private static func command(_ candidate: GitWorktreeCandidate, preview: Bool, home: URL) throws -> Response {
        let root = registry(home: home)
        let url = candidate.url
        let executable = home.appendingPathComponent(".local/bin/fleet-workspace")
        var metadata = stat()
        guard closed(url, home: home), url.resolvingSymlinksInPath().path == url.path, lstat(url.path, &metadata) == 0,
              metadata.st_mode & S_IFMT == S_IFDIR, UInt64(metadata.st_dev) == candidate.device,
              UInt64(metadata.st_ino) == candidate.inode, FileManager.default.isExecutableFile(atPath: executable.path)
        else { throw GitWorktreeError.changed }
        let args = ["-p", "(version 1)(allow default)(deny network*)", "/usr/bin/env",
                    "PATH=/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                    executable.path, "close", "--id", url.lastPathComponent, "--root", root.path] + (preview ? ["--dry-run"] : [])
        let result = try PackageToolCommand.run(executable: URL(fileURLWithPath: "/usr/bin/sandbox-exec"),
            arguments: args, directory: root, timeout: preview ? 15 : 180, maximumOutputBytes: 1_048_576,
            requireCompleteOutput: true, mergeStandardError: false)
        guard result.status == 0 else { throw GitWorktreeError.command("Fleet exited with status \(result.status). Refresh the worktree review.") }
        return try JSONDecoder().decode(Response.self, from: Data(result.output.utf8))
    }

    public static func inspect(_ candidate: GitWorktreeCandidate, exclusions: [String],
                               home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> Preview {
        try inspect(candidate, exclusions: exclusions, home: home, measureEligible: false)
    }

    package static func inspect(_ candidate: GitWorktreeCandidate, exclusions: [String], home: URL,
                                measureEligible: Bool) throws -> Preview {
        guard !FolderExclusions(paths: exclusions).blocksCleanup(candidate.url) else { throw GitWorktreeError.unsafe("excluded location") }
        let result = try command(candidate, preview: true, home: home)
        guard result.id == candidate.url.lastPathComponent, result.path == candidate.url.path, result.state == "closed"
        else { throw GitWorktreeError.changed }
        let blockers = result.blockers ?? []
        let head = result.head ?? ""
        let ignored = result.unknownIgnored ?? []
        let eligible = result.action == "delete-worktree" && blockers.isEmpty && ignored.isEmpty
            && [40, 64].contains(head.count) && head.allSatisfy(\.isHexDigit)
        let measured = measureEligible && eligible && candidate.allocatedBytes == 0
            ? try GitWorktreeManager.measure([candidate]).first ?? candidate : candidate
        return Preview(candidate: measured, head: head, blockers: blockers, ignoredPaths: ignored, eligible: eligible)
    }

    public static func remove(_ reviewed: Preview, exclusions: [String], home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let fresh = try inspect(reviewed.candidate, exclusions: exclusions, home: home)
        guard reviewed.eligible, fresh.eligible, fresh.head == reviewed.head else { throw GitWorktreeError.changed }
        let response = try command(reviewed.candidate, preview: false, home: home)
        guard response.action == "delete-worktree", !FileManager.default.fileExists(atPath: reviewed.candidate.url.path)
        else { throw GitWorktreeError.command("Check the Fleet operation receipt and scan again.") }
    }
}

extension FleetManagedCheckout {
    /// Measure and inspect in parallel. A replaced directory cannot inherit a
    /// preview, even if Fleet reuses its name.
    package static func previews(_ candidates: [GitWorktreeCandidate], exclusions: [String],
                                 home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                 progress: @Sendable (Int, Int) async -> Void) async throws -> [Preview] {
        try await withThrowingTaskGroup(of: Preview?.self) { group in
            var pending = candidates.makeIterator()
            func submit() {
                guard let tree = pending.next() else { return }
                group.addTask {
                    try Task.checkCancellation()
                    guard var result = try? inspect(tree, exclusions: exclusions, home: home) else { return nil }
                    if !result.eligible {
                        result.output = try? await RetiredBuild.review(tree, exclusions: exclusions, home: home)
                    }
                    return result
                }
            }
            for _ in 0..<3 { submit() }
            var checked = 0
            var results: [Preview] = []
            while let result = try await group.next() {
                try Task.checkCancellation()
                if let result { results.append(result) }
                submit()
                checked += 1
                if checked == 1 || checked.isMultiple(of: 5) || checked == candidates.count {
                    await progress(checked, candidates.count)
                }
            }
            return results
        }
    }

    /// Only the ignored Astro output, never the checkout or a source folder.
    /// The sole available action is reversible Trash after a second inventory.
    package struct RetiredBuild: Sendable {
        package let tree: GitWorktreeCandidate
        package let scan: ScanResult
        package var url: URL { tree.url.appendingPathComponent("dist") }

        package static func review(_ tree: GitWorktreeCandidate, exclusions: [String],
                                   home: URL = FileManager.default.homeDirectoryForCurrentUser) async throws -> Self? {
            let root = tree.url
            let dist = root.appendingPathComponent("dist")
            var metadata = stat()
            guard lstat(dist.path, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFDIR,
                  metadata.st_uid == getuid(), dist.resolvingSymlinksInPath().path == dist.path,
                  !FolderExclusions(paths: exclusions).blocksCleanup(root),
                  closed(root, home: home), !hasWorkspaceLease(root, registry: registry(home: home)),
                  lstat(root.path, &metadata) == 0, metadata.st_ino == tree.inode,
                  UInt64(UInt32(bitPattern: metadata.st_dev)) == tree.device,
                  CleanupGuidance.isRegenerableFolder(path: dist.path, home: home.path),
                  lstat(dist.appendingPathComponent("client/_astro").path, &metadata) == 0,
                  metadata.st_mode & S_IFMT == S_IFDIR,
                  GitWorktreeManager.registeredLinks(at: root)?.contains(GitWorktreeManager.systemAliases(root.path)) == true,
                  GitCheckoutProbe.runLocal(at: root, arguments: ["ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z", "--", "dist"]) == "dist/\0",
                  GitCheckoutProbe.runLocal(at: root, arguments: ["ls-files", "--cached", "-z", "--", "dist"]) == "",
                  GitCheckoutProbe.runLocal(at: root, arguments: ["status", "--porcelain=v1", "-z", "--untracked-files=all"]) == ""
            else { return nil }
            let scan = try await DiskScanner.scan(root: dist, excludedFolders: exclusions)
            guard scan.errors.isEmpty, scan.skipped == 0, let first = scan.nodes.first,
                  first.device == tree.device, first.allocatedBytes > 0, first.isScanIncomplete != true,
                  scan.nodes.allSatisfy({ !$0.isSymlink && $0.device == tree.device && !CleanupGuidance.isGitCheckoutMarker($0.name) })
            else { return nil }
            return Self(tree: tree, scan: scan)
        }

        package func revalidate(exclusions: [String]) async throws {
            guard let fresh = try await Self.review(tree, exclusions: exclusions) else { throw GitWorktreeError.changed }
            try CleanupPreflight.validateUnchangedTree(reviewed: scan, current: fresh.scan)
            try CleanupActiveUse.validateCacheIsIdle(tree.url)
        }
    }
}
