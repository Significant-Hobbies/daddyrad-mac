import AppKit
import BrowserCore
import SaaSMakerUI
import SwiftUI

/// The unified host receives URL events centrally; BrowserDaddy retains its own
/// GURL registration and Sparkle updater only in the standalone executable.
@MainActor public enum BrowserWorkspaceRuntime {
    /// Native cutover check. Never initializes the controller, saves rules or requests activation.
    public static func runFilterCheck() -> Never {
        Task { @MainActor in
            var report = ["filterBundled": BlockingController.hostIncludesFilter, "preferencesReadable": false,
                          "filterEnabled": false, "nativeRulesVerified": false, "savedRulesMatch": false]
            do {
                let state = try await SystemBlockingPreferences().load()
                report["preferencesReadable"] = true
                report["filterEnabled"] = state.enabled
                report["pauseSupportVerified"] = await FilterRuntime().check()
                let (rules, warning, incomplete) = try state.maintenanceRules(catalog: BlockingController.bundledListCatalog)
                report["nativeRulesVerified"] = rules != nil && warning.isEmpty && !incomplete
                if let rules, let url = FileManager.default.containerURL(
                    forSecurityApplicationGroupIdentifier: BlockingConfiguration.group)?
                    .appendingPathComponent(BlockingConfiguration.filename) {
                    let local = try BlockingConfiguration.load(from: url)
                    let intended = try CommittedBlockingRules(local: local, preserving: [rules],
                        catalog: BlockingController.bundledListCatalog)
                    report["savedRulesMatch"] = try intended.providerPayload().matches(state.payload)
                }
            } catch {
                let message = report["preferencesReadable"] == true
                    ? "Native filter rules could not be verified."
                    : "Native filter preferences could not be read."
                FileHandle.standardError.write(Data((message + "\n").utf8))
            }
            if let json = try? JSONSerialization.data(withJSONObject: report, options: .sortedKeys) {
                FileHandle.standardOutput.write(json)
                FileHandle.standardOutput.write(Data("\n".utf8))
            }
            exit(report.values.allSatisfy { $0 } ? 0 : 1)
        }
        RunLoop.main.run()
        exit(1)
    }

    public static func start() { EmbeddedBrowser.shared.resume() }

    @discardableResult public static func handleURL(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return false }
        start()
        return EmbeddedBrowser.shared.model?.route(url) ?? false
    }

    public static var activeWorkDescription: String? { EmbeddedBrowser.shared.model?.activeWorkDescription }
}

