import DiskCore
import SwiftUI

/// A category counts only part of a directory. Never treat its bytes as a deletion plan.
struct CleanupFolders {
    private(set) var paths = Set<String>()

    static func eligible(_ raw: String, kind: SpaceKind, home: String = NSHomeDirectory()) -> Bool {
        let path = DiskBreakdown.displayPath(raw)
        guard path.hasPrefix(home + "/") else { return false }
        let parts = path.dropFirst(home.count + 1).split(separator: "/")
        guard let first = parts.first, !parts.contains(".."), !parts.contains("."),
              !parts.contains(where: { [".git", ".trash", ".fleet", "agent workspaces.noindex", ".worktrees", "worktrees",
                  "containers", "group containers", "keychains", ".docker"].contains($0.lowercased()) }),
              !CleanupGuidance.isInstalledRuntime(path: path),
              !parts.contains(where: { isSensitiveComponent(String($0)) }) else { return false }
        if parts.count == 1 && (first.hasPrefix(".") || ["Desktop","Documents","Downloads","Movies","Music","Pictures","Library","Applications","Public"].contains(first)) { return false }
        if first == "Library" && parts.count < 3 { return false }
        if kind == .other && (first.hasPrefix(".") || first == "Library" || parts.count == 1) { return false }
        switch kind {
        case .source, .dependencies, .builds, .caches, .support, .other: return true
        default: return false
        }
    }

    mutating func toggle(_ locations: Set<String>) {
        if locations.isSubset(of: paths) { paths.subtract(locations) }
        else { paths.formUnion(locations) }
    }

    mutating func moved(_ path: String) {
        paths = paths.filter { $0 != path && !$0.hasPrefix(path + "/") }
    }

    static func prepare(_ raw: String, excluding paths: [String]) async throws -> LargeStorageEntry {
        let path = DiskBreakdown.displayPath(raw)
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let parent = url.deletingLastPathComponent()
        guard eligible(path, kind: .source), url.standardizedFileURL.path == path,
              url.resolvingSymlinksInPath().path == path,
              !FolderExclusions(paths: paths).blocksCleanup(url) else {
            throw CleanupPreflightError.excludedFolder(path)
        }
        // Scan just the chosen folder. Give preflight a parent so it can compare
        // the full reviewed subtree again after the user confirms.
        var scan = try await DiskScanner.scan(root: url, excludedFolders: paths)
        guard var node = scan.nodes.first, node.isDirectory, !node.isSymlink,
              scan.skipped == 0, scan.errors.isEmpty, node.isScanIncomplete != true else {
            throw DiskAnalysisError.unsafePath(path: path, reason: "Some contents could not be checked")
        }
        // Moving a primary checkout can strand external linked worktrees.
        // A .git file also marks a linked checkout or submodule.
        for record in scan.nodes {
            let name = record.name.lowercased()
            if (name == "worktrees" && (record.isDirectory || record.isSymlink)) || (name == ".git" && (!record.isDirectory || record.isSymlink)) {
                throw DiskAnalysisError.unsafePath(path: path, reason: "Review linked checkouts in Workspaces")
            }
            if ["agent workspaces.noindex", ".fleet", "task-evidence"].contains(name) {
                throw DiskAnalysisError.unsafePath(path: path, reason: "Review managed workspaces and AI files separately")
            }
            guard record.isDirectory else { continue }
            if ["node-runtime", "node-tools", ".nvm", ".volta"].contains(name) ||
                (name == "node_modules" && record.parent.map { scan.nodes[$0].name.lowercased() == "lib" } == true) ||
                ([".app", ".framework", ".xpc"].contains(where: name.hasSuffix)
                 && !(url.lastPathComponent == "DerivedData" && scan.url(for: record.id).path.dropFirst(path.count).contains("/Build/Products/"))) {
                throw DiskAnalysisError.unsafePath(path: path, reason: "Contains an installed app or runtime")
            }
        }
        node.name = url.lastPathComponent
        try CleanupSafety.validate(url: url, expected: node, root: parent)
        scan.rootPath = parent.path
        scan.nodes[0] = node
        for i in scan.nodes.indices {
            scan.nodes[i].id += 1
            scan.nodes[i].parent = scan.nodes[i].parent.map { $0 + 1 } ?? 0
            scan.nodes[i].children = scan.nodes[i].children.map { $0 + 1 }
        }
        scan.nodes.insert(DiskNode(id: 0, parent: nil, name: parent.lastPathComponent, isDirectory: true, children: [1]), at: 0)
        return LargeStorageEntry(url: url, title: node.name, explanation: "Entire folder", bytes: node.allocatedBytes,
            manualFolder: scan)
    }
}

struct AddedFoldersSheet: View {
    @ObservedObject var smart: SmartCleanup
    @ObservedObject var model: ExplorerModel
    @ObservedObject var survey: DiskSurvey
    let confirm: (LargeStorageEntry) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var checking: String?
    @State private var item: LargeStorageEntry?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Added to Cleanup").font(.title2.bold())
            Text("Review each whole folder before moving it to Trash. Clean now never uses this list.")
                .foregroundStyle(.secondary)
            ScrollView {
                LazyVStack {
                    ForEach(smart.folders.paths.sorted(), id: \.self) { path in
                        HStack {
                            Text(DiskBreakdown.displayPath(path)).lineLimit(2).truncationMode(.middle).help(path)
                            Spacer()
                            if checking == path { ProgressView().controlSize(.small) }
                            Button("Review…") { error = nil; checking = path }
                            Button("Remove from Cleanup", systemImage: "minus.circle") {
                                smart.folders.toggle([path])
                                if smart.folders.paths.isEmpty { dismiss() }
                            }.labelStyle(.iconOnly).help("Remove from Cleanup")
                        }.disabled(checking != nil).padding(.vertical, 5)
                        Divider()
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                Button("Clear list") { smart.folders = CleanupFolders(); dismiss() }.disabled(checking != nil)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(22).frame(width: 600, height: 420)
        .task(id: checking) {
            guard let checking else { return }
            defer { self.checking = nil }
            do {
                let prepared = try await CleanupFolders.prepare(checking, excluding: model.currentExcludedFolders + survey.avoided)
                try Task.checkCancellation()
                item = prepared
            } catch { self.error = error.localizedDescription }
        }
        .alert("Move entire folder to Trash?", isPresented: Binding(get: { item != nil }, set: { if !$0 { item = nil } }), presenting: item) { file in
            Button("Cancel", role: .cancel) {}
            Button("Move to Trash", role: .destructive) { confirm(file); dismiss() }
        } message: { file in
            Text(file.id + "\n\n" + space(file.bytes) + " including all subfolders, source, Git history and local changes. You can restore it until Trash is emptied.")
        }
    }
}
