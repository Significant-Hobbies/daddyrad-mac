import Foundation
import DiskCore
import Testing
@testable import StorageDaddy

struct SmartCleanupTests {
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
        #expect(rows.allSatisfy { !$0.recommended && $0.item == nil && $0.group == .evidence })
        #expect(rows.count == 2)
        let media = try #require(entries.first { $0.ordinaryFile != nil })
        let file = try #require(media.ordinaryFile)
        try Data(repeating: 0, count: 1).write(to: media.url, options: .atomic)
        #expect(throws: (any Error).self) { try CleanupSafety.validate(url: media.url, expected: file.node, root: file.root) }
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
        #expect(CleanupRow.selection(for: 100, rows: rows) == ["/go"])
        #expect(CleanupRow.selection(for: 150, rows: rows) == ["/go", "/build"])
        #expect(CleanupRow.selection(for: 100_000_000_000, rows: rows) == ["/go", "/build", "/node_modules"])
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
