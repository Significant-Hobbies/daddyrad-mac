import Foundation
import DiskCore
import Testing
@testable import StorageDaddy

struct LargeStorageReviewTests {
    @Test func omitsCleanedParentsAndTheirContentsOnly() {
        var inventory = LargeStorageEntry.Inventory(entries: ["/tmp/build", "/tmp/build/a/b", "/tmp/build2"].map {
            LargeStorageEntry(url: URL(fileURLWithPath: $0), title: $0, explanation: "", bytes: 1)
        })
        inventory.omitCleanedLocations(["/tmp/build"])
        #expect(inventory.entries.map { $0.id } == ["/tmp/build2"])
    }

    @MainActor @Test func waitsForAlertDismissalAndRejectsAnUnrelatedPersistentSheet() async {
        var checks = 0
        let dismissed = await ExplorerModel.waitForCleanupConfirmation {
            checks += 1
            return checks < 3
        }
        #expect(dismissed)
        #expect(checks == 3)
        let blocked = await ExplorerModel.waitForCleanupConfirmation { true }
        #expect(!blocked)
    }

    @MainActor @Test func movesTheWholeRecognizedBuildFolderAndKeepsTheProject() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let project = root.appendingPathComponent("Fixture")
        let build = project.appendingPathComponent("build")
        let backup = build.appendingPathComponent("release-mac.previous-20261001T012345Z")
        let latest = build.appendingPathComponent("release-mac")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: backup.appendingPathComponent("dd"), withIntermediateDirectories: true)
        try fm.createDirectory(at: latest, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 8_192).write(to: backup.appendingPathComponent("dd/info.plist"))
        let currentArtifact = latest.appendingPathComponent("product")
        try Data([2]).write(to: currentArtifact)
        let source = project.appendingPathComponent("source.txt")
        try Data([3]).write(to: source)
        let entry = try #require(LargeStorageEntry.previousReleaseBuilds(in: root, onVolume: root,
            exclusions: [], minimumBytes: 1).first)
        let suite = "daddyrad.tests.release-folder." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let model = ExplorerModel(developerCleanupPreferences: nil, exclusionPreferences: preferences)
        model.openSpaceTarget(nil, home: root)
        await model.waitForCurrentStorageOperation()
        model.cancelCulpritInventory()

        let blocked = latest.appendingPathComponent(".env.local")
        try Data([4]).write(to: blocked)
        await #expect(throws: (any Error).self) {
            try await model.trashLargeItem(entry) { _ in Issue.record("A folder containing protected data cannot move."); return nil }
        }
        try fm.removeItem(at: blocked)
        let recovered = root.appendingPathComponent("Recovered build")
        try await model.trashLargeItem(entry) { url in
            try fm.moveItem(at: url, to: recovered)
            return recovered
        }
        #expect(!fm.fileExists(atPath: build.path))
        #expect(fm.fileExists(atPath: recovered.appendingPathComponent("release-mac/product").path))
        #expect(fm.fileExists(atPath: recovered.appendingPathComponent("release-mac.previous-20261001T012345Z/dd/info.plist").path))
        #expect(fm.fileExists(atPath: source.path))
        #expect(model.lastTrashedURLs.contains(recovered))
    }

    @MainActor @Test func removesEligibleSelectedWorktreeAndKeepsDirtyAndUnselectedTrees() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let repo = root.appendingPathComponent("Repo")
        let clean = root.appendingPathComponent("Clean")
        let dirty = root.appendingPathComponent("Dirty")
        let unselected = root.appendingPathComponent("Unselected")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: repo, withIntermediateDirectories: true)
        func git(_ arguments: [String]) throws {
            let result = try PackageToolCommand.run(executable: URL(fileURLWithPath: "/usr/bin/git"),
                arguments: arguments, directory: repo)
            try #require(result.status == 0)
        }
        try git(["init", "-q", "--initial-branch=main"])
        try Data([1]).write(to: repo.appendingPathComponent("tracked.txt"))
        try git(["add", "tracked.txt"])
        try git(["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "Fixture"])
        try git(["update-ref", "refs/remotes/origin/main", "HEAD"])
        for checkout in [clean, dirty, unselected] {
            try git(["worktree", "add", "--detach", checkout.path])
        }
        try Data([2]).write(to: dirty.appendingPathComponent("tracked.txt"))
        try git(["init", "-q", "--separate-git-dir", root.appendingPathComponent("Admin").path,
                 root.appendingPathComponent("Separate").path])
        let scan = try await DiskScanner.scan(root: root)
        let candidates = try GitWorktreeManager.discover(in: scan, linkedOnly: true)
        #expect(Set(candidates.map(\.url.lastPathComponent)) == ["Clean", "Dirty", "Unselected"])
        let rows = candidates.filter { $0.url.lastPathComponent != "Unselected" }
        let model = ExplorerModel(developerCleanupPreferences: nil)
        let reviewer = GitWorktreeReviewModel()
        let result = try #require(await reviewer.removeSelected(rows, explorer: model))
        #expect(result.removed.count == 1 && result.kept.count == 1)
        #expect(result.removed == model.cleanedWorktreePaths)
        #expect(!fm.fileExists(atPath: clean.path))
        #expect(fm.fileExists(atPath: dirty.path))
        #expect(fm.fileExists(atPath: unselected.path))
        #expect(fm.fileExists(atPath: repo.path))
    }

    @Test func groupsMeasuredReleaseBackupsWithoutCountingTheCurrentBuild() throws {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let build = scratch.appendingPathComponent("Fixture project/build", isDirectory: true)
        defer { try? fm.removeItem(at: scratch) }

        func makeBuild(_ name: String, marker: String? = "dd/info.plist", size: Int = 8_192) throws -> URL {
            let root = build.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            try Data(repeating: 1, count: size).write(to: root.appendingPathComponent("artifact"))
            if let marker {
                let url = root.appendingPathComponent(marker)
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([1]).write(to: url)
            }
            return root
        }

        let oldest = try makeBuild("release-mac.previous-20261001T012345Z")
        let newest = try makeBuild("release-mac.previous-20261002T012345Z", marker: "Fixture.xcarchive/Info.plist")
        _ = try makeBuild("release-mac", size: 65_536)
        _ = try makeBuild("release-mac.previous-20261003T012345Z", marker: nil, size: 65_536)
        try fm.createSymbolicLink(at: build.appendingPathComponent("release-mac.previous-20261004T012345Z"), withDestinationURL: oldest)

        let first = try #require(LargeStorageEntry.previousReleaseBuilds(in: scratch, onVolume: scratch, exclusions: [],
                                                                     minimumBytes: 1).first)
        #expect(first.url.resolvingSymlinksInPath() == build.resolvingSymlinksInPath())
        #expect(first.knownKind == .releaseBuild && first.ordinaryFile == nil && first.vm == nil)
        #expect(first.explanation.hasPrefix("2 previous builds"))
        let remaining = try #require(LargeStorageEntry.previousReleaseBuilds(in: scratch, onVolume: scratch,
            exclusions: [newest.appendingPathComponent("artifact").path], minimumBytes: 1).first)
        #expect(remaining.explanation.hasPrefix("1 previous build"))
        #expect(first.bytes == remaining.bytes * 2)
        #expect(remaining.releaseFolder == nil)
        let protected = try #require(LargeStorageEntry.previousReleaseBuilds(in: scratch, onVolume: scratch,
            exclusions: [build.appendingPathComponent("release-mac/artifact").path], minimumBytes: 1).first)
        #expect(protected.bytes == first.bytes)
        #expect(protected.releaseFolder == nil)
        #expect(LargeStorageEntry.previousReleaseBuilds(in: scratch, onVolume: scratch, exclusions: []).isEmpty)
    }

    @MainActor @Test func returningToQuickCleanupPreservesFinishedInventory() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let cache = home.appendingPathComponent("Library/Caches/uv")
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        try Data(repeating: 1, count: 101_000_000).write(to: cache.appendingPathComponent("test-cache"))
        let suite = "daddyrad.tests.large-review." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let session = StorageWorkspaceSession(defaults: defaults, standalone: defaults)
        let model = session.model
        model.openSpaceTarget(nil, home: home)
        let searchID = model.culpritSearchID
        await model.waitForCurrentStorageOperation()
        for _ in 0..<200 where model.measuringCulpritInventory { try await Task.sleep(for: .milliseconds(25)) }
        #expect(!model.measuringCulpritInventory)
        let findings = try #require(model.culpritInventory).entries.map(\.id)
        #expect(findings.contains(cache.path))
        session.activate("git-worktrees")
        session.activate("cleanup")
        #expect(model.culpritSearchID == searchID)
        #expect(!model.measuringCulpritInventory)
        #expect(model.culpritInventory?.entries.map(\.id) == findings)
        model.finishCulpritModification(resumeDiscovery: false, changedPath: home.appendingPathComponent("removed").path, capacity: nil)
        #expect(model.measuringCulpritInventory && model.retainingCulpritInventory)
        #expect(model.culpritInventory?.entries.map(\.id) == findings)
        for _ in 0..<200 where model.measuringCulpritInventory { try await Task.sleep(for: .milliseconds(25)) }
        #expect(!model.retainingCulpritInventory)
    }

    @Test func measuresOnlyRecognizedLocationsAndHonorsExclusions() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let base = home.appendingPathComponent("Library/Application Support")
        let model = base.appendingPathComponent("Google/Chrome/OptGuideOnDeviceModel")
        try fm.createDirectory(at: model, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        // A sparse model must not be advertised at its logical size.
        let file = model.appendingPathComponent("weights.bin")
        try Data([1]).write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 500_000_000)
        try handle.close()
        let link = base.appendingPathComponent("Cursor/snapshots")
        try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: model)
        let small = try await LargeStorageEntry.discover(home: home, exclusions: [])
        #expect(small.isEmpty)
        let excluded = try await LargeStorageEntry.discover(home: home, exclusions: [file.path])
        #expect(excluded.isEmpty)
    }
}
