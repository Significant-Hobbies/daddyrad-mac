import AppKit
import Darwin
import DiskCore
import SaaSMakerUI
import SwiftUI

struct LargeStorageEntry: Identifiable, Sendable {
    let url: URL
    let title: String
    let explanation: String
    let bytes: Int64
    struct ReviewedFile: Sendable {
        let root: URL
        let node: DiskNode
    }

    var ordinaryFile: ReviewedFile?
    var manualFolder: ScanResult?
    var manualTarget: ReviewedFile? {
        guard let scan = manualFolder, scan.nodes.indices.contains(1) else { return nil }
        return ReviewedFile(root: url.deletingLastPathComponent(), node: scan.nodes[1])
    }
    var fleetMedia = false
    var retiredBuild: FleetManagedCheckout.RetiredBuild?
    var releaseFolder: ReviewedFile?
    var vm: LumeVMReview?
    var knownKind: StorageFindingExplanation.Kind = .unknown
    var finding: StorageFindingExplanation {
        let kind: StorageFindingExplanation.Kind = if vm != nil { .vm } else if ordinaryFile != nil { .file } else { knownKind }
        return StorageFindingExplanation(title: title, bytes: bytes, detail: explanation, kind: kind)
    }
    var id: String { url.path }

    struct Inventory: Sendable {
        var entries: [LargeStorageEntry] = []
        var errors: [String] = []
        var skippedProtectedRoots: [String] = []

        mutating func omitCleanedLocations(_ paths: Set<String>) {
            let removed = FolderExclusions(paths: Array(paths), resolveAliases: false)
            entries.removeAll { removed.contains($0.id) }
        }
    }

    static func inventory(home: URL, projectFolders: [String], exclusions: [String],
                          onUpdate: @MainActor @Sendable (Inventory) -> Void = { _ in }) async -> Inventory {
        await withTaskGroup(of: Inventory.self) { group in
            group.addTask { evidence(home: home, exclusions: exclusions) }
            group.addTask {
                let avoid = AutomaticScanPrivacy.promptAvoidancePaths(homeDirectory: home, accessStatus: FullDiskAccessProbe.status(homeDirectory: home))
                let common = ["Downloads", "Movies", "Documents", "Desktop", "Projects", "Developer", "Code", "src", "repos"]
                let roots = common.map { home.appendingPathComponent($0) } + projectFolders.map { URL(fileURLWithPath: $0) }
                var inventory = ordinaryFiles(in: roots, exclusions: exclusions + avoid, volume: home)
                let rootPaths = roots.map { $0.standardizedFileURL.path }
                inventory.skippedProtectedRoots = avoid.filter { path in
                    rootPaths.contains { $0 == path || $0.hasPrefix(path + "/") }
                }.map { URL(fileURLWithPath: $0).lastPathComponent }.sorted()
                return inventory
            }
            group.addTask {
                do { return Inventory(entries: try await discover(home: home, exclusions: exclusions, uvOnly: false)) }
                catch { return Inventory(errors: ["Large files: " + error.localizedDescription]) }
            }
            group.addTask {
                do { return Inventory(entries: try await discover(home: home, exclusions: exclusions, uvOnly: true)) }
                catch { return Inventory(errors: ["Large files: " + error.localizedDescription]) }
            }
            if home.resolvingSymlinksInPath().path == FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path {
                group.addTask {
                    let scratch = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
                    return Inventory(entries: previousReleaseBuilds(in: scratch, onVolume: home, exclusions: exclusions))
                }
            }
            group.addTask {
                do {
                    let machines = try LumeVMReview.discover(home: home, exclusions: exclusions)
                    return Inventory(entries: machines.map { vm in
                        Self(url: vm.url, title: vm.name + " · stopped virtual machine",
                             explanation: "Deleting this virtual machine permanently removes its guest files and installed tools.",
                             bytes: vm.bytes, vm: vm)
                    })
                } catch { return Inventory(errors: ["Virtual machines: " + error.localizedDescription]) }
            }
            var result = Inventory()
            for await part in group {
                result.entries += part.entries
                result.errors += part.errors
                result.skippedProtectedRoots += part.skippedProtectedRoots
                let catalog = result.entries.filter { $0.ordinaryFile == nil && !$0.fleetMedia }
                let covered = FolderExclusions(paths: catalog.map(\.id), resolveAliases: false)
                result.entries.removeAll { $0.ordinaryFile != nil && covered.blocksCleanup($0.url) }
                result.entries.sort {
                    if $0.bytes == $1.bytes { return $0.id < $1.id }
                    return $0.bytes > $1.bytes
                }
                if !Task.isCancelled { await onUpdate(result) }
            }
            return result
        }
    }

