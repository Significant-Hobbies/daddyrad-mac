import Darwin
import Foundation
import DiskCore
import Testing
@testable import StorageDaddy

struct DeveloperCleanupReviewTests {
    @Test func targetUsesExactBytesInsteadOfRoundedUsage() throws {
        let over = try #require(StartupCapacity(total: 401, available: 100))
        #expect(over.usedPercent == 75)
        #expect(over.bytesTo75Percent == 1)
        #expect(StartupCapacity(total: 401, available: 101)?.bytesTo75Percent == 0)
        #expect(StartupCapacity(total: Int64.max, available: 0)?.bytesTo75Percent == Int64.max / 4 + 1)
    }

    @Test func targetKeepsAllItemsUntilCapacityIsVerifiedAndStopsAfterLargest() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let projects = [root.appendingPathComponent("small"), root.appendingPathComponent("large")]
        for (index, project) in projects.enumerated() {
            let dependencies = project.appendingPathComponent("node_modules")
            try fm.createDirectory(at: dependencies, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: project.appendingPathComponent("package.json"))
            try Data(repeating: 7, count: (index + 1) * 32_768).write(to: dependencies.appendingPathComponent("data"))
        }
        let prepared = try await DeveloperCleanupReview.prepare(roots: projects, excludedFolders: [],
                                                                promptAvoidance: [], home: root.path)
        let device = try #require(prepared.items.first?.device)
        let plan = prepared.reclaimable(on: device)
        try #require(plan.targetItems.count == 2)
        let largest = plan.targetItems[0]
        let smallest = plan.targetItems[1]
        #expect(largest.path.hasPrefix(projects[1].path + "/"))
        let ids = Set(plan.targetItems.map(\.id))
        let start = try #require(StartupCapacity(total: 1000, available: 200, apfsDataDevice: "disk1s1"))
        let otherDisk = try #require(StartupCapacity(total: 1000, available: 200, apfsDataDevice: "disk2s1"))
        let skipped = await plan.clean(ids: ids, permanently: true, toward75Percent: start,
                                       measureCapacity: { otherDisk }, progress: { _, _ in })
        #expect(skipped.target?.stoppedWithoutCapacity == true)
        #expect(skipped.deleted.isEmpty)
        #expect(fm.fileExists(atPath: largest.path) && fm.fileExists(atPath: smallest.path))

