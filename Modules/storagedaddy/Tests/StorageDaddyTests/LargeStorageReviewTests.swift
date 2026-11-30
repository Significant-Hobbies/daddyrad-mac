import Foundation
import Testing
@testable import StorageDaddy

struct LargeStorageReviewTests {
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
