import Foundation
import DiskCore
import Testing
@testable import StorageDaddy

struct WorkspaceBreakdownTests {
    static func sample(_ name: String) -> CleanupRow {
        let parent = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Fleet/Agent Workspaces.noindex/retired/" + name)
        let url = parent.appendingPathComponent("dist")
        let node = DiskNode(id: 1, parent: 0, name: "dist", isDirectory: true)
        let file = LargeStorageEntry(url: url, title: name + " / dist", explanation: "Generated files", bytes: 2_990_000_000,
                                     releaseFolder: .init(root: parent, node: node))
        return CleanupRow(group: .fleet, title: file.title, id: url.path, bytes: file.bytes, file: file)
    }

    @Test func eachByteHasOneDestination() {
        let kept = CleanupRow(group: .fleet, title: "Gallery", id: "/projects/gallery", bytes: 2_630_000_000,
                              reason: "Kept · contains unrecognized ignored files")
        let rows = [Self.sample("one"), Self.sample("two"), kept]
        let all = WorkspaceBreakdown(rows, query: "")
        #expect(all.bytes(.output) == 5_980_000_000)
        #expect(all.bytes(.kept) == 2_630_000_000)
        #expect(all.groups[.checkout] == nil)
        #expect(all.total == 8_610_000_000)
        #expect(all.visibleRows(.kept).map(\.id) == [kept.id])
        #expect(all.visibleRows(.output).count == 2)
        #expect(all.visibleRows(nil).count == 3)
        #expect(WorkspaceBreakdown(rows, query: " IGNORED ").matching.map(\.id) == [kept.id])
        #expect(WorkspaceBreakdown(rows, query: "/one/dist").total == 2_990_000_000)
        #expect(WorkspaceBreakdown(rows, query: "unavailable").total == 0)
    }

    @Test func wholeWorkspaceRequiresVerifiedPlanItem() {
        var row = CleanupRow(group: .fleet, title: "Preview", id: "/projects/preview", bytes: 1024,
                             item: .init(id: .init(scope: 0, node: 1), path: "/projects/preview", allocatedBytes: 1024,
                                         keptReason: nil, canDeletePermanently: true, device: 1, inode: 2))
        #expect(WorkspaceBreakdown.kind(row) == .kept)
        row.verifiedWorktree = true
        #expect(WorkspaceBreakdown.kind(row) == .checkout)
        let shown = WorkspaceBreakdown([row], query: "")
        #expect(shown.visibleCheckouts(nil) == [row.id])
        #expect(shown.visibleCheckouts(.kept).isEmpty)
        #expect(WorkspaceBreakdown([row], query: "hidden").visibleCheckouts(nil).isEmpty)
        row.item = nil
        #expect(WorkspaceBreakdown.kind(row) == .kept)
    }

    @Test func accountingSeparatesFreeUnknownAndSharedBytes() throws {
        var footprint = DiskFootprint()
        footprint.buckets[.init(SpaceKind.source.rawValue, "/project")] = 35
        footprint.buckets[.init(SpaceKind.dependencies.rawValue, "/project/node_modules")] = 25
        let capacity = try #require(StartupCapacity(total: 100, available: 20))
        let disk = DiskBreakdown(footprint, capacity: capacity)
        #expect(disk.classifiedBytes == 60)
        #expect(disk.classifiedBytes + disk.groups[.unknown, default: 0] + disk.free == disk.total)
        #expect(disk.ordered.filter { $0 != .unknown } == [.projects])
        footprint.buckets[.init(SpaceKind.apps.rawValue, "/Applications")] = 30
        footprint.deniedByArea = ["Library": 1]
        footprint.unreadableCount = 1
        let shared = DiskBreakdown(footprint, capacity: capacity)
        #expect(shared.classifiedBytes == 80)
        #expect(shared.overlap == 10)
        #expect(shared.groups[.unknown] == 0)
        #expect(shared.incompleteCoverage)
        #expect(!disk.incompleteCoverage)
    }

    @MainActor @Test func stoppingRefreshLabelsThePriorMeasurement() throws {
        let survey = DiskSurvey { [DiskBreakdown.root] }
        survey.invalidateIfNeeded([DiskBreakdown.root])
        survey.result = DiskBreakdown(DiskFootprint(), capacity: try #require(StartupCapacity(total: 100, available: 20)))
        let date = survey.result?.measured
        survey.rescan()
        survey.stop()
        #expect(survey.interrupted && survey.result?.measured == date)
        survey.rescan()
        #expect(!survey.interrupted)
        survey.stop()
    }
}
