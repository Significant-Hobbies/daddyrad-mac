import SaaSMakerUI
import AppKit
import BrowserWorkspaceKit
import ContextDaddy
import PerformanceWorkspaceKit
import StorageWorkspaceKit
import SwiftUI
@preconcurrency import UserNotifications

@main enum Entry {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().elementsEqual(["--diagnosis-usage"]) {
            FileHandle.standardOutput.write(DiagnosisUsage().report())
            return
        }
        if CommandLine.arguments.dropFirst().elementsEqual(["--verify-site-blocking"]) {
            BrowserWorkspaceRuntime.runFilterCheck()
        }
        if PerformanceWorkspaceCommands.handle(arguments: Array(CommandLine.arguments.dropFirst())) { return }
        if Bundle.main.bundleIdentifier == "com.significanthobbies.browserdaddy" {
            importWorkspacePreferences()
        }
        DaddyradApp.main()
    }

    private static func importWorkspacePreferences() {
        let defaults = UserDefaults.standard
        let marker = "daddyradImportedWorkspacePreferencesV2"
        guard !defaults.bool(forKey: marker),
              let prior = defaults.persistentDomain(forName: "com.significanthobbies.daddyrad") else { return }
        // Carry workspace choices, while leaving privacy grants to the operating system.
        let keys = ["expandedWorkspaces", "NSWindow Frame main", "developerCleanupFolders", "developerCleanupFolder",
                    "cleanupRefreshPaths", "automaticallySaveScans", "scanWorkerCount", "binaryStorageUnits",
                    "colorBlindMap", "startMinimized", "driveMonitoringEnabled",
                    "driveMonitoringIntervalMinutes", "driveMonitoringRequireIdle", "driveMonitoringIdleMinutes",
                    "driveMonitoringThresholdGB", "driveMonitoringThresholdPercent", "driveMonitoringExcludedIDs",
                    "skillCleanupKeptDecisions", "skillLibraryFavorites", "skillLibraryTags",
                    "contextDaddySessionTimeZone", "skillLibraryGuideCompleted", "storageAccessIntroductionSeen"]
        let existing = defaults.persistentDomain(forName: "com.significanthobbies.browserdaddy") ?? [:]
        for key in keys where existing[key] == nil {
            if let value = prior[key] { defaults.set(value, forKey: key) }
        }
        defaults.set(true, forKey: marker)
    }

}

@MainActor final class Sessions: ObservableObject {
    let nav = Navigation()
    let storage = StorageWorkspaceSession()
    let performance = PerformanceWorkspaceSession()
    let context = ContextWorkspaceSession()
    private var started = false

    func start(opener: @escaping () -> Void) {
        guard !started else { return }
        started = true
        if Bundle.main.bundleURL.pathExtension == "app", !CommandLine.arguments.contains("--preview-fixture") {
            let usage = DiagnosisUsage()
            usage.enable()
            performance.onDiagnosisCompleted = { usage.record() }
        }
        storage.start()
        context.startAllowanceMonitoring()
        performance.start { [weak self] route in
            self?.nav.open(.performance, route.rawValue)
            opener()
        }
        BrowserWorkspaceRuntime.start()
    }

    var activeWork: String? {
        [storage.activeWorkDescription, performance.activeWorkDescription, context.activeWorkDescription,
         BrowserWorkspaceRuntime.activeWorkDescription].compactMap { $0 }.joined(separator: "\n").nonempty
    }
}

private extension String {
    var nonempty: String? { isEmpty ? nil : self }
}

