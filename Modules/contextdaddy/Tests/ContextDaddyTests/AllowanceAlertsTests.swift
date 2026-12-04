import ContextCore
import Foundation
import Testing
import UserNotifications
@testable import ContextDaddy

@MainActor
struct AllowanceAlertsTests {
    @Test func freshWindowsWarnAtTwentyAndZeroWithoutRepeatsAfterRelaunch() async throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        var delivered: [AllowanceAlerts.Alert] = []
        func makeAlerts() -> AllowanceAlerts {
            AllowanceAlerts(defaults: defaults, readAuthorization: { .authorized }, deliver: { delivered.append($0) })
        }

        let now = Date()
        let reset = Int64(now.timeIntervalSince1970) + 60
        let first = makeAlerts()
        first.setEnabled(true)
        await first.refreshAuthorization()
        await first.check(try status(now, remaining: 20.01, reset: reset), now: now)
        await first.check(try status(now, remaining: 20, reset: reset), now: now)
        await first.check(try status(now, remaining: 19, reset: reset), now: now)
        #expect(delivered.map(\.title) == ["Codex allowance running low"])
        #expect(delivered.first?.body.contains("5-hour window · 20% remaining") == true)

        let relaunched = makeAlerts()
        #expect(relaunched.enabled)
        await relaunched.refreshAuthorization()
        await relaunched.check(try status(now, remaining: 10, reset: reset), now: now)
        await relaunched.check(try status(now, remaining: 0, reset: reset), now: now)
        await relaunched.check(try status(now, remaining: 0, reset: reset), now: now)
        #expect(delivered.map(\.title) == ["Codex allowance running low", "Codex allowance exhausted"])

        let next = now.addingTimeInterval(120)
        await relaunched.check(try status(next, remaining: 0, reset: reset), now: next)
        await relaunched.check(try status(next, remaining: 12, reset: reset + 600), now: next)
        #expect(delivered.map(\.title) == [
            "Codex allowance running low", "Codex allowance exhausted", "Codex allowance running low"
        ])
    }

    @Test func windowsWithoutResetDatesRequireRecoveryAndFailedDeliveryCanRetry() async throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        var delivered = 0
        var deliveryFails = true
        let alerts = AllowanceAlerts(defaults: defaults, readAuthorization: { .authorized }, deliver: { _ in
            guard !deliveryFails else { throw CancellationError() }
            delivered += 1
        })
        alerts.setEnabled(true)
        await alerts.refreshAuthorization()
        let now = Date()
        let low = try status(now, remaining: 20)
        await alerts.check(low, now: now)
        #expect(delivered == 0)
        deliveryFails = false
        await alerts.check(low, now: now)
        await alerts.check(try status(now, remaining: 21), now: now)
        await alerts.check(low, now: now)
        #expect(delivered == 1)
        await alerts.check(try status(now, remaining: 30), now: now)
        await alerts.check(low, now: now)
        #expect(delivered == 2)
    }

    @Test func backgroundChecksRequirePermissionAndUseOnlyFreshProviderResults() async throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        var authorization = UNAuthorizationStatus.denied
        var delivered: [String] = []
        var checked: [UsageService] = []
        let alerts = AllowanceAlerts(defaults: defaults, readAuthorization: { authorization }, deliver: {
            delivered.append($0.title)
        })
        let model = ContextDaddyModel(allowanceAlerts: alerts, loadQuota: { service in
            checked.append(service)
            if service == .grok { throw CancellationError() }
            let observed = Date().addingTimeInterval(service == .claude ? -3600 : 0)
            return try receipt(observed, provider: try #require(service.quotaKey), remaining: 0)
        })

        await model.checkForAllowanceAlertsIfNeeded()
        alerts.setEnabled(true)
        await model.checkForAllowanceAlertsIfNeeded()
        #expect(checked.isEmpty)
        authorization = .authorized
        await model.checkForAllowanceAlertsIfNeeded()
        await model.checkForAllowanceAlertsIfNeeded()
        #expect(checked == [.codex, .claude, .grok])
        #expect(delivered == ["Codex allowance exhausted"])
        #expect(model.quotaErrors["grok"] != nil)
        alerts.setEnabled(false)
        let firstAttempt = try #require(model.lastAllowanceCheckAttempt)
        await model.checkForAllowanceAlertsIfNeeded(now: firstAttempt.addingTimeInterval(900))
        #expect(checked.count == 3)
    }

    private func status(_ observed: Date, provider: String = "codex", remaining: Double,
                        reset: Int64? = nil) throws -> ProviderQuotaStatus {
        try #require(receipt(observed, provider: provider, remaining: remaining, reset: reset).providers.first)
    }

    private func receipt(_ observed: Date, provider: String, remaining: Double,
                         reset: Int64? = nil) throws -> ProviderQuotaReceipt {
        let window = #"{"id":"primary","label":"5-hour window","remaining_percent":\#(remaining),"resets_at_unix":\#(reset.map(String.init) ?? "null")}"#
        let date = ISO8601DateFormatter().string(from: observed)
        let reading = #"{"provider":"\#(provider)","status":"ready","source":"fixture","checked_at":"\#(date)","windows":[\#(window)]}"#
        return try JSONDecoder().decode(ProviderQuotaReceipt.self, from: Data(
            #"{"schema_version":"contextdaddy.provider-quota/v1","generated_at":"\#(date)","providers":[\#(reading)]}"#.utf8
        ))
    }
}
