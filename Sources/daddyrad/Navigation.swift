import StorageWorkspaceKit
import SwiftUI

enum Workspace: String, CaseIterable, Identifiable {
    case overview = "Overview", storage = "Storage", performance = "Performance", network = "Network", agents = "Agents", browser = "Browser"
    var id: Self { self }

    var symbol: String {
        switch self {
        case .overview: "rectangle.grid.2x2"
        case .storage: "internaldrive"
        case .performance: "waveform.path.ecg"
        case .network: "wifi"
        case .agents: "terminal"
        case .browser: "macwindow.on.rectangle"
        }
    }

    var tint: Color {
        switch self {
        case .overview: Ember.accent
        case .storage: Ember.accent
        case .performance: Color(red: 0.96, green: 0.56, blue: 0.48)
        case .network: Color(red: 0.36, green: 0.78, blue: 0.83)
        case .agents: Color(red: 0.42, green: 0.79, blue: 0.62)
        case .browser: Color(red: 0.48, green: 0.72, blue: 0.94)
        }
    }

    var tools: [Destination] {
        let entries: [(String, String)]
        switch self {
        case .overview:
            entries = [("overview", "Mac overview")]
        case .storage:
            entries = [("smart-cleanup", "Smart Cleanup"), ("cleanup", "Detailed review"), ("worktrees", "Git worktrees"), ("developer", "Developer insights"),
                       ("explore", "Disk Explorer"), ("files", "Find files"), ("duplicates", "Duplicates"), ("applications", "Applications"),
                       ("ai-sessions", "AI sessions & archives"), ("history", "Scan history & growth"), ("easy-move", "Easy Move & recovery"),
                       ("projects", "Projects"), ("app-data", "Application data"), ("mac-controls", "Mac controls"),
                       ("drive-monitoring", "Drive monitoring"), ("agent-access", "Agent access"),
                       ("settings", "Storage settings")]
        case .performance:
            entries = [("culprits", "Find resource culprits"), ("diagnose", "Diagnose a slow moment"), ("processes", "Processes & stop history"),
                       ("memory", "Memory pressure"), ("thermals", "Thermals & power"), ("ports", "Ports & network"),
                       ("agents", "Agent session wall"), ("follow-up", "Record a follow-up"), ("traces", "Traces & export"),
                       ("access", "Application access"), ("configuration", "Configuration"), ("alerts", "Performance alerts")]
        case .network:
            entries = [("wifi", "Wi-Fi signal monitor")]
        case .agents:
            entries = [("usage", "Usage & allowances"), ("skills", "Skills & invocation"), ("cleanup", "Skill cleanup & recovery"),
                       ("memory", "Memory & instructions"), ("projects", "Project context"), ("telemetry", "Run telemetry"),
                       ("plugins", "Plugins"), ("files", "Source files"), ("diagnostics", "Configuration diagnostics")]
        case .browser:
            entries = [("attention", "Attention"), ("dashboard", "Browsing dashboard"), ("tabs", "Open tabs"),
                       ("history", "History & tags"), ("blocking", "Site blocking"), ("router", "Link router & profiles"),
                       ("permissions", "Access & collection")]
        }
        return entries.map { Destination(workspace: self, key: $0.0, title: $0.1) }
    }
}

struct Destination: Identifiable, Hashable {
    let workspace: Workspace
    let key: String
    let title: String
    var id: String { workspace.rawValue + "/" + key }
    static let home = Workspace.overview.tools[0]
}

@MainActor final class Navigation: ObservableObject {
    @Published var selected: Destination = .home
    @Published var query = ""
    func open(_ item: Destination) {
        query = ""
        // Resolve old shortcuts and menu destinations here, including direct Destination callers.
        let replacement: String
        switch (item.workspace, item.key) {
        case (.performance, "traces"), (.performance, "follow-up"): replacement = "diagnose"
        case (.browser, "dashboard"): replacement = "history"
        default: selected = item; return
        }
        if let target = item.workspace.tools.first(where: { $0.key == replacement }) { selected = target }
    }
    func open(_ workspace: Workspace, _ key: String) {
        switch (workspace, key) {
        case (.storage, "processes"): open(.performance, "processes")
        case (.storage, "dashboard"): open(.home)
        case (.storage, "scan-results"):
            open(Destination(workspace: .storage, key: key, title: "Scan results"))
        case (.storage, "git-worktrees"): open(.storage, "worktrees")
        default:
            if let item = workspace.tools.first(where: { $0.key == key }) { open(item) }
        }
    }
}

extension Notification.Name {
    static let findWorkspaceTool = Notification.Name("daddyrad.findWorkspaceTool")
}
