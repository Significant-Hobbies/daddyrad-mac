import SwiftUI

enum Workspace: String, CaseIterable, Identifiable {
    case overview = "Overview", storage = "Storage", performance = "Performance", agents = "Agents", browser = "Browser"
    var id: Self { self }

    var symbol: String {
        switch self {
        case .overview: "rectangle.grid.2x2"
        case .storage: "internaldrive"
        case .performance: "waveform.path.ecg"
        case .agents: "terminal"
        case .browser: "macwindow.on.rectangle"
        }
    }

    var shortcuts: Set<String> {
        switch self {
        case .overview: ["overview"]
        case .storage: ["cleanup", "worktrees", "explore"]
        case .performance: ["culprits", "diagnose", "processes"]
        case .agents: ["usage", "skills", "projects"]
        case .browser: ["attention", "tabs", "history"]
        }
    }

    var tools: [Destination] {
        let entries: [(String, String)]
        switch self {
        case .overview:
            entries = [("overview", "Mac overview")]
        case .storage:
            entries = [("cleanup", "Find space to clean"), ("worktrees", "Git worktrees"), ("developer", "Developer insights"),
                       ("explore", "Disk explorer"), ("files", "Find files"), ("duplicates", "Duplicates"), ("applications", "Applications"),
                       ("ai-sessions", "AI sessions & archives"), ("history", "Scan history & growth"), ("easy-move", "Easy Move & recovery"),
                       ("projects", "Projects"), ("app-data", "Application data"), ("mac-controls", "Mac controls"),
                       ("drive-monitoring", "Drive monitoring"), ("agent-access", "Agent access"),
                       ("settings", "Storage settings")]
        case .performance:
            entries = [("culprits", "Find resource culprits"), ("diagnose", "Diagnose a slow moment"), ("processes", "Processes & stop history"),
                       ("memory", "Memory pressure"), ("thermals", "Thermals & power"), ("ports", "Ports & network"),
                       ("agents", "Agent session wall"), ("follow-up", "Record a follow-up"), ("traces", "Traces & export"),
                       ("access", "Application access"), ("configuration", "Configuration"), ("alerts", "Performance alerts")]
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
    @Published var expanded: Set<Workspace> = [.overview]
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let names = defaults.stringArray(forKey: "expandedWorkspaces") {
            expanded = Set(names.compactMap(Workspace.init(rawValue:)))
        }
    }
    func toggle(_ workspace: Workspace) {
        if expanded.contains(workspace) { expanded.remove(workspace) } else { expanded.insert(workspace) }
        defaults.set(expanded.map(\.rawValue), forKey: "expandedWorkspaces")
    }
    func open(_ item: Destination) {
        query = ""
        expanded.insert(item.workspace)
        selected = item
    }
    func open(_ workspace: Workspace, _ key: String) {
        switch (workspace, key) {
        case (.storage, "processes"): open(.performance, "processes")
        case (.storage, "dashboard"): open(.home)
        default:
            if let item = workspace.tools.first(where: { $0.key == key }) { open(item) }
        }
    }
}

struct WorkspaceSidebar: View {
    @ObservedObject var nav: Navigation
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 11) {
                Text("DR").font(.system(size: 15, weight: .heavy)).foregroundStyle(.black)
                    .frame(width: 34, height: 34).background(.white, in: RoundedRectangle(cornerRadius: 8))
                Text("daddyrad").font(.system(size: 19, weight: .semibold)).tracking(-0.7)
            }.padding(.top, 16)
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a tool…", text: $nav.query).textFieldStyle(.plain)
            }.padding(8).background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Workspace.allCases) { workspace in
                        let tools = workspace.tools.filter { nav.query.isEmpty || ($0.title + " " + workspace.rawValue).localizedCaseInsensitiveContains(nav.query) }
                        if !tools.isEmpty {
                            let open = nav.expanded.contains(workspace) || !nav.query.isEmpty
                            Button {
                                nav.query = ""
                                nav.toggle(workspace)
                            } label: {
                                HStack {
                                    Image(systemName: workspace.symbol).frame(width: 19)
                                    Text(workspace.rawValue).fontWeight(.semibold)
                                    Spacer()
                                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption2)
                                }.padding(.vertical, 8).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityValue(open ? "Expanded" : "Collapsed")
                            if open {
                                VStack(alignment: .leading, spacing: 1) {
                                    let visible = tools.filter { !nav.query.isEmpty || workspace.shortcuts.contains($0.key) || $0 == nav.selected }
                                    ForEach(visible) { item in
                                        Button { nav.open(item) } label: {
                                            Text(item.title).font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
                                                .padding(.horizontal, 9).padding(.vertical, 6)
                                                .background(nav.selected == item ? Color.white.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 5))
                                        }.buttonStyle(.plain).accessibilityAddTraits(nav.selected == item ? .isSelected : [])
                                    }
                                    let more = tools.filter { !workspace.shortcuts.contains($0.key) }
                                    if nav.query.isEmpty && !more.isEmpty {
                                        Menu {
                                            ForEach(more) { item in
                                                Button(item.title) { nav.open(item) }
                                            }
                                        } label: {
                                            Label("More tools", systemImage: "ellipsis.circle")
                                                .font(.system(size: 12))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 9).padding(.vertical, 6)
                                        }
                                        .menuStyle(.borderlessButton)
                                        .fixedSize()
                                        .accessibilityLabel("More " + workspace.rawValue.lowercased() + " tools")
                                    }
                                }.padding(.leading, 18)
                            }
                        }
                    }
                    if !nav.query.isEmpty && !Workspace.allCases.flatMap(\.tools).contains(where: { ($0.title + " " + $0.workspace.rawValue).localizedCaseInsensitiveContains(nav.query) }) {
                        Text("No matching tools").foregroundStyle(.secondary).padding(.top)
                    }
                }.padding(.trailing, 3)
            }
        }.padding(.horizontal, 16).background(Color(white: 0.10))
    }
}
