import SwiftUI

struct TaskSidebar: View {
    @ObservedObject var nav: Navigation
    @Binding var findingTool: Bool
    let showUsageHero: Bool
    @State private var expanded: MacTask?
    @State private var settingsHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let logo = Bundle.module.url(forResource: "FieldDoctor", withExtension: "svg").flatMap(NSImage.init(contentsOf:))

    var body: some View {
        let selectedItem = TaskTool.sidebarItem(for: nav.selected)
        let current = selectedItem?.task ?? .home
        GeometryReader { bounds in
            let compact = bounds.size.height < 760
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    if current == .home || current == .network || (nav.selected.key == "usage" && showUsageHero) {
                        HStack(spacing: 10) {
                            if let logo = Self.logo {
                                Image(nsImage: logo).resizable().scaledToFit().frame(width: 50, height: 50)
                            }
                            Text("daddyrad").font(.system(size: 23, weight: .bold)).tracking(-0.7)
                        }
                    } else {
                        JournalArt(scene: .scene(for: nav.selected))
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: compact ? 66 : min(150, bounds.size.height * 0.15))
                .padding(.top, 32).padding(.bottom, compact ? 4 : 12)

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: compact ? 2 : 4) {
                            ForEach(MacTask.daily) { task in
                                let active = current == task
                                let open = expanded == task
                                let group = task.tools.count > 1
                                Button {
                                    if group {
                                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                            expanded = open ? nil : task
                                        }
                                    } else {
                                        expanded = nil
                                        nav.open(task.start)
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: task.symbol).frame(width: 22)
                                        Text(task.rawValue).fontWeight(active || open ? .semibold : .medium)
                                        Spacer(minLength: 0)
                                        if group {
                                            Image(systemName: "chevron.right")
                                                .font(.system(size: 12, weight: .semibold))
                                                .rotationEffect(.degrees(open ? 90 : 0))
                                                .foregroundStyle(open ? Journal.green : Journal.muted)
                                        }
                                    }.padding(.horizontal, 12).frame(height: compact ? 36 : 42)
                                }
                                .buttonStyle(NavigationRowStyle(selected: active && !open))
                                .accessibilityValue(group ? (open ? "Expanded" : "Collapsed") : "")
                                .id(task)
                                if open {
                                    VStack(spacing: 2) {
                                        ForEach(task.tools) { tool in
                                            Button { nav.open(tool.destination) } label: {
                                                Text(tool.label)
                                                    .font(.system(size: 15, weight: selectedItem?.id == tool.id ? .semibold : .regular))
                                                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                                                    .padding(.horizontal, 10).padding(.vertical, compact ? 5 : 7)
                                                    .frame(maxWidth: .infinity, minHeight: compact ? 30 : 34, alignment: .leading)
                                            }.buttonStyle(NavigationRowStyle(selected: selectedItem?.id == tool.id, secondary: true)).id(tool.id)
                                        }
                                    }.padding(.leading, 12)
                                        .overlay(alignment: .leading) { Rectangle().fill(Journal.rule).frame(width: 1) }
                                        .padding(.leading, 22).padding(.bottom, 6)
                                }
                                if task == .home { Divider().padding(.vertical, 7) }
                            }
                        }.padding(.horizontal, 12).padding(.vertical, 4)
                    }
                    .onChange(of: current, initial: true) { _, task in
                        expanded = task == .home || task == .settings ? nil : task
                    }
                    .onChange(of: expanded) { _, task in
                        if let task, let last = task.tools.last {
                            DispatchQueue.main.async { proxy.scrollTo(last.id) }
                        }
                    }
                }
                Divider().padding(.horizontal, 14)
                HStack(spacing: 6) {
                    Button { findingTool = true } label: {
                        HStack {
                            Label("Find a tool", systemImage: "magnifyingglass")
                            Spacer()
                            Text("⌘K").foregroundStyle(Journal.muted)
                        }.padding(.horizontal, 10).frame(height: 38)
                    }.buttonStyle(NavigationRowStyle()).help("Find a tool (⌘K)")
                    Menu {
                        ForEach(MacTask.settings.tools) { tool in
                            Button(tool.label) { nav.open(tool.destination) }
                        }
                        Divider()
                        SettingsLink { Text("Browser settings") }
                    } label: {
                        Image(systemName: "gearshape").frame(width: 36, height: 38)
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .background(current == .settings ? Journal.green.opacity(0.14) : Journal.cream.opacity(settingsHovered ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 8))
                        .onHover { settingsHovered = $0 }
                        .accessibilityLabel("Settings").help("Settings")
                }.padding(12)
            }.font(.system(size: 16)).foregroundStyle(Journal.cream)
        }.frame(width: 268)
            .background(Color.black.opacity(0.15))
    }
}

struct NavigationRowStyle: ButtonStyle {
    var selected = false
    var secondary = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, selected: selected, secondary: secondary)
    }

    private struct Face: View {
        let configuration: ButtonStyle.Configuration
        let selected: Bool
        let secondary: Bool
        @State private var hovered = false
        var body: some View {
            configuration.label
                .foregroundStyle(selected ? Journal.green : secondary && !hovered ? Journal.muted : Journal.cream)
                .background((selected ? Journal.green : Journal.cream)
                    .opacity((selected ? 0.13 : 0) + (configuration.isPressed ? 0.15 : hovered ? 0.08 : 0)),
                    in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
                .accessibilityAddTraits(selected ? .isSelected : [])
        }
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
                            .buttonStyle(NavigationRowStyle(selected: position == index)).id(position)
                        }
                    }
                }.onChange(of: nav.query) { index = 0; proxy.scrollTo(0) }
                    .onChange(of: index) { proxy.scrollTo(index) }
            }
        }.padding(22).foregroundStyle(Journal.cream).background(Journal.paper)
    }
}
