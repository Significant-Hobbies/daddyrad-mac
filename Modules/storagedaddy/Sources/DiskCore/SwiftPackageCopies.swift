import Darwin
import Foundation

/// Only detached SwiftPM copies at the exact resolved revision. The workspace
/// state and the independent local repository containing that revision remain.
enum SwiftPackageCopies {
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
                      names.allSatisfy({ $0.hasSuffix(".sample") }) else { return false }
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
                  git(checkout, "rev-parse", "--show-toplevel") == checkout.path + "\n",
                  git(checkout, "rev-parse", "HEAD") == revision + "\n",
                  git(checkout, "for-each-ref", "refs/stash") == "",
                  git(checkout, "rev-list", "--count", "--all", "--reflog", "--not", "--remotes") == "0\n",
                  let flags = git(checkout, "ls-files", "-v", "-z"), !flags.isEmpty,
                  flags.split(separator: "\0").allSatisfy({ $0.hasPrefix("H ") }),
                  git(checkout, "status", "--porcelain=v1", "-z", "--untracked-files=all", "--ignored", "--ignore-submodules=none") == ""
            else { return false }
        }
        return true
    }
}
