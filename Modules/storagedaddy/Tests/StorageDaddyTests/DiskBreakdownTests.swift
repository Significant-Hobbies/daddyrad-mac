import DiskCore
import Foundation
import Testing
@testable import StorageDaddy

struct DiskBreakdownTests {
    @MainActor @Test func manualRescanBypassesRecentResultAndKeepsExclusions() throws {
        let excluded = [DiskBreakdown.root]
        let survey = DiskSurvey { excluded }
        survey.invalidateIfNeeded(excluded)
        survey.result = DiskBreakdown(DiskFootprint(), capacity: try #require(StartupCapacity(total: 100, available: 20)))
        survey.load(excluded)
        #expect(!survey.scanning)
        survey.rescan()
        defer { survey.stop() }
        #expect(survey.scanning)
        #expect(survey.exclusions == excluded)
        #expect(survey.access != nil)
    }

    @Test func disjointProjectsAndProtectedLocations() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }
        let pointer = try #require(realpath(base.path, nil))
        defer { free(pointer) }
        let root = String(cString: pointer)
        let names = ["project/.git/HEAD", "project/package.json", "project/node_modules/pkg/index.js",
                     "project/.build/demo", "project/.worktrees/task/doc", "project/.worktrees/task/node_modules/lib",
                     "omit/private", "project/.env", "project/.ssh/key"]
        for name in names {
            let file = base.appendingPathComponent(name)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 1, count: 8192).write(to: file)
        }
        try fm.linkItem(at: base.appendingPathComponent("project/package.json"), to: base.appendingPathComponent("project/copy"))
        try fm.createSymbolicLink(at: base.appendingPathComponent("project/alias"), withDestinationURL: base.appendingPathComponent("omit"))
        let policy = [root + "/omit"]
        let scan = try DiskFootprint.measure(root, excluding: policy, classify: DiskBreakdown.classify, progress: { _ in })
        let disk = DiskBreakdown(scan, capacity: try #require(StartupCapacity(total: 1_000_000, available: 500_000)))
        let projects = try #require(disk.groups[.projects])
        #expect(scan.files == 7)
        #expect(scan.skipped == 3)
        #expect(scan.sensitiveCount == 2 && scan.excludedCount == 1)
        #expect(scan.unreadable.isEmpty && scan.unreadableCount == 0)
        #expect(disk.fileBytes == projects && disk.poolAdjustment == nil)
        #expect(scan.buckets.values.reduce(0,+) == projects)
        #expect(disk.groups[.unknown] == 500_000 - projects)
        #expect(disk.groups[.source] == disk.groups[.history])
        #expect(disk.groups[.dependencies] == 2 * (disk.groups[.source] ?? 0))
        #expect(disk.groups[.workspaces, default: 0] > 0 && disk.groups[.builds, default: 0] > 0)
        let hiddenGit = try DiskFootprint.measure(root, excluding: policy + [root + "/project/.git"],
                                                  classify: DiskBreakdown.classify, progress: { _ in })
        #expect(!hiddenGit.buckets.keys.contains { $0.path == root + "/project" && $0.kind == SpaceKind.source.rawValue })
        let entries = try DiskFootprint.list(root + "/project", excluding: policy)
        #expect(!entries.contains { [".ssh",".env","alias"].contains($0.name) })
        #expect(throws: (any Error).self) { try DiskFootprint.list(root + "/omit", excluding: policy) }
        #expect(throws: (any Error).self) { try DiskFootprint.list(root + "/project/alias", excluding: []) }
    }

    @Test func sharedFilesCountOnceAcrossCategoriesAndRemainVisibleInBothFolders() throws {
        let fm = FileManager.default
        let pointer = try #require(realpath(fm.temporaryDirectory.path, nil))
        defer { free(pointer) }
        let root = URL(fileURLWithPath: String(cString: pointer)).appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        for name in [".build", "node_modules"] {
            try fm.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let file = root.appendingPathComponent(".build/a")
        try Data(repeating: 3, count: 8192).write(to: file)
        try fm.linkItem(at: file, to: root.appendingPathComponent("node_modules/b"))
        let folders = try DiskFootprint.list(root.path, excluding: [])
        let bytes = try #require(DiskFootprint.list(file.deletingLastPathComponent().path, excluding: []).first?.bytes)
        for _ in 0..<3 {
            let scan = try DiskFootprint.measure(root.path, excluding: [], classify: DiskBreakdown.classify, progress: { _ in })
            #expect(scan.buckets.values.reduce(0,+) == bytes)
            #expect(scan.areaBytes.values.reduce(0,+) == bytes)
            #expect(scan.buckets.first { $0.key.kind == SpaceKind.dependencies.rawValue }?.value == bytes)
            #expect(folders.allSatisfy { scan.sizes[$0.inode] == bytes })
        }
    }

    @MainActor @Test func changedExclusionsDiscardStoredLocations() throws {
        let survey = DiskSurvey { [] }
        survey.invalidateIfNeeded([])
        survey.folder = DiskBreakdown.root + "/private/tmp"
        survey.result = DiskBreakdown(DiskFootprint(), capacity: try #require(StartupCapacity(total: 100, available: 30)))
        let policy = survey.policyID
        survey.invalidateIfNeeded(["/private/tmp"])
        #expect(policy != survey.policyID)
        survey.avoided = ["/private/tmp/Desktop", "/private/Downloads"]
        #expect(survey.optionalFolders == ["/private/Downloads"])
        #expect(survey.result == nil)
        #expect(survey.folder == DiskBreakdown.root)
    }

    @Test func missingSpaceStaysSeparateFromDeniedCountsAndAPFS() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let group = home + "/Library/Group Containers"
        let privateFolder = group + "/com.example.Private"
        let area = DiskFootprint.area(privateFolder, home: home)
        #expect(area == "~/Library/Group Containers")
        #expect(DiskFootprint.area(DiskBreakdown.root + privateFolder, home: home) == area)
        #expect(DiskFootprint.area(home + "2/Library/Mail", home: home) == "Other users & shared files")
        var scan = DiskFootprint()
        scan.buckets = [.init(SpaceKind.support.rawValue, DiskBreakdown.root + group + "/Demo"): 320]
        scan.areaBytes = [area: 320]
        scan.deniedByArea = [area: 3, "/private/var": 8]
        scan.unreadableCount = 12
        let capacity = try #require(StartupCapacity(total: 1000, available: 200))
        let disk = DiskBreakdown(scan, capacity: capacity, poolAdjustment: 10, snapshotCount: 0)
        #expect(disk.dataVolumeBytes == 790)
        #expect(disk.groups[.unknown] == 470 && disk.groups[.system] == 10)
        #expect(disk.areaBytes[area] == 320)
        #expect(disk.deniedAreas == ["/private/var", area] && scan.accessDenied == 11)
        #expect(disk.snapshotCount == 0)
    }

    @Test func projectCacheDoesNotInflateSharedCaches() throws {
        let root = DiskBreakdown.root
        let kind = DiskBreakdown.classify
        let base = DiskFootprint.Bucket("Other files", root)
        let source = kind(root + "/Users/example/Projects/demo", base, .repository)
        let build = kind(source.path + "/.build", source, .none)
        let cache = kind(root + "/Users/example/Library/Caches", base, .none)
        var scan = DiskFootprint()
        scan.buckets = [build: 100, cache: 10, source: 20]
        let disk = DiskBreakdown(scan, capacity: try #require(StartupCapacity(total: 140, available: 20)))
        let library = root + "/Users/example/Library"
        let containers = kind(library + "/Group Containers", base, .none)
        let app = kind(containers.path + "/Demo", containers, .none)
        #expect(app.kind == SpaceKind.support.rawValue && app.path != containers.path)
        #expect(kind(app.path + "/Storage", app, .none) == app)
        let trash = kind(root + "/Users/example/.Trash", base, .none)
        #expect(kind(trash.path + "/node_modules", trash, .none).kind == SpaceKind.trash.rawValue)
        let tmp = kind(root + "/private/tmp", base, .none)
        #expect(kind(tmp.path + "/task", tmp, .linked).kind == SpaceKind.workspaces.rawValue)
        #expect(kind(tmp.path + "/project", tmp, .repository).kind == SpaceKind.source.rawValue)
        let tree = CleanupRow(group: .fleet, title: "checkout", id: "/Users/example/Library/Caches/task", bytes: 1)
        #expect(disk.category(for: tree) == .workspaces)
        #expect(disk.groups[.projects] == 120)
        #expect(disk.groups[.caches] == 10)
        #expect(disk.groups[.unknown] == 0 && disk.overlap == 10)
        #expect(disk.kind(of: "/Users/example/Projects/demo/.build/out") == .builds)
        #expect(disk.kind(of: "/Users/example/Library/Caches/store") == .caches)
        #expect(disk.kind(of: "/Users/example/Library/Caches-old") == nil)
    }
}
