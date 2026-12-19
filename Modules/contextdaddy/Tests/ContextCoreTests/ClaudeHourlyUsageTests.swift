import Foundation
import Testing
@testable import ContextCore

@Test func claudeHourlyUsageCountsLocalHoursOnce() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let project = home.appendingPathComponent(".claude/projects/test")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let rows = """
    {"timestamp":"2025-01-01T10:29:00Z","type":"assistant","message":{"id":"a","usage":{"output_tokens":9}}}
    {"timestamp":"2025-01-01T10:30:00Z","type":"assistant","message":{"id":"b","usage":{"output_tokens":3}}}
    {"timestamp":"2025-01-01T10:30:01Z","type":"assistant","message":{"id":"b","usage":{"output_tokens":3}}}
    {"timestamp":"2025-01-01T10:59:00Z","type":"assistant","message":{"id":"c","usage":{"output_tokens":99}}}
    {"timestamp":"2024-12-31T10:30:00Z","type":"assistant","message":{"id":"d","usage":{"output_tokens":4}}}
    """
    try rows.write(to: project.appendingPathComponent("test.jsonl"), atomically: true, encoding: .utf8)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "Asia/Kolkata"))
    let now = try #require(ISO8601DateFormatter().date(from: "2025-01-01T10:45:00Z"))
    let sample = try ClaudeHourlyUsage.read(home: home, now: now, calendar: calendar)
    #expect(sample.counts == Array(repeating: 0, count: 22) + [9, 3])
    #expect(!sample.partial)
    let subagents = project.appendingPathComponent("test/subagents")
    try FileManager.default.createDirectory(at: subagents, withIntermediateDirectories: true)
    try "broken\n\(rows)".write(to: subagents.appendingPathComponent("copy.jsonl"), atomically: true, encoding: .utf8)
    let incomplete = try ClaudeHourlyUsage.read(home: home, now: now, calendar: calendar)
    #expect(incomplete.partial)
    #expect(incomplete.counts == sample.counts)
}
