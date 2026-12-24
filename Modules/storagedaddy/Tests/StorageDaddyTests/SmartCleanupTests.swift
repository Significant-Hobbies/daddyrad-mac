import Combine
import Foundation
@testable import DiskCore
import Testing
@testable import StorageDaddy

struct SmartCleanupTests {
    @MainActor @Test func dismissingReviewRetriesCoalescedExclusions() async throws {
        let home = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let suite = "daddyrad.smart." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ExplorerModel(developerCleanupPreferences: nil, exclusionPreferences: defaults)
        let smart = SmartCleanup(model: model, home: home)
        smart.enter()
        await model.waitForCurrentStorageOperation()
        let original = try #require(model.developerCleanupPlan)
        smart.scan(force: true)
        await model.waitForCurrentStorageOperation()
        #expect(model.developerCleanupPlan?.id != original.id)
        #expect(model.reusedCleanupReviewDate == nil)
        var notifications: [Bool] = []
        let observation = smart.$needsExclusionRefresh.removeDuplicates().sink { notifications.append($0) }
        defer { observation.cancel() }
        let first = model.culpritScanRunID
        model.holdCleanupReview()
        smart.reviewing = true
        for paths in [[home.path], []] {
            defaults.set(paths, forKey: "excludedFolders")
            model.refreshExcludedFolders()
        }
        smart.resumeAfterExclusionChange()
        #expect(model.culpritScanRunID == first && smart.needsExclusionRefresh)
        smart.endReview()
        #expect(model.culpritScanRunID != first && !smart.needsExclusionRefresh)
        #expect(notifications == [false, true, false])
        await model.waitForCurrentStorageOperation()
        model.cancelCulpritInventory()
    }

    @MainActor @Test func oneClickRespectsDeselectionAndCleansOnlyVerifiedCaches() async throws {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
        let project = home.appendingPathComponent("Projects")
        let folder = project.appendingPathComponent("node_modules")
        let source = project.appendingPathComponent("package.json")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        try Data("{}".utf8).write(to: source)
        try Data(repeating: 1, count: 8192).write(to: folder.appendingPathComponent("index.js"))
        let dd = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/Demo")
        let cache = dd.appendingPathComponent("ModuleCache.noindex")
        let workspace = project.appendingPathComponent("Demo.xcodeproj")
        try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        try Data().write(to: workspace.appendingPathComponent("project.pbxproj"))
        try Data(repeating: 1, count: 8192).write(to: cache.appendingPathComponent("Demo.pcm"))
        try PropertyListSerialization.data(fromPropertyList: ["LastAccessedDate": Date(), "WorkspacePath": workspace.path],
            format: .binary, options: 0).write(to: dd.appendingPathComponent("info.plist"))
        let model = ExplorerModel(developerCleanupPreferences: nil, quickProjectPlanner: { roots, exclusions, _ in
            try await DeveloperCleanupReview.prepare(roots: roots, excludedFolders: exclusions, promptAvoidance: [])
        })
        model.openSpaceTarget(nil, home: home)
        await model.waitForCurrentStorageOperation()
        for _ in 0..<200 where model.measuringCulpritInventory { try await Task.sleep(for: .milliseconds(25)) }
        let plan = try #require(model.developerCleanupPlan)
        let rows = CleanupRow.ranked(plan: plan, outcome: nil, entries: []).filter(\.quickClean)
        try #require(rows.map(\.id) == [cache.path])
        let smart = SmartCleanup(model: model)
        smart.rememberChoices(rows, selected: [])
        smart.cleanNow(rows, snapshot: plan.id)
        #expect(!model.busy && fm.fileExists(atPath: cache.path))
        smart.rememberChoices(rows, selected: Set(rows.map(\.id)))
        model.setDeveloperCleanupSelection([], planID: plan.id)
        smart.cleanNow(rows, snapshot: plan.id)
        #expect(!model.busy && fm.fileExists(atPath: cache.path))
        model.setDeveloperCleanupSelection(Set(rows.compactMap { $0.item?.id }), planID: plan.id)
        smart.cleanNow(rows, snapshot: UUID())
        #expect(!model.busy && smart.notice != nil && fm.fileExists(atPath: folder.path))
        smart.cleanNow(rows, snapshot: plan.id)
        await model.waitForCurrentStorageOperation()
        #expect(model.developerCleanupOutcome?.deleted.count == 1)
        #expect(fm.fileExists(atPath: folder.path))
        #expect(!fm.fileExists(atPath: cache.path))
        #expect(try Data(contentsOf: source) == Data("{}".utf8))
    }

