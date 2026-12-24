import Darwin
import Foundation

/// Only detached SwiftPM copies at the exact resolved revision. The workspace
/// state and the independent local repository containing that revision remain.
enum SwiftPackageCopies {
    private static let samples: Set<String> = [
        "applypatch-msg", "commit-msg", "fsmonitor-watchman", "post-update", "pre-applypatch", "pre-commit",
        "pre-merge-commit", "pre-push", "pre-rebase", "pre-receive", "prepare-commit-msg", "push-to-checkout",
        "sendemail-validate", "update"
    ]

    private struct State: Decodable {
        struct Dependency: Decodable {
            struct Reference: Decodable { let kind: String }
            struct Status: Decodable {
                struct Checkout: Decodable { let revision: String }
                let name: String
                let checkoutState: Checkout
            }
            let subpath: String
            let packageRef: Reference
            let state: Status
        }
        struct Object: Decodable { let dependencies: [Dependency] }
        let object: Object
    }

    static func verified(_ copies: URL, store: URL, policy: FolderExclusions) -> Bool {
        if store.lastPathComponent != "SourcePackages" {
            var db = stat()
            guard lstat(store.appendingPathComponent("build.db").path, &db) == 0,
                  db.st_mode & S_IFMT == S_IFREG, db.st_uid == getuid() else { return false }
        }
        let manifest = store.appendingPathComponent("workspace-state.json")
        let repositories = store.appendingPathComponent("repositories")
        guard !policy.blocksCleanup(store), copies.deletingLastPathComponent().path == store.path,
              GeneratedCacheCandidate.physicalDirectory(copies, owned: true),
              GeneratedCacheCandidate.physicalDirectory(repositories, owned: true),
              let names = try? FileManager.default.contentsOfDirectory(atPath: copies.path), !names.isEmpty else { return false }
        let fd = open(manifest.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_size > 0, info.st_size <= 1_048_576,
              let data = try? handle.read(upToCount: Int(info.st_size)), data.count == info.st_size,
              let state = try? JSONDecoder().decode(State.self, from: data),
              state.object.dependencies.count == names.count,
              Set(state.object.dependencies.map(\.subpath)) == Set(names) else { return false }
        for dep in state.object.dependencies {
            let checkout = copies.appendingPathComponent(dep.subpath)
            let admin = checkout.appendingPathComponent(".git")
            let revision = dep.state.checkoutState.revision
            guard !Task.isCancelled, dep.packageRef.kind == "remoteSourceControl",
                  dep.state.name == "sourceControlCheckout", revision.count == 40, revision.allSatisfy(\.isHexDigit),
                  !isSensitivePath(checkout), GeneratedCacheCandidate.physicalDirectory(checkout, owned: true),
                  GeneratedCacheCandidate.physicalDirectory(admin, owned: true),
                  let entries = try? FileManager.default.contentsOfDirectory(atPath: admin.path),
                  Set(entries).isSubset(of: ["HEAD","config","description","hooks","index","info","logs","objects","packed-refs","refs","shallow"]),
                  let head = try? FileManager.default.attributesOfItem(atPath: admin.appendingPathComponent("HEAD").path),
                  head[.type] as? FileAttributeType == .typeRegular,
                  (head[.size] as? NSNumber)?.intValue == 41,
                  (try? String(contentsOf: admin.appendingPathComponent("HEAD"), encoding: .utf8)) == revision + "\n"
            else { return false }
            if entries.contains("hooks") {
                let hooks = admin.appendingPathComponent("hooks")
                guard GeneratedCacheCandidate.physicalDirectory(hooks, owned: true),
                      let names = try? FileManager.default.contentsOfDirectory(atPath: hooks.path),
                      names.allSatisfy({ $0.hasSuffix(".sample") && samples.contains(String($0.dropLast(7))) }) else { return false }
            }
            func git(_ dir: URL, _ args: String...) -> String? {
                GitCheckoutProbe.runLocal(at: dir, arguments: ["--no-lazy-fetch", "--no-replace-objects"] + args,
                                          maximumOutputBytes: 8 * 1024 * 1024)
            }
            guard let keys = git(checkout, "config", "--name-only", "--list", "-z"),
                  !keys.lowercased().split(separator: "\0").contains(where: {
                      $0.hasPrefix("filter.") || $0.hasPrefix("submodule.") || $0 == "core.worktree"
                  }),
                  let origin = git(checkout, "config", "--local", "--get", "remote.origin.url")?.trimmingCharacters(in: .newlines),
                  origin.hasPrefix("/") else { return false }
            guard let path = realpath(origin, nil) else { return false }
            defer { free(path) }
            let mirror = URL(fileURLWithPath: String(cString: path))
            guard mirror.deletingLastPathComponent().path == repositories.path,
                  GeneratedCacheCandidate.physicalDirectory(mirror, owned: true),
                  git(mirror, "rev-parse", "--is-bare-repository") == "true\n",
                  git(mirror, "cat-file", "-t", revision) == "commit\n",
                  let infoFiles = try? FileManager.default.contentsOfDirectory(atPath: mirror.appendingPathComponent("objects/info").path),
                  !infoFiles.contains("alternates"),
                  git(mirror, "fsck", "--connectivity-only", "--no-reflogs", "--no-dangling") == "",
                  git(mirror, "fsck", "--connectivity-only", "--no-reflogs", "--no-dangling", revision) == "",
                  git(checkout, "rev-parse", "--show-toplevel") == checkout.path + "\n",
                  git(checkout, "rev-parse", "HEAD") == revision + "\n",
                  let retained = git(mirror, "for-each-ref", "--format=%(objectname) %(refname)", "refs/tags", "refs/heads"),
                  let refs = git(checkout, "for-each-ref", "--format=%(objectname) %(refname)"),
                  mirrored(refs, in: retained), recognizedMetadata(admin, refs: refs),
                  git(checkout, "rev-list", "--count", "--all", "--reflog", "--not", "--remotes", "--tags", revision) == "0\n",
                  let flags = git(checkout, "ls-files", "-v", "-z"), !flags.isEmpty,
                  flags.split(separator: "\0").allSatisfy({ $0.hasPrefix("H ") }),
                  git(checkout, "status", "--porcelain=v1", "-z", "--untracked-files=all", "--ignored", "--ignore-submodules=none") == ""
            else { return false }
        }
        return true
    }

    // A tag may be outside the current branch history. Require the exact
    // object and name in the retained mirror, including for annotated tags.
    private static func mirrored(_ refs: String, in retained: String) -> Bool {
        let known = Set(retained.split(separator: "\n").map(String.init))
        let objects = Set(known.map { $0.prefix(40) })
        return !known.isEmpty && refs.split(separator: "\n").allSatisfy { line in
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2, parts[0].count == 40 else { return false }
            let name = parts[1]
            if name == "refs/remotes/origin/HEAD" { return objects.contains(parts[0]) }
            let prefix = "refs/remotes/origin/"
            if name.hasPrefix(prefix) {
                return known.contains(String(parts[0]) + " refs/heads/" + name.dropFirst(prefix.count))
            }
            return (name.hasPrefix("refs/tags/") || name.hasPrefix("refs/heads/")) && known.contains(String(line))
        }
    }

    private static func recognizedMetadata(_ admin: URL, refs: String) -> Bool {
        let references = Set(refs.split(separator: "\n").map { String($0.dropFirst(41)) })
        guard let files = try? FileManager.default.subpathsOfDirectory(atPath: admin.path) else { return false }
        for path in files where path.contains("/") {
            let file = admin.appendingPathComponent(path)
            var info = stat()
            guard lstat(file.path, &info) == 0 else { return false }
            if info.st_mode & S_IFMT == S_IFDIR { continue }
            guard info.st_mode & S_IFMT == S_IFREG else { return false }
            switch path {
            case "info/exclude", "logs/HEAD", "objects/info/alternates": continue
            default: break
            }
            if references.contains(path) || (path.hasPrefix("logs/") && references.contains(String(path.dropFirst(5)))) { continue }
            if path.range(of: #"^(hooks/[a-z-]+\.sample|objects/([a-f0-9]{2}/[a-f0-9]{38}|pack/pack-[a-f0-9]{40}\.(idx|pack|rev)))$"#,
                          options: .regularExpression) == nil { return false }
        }
        return true
    }
}
