import SwiftUI
import SaaSMakerUI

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
        case .overview: Color(red: 0.97, green: 0.72, blue: 0.25)
        case .storage: Color(red: 0.53, green: 0.70, blue: 0.98)
        case .performance: Color(red: 0.96, green: 0.56, blue: 0.48)
        case .network: Color(red: 0.36, green: 0.78, blue: 0.83)
        case .agents: Color(red: 0.42, green: 0.79, blue: 0.62)
        case .browser: Color(red: 0.74, green: 0.66, blue: 0.98)
        }
    }

    var shortcuts: Set<String> {
        switch self {
        case .overview: ["overview"]
        case .storage: ["smart-cleanup", "explore"]
        case .performance: ["culprits", "diagnose", "processes"]
        case .network: ["wifi"]
        case .agents: ["usage", "skills", "memory", "projects"]
        case .browser: ["attention", "history", "tabs", "blocking"]
        }
    }

    var tools: [Destination] {
        let entries: [(String, String)]
        switch self {
        case .overview:
            entries = [("overview", "Mac overview")]
        case .storage:
            entries = [("smart-cleanup", "Smart Cleanup"), ("cleanup", "Detailed review"), ("developer", "Developer insights"),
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
        case (.storage, "scan-results"):
            open(Destination(workspace: .storage, key: key, title: "Scan results"))
        case (.storage, "worktrees"), (.storage, "git-worktrees"): open(.storage, "smart-cleanup")
        default:
            if let item = workspace.tools.first(where: { $0.key == key }) { open(item) }
        }
    }
}

struct WorkspaceSidebar: View {
    @ObservedObject var nav: Navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    private static let mascot = Bundle.module.url(forResource: "FieldDoctor", withExtension: "svg").flatMap(NSImage.init(contentsOf:))
    private static let palette: SMPalette = {
        var palette = SMPalette.ink.dark.brand(Color(red: 0.97, green: 0.72, blue: 0.25), foreground: .black)
        palette.surface = Color(white: 0.14)
        palette.mutedForeground = Color(white: 0.75)
        return palette
    }()
    @State private var browsingTools = false
    @State private var hovered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                if let mascot = Self.mascot {
                    Image(nsImage: mascot).resizable().scaledToFit()
                        .frame(width: 34, height: 34).accessibilityHidden(true)
                }
                Text("daddyrad").font(.system(size: 19, weight: .semibold)).tracking(-0.7)
            }.padding(.top, 16).padding(.bottom, 18)
            SMSearchField("Find a tool…", text: $nav.query, focus: $searchFocused, accessibilityLabel: "Find a tool") {
                guard !nav.query.isEmpty, let first = Workspace.allCases.flatMap(\.tools).first(where: matches) else { return }
                nav.open(first)
                searchFocused = false
            }
            .onReceive(NotificationCenter.default.publisher(for: .findWorkspaceTool)) { _ in searchFocused = true }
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
            Divider()
            Button("Browse all tools", systemImage: "square.grid.2x2") { browsingTools = true }
                .buttonStyle(.plain).padding(.vertical, 12)
                .sheet(isPresented: $browsingTools) {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack {
                            Text("All tools").font(.title2.bold())
                            Spacer()
                            Button("Done") { browsingTools = false }.keyboardShortcut(.cancelAction)
                        }
                        ScrollView {
                            VStack(alignment: .leading, spacing: 20) {
                                ForEach(Workspace.allCases) { workspace in
                                    VStack(alignment: .leading, spacing: 8) {
                                        Label(workspace.rawValue, systemImage: workspace.symbol).font(.headline)
                                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 2), alignment: .leading) {
                                            ForEach(workspace.tools) { tool in
                                                SMSidebarTool(tool.title, selected: nav.selected == tool) {
                                                    browsingTools = false
                                                    nav.open(tool)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }.padding(20).frame(width: 540, height: 470)
                        .preferredColorScheme(.dark)
                }
        }.padding(.horizontal, 14).background(Color(white: 0.10))
            .environment(\.smPalette, Self.palette)
    }

    private func matches(_ item: Destination) -> Bool {
        let searchable = [item.title, item.key, item.workspace.rawValue].joined(separator: " ")
        return nav.query.isEmpty || searchable.localizedCaseInsensitiveContains(nav.query)
    }

    private func section(_ workspace: Workspace, tools: [Destination]) -> some View {
        let direct = workspace.tools.count == 1
        let selected = direct && nav.selected.workspace == workspace
        let open = !direct && (nav.expanded.contains(workspace) || !nav.query.isEmpty)
        return VStack(alignment: .leading, spacing: 3) {
            Button {
                if direct, let destination = workspace.tools.first { nav.open(destination) }
                else {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                        nav.query = ""
                        nav.toggle(workspace)
                    }
                }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: workspace.symbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(workspace.tint)
                        .frame(width: 25, height: 25)
                        .background(workspace.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                    Text(workspace.rawValue).font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 2)
                    if !direct {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                            .rotationEffect(.degrees(open ? 90 : 0)).foregroundStyle(.secondary)
                    }
                }.padding(.horizontal, 6).frame(height: 36).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .background(fill(workspace.rawValue, selected: selected), in: RoundedRectangle(cornerRadius: 6))
                .onHover { track($0, id: workspace.rawValue) }
                .accessibilityHint(workspace == .network ? "Open Wi-Fi signal monitor" : "")
                .accessibilityValue(direct ? "" : open ? "Expanded" : "Collapsed")
                .accessibilityAddTraits(selected ? .isSelected : [])
            if open {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(tools.filter { !nav.query.isEmpty || workspace.shortcuts.contains($0.key) || $0 == nav.selected }) { item in
                        SMSidebarTool(item.title, selected: nav.selected == item) { nav.open(item) }
                    }
                }
                .environment(\.smPalette, Self.palette.brand(workspace.tint, foreground: .black))
                .padding(.leading, 33)
                .overlay(alignment: .leading) {
                    Rectangle().fill(workspace.tint.opacity(0.28)).frame(width: 1).padding(.leading, 18)
                }.padding(.bottom, 5)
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

extension Notification.Name {
    static let findWorkspaceTool = Notification.Name("daddyrad.findWorkspaceTool")
}
