import DiskCore
import SwiftUI

/// The embedded explorer has no cleanup plan, mutation actions or staging state.
struct DiskBrowser: View {
    @ObservedObject var survey: DiskSurvey
    @ObservedObject var model: ExplorerModel
    @State private var entries: [DiskFootprint.Entry] = []
    @State private var message: String?
    @State private var loading = true
    @State private var query = ""
    @State private var order = "Size"
    @State private var map = false
    @State private var revision = UUID()
    @State private var selected: DiskFootprint.Entry?
    @State private var chosen: String?
    @State private var separate: DiskFootprint?
    @State private var measuring = false
    @State private var measurementError: String?
    private var footprint: DiskFootprint? { chosen == nil ? survey.result?.footprint : separate }
    private var root: String { DiskBreakdown.root }
    private var folder: String { survey.folder }
    private var parent: String { folder == root || folder == chosen ? root : (folder as NSString).deletingLastPathComponent }
    private var avoid: [String] {
        let skipped = survey.avoided.filter { path in
            guard let chosen else { return true }
            return !FolderExclusions(paths: [path], resolveAliases: false).contains(chosen)
        }
        return (survey.exclusions ?? model.currentExcludedFolders) + skipped
    }
    private var contents: [DiskFootprint.Entry] {
        let filtered = query.isEmpty ? entries : entries.filter { $0.name.localizedCaseInsensitiveContains(query) }
        return filtered.sorted { a,b in
            if order == "Size", size(a) != size(b) { return (size(a) ?? -1) > (size(b) ?? -1) }
            if order == "Modified", a.modified != b.modified { return a.modified > b.modified }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
    private func size(_ item: DiskFootprint.Entry) -> Int64? {
        item.directory ? footprint?.sizes[item.inode] : item.bytes
    }

    var body: some View {
        GeometryReader { bounds in content(compact: bounds.size.width < 620) }
    }

    private func content(compact: Bool) -> some View {
        let items = contents
        return VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("Disk Explorer").font(.largeTitle.bold())
                Spacer()
                Button("Choose folder…", action: choose)
                Button("Refresh", systemImage: "arrow.clockwise") {
                    revision = UUID()
                    model.refreshExcludedFolders()
                    survey.load(model.currentExcludedFolders, force: chosen == nil)
                }.labelStyle(.iconOnly)
            }
            HStack {
                Button("Up", systemImage: "chevron.left") { navigate(parent) }.labelStyle(.iconOnly).disabled(folder == root)
                Button("Startup disk", systemImage: "internaldrive") { navigate(root) }.buttonStyle(.link)
                if folder != root {
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    Text(DiskBreakdown.displayPath(folder)).lineLimit(1).truncationMode(.middle).help(folder)
                }
                Spacer()
                if chosen == nil, let disk = survey.result, disk.groups[.unknown, default: 0] > 0 {
                    UnclassifiedButton(disk: disk, survey: survey)
                }
                Button("Reveal in Finder", systemImage: "folder") { reveal(folder) }.labelStyle(.iconOnly)
            }
            HStack {
                TextField("Filter this folder", text: $query).textFieldStyle(.roundedBorder)
                Picker("Sort", selection: $order) {
                    ForEach(["Size","Name","Modified"], id: \.self) { Text($0) }
                }.frame(width: 148)
                Picker("View", selection: $map) {
                    Image(systemName: "list.bullet").tag(false).accessibilityLabel("List")
                    Image(systemName: "rectangle.split.3x3").tag(true).accessibilityLabel("Map")
                }.labelsHidden().pickerStyle(.segmented).frame(width: 92)
            }
            if let message {
                ContentUnavailableView("Folder unavailable", systemImage: "folder.badge.questionmark", description: Text(message))
            } else if loading {
                ProgressView("Reading folder…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if items.isEmpty {
                ContentUnavailableView(query.isEmpty ? "No visible items" : "No matches", systemImage: "folder")
            } else {
                if map { tiles(items).frame(height: 188) }
                HStack {
                    Text("Name")
                    Spacer()
                    if !compact { Text("Modified").frame(width: 126, alignment: .trailing) }
                    Text("On disk").frame(width: 108, alignment: .trailing)
                }.font(.caption).foregroundStyle(.secondary).padding(.trailing, 36)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items) { entry in
                            HStack {
                                Button { open(entry) } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: entry.directory ? "folder.fill" : "doc.fill")
                                            .foregroundStyle(entry.directory ? Color.blue : .secondary).frame(width: 24)
                                        Text(entry.name).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        if !compact { Text(entry.modified, format: .dateTime.day().month().year()).foregroundStyle(.secondary) }
                                        let partial = footprint?.partial.contains(entry.inode) == true
                                        Text(size(entry).map { partial && $0 == 0 ? "—" : (partial ? "≥ " : "") + space($0) } ?? "—")
                                            .monospacedDigit().frame(width: 108, alignment: .trailing)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                Button("Reveal in Finder", systemImage: "magnifyingglass") { reveal(entry.path) }
                                    .labelStyle(.iconOnly).buttonStyle(.borderless).frame(width: 26)
                            }.padding(.vertical, 11)
                            Divider()
                        }
                    }
                }.id(folder)
            }
            if let selected {
                HStack {
                    Text(selected.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Text(space(selected.bytes)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Show in Finder") { reveal(selected.path) }
                    Button("Close", systemImage: "xmark") { self.selected = nil }.labelStyle(.iconOnly)
                }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            }
            HStack {
                Text(items.count == 1 ? "1 item" : "\(items.count.formatted()) items")
                Spacer()
                if chosen != nil {
                    if measuring { ProgressView().controlSize(.small); Text("Measuring selected folder…") }
                    else { Text(measurementError ?? "Selected folder · ≥ partial size") }
                } else if survey.scanning {
                    ProgressView().controlSize(.small)
                    Text("Measuring folders · \(survey.count.formatted()) files")
                    Button("Stop") { survey.stop() }.buttonStyle(.link)
                } else { Text(survey.error ?? "≥ partial · — unmeasured · Shared files can count in multiple folders") }
            }.font(.callout).foregroundStyle(.secondary)
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            if !folder.hasPrefix(root + "/") && folder != root { navigate(root) }
            refreshPolicy()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshPolicy() }
        .onChange(of: model.excludedFolders) { _, _ in refreshPolicy() }
        .onChange(of: survey.policyID) { _, _ in
            chosen = nil
            selected = nil
            entries = []
            separate = nil
            query = ""
            revision = UUID()
        }
        .task(id: Listing(folder: chosen ?? "", revision: revision, paths: avoid)) {
            separate = nil
            measurementError = nil
            guard let chosen else { return }
            let paths = avoid
            measuring = true
            let worker = Task.detached(priority: .utility) {
                try DiskFootprint.measure(chosen, excluding: paths, classify: { _, parent, _ in parent }, progress: { _ in })
            }
            let result = await withTaskCancellationHandler { await worker.result } onCancel: { worker.cancel() }
            guard !Task.isCancelled, paths == avoid, model.currentExcludedFolders == survey.exclusions else { return }
            switch result {
            case .success(let value): separate = value
            case .failure(let error): measurementError = error.localizedDescription
            }
            measuring = false
        }
        .task(id: Listing(folder: folder, revision: revision, paths: avoid)) { await readFolder() }
    }

    private func refreshPolicy() {
        model.refreshExcludedFolders()
        survey.load(model.currentExcludedFolders)
    }

    private struct Listing: Equatable { let folder: String; let revision: UUID; let paths: [String] }

    private func readFolder() async {
        let target = folder
        let paths = avoid
        loading = true
        message = nil
        entries = []
        let result = await Task.detached(priority: .userInitiated) {
            Result { try DiskFootprint.list(target, excluding: paths) }
        }.value
        guard !Task.isCancelled, folder == target, paths == avoid, model.currentExcludedFolders == survey.exclusions else { return }
        switch result {
        case .success(let values): entries = values
        case .failure(let error): message = error.localizedDescription
        }
        loading = false
    }

    private func tiles(_ items: [DiskFootprint.Entry]) -> some View {
        let visible = Array(items.filter { (size($0) ?? 0) > 0 }.sorted { (size($0) ?? 0) > (size($1) ?? 0) }.prefix(64))
        return GeometryReader { proxy in
            let rects = SquarifiedMap.layout(weights: visible.map { Double(size($0) ?? 0) }, in: CGRect(origin: .zero, size: proxy.size))
            if visible.isEmpty { Text("Waiting for measured sizes").foregroundStyle(.secondary) }
            ForEach(rects.indices, id: \.self) { i in
                let rect = rects[i]
                let item = visible[i]
                Button { open(item) } label: {
                    RoundedRectangle(cornerRadius: 6).fill([Color.blue, .indigo, .teal, .purple][i % 4].opacity(0.7))
                        .overlay {
                            if rect.width > 64 && rect.height > 34 {
                                Text(item.name).lineLimit(1).padding(5).foregroundStyle(.white)
                            }
                        }.frame(width: max(0,rect.width-2), height: max(0,rect.height-2))
                }.buttonStyle(.plain).position(x: rect.midX, y: rect.midY).help(item.name)
            }
        }.accessibilityLabel("Largest 64 measured items")
    }

    private func open(_ item: DiskFootprint.Entry) {
        if item.directory { navigate(item.path) } else { selected = item }
    }

    private func navigate(_ path: String) {
        if path == root { chosen = nil }
        selected = nil
        query = ""
        survey.folder = path
    }

    private func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let path = panel.url?.path else { return }
        if path == "/" || path == root { navigate(root); return }
        guard let physical = realpath(path, nil) else { message = "This folder is unavailable."; return }
        defer { free(physical) }
        let target = String(cString: physical)
        chosen = target
        navigate(target)
    }
}
