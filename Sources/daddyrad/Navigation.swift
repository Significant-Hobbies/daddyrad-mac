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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                Text("DR").font(.system(size: 15, weight: .heavy)).foregroundStyle(.black)
                    .frame(width: 34, height: 34).background(.white, in: RoundedRectangle(cornerRadius: 8))
                Text("daddyrad").font(.system(size: 19, weight: .semibold)).tracking(-0.7)
            }.padding(.top, 16).padding(.bottom, 18)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a tool…", text: $nav.query).textFieldStyle(.plain)
                    .accessibilityLabel("Find a tool")
            }.padding(.horizontal, 10).frame(height: 32)
                .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
                .padding(.bottom, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Workspace.allCases) { workspace in
                        let tools = workspace.tools.filter(matches)
                        if !tools.isEmpty { section(workspace, tools: tools) }
                    }
                    if !Workspace.allCases.flatMap(\.tools).contains(where: matches) {
                        Text("No matching tools").foregroundStyle(.secondary).padding(8)
                    }
                }.padding(.bottom, 16)
            }
        }.padding(.horizontal, 14).background(Color(white: 0.10))
    }

    private func matches(_ item: Destination) -> Bool {
        nav.query.isEmpty || (item.title + " " + item.workspace.rawValue).localizedCaseInsensitiveContains(nav.query)
    }

    private func section(_ workspace: Workspace, tools: [Destination]) -> some View {
        let home = workspace == .overview
        let open = !home && (nav.expanded.contains(workspace) || !nav.query.isEmpty)
        let extra = workspace.tools.filter { !workspace.shortcuts.contains($0.key) }
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 2) {
                Button {
                    if home { nav.open(.home) }
                    else {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                            nav.query = ""
                            nav.toggle(workspace)
                        }
                    }
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: workspace.symbol).frame(width: 17)
                        Text(workspace.rawValue).font(.system(size: 13, weight: .semibold))
                        Spacer(minLength: 2)
                        if !home {
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                                .rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(.secondary)
                        }
                    }.padding(.horizontal, 8).frame(height: 32).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .background(fill(workspace.rawValue, selected: home && nav.selected == .home), in: RoundedRectangle(cornerRadius: 6))
                    .onHover { track($0, id: workspace.rawValue) }
                    .accessibilityValue(home ? "" : open ? "Expanded" : "Collapsed")
                    .accessibilityAddTraits(home && nav.selected == .home ? .isSelected : [])
                if open && nav.query.isEmpty && !extra.isEmpty {
                    Menu {
                        ForEach(extra) { item in Button(item.title) { nav.open(item) } }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 25, height: 28).contentShape(Rectangle())
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .foregroundStyle(.secondary)
                        .help("More " + workspace.rawValue.lowercased() + " tools")
                        .accessibilityLabel("More " + workspace.rawValue.lowercased() + " tools")
                }
            }
            if open {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(tools.filter { !nav.query.isEmpty || workspace.shortcuts.contains($0.key) || $0 == nav.selected }) { item in
                        Button { nav.open(item) } label: {
                            Text(item.title).font(.system(size: 12))
                                .foregroundStyle(nav.selected == item ? Color.primary : Color(white: 0.75))
                                .padding(.horizontal, 9).frame(maxWidth: .infinity, minHeight: 27, alignment: .leading)
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .background(fill(item.id, selected: nav.selected == item), in: RoundedRectangle(cornerRadius: 5))
                            .onHover { track($0, id: item.id) }
                            .accessibilityAddTraits(nav.selected == item ? .isSelected : [])
                    }
                }.padding(.leading, 25).padding(.bottom, 5)
            }
        }
    }

    private func fill(_ id: String, selected: Bool) -> Color {
        .white.opacity(selected ? 0.10 : hovered == id ? 0.055 : 0)
    }

    private func track(_ inside: Bool, id: String) {
        if inside { hovered = id } else if hovered == id { hovered = nil }
    }
}
