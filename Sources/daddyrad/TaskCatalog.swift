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
    let parentKey: String?
    var id: String { destination.id }

    init(_ task: MacTask, _ workspace: Workspace, _ key: String, _ label: String, _ keywords: String = "", under parentKey: String? = nil) {
        guard let route = workspace.tools.first(where: { $0.key == key }) else {
            preconditionFailure("Unknown destination \(workspace)/\(key)")
        }
        self.task = task
        self.destination = route
        self.label = label
        self.keywords = keywords
        self.parentKey = parentKey
    }

    static let catalog: [Self] = [
        .init(.home, .overview, "overview", "Mac overview"),
        .init(.clean, .storage, "smart-cleanup", "Smart Cleanup", "disk space caches trash"),
        .init(.clean, .storage, "duplicates", "Find duplicates"),
        .init(.clean, .storage, "developer", "Developer storage", "dependencies build caches"),
        .init(.clean, .storage, "ai-sessions", "Archive AI sessions"),
        .init(.files, .storage, "files", "Find files", "search"),
        .init(.files, .storage, "explore", "Explore disk usage", "large folders"),
        .init(.files, .storage, "applications", "Apps & support files", "applications"),
        .init(.files, .storage, "history", "Scan history & recovery", "snapshots disk usage over time"),
        .init(.performance, .performance, "culprits", "CPU & memory usage", "ram slow"),
        .init(.performance, .performance, "processes", "Running processes", "stop history"),
        .init(.performance, .performance, "diagnose", "Diagnose a slowdown", "record profile traces export compare follow-up follow up"),
        .init(.performance, .performance, "thermals", "Fans, heat & battery"),
        .init(.network, .network, "wifi", "Signal & speed", "internet wifi"),
        .init(.network, .performance, "ports", "Listening ports", "network"),
        .init(.agents, .agents, "usage", "Usage & credits", "codex claude grok reset expiry"),
        .init(.agents, .performance, "agents", "Live agent processes"),
        .init(.agents, .agents, "skills", "Skills & plugins"),
        .init(.agents, .agents, "memory", "Memory & instructions"),
        .init(.agents, .agents, "telemetry", "Run history"),
        .init(.browser, .browser, "attention", "Time on sites", "screen time"),
        .init(.browser, .browser, "tabs", "Open tabs"),
        .init(.browser, .browser, "history", "History & tags", "browsing dashboard archive totals"),
        .init(.browser, .browser, "blocking", "Block sites"),
        .init(.settings, .storage, "settings", "Storage settings"),
        .init(.settings, .storage, "agent-access", "AI access to storage scans", "codex mcp"),
        .init(.settings, .storage, "drive-monitoring", "Disk space alerts"),
        .init(.settings, .storage, "mac-controls", "Privacy, Finder & Mac preferences", "dock typing windows"),
        .init(.settings, .performance, "alerts", "Performance alerts"),
        .init(.settings, .performance, "access", "App permissions"),
        .init(.settings, .browser, "permissions", "Browser permissions"),
        .init(.settings, .browser, "router", "Open links in a browser profile"),
    ]

    // Search shortcuts target an operation inside a task, never a second sidebar row.
    static let specialist: [Self] = [
        .init(.performance, .performance, "memory", "Inspect memory pressure", "ram history", under: "processes"),
        .init(.clean, .storage, "cleanup", "Detailed cleanup review", under: "smart-cleanup"),
        .init(.clean, .storage, "worktrees", "Review Git worktrees", under: "developer"),
        .init(.clean, .storage, "projects", "Review project artifacts", "projects recovery plan", under: "developer"),
        .init(.files, .storage, "app-data", "Inspect app data", "support files", under: "applications"),
        .init(.files, .storage, "easy-move", "Restore moved files", "easy move recovery", under: "history"),
        .init(.agents, .agents, "plugins", "Manage plugins", under: "skills"),
        .init(.agents, .agents, "cleanup", "Restore or clean up skills", under: "skills"),
        .init(.agents, .agents, "projects", "Compare project instructions", "project context", under: "memory"),
        .init(.agents, .agents, "files", "Inspect agent source files", under: "memory"),
        .init(.agents, .agents, "diagnostics", "Diagnose agent setup", under: "memory")
    ]

    static func sidebarItem(for item: Destination) -> Self? {
        if let direct = catalog.first(where: { $0.destination == item }) { return direct }
        guard let detail = specialist.first(where: { $0.destination == item }) else { return nil }
        return catalog.first { $0.task == detail.task && $0.destination.key == detail.parentKey }
    }

    static func owner(of item: Destination) -> MacTask {
        sidebarItem(for: item)?.task ?? .home
    }

    static func results(_ query: String) -> [Self] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
        if terms.isEmpty { return MacTask.daily.compactMap { $0.tools.first } }
        let matches = (catalog + specialist).filter { tool in
            let d = tool.destination
            let names = [tool.label, d.title, d.key, tool.keywords].joined(separator: " ").lowercased()
            let group = [d.workspace.rawValue, tool.task.rawValue].joined(separator: " ").lowercased()
            if tool.parentKey != nil && terms.allSatisfy({ group.contains($0) }) { return false }
            let words = names + " " + group
            return terms.allSatisfy { words.contains($0) }
        }
        // Return should prefer a named tool over an incidental group match.
        let exact = terms.joined(separator: " ")
        let exactDetails = matches.filter { $0.parentKey != nil && $0.destination.key == exact }
        return matches.filter { candidate in
            !exactDetails.contains { $0.task == candidate.task && $0.parentKey == candidate.destination.key }
        }.sorted { a, b in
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