@MainActor final class EmbeddedBrowser: ObservableObject {
    static let shared = EmbeddedBrowser()
    let directory: URL

    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("daddyrad/Browser/Archive", isDirectory: true)) {
        self.directory = directory
    }
    static func grantDefaults(hostBundleID: String?) -> UserDefaults? {
        let domain = "com.significanthobbies.daddyrad"
        return hostBundleID == domain ? .standard : UserDefaults(suiteName: domain)
    }

    private var database: URL { directory.appendingPathComponent("browserdaddy.db") }
    @Published private(set) var model: AppModel?
    @Published private(set) var needsRecovery = false
    @Published private(set) var preparing = false
    @Published private(set) var problem: String?

    func resume() {
        guard model == nil, !preparing else { return }
        guard FileManager.default.fileExists(atPath: directory.path) else {
            needsRecovery = false
            problem = nil
            return
        }
        needsRecovery = true
        guard FileManager.default.fileExists(atPath: database.path) else {
            problem = "The archive folder exists, but its database is missing. Inspect the folder or restore the database, then retry."
            return
        }
        do {
            // Verify the existing database before ArchiveStore applies migrations.
            let probe = try SQLiteStore(url: database, readOnly: true)
            _ = try probe.query("SELECT key,value FROM meta LIMIT 0")
            _ = try probe.query("SELECT browser,profile,visit_id FROM visits LIMIT 0")
            _ = try probe.query("SELECT start_utc,active_s FROM focus LIMIT 0")
        } catch {
            problem = "The database is unreadable or has an unfamiliar format. Restore a BrowserDaddy backup, or move the Archive folder aside in Finder, then retry."
            return
        }
        do {
            // daddyrad always uses its own grants, even when the system filter keeps
            // the predecessor's signing identity. Never inherit standalone bookmarks.
            guard let defaults = Self.grantDefaults(hostBundleID: Bundle.main.bundleIdentifier) else {
                throw CocoaError(.featureUnsupported)
            }
            let app = AppModel(store: try ArchiveStore(url: database), deferReportUntilVisible: true, browserGrantStore: BrowserGrantStore(defaults: defaults))
            self.model = app
            needsRecovery = false
            app.boot()
            if BlockingController.hostIncludesFilter { _ = BlockingController.shared }
            LinkRouterService.shared.install(handlesAppleEvents: false)
            problem = nil
        } catch {
            problem = "Could not open the local browsing archive. Check disk space and access, then retry."
        }
    }

    func prepare(importing source: URL?) {
        guard !preparing, model == nil else { return }
        preparing = true
        problem = nil
        let directory = directory
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    let scoped = source?.startAccessingSecurityScopedResource() ?? false
                    defer { if scoped { source?.stopAccessingSecurityScopedResource() } }
                    let file = try source.map { selection in
                        try selection.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
                            ? selection.appendingPathComponent("browserdaddy.db") : selection
                    }
                    try BrowserWorkspaceArchive.create(at: directory, importing: file)
                }.value
                preparing = false
                resume()
            } catch {
                preparing = false
                resume()
                if model == nil && !needsRecovery {
                    if error is BrowserWorkspaceArchive.ImportFailure {
                        problem = "This archive contains newer or unfamiliar fields. Keep the original and import it with a compatible version."
                    } else {
                        problem = "Could not prepare the archive. Choose a readable BrowserDaddy archive folder and retry."
                    }
                }
            }
        }
    }
}

public struct BrowserWorkspaceView: View {
    private let route: String
    @ObservedObject private var browser = EmbeddedBrowser.shared
    private let onNavigate: ((String) -> Void)?
    private let onExplainProtection: (@MainActor (String) -> Void)?
    private var isBlockingRoute: Bool {
        route.caseInsensitiveCompare(Workspace.blocking.rawValue) == .orderedSame
    }

    public init(route: String, onNavigate: ((String) -> Void)? = nil) {
        self.init(route: route, onExplainProtection: nil, onNavigate: onNavigate)
    }

    public init(route: String, onExplainProtection: (@MainActor (String) -> Void)?, onNavigate: ((String) -> Void)?) {
        self.route = route
        self.onExplainProtection = onExplainProtection
        self.onNavigate = onNavigate
    }

    public var body: some View {
        Group {
            if isBlockingRoute {
                if BlockingController.hostIncludesFilter {
                    BlockingView()
                } else {
                    MissingBrowserFilterView()
                }
            } else if let model = browser.model {
                EmbeddedBrowserContent(model: model, route: route, onNavigate: onNavigate)
            } else if browser.needsRecovery {
                ContentUnavailableView {
                    Label("Browsing archive needs attention", systemImage: "externaldrive.badge.exclamationmark")
                } description: {
                    Text(browser.problem ?? "Inspect the existing archive and retry.")
                } actions: {
                    Button("Show archive folder") { NSWorkspace.shared.activateFileViewerSelecting([browser.directory]) }
                    Button("Retry") { browser.resume() }
                }
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Browsing archive").font(.title2.bold())
                    Text("Bring a copy of your BrowserDaddy archive, or start a local archive. Choose browser folders and collection permissions in setup.")
                    HStack {
                        Button("Import BrowserDaddy archive…") {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = true
                            panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                                "Library/Containers/com.significanthobbies.browserdaddy/Data/Library/Application Support/BrowserDaddy",
                                isDirectory: true)
                            panel.allowsMultipleSelection = false
                            panel.message = "Choose the BrowserDaddy archive folder or its browserdaddy.db file."
                            if panel.runModal() == .OK, let url = panel.url { browser.prepare(importing: url) }
                        }
                        Button("Start new archive") { browser.prepare(importing: nil) }
                    }
                    .disabled(browser.preparing)
                    if browser.preparing { ProgressView("Preparing archive…") }
                    if let problem = browser.problem { Text(problem).foregroundStyle(.secondary) }
                }
                .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .environment(\.explainBrowserProtection, onExplainProtection)
        .onAppear { if !isBlockingRoute { BrowserWorkspaceRuntime.start() } }
        .onChange(of: isBlockingRoute) { _, isBlocking in
            if !isBlocking { BrowserWorkspaceRuntime.start() }
        }
        .browserTheme(BrowserTheme.palette)
        .buttonStyle(SMMacButtonStyle(.secondary))
    }
}

