import Foundation

/// A destination still belongs to its native module. Its entry point belongs
/// to the job the user is doing, even when that job spans modules.
enum MacTask: String, CaseIterable, Identifiable {
    case home = "Mac overview"
    case clean = "Free up space"
    case files = "Find files & apps"
    case performance = "Check performance"
    case network = "Check Wi-Fi"
    case agents = "Manage agents"
    case browser = "Browser activity"
    case settings = "Settings"

    var id: Self { self }
    static let daily = allCases.filter { $0 != .settings }

    var symbol: String {
        switch self {
        case .home: "house"
        case .clean: "sparkles"
        case .files: "folder"
        case .performance: "waveform.path.ecg"
        case .network: "wifi"
        case .agents: "terminal"
        case .browser: "safari"
        case .settings: "gearshape"
        }
    }

    var tools: [TaskTool] { TaskTool.catalog.filter { $0.task == self } }
    var start: Destination { tools[0].destination }
}

struct TaskTool: Identifiable {
    let task: MacTask
    let destination: Destination
    let label: String
    let keywords: String
    var id: String { destination.id }

    init(_ task: MacTask, _ workspace: Workspace, _ key: String, _ label: String, _ keywords: String = "") {
        guard let route = workspace.tools.first(where: { $0.key == key }) else {
            preconditionFailure("Unknown destination \(workspace)/\(key)")
        }
        self.task = task
        self.destination = route
        self.label = label
        self.keywords = keywords
    }

    static let catalog: [Self] = [
        .init(.home, .overview, "overview", "Mac overview"),
        .init(.clean, .storage, "cleanup", "Review cleanup", "disk space caches trash"),
        .init(.clean, .storage, "duplicates", "Find duplicates"),
        .init(.clean, .storage, "developer", "Developer storage", "dependencies build caches"),
        .init(.clean, .storage, "ai-sessions", "Archive AI sessions"),
        .init(.clean, .storage, "easy-move", "Move or recover files", "restore"),
        .init(.files, .storage, "files", "Find files", "search"),
        .init(.files, .storage, "explore", "Explore disk usage", "large folders"),
        .init(.files, .storage, "applications", "Applications"),
        .init(.files, .storage, "app-data", "App data"),
        .init(.files, .storage, "projects", "Projects"),
        .init(.files, .storage, "history", "Disk usage over time", "snapshots"),
        .init(.performance, .performance, "culprits", "CPU & memory usage", "ram slow"),
        .init(.performance, .performance, "processes", "Running processes", "stop"),
        .init(.performance, .performance, "diagnose", "Diagnose a slowdown", "record profile traces export"),
        .init(.performance, .performance, "memory", "Memory pressure", "ram"),
        .init(.performance, .performance, "thermals", "Fans, heat & battery"),
        .init(.network, .network, "wifi", "Signal & speed", "internet wifi"),
        .init(.network, .performance, "ports", "Listening ports", "network"),
        .init(.agents, .agents, "usage", "Usage & credits", "codex claude grok reset expiry"),
        .init(.agents, .performance, "agents", "Live sessions"),
        .init(.agents, .agents, "skills", "Skills"),
        .init(.agents, .agents, "plugins", "Plugins"),
        .init(.agents, .agents, "memory", "Memory & instructions"),
        .init(.agents, .agents, "projects", "Project context"),
        .init(.agents, .agents, "telemetry", "Review agent runs"),
        .init(.browser, .browser, "attention", "Time on sites", "screen time"),
        .init(.browser, .browser, "tabs", "Open tabs"),
        .init(.browser, .browser, "history", "History & tags"),
        .init(.browser, .browser, "blocking", "Block sites"),
        .init(.settings, .storage, "settings", "Storage settings"),
        .init(.settings, .storage, "agent-access", "AI access to storage scans", "codex mcp"),
        .init(.settings, .storage, "drive-monitoring", "Disk space alerts"),
        .init(.settings, .storage, "mac-controls", "Mac controls"),
        .init(.settings, .performance, "alerts", "Performance alerts"),
        .init(.settings, .performance, "access", "App permissions"),
        .init(.settings, .browser, "permissions", "Browser permissions"),
        .init(.settings, .browser, "router", "Open links in a browser profile"),
    ]

    // Direct shortcuts for recovery, diagnosis and scoped work. Keep these
    // reachable by name without making them separate everyday choices.
    static let specialist: [Self] = [
        .init(.clean, .storage, "worktrees", "Review Git worktrees"),
        .init(.performance, .performance, "follow-up", "Compare a follow-up recording"),
        .init(.agents, .agents, "cleanup", "Clean up or restore skills"),
        .init(.agents, .agents, "files", "Inspect agent source files"),
        .init(.agents, .agents, "diagnostics", "Diagnose agent setup"),
        .init(.browser, .browser, "dashboard", "Review browsing history totals")
    ]

    static func owner(of item: Destination) -> MacTask {
        if item.workspace == .performance && item.key == "traces" { return .performance }
        if item.workspace == .performance && item.key == "configuration" { return .settings }
        return (catalog + specialist).first { $0.destination == item }?.task ?? .home
    }

    static func results(_ query: String) -> [Self] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
        if terms.isEmpty { return MacTask.daily.compactMap { $0.tools.first } }
        let matches = (catalog + specialist).filter { tool in
            let d = tool.destination
            let words = [tool.label, d.title, d.key, tool.keywords, d.workspace.rawValue, tool.task.rawValue]
                .joined(separator: " ").lowercased()
            return terms.allSatisfy { words.contains($0) }
        }
        // Return should prefer a named tool over an incidental group match.
        let exact = terms.joined(separator: " ")
        return matches.sorted { a, b in
            func rank(_ tool: TaskTool) -> Int {
                let names = [tool.destination.title, tool.label, tool.destination.key].map { $0.lowercased() }
                if names.contains(exact) { return 0 }
                if names.contains(where: { $0.hasPrefix(exact) }) { return 1 }
                return 2
            }
            return rank(a) < rank(b)
        }
    }
}
