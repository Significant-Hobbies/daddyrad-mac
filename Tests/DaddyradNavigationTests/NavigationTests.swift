import ContextDaddy
import PerformanceWorkspaceKit
import XCTest
@testable import daddyrad

@MainActor
final class NavigationTests: XCTestCase {
    func testDailyArtFollowsLocalCalendarDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        let start = calendar.startOfDay(for: Date(timeIntervalSince1970: 1_800_000_000))
        let week = try (0...7).map { day in
            Illustration.daily(on: try XCTUnwrap(calendar.date(byAdding: .day, value: day, to: start)), calendar: calendar)
        }
        XCTAssertEqual(Set(week.prefix(7)).count, 7)
        XCTAssertEqual(week[0], week[7])
        XCTAssertEqual(week[0], Illustration.daily(on: start.addingTimeInterval(86399), calendar: calendar))
    }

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
        XCTAssertEqual(Workspace.storage.tools.first?.key, "cleanup")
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
