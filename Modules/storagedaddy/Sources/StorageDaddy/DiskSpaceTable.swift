import DiskCore
import SwiftUI

extension SpaceKind {
    var color: Color {
        switch self {
        case .system: .gray
        case .apps: .blue
        case .caches, .builds: .mint
        case .tools: .orange
        case .projects, .source: .indigo
        case .personal: .pink
        case .dependencies: .teal
        case .workspaces, .ai: .purple
        case .history: .yellow
        case .support: .cyan
        case .trash: .red
        case .other: .brown
        case .unknown: Color.secondary.opacity(0.55)
        }
    }

    var symbol: String {
        switch self {
        case .system: "apple.logo"
        case .apps: "square.grid.2x2.fill"
        case .caches, .builds: "shippingbox.fill"
        case .tools: "hammer.fill"
        case .projects, .source: "folder.fill"
        case .dependencies: "cube.box.fill"
        case .workspaces: "arrow.triangle.branch"
        case .history: "clock.arrow.circlepath"
        case .ai: "sparkles"
        case .personal: "person.crop.circle.fill"
        case .support: "externaldrive.fill"
        case .trash: "trash.fill"
        case .other: "doc.on.doc.fill"
        case .unknown: "questionmark.circle"
        }
    }
}

extension DiskBreakdown {
    var ordered: [SpaceKind] {
        SpaceKind.allCases.filter { $0 == $0.parent && groups[$0, default: 0] > 0 }.sorted {
            if $0 == .unknown || $1 == .unknown { return $1 == .unknown && $0 != .unknown }
            return groups[$0, default: 0] > groups[$1, default: 0]
        }
    }
}

struct DiskMeter: View {
    @ObservedObject var survey: DiskSurvey
    let disk: DiskBreakdown
    var body: some View {
        GeometryReader { proxy in
            let scale = proxy.size.width / Double(max(1, disk.total + disk.overlap))
            HStack(spacing: 0) {
                ForEach(disk.ordered, id: \.self) { kind in
                    let width = scale * Double(disk.groups[kind] ?? 0)
                    if kind == .unknown {
                        UnclassifiedButton(disk: disk, survey: survey, meter: true).frame(width: width)
                    } else {
                        kind.color.frame(width: width)
                            .help(kind.rawValue + " · " + space(disk.groups[kind] ?? 0))
                    }
                }
                Color.secondary.opacity(0.13)
            }.clipShape(Capsule())
        }.frame(height: 12)
    }
}

struct DiskSpaceTable: View {
    let disk: DiskBreakdown
    @ObservedObject var survey: DiskSurvey
    let compact: Bool
    let rows: [CleanupRow]
    let unchecked: Set<String>
    let map: Bool
    @Binding var folders: CleanupFolders
    var initialKind: SpaceKind? = nil
    @State private var focusedPath: String?
    let explore: (String) -> Void
    let review: (String, [CleanupRow]) -> Void
    @State var expanded: Set<SpaceKind> = [.projects]
    @State private var query = ""
    @State private var filtering: SpaceKind?
    @State private var limit = 10
    @State private var rowAccess = false
    @State private var mapAccess = false
    @State private var showingCoverage = false

