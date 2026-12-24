import DiskCore
import Foundation
import Combine
import OSLog

enum SpaceKind: String, CaseIterable, Sendable {
    case system = "macOS & System"
    case apps = "Applications"
    case caches = "Caches & temporary files"
    case tools = "Developer tools & environments"
    case projects = "Projects"
    case personal = "Personal files"
    case support = "App data & containers"
    case trash = "Trash"
    case other = "Other files"
    case unknown = "Unclassified space"
    case dependencies = "Node modules"
    case workspaces = "Workspaces"
    case builds = "Project caches & builds"
    case history = "Git history"
    case source = "Source & project files"
    case ai = "AI files"

    var parent: Self {
        switch self {
        case .dependencies, .workspaces, .builds, .history, .source: .projects
        case .ai: .tools
        default: self
        }
    }

    var explanation: String {
        switch self {
        case .system: "macOS, recovery, virtual memory, other system volumes and any positive APFS pool adjustment."
        case .apps: "Installed application bundles. App support files live outside these bundles."
        case .caches: "Downloads, temporary data and shared caches. Only verified idle items are selected."
        case .tools: "Developer tools, SDKs, simulators and agent data. Some contain working environments."
        case .projects: "Code, workspaces, installed libraries and generated output. Expand to see where the space goes."
        case .personal: "Documents, media and downloads. Keep unless you recognize the files."
        case .support: "Local app databases, browser profiles and sandboxed app files. These can contain your work."
        case .trash: "Deleted files still stored on this Mac. Review them in Finder."
        case .other: "Measured files outside the recognized groups. Expand to see their locations."
        case .unknown: "The gap between disk usage and measured allocations. Unreadable folders, APFS metadata and snapshots can contribute. This is not a deletion estimate."
        case .dependencies: "JavaScript libraries installed for projects. Check for local edits before reinstalling."
        case .workspaces: "Working copies, including Git worktrees. Review changes before removing a checkout."
        case .builds: "Compiled output and project-local caches. Removing them can slow the next build."
        case .history: "Repository history and local Git metadata. May include unpushed commits."
        case .source: "Project source, assets and configuration outside recognized dependency and build folders."
        case .ai: "Agent screenshots, recordings and task files. Check the associated work before removal."
        }
    }
}

struct DiskBreakdown: Sendable {
    typealias Bucket = DiskFootprint.Bucket
    static let root = "/System/Volumes/Data"
    let footprint: DiskFootprint
    let owners: [String: SpaceKind]
    let volumes: [StartupAPFSAccounting.Volume]
    let total: Int64
    let free: Int64
    let groups: [SpaceKind: Int64]
    let locations: [SpaceKind: [(path: String, bytes: Int64)]]
    let overlap: Int64
    let fileBytes: Int64
    let poolAdjustment: Int64?
    let snapshotCount: Int?
    var areaBytes: [String: Int64] { footprint.areaBytes }
    var dataVolumeBytes: Int64? {
        guard let poolAdjustment else { return nil }
        return total - free - volumes.reduce(Int64.zero) { $0 + $1.bytes } - poolAdjustment
    }
    var deniedAreas: [String] {
        footprint.deniedByArea.keys.sorted {
            let a = footprint.deniedByArea[$0, default: 0], b = footprint.deniedByArea[$1, default: 0]
            return a == b ? $0 < $1 : a > b
        }
    }
    let measured = Date()

    init(_ scan: DiskFootprint, capacity: StartupCapacity, volumes: [StartupAPFSAccounting.Volume] = [], poolAdjustment: Int64? = nil, snapshotCount: Int? = nil) {
        footprint = scan
        self.poolAdjustment = poolAdjustment
        self.snapshotCount = snapshotCount
        fileBytes = scan.buckets.values.reduce(0,+)
        owners = Dictionary(scan.buckets.keys.map { ($0.path, SpaceKind(rawValue: $0.kind) ?? .other) }, uniquingKeysWith: { a, _ in a })
        total = capacity.total
        free = capacity.available
        self.volumes = volumes
        var locations: [SpaceKind: [(path: String, bytes: Int64)]] = [:]
        var totals: [SpaceKind: Int64] = [:]
        for (bucket, bytes) in scan.buckets where bytes > 0 {
            let kind = SpaceKind(rawValue: bucket.kind) ?? .other
            totals[kind, default: 0] += bytes
            if kind.parent != kind { totals[kind.parent, default: 0] += bytes }
            locations[kind, default: []].append((bucket.path, bytes))
        }
        if let poolAdjustment, poolAdjustment > 0 {
            totals[.system, default: 0] += poolAdjustment
        }
        for volume in volumes {
            let system = Self.isSystem(volume)
            totals[system ? .system : .other, default: 0] += volume.bytes
        }
        let accounted = totals.filter { $0.key.parent == $0.key }.values.reduce(0, +)
        totals[.unknown] = max(0, capacity.used - accounted)
        overlap = max(0, accounted - capacity.used)
        groups = totals
        self.locations = locations.mapValues { $0.sorted { $0.bytes > $1.bytes } }
    }

