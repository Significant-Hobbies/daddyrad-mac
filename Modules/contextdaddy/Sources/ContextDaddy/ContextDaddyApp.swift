import AppKit
import SwiftUI
@preconcurrency import UserNotifications

public enum ContextDaddyMain {
    @MainActor
    public static func main() {
        if CommandLine.arguments.contains("--check-ui-resources") {
            guard ContextUIResources.loaded else {
                FileHandle.standardError.write(Data("ContextDaddy UI resources missing or invalid\n".utf8))
                exit(EXIT_FAILURE)
            }
            print("ContextDaddy UI resources loaded")
            return
        }
        ContextDaddyApp.main()
    }
}

struct ContextDaddyApp: App {
    @NSApplicationDelegateAdaptor(ContextDaddyAppDelegate.self) private var appDelegate
    @State private var model = ContextDaddyModel()
    @StateObject private var updates = AppUpdates()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("ContextDaddy", id: "main") {
            RootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .frame(minWidth: 880, minHeight: 640)
                .onAppear {
                    appDelegate.activeWork = { model.activeWorkDescription }
                    appDelegate.openAllowance = {
                        model.show(.overview)
                        openWindow(id: "main")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    if !ContextStartupCheck.enabled { model.startAllowanceMonitoring() }
                    ContextStartupCheck.windowAppeared()
                }
                .task { if !ContextStartupCheck.enabled { updates.start(model: model) } }
        }
        .defaultSize(width: 1240, height: 800)
        // Keep the window at least as wide as RootView's minimum; a narrower
        // window would center the overflowing content and cut off its left edge.
        .windowResizability(.contentMinSize)
        .defaultPosition(.center)
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(after: .appInfo) {
                DaddyUpdateMenu(updates: updates)
            }
        }
        MenuBarExtra {
            ContextMenu(model: model)
        } label: {
            Label("ContextDaddy", systemImage: "square.stack.3d.up")
        }
        .menuBarExtraStyle(.menu)
    }
}

@MainActor
final class ContextDaddyAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var activeWork: (() -> String?)?
    var openAllowance: (() -> Void)?
    func applicationDidFinishLaunching(_ notification: Notification) {
        if Bundle.main.bundleURL.pathExtension == "app", Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().delegate = self
        }
        NSApplication.shared.applicationIconImage = ContextDoodleArt.appIcon()
        DispatchQueue.main.async {
            guard let window = NSApplication.shared.windows.first,
                  let screen = window.screen ?? NSScreen.main else { return }
            let visible = screen.visibleFrame.insetBy(dx: 18, dy: 18)
            guard !visible.contains(window.frame) else { return }

            var frame = window.frame
            frame.size.width = min(frame.width, visible.width)
            frame.size.height = min(frame.height, visible.height)
            frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
            window.setFrame(frame, display: true)
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        NSApplication.shared.applicationIconImage = ContextDoodleArt.appIcon()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              ContextWorkspaceSession.isAllowanceNotification(response.notification.request.identifier) else { return }
        await openAllowanceWindow()
    }

    private func openAllowanceWindow() { openAllowance?() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        DaddyQuitReview.shouldQuit(appName: "ContextDaddy", activeWork: activeWork?()) ? .terminateNow : .terminateCancel
    }

}

struct ContextMenu: View {
    let model: ContextDaddyModel

    var body: some View {
        DaddyMenuStatus(message: model.contextMenuStatus)
        if let lastRefresh = model.lastSuccessfulRefreshAt {
            Text("Last refresh: \(lastRefresh.formatted(date: .abbreviated, time: .shortened))")
        }
        Divider()
        DaddyMenuOpenButton(appName: "ContextDaddy")
        Button("Refresh Local Context") { Task { await model.refreshSkillLibrary() } }
            .disabled(model.isLoading)
        Divider()
        DaddyMenuQuitButton(appName: "ContextDaddy")
    }
}
