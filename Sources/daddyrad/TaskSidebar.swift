import SwiftUI

struct TaskSidebar: View {
    @ObservedObject var nav: Navigation
    @Binding var findingTool: Bool
    let showUsageHero: Bool
    @State private var hovered: MacTask?
    private static let logo = Bundle.module.url(forResource: "FieldDoctor", withExtension: "svg").flatMap(NSImage.init(contentsOf:))

    var body: some View {
        let current = TaskTool.owner(of: nav.selected)
        GeometryReader { bounds in
            VStack(alignment: .leading, spacing: 0) {
                if current == .home || current == .network || (nav.selected.key == "usage" && showUsageHero) {
                    HStack(spacing: 8) {
                        if let logo = Self.logo {
                            Image(nsImage: logo).resizable().scaledToFit().frame(width: 48, height: 48)
                        }
                        Text("daddyrad").font(.system(size: 23, weight: .bold)).tracking(-0.7)
                    }.padding(.leading, 16).frame(height: 92)
                } else {
                    JournalArt(scene: .scene(for: nav.selected))
                        .frame(height: min(204, bounds.size.height * 0.23))
                }
                ForEach(MacTask.daily) { task in
                    let selected = current == task
                    HStack(spacing: 0) {
                        Button { nav.open(task.start) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: task.symbol).frame(width: 23)
                                Text(task.rawValue).fontWeight(selected ? .semibold : .medium)
                            }.padding(.leading, 12).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }.accessibilityAddTraits(selected ? .isSelected : [])
                        if task.tools.count > 1 { toolMenu(task) }
                    }.foregroundStyle(selected ? Journal.green : Journal.cream)
                        .background(selected ? Journal.green.opacity(0.13) : Color.white.opacity(hovered == task ? 0.06 : 0),
                                    in: RoundedRectangle(cornerRadius: 10))
                        .onHover { hovered = $0 ? task : nil }
                    if task == .home { Divider().padding(.vertical, 9) }
                }
                Spacer(minLength: 8)
                Divider()
                HStack {
                    Button { findingTool = true } label: {
                        Label("Find a tool", systemImage: "magnifyingglass")
                    }.help("Find a tool (⌘K)")
                    Text("⌘K").foregroundStyle(Journal.muted)
                    Spacer()
                    toolMenu(.settings)
                }.padding(.horizontal, 12)
            }
            .buttonStyle(.plain).font(.system(size: 17))
            .foregroundStyle(Journal.cream).lineLimit(1)
            .padding(.horizontal, 10).padding(.top, 36).padding(.bottom, 15)
        }.frame(width: 268)
    }

    private func toolMenu(_ task: MacTask) -> some View {
        Menu {
            ForEach(task.tools) { tool in
                Button {
                    nav.open(tool.destination)
                } label: {
                    if nav.selected == tool.destination {
                        Label(tool.label, systemImage: "checkmark")
                    } else { Text(tool.label) }
                }
            }
            if task == .settings {
                Divider()
                SettingsLink { Text("Browser settings") }
            }
        } label: {
            Image(systemName: task == .settings ? "gearshape" : "chevron.down")
                .font(.system(size: task == .settings ? 19 : 13, weight: .semibold))
                .frame(width: 32, height: 44).contentShape(Rectangle())
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel(task.rawValue + " options").help(task.rawValue + " options")
    }
}

struct ToolFinder: View {
    @ObservedObject var nav: Navigation
    let close: () -> Void
    @FocusState private var focused: Bool
    @State private var index = 0

    private func select(_ tool: TaskTool) {
        nav.open(tool.destination)
        close()
    }

    var body: some View {
        let results = TaskTool.results(nav.query)
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Find a tool").font(Journal.heading(28))
                Spacer()
                Button("Done", action: close).keyboardShortcut(.cancelAction)
            }
            TextField("Search tasks, tools and settings", text: $nav.query)
                .font(.system(size: 18)).textFieldStyle(.roundedBorder).controlSize(.large)
                .focused($focused).onAppear { focused = true }
                .onSubmit { if results.indices.contains(index) { select(results[index]) } }
                .onKeyPress(.downArrow) { index = min(index + 1, max(0, results.count - 1)); return .handled }
                .onKeyPress(.upArrow) { index = max(0, index - 1); return .handled }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        if results.isEmpty { Text("No matching tools").font(.title3) }
                        ForEach(Array(results.enumerated()), id: \.element.id) { position, tool in
                            Button { select(tool) } label: {
                                HStack {
                                    Image(systemName: tool.task.symbol).frame(width: 24)
                                    Text(nav.query.isEmpty ? tool.task.rawValue : tool.label)
                                    Spacer()
                                    if !nav.query.isEmpty { Text(tool.task.rawValue).font(.system(size: 14)).foregroundStyle(Journal.muted) }
                                }.font(.system(size: 17)).padding(12).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).id(position)
                            .background(position == index ? Journal.green.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }.onChange(of: nav.query) { index = 0; proxy.scrollTo(0) }
                    .onChange(of: index) { proxy.scrollTo(index) }
            }
        }.padding(22).foregroundStyle(Journal.cream).background(Journal.paper)
    }
}