private struct MissingBrowserFilterView: View {
    @State private var error: String?

    var body: some View {
        ContentUnavailableView {
            Label("Website blocking requires the signed filter", systemImage: "shield")
        } description: {
            Text(error ?? "Manage existing rules in BrowserDaddy until this installation includes the approved system extension.")
        } actions: {
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.significanthobbies.browserdaddy") {
                Button("Open BrowserDaddy") {
                    let running = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.significanthobbies.browserdaddy").isEmpty
                    NSWorkspace.shared.openApplication(at: app, configuration: .init()) { _, failure in
                        Task { @MainActor in
                            if failure != nil { error = "Couldn’t open BrowserDaddy. Open it from Applications to manage your rules." }
                            else if !running {
                                // BrowserDaddy runs windowless on cold launch.
                                // Reopen the active instance to present its workspace.
                                NSWorkspace.shared.openApplication(at: app, configuration: .init())
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct EmbeddedBrowserContent: View {
    @ObservedObject var model: AppModel
    let route: String
    let onNavigate: ((String) -> Void)?
    var body: some View {
        Group {
            if model.needsOnboarding {
                OnboardingView(embedded: true)
            } else if let workspace = Workspace.allCases.first(where: { $0.rawValue.lowercased() == route.lowercased() }) {
                EmbeddedBrowserPage(model: model, workspace: workspace, onNavigate: onNavigate).id(workspace)
            } else {
                ContentUnavailableView("Browser workspace unavailable", systemImage: "rectangle.stack")
            }
        }
        .environmentObject(model)
    }
}

private struct EmbeddedBrowserPage: View {
    let model: AppModel
    let workspace: Workspace
    let onNavigate: ((String) -> Void)?
    @State private var readerID = UUID()

    var body: some View {
        RootView(embeddedWorkspace: workspace, onNavigate: onNavigate)
            .onAppear {
                if [.dashboard, .attention].contains(workspace) {
                    model.setReportVisible(true, reader: readerID)
                }
            }
            .onDisappear { model.setReportVisible(false, reader: readerID) }
    }
}

public struct BrowserWorkspaceSettings: View {
    @ObservedObject private var browser = EmbeddedBrowser.shared
    public init() {}
    public var body: some View {
        Group {
            if let model = browser.model { BrowserSettingsContent(model: model) }
            else if browser.needsRecovery { Text(browser.problem ?? "Open Browser to recover the local archive.") }
            else { Text("Open Browser to set up the local archive.") }
        }
        .onAppear { BrowserWorkspaceRuntime.start() }
    }
}

public struct BrowserWorkspaceMenu: View {
    @ObservedObject private var browser = EmbeddedBrowser.shared
    public init() {}
    public var body: some View {
        if let model = browser.model { EmbeddedBrowserMenuContent(model: model) }
    }
}

private struct EmbeddedBrowserMenuContent: View {
    @ObservedObject var model: AppModel
    var body: some View {
        DaddyMenuStatus(message: model.menuStatus)
        Button("Choose browser for copied link") { model.openClipboardLink() }
        Button("Sync browser history") { model.syncHistoryNow() }
            .disabled(model.needsOnboarding || model.extracting)
        DaddyCompletionNoticeToggle(title: "Notify When Sync or Classification Finishes")
    }
}