    static func isSystem(_ volume: StartupAPFSAccounting.Volume) -> Bool {
        volume.roles.contains { ["System", "Preboot", "Recovery", "VM", "Update", "xART", "Hardware", "iSCPreboot"].contains($0) }
    }

    static func displayPath(_ path: String) -> String {
        path == root ? "/" : path.hasPrefix(root + "/") ? String(path.dropFirst(root.count)) : path
    }

    // A directory owns only bytes not assigned to a more specific descendant.
    static func classify(_ raw: String, _ inherited: Bucket, _ repo: DiskFootprint.RepositoryMarker) -> Bucket {
        let kind = SpaceKind(rawValue: inherited.kind) ?? .other
        switch kind {
        case .apps, .dependencies, .builds, .history, .ai, .trash: return inherited
        default: break
        }
        let path = displayPath(raw)
        func group(_ k: SpaceKind) -> Bucket { Bucket(k.rawValue, raw) }
        let name = String(path[path.index(after: path.lastIndex(of: "/")!)...])
        if path == "/" { return group(.other) }
        if name == ".Trash" && path.hasPrefix("/Users/") && path.split(separator: "/").count == 3 { return group(.trash) }
        if path == "/Applications" || path.hasSuffix("/Applications") && path.hasPrefix("/Users/") && path.split(separator: "/").count == 3 { return group(.apps) }
        if path.hasSuffix("/.fleet/task-evidence") || path.hasSuffix("/Agent Workspaces.noindex/evidence") { return group(.ai) }
        if repo == .linked { return group(.workspaces) }
        if repo == .repository { return group(kind == .workspaces ? .workspaces : .source) }
        if name == "node_modules" { return group(.dependencies) }
        if name == ".git" && kind.parent == .projects { return group(.history) }
        if [".next", ".metro-cache", ".build", ".turbo", "DerivedData"].contains(name) ||
            (kind.parent == .projects && ["build", "dist", ".cache", "target"].contains(name)) { return group(.builds) }
        if name == "worktrees" || name == ".worktrees" || path.hasSuffix("/Agent Workspaces.noindex/retired") { return group(.workspaces) }
        if kind == .workspaces { return inherited }
        if kind == .source { return inherited }
        if path.hasSuffix("/Library/Caches") || name == ".cache" || name == ".npm" ||
            path == "/private/tmp" || path == "/private/var/folders" || path == "/private/var/tmp" { return group(.caches) }
        if kind == .caches { return inherited }
        if path.hasSuffix("/Library/Developer") || path == "/opt/homebrew" || path == "/usr/local" ||
            [".codex", ".claude", ".fleet", ".cargo", ".rustup", ".gradle", ".nvm", ".lume", "Agent Workspaces.noindex"].contains(name) { return group(.tools) }
        if kind == .tools { return inherited }
        if path.hasSuffix("/Library/Application Support") || path.hasSuffix("/Library/Containers") ||
           path.hasSuffix("/Library/Group Containers") { return group(.support) }
        if kind == .support {
            return inherited.path.hasSuffix("/Library/Application Support") ||
                inherited.path.hasSuffix("/Library/Containers") ||
                inherited.path.hasSuffix("/Library/Group Containers") ? group(.support) : inherited
        }
        if ["Projects", "Code", "repos", "src", "Developer"].contains(name) && path.hasPrefix("/Users/") { return group(.source) }
        if kind == .personal { return inherited }
        if ["Desktop", "Documents", "Downloads", "Music", "Pictures", "Movies"].contains(name) && path.hasPrefix("/Users/") { return group(.personal) }
        if path == "/System" || path == "/private/var/vm" { return group(.system) }
        if kind == .system { return inherited }
        if path.split(separator: "/", maxSplits: 5).count <= 4 { return group(.other) }
        return inherited
    }

