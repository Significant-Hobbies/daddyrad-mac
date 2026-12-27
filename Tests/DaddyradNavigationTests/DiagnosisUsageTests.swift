import Foundation
import Testing
@testable import daddyrad

@MainActor struct DiagnosisUsageTests {
    @Test func readNeverEnablesAndWindowContainsOnlyCompletedDays() throws {
        let domain = "DiagnosisUsageTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let usage = DiagnosisUsage(defaults: defaults)
        let start = try #require(ISO8601DateFormatter().date(from: "2026-12-01T23:59:59Z"))
        func snapshot(_ date: Date) throws -> [String: Any] {
            let data = DiagnosisUsage(defaults: defaults).report(now: date)
            return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        usage.record(now: start)
        let missing = try snapshot(start)
        #expect(missing["firstEnabledDay"] is NSNull)
        #expect(defaults.object(forKey: DiagnosisUsage.key) == nil)
        usage.enable(now: start)
        usage.record(now: start)
        usage.record(now: start)
        let next = start.addingTimeInterval(1)
        usage.enable(now: next)
        usage.record(now: next)
        let window = try snapshot(start.addingTimeInterval(29 * 86_400))
        #expect(window["firstEnabledDay"] as? String == "2026-12-01")
        #expect(window["windowStart"] as? String == "2026-12-01")
        #expect(window["windowEnd"] as? String == "2026-12-30")
        #expect(window["completedByDay"] as? [String: Int] == ["2026-12-01": 2, "2026-12-02": 1])
        let later = try snapshot(start.addingTimeInterval(30 * 86_400))
        #expect(later["completedByDay"] as? [String: Int] == ["2026-12-02": 1])
        #expect(Set(later.keys) == ["schemaVersion", "projectId", "metric", "windowStart",
                                    "windowEnd", "firstEnabledDay", "completedByDay"])
        defaults.set(Data("invalid".utf8), forKey: DiagnosisUsage.key)
        let damaged = try snapshot(next)
        #expect(damaged["firstEnabledDay"] is NSNull)
        #expect(damaged["completedByDay"] as? [String: Int] == [:])
    }
}
