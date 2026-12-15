import Foundation
import Testing
@testable import ContextCore
@testable import ContextDaddy

@MainActor
struct ContextDaddyModelTests {
    @Test func visibleUsageRefreshesTheHistoryAndKeepsPriorTotalsOnFailure() async throws {
        let day = String(ISO8601DateFormatter().string(from: Date()).prefix(10))
        var generated = 10
        var reads: [Bool] = []
        let model = ContextDaddyModel(loadUsage: { force in
            reads.append(force)
            guard reads.count != 3 else { throw CCUsageError.timedOut }
            let data = Data("""
                {"daily":[{"period":"\(day)","agents":[{"agent":"codex","inputTokens":\(generated),
                "cacheCreationTokens":0,"cacheReadTokens":0,"outputTokens":0,"totalTokens":\(generated),"totalCost":0}]}],"session":[]}
                """.utf8)
            return try CCUsageNormalizer.normalize(data, projects: nil, version: CCUsageClient.pinnedVersion, timezone: "UTC")
        }, loadDevinUsage: { .unavailable(message: "Fixture") }, loadQuota: { _ in
            Issue.record("Local history refresh must not contact a provider.")
            throw CancellationError()
        })
        let start = ContinuousClock.now
        await model.autoRefreshUsageIfNeeded(isVisible: false, isActive: true, now: start)
        await model.autoRefreshUsageIfNeeded(isVisible: true, isActive: false, now: start)
        #expect(reads.isEmpty)

        await model.autoRefreshUsageIfNeeded(isVisible: true, isActive: true, now: start)
        #expect(model.usageHistory?.total == 10)
        generated = 25
        await model.autoRefreshUsageIfNeeded(isVisible: true, isActive: true, now: start + .seconds(119))
        #expect(model.usageHistory?.total == 10)
        await model.autoRefreshUsageIfNeeded(isVisible: true, isActive: true, now: start + .seconds(120))
        #expect(model.usageHistory?.total == 25)
        await model.autoRefreshUsageIfNeeded(isVisible: true, isActive: true, now: start + .seconds(240))
        #expect(model.usageError == CCUsageError.timedOut.errorDescription)
        #expect(model.usageHistory?.total == 25)
        await model.autoRefreshUsageIfNeeded(isVisible: true, isActive: true, now: start + .seconds(241))
        #expect(reads == [false, false, false])

        generated = 40
        await model.refreshUsage(force: true, now: start + .seconds(241))
        #expect(reads == [false, false, false, true])
        #expect(model.usageError == nil)
        #expect(model.usageHistory?.total == 40)
    }

    @Test func usageRefreshDoesNotStartAnotherScanWhileDevinIsStillLoading() async {
        let (release, continuation) = AsyncStream<Void>.makeStream()
        let (started, startedContinuation) = AsyncStream<Void>.makeStream()
        var reads = 0
        var devinReads = 0
        let model = ContextDaddyModel(loadUsage: { _ in
            reads += 1
            startedContinuation.yield()
            return .unavailable(message: "Fixture")
        }, loadDevinUsage: {
            devinReads += 1
            if devinReads == 1 {
                startedContinuation.yield()
                for await _ in release { break }
            }
            return .unavailable(message: "Fixture")
        })
        let start = ContinuousClock.now
        let first = Task { await model.autoRefreshUsageIfNeeded(isVisible: true, isActive: true, now: start) }
        var startedReads = started.makeAsyncIterator()
        _ = await startedReads.next()
        _ = await startedReads.next()
        await model.autoRefreshUsageIfNeeded(isVisible: true, isActive: true, now: start + .seconds(120))
        await model.refreshUsage(force: true)
        #expect(reads == 1)
        #expect(devinReads == 1)
        #expect(!model.isUsageLoading)
        #expect(model.isDevinLoading)
        #expect(model.isRefreshingUsage)
        continuation.finish()
        await first.value
        #expect(!model.isRefreshingUsage)
    }

