import ContextDaddy
import PerformanceWorkspaceKit
import XCTest
@testable import daddyrad

@MainActor
final class NavigationTests: XCTestCase {
    func testNotificationTapsOpenTheirSourceWorkspace() {
        XCTAssertEqual(HostDelegate.notificationRoute(id: "browserdaddy.alert.1", title: "").workspace, .browser)
        XCTAssertEqual(HostDelegate.notificationRoute(id: "contextdaddy.allowance.codex.codex.primary", title: ""), Workspace.agents.tools[0])
        XCTAssertEqual(HostDelegate.notificationRoute(id: UUID().uuidString, title: "Storage scan complete").key, "history")
        XCTAssertEqual(HostDelegate.notificationRoute(id: UUID().uuidString, title: "External drive").key, "drive-monitoring")
        XCTAssertEqual(HostDelegate.notificationRoute(id: UUID().uuidString, title: "History sync complete").workspace, .browser)
        XCTAssertEqual(HostDelegate.notificationRoute(id: UUID().uuidString, title: "Performance diagnosis complete").key, "diagnose")
        XCTAssertEqual(HostDelegate.notificationRoute(id: "unknown", title: "").workspace, .overview)
    }

    func testSidebarReachesEveryTypedModuleDestination() {
        XCTAssertEqual(Set(Workspace.performance.tools.map(\.key)), Set(PerformanceRoute.allCases.map(\.rawValue)))
        XCTAssertEqual(Set(Workspace.agents.tools.map(\.key)), Set(ContextRoute.allCases.map(\.rawValue)))
        let tools = Workspace.allCases.flatMap(\.tools)
        XCTAssertEqual(Set(tools.map(\.id)).count, tools.count)
        XCTAssertEqual(Workspace.storage.tools.first?.key, "smart-cleanup")
        XCTAssertEqual(Workspace.storage.shortcuts, ["smart-cleanup", "explore"])
        XCTAssertFalse(Workspace.storage.tools.contains { $0.key == "worktrees" })
        XCTAssertEqual(Workspace.performance.tools.first?.key, "culprits")
    }

    func testEveryDestinationCanBeOpenedThroughItsWorkspaceEvenWhenKeysOverlap() throws {
        let suite = "daddyrad.navigation." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let nav = Navigation(defaults: defaults)
        XCTAssertEqual(nav.selected, .home)
        for item in Workspace.allCases.flatMap(\.tools) {
            nav.expanded = []
            nav.query = "search"
            nav.open(item.workspace, item.key)
            XCTAssertEqual(nav.selected, item)
            XCTAssertEqual(nav.expanded, [item.workspace])
            XCTAssertTrue(nav.query.isEmpty)
        }
        let previous = nav.selected
        nav.open(.performance, "unknown")
        XCTAssertEqual(nav.selected, previous)
    }

    func testRetiredStorageRoutesOpenTheirReplacement() {
        let nav = Navigation()
        XCTAssertTrue(Workspace.storage.tools.allSatisfy { !["dashboard", "processes"].contains($0.key) })
        nav.open(.storage, "processes")
        XCTAssertEqual(nav.selected.workspace, .performance)
        XCTAssertEqual(nav.selected.key, "processes")
        nav.open(.storage, "dashboard")
        XCTAssertEqual(nav.selected, .home)
    }

    func testSidebarDisclosureSurvivesRelaunch() throws {
        let suite = "daddyrad.navigation." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let nav = Navigation(defaults: defaults)
        nav.toggle(.browser)
        nav.toggle(.overview)
        XCTAssertEqual(Navigation(defaults: defaults).expanded, [.browser])
        nav.toggle(.browser)
        XCTAssertTrue(Navigation(defaults: defaults).expanded.isEmpty)
    }
}
