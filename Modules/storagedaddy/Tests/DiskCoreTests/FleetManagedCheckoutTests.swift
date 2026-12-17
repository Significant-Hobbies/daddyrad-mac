import Darwin
import Foundation
import XCTest
@testable import DiskCore

final class FleetManagedCheckoutTests: XCTestCase {
    func testInventoryIncludesOpenAndRetiredCheckoutsWithoutApprovingOpenOnes() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: home) }
        let registry = FleetManagedCheckout.registry(home: home)
        let open = registry.appendingPathComponent("worktrees/open")
        let retired = registry.appendingPathComponent("retired/retired")
        let other = registry.appendingPathComponent("retired/ordinary-folder")
        for folder in [open, retired, other] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for folder in [open, retired] { try Data().write(to: folder.appendingPathComponent(".git")) }

        let rows = try FleetManagedCheckout.inventory(home: home, exclusions: [])
        XCTAssertEqual(Set(rows.map(\.id)), [open.path, retired.path])
        let openRow = try XCTUnwrap(rows.first { $0.id == open.path })
        XCTAssertEqual(try FleetManagedCheckout.inventoryBlocker(openRow, exclusions: []), "Fleet workspace is open.")
        XCTAssertEqual(try FleetManagedCheckout.inventory(home: home, exclusions: [open.path]).map(\.id), [retired.path])
    }

    func testOnlyReviewedRetiredIDIsClosedAndNewBlockersAreRespected() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: home) }
        let registry = FleetManagedCheckout.registry(home: home)
        let checkout = registry.appendingPathComponent("retired/fixture")
        let manifests = registry.appendingPathComponent("manifests")
        let bin = home.appendingPathComponent(".local/bin")
        for url in [checkout, manifests, bin] { try fm.createDirectory(at: url, withIntermediateDirectories: true) }
        let record = ["id": "fixture", "path": checkout.path, "state": "closed"]
        try JSONEncoder().encode(record).write(to: manifests.appendingPathComponent("fixture.json"))
        let cli = bin.appendingPathComponent("fleet-workspace")
        let script = """
        #!/bin/sh
        set -eu
        test "$1" = close && test "$2" = --id && test "$3" = fixture && test "$4" = --root && test "$5" -ef "$PWD"
        if test "${6-}" = --dry-run; then
          action=delete-worktree
          if test -f blocked; then action=keep; fi
          printf '{"action":"%s","id":"fixture","path":"%s/retired/fixture","state":"closed","head":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","blockers":[]}' "$action" "$5"
        else
          /bin/rmdir "$PWD/retired/fixture"
          printf '{"action":"delete-worktree"}'
        fi
        """
        try Data(script.utf8).write(to: cli)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        var metadata = stat()
        XCTAssertEqual(lstat(checkout.path, &metadata), 0)
        let candidate = GitWorktreeCandidate(url: checkout, allocatedBytes: 0, device: UInt64(metadata.st_dev), inode: UInt64(metadata.st_ino))
        let output = checkout.appendingPathComponent("generated")
        try Data(repeating: 7, count: 4096).write(to: output)
        let review = try FleetManagedCheckout.inspect(candidate, exclusions: [], home: home, measureEligible: true)
        XCTAssertTrue(review.eligible)
        XCTAssertGreaterThan(review.candidate.allocatedBytes, 0)
        XCTAssertThrowsError(try FleetManagedCheckout.remove(review, exclusions: [checkout.path], home: home))
        let blocker = registry.appendingPathComponent("blocked")
        try Data().write(to: blocker)
        let kept = try FleetManagedCheckout.inspect(candidate, exclusions: [], home: home, measureEligible: true)
        XCTAssertFalse(kept.eligible)
        XCTAssertEqual(kept.candidate.allocatedBytes, 0)
        XCTAssertThrowsError(try FleetManagedCheckout.remove(review, exclusions: [], home: home))
        XCTAssertTrue(fm.fileExists(atPath: checkout.path))
        try fm.removeItem(at: blocker)
        try fm.removeItem(at: output)
        try FleetManagedCheckout.remove(review, exclusions: [], home: home)
        XCTAssertFalse(fm.fileExists(atPath: checkout.path))
    }
}