    @Test func allowanceChecksRequireAnActiveVisibleOptedInViewAndRefreshWhenDue() async throws {
        let receipt = try JSONDecoder().decode(ProviderQuotaReceipt.self, from: Data(#"{"schema_version":"contextdaddy.provider-quota/v1","generated_at":"2026-11-07T13:00:00Z","providers":[]}"#.utf8))
        var calls: [UsageService] = []
        let loader: (UsageService) async throws -> ProviderQuotaReceipt = { service in
            calls.append(service)
            return receipt
        }
        let model = ContextDaddyModel(allowanceAutoCheck: true, loadQuota: loader)
        #expect(model.lastAllowanceCheckAttempt == nil)
        await model.autoRefreshQuotasIfNeeded(isVisible: false)
        await model.autoRefreshQuotasIfNeeded(isActive: false)
        #expect(calls.isEmpty)
        await model.autoRefreshQuotasIfNeeded()
        #expect(calls == [.codex, .claude, .grok])
        let firstAttempt = try #require(model.lastAllowanceCheckAttempt)
        await model.autoRefreshQuotasIfNeeded(now: firstAttempt.addingTimeInterval(899))
        #expect(calls.count == 3)
        await model.autoRefreshQuotasIfNeeded(now: firstAttempt.addingTimeInterval(900))
        #expect(calls == [.codex, .claude, .grok, .codex, .claude, .grok])

        let reopened = ContextDaddyModel(allowanceAutoCheck: true, loadQuota: loader)
        #expect(reopened.lastAllowanceCheckAttempt == nil)
        await reopened.autoRefreshQuotasIfNeeded()
        #expect(calls.count == 9)
        let disabled = ContextDaddyModel(allowanceAutoCheck: false, loadQuota: loader)
        await disabled.autoRefreshQuotasIfNeeded()
        #expect(calls.count == 9)
    }

    @Test func decisionDeskNavigationKeepsEvidenceSecondary() {
        let model = ContextDaddyModel()
        #expect(model.section == .overview)
        #expect(model.visibleSkills.isEmpty)
        #expect(AppSection.allCases == [.overview, .skills, .memory, .projects, .telemetry])
        #expect(AppSection.overview.label == "usage")
        #expect(AppSection.telemetry.label == "run telemetry")
        #expect(SkillsMode.ledger.rawValue == "Agent policies")
        #expect(!model.evidenceOpen)
        #expect(model.skillsMode == .library)

        model.showEvidence(.diagnostics)
        #expect(model.evidenceOpen)
        #expect(model.sourcesMode == .diagnostics)
        model.skillsMode = .plugins
        model.pendingSkillRuntime = .claude
        model.show(.skills)
        #expect(model.skillsMode == .library)
        #expect(model.pendingSkillRuntime == .claude)
        model.show(.telemetry)
        #expect(model.section == .telemetry)
        #expect(!model.evidenceOpen)
        #expect(model.sourcesMode == .diagnostics)
    }

    @Test func menuDoesNotClaimReadyBeforeDiscovery() {
        let model = ContextDaddyModel()
        #expect(model.contextMenuStatus == "Local context not scanned yet")
        model.lastError = "Fixture failure"
        #expect(model.contextMenuStatus == "Last refresh needs attention")
        model.isLoading = true
        #expect(model.contextMenuStatus == "Refreshing local context…")
    }

    @Test func quitReviewIncludesEveryModelOwnedBackgroundRead() {
        let model = ContextDaddyModel()
        #expect(model.activeWorkDescription == nil)
        let flags: [ReferenceWritableKeyPath<ContextDaddyModel, Bool>] = [
            \.isLoading, \.isContextRefreshRunning, \.isSkillFolderLoading, \.isVerifyingSkillIssues,
            \.isVerifyingConfigurationIssues, \.isUsageLoading, \.isDevinLoading,
            \.isTelemetryLoading, \.isSkillActivityLoading, \.isQuotaLoading,
        ]
        for flag in flags {
            model[keyPath: flag] = true
            #expect(model.activeWorkDescription != nil)
            model[keyPath: flag] = false
            #expect(model.activeWorkDescription == nil)
        }
    }

    @Test func closingLastWindowKeepsTheMenuAppAvailable() {
        let delegate = ContextDaddyAppDelegate()
        #expect(!delegate.applicationShouldTerminateAfterLastWindowClosed(.shared))
        #expect(DaddyQuitReview.shouldQuit(appName: "ContextDaddy", activeWork: nil))
    }

    @Test func failedLibraryRefreshPreservesPreviousDiscovery() async {
        let source = LockedDiscoveryResults([.success(report(elapsed: 0.25)), .failure(.expected)])
        let model = ContextDaddyModel { _ in try source.next() }
        await model.refreshSkillLibrary()
        let previous = model.catalog
        let lastSuccess = model.lastSuccessfulRefreshAt
        #expect(lastSuccess != nil)
        #expect(model.contextMenuStatus == "Ready for local review")
        #expect(model.usageReport == nil)
        #expect(!model.isUsageLoading)
        #expect(!model.isQuotaLoading)
        await model.refreshSkillLibrary()
        #expect(model.catalog == previous)
        #expect(model.lastSuccessfulRefreshAt == lastSuccess)
        #expect(model.contextMenuStatus == "Last refresh needs attention")
        #expect(model.lastError != nil)
        #expect(!model.isLoading)
    }

    @Test func failedRefreshPreservesPreviousDiscovery() async {
        let source = LockedDiscoveryResults([
            .success(report(elapsed: 0.25)),
            .failure(.expected),
        ])
        let model = ContextDaddyModel(discover: { _ in try source.next() }, loadUsage: { _ in
            Issue.record("Context discovery must not start local history reads")
            return .unavailable(message: "Fixture")
        }, loadDevinUsage: {
            Issue.record("Context discovery must not start Devin reads")
            return .unavailable(message: "Fixture")
        })

        await model.refresh()
        let firstReport = model.discoveryReport
        #expect(firstReport?.elapsed == 0.25)

        await model.refresh()
        #expect(model.discoveryReport == firstReport)
        #expect(model.discoveryStatus.contains("showing previous results"))
        #expect(model.lastError != nil)
    }

    @Test func ledgerFiltersUseTheSelectedRuntimeOnly() {
        let model = ContextDaddyModel()
        model.catalog = SkillCatalogSnapshot(
            records: [
                skill("auto", codex: .automatic, claude: .manualOnly),
                skill("manual", codex: .manualOnly, claude: .automatic),
                skill("hidden", codex: .unsupported, claude: .automatic),
                skill("default", codex: .automatic, claude: .unsupported, codexExplicit: false),
            ],
            coverage: emptyCoverage,
            generatedAt: .distantPast
        )

        model.selectedRuntime = .codex
        model.filter = .manual
        #expect(model.visibleSkills.map(\.name) == ["manual"])
        model.filter = .notExposed
        #expect(model.visibleSkills.map(\.name) == ["hidden"])
        model.filter = .review
        #expect(model.visibleSkills.map(\.name) == ["default"])

        model.selectedRuntime = .claude
        model.filter = .manual
        #expect(model.visibleSkills.map(\.name) == ["auto"])
        model.filter = .notExposed
        #expect(model.visibleSkills.map(\.name) == ["default"])
    }

    @Test func redundancyReviewFiltersByKindAgentAndSearch() {
        let model = ContextDaddyModel()
        model.catalog = SkillCatalogSnapshot(
            records: [
                skill("copy-a", codex: .automatic, claude: .unsupported, fingerprint: "same", description: "Identical alpha content"),
                skill("copy-b", codex: .automatic, claude: .unsupported, fingerprint: "same", description: "Identical alpha content"),
                skill("drift", codex: .unsupported, claude: .automatic, fingerprint: "old", description: "Old Claude definition"),
                skill("Drift", codex: .unsupported, claude: .automatic, fingerprint: "new", description: "New Claude definition"),
            ],
            coverage: emptyCoverage,
            generatedAt: .distantPast
        )

        model.redundancyKindFilter = .exact
        #expect(model.visibleRedundancyFindings.count == 1)
        model.redundancyAgentFilter = .claude
        #expect(model.visibleRedundancyFindings.isEmpty)
        model.redundancyKindFilter = .drift
        #expect(model.visibleRedundancyFindings.count == 1)
        model.search = "new claude"
        #expect(model.visibleRedundancyFindings.count == 1)
    }

    @Test func redundancyReviewDefaultsToActionableFindingsNotManagedCaches() {
        let model = ContextDaddyModel()
        let active = skill("active-a", codex: .automatic, claude: .unsupported, fingerprint: "active")
        var cachedA = skill("cached-a", codex: .unsupported, claude: .unsupported, fingerprint: "cache")
        var cachedB = skill("cached-b", codex: .unsupported, claude: .unsupported, fingerprint: "cache")
        cachedA = managedCache(cachedA)
        cachedB = managedCache(cachedB)
        model.catalog = SkillCatalogSnapshot(
            records: [active, skill("active-b", codex: .automatic, claude: .unsupported, fingerprint: "active"), cachedA, cachedB],
            coverage: emptyCoverage,
            generatedAt: .distantPast
        )

        #expect(model.redundancyKindFilter == .review)
        #expect(model.visibleRedundancyFindings.count == 1)
        model.redundancyKindFilter = .exact
        #expect(model.visibleRedundancyFindings.count == 1)
        #expect(model.visibleRedundancyFindings.allSatisfy { !$0.isManagedCacheOnly })
        model.redundancyKindFilter = .managed
        #expect(model.visibleRedundancyFindings.count == 1)
        #expect(model.visibleRedundancyFindings.allSatisfy { $0.isManagedCacheOnly })
    }

    private func report(elapsed: TimeInterval) -> AIContextDiscoveryReport {
        AIContextDiscoveryReport(
            items: [], folderRankings: [],
            coverage: AIContextCoverage(roots: [], visitedEntries: 0, itemLimitReached: false,
                                       entryLimitReached: false, unreadableCount: 0, skippedLinks: 0, notes: []),
            elapsed: elapsed
        )
    }

    private var emptyCoverage: AIContextCoverage {
        AIContextCoverage(roots: [], visitedEntries: 0, itemLimitReached: false,
                          entryLimitReached: false, unreadableCount: 0, skippedLinks: 0, notes: [])
    }

    private func skill(
        _ name: String,
        codex: InvocationMode,
        claude: InvocationMode,
        codexExplicit: Bool = true,
        fingerprint: String? = nil,
        description: String = "Fixture"
    ) -> SkillRecord {
        let policies = AgentRuntime.allCases.map { runtime -> SkillRuntimePolicy in
            let mode: InvocationMode = runtime == .codex ? codex : runtime == .claude ? claude : .unsupported
            return SkillRuntimePolicy(
                runtime: runtime,
                mode: mode,
                explicit: runtime == .codex ? codexExplicit : true,
                reason: "Fixture",
                invocation: runtime == .codex ? "$\(name)" : "/\(name)",
                isExposed: mode != .unsupported
            )
        }
        return SkillRecord(
            id: "/skills/\(name)/SKILL.md",
            name: name,
            description: description,
            logicalBytes: 1,
            modified: .distantPast,
            exposures: [
                SkillExposure(
                    logicalPath: "/skills/\(name)/SKILL.md",
                    resolvedPath: "/skills/\(name)/SKILL.md",
                    source: "Fixture",
                    scope: .global,
                    provider: codex != .unsupported ? .codex : .claude,
                    applicability: .global
                ),
            ],
            policies: policies,
            contentFingerprint: fingerprint
        )
    }

    private func managedCache(_ record: SkillRecord) -> SkillRecord {
        SkillRecord(
            id: record.id,
            name: record.name,
            description: record.description,
            logicalBytes: record.logicalBytes,
            modified: record.modified,
            exposures: record.exposures.map {
                SkillExposure(
                    logicalPath: $0.logicalPath,
                    resolvedPath: $0.resolvedPath,
                    source: "Plugin cache",
                    scope: $0.scope,
                    provider: $0.provider,
                    applicability: .installedOnly
                )
            },
            policies: record.policies,
            contentFingerprint: record.contentFingerprint
        )
    }
}

private enum DiscoveryTestError: Error { case expected }

private final class LockedDiscoveryResults: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [Result<AIContextDiscoveryReport, DiscoveryTestError>]

    init(_ results: [Result<AIContextDiscoveryReport, DiscoveryTestError>]) { self.results = results }

    func next() throws -> AIContextDiscoveryReport {
        lock.lock()
        defer { lock.unlock() }
        return try results.removeFirst().get()
    }
}
