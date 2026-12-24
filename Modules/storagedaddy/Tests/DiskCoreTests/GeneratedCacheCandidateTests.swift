import Foundation
import XCTest
@testable import DiskCore

final class GeneratedCacheCandidateTests: XCTestCase {
    func testSwiftPMCopiesRequirePinnedCleanCheckoutAndRetainedMirror() async throws {
        let fixture = try Fixture()
        defer { fixture.dispose() }
        let dd = fixture.scratch.appendingPathComponent("ScratchDD")
        try fixture.derivedData(dd)
        let store = dd.appendingPathComponent("SourcePackages")
        let copies = store.appendingPathComponent("checkouts")
        let checkout = copies.appendingPathComponent("demo")
        let mirror = store.appendingPathComponent("repositories/demo-12345678")
        let fm = FileManager.default
        try fm.createDirectory(at: copies, withIntermediateDirectories: true)
        let source = fixture.source
        func git(_ path: URL, _ args: String...) throws -> String {
            let p = Process(), output = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", path.path, "-c", "user.name=Fixture", "-c", "user.email=test@example.invalid",
                           "-c", "core.hooksPath=/dev/null"] + args
            p.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
            p.standardOutput = output
            try p.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
        }
        _ = try git(source, "init", "-q")
        _ = try fixture.write("Package.swift", under: source)
        _ = try git(source, "add", "Package.swift")
        _ = try git(source, "commit", "-qm", "fixture")
        let rev = try git(source, "rev-parse", "HEAD")
        _ = try git(source, "clone", "-q", "--bare", source.path, mirror.path)
        _ = try git(source, "clone", "-q", "--no-checkout", mirror.path, checkout.path)
        _ = try git(checkout, "checkout", "-q", "--detach", rev)
        let manifest = store.appendingPathComponent("workspace-state.json")
        let json = """
        {"object":{"dependencies":[{"subpath":"demo","packageRef":{"kind":"remoteSourceControl"},"state":{"name":"sourceControlCheckout","checkoutState":{"revision":"\(rev)"}}}]}}
        """
        try Data(json.utf8).write(to: manifest)
        let old = Date().addingTimeInterval(-3600)
        for case let url as URL in fm.enumerator(at: copies, includingPropertiesForKeys: nil)!.allObjects {
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        let initial = try await fixture.review()
        let item = try XCTUnwrap(initial.first { $0.url.path == copies.path })
        do { try await item.clean(excludedFolders: [source.path]); XCTFail("Excluded project") } catch {}
        let local = try fixture.write("draft", under: checkout)
        XCTAssertFalse(SwiftPackageCopies.verified(copies, store: store, policy: FolderExclusions(paths: [])))
        do { try await item.clean(excludedFolders: []); XCTFail("Untracked work") } catch {}
        XCTAssertTrue(fm.fileExists(atPath: local.path))
        try fm.removeItem(at: local)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: checkout.path)
        let blob = try git(source, "rev-parse", "HEAD:Package.swift")
        let object = mirror.appendingPathComponent("objects/\(blob.prefix(2))/\(blob.dropFirst(2))")
        let saved = source.appendingPathComponent("saved-blob")
        try fm.moveItem(at: object, to: saved)
        XCTAssertFalse(SwiftPackageCopies.verified(copies, store: store, policy: FolderExclusions(paths: [])))
        try fm.moveItem(at: saved, to: object)
        let hook = try fixture.write("draft.sample", under: checkout.appendingPathComponent(".git/hooks"))
        XCTAssertFalse(SwiftPackageCopies.verified(copies, store: store, policy: FolderExclusions(paths: [])))
        try fm.removeItem(at: hook)
        let patch = try fixture.write("draft.patch", under: checkout.appendingPathComponent(".git/info"))
        XCTAssertFalse(SwiftPackageCopies.verified(copies, store: store, policy: FolderExclusions(paths: [])))
        try fm.removeItem(at: patch)
        _ = try git(checkout, "tag", "local-only")
        XCTAssertFalse(SwiftPackageCopies.verified(copies, store: store, policy: FolderExclusions(paths: [])))
        _ = try git(checkout, "tag", "-d", "local-only")
        for case let url as URL in fm.enumerator(at: copies, includingPropertiesForKeys: nil)!.allObjects {
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        let refreshed = try await fixture.review()
        try await XCTUnwrap(refreshed.first { $0.url.path == copies.path }).clean(excludedFolders: [])
        XCTAssertFalse(fm.fileExists(atPath: copies.path))
        XCTAssertTrue(fm.fileExists(atPath: mirror.path))
        XCTAssertTrue(fm.fileExists(atPath: manifest.path))
    }

