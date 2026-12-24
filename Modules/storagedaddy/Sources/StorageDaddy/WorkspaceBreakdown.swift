import SwiftUI
import SaaSMakerUI

struct WorkspaceBreakdown {
    enum Kind: String, CaseIterable {
        case output = "Build output"
        case checkout = "Whole workspaces"
        case kept = "Protected"

        var icon: String {
            switch self {
            case .output: "shippingbox"
            case .checkout: "arrow.triangle.branch"
            case .kept: "lock"
            }
        }

        var index: Int {
            switch self {
            case .output: 0
            case .checkout: 1
            case .kept: 2
            }
        }
    }

    let groups: [Kind: [CleanupRow]]
    let matching: [CleanupRow]
    var total: Int64 { matching.reduce(0) { $0 + $1.bytes } }

    init(_ rows: [CleanupRow], query: String) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        matching = rows.filter { row in
            term.isEmpty || [row.title, row.id, row.reason ?? "", Self.kind(row).rawValue]
                .contains { $0.localizedCaseInsensitiveContains(term) }
        }
        groups = Dictionary(grouping: matching, by: Self.kind)
    }

    static func kind(_ row: CleanupRow) -> Kind {
        if row.group == .fleet && row.file?.releaseFolder != nil { return .output }
        return row.inBatch && row.verifiedWorktree ? .checkout : .kept
    }

    func visibleRows(_ filter: Kind?) -> [CleanupRow] {
        guard let filter else { return matching }
        return groups[filter, default: []]
    }

    func visibleCheckouts(_ filter: Kind?) -> Set<String> {
        guard filter == nil || filter == .checkout else { return [] }
        return Set(groups[.checkout, default: []].map(\.id))
    }

    func bytes(_ kind: Kind) -> Int64 { groups[kind, default: []].reduce(0) { $0 + $1.bytes } }
}

struct WorkspaceBreakdownView: View {
    typealias Kind = WorkspaceBreakdown.Kind
    let rows: [CleanupRow]
    @Binding var selection: Set<String>
    let trash: (LargeStorageEntry) -> Void
    @State private var filter: Kind?
    @State private var query = ""

    var body: some View {
        let result = WorkspaceBreakdown(rows, query: query)
        let visible = result.visibleRows(filter)
        let selectable = result.visibleCheckouts(filter)
        let selected = rows.filter { selection.contains($0.id) }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("Find a workspace, path or reason", text: $query).textFieldStyle(.roundedBorder)
                Text("\(visible.count) of \(rows.count) · \(space(visible.reduce(0) { $0 + $1.bytes }))")
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                ForEach(Kind.allCases.filter { result.groups[$0] != nil }, id: \.self) { kind in
                    Button { filter = filter == kind ? nil : kind } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label(kind.rawValue, systemImage: kind.icon).fontWeight(.medium)
                                Spacer()
                                if filter == kind { Image(systemName: "checkmark") }
                            }
                            Text(space(result.bytes(kind))).font(.title.bold()).monospacedDigit()
                        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(.white)
                            .background(LinearGradient(colors: Ember.tiles[kind.index], startPoint: .topLeading, endPoint: .bottomTrailing),
                                        in: RoundedRectangle(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(filter == kind ? 0.85 : 0.1)))
                    }.buttonStyle(.plain).help("Filter by " + kind.rawValue)
                }
            }
            if result.matching.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Kind.allCases.filter { filter == nil || filter == $0 }, id: \.self) { kind in
                            if let entries = result.groups[kind] {
                                HStack {
                                    Text("\(kind.rawValue) · \(entries.count)").font(.headline)
                                    if kind == .output {
                                        Text("Only dist moves to Trash. Source stays in place.").foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if kind == .checkout {
                                        Button("Select matching workspaces") { selection.formUnion(selectable) }
                                            .buttonStyle(.link)
                                    }
                                }.padding(.top, 14).padding(.bottom, 5)
                                ForEach(entries) { row in
                                    line(row, kind: kind)
                                    Divider()
                                }
                            }
                        }
                    }.padding(.trailing, 12)
                }
            }
            if !selected.isEmpty {
                HStack {
                    Text("\(selected.count) whole workspaces selected · \(space(selected.reduce(0) { $0 + $1.bytes }))")
                    Spacer()
                    Button("Clear selection") { selection.removeAll() }.buttonStyle(.link)
                }
            }
        }
        .onChange(of: query) { _, _ in filter = nil }
        .onChange(of: selectable) { _, visible in selection.formIntersection(visible) }
    }

    private func line(_ row: CleanupRow, kind: Kind) -> some View {
        HStack(spacing: 14) {
            if kind == .checkout {
                Toggle(row.title, isOn: Binding(get: { selection.contains(row.id) }, set: {
                    if $0 { selection.insert(row.id) } else { selection.remove(row.id) }
                })).toggleStyle(.checkbox).labelsHidden()
            }
            VStack(alignment: .leading, spacing: 5) {
                Text(row.title).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                Text((row.id as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 12, design: .monospaced)).foregroundStyle(Ember.palette.mutedForeground)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if kind == .kept {
                    Text(row.reason ?? "No verified removal available").foregroundStyle(Ember.accent)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(space(row.bytes)).monospacedDigit()
            Button("Reveal in Finder", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: row.id)])
            }.labelStyle(.iconOnly).buttonStyle(.plain).help("Reveal in Finder")
            if kind == .output, let file = row.file {
                Button("Trash…", systemImage: "trash") { trash(file) }.buttonStyle(SMMacButtonStyle(.primary))
            }
        }.padding(.vertical, 12)
    }
}