    func category(for row: CleanupRow) -> SpaceKind? {
        switch row.group {
        case .fleet: row.file?.retiredBuild == nil ? .workspaces : .builds
        case .evidence: .ai
        default: kind(of: row.id)
        }
    }

    func kind(of path: String) -> SpaceKind? {
        var current = path.hasPrefix(Self.root + "/") ? path : Self.root + path
        while current.count > Self.root.count {
            if let kind = owners[current] { return kind }
            current = (current as NSString).deletingLastPathComponent
        }
        return nil
    }
}

@MainActor final class DiskSurvey: ObservableObject {
    @Published var result: DiskBreakdown?
    @Published var scanning = false
    @Published private(set) var interrupted = false
    @Published var count = 0
    @Published var error: String?
    @Published var folder = DiskBreakdown.root
    @Published var avoided = [String]()
    @Published private(set) var exclusions: [String]?
    private let currentPaths: () -> [String]
    @Published private(set) var policyID = UUID()
    @Published private(set) var access: FullDiskAccessStatus?

    var optionalFolders: [String] {
        let paths = exclusions ?? []
        let policy = FolderExclusions(paths: paths)
        return avoided.filter { folder in
            !policy.contains(folder) && !paths.contains { folder == $0 || folder.hasPrefix($0 + "/") }
        }
    }
    @Published private(set) var includesPersonal = UserDefaults.standard.bool(forKey: "measurePersonalFolders")

    func rescan() {
        load(currentPaths(), force: true)
    }

    func setPersonalMeasurement(_ enabled: Bool) {
        includesPersonal = enabled
        UserDefaults.standard.set(enabled, forKey: "measurePersonalFolders")
        load(currentPaths(), force: true)
    }

    init(currentPaths: @escaping () -> [String]) {
        self.currentPaths = currentPaths
    }

    private var worker: Task<Void, Never>?
    private var run = UUID()

    func invalidateIfNeeded(_ paths: [String]) {
        let status = FullDiskAccessProbe.status()
        let avoid = includesPersonal ? [] : AutomaticScanPrivacy.promptAvoidancePaths(accessStatus: status)
        guard paths != exclusions || avoid != avoided || status != access else { return }
        access = status
        policyID = UUID()
        stop()
        result = nil
        error = nil
        count = 0
        if exclusions != nil { folder = DiskBreakdown.root }
        exclusions = paths
        avoided = avoid
    }

    func load(_ paths: [String], force: Bool = false) {
        invalidateIfNeeded(paths)
        if !force && (scanning || (result?.measured.timeIntervalSinceNow ?? -1000) > -900) { return }
        stop()
        interrupted = false
        scanning = true
        count = 0
        error = nil
        let id = run
        let avoid = avoided
        worker = Task.detached(priority: .utility) { [weak self] in
            do {
                let scan = try DiskFootprint.measure(DiskBreakdown.root, excluding: paths + avoid,
                                                     classify: DiskBreakdown.classify) { [weak self] n in
                    Task { @MainActor in if self?.run == id { self?.count = n } }
                }
                try Task.checkCancellation()
                guard let volume = SystemInventory.startupVolume() else { throw CocoaError(.fileReadUnknown) }
                let pool = StartupAPFSAccounting.collect(startup: volume)
                guard let disk = StartupCapacity(volumes: [volume], accounting: pool) else { throw CocoaError(.fileReadUnknown) }
                let measured = DiskBreakdown(scan, capacity: disk, volumes: pool?.otherVolumes ?? [], poolAdjustment: pool?.poolAdjustment, snapshotCount: pool?.dataSnapshotCount())
                await self?.finish(id, measured, nil)
            } catch { await self?.finish(id, nil, error.localizedDescription) }
        }
    }

    func stop() {
        if scanning { interrupted = true }
        run = UUID()
        worker?.cancel()
        scanning = false
    }

    private func finish(_ id: UUID, _ value: DiskBreakdown?, _ failure: String?) {
        guard id == run else { return }
        invalidateIfNeeded(currentPaths())
        guard id == run else { return }
        if let value {
            // Aggregate diagnostics only. Never log paths, app names or file details.
            let gap = value.groups[.unknown, default: 0] / 1_000_000
            let denied = value.footprint.accessDenied
            Logger(subsystem: "StorageDaddy", category: "DiskCoverage")
                .debug("Survey complete · gap MB \(gap) · access denied \(denied) · incomplete entries \(value.footprint.failedRecords)")
        }
        result = value
        error = failure
        scanning = false
    }
}
