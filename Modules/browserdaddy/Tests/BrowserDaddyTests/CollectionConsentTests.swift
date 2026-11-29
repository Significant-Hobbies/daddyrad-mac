import XCTest
import BrowserCore
@testable import BrowserDaddy

final class CollectionConsentTests: XCTestCase {
    @MainActor
    func testEmbeddedReportsWaitForAVisibleReaderAndRefreshAfterArchiveChanges() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("fixture.db")
        let store = try ArchiveStore(url: database)
        let model = AppModel(store: store, deferReportUntilVisible: true)
        await model.reload()
        XCTAssertNil(model.report)

        let first = UUID(), second = UUID()
        model.setReportVisible(true, reader: first)
        model.setReportVisible(true, reader: second)
        model.setReportVisible(false, reader: first)
        await model.refreshReportIfNeeded()
        XCTAssertEqual(model.report?.totalVisits, 0)

        model.setReportVisible(false, reader: second)
        let source = HistorySource(browser: "chrome", profile: "Default", path: database, engine: .chromium)
        func addVisit(_ id: Int64) throws {
            try store.merge(visits: [HistoryVisit(browser: "chrome", profile: "Default", visitID: id,
                url: "https://example.test/", title: "Fixture", visitedAt: Date(), visitCount: 1,
                typedCount: 0, transition: "link", fromVisit: nil)], source: source)
        }
        try addVisit(1)
        await model.reload()
        XCTAssertEqual(model.report?.totalVisits, 0)
        model.setReportVisible(true, reader: second)
        let firstRead = Task { await model.refreshReportIfNeeded() }
        while !model.refreshingReport && model.report?.totalVisits == 0 { await Task.yield() }
        try addVisit(2)
        await model.reload()
        await firstRead.value
        for _ in 0..<500 where model.refreshingReport { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(model.report?.totalVisits, 2)
        XCTAssertTrue(model.historyRows.isEmpty)
        model.setReportVisible(false, reader: second)
        try addVisit(3)
        await model.reload()
        model.setHistoryVisible(true, reader: first)
        await model.refreshHistoryIfNeeded()
        XCTAssertEqual(model.historyRows.count, 3)
        XCTAssertEqual(model.report?.totalVisits, 2, "History must not rebuild dashboard aggregates")

        try store.db.execute("ALTER TABLE visits RENAME TO original_visits")
        await model.search()
        XCTAssertEqual(model.historyReadState, .failed)
        XCTAssertTrue(model.historyRows.isEmpty, "Failed reads must never show prior-query rows")
        try store.db.execute("ALTER TABLE original_visits RENAME TO visits")
        try store.db.execute("UPDATE visits SET browser='repaired-browser'")
        XCTAssertFalse(model.browsers.contains("repaired-browser"))
        await model.retryHistoryRead()
        XCTAssertEqual(model.historyReadState, .ready)
        XCTAssertEqual(model.historyRows.count, 3)
        XCTAssertEqual(model.browsers, ["repaired-browser"])
    }

    @MainActor
    func testArchiveFailureDoesNotCreateAnAppModelOrStartCollection() {
        let startup = AppStartup(openArchive: {
            throw CocoaError(.fileReadNoPermission)
        })
        XCTAssertNil(startup.model)
    }
    @MainActor
    func testLegacyOptInRequiresFreshConsentAndRevocationPersists() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BrowserDaddy-classification-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ArchiveStore(url: directory.appendingPathComponent("fixture.db"))
        store.metaSet("classify_optin", "1")
        let model = AppModel(store: store, startCollection: {})
        XCTAssertFalse(model.classifyOptin)
        model.runClassification()
        XCTAssertFalse(model.classifying)
        model.setClassifyOptin(true)
        XCTAssertTrue(AppModel(store: store, startCollection: {}).classifyOptin)
        model.setClassifyOptin(false)
        XCTAssertFalse(AppModel(store: store, startCollection: {}).classifyOptin)
        XCTAssertEqual(store.metaGet("classify_consent_version"), "")
    }
    @MainActor
    func testCollectionWaitsForOnboardingAndStartsOnlyOnce() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("BrowserDaddy-consent-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try ArchiveStore(url: directory.appendingPathComponent("fixture.db"))
        var starts = 0
        let model = AppModel(store: store, startCollection: { starts += 1 })
        model.boot()
        model.boot()
        model.runExtract()
        XCTAssertEqual(starts, 0)
        XCTAssertFalse(model.extracting)
        XCTAssertFalse(model.watcher.isRunning)
        model.finishOnboarding()
        model.boot()
        model.finishOnboarding()
        XCTAssertEqual(starts, 1)
        XCTAssertEqual(store.metaGet("onboarded"), "1")
    }
}
