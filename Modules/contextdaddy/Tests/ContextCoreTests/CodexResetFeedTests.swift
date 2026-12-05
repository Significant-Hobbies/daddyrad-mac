import Foundation
import Testing
@testable import ContextCore

struct CodexResetFeedTests {
    private let now = Date(timeIntervalSince1970: 1_798_804_800) // 2027-01-01 12:00 UTC

    @Test func pastResetsIncludeArchivedAnnouncementsWithTheirOwnProvenance() throws {
        let timeline = #"""
        {"events":[
          {"id":"100","type":"reset","scope":"global","confirmed":true,"announced_at":"2026-12-31T15:00:00Z","url":"https://x.com/example/status/100"},
          {"id":"100","type":"reset","scope":"global","confirmed":true,"announced_at":"2026-12-31T14:00:00Z"},
          {"id":"200","type":"reset","scope":"global","confirmed":true,"observation_result":"reset_observed","observed_at":"2026-12-30T16:00:00Z","url":"https://example.org/example/status/200"},
          {"id":"300","type":"credits","scope":"global","confirmed":true,"announced_at":"2026-12-31T17:00:00Z"},
          {"id":"400","type":"reset","scope":"global","confirmed":false,"announced_at":"2026-12-31T18:00:00Z"},
          {"id":"500","type":"reset","scope":"global","confirmed":true,"announced_at":"2027-01-01T14:00:00Z"}
        ]}
        """#
        let feed = try read(timeline, forecast: #"{"updated_at":"2027-01-01T11:59:00Z"}"#)
        #expect(feed.pastResets.map(\.id) == ["100", "200"])
        #expect(feed.pastResets.map(\.wasObserved) == [false, true])
        #expect(feed.pastResets.first?.postURL?.absoluteString == "https://x.com/example/status/100")
        #expect(feed.pastResets.last?.postURL == nil)
        #expect(feed.lastReset == AllowanceAutoCheckPolicy.checkDate("2026-12-30T16:00:00Z"))
    }

    @Test func historyUsesOnlyPastObservedGlobalResets() throws {
        let timeline = #"""
        {"events":[
          {"type":"reset","scope":"global","confirmed":true,"observation_result":"reset_observed","observed_at":"2026-12-30T16:00:00.000Z"},
          {"type":"reset","scope":"global","confirmed":true,"preview":true,"observation_result":"reset_observed","observed_at":"2026-12-31T14:00:00Z"},
          {"type":"reset","scope":"global","confirmed":true,"observation_result":"reset_observed","observed_at":"2027-01-02T14:00:00Z"},
          {"type":"credits","scope":"global","confirmed":true,"observation_result":"reset_observed","observed_at":"2026-12-31T15:00:00Z"},
          {"type":"reset","scope":"account","confirmed":true,"observation_result":"reset_observed","observed_at":"2026-12-31T16:00:00Z"}
        ]}
        """#
        let forecast = #"{"updated_at":"2027-01-01T11:59:00.000Z","last_reset_at":null,"official_signal":null,"time_window":{"label":"3 AM - 6 AM"}}"#
        let feed = try read(timeline, forecast: forecast)
        #expect(feed.lastReset == AllowanceAutoCheckPolicy.checkDate("2026-12-30T16:00:00Z"))
        #expect(feed.nextWindow == nil)
    }

    @Test func announcedDeadlineExpiresAndAnObservedResetClearsIt() throws {
        let forecast = #"""
        {"updated_at":"2027-01-01T11:59:00Z","last_reset_at":"2026-12-30T16:00:00Z","official_signal":{
          "at":"2027-01-01T10:15:00Z","signal_type":"dated_commitment","window":{
            "start_at":"2027-01-01T11:00:00Z","end_at":"2027-01-01T14:00:00Z","target_kind":"deadline"
          }
        }}
        """#
        let scheduled = try read(#"{"events":[]}"#, forecast: forecast)
        #expect(scheduled.nextWindow?.end == AllowanceAutoCheckPolicy.checkDate("2027-01-01T14:00:00Z"))
        #expect(scheduled.nextWindow?.deadline == true)
        let elapsed = try CodexResetFeed.decode(timeline: Data(#"{"events":[]}"#.utf8),
                                               forecast: Data(forecast.utf8), now: now.addingTimeInterval(4 * 60 * 60))
        #expect(elapsed.nextWindow == nil)

        let earlierReset = try read(#"""
        {"events":[{"type":"reset","scope":"global","confirmed":true,"observation_result":"reset_observed","observed_at":"2027-01-01T10:30:00Z"}]}
        """#, forecast: forecast)
        #expect(earlierReset.nextWindow == scheduled.nextWindow)

        let completed = try read(#"""
        {"events":[{"type":"reset","scope":"global","confirmed":true,"observation_result":"reset_observed","observed_at":"2027-01-01T11:50:00Z"}]}
        """#, forecast: forecast)
        #expect(completed.nextWindow == nil)
    }

    @Test func aPromiseWithUnspecifiedTimingIsNotScheduled() throws {
        let forecast = #"""
        {"updated_at":"2027-01-01T11:59:00Z","official_signal":{
          "at":"2027-01-01T10:15:00Z","signal_type":"promise","window":{
            "start_at":"2027-01-01T11:00:00Z","end_at":"2027-01-01T14:00:00Z"
          }
        }}
        """#
        #expect(try read(#"{"events":[]}"#, forecast: forecast).nextWindow == nil)
    }

    private func read(_ timeline: String, forecast: String) throws -> CodexResetFeed {
        try CodexResetFeed.decode(timeline: Data(timeline.utf8), forecast: Data(forecast.utf8), now: now)
    }
}