    static func ordinaryFiles(in roots: [URL], exclusions: [String], volume: URL,
                              minimumBytes: Int64 = 100_000_000, limitPerRoot: Int = 100_000) -> Inventory {
        var disk = stat()
        guard lstat(volume.path, &disk) == 0 else { return Inventory() }
        let policy = FolderExclusions(paths: exclusions + [volume.appendingPathComponent("Library").path])
        let stopFolders: Set<String> = ["node_modules", "DerivedData", "Pods"]
        let fm = FileManager.default
        var walked = Set<String>()
        var found: [String: Self] = [:]
        var capped = false
        for root in roots {
            let path = root.standardizedFileURL.path
            guard !Task.isCancelled, path.hasPrefix(volume.standardizedFileURL.path + "/"),
                  !path.dropFirst(volume.standardizedFileURL.path.count).split(separator: "/").contains(where: { $0.hasPrefix(".") }),
                  !policy.contains(path), !isSensitivePath(root), walked.insert(path).inserted,
                  path == root.resolvingSymlinksInPath().path else { continue }
            var rootInfo = stat()
            guard lstat(path, &rootInfo) == 0, rootInfo.st_mode & S_IFMT == S_IFDIR,
                  rootInfo.st_dev == disk.st_dev,
                  let walker = fm.enumerator(at: root, includingPropertiesForKeys: [],
                      options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true }) else { continue }
            for (index, element) in walker.enumerated() {
                if Task.isCancelled { return Inventory() }
                if index >= limitPerRoot { capped = true; break }
                guard let url = element as? URL else { continue }
                var info = stat()
                guard !isSensitiveComponent(url.lastPathComponent), !policy.contains(url.standardizedFileURL.path), lstat(url.path, &info) == 0, info.st_dev == disk.st_dev else {
                    walker.skipDescendants(); continue
                }
                if info.st_mode & S_IFMT == S_IFDIR {
                    if stopFolders.contains(url.lastPathComponent) { walker.skipDescendants() }
                    continue
                }
                guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1 else { continue }
                let bytes = Int64(info.st_blocks) * 512
                guard bytes >= minimumBytes else { continue }
                let stamp = info.st_mtimespec
                let modified = Date(timeIntervalSince1970: Double(stamp.tv_sec) + Double(stamp.tv_nsec) / 1_000_000_000)
                let node = DiskNode(id: 1, parent: 0, name: url.lastPathComponent, isDirectory: false,
                                    logicalBytes: Int64(info.st_size), allocatedBytes: bytes, modified: modified,
                                    device: UInt64(UInt32(bitPattern: info.st_dev)), inode: info.st_ino)
                found[url.path] = Self(url: url, title: url.lastPathComponent,
                    explanation: "Personal or project file. You can restore it from Trash until you empty it.", bytes: bytes,
                    ordinaryFile: ReviewedFile(root: root, node: node))
                if found.count > 200, let smallest = found.values.min(by: { $0.bytes < $1.bytes }) { found.removeValue(forKey: smallest.id) }
            }
        }
        return Inventory(entries: found.values.sorted { $0.bytes > $1.bytes },
                         errors: capped ? ["The large-file search stopped after \(limitPerRoot.formatted()) entries in a folder. Scan that folder for full coverage."] : [])
    }

    static func discover(home: URL, exclusions: [String], uvOnly: Bool? = nil) async throws -> [Self] {
        let catalog: [(String, String, String, StorageFindingExplanation.Kind)] = [
            (".fleet/reviews", "Fleet review history", "Protected review records. These are not generated build caches.", .history),
            (".fleet/recovery", "Fleet recovery copies", "Protected rollback copies from earlier cleanup and repository work.", .backup),
            ("Library/Application Support/Pace/Models", "Pace local models", "Model files used by Pace. Manage these in Pace.", .model),
            ("Library/Application Support/com.codevetter.desktop/codevetter.db", "CodeVetter database", "Contains analysis snapshots and review history. Removing the database would erase both.", .history),
            ("Library/Application Support/Cursor/snapshots", "Cursor snapshots", "Stores previous versions of work. Removing snapshots can cost you the ability to restore an edit.", .history),
            ("Library/Application Support/Pace/LocalAppBackups.noindex", "Pace rollback copies", "Older app builds kept for rollback. Inspect individual versions before removing any.", .backup),
            ("Library/Application Support/Fleet/Storage Cleanup Recovery", "Cleanup recovery backups", "Verified copies made before past cleanup. Removing one gives up that recovery point.", .backup),
            ("Library/Application Support/Google/Chrome/OptGuideOnDeviceModel", "Chrome offline AI model", "Downloaded model weights for on-device AI. Chrome may need to download them again.", .model),
            (".cache/uv", "Python package cache", "This is measured disk allocation. Pruning can remove unused entries, but the space it would reclaim has not been measured.", .uv),
            ("Library/Caches/uv", "Python package cache", "This is measured disk allocation. Pruning can remove unused entries, but the space it would reclaim has not been measured.", .uv)
        ]
        let policy = FolderExclusions(paths: exclusions)
        var entries: [Self] = []
        for (relative, title, detail, kind) in catalog {
            if let uvOnly, uvOnly != (kind == .uv) { continue }
            try Task.checkCancellation()
            let url = home.appendingPathComponent(relative).standardizedFileURL
            var st = stat()
            guard url.path == url.resolvingSymlinksInPath().path, !policy.blocksCleanup(url),
                  lstat(url.path, &st) == 0, st.st_uid == getuid() else { continue }
            let bytes: Int64
            if st.st_mode & S_IFMT == S_IFREG { bytes = Int64(st.st_blocks) * 512 }
            else if st.st_mode & S_IFMT == S_IFDIR {
                guard let size = try? PackageToolCommand.run(executable: URL(fileURLWithPath: "/usr/bin/du"),
                    arguments: ["-skx", url.path], directory: home, timeout: kind == .uv ? 180 : 60), size.status == 0,
                      let first = size.output.split(whereSeparator: { $0.isWhitespace }).first,
                      let kib = Int64(first), kib > 0, kib <= Int64.max / 1024 else { continue }
                bytes = kib * 1024
            } else { continue }
            if bytes >= 100_000_000 {
                let blocked = kind == .uv ? SpaceTargetCache.lockReason(tool: .uv, directory: url) : nil
                entries.append(Self(url: url, title: title, explanation: blocked ?? detail, bytes: bytes, knownKind: kind))
            }
        }
        return entries.sorted { $0.bytes > $1.bytes }
    }

    /// Release scripts keep timestamped copies of the prior build alongside the current one.
    /// Measure recognized copies together and hand inspection to the existing Disk Explorer.
    static func previousReleaseBuilds(in root: URL, onVolume volume: URL, exclusions: [String],
                                      minimumBytes: Int64 = 1_000_000_000) -> [Self] {
        let fm = FileManager.default
        var volumeInfo = stat()
        guard lstat(volume.path, &volumeInfo) == 0 else { return [] }
        let policy = FolderExclusions(paths: exclusions)

        // Foundation can spell the same physical directory as /tmp or /private/tmp.
        func physicalPath(_ url: URL) -> String? {
            guard let path = realpath(url.path, nil) else { return nil }
            defer { free(path) }
            return String(cString: path)
        }

        func physical(_ url: URL, type: mode_t) -> Bool {
            var info = stat()
            return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == type &&
                info.st_dev == volumeInfo.st_dev && info.st_uid == getuid() &&
                physicalPath(url) == url.path && !policy.contains(url.path)
        }

        func folders(_ root: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
                .filter { physical($0, type: S_IFDIR) }
        }

        guard let rootPath = physicalPath(root), !policy.contains(root.path), !policy.contains(rootPath) else { return [] }
        let scratch = URL(fileURLWithPath: rootPath, isDirectory: true)
        var findings: [Self] = []
        for project in folders(scratch) {
            if Task.isCancelled { return [] }
            let build = project.appendingPathComponent("build", isDirectory: true)
            guard physical(build, type: S_IFDIR) else { continue }
            let backups = folders(build).filter { folder in
                guard folder.lastPathComponent.wholeMatch(of: /release-mac\.previous-[0-9]{8}T[0-9]{6}Z/) != nil,
                      !policy.blocksCleanup(folder) else { return false }
                let derivedData = folder.appendingPathComponent("dd/info.plist")
                return physical(derivedData, type: S_IFREG) || folders(folder).contains {
                    $0.pathExtension == "xcarchive" && physical($0.appendingPathComponent("Info.plist"), type: S_IFREG)
                }
            }
            guard !backups.isEmpty,
                  let size = try? PackageToolCommand.run(executable: URL(fileURLWithPath: "/usr/bin/du"),
                    arguments: ["-skx"] + backups.map(\.path), directory: scratch, timeout: 15,
                    requireCompleteOutput: true), size.status == 0 else { continue }
            let lines = size.output.split(separator: "\n")
            let sizes = lines.compactMap { $0.split(separator: "\t", maxSplits: 1).first.flatMap { Int64($0) } }
            guard sizes.count == lines.count, lines.count == backups.count else { continue }
            var total: Int64 = 0
            for size in sizes {
                guard size >= 0, size <= (Int64.max - total) / 1024 else { total = 0; break }
                total += size * 1024
            }
            guard total >= minimumBytes else { continue }
            for (backup, kib) in zip(backups, sizes) {
                var info = stat()
                guard kib > 0, physical(backup, type: S_IFDIR), lstat(backup.path, &info) == 0 else { continue }
                let stamp = info.st_mtimespec
                let node = DiskNode(id: 1, parent: 0, name: backup.lastPathComponent, isDirectory: true,
                    modified: Date(timeIntervalSince1970: Double(stamp.tv_sec) + Double(stamp.tv_nsec) / 1_000_000_000),
                    device: UInt64(UInt32(bitPattern: info.st_dev)), inode: info.st_ino)
                findings.append(Self(url: backup, title: project.lastPathComponent + " · " + backup.lastPathComponent,
                    explanation: "Previous release backup. Keep it if you need to roll back.",
                    bytes: kib * 1024, releaseFolder: ReviewedFile(root: build, node: node), knownKind: .releaseBuild))
            }
        }
        return findings
    }
}