@MainActor final class HostDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let sessions = Sessions()

    private var openMain: (() -> Void)?
    private var requestedMain = false
    private var launched = false
    private lazy var nativeHealth = DaddyRadHealthSessions(
        publicKey: UserDefaults.standard.string(forKey: DaddyRadHealthSessions.preferenceKey)
    )
    private var healthQuitRequested = false
    private var healthQuitReplySent = false
    private var receivedLaunchURL = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSAppleEventManager.shared().setEventHandler(self,
            andSelector: #selector(receiveURL(_:reply:)), forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        launched = true
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(openCleanupReview),
            name: Notification.Name("local.fleet.daddyrad.smartCleanupReview"), object: nil)
        nativeHealth.setActive(NSApplication.shared.isActive)
        if Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil {
            let center = UNUserNotificationCenter.current()
            center.delegate = self
            center.setNotificationCategories(sessions.performance.notificationCategories)
        }
        sessions.start { [weak self] in self?.presentMain() }
        // LaunchServices delivers the initial open-URL event during launch.
        // A normal launch presents the overview once SwiftUI's opener is ready.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.receivedLaunchURL else { return }
            self.presentMain()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if launched { nativeHealth.setActive(true) }
    }

    func applicationDidResignActive(_ notification: Notification) {
        if launched { nativeHealth.setActive(false) }
    }

    func registerWindowOpener(_ open: @escaping () -> Void) {
        openMain = open
        if requestedMain {
            DispatchQueue.main.async { [weak self] in
                if self?.requestedMain == true { self?.presentMain() }
            }
        }
    }

    @objc private func openCleanupReview(_ notification: Notification) {
        sessions.nav.open(.storage, "smart-cleanup")
        presentMain()
    }

    private func presentMain() {
        requestedMain = true
        guard let openMain else { return }
        requestedMain = false
        openMain()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows visible: Bool) -> Bool {
        if !visible { presentMain() }
        return visible
    }

    @objc private func receiveURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        if let value = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
           let url = URL(string: value) { route(url) }
    }

    private func route(_ url: URL) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        receivedLaunchURL = true
        if !launched || openMain == nil { requestedMain = false }
        guard !BrowserWorkspaceRuntime.handleURL(url) else { return }
        // Setup and archive recovery can precede routing. Safari is an explicit
        // destination, so the system never sends the URL back to this handler.
        guard let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") else {
            showRoutingError()
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: safari, configuration: configuration) { _, error in
            if error != nil { Task { @MainActor in self.showRoutingError() } }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let delivery = PerformanceNotificationDelivery(response)
        let request = response.notification.request
        let destination = Self.notificationRoute(id: request.identifier, title: request.content.title)
        let isOpen = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        await handleNotification(delivery, destination: destination, isOpen: isOpen)
    }

    private func handleNotification(_ delivery: PerformanceNotificationDelivery,
                                    destination: Destination, isOpen: Bool) async {
        if await sessions.performance.handleNotification(delivery) { return }
        if isOpen {
            sessions.nav.open(destination)
            presentMain()
        }
    }

    nonisolated static func notificationRoute(id: String, title: String) -> Destination {
        if id.hasPrefix("browserdaddy.alert.") { return Workspace.browser.tools[0] }
        if ContextWorkspaceSession.isAllowanceNotification(id) { return Workspace.agents.tools[0] }
        if UUID(uuidString: id) != nil {
            let source: (Workspace, String)
            switch title {
            case "Classification complete", "History sync complete", "History sync needs attention": source = (.browser, "history")
            case "Performance diagnosis complete": source = (.performance, "diagnose")
            case "Storage scan complete": source = (.storage, "history")
            default: source = (.storage, "drive-monitoring")
            }
            return source.0.tools.first { $0.key == source.1 } ?? .home
        }
        return .home
    }

    private func showRoutingError() {
        let alert = NSAlert()
        alert.messageText = "Couldn’t open the link"
        alert.informativeText = "In Settings, select “Open links in a browser profile” and choose an installed browser."
        alert.runModal()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if healthQuitRequested { return .terminateLater }
        if let work = sessions.activeWork {
            let alert = NSAlert()
            alert.messageText = "Quit while work is in progress?"
            alert.informativeText = work
            alert.addButton(withTitle: "Keep working")
            alert.addButton(withTitle: "Quit daddyrad")
            guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        }
        guard nativeHealth.isEnabled else { return .terminateNow }

        healthQuitRequested = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            await nativeHealth.close()
            replyToHealthQuit(sender)
        }
        // An unreachable collector must not delay quitting indefinitely.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.replyToHealthQuit(sender)
        }
        return .terminateLater
    }

    private func replyToHealthQuit(_ sender: NSApplication) {
        guard !healthQuitReplySent else { return }
        healthQuitReplySent = true
        sender.reply(toApplicationShouldTerminate: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls { route(url) }
    }


}