    func testReleaseCachesKeepArchivesAndUnrecognizedSiblings() async throws {
        let fixture = try Fixture()
        defer { fixture.dispose() }
        let build = fixture.scratch.appendingPathComponent("Demo/build")
        for name in ["release-ios", "release-mac.previous-20261001T012345Z", "unrelated"] {
            let dd = build.appendingPathComponent(name + "/dd")
            try fixture.derivedData(dd)
            _ = try fixture.write("Build/Intermediates.noindex/ArchiveIntermediates/Demo/IntermediateBuildFilesPath/Demo.build/file.o", under: dd)
        }
        let archive = try fixture.write("release-ios/Demo.xcarchive/Info.plist", under: build)
        let initial = try await fixture.review()
        XCTAssertEqual(initial.count, 2)
        let target = try XCTUnwrap(initial.first { $0.url.path.contains("/release-ios/") })
        try await target.clean(excludedFolders: [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.url.path))
        _ = try fixture.write("release-mac.previous-20261001T012345Z/dd/Build/Intermediates.noindex/ArchiveIntermediates/Demo/source.txt", under: build)
        let final = try await fixture.review()
        XCTAssertTrue(final.isEmpty)
    }

    func testTemporaryDerivedDataOffersOnlyBuildCachesAndRechecksReviewedContents() async throws {
        let fixture = try Fixture()
        defer { fixture.dispose() }
        let base = fixture.scratch.appendingPathComponent("sample-run.Ab34De/build")
        try fixture.derivedData(base)
        let candidate = base.appendingPathComponent("Build/Intermediates.noindex")
        let object = try fixture.write("Demo.build/file.o", under: candidate)
        let products = try fixture.write("Build/Products/kept.app/file", under: base)
        let evidence = try fixture.write("Logs/Build/last.xcactivitylog", under: base)
        let outside = try fixture.write("Outside/file", under: fixture.root)
        let alias = base.appendingPathComponent("ModuleCache.noindex")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: outside.deletingLastPathComponent())
        let initial = try await fixture.review()
        XCTAssertEqual(initial.map(\.url.path), [candidate.path])
        let item = try XCTUnwrap(initial.first)
        let change = try fixture.write("Demo.build/late.o", under: candidate)
        do { try await item.clean(excludedFolders: []); XCTFail("changed inventory accepted") } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: change.path))
        let second = try await fixture.review()
        let current = try XCTUnwrap(second.first)
        do { try await current.clean(excludedFolders: [object.path]); XCTFail("new exclusion ignored") } catch {}
        try await current.clean(excludedFolders: [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: candidate.path))
        for kept in [outside, products, evidence, base.appendingPathComponent("info.plist")] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
        }
    }

    func testLiveWorkspaceIncompleteScanAndUnverifiedChromeCopiesStayOut() async throws {
        let fixture = try Fixture()
        defer { fixture.dispose() }
        let base = fixture.home.appendingPathComponent("Library/Developer/Xcode/DerivedData/App-123")
        try fixture.derivedData(base)
        _ = try fixture.write("ModuleCache.noindex/artifact.pcm", under: base)
        _ = try fixture.write("CompilationCache.noindex/.env", under: base)
        let open = try fixture.write("live", under: fixture.source)
        let handle = try FileHandle(forReadingFrom: open)
        let busy = try await fixture.review()
        XCTAssertTrue(busy.isEmpty)
        try handle.close()
        let store = fixture.root.appendingPathComponent("X/com.google.Chrome.code_sign_clone")
        for name in ["AAAAAA", "BBBBBB", "CCCCCC"] {
            let copy = store.appendingPathComponent("code_sign_clone." + name)
            _ = try fixture.write("Google Chrome.app.bundle/Contents/Info.plist", under: copy)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -172800)], ofItemAtPath: copy.path)
        }
        let eligible = try await fixture.review(chromeStore: store)
        XCTAssertEqual(eligible.map(\.url.lastPathComponent), ["ModuleCache.noindex"])
    }

    func testRecognizesTemporaryMetroHashBucketsAndKeepsUnexpectedProjectFiles() async throws {
        let fixture = try Fixture()
        defer { fixture.dispose() }
        let project = fixture.scratch.appendingPathComponent("app-run.Ab34De/webapp")
        let cache = project.appendingPathComponent(".metro-cache")
        _ = try fixture.write("package.json", under: project)
        _ = try fixture.write("metro.config.cjs", under: project)
        _ = try fixture.write("a7/" + String(repeating: "b", count: 68), under: cache)
        let first = try await fixture.review()
        XCTAssertEqual(first.map(\.url.path), [cache.path])
        let note = try fixture.write("research.md", under: cache)
        let after = try await fixture.review()
        XCTAssertTrue(after.isEmpty)
        let reviewed = try XCTUnwrap(first.first)
        do { try await reviewed.clean(excludedFolders: []); XCTFail("unexpected local file accepted") } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: note.path))
    }

    func testChromiumCacheRequiresRecognizedEntriesAndPreservesProfileHistory() async throws {
        let fixture = try Fixture()
        defer { fixture.dispose() }
        // Use an isolated profile whose installed app is not open on the test host.
        let apps = ["Linear", "Cursor", "Slack"]
        let open = try CleanupActiveUse.captureOpenFiles(for: apps.map { "/Applications/" + $0 + ".app" })
        let idle = try XCTUnwrap(apps.first { open.user(of: "/Applications/" + $0 + ".app") == nil })
        let profile = fixture.home.appendingPathComponent("Library/Application Support/" + idle)
        let cache = profile.appendingPathComponent("Cache/Cache_Data")
        _ = try fixture.write("index", under: cache)
        _ = try fixture.write("index-dir/the-real-index", under: cache)
        _ = try fixture.write("0123456789abcdef_0", under: cache)
        let profileData = try fixture.write("IndexedDB/preserved", under: profile)
        let first = try await fixture.review()
        let reviewed = try XCTUnwrap(first.first)
        let extra = try fixture.write("my-record.db", under: cache)
        do { try await reviewed.clean(excludedFolders: []); XCTFail("unrecognized file accepted") } catch {}
        try FileManager.default.removeItem(at: extra)
        let result = try await fixture.review()
        try await XCTUnwrap(result.first).clean(excludedFolders: [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: profileData.path))
    }

    func testSwiftModuleCacheRequiresRecognizedIdleContentsAndRechecksChanges() async throws {
        let fixture = try Fixture()
        defer { fixture.dispose() }
        let project = fixture.scratch.appendingPathComponent("Demo")
        let source = try fixture.write("Package.swift", under: project)
        _ = try fixture.write(".build/build.db", under: project)
        let cache = project.appendingPathComponent(".build/arm64-apple-macosx/debug/ModuleCache")
        let module = try fixture.write("ABC123/AppKit-AB123.pcm", under: cache)
        let fresh = try await fixture.review()
        XCTAssertTrue(fresh.isEmpty)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: module.path)
        let candidates = try await fixture.review()
        let candidate = try XCTUnwrap(candidates.first)
        XCTAssertEqual(candidate.url.path, cache.path)
        let blocked = try await GeneratedCacheCandidate.discover(home: fixture.home, temporary: fixture.scratch,
            chromeStore: nil, excludedFolders: [module.path])
        XCTAssertTrue(blocked.isEmpty)
        let personal = try fixture.write("ABC123/notes.txt", under: cache)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: personal.path)
        let mixed = try await fixture.review()
        XCTAssertTrue(mixed.isEmpty)
        do { try await candidate.clean(excludedFolders: []); XCTFail("Changed cache was removed") } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: personal.path))
        try FileManager.default.moveItem(at: personal, to: project.appendingPathComponent("notes.txt"))
        let approved = try await fixture.review()
        try await XCTUnwrap(approved.first).clean(excludedFolders: [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    func testSharedXcodeCacheRequiresIdleRecognizedFilesAndUnchangedReview() async throws {
        let fixture = try Fixture()
        defer { fixture.dispose() }
        let cache = fixture.home.appendingPathComponent("Library/Developer/Xcode/DerivedData/ModuleCache.noindex")
        let module = try fixture.write("AppKit-AX723.pcm", under: cache)
        let fm = FileManager.default
        let fresh = try await fixture.review()
        XCTAssertTrue(fresh.isEmpty)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: module.path)
        let approved = try await fixture.review()
        let item = try XCTUnwrap(approved.first)
        XCTAssertEqual(item.url.path, cache.path)
        do { try await item.clean(excludedFolders: [module.path]); XCTFail("Excluded cache removed") } catch {}
        let extra = try fixture.write("notes.txt", under: cache)
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: extra.path)
        let mixed = try await fixture.review()
        XCTAssertTrue(mixed.isEmpty)
        do { try await item.clean(excludedFolders: []); XCTFail("Changed cache removed") } catch {}
        XCTAssertTrue(fm.fileExists(atPath: extra.path))
        let sibling = cache.deletingLastPathComponent().appendingPathComponent("notes.txt")
        try fm.moveItem(at: extra, to: sibling)
        let ready = try await fixture.review()
        try await XCTUnwrap(ready.first).clean(excludedFolders: [])
        XCTAssertFalse(fm.fileExists(atPath: module.path))
        XCTAssertTrue(fm.fileExists(atPath: sibling.path))
    }

    private struct Fixture {
        let root: URL
        var scratch: URL { root.appendingPathComponent("tmp") }
        var source: URL { root.appendingPathComponent("Source") }
        var home: URL { root.appendingPathComponent("Home") }
        init() throws {
            let path = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
            defer { free(path) }
            root = URL(fileURLWithPath: String(cString: path)).appendingPathComponent(UUID().uuidString)
            for dir in [scratch, source, home] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        }
        func dispose() { try? FileManager.default.removeItem(at: root) }
        func write(_ name: String, under directory: URL) throws -> URL {
            let file = directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 42, count: 8192).write(to: file)
            return file
        }
        func derivedData(_ url: URL) throws {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let workspace = source.appendingPathComponent("Demo.xcworkspace")
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            _ = try write("contents.xcworkspacedata", under: workspace)
            let data = try PropertyListSerialization.data(fromPropertyList: ["LastAccessedDate": Date(), "WorkspacePath": workspace.path],
                                                           format: .binary, options: 0)
            try data.write(to: url.appendingPathComponent("info.plist"))
        }
        func review(chromeStore: URL? = nil) async throws -> [GeneratedCacheCandidate] {
            try await GeneratedCacheCandidate.discover(home: home, temporary: scratch, chromeStore: chromeStore, excludedFolders: [])
        }
    }
}
