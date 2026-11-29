import Foundation
import XCTest
@testable import BrowserDaddy

final class BrowserWorkspaceRecoveryTests: XCTestCase {
    func testInstalledFilterCannotBeDowngraded() {
        XCTAssertEqual(BlockingController.replacementAction(hostExecutable: "daddyrad", installed: "32", candidate: "9"), .cancel)
        XCTAssertEqual(BlockingController.replacementAction(hostExecutable: "daddyrad", installed: "32", candidate: "32"), .replace)
        XCTAssertEqual(BlockingController.replacementAction(hostExecutable: "daddyrad", installed: "9", candidate: "32"), .replace)
    }

    func testStandaloneFilterRetainsItsReplacementPolicy() {
        XCTAssertEqual(BlockingController.replacementAction(hostExecutable: "BrowserDaddy", installed: "32", candidate: "9"), .replace)
    }

    @MainActor func testGrantDomainForBothUnifiedHostIdentities() throws {
        XCTAssertTrue(EmbeddedBrowser.grantDefaults(hostBundleID: "com.significanthobbies.daddyrad") === UserDefaults.standard)
        let successor = try XCTUnwrap(EmbeddedBrowser.grantDefaults(hostBundleID: "com.significanthobbies.browserdaddy"))
        let key = "browser-grant-domain-test-" + UUID().uuidString
        UserDefaults.standard.set("standalone", forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        XCTAssertNil(successor.object(forKey: key))
    }

    @MainActor func testRetryPreservesExistingArchiveAndDistinguishesFreshSetup() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let browser = EmbeddedBrowser(directory: folder)
        browser.resume()
        XCTAssertFalse(browser.needsRecovery)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        browser.resume()
        XCTAssertTrue(browser.needsRecovery)
        XCTAssertTrue(browser.problem?.contains("missing") == true)
        let file = folder.appendingPathComponent("browserdaddy.db")
        let damaged = Data("sample damaged archive".utf8)
        try damaged.write(to: file)
        browser.resume()
        XCTAssertTrue(browser.needsRecovery)
        XCTAssertTrue(browser.problem?.contains("move the Archive folder aside") == true)
        XCTAssertNil(browser.model)
        XCTAssertEqual(try Data(contentsOf: file), damaged)
    }
}
