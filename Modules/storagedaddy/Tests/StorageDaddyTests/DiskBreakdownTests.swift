import DiskCore
import Foundation
import Testing
@testable import StorageDaddy

struct DiskBreakdownTests {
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
        #expect(scan.buckets.values.reduce(0,+) == projects)
        #expect(disk.groups[.unknown] == 500_000 - projects)
        #expect(disk.groups[.source] == disk.groups[.history])
        #expect(disk.groups[.dependencies] == 2 * (disk.groups[.source] ?? 0))
        #expect(disk.groups[.workspaces, default: 0] > 0 && disk.groups[.builds, default: 0] > 0)
        let entries = try DiskFootprint.list(root + "/project", excluding: policy)
        #expect(!entries.contains { [".ssh",".env","alias"].contains($0.name) })
        #expect(throws: (any Error).self) { try DiskFootprint.list(root + "/omit", excluding: policy) }
        #expect(throws: (any Error).self) { try DiskFootprint.list(root + "/project/alias", excluding: []) }
    }

    @Test func projectCacheDoesNotInflateSharedCaches() throws {
        let root = DiskBreakdown.root
        let kind = DiskBreakdown.classify
        let base = DiskFootprint.Bucket("Other files", root)
        let source = kind(root + "/Users/example/Projects/demo", base, true)
        let build = kind(source.path + "/.build", source, false)
        let cache = kind(root + "/Users/example/Library/Caches", base, false)
        var scan = DiskFootprint()
        scan.buckets = [build: 100, cache: 10, source: 20]
        let disk = DiskBreakdown(scan, capacity: try #require(StartupCapacity(total: 140, available: 20)))
        #expect(disk.groups[.projects] == 120)
        #expect(disk.groups[.caches] == 10)
        #expect(disk.groups[.unknown] == 0 && disk.overlap == 10)
        #expect(disk.kind(of: "/Users/example/Projects/demo/.build/out") == .builds)
        #expect(disk.kind(of: "/Users/example/Library/Caches/store") == .caches)
        #expect(disk.kind(of: "/Users/example/Library/Caches-old") == nil)
    }
}
