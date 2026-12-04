import ContextCore
import Foundation
import Testing
import UserNotifications
@testable import ContextDaddy

@MainActor
struct AllowanceAlertsTests {
    @Test func enablingAlertsRequestsUndeterminedPermissionAndHonorsDenial() async throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        var permission = UNAuthorizationStatus.notDetermined
        var requests = 0
        let alerts = AllowanceAlerts(defaults: defaults, readAuthorization: { permission }, requestAuthorization: {
            requests += 1
            permission = .denied
        })
        let model = ContextDaddyModel(allowanceAlerts: alerts)
        await model.enableAllowanceNotifications()
        #expect(requests == 0)
        alerts.setEnabled(true)
        await model.enableAllowanceNotifications()
        await model.enableAllowanceNotifications()
        #expect(requests == 1)
        #expect(alerts.authorization == .denied)
    }

    @Test func hiddenProviderIsRememberedAndSkippedByChecksAndDelivery() async throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        AllowanceAlerts(defaults: defaults).setProviderVisible("grok", false)
        var checks: [UsageService] = []
        var delivered: [String] = []
        let alerts = AllowanceAlerts(defaults: defaults, readAuthorization: { .authorized }, deliver: {
            delivered.append($0.title)
        })
        let model = ContextDaddyModel(allowanceAlerts: alerts, loadQuota: { service in
            checks.append(service)
            return try receipt(Date(), provider: try #require(service.quotaKey), remaining: 90)
        })
        model.quotaReceipts["grok"] = try receipt(Date(), provider: "grok", remaining: 0)
        #expect(model.quotaStatus(for: "grok") == nil)
        alerts.setEnabled(true)
        await model.enableAllowanceNotifications()
        await model.refreshQuotas(for: [.grok])
        await alerts.check(try status(Date(), provider: "grok", remaining: 0))
        #expect(checks == [.codex, .claude])
        #expect(delivered.isEmpty)

        alerts.setProviderVisible("grok", true)
        #expect(model.quotaStatus(for: "grok") != nil)
        await model.refreshQuotas(for: [.grok])
        #expect(checks == [.codex, .claude, .grok])
        #expect(AllowanceAlerts(defaults: defaults).visibleProviders.contains(.grok))
    }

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
        first.setThresholds([20])
        await first.refreshAuthorization()
        await first.check(try status(now, remaining: 20.01, reset: reset), now: now)
        await first.check(try status(now, remaining: 20, reset: reset), now: now)
        await first.check(try status(now, remaining: 19, reset: reset), now: now)
        #expect(delivered.map(\.title) == ["Codex allowance at or below 20%"])
        #expect(delivered.first?.body.contains("5-hour window · 20% remaining") == true)

        let relaunched = makeAlerts()
        #expect(relaunched.enabled)
        #expect(relaunched.thresholds == [20])
        await relaunched.refreshAuthorization()
        await relaunched.check(try status(now, remaining: 10, reset: reset), now: now)
        await relaunched.check(try status(now, remaining: 0, reset: reset), now: now)
        await relaunched.check(try status(now, remaining: 0, reset: reset), now: now)
        #expect(delivered.map(\.title) == ["Codex allowance at or below 20%", "Codex allowance exhausted"])

        let next = now.addingTimeInterval(120)
        await relaunched.check(try status(next, remaining: 0, reset: reset), now: next)
        await relaunched.check(try status(next, remaining: 12, reset: reset + 600), now: next)
        #expect(delivered.map(\.title) == [
            "Codex allowance at or below 20%", "Codex allowance exhausted", "Codex allowance at or below 20%"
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
        alerts.setThresholds([20])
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

    @Test func customThresholdsNotifyOncePerCrossingAndSkipIntermediateWarnings() async throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        var delivered: [String] = []
        let alerts = AllowanceAlerts(defaults: defaults, readAuthorization: { .authorized }, deliver: {
            delivered.append($0.body)
        })
        #expect(alerts.thresholds == [10, 20, 50])
        #expect(AllowanceAlerts.parseThresholds(" 60%, 15, 15, 0 ") == [15, 60])
        #expect(AllowanceAlerts.parseThresholds(" ") == [])
        #expect(AllowanceAlerts.parseThresholds("10, 100") == nil)
        #expect(AllowanceAlerts.parseThresholds("10,") == nil)
        let thresholds = try #require(AllowanceAlerts.parseThresholds("60, 35, 15"))
        alerts.setThresholds(thresholds)
        alerts.setEnabled(true)
        await alerts.refreshAuthorization()

        let now = Date()
        for remaining: Double in [75, 59, 48, 13, 11, 0] {
            await alerts.check(try status(now, remaining: remaining), now: now)
        }
        #expect(delivered == [
            "5-hour window · 59% remaining.",
            "5-hour window · 13% remaining.",
            "5-hour window · 0% remaining."
        ])
    }

    @Test func tenPercentAlertsCanBeLimitedToFiveHourAndWeeklyWindows() async throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let configuration = AllowanceAlerts(defaults: defaults)
        configuration.setEnabled(true)
        configuration.setThresholds([10])
        configuration.setWeeklyAndFiveHourOnly(true)
        var delivered: [String] = []
        let alerts = AllowanceAlerts(defaults: defaults, readAuthorization: { .authorized }, deliver: {
            delivered.append($0.id)
        })
        #expect(alerts.weeklyAndFiveHourOnly)
        await alerts.refreshAuthorization()

        let now = Date()
        let checked = ISO8601DateFormatter().string(from: now)
        let reading = #"""
        {"provider":"claude","status":"ready","source":"fixture","checked_at":"\#(checked)","windows":[
          {"id":"current","label":"Current window","remaining_percent":10},
          {"id":"weekly","label":"Weekly window","remaining_percent":9},
          {"id":"weekly_model_sonnet","label":"Sonnet weekly window","remaining_percent":8},
          {"id":"monthly","label":"Monthly window","remaining_percent":0},
          {"id":"other","label":"Other window","remaining_percent":10},
          {"id":"additional-weekly","label":"Additional model","window_duration_minutes":10080,"remaining_percent":9},
          {"id":"healthy-weekly","label":"Additional model","window_duration_minutes":10080,"remaining_percent":11}
        ]}
        """#
        let status = try JSONDecoder().decode(ProviderQuotaStatus.self, from: Data(reading.utf8))
        await alerts.check(status, now: now)
        #expect(delivered == ["current", "weekly", "weekly_model_sonnet", "additional-weekly"].map {
            "contextdaddy.allowance.claude.\($0)"
        })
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