struct LargeStorageReviewSheet: View {
    enum Presentation: Identifiable {
        case discovery(URL)
        case virtualMachine(LargeStorageEntry)

        var id: String {
            switch self {
            case .discovery: "discovery"
            case .virtualMachine(let entry): entry.id
            }
        }
    }

    @EnvironmentObject private var model: ExplorerModel
    @Environment(\.dismiss) private var dismiss
    let presentation: Presentation
    let onScan: (URL) -> Void
    @State private var suggestions: [LargeStorageEntry] = []
    @State private var pending: LargeStorageEntry?
    @State private var explanation: StorageFindingExplanation?
    @State private var uvReview: LargeStorageEntry?
    @State private var asking = false
    @State private var removing = false
    @State private var removedFocusedVM = false
    @State private var notice: String?
    @State private var codexTask: Task<Void, Never>?

    private var focusedVM: LargeStorageEntry? {
        if case .virtualMachine(let entry) = presentation { return entry }
        return nil
    }

    private var entries: [LargeStorageEntry] {
        let measured = model.culpritInventory?.entries ?? []
        let measuredPaths = Set(measured.map(\.id))
        let exclusions = FolderExclusions(paths: model.excludedFolders, resolveAliases: false)
        return (measured + suggestions.filter { !measuredPaths.contains($0.id) && !exclusions.blocksCleanup($0.url) }).sorted {
            $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(focusedVM == nil ? "Large items" : "Review virtual machine").font(.title2.weight(.semibold))
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(removing)
            }
            if let notice { Text(notice).textSelection(.enabled) }
            if let focusedVM {
                if !removedFocusedVM { findingRow(focusedVM).disabled(removing) }
                if removing { ProgressView("Deleting the reviewed virtual machine…").controlSize(.small) }
            } else {
                discoveryResults
            }
        }
        .padding(24)
        .frame(minWidth: 500, idealWidth: 620, minHeight: focusedVM == nil ? 360 : nil,
               idealHeight: focusedVM == nil ? 530 : nil)
        .background(AppColors.canvas)
        .buttonStyle(SMMacButtonStyle(.secondary))
        .interactiveDismissDisabled(removing)
        .task { if case .discovery = presentation { askCodex() } }
        .onDisappear { codexTask?.cancel() }
        .sheet(item: $explanation) { StorageFindingExplanationSheet(finding: $0) }
        .sheet(item: $uvReview) { entry in UVCacheReviewSheet(entry: entry).environmentObject(model) }
        .alert("Delete stopped virtual machine?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { entry in
            Button("Cancel", role: .cancel) {}
            Button("Delete " + (entry.vm?.name ?? "VM"), role: .destructive) { remove(entry) }
        } message: { entry in
            Text("This permanently deletes " + (entry.vm?.name ?? entry.title) + ", including its guest files and installed tools.")
        }
    }

    @ViewBuilder private var discoveryResults: some View {
        Text("Sizes show disk allocation. Shared files can reduce how much space you get back.")
            .font(.callout).foregroundStyle(Tints.secondaryText)
        if let errors = model.culpritInventory?.errors, !errors.isEmpty {
            Text(errors.joined(separator: "\n")).foregroundStyle(Tints.yellow)
        }
        if model.measuringCulpritInventory { ProgressView("Measuring large items…") }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(entries) { entry in
                    findingRow(entry)
                    Divider()
                }
            }
        }.disabled(removing)
        if !model.measuringCulpritInventory && entries.isEmpty { Text("No large items found in the checked locations.") }
        HStack {
            Button("Look for more with Codex") { askCodex() }.disabled(asking || removing)
            if asking { ProgressView().controlSize(.small) }
        }
        Text("Uses your signed-in Codex CLI to suggest cache locations. File names, contents and scan results stay on this Mac.")
            .font(.caption).foregroundStyle(Tints.secondaryText)
    }

    private func findingRow(_ entry: LargeStorageEntry) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.title).font(.headline)
                Spacer(minLength: 8)
                Text(DiskFormat.bytes(entry.bytes)).monospacedDigit().fixedSize()
            }
            Text(entry.explanation).font(.callout).foregroundStyle(Tints.secondaryText)
            Text(StorageLabels.location(entry.url.path)).font(.caption).lineLimit(1).truncationMode(.middle).help(entry.url.path)
            HStack {
                if entry.vm != nil {
                    Button("Delete VM…", role: .destructive) { pending = entry }
                        .disabled(!model.canEditCleanupReview)
                } else if entry.knownKind == .uv {
                    Button("Review uv cache…") { uvReview = entry }
                        .disabled(!model.canEditCleanupReview)
                } else if entry.url.hasDirectoryPath || (try? entry.url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                    Button("Inspect files") { onScan(entry.url); dismiss() }
                }
                Button("Explain with Codex") { explanation = entry.finding }
                    .accessibilityLabel("Explain " + entry.title + " with Codex")
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
            }
        }
    }

    private func merge(_ additions: [LargeStorageEntry]) {
        var seen = Set(entries.map(\.id))
        suggestions.append(contentsOf: additions.filter { seen.insert($0.id).inserted })
    }

    private func askCodex() {
        guard case .discovery(let home) = presentation, !asking else { return }
        asking = true
        notice = nil
        let exclusions = model.excludedFolders
        codexTask = Task {
            defer { asking = false }
            do {
                let suggestions = try await CodexStorageDiscovery.discover(home: home, exclusions: exclusions)
                try Task.checkCancellation()
                let prior = entries.count
                merge(suggestions.map { LargeStorageEntry(url: $0.url, title: $0.title, explanation: $0.explanation, bytes: $0.bytes) })
                notice = entries.count == prior ? "Codex found no additional measured cache locations." : "Added \(entries.count - prior) measured cache locations from Codex."
            } catch is CancellationError {} catch { notice = error.localizedDescription }
        }
    }

    private func remove(_ entry: LargeStorageEntry) {
        model.refreshExcludedFolders()
        guard let vm = entry.vm, !removing, model.canEditCleanupReview else { return }
        let resumeDiscovery = model.measuringCulprits
        model.freezeCleanupReview()
        model.busy = true
        model.progress = "Deleting the reviewed virtual machine…"
        removing = true
        let exclusions = model.currentExcludedFolders
        let currentExclusions = model.exclusionReader()
        Task {
            var deleted = false
            var capacityAfterRemoval: StartupCapacity?
            defer {
                model.finishCulpritModification(resumeDiscovery: resumeDiscovery, changedPath: deleted ? entry.id : nil,
                                                capacity: capacityAfterRemoval)
                removing = false
            }
            do {
                let (before, after) = try await Task.detached(priority: .userInitiated) {
                    let before = StartupCapacity.measure()
                    try vm.remove(exclusions: exclusions, currentExclusions: currentExclusions)
                    let after = StartupCapacity.measure()
                    return (before, after)
                }.value
                let gain = before.flatMap { b in after.flatMap { a in b.total == a.total ? a.available - b.available : nil } }
                suggestions.removeAll { $0.id == entry.id }
                if focusedVM?.id == entry.id { removedFocusedVM = true }
                notice = "Deleted " + vm.name + "." + (gain.map { " Free space " + ($0 >= 0 ? "increased" : "decreased") + " by " + DiskFormat.bytes(abs($0)) + "." } ?? "")
                deleted = true
                capacityAfterRemoval = after
                model.dashboard.refresh()
            } catch { notice = error.localizedDescription }
        }
    }
}