struct DaddyradApp: App {
    @NSApplicationDelegateAdaptor(HostDelegate.self) private var delegate
    private var sessions: Sessions { delegate.sessions }
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        let _ = delegate.registerWindowOpener {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Window("daddyrad", id: "main") {
            Shell(sessions: sessions, nav: sessions.nav)
                .frame(minWidth: 980, minHeight: 650)
                .preferredColorScheme(.dark)
        }.windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1310, height: 835)
        .defaultLaunchBehavior(.suppressed)
        .windowResizability(.contentMinSize)
        .commands {
            CommandMenu("Workspaces") {
                Button("Find a Tool…") {
                    openWindow(id: "main")
                    DispatchQueue.main.async { NotificationCenter.default.post(name: .findWorkspaceTool, object: nil) }
                }.keyboardShortcut("k", modifiers: .command)
                Divider()
                ForEach(MacTask.daily) { task in
                    Button(task.rawValue) { navigate(task.start) }
                }
                Divider()
                Button("System widget") { sessions.storage.showWidget() }
                Button("Agent session wall") { openWindow(id: "agent-wall") }
            }
        }
        Window("Agent session wall", id: "agent-wall") {
            PerformanceAgentWall(session: sessions.performance).preferredColorScheme(.dark)
        }.defaultLaunchBehavior(.suppressed)
        Settings { BrowserWorkspaceSettings().preferredColorScheme(.dark) }
        MenuBarExtra {
            Button("Open daddyrad") { navigate(.home) }
            Button("Find space to clean") {
                navigate(Workspace.storage.tools[0])
            }
            Menu("Performance") {
                PerformanceWorkspaceMenu(session: sessions.performance) { route in
                    sessions.nav.open(.performance, route.rawValue)
                    openWindow(id: "main")
                }
            }
            Menu("Browser") { BrowserWorkspaceMenu() }
            Button("System widget") { sessions.storage.showWidget() }
            Divider()
            Button("Quit daddyrad") { NSApp.terminate(nil) }
        } label: {
            PerformanceAgentStatusIndicator(session: sessions.performance)

        }
    }

    private func navigate(_ destination: Destination) {
        sessions.nav.open(destination)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct Shell: View {
    let sessions: Sessions
    @ObservedObject var nav: Navigation
    @State private var findingTool = false
    @State private var explanation: CodexWorkspaceExplanation?

    var body: some View {
        GeometryReader { bounds in
            HStack(spacing: 0) {
                TaskSidebar(nav: nav, findingTool: $findingTool, showUsageHero: bounds.size.width >= 1229)
                Rectangle().fill(Journal.rule).frame(width: 1)
                workspaceContent
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .clipped()
            }
        }
        .background(Journal.paper)
        .onReceive(NotificationCenter.default.publisher(for: .findWorkspaceTool)) { _ in findingTool = true }
        .sheet(isPresented: $findingTool, onDismiss: { nav.query = "" }) {
            ToolFinder(nav: nav) { findingTool = false }
                .frame(width: 540, height: 560)
                .preferredColorScheme(.dark)
        }
        .environment(\.smPalette, Ember.palette)
        .sheet(item: $explanation) { $0.sheet() }
        .background(WindowChrome())
        .ignoresSafeArea(.container, edges: .top)
    }

    @ViewBuilder
    private var workspaceContent: some View {
        switch nav.selected.workspace {
        case .overview:
            MacOverview(sessions: sessions) { explain(.macHealth, $0) }
        case .storage:
            if nav.selected.key == "smart-cleanup" {
                SmartCleanupView(session: sessions.storage, openFolder: { nav.open(.storage, "explore") }) { nav.open(.storage, "cleanup") }
            } else {
                StorageWorkspaceView(session: sessions.storage, route: nav.selected.key) { nav.open(.storage, $0) }
            }
        case .performance:
            PerformanceWorkspaceView(session: sessions.performance,
                route: PerformanceRoute(rawValue: nav.selected.key) ?? .culprits,
                onExplain: { explain(.performance, $0) }) { nav.open(.performance, $0.rawValue) }
        case .agents:
            ContextWorkspaceView(session: sessions.context, route: ContextRoute(rawValue: nav.selected.key) ?? .usage,
                onExplain: { explain(.usage, $0) }) { nav.open(.agents, $0.rawValue) }
        case .browser:
            BrowserWorkspaceView(route: nav.selected.key,
                onExplainProtection: { explain(.protection, $0) }) { nav.open(.browser, $0) }
        case .network:
            NetworkView { explain(.network, $0) }
        }
    }

    private func explain(_ topic: CodexWorkspaceExplanation.Topic, _ reading: String) {
        explanation = CodexWorkspaceExplanation(topic, reading: reading)
    }
}


/// Preserve native window controls and dragging while the workspace draws its own header.
private struct WindowChrome: NSViewRepresentable {
    final class Attachment: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak window] in
                guard let window else { return }
                self.configure(window)
            }
        }

        private func configure(_ window: NSWindow) {
            // Start in the workspace. Search still participates in tab order and Cmd-K.
            window.initialFirstResponder = window.contentView
            if let editor = window.firstResponder as? NSTextView, editor.isFieldEditor, editor.string.isEmpty {
                window.makeFirstResponder(nil)
            }
            window.backgroundColor = NSColor(Ember.canvas)
            window.styleMask.insert(.fullSizeContentView)
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.toolbar = nil
            window.isMovableByWindowBackground = true
        }
    }

    func makeNSView(context: Context) -> Attachment { Attachment() }
    func updateNSView(_ view: Attachment, context: Context) {}
}
