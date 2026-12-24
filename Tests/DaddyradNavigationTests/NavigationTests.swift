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
        XCTAssertEqual(Workspace.storage.tools.first?.key, "smart-cleanup")
        XCTAssertEqual(MacTask.clean.start.key, "smart-cleanup")
        XCTAssertTrue(Workspace.storage.tools.contains { $0.key == "worktrees" })
        XCTAssertEqual(Workspace.performance.tools.first?.key, "culprits")
    }

    func testEveryDestinationCanBeOpenedThroughItsWorkspaceEvenWhenKeysOverlap() throws {
        let nav = Navigation()
        XCTAssertEqual(nav.selected, .home)
        for item in Workspace.allCases.flatMap(\.tools) {
            nav.query = "search"
            nav.open(item.workspace, item.key)
            let aliases = ["Performance/traces": "diagnose", "Performance/follow-up": "diagnose", "Browser/dashboard": "history"]
            XCTAssertEqual(nav.selected.workspace, item.workspace)
            XCTAssertEqual(nav.selected.key, aliases[item.id] ?? item.key)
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

    func testTaskCatalogKeepsSpecialistsOutOfEverydayNavigation() {
        let routes = TaskTool.catalog + TaskTool.specialist
        XCTAssertEqual(Set(routes.map(\.id)).count, routes.count)
        XCTAssertEqual(Set(Workspace.allCases.flatMap(\.tools).map(\.id)).subtracting(routes.map(\.id)),
                       ["Performance/traces", "Performance/configuration", "Performance/follow-up", "Browser/dashboard"])
        XCTAssertEqual(MacTask.daily.dropFirst().map { $0.tools.count }, [4, 4, 4, 2, 5, 4])
        for tool in TaskTool.specialist {
            let parent = TaskTool.sidebarItem(for: tool.destination)
            XCTAssertEqual(parent?.task, tool.task)
            XCTAssertEqual(parent?.destination.key, tool.parentKey)
        }
        for (query, key) in ["plugins": "plugins", "follow-up": "diagnose", "browsing dashboard": "history",
                             "memory pressure": "memory", "app data": "app-data", "restore moved files": "easy-move"] {
            XCTAssertEqual(TaskTool.results(query).first?.destination.key, key, query)
        }
        XCTAssertEqual(TaskTool.results("plugins").map(\.destination.key), ["plugins"])
        XCTAssertFalse(TaskTool.results("agents").contains { $0.parentKey != nil })
        XCTAssertEqual(TaskTool.results("").map(\.task), [.home, .clean, .files, .performance, .network, .agents, .browser])
        XCTAssertEqual(TaskTool.results("agent access").first?.task, .settings)
        XCTAssertEqual(TaskTool.results("traces").first?.destination.key, "diagnose")
        XCTAssertEqual(TaskTool.results("Git worktrees").first?.destination.key, "worktrees")
        XCTAssertEqual(TaskTool.results("network ports").first?.task, .network)
        XCTAssertEqual(TaskTool.results("usage").first(where: { $0.task == .agents })?.destination.key, "usage")
        XCTAssertEqual(TaskTool.results("  ").count, 7)
        XCTAssertTrue(TaskTool.results("nonsense").isEmpty)
    }
}
