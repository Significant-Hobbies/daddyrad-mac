import SwiftUI

struct WorkspaceBar: View {
    @ObservedObject var nav: Navigation
    @Binding var findingTool: Bool
    @State private var hovered: Workspace?
    private static let logo = Bundle.module.url(forResource: "FieldDoctor", withExtension: "svg").flatMap(NSImage.init(contentsOf:))

    var body: some View {
        HStack(spacing: 16) {
            Button { nav.open(.home) } label: {
                HStack(spacing: 6) {
                    if let logo = Self.logo {
                        Image(nsImage: logo).resizable().scaledToFit().frame(width: 42, height: 42)
                    }
                    Text("daddyrad").font(.system(size: 21, weight: .bold)).tracking(-0.7)
                }
            }
            Spacer(minLength: 0)
            ForEach(Workspace.allCases) { workspace in
                let selected = nav.selected.workspace == workspace
                HStack(spacing: 1) {
                    Button(workspace.rawValue) { nav.open(workspace.tools[0]) }
                        .padding(.vertical, 12)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    if workspace.tools.count > 1 {
                        Menu {
                            ForEach(workspace.tools) { item in
                                Button(item.title) { nav.open(item) }
                            }
                        } label: {
                            Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                                .frame(width: 19, height: 32)
                        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .accessibilityLabel("All \(workspace.rawValue) tools")
                    }
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(selected ? Journal.green : hovered == workspace ? Journal.cream : Journal.muted)
                .overlay(alignment: .bottom) {
                    if selected { Capsule().fill(Journal.green).frame(height: 2) }
                }
                .onHover { hovered = $0 ? workspace : nil }
            }
            Spacer(minLength: 0)
            Button { findingTool = true } label: { Image(systemName: "magnifyingglass").frame(width: 30, height: 36) }
                .help("Find a tool (⌘K)").accessibilityLabel("Find a tool")
            SettingsLink { Image(systemName: "gearshape").frame(width: 30, height: 36) }
                .help("Browser settings").accessibilityLabel("Browser settings")
        }
        .lineLimit(1).buttonStyle(.plain).font(.title3).foregroundStyle(Journal.cream)
        .padding(.leading, 90).padding(.trailing, 24).frame(height: 70)
    }
}

struct WorkspaceIndex: View {
    @ObservedObject var nav: Navigation

    var body: some View {
        let workspace = nav.selected.workspace
        VStack(alignment: .leading, spacing: 0) {
            JournalArt(scene: .scene(for: nav.selected))
                .frame(height: 140).padding(.vertical, 4)
            Text(workspace.rawValue).font(Journal.heading(26)).foregroundStyle(Journal.cream)
                .padding(.leading, 17).padding(.bottom, 14).accessibilityAddTraits(.isHeader)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(workspace.tools) { tool in
                            let selected = tool == nav.selected
                            Button {
                                nav.open(tool)
                            } label: {
                                Text(tool.title).font(.system(size: 14, weight: selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? Journal.green : Journal.muted)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 12).padding(.vertical, 8)
                                    .background(selected ? Journal.green.opacity(0.09) : Color.clear,
                                                in: RoundedRectangle(cornerRadius: 7))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).id(tool.id)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }.padding(.horizontal, 8).padding(.bottom, 14)
                }.onChange(of: nav.selected, initial: true) { _, tool in proxy.scrollTo(tool.id) }
            }
        }.frame(width: 222)
    }
}