    @MainActor @Test func completedHeldResultsSurviveSeparateActionsButNotNewExclusions() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let suite = "daddyrad.smart." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = ExplorerModel(developerCleanupPreferences: nil, exclusionPreferences: defaults)
        model.openSpaceTarget(nil, home: home)
        model.holdCleanupReview()
        await model.waitForCurrentStorageOperation()
        let pending = try #require(model.pendingReview)
        model.freezeCleanupReview()
        #expect(model.pendingReview?.id == pending.id)
        let shared = try #require(UserDefaults(suiteName: suite))
        shared.set([home.path], forKey: "excludedFolders")
        model.releaseCleanupReview()
        #expect(model.developerCleanupPlan == nil && model.pendingReview == nil)
        #expect(model.excludedFolders == [home.path])
        model.cancelCulpritInventory()
    }

    @MainActor @Test func automaticCleanupRequiresAllConditions() throws {
        let disk = try #require(StartupCapacity(total: 100, available: 20))
        #expect(!SmartCleanup.shouldMaintain(disk, enabled: false, target: 75, idle: 1200))
        #expect(!SmartCleanup.shouldMaintain(disk, enabled: true, target: 75, idle: 899))
        #expect(!SmartCleanup.shouldMaintain(disk, enabled: true, target: 75, idle: .infinity))
        #expect(!SmartCleanup.shouldMaintain(disk, enabled: true, target: 80, idle: 1200))
        #expect(!SmartCleanup.shouldMaintain(disk, enabled: true, target: 0, idle: 1200))
        #expect(SmartCleanup.shouldMaintain(disk, enabled: true, target: 75, idle: 900))
    }

    @Test func evidenceIsExplicitAndOnlyOldMediaCanBeReviewed() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let root = home.appendingPathComponent(".fleet/task-evidence")
        defer { try? fm.removeItem(at: home) }
        for path in ["task/movie.mp4", "task/code.swift", "Sources/Resources/icon.png", "mock/Assets.xcassets/icon.png", "native-proof/test.jpg", "review/photo.jpg", "recovery/test.png", "blocked/x.png", "repo/.git", "repo/a.png"] {
            let url = root.appendingPathComponent(path)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 1, count: 8192).write(to: url)
        }
        try fm.createSymbolicLink(at: root.appendingPathComponent("alias.png"), withDestinationURL: root.appendingPathComponent("task/movie.mp4"))
        let exclusions = [root.appendingPathComponent("blocked").path]
        let fresh = LargeStorageEntry.evidence(home: home, exclusions: exclusions)
        #expect(fresh.entries.allSatisfy { $0.ordinaryFile == nil })
        let entries = LargeStorageEntry.evidence(home: home, exclusions: exclusions, now: Date().addingTimeInterval(8 * 86400)).entries
        let rows = CleanupRow.ranked(plan: nil, outcome: nil, entries: entries)
        #expect(rows.filter(\.trashable).map(\.title) == ["movie.mp4"])
        #expect(rows.filter { $0.action(unchecked: []) == .trash }.map(\.title) == ["movie.mp4"])
        #expect(!rows.contains { $0.action(unchecked: []) == .review || $0.quickClean })
        #expect(rows.allSatisfy { !$0.recommended && $0.item == nil && $0.group == .evidence })
        #expect(rows.count == 2)
        let media = try #require(entries.first { $0.ordinaryFile != nil })
        let file = try #require(media.ordinaryFile)
        try Data(repeating: 0, count: 1).write(to: media.url, options: .atomic)
        #expect(throws: (any Error).self) { try CleanupSafety.validate(url: media.url, expected: file.node, root: file.root) }
    }

    @Test func protectedWorkspaceRetainsOnlyUnlistedBytes() throws {
        let tree = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Fleet/Agent Workspaces.noindex/retired/demo")
        let child = DeveloperCleanupReview.Item(id: .init(scope: 0, node: 1), path: tree.path + "/node_modules",
            allocatedBytes: 70, keptReason: nil, canDeletePermanently: true, device: 1, inode: 2)
        let plan = DeveloperCleanupReview(scopes: [.init(url: tree)], items: [child],
            managedInventory: [.init(url: tree, allocatedBytes: 100, device: 1, inode: 1)], startupDevice: 1)
        let rows = CleanupRow.ranked(plan: plan, outcome: nil, entries: [])
        #expect(rows.map(\.bytes) == [70, 30])
        #expect(rows.map { $0.action(unchecked: []) } == [.review, .protected])
        #expect(rows.last?.id == tree.path)
    }

    @Test func summaryOmitsPathsAndDoesNotRepeatCoveredFiles() throws {
        let root = URL(fileURLWithPath: "/Users/test/private/project/node_modules")
        let item = DeveloperCleanupReview.Item(id: .init(scope: 0, node: 1), path: root.path,
            allocatedBytes: 90, keptReason: nil, canDeletePermanently: true, device: 1, inode: 1)
        let plan = DeveloperCleanupReview(scopes: [.init(url: root)], items: [item], startupDevice: 1)
        let file = LargeStorageEntry(url: root.appendingPathComponent("private-file"), title: "private-file", explanation: "private", bytes: 10)
        let rows = CleanupRow.ranked(plan: plan, outcome: nil, entries: [file])
        let summary = CleanupSummary(categories: CleanupSummary.grouped(rows))
        #expect(summary.categories.count == 1)
        #expect(summary.categories.first?.bytes == 90)
        #expect(summary.categories.first?.readyBytes == 90)
        #expect(summary.categories.first?.status == "ready")
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString).appendingPathComponent("summary.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try summary.save(to: url)
        #expect(try !String(contentsOf: url, encoding: .utf8).contains("private"))
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == 0o600)
        #expect(CleanupRow.ranked(plan: plan, outcome: .init(deleted: [item.id]), entries: []).isEmpty)
    }

    @Test func combinedSelectionKeepsManualOptInsAndRejectsReplacedPlans() throws {
        let items = ["go", "build", "node_modules", "tree", "vm", "evidence", "other", "shared-store"].enumerated().map { i, name in
            DeveloperCleanupReview.Item(id: .init(scope: 0, node: i), path: "/" + name, allocatedBytes: 100,
                keptReason: nil, canDeletePermanently: true, device: 1, inode: UInt64(i + 1))
        }
        let groups: [CleanupGroup] = [.packages, .builds, .dependencies, .fleet, .images, .evidence, .other, .packages]
        let rows = zip(groups, items).map { group, item in
            CleanupRow(group: group, title: item.path, id: item.path, bytes: item.allocatedBytes,
                       item: item, recommended: item.path == "/go")
        }
        var verified = rows[3]
        verified.verifiedWorktree = true
        #expect(verified.inBatch)
        #expect(verified.action(unchecked: []) == .review)
        #expect(rows[0].action(unchecked: []) == .clean)
        #expect(rows[0].action(unchecked: ["/go"]) == .deselected)
        #expect(rows[2].action(unchecked: []) == .review)
        let totals = CleanupRow.breakdown(rows, unchecked: ["/go"])
        #expect(totals["packages"] == [.deselected: 100, .review: 100])
        #expect(totals["dependencies"] == [.review: 100])
        #expect(totals.values.flatMap { $0.values }.reduce(0, +) == rows.reduce(0) { $0 + $1.bytes })
        #expect(!verified.quickClean)
        #expect(rows.filter(\.quickClean).map(\.id) == ["/go"])
        let batch = rows.filter(\.inBatch)
        #expect(batch.map(\.id) == ["/go", "/build", "/node_modules"])
        #expect(batch.filter(\.recommended).map(\.id) == ["/go"])
        let plan = DeveloperCleanupReview(scopes: [.init(url: URL(fileURLWithPath: "/"))], items: items, startupDevice: 1)
        #expect(CleanupRow.selectionIDs(batch, in: plan, snapshot: plan.id)?.count == 3)
        #expect(CleanupRow.selectionIDs(batch, in: plan, snapshot: UUID()) == nil)
        #expect(CleanupRow.selectionIDs(batch + batch, in: plan, snapshot: plan.id) == nil)
        var changed = plan
        changed.items.removeFirst()
        #expect(CleanupRow.selectionIDs(batch, in: changed, snapshot: plan.id) == nil)
    }
}