    var body: some View {
        let attributed = Dictionary(grouping: rows) {
            disk.category(for: $0)
        }
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 0) {
                    coverage.padding(.bottom, 12)
                    if map { tiles.frame(height: 225).padding(.bottom, 16) }
                    HStack {
                        Text("Category")
                        Spacer()
                        Text("Occupied").frame(width: compact ? 72 : 96, alignment: .trailing)
                        Text("Selected").frame(width: compact ? 68 : 118, alignment: .trailing)
                    }.font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.bottom, 8)
                    ForEach(disk.ordered, id: \.self) { kind in
                        let matches = attributed.filter { $0.key?.parent == kind }.flatMap(\.value)
                        line(kind, matches).id(kind)
                        if expanded.contains(kind) {
                            detail(kind, matches)
                            ForEach(SpaceKind.allCases.filter { $0 != kind && $0.parent == kind && disk.groups[$0, default: 0] > 0 }, id: \.self) { child in
                                let subset = attributed[child] ?? []
                                line(child, subset).padding(.leading, 25)
                                if expanded.contains(child) { detail(child, subset).padding(.leading, 25) }
                            }
                        }
                        Divider()
                    }
                    Text(disk.overlap > 0 ?
                         "File allocations exceed disk use by " + space(disk.overlap) + ". Shared blocks or changes during the scan prevent exact totals." :
                         "Allocated sizes are estimates. Shared blocks can reduce recovery. Protected folders and skipped items can leave space unclassified.")
                        .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
                }
            }
            .onAppear {
                if let initialKind {
                    expanded.insert(initialKind)
                    reader.scrollTo(initialKind, anchor: .top)
                }
            }
        }
    }

    private func coverageLine(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(.primary)
        }
    }

    private var coverage: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button { showingCoverage.toggle() } label: {
                    Label("Scan coverage", systemImage: showingCoverage ? "chevron.down" : "chevron.right")
                }.buttonStyle(.plain)
                Spacer()
                if disk.groups[.unknown, default: 0] > 0 {
                    UnclassifiedButton(disk: disk, survey: survey)
                }
            }.font(.callout.weight(.medium))
            let optional = survey.optionalFolders
            if !optional.isEmpty {
                Text("Skipped " + optional.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ") + ". macOS may ask for access.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Include personal folders") { survey.setPersonalMeasurement(true) }
                    .help("Include these folders in disk measurements. macOS may ask for permission. Cleanup rules stay the same.")
            }
            if showingCoverage {
                let scan = disk.footprint
                DiskAccessBar(survey: survey)
                if let data = disk.dataVolumeBytes {
                    coverageLine("Data volume", space(data))
                    coverageLine("Files measured", space(disk.fileBytes))
                    coverageLine("Other volumes", space(disk.volumes.reduce(0) { $0 + $1.bytes }))
                    coverageLine("Data snapshots", disk.snapshotCount.map { String($0) } ?? "Unavailable")
                } else {
                    coverageLine("Files measured", space(disk.fileBytes))
                    Text("APFS volume and snapshot details unavailable.")
                }
                if let adjustment = disk.poolAdjustment, adjustment != 0 {
                    coverageLine("APFS pool adjustment", (adjustment < 0 ? "−" : "+") + space(abs(adjustment)))
                        .help("Container usage minus volume allocations. Positive adjustments are included in macOS & System.")
                }
                Divider()
                Text("\(scan.files.formatted()) files measured · \(scan.excludedCount) excluded · \(scan.sensitiveCount.formatted()) sensitive entries skipped · \(scan.mountCount) other mounts")
                if scan.accessDenied > 0 {
                    Text("Access denied in \(scan.accessDenied.formatted()) folders").font(.callout.weight(.medium)).foregroundStyle(.primary)
                    HStack {
                        Text("Location")
                        Spacer()
                        Text("Measured").frame(width: 82, alignment: .trailing)
                        Text("Denied").frame(width: 52, alignment: .trailing)
                    }
                    ForEach(disk.deniedAreas, id: \.self) { area in
                        HStack {
                            Text(area).lineLimit(2).truncationMode(.middle)
                            Spacer()
                            Text(disk.areaBytes[area].map(space) ?? "—").frame(width: 82, alignment: .trailing)
                            Text(String(scan.deniedByArea[area, default: 0])).frame(width: 52, alignment: .trailing)
                        }.monospacedDigit().help(area)
                    }
                    Text("Only readable files contribute to these sizes. macOS withheld the sizes of the denied folders.")
                }
                if scan.failedRecords > 0 {
                    Text("\(scan.failedRecords.formatted()) individual entries returned incomplete metadata.")
                }
                if scan.unreadableCount > scan.accessDenied {
                    Text("\(scan.unreadableCount - scan.accessDenied) other folders changed or couldn’t be read.")
                }
                if !scan.unreadable.isEmpty {
                    DisclosureGroup("Examples of unreadable folders") {
                        ForEach(scan.unreadable.sorted { $0.count < $1.count }.prefix(10), id: \.self) { path in
                            Text(DiskBreakdown.displayPath(path)).lineLimit(1).truncationMode(.middle).help(path)
                        }
                    }
                }
                Text(disk.snapshotCount == 0
                     ? "No Data snapshots were found. Protected files and filesystem metadata can contribute to the gap. This difference cannot predict how much space cleanup will free."
                     : SpaceKind.unknown.explanation)
                if survey.includesPersonal {
                    Button("Stop including personal folders when access is limited") { survey.setPersonalMeasurement(false) }
                }
            }
        }.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .padding(12).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
    }

    private func toggle(_ kind: SpaceKind) {
        query = ""
        limit = 10
        if expanded.contains(kind) { expanded.remove(kind) } else {
            expanded.insert(kind)
        }
    }

    private func eligible(_ path: String, _ kind: SpaceKind) -> Bool {
        guard CleanupFolders.eligible(path, kind: kind) else { return false }
        let location = DiskBreakdown.displayPath(path)
        return !((survey.exclusions ?? []) + survey.avoided).contains {
            let skip = DiskBreakdown.displayPath($0)
            return skip == "/" || location == skip || location.hasPrefix(skip + "/") || skip.hasPrefix(location + "/")
        }
    }

    @ViewBuilder private func categoryMenu(_ kind: SpaceKind) -> some View {
        let paths = Set(disk.locations.filter { $0.key == kind || $0.key.parent == kind }.flatMap { key, locations in
            locations.map(\.path).filter { eligible($0, key) }
        })
        if !paths.isEmpty {
            Button(paths.isSubset(of: folders.paths) ? "Remove from Cleanup (\(paths.count))" : "Add to Cleanup (\(paths.count))") {
                folders.toggle(paths)
            }
        }
    }

    private func line(_ kind: SpaceKind, _ matches: [CleanupRow]) -> some View {
        let bytes = disk.groups[kind, default: 0]
        let amount = matches.filter { $0.action(unchecked: unchecked) == .clean }.reduce(Int64.zero) { $0 + $1.bytes }
        let fraction = Double(bytes) / Double(max(1, kind.parent == kind ? disk.total - disk.free : disk.groups[kind.parent, default: 0]))
        return HStack(spacing: 8) {
            Button { if kind == .unknown { rowAccess = true } else { toggle(kind) } } label: {
                HStack(spacing: compact ? 4 : 11) {
                    Image(systemName: expanded.contains(kind) ? "chevron.down" : "chevron.right").font(.caption.bold())
                        .foregroundStyle(.secondary).frame(width: 10)
                    if !compact { Image(systemName: kind.symbol).foregroundStyle(kind.color).frame(width: 30, height: 30)
                        .background(kind.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 8)) }
                    Text(kind.rawValue).font(.body.weight(.medium)).lineLimit(2)
                        .frame(minWidth: 100, idealWidth: 215, maxWidth: 215, alignment: .leading)
                    if !compact { GeometryReader { proxy in
                        Capsule().fill(.quaternary)
                        Capsule().fill(kind.color).frame(width: min(proxy.size.width, max(2, proxy.size.width * fraction)))
                    }.frame(height: 6) } else { Spacer(minLength: 0) }
                    Text(space(bytes)).monospacedDigit().frame(width: compact ? 72 : 96, alignment: .trailing)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(kind.explanation)
                .contextMenu { categoryMenu(kind) }
                .popover(isPresented: kind == .unknown ? $rowAccess : .constant(false)) {
                    DiskAccessDetails(disk: disk, survey: survey)
                }
            if matches.isEmpty {
                Text("—").foregroundStyle(.tertiary).frame(width: compact ? 68 : 118, alignment: .trailing)
            } else {
                reviewButton(kind, matches) {
                    Text(amount > 0 ? space(amount) : matches.allSatisfy { $0.action(unchecked: unchecked) == .protected } ? "Kept" : "Review")
                        .foregroundStyle(amount > 0 ? Color.mint : Color.secondary).monospacedDigit()
                        .frame(width: compact ? 68 : 118, alignment: .trailing).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Review " + kind.rawValue)
            }
        }.font(compact ? .callout : .body).padding(.vertical, compact ? 7 : 10)
    }

    @ViewBuilder private func detail(_ kind: SpaceKind, _ matches: [CleanupRow]) -> some View {
        let locations = disk.locations[kind] ?? []
        let groups = Dictionary(grouping: matches) { $0.action(unchecked: unchecked) }
        let unlisted = disk.groups[kind, default: 0] - matches.reduce(Int64.zero) { $0 + $1.bytes }
        VStack(alignment: .leading, spacing: 9) {
            Text(kind.explanation).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(CleanupAction.allCases, id: \.self) { action in
                if let subset = groups[action] {
                    reviewButton(kind, subset) {
                        Text(action.rawValue + " · " + space(subset.reduce(Int64.zero) { $0 + $1.bytes }))
                    }.buttonStyle(.link)
                }
            }
            if unlisted > 0 {
                Text(space(unlisted) + " outside the cleanup list").foregroundStyle(.secondary)
            } else if unlisted < 0 {
                Text("Cleanup estimates exceed this measurement. Refresh to check for changes or shared files.")
                    .foregroundStyle(.secondary)
            }
            if kind == .system, let adjustment = disk.poolAdjustment, adjustment > 0 {
                coverageLine("APFS pool adjustment", space(adjustment))
            }
            if kind == .system || kind == .other {
                ForEach(disk.volumes.filter { DiskBreakdown.isSystem($0) == (kind == .system) }, id: \.device) { volume in
                    HStack { Text(volume.name); Spacer(); Text(space(volume.bytes)).monospacedDigit() }
                }
            }
            if locations.count > 10 {
                TextField("Filter locations", text: Binding(get: { filtering == kind ? query : "" }, set: { filtering = kind; query = $0 })).textFieldStyle(.roundedBorder)
            }
            let visible = query.isEmpty || filtering != kind ? locations : locations.filter { $0.path.localizedCaseInsensitiveContains(query) }
            ForEach(visible.prefix(limit), id: \.path) { location in
                let path = location.path
                let added = folders.paths.contains(path)
                let canAdd = added || eligible(path, kind)
                let action = added ? "Remove from Cleanup" : "Add to Cleanup"
                HStack {
                    Button { focusedPath = focusedPath == path ? nil : path } label: {
                        HStack {
                            Image(systemName: "folder").foregroundStyle(kind.color)
                            Text(DiskBreakdown.displayPath(path)).lineLimit(focusedPath == path ? nil : 1).truncationMode(.middle)
                            Spacer()
                            Text(space(location.bytes)).monospacedDigit()
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help(DiskBreakdown.displayPath(path))
                    Button(action, systemImage: added ? "checkmark.circle.fill" : "plus.circle") {
                        folders.toggle([path])
                    }.labelStyle(.iconOnly).buttonStyle(.borderless).disabled(!canAdd)
                     .help(canAdd ? action : "Protected or managed location")
                }
                .padding(4).background(focusedPath == path ? kind.color.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
                .contextMenu {
                    Button(action) { folders.toggle([path]) }.disabled(!canAdd)
                    Divider()
                    Button("Open in Disk Explorer") { explore(path) }
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                }
            }
            if visible.count > limit { Button("Show more locations") { limit += 30 }.buttonStyle(.link) }
            if !matches.isEmpty {
                reviewButton(kind, matches) { Text("Review \(matches.count) items") }.buttonStyle(.link)
            }
        }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
         .padding(.horizontal, 14).padding(.vertical, 11)
         .background(kind.color.opacity(0.06), in: RoundedRectangle(cornerRadius: 9)).padding(.bottom, 10)
    }

    @ViewBuilder private func reviewButton<Label: View>(_ kind: SpaceKind, _ matches: [CleanupRow],
                                                          @ViewBuilder label: () -> Label) -> some View {
        let groups = Dictionary(grouping: matches, by: \.group)
        if groups.count > 1 {
            Menu {
                ForEach(CleanupGroup.allCases.filter { groups[$0] != nil }, id: \.self) { group in
                    let subset = groups[group] ?? []
                    Button(group.title + " (" + String(subset.count) + ")") { review(group.title, subset) }
                }
            } label: { label() }.menuStyle(.borderlessButton).fixedSize()
        } else {
            Button { review(kind.rawValue, matches) } label: { label() }
        }
    }

    private var tiles: some View {
        GeometryReader { proxy in
            let kinds = disk.ordered
            let rects = SquarifiedMap.layout(weights: kinds.map { Double(disk.groups[$0] ?? 0) }, in: CGRect(origin: .zero, size: proxy.size))
            ForEach(rects.indices, id: \.self) { index in
                let rect = rects[index]
                let kind = kinds[index]
                Button {
                    if kind == .unknown { mapAccess = true }
                    else { toggle(kind) }
                } label: {
                    RoundedRectangle(cornerRadius: 8).fill(kind.color.opacity(0.75))
                        .overlay(alignment: .topLeading) {
                            if rect.width > 70 && rect.height > 42 {
                                VStack(alignment: .leading) {
                                    Text(kind.rawValue).font(.callout.bold()).lineLimit(2)
                                    Text(space(disk.groups[kind] ?? 0)).font(.caption)
                                }.padding(7).foregroundStyle(.white)
                            }
                        }.clipped().frame(width: max(0,rect.width-3), height: max(0,rect.height-3))
                }.buttonStyle(.plain)
                    .popover(isPresented: kind == .unknown ? $mapAccess : .constant(false)) {
                        DiskAccessDetails(disk: disk, survey: survey)
                    }
                    .contextMenu { categoryMenu(kind) }
                    .position(x: rect.midX, y: rect.midY).help(kind.rawValue)
            }
        }
    }
}