        let outcome = await plan.clean(ids: ids, permanently: true, toward75Percent: start, measureCapacity: {
            FileManager.default.fileExists(atPath: largest.path) ? start :
                StartupCapacity(total: 1000, available: 250, apfsDataDevice: "disk1s1")
        }, progress: { _, _ in })
        #expect(outcome.deleted == [largest.id])
        #expect(outcome.target?.latest?.bytesTo75Percent == 0)
        #expect(!fm.fileExists(atPath: largest.path) && fm.fileExists(atPath: smallest.path))
    }

    @Test func recommendedItemsExcludeDependenciesAndReviewedStores() {
        let home = URL(fileURLWithPath: "/example", isDirectory: true)
        func cache(_ tool: PackageCacheTool) -> SpaceTargetCache {
            let url = home.appendingPathComponent(tool.rawValue)
            return SpaceTargetCache(tool: tool, executable: url, home: home, directory: url, measured: url,
                                    device: 1, inode: 1, bytes: 4096, exclusions: [])
        }
        let project = home.appendingPathComponent("project")
        let npm = cache(.npm), uv = cache(.uv), pnpm = cache(.pnpm)
        let scopes = [
            DeveloperCleanupReview.Scope(url: project),
            .init(url: npm.directory, cache: npm),
            .init(url: uv.directory, cache: uv),
            .init(url: pnpm.directory, cache: pnpm),
        ]
        let paths = [project.appendingPathComponent("node_modules"), npm.measured, uv.measured, pnpm.measured]
        let items = paths.enumerated().map { index, path in
            DeveloperCleanupReview.Item(id: .init(scope: index, node: 0), path: path.path, allocatedBytes: 4096,
                                        keptReason: nil, canDeletePermanently: true, device: 1, inode: 1)
        }
        let plan = DeveloperCleanupReview(scopes: scopes, items: items)
        #expect(plan.recommendedItems.map(\.id) == [items[1].id])
    }

    @MainActor @Test func coreCleanupPublishesReadyRetiredWorktreesWhileProjectsAreStillScanning() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let repo = home.appendingPathComponent("Projects/source")
        let registry = home.appendingPathComponent("Library/Application Support/Fleet/Agent Workspaces.noindex")
        let checkout = registry.appendingPathComponent("retired/reviewed")
        let manifests = registry.appendingPathComponent("manifests")
        let bin = home.appendingPathComponent(".local/bin")
        for directory in [repo, checkout.deletingLastPathComponent(), manifests, bin] {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        for arguments in [
            ["init", "--quiet", "--initial-branch=main"],
            ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--allow-empty", "-qm", "fixture"],
            ["worktree", "add", "--detach", checkout.path]
        ] {
            let result = try PackageToolCommand.run(executable: URL(fileURLWithPath: "/usr/bin/git"),
                                                     arguments: arguments, directory: repo)
            try #require(result.status == 0)
        }
        let manifest = ["id": "reviewed", "state": "closed", "path": checkout.path, "repo": repo.path]
        try JSONEncoder().encode(manifest).write(to: manifests.appendingPathComponent("reviewed.json"))
        let script = """
        #!/bin/sh
        set -eu
        test "$1 $2 $3 $4 $6" = 'close --id reviewed --root --dry-run'
        printf '{"id":"reviewed","state":"closed","path":"%s/retired/reviewed","action":"delete-worktree","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","blockers":[],"unknownIgnored":[]}' "$5"
        """
        let executable = bin.appendingPathComponent("fleet-workspace")
        try Data(script.utf8).write(to: executable)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)

        let model = ExplorerModel(developerCleanupPreferences: nil, quickProjectPlanner: { roots, _, _ in
            if roots.map(\.path) == [checkout.deletingLastPathComponent().path] {
                try await Task.sleep(for: .milliseconds(100))
                return DeveloperCleanupReview(scopes: [], items: [])
            }
            try await Task.sleep(for: .seconds(30))
            return DeveloperCleanupReview(scopes: [], items: [])
        })
        model.openSpaceTarget(nil, home: home)
        for _ in 0..<400 where model.developerCleanupPlan?.items.contains(where: { $0.path == checkout.path }) != true {
            try await Task.sleep(for: .milliseconds(25))
        }
        let published = model.developerCleanupPlan
        #expect(published?.items.contains(where: { $0.path == checkout.path && $0.allocatedBytes > 0 }) == true)
        #expect(published?.projectsMeasured == false)
        #expect(model.measuringCulprits)
        model.cancel()
        await model.waitForCurrentStorageOperation()
        #expect(fm.fileExists(atPath: checkout.path))
    }

    @MainActor @Test func uvPruneTargetsOnlyTheReviewedIdleCache() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let cache = home.appendingPathComponent(".cache/uv")
        let bin = home.appendingPathComponent(".local/bin")
        for directory in [cache, bin] { try fm.createDirectory(at: directory, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: home) }
        let executable = bin.appendingPathComponent("uv")
        let script = """
        #!/bin/sh
        if [ "$1 $2" = "cache dir" ]; then
          if test -f "$PWD/swap"; then
            /bin/mv "$PWD/.cache/uv" "$PWD/.cache/moved"
            /bin/mkdir "$PWD/.cache/uv"
          fi
          printf '%s\n' "$PWD/.cache/uv"
          exit 0
        fi
        test "$1 $2 $3 $5" = "--offline --no-config cache --cache-dir" || exit 2
        if [ "$4" = clean ]; then
          test "$6" -ef "$PWD/.cache/uv" && test "$UV_LOCK_TIMEOUT" = 2 || exit 5
          /usr/bin/touch "$6/cleared"
          exit $?
        fi
        test "$4" = prune || exit 2
        test "$6" -ef "$PWD/.cache/uv" && test "$UV_LOCK_TIMEOUT" = 2 || exit 3
        /bin/rm "$PWD/outside" 2>/dev/null && exit 4
        /bin/rm "$6/unused"
        """
        try Data(script.utf8).write(to: executable)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let unused = cache.appendingPathComponent("unused")
        let outside = home.appendingPathComponent("outside")
        try Data([1]).write(to: unused)
        try Data([1]).write(to: outside)
        let review = try SpaceTargetCache.reviewUV(directory: cache, home: home, exclusions: [], measuredBytes: 4096)
        #expect(throws: (any Error).self) { try review.pruneUV(exclusions: [unused.path]) }
        #expect(fm.fileExists(atPath: unused.path))
        let model = ExplorerModel(developerCleanupPreferences: nil, quickProjectPlanner: { _, _, _ in
            try await Task.sleep(for: .seconds(30))
            return DeveloperCleanupReview(scopes: [], items: [])
        })
        model.openSpaceTarget(nil, home: home)
        let searchID = model.culpritSearchID
        #expect(model.measuringCulprits)
        _ = try await model.pruneReviewedUVCache(review)
        #expect(model.measuringCulprits && model.culpritSearchID == searchID)
        model.cancel()
        await model.waitForCurrentStorageOperation()
        #expect(fm.fileExists(atPath: outside.path))
        #expect(!fm.fileExists(atPath: unused.path))
        let cleared = cache.appendingPathComponent("cleared")
        #expect(!fm.fileExists(atPath: cleared.path))
        #expect(throws: (any Error).self) { try review.pruneUV(exclusions: [unused.path], clear: true) }
        try review.pruneUV(exclusions: [], clear: true)
        #expect(fm.fileExists(atPath: cleared.path))
        let swap = home.appendingPathComponent("swap")
        try Data([1]).write(to: swap)
        #expect(throws: (any Error).self) { try review.pruneUV(exclusions: [], clear: true) }
        #expect(!fm.fileExists(atPath: cleared.path))
        try fm.removeItem(at: swap)
        let previous = cache.deletingLastPathComponent().appendingPathComponent("previous")
        try fm.moveItem(at: cache, to: previous)
        try fm.createDirectory(at: cache, withIntermediateDirectories: false)
        try Data([2]).write(to: unused)
        #expect(throws: (any Error).self) { try review.pruneUV(exclusions: []) }
        #expect(try Data(contentsOf: unused) == Data([2]))
    }

    @MainActor @Test func selectionMessageDescribesTheReviewedDisposition() {
        #expect(DeveloperCleanupView.selectionConsequence(count: 0, permanentCount: 0) == "Select an item to clean up.")
        #expect(DeveloperCleanupView.selectionConsequence(count: 1, permanentCount: 0).contains("restore items from Trash"))
        #expect(DeveloperCleanupView.selectionConsequence(count: 1, permanentCount: 1).contains("cannot be undone"))
        #expect(DeveloperCleanupView.selectionConsequence(count: 3, permanentCount: 1).contains("1 to delete permanently · 2 to Trash"))
    }

    @MainActor @Test func largePersonalFilesCanBeReviewedAndTrashedWithoutCapacityOrADeveloperPlan() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let projects = home.appendingPathComponent("Projects")
        let nested = projects.appendingPathComponent("Samples")
        let skip = projects.appendingPathComponent("Private")
        let modules = projects.appendingPathComponent("node_modules")
        let temporaryTrash = home.appendingPathComponent("Trash")
        for dir in [nested, skip, modules, temporaryTrash] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        defer { try? fm.removeItem(at: home) }
        let recording = nested.appendingPathComponent("recording.mov")
        let archive = projects.appendingPathComponent("installer.zip")
        let bytes = Data(repeating: 42, count: 65536)
        try bytes.write(to: recording)
        for url in [archive, skip.appendingPathComponent("keep"), modules.appendingPathComponent("library"),
                    projects.appendingPathComponent("credentials.json")] {
            try Data(repeating: 1, count: 8192).write(to: url)
        }
        try fm.createSymbolicLink(at: projects.appendingPathComponent("alias.mov"), withDestinationURL: recording)
        let rows = LargeStorageEntry.ordinaryFiles(in: [projects, nested], exclusions: [skip.path],
                                                  volume: home, minimumBytes: 4096).entries
        #expect(rows.map(\.title) == ["recording.mov", "installer.zip"])
        let first = try #require(rows.first)
        let second = try #require(rows.first { $0.url.lastPathComponent == archive.lastPathComponent })
        let model = ExplorerModel(developerCleanupPreferences: nil)
        model.openSpaceTarget(nil, home: home)
        await model.waitForCurrentStorageOperation()
        #expect(model.isFindingStorageCulprits)
        model.cancel()
        #expect(!model.culpritInventoryCancelled, "Cancelling another operation must not relabel a completed scan")
        model.cancelCulpritInventory()
        #expect(model.culpritInventoryCancelled)
        #expect(model.developerCleanupSelectedIDs.isEmpty)
        // The same path now names a different file.
        try fm.moveItem(at: archive, to: home.appendingPathComponent("original.zip"))
        try bytes.write(to: archive)
        var moved = false
        await #expect(throws: (any Error).self) {
            try await model.trashLargeItem(second) { _ in moved = true; return nil }
        }
        #expect(!moved)
        #expect(try Data(contentsOf: archive) == bytes)
        let recovered = temporaryTrash.appendingPathComponent(recording.lastPathComponent)
        try await model.trashLargeItem(first) { url in
            try fm.moveItem(at: url, to: recovered)
            return recovered
        }
        #expect(!fm.fileExists(atPath: recording.path))
        #expect(try Data(contentsOf: recovered) == bytes)
        #expect(model.lastTrashedURLs.contains(recovered))
        #expect(fm.fileExists(atPath: skip.appendingPathComponent("keep").path))
    }

    @Test func automaticCleanupWithholdsSharedPnpmAndProtectsGuestsWhileExplicitPruneUsesReviewedStore() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: home) }
        let bin = home.appendingPathComponent(".local/bin")
        let store = home.appendingPathComponent("Library/pnpm/store/v11/v10")
        let blobs = store.appendingPathComponent("files/ab")
        let cache = home.appendingPathComponent(".lume/cache")
        let registry = cache.appendingPathComponent("ghcr")
        let guest = home.appendingPathComponent(".lume/installed/disk.img")
        for dir in [bin, blobs, registry, guest.deletingLastPathComponent()] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let image = registry.appendingPathComponent("fixture-image")
        let free = blobs.appendingPathComponent(String(repeating: "a", count: 126))
        let linked = blobs.appendingPathComponent(String(repeating: "b", count: 126))
        let installed = home.appendingPathComponent("installed.js")
        for file in [image, guest, free, linked] { try Data(repeating: 7, count: 65_536).write(to: file) }
        try fm.linkItem(at: linked, to: installed)
        let pnpm = """
        #!/bin/sh
        if [ "$1 $2" = 'store path' ]; then echo "$PWD/Library/pnpm/store/v11/v10"; exit; fi
        test "$1" = --store-dir && test "$2" -ef "$PWD/Library/pnpm/store/v11/v10" || exit 2
        case "$3" in --config.cache-dir=*) ;; *) exit 3 ;; esac
        test "$4 $5" = 'store prune' || exit 4
        /bin/rm "$PWD/Library/pnpm/store/v11/v10/files/ab/\(free.lastPathComponent)"
        """
        let lume = """
        #!/bin/sh
        if [ "$1 $2" = 'config get' ]; then
          printf '%s\\n' 'Cache directory: ~/.lume/cache' 'Configured VM storage locations:' '  - home: ~/.lume (default)'
          exit
        fi
        test "$1" = prune || exit 5
        /bin/rm "$PWD/.lume/installed/disk.img" 2>/dev/null && exit 6
        /bin/rm "$PWD/.lume/cache/ghcr/fixture-image"
        """
        for (name, script) in [("pnpm", pnpm), ("lume", lume)] {
            let file = bin.appendingPathComponent(name)
            try Data(script.utf8).write(to: file)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        }
        let blocked = try SpaceTargetCache.discoverManagedStores(home: home, exclusions: [image.path, free.path])
        #expect(blocked.isEmpty)
        let caches = try SpaceTargetCache.discoverManagedStores(home: home, exclusions: [])
        #expect(caches.count == 2)
        let pnpmRow = try #require(caches.first { $0.tool == .pnpm })
        var metadata = stat()
        #expect(lstat(free.path, &metadata) == 0)
        #expect(pnpmRow.bytes == Int64(metadata.st_blocks) * 512)
        let review = DeveloperCleanupReview(scopes: [], items: []).reclaimable(on: pnpmRow.device, caches: caches)
        let ids = Set(review.items.map(\.id))
        #expect(ids.count == 1)
        #expect(review.withheld.contains { $0.item.path == store.path })
        let outcome = await review.clean(ids: ids, permanently: true) { _, _ in }
        #expect(outcome.deleted == ids, "Kept reasons: \(outcome.kept)")
        #expect(fm.fileExists(atPath: free.path))
        let explicit = try pnpmRow.tool.pruneReviewedStore(executable: pnpmRow.executable, directory: store, home: home)
        #expect(explicit.status == 0)
        #expect(!fm.fileExists(atPath: free.path))
        #expect(!fm.fileExists(atPath: image.path))
        #expect(fm.fileExists(atPath: installed.path))
        #expect(fm.fileExists(atPath: linked.path))
        #expect(fm.fileExists(atPath: guest.path))
    }

    @Test func targetCacheRechecksExclusionsAndFolderIdentityAndUsesReviewedCommand() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("target-cache-\(UUID())").resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: home) }
        let bin = home.appendingPathComponent(".local/bin")
        let directory = home.appendingPathComponent(".cache/uv")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 65536).write(to: directory.appendingPathComponent("entry"))
        let script = bin.appendingPathComponent("uv")
        let commands = """
        #!/bin/sh
        case "$1 $2" in
          'cache dir') echo "$PWD/.cache/uv" ;;
          'cache clean') test "$3" = --cache-dir && test "$4" -ef "$PWD/.cache/uv" && touch "$PWD/confirmed" ;;
          *) exit 1 ;;
        esac
        """
        try Data(commands.utf8).write(to: script)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        #expect(try SpaceTargetCache.discover(home: home, exclusions: [directory.appendingPathComponent("entry").path]).isEmpty)
        let caches = try SpaceTargetCache.discover(home: home, exclusions: [])
        let cache = try #require(caches.first)
        let review = DeveloperCleanupReview(scopes: [], items: []).reclaimable(on: cache.device, caches: caches)
        let selected = Set(review.items.map(\.id))
        #expect(selected.count == 1)
        #expect(!fm.fileExists(atPath: home.appendingPathComponent("confirmed").path))
        let lockFile = directory.appendingPathComponent(".lock")
        let holder = open(lockFile.path, O_RDWR | O_CREAT | O_EXCL, 0o600)
        try #require(holder >= 0)
        defer { close(holder) }
        try #require(flock(holder, LOCK_SH | LOCK_NB) == 0)
        let busyReview = DeveloperCleanupReview(scopes: [], items: []).reclaimable(on: cache.device, caches: caches)
        #expect(busyReview.items.isEmpty)
        #expect(busyReview.withheld.first?.item.allocatedBytes == cache.bytes)
        #expect(busyReview.withheld.first?.reason.contains("active uv task") == true)
        let becameBusy = await review.clean(ids: selected, permanently: true) { _, _ in }
        #expect(becameBusy.deleted.isEmpty)
        #expect(becameBusy.kept.values.first?.contains("active uv task") == true)
        #expect(!fm.fileExists(atPath: home.appendingPathComponent("confirmed").path))
        try #require(flock(holder, LOCK_UN) == 0)
        let originalLock = directory.appendingPathComponent("original-lock")
        try fm.moveItem(at: lockFile, to: originalLock)
        try fm.createSymbolicLink(at: lockFile, withDestinationURL: originalLock)
        let unverifiable = DeveloperCleanupReview(scopes: [], items: []).reclaimable(on: cache.device, caches: caches)
        #expect(unverifiable.items.isEmpty)
        #expect(unverifiable.withheld.first?.reason.contains("Could not verify") == true)
        let unverified = await review.clean(ids: selected, permanently: true) { _, _ in }
        #expect(unverified.kept.values.first?.contains("Could not verify") == true)
        #expect(!fm.fileExists(atPath: home.appendingPathComponent("confirmed").path))
        try fm.removeItem(at: lockFile)
        try fm.moveItem(at: originalLock, to: lockFile)
        let confirmed = await review.clean(ids: selected, permanently: true) { _, _ in }
        #expect(confirmed.kept.isEmpty)
        #expect(confirmed.deleted == selected)
        #expect(fm.fileExists(atPath: home.appendingPathComponent("confirmed").path))
        try fm.moveItem(at: directory, to: home.appendingPathComponent("old-cache"))
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let replaced = await review.clean(ids: selected, permanently: true) { _, _ in }
        #expect(Set(replaced.kept.keys) == selected)
        #expect(replaced.deleted.isEmpty)
    }

    @MainActor @Test func goBuildCleanupPinsTheReviewedCache() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: home) }
        let bin = home.appendingPathComponent(".local/bin")
        let directory = home.appendingPathComponent("Library/Caches/go-build")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let entry = directory.appendingPathComponent("object")
        try Data(repeating: 1, count: 8192).write(to: entry)
        let go = bin.appendingPathComponent("go")
        let script = """
        #!/bin/sh
        case "$1 $2" in
          'env GOCACHE') echo "$PWD/Library/Caches/go-build" ;;
          'clean -cache') test "$GOCACHE" -ef "$PWD/Library/Caches/go-build" && touch "$PWD/confirmed" ;;
          *) exit 1 ;;
        esac
        """
        try Data(script.utf8).write(to: go)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: go.path)
        #expect(try SpaceTargetCache.discover(home: home, exclusions: [entry.path]).isEmpty)
        let cache = try #require(SpaceTargetCache.discover(home: home, exclusions: []).first)
        #expect(cache.tool == .go)
        try fm.createDirectory(at: home.appendingPathComponent("Projects"), withIntermediateDirectories: true)
        let refreshed = ExplorerModel(developerCleanupPreferences: nil)
        refreshed.openSpaceTarget(nil, home: home)
        await refreshed.waitForCurrentStorageOperation()
        let prior = try #require(refreshed.developerCleanupPlan)
        try #require(!refreshed.developerCleanupSelectedIDs.isEmpty)
        refreshed.setDeveloperCleanupSelection([], planID: prior.id)
        refreshed.openSpaceTarget(nil, home: home, rescan: true)
        await refreshed.waitForCurrentStorageOperation()
        #expect(refreshed.developerCleanupPlan?.id != prior.id)
        #expect(refreshed.developerCleanupPlan?.recommendedItems.count == 1)
        #expect(refreshed.developerCleanupSelectedIDs.isEmpty)
        refreshed.cancelCulpritInventory()
        let suite = "daddyrad.tests.go-cleanup." + UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let model = ExplorerModel(developerCleanupPreferences: nil, exclusionPreferences: preferences, quickProjectPlanner: { _, _, _ in
            try await Task.sleep(for: .seconds(30))
            return DeveloperCleanupReview(scopes: [], items: [])
        })
        let capacity = try #require(StartupCapacity(total: 100, available: 50))
        model.openSpaceTarget(capacity, home: home)
        #expect(model.culpritScanStage == .caches)
        let scan = Task { await model.waitForCurrentStorageOperation() }
        for _ in 0..<200 where model.culpritScanStage != .projects { try await Task.sleep(for: .milliseconds(25)) }
        #expect(model.culpritScanStage == .projects)
        let firstPlan = try #require(model.developerCleanupPlan)
        #expect(model.searchingForMoreCleanup && model.canEditCleanupReview)
        let chosen = model.developerCleanupSelectedIDs
        model.setDeveloperCleanupSelection([], planID: firstPlan.id)
        #expect(model.developerCleanupSelectedIDs.isEmpty)
        #expect(model.measuringCulprits && model.culpritScanStage == .projects)
        model.setDeveloperCleanupSelection(chosen, planID: firstPlan.id)
        #expect(model.developerCleanupSelectedIDs == chosen)
        #expect(model.measuringCulprits && model.culpritScanStage == .projects)
        let projects = home.appendingPathComponent("Projects")
        let archive = projects.appendingPathComponent("demo.zip")
        try Data(repeating: 7, count: 8192).write(to: archive)
        let reviewed = try #require(LargeStorageEntry.ordinaryFiles(in: [projects], exclusions: [],
            volume: home, minimumBytes: 4096).entries.first)
        let destination = home.appendingPathComponent("reviewed-demo.zip")
        let searchID = model.culpritSearchID
        try await model.trashLargeItem(reviewed) { url in
            try fm.moveItem(at: url, to: destination)
            return destination
        }
        #expect(fm.fileExists(atPath: destination.path))
        #expect(model.developerCleanupPlan != nil)
        #expect(model.measuringCulprits && model.culpritSearchID == searchID)
        for _ in 0..<200 where model.developerCleanupPlan?.id == firstPlan.id { try await Task.sleep(for: .milliseconds(25)) }
        let initial = try #require(model.developerCleanupPlan)
        #expect(initial.id != firstPlan.id)
        let selected = model.developerCleanupSelectedIDs
        #expect(selected == Set(firstPlan.items.map(\.id)) && selected.count == 1)
        model.confirmDeveloperCleanup(planID: initial.id, ids: selected, permanently: true)
        // Queue a shared preference change before yielding the main actor to the worker.
        #expect(model.busy)
        let standalone = try #require(UserDefaults(suiteName: suite))
        standalone.set([projects.path], forKey: "excludedFolders")
        model.refreshExcludedFolders()
        #expect(model.excludedFolders.isEmpty)
        await model.waitForCurrentStorageOperation()
        await scan.value
        #expect(model.excludedFolders == [projects.path])
        #expect(model.progress == "Developer cleanup complete")
        #expect(model.capacityBeforeCleanup != nil && model.spaceTargetResult != nil)
        #expect(model.developerCleanupSelectedIDs.isEmpty)
        model.setDeveloperCleanupSelection(selected, planID: initial.id)
        #expect(model.developerCleanupSelectedIDs.isEmpty)
        #expect(model.developerCleanupPlan?.id == initial.id)
        #expect(model.developerCleanupOutcome?.deleted == selected)
        #expect(!model.searchingForMoreCleanup && !model.busy)
        #expect(model.culpritScanStage == nil)
        #expect(fm.fileExists(atPath: home.appendingPathComponent("confirmed").path))
    }

    @MainActor @Test(.timeLimit(.minutes(2))) func deselectionsAndNewFoldersStayUncheckedAcrossReviews() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("developer-selection-\(UUID())")
        let first = root.appendingPathComponent("First")
        let second = root.appendingPathComponent("Second")
        let added = root.appendingPathComponent("Added")
        defer { try? fm.removeItem(at: root) }

        func makeDependencies(in folder: URL) throws -> URL {
            let dependencies = folder.appendingPathComponent("node_modules")
            try fm.createDirectory(at: dependencies, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: folder.appendingPathComponent("package.json"))
            try Data("fixture".utf8).write(to: dependencies.appendingPathComponent("entry.js"))
            return dependencies
        }

        let unchecked = try makeDependencies(in: first)
        let checked = try makeDependencies(in: second)
        let new = try makeDependencies(in: added)
        let model = ExplorerModel(developerCleanupPreferences: nil) { roots, _ in
            let scopes = roots.map { DeveloperCleanupReview.Scope(url: $0) }
            let items = try roots.enumerated().map { index, root in
                let path = root.appendingPathComponent("node_modules").resolvingSymlinksInPath().path
                var entry = stat()
                guard lstat(path, &entry) == 0 else { throw CocoaError(.fileReadNoSuchFile) }
                return DeveloperCleanupReview.Item(id: .init(scope: index, node: 1), path: path, allocatedBytes: 4_096,
                    keptReason: nil, canDeletePermanently: true, device: UInt64(UInt32(bitPattern: entry.st_dev)), inode: UInt64(entry.st_ino))
            }
            return DeveloperCleanupReview(scopes: scopes, items: items)
        }

        func completedReview() async throws -> DeveloperCleanupReview {
            await model.waitForCurrentStorageOperation()
            try Task.checkCancellation()
            try #require(!model.busy)
            return try #require(model.developerCleanupPlan)
        }

        func item(_ path: URL, in plan: DeveloperCleanupReview) throws -> DeveloperCleanupReview.Item {
            try #require(plan.items.first { $0.path == path.resolvingSymlinksInPath().path })
        }

        model.findDeveloperCleanup(in: [first, second])
        let initial = try await completedReview()
        let original = try item(checked, in: initial)
        #expect(model.developerCleanupSelectedIDs == Set(initial.items.map(\.id)))
        #expect(model.developerCleanupDeletesPermanently)
        model.setDeveloperCleanupSelection([original.id], planID: initial.id)
        model.setDeveloperCleanupDeletesPermanently(false, planID: initial.id)

        model.findDeveloperCleanup(in: [added, first, second], retainingReviewOnFailure: true)
        let expanded = try await completedReview()
        let retained = try item(checked, in: expanded)
        #expect(retained.id != original.id)
        #expect(model.developerCleanupSelectedIDs == [retained.id])
        model.setDeveloperCleanupSelection(Set(expanded.items.map(\.id)), planID: initial.id)
        model.setDeveloperCleanupDeletesPermanently(true, planID: initial.id)
        #expect(model.developerCleanupSelectedIDs == [retained.id])
        #expect(!model.developerCleanupDeletesPermanently)

        model.openQuickCleanup()
        model.openDeveloperCleanup()
        let revisited = try await completedReview()
        #expect(revisited.id != expanded.id)
        let revisitedSelection = try item(checked, in: revisited)
        #expect(model.developerCleanupSelectedIDs == [revisitedSelection.id])
        #expect(!model.developerCleanupDeletesPermanently)
        model.confirmDeveloperCleanup(planID: revisited.id, ids: [revisitedSelection.id], permanently: true)
        #expect(!model.busy)
        #expect(fm.fileExists(atPath: checked.path))

        let originalDirectory = second.appendingPathComponent(".original-dependencies")
        try fm.moveItem(at: checked, to: originalDirectory)
        _ = try makeDependencies(in: second)
        model.rescanDeveloperCleanup()
        let rescanned = try await completedReview()
        #expect(rescanned.id != revisited.id)
        #expect(model.developerCleanupSelectedIDs.isEmpty)
        #expect(!model.developerCleanupDeletesPermanently)
        model.confirmDeveloperCleanup(planID: rescanned.id, ids: [try item(checked, in: rescanned).id], permanently: false)
        #expect(!model.busy)
        #expect(model.developerCleanupOutcome == nil)
        for folder in [unchecked, checked, new, originalDirectory] {
            #expect(fm.fileExists(atPath: folder.appendingPathComponent("entry.js").path))
        }
    }

    @Test func combinesIndependentScopesAndReportsAnUnavailableFolder() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("developer-review-\(UUID())")
        defer { try? fm.removeItem(at: root) }
        let projects = root.appendingPathComponent("Projects")
        let worktrees = root.appendingPathComponent("Worktrees")
        let missing = root.appendingPathComponent("Unavailable")
        for scope in [projects, worktrees] {
            let folder = scope.appendingPathComponent("node_modules")
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: scope.appendingPathComponent("package.json"))
            try Data(repeating: 1, count: 4096).write(to: folder.appendingPathComponent("index.js"))
        }
        let review = try await DeveloperCleanupReview.prepare(roots: [projects, worktrees, missing],
                                                               excludedFolders: [], promptAvoidance: [])
        #expect(review.scopes.count == 3)
        #expect(review.scopes.last?.error != nil)
        #expect(review.items.count == 2)
        #expect(Set(review.items.map(\.id.node)).count == 1)
        #expect(Set(review.items.map(\.id)).count == 2)

        let selected = try #require(review.items.first { $0.id.scope == 1 })
        let result = await review.clean(ids: [selected.id], permanently: true) { _, _ in }
        #expect(result.deleted == [selected.id])
        #expect(fm.fileExists(atPath: projects.appendingPathComponent("node_modules/index.js").path))
        #expect(!fm.fileExists(atPath: worktrees.appendingPathComponent("node_modules").path))
        #expect(fm.fileExists(atPath: worktrees.appendingPathComponent("package.json").path))
    }

    @Test func rejectsNestedScopesBeforeScanning() async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("developer-overlap-\(UUID())")
        do {
            _ = try await DeveloperCleanupReview.prepare(roots: [root, root.appendingPathComponent("Worktrees")],
                                                          excludedFolders: [], promptAvoidance: [])
            Issue.record("A folder and its descendant would double-count the scan")
        } catch {
            #expect(error.localizedDescription.contains("overlaps"))
            #expect(error.localizedDescription.contains("Worktrees"))
        }
    }

    @Test func rejectsTwoNamesForTheSameFolder() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("developer-alias-\(UUID())")
        defer { try? fm.removeItem(at: base) }
        let original = base.appendingPathComponent("Projects")
        let alias = base.appendingPathComponent("projects")
        try fm.createDirectory(at: original, withIntermediateDirectories: true)
        guard fm.fileExists(atPath: alias.path) else { return }
        await #expect(throws: NSError.self) {
            try await DeveloperCleanupReview.prepare(roots: [original, alias], excludedFolders: [], promptAvoidance: [])
        }
    }
}
