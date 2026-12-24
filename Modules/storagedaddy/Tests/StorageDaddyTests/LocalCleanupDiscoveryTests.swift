import Foundation
import Darwin
import DiskCore
import Testing
@testable import StorageDaddy

/// Opt-in, read-only timing of the dashboard review on the Mac's saved project roots.
@MainActor struct LocalCleanupDiscoveryTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["STORAGEDADDY_TIME_LOCAL_REVIEW"] == "1"), .timeLimit(.minutes(15)))
    func measureLocalReview() async throws {
        let preferences = try #require(UserDefaults(suiteName: "local.fleet.storagedaddy"))
        let model = ExplorerModel(developerCleanupPreferences: preferences, exclusionPreferences: preferences)
        let capacity = try #require(StartupCapacity(report: SystemInventory.collect()))
        let start = ContinuousClock.now
        let before = cpuSeconds()
        model.openSpaceTarget(capacity)
        var sawItems = false, sawWorktrees = false, sawModules = false
        while model.busy || model.measuringCulpritInventory {
            if let plan = model.developerCleanupPlan {
                if !sawItems && !plan.items.isEmpty && model.canEditCleanupReview {
                    print("First actionable review", start.duration(to: .now))
                    sawItems = true
                }
                if !sawModules && plan.items.contains(where: { $0.path.hasSuffix("/node_modules") }) {
                    print("First actionable node_modules", start.duration(to: .now))
                    sawModules = true
                }
                if !sawWorktrees && !plan.idleWorktrees.isEmpty {
                    print("First idle worktrees", start.duration(to: .now), plan.idleWorktrees.count)
                    sawWorktrees = true
                }
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let plan = try #require(model.developerCleanupPlan)
        let selected = plan.items.filter { model.developerCleanupSelectedIDs.contains($0.id) }
        let modules = { (path: String) in path.hasSuffix("/node_modules") }
        print("Completed review", start.duration(to: .now), "items", selected.count, "allocated bytes",
              selected.reduce(Int64.zero) { $0 + $1.allocatedBytes }, "linked worktrees", plan.idleWorktrees.count,
              "Fleet checks", plan.checkedWorktrees.count, "Fleet approved", plan.checkedWorktrees.values.filter { $0.eligible }.count,
              "node_modules ready", selected.filter { modules($0.path) }.count,
              "node_modules kept", plan.withheld.filter { modules($0.item.path) }.count)
        print("Sized Fleet", plan.managedInventory.filter { $0.allocatedBytes > 0 }.count,
              "retired outputs", plan.checkedWorktrees.values.compactMap(\.output).count,
              "output bytes", plan.checkedWorktrees.values.compactMap(\.output).reduce(Int64(0)) { $0 + ($1.scan.nodes.first?.allocatedBytes ?? 0) })
        let rows = CleanupRow.ranked(plan: plan, outcome: nil, entries: [])
        for action in CleanupAction.allCases {
            let matches = rows.filter { $0.action(unchecked: model.uncheckedCleanupPaths) == action }
            print("Developer inventory", action.rawValue, matches.count, matches.reduce(Int64.zero) { $0 + $1.bytes })
        }
        let retired = rows.filter { $0.group == .dependencies && $0.id.contains("/Agent Workspaces.noindex/retired/") }
        for action in CleanupAction.allCases {
            let subset = retired.filter { $0.action(unchecked: model.uncheckedCleanupPaths) == action }
            print("Retired dependencies", action.rawValue, subset.count, subset.reduce(Int64.zero) { $0 + $1.bytes })
        }
        let modulesFound = rows.filter { $0.id.hasSuffix("/ModuleCache") && $0.quickClean }
        print("Swift module caches", modulesFound.count, modulesFound.reduce(Int64.zero) { $0 + $1.bytes })
        #expect(model.developerCleanupOutcome == nil)
    }

    private func cpuSeconds() -> Double {
        [RUSAGE_SELF, RUSAGE_CHILDREN].reduce(0) { sum, who in
            var usage = rusage()
            guard getrusage(who, &usage) == 0 else { return sum }
            return sum + Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec)
                + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1_000_000
        }
    }
}
