import AppKit
import BrowserCore
import CryptoKit
import NetworkExtension
import SystemExtensions
import SwiftUI

struct BlockingFilterState: Sendable {
    let enabled: Bool
    let payload: Data?
    var legacyPayload: Data? = nil
    var currentRulesPresent = false
    var legacyRulesPresent = false
    var nativeConfigurationData: Data? = nil

    func matchesSnapshot(_ other: Self) -> Bool {
        enabled == other.enabled && payload == other.payload && legacyPayload == other.legacyPayload
            && currentRulesPresent == other.currentRulesPresent && legacyRulesPresent == other.legacyRulesPresent
    }

    nonisolated func decodedRules(catalog: BlockingListCatalog) throws -> BlockingConfiguration? {
        if currentRulesPresent || payload != nil {
            guard let payload else { throw CocoaError(.fileReadCorruptFile) }
            return try BlockingConfiguration.decodeProvider(payload, catalog: catalog)
        }
        if legacyRulesPresent || legacyPayload != nil {
            guard let legacyPayload else { throw CocoaError(.fileReadCorruptFile) }
            guard legacyPayload.count <= 512 * 1024 else { throw BlockingTransportError.configurationTooLarge }
            return try BlockingConfiguration.decode(legacyPayload)
        }
        return nil
    }

    nonisolated func maintenanceRules(catalog: BlockingListCatalog) throws -> (BlockingConfiguration?, String, Bool) {
        // Size failures remain unavailable, rather than being mistaken for unknown/corrupt rules.
        if currentRulesPresent || payload != nil {
            if let payload { try BlockingConfiguration.validateProviderSize(payload) }
        } else if let legacyPayload, legacyPayload.count > 512 * 1024 {
            throw BlockingTransportError.configurationTooLarge
        }
        do { return (try decodedRules(catalog: catalog), "", false) }
        catch {
            if currentRulesPresent || payload != nil {
                guard let payload else { throw error }
                try BlockingConfiguration.requireRecoveryValidation(payload)
            } else if legacyRulesPresent || legacyPayload != nil { throw error }
            // Current rules always take precedence, including malformed rules. Never read v1 here.
            if let payload, let additions = try? BlockingConfiguration.recoverProviderAdditions(payload) {
                if additions.incomplete {
                    return (additions.configuration, "Native filter rules required recovery. A raw settings copy was preserved; valid explicit websites, scheduled blocks and active inline additions were recovered, but some native-only additions could not be recovered. The prepared rules use the verified bundled lists; assisted maintenance can inspect the recovery copy.", true)
                }
                return (additions.configuration, "Native filter rules required recovery. A raw settings copy was preserved; explicit websites, scheduled blocks and active inline additions were recovered. The prepared rules use the verified bundled lists.", false)
            }
            return (nil, "Native filter rules required recovery. A raw settings copy was preserved, but unknown native-only additions could not be recovered. The prepared rules use the verified baseline and known local rules; assisted maintenance can inspect the recovery copy.", true)
        }
    }

    nonisolated func preserveNativeRecovery(beside url: URL, incomplete: Bool) throws {
        try preserveNativeSnapshot(beside: url)
        if incomplete { try Self.preserveIncompleteDisclosure(beside: url) }
    }

    nonisolated private func preserveNativeSnapshot(beside url: URL) throws {
        let data: Data
        if let nativeConfigurationData { data = nativeConfigurationData }
        else {
            var vendor: [String: Any] = ["currentRulesPresent": currentRulesPresent, "legacyRulesPresent": legacyRulesPresent]
            if let payload { vendor[BlockingConfiguration.providerRulesKey] = payload }
            if let legacyPayload { vendor[BlockingConfiguration.legacyProviderRulesKey] = legacyPayload }
            data = try PropertyListSerialization.data(fromPropertyList: vendor, format: .binary, options: 0)
        }
        let directory = url.appendingPathExtension("native-recovery")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let candidate = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? NSDictionary
        for existing in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where existing.pathExtension == "plist" {
            let saved = try Data(contentsOf: existing)
            let archived = (try? PropertyListSerialization.propertyList(from: saved, format: nil)) as? NSDictionary
            // Archive key ordering can change between reads; embedded native Data must match exactly.
            if saved == data || (candidate != nil && archived?.isEqual(candidate) == true) {
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: existing.path)
                return
            }
        }
        let name = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let recovery = directory.appendingPathComponent(name + ".plist")
        if FileManager.default.fileExists(atPath: recovery.path) {
            guard try Data(contentsOf: recovery) == data else { throw CocoaError(.fileWriteFileExists) }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: recovery.path)
            return
        }
        let temporary = directory.appendingPathComponent(UUID().uuidString + ".tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try data.write(to: temporary, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        // Publish complete private bytes exclusively, preserving any existing recovery copy.
        try FileManager.default.linkItem(at: temporary, to: recovery)
    }

    private static let disclosureData = Data(#"{"version":1,"incomplete":true}"#.utf8)
    private static let disclosureNote = "Some native-only additions could not be recovered. A private copy of the previous native settings is preserved for assisted maintenance."

    nonisolated private static func disclosureURL(beside url: URL) -> URL {
        url.appendingPathExtension("native-recovery").appendingPathComponent("incomplete-recovery.json")
    }

    nonisolated private static func preserveIncompleteDisclosure(beside url: URL) throws {
        let marker = disclosureURL(beside: url)
        if FileManager.default.fileExists(atPath: marker.path) {
            guard try Data(contentsOf: marker) == disclosureData else { throw CocoaError(.fileReadCorruptFile) }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marker.path)
            return
        }
        let temporary = marker.appendingPathExtension(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try disclosureData.write(to: temporary, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        try FileManager.default.linkItem(at: temporary, to: marker)
    }

    nonisolated static func incompleteRecoveryNote(beside url: URL) throws -> String {
        do {
            guard try Data(contentsOf: disclosureURL(beside: url)) == disclosureData else { throw CocoaError(.fileReadCorruptFile) }
            return disclosureNote
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return ""
        } catch {
            return disclosureNote
        }
    }
}

@MainActor
protocol BlockingPreferences {
    func load() async throws -> BlockingFilterState
    func disable() async throws
    func apply(_ payload: CommittedBlockingPayload, expected: BlockingFilterState, afterActivation: Bool) async throws
}

@MainActor
final class BlockingPreferenceQueue {
    private var tail: Task<Void, Never>?
    func run<T: Sendable>(_ operation: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = tail
        let work = Task {
            await previous?.value
            return try await operation()
        }
        tail = Task { _ = try? await work.value }
        return try await work.value
    }
}

@MainActor
final class SystemBlockingPreferences: BlockingPreferences {
    private let manager = NEFilterManager.shared()
    private let queue = BlockingPreferenceQueue()

    func load() async throws -> BlockingFilterState {
        try await queue.run { try await self.loadCurrent() }
    }

    func disable() async throws {
        try await queue.run {
            // loadCurrent checks the provider identity as well as the enabled flag.
            guard try await self.loadCurrent().enabled else { return }
            self.manager.isEnabled = false
            try await self.save()
            guard try await !self.loadCurrent().enabled else {
                throw NSError(domain: "Blocking", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "macOS still reports the filter as enabled."])
            }
        }
    }

    private func loadCurrent() async throws -> BlockingFilterState {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            manager.loadFromPreferences { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
        let ours = manager.providerConfiguration?.filterDataProviderBundleIdentifier == BlockingConfiguration.extensionID
        let vendor = ours ? manager.providerConfiguration?.vendorConfiguration : nil
        return BlockingFilterState(enabled: ours && manager.isEnabled,
            payload: vendor?[BlockingConfiguration.providerRulesKey] as? Data,
            legacyPayload: vendor?[BlockingConfiguration.legacyProviderRulesKey] as? Data,
            currentRulesPresent: vendor?.keys.contains(BlockingConfiguration.providerRulesKey) == true,
            legacyRulesPresent: vendor?.keys.contains(BlockingConfiguration.legacyProviderRulesKey) == true,
            nativeConfigurationData: try vendor.map { try PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0) })
    }

    func apply(_ payload: CommittedBlockingPayload, expected: BlockingFilterState, afterActivation: Bool) async throws {
        let revision = UUID().uuidString
        try await queue.run { try await self.applyCurrent(payload, revision: revision, expected: expected) }
        guard afterActivation else { return }
        // macOS can save preferences while the new provider is still starting,
        // before it begins observing changes. Repeat only our own unchanged save.
        try await Task.sleep(for: .seconds(4))
        try await queue.run {
            let current = try await self.loadCurrent()
            guard let config = self.manager.providerConfiguration,
                  let vendor = Self.redelivery(config, enabled: current.enabled, original: payload.data, revision: revision)
            else { throw CocoaError(.fileWriteFileExists, userInfo: [NSLocalizedDescriptionKey: "Filter changed during startup. Refresh status."]) }
            config.vendorConfiguration = vendor
            self.manager.providerConfiguration = config
            try await self.save()
        }
    }

    static func redelivery(_ config: NEFilterProviderConfiguration, enabled: Bool, original: Data,
                           revision: String) -> [String: Any]? {
        guard enabled, config.filterSockets, !config.filterPackets,
              config.filterDataProviderBundleIdentifier == BlockingConfiguration.extensionID,
              var vendor = config.vendorConfiguration,
              vendor["deliveryRevision"] as? String == revision,
              vendor[BlockingConfiguration.providerRulesKey] as? Data == original else { return nil }
        vendor["deliveryRevision"] = UUID().uuidString
        return vendor
    }

    private func applyCurrent(_ payload: CommittedBlockingPayload, revision: String, expected: BlockingFilterState) async throws {
        let current = try await loadCurrent()
        guard current.matchesSnapshot(expected) else {
            throw NSError(domain: "Blocking", code: 3, userInfo: [NSLocalizedDescriptionKey: "The Mac filter changed during sync. Your rules are saved."])
        }
        if let existing = manager.providerConfiguration,
           existing.filterDataProviderBundleIdentifier != BlockingConfiguration.extensionID {
            throw NSError(domain: "Blocking", code: 1, userInfo: [NSLocalizedDescriptionKey: "Another filter configuration is present. It was not changed."])
        }
        let config = NEFilterProviderConfiguration()
        config.vendorConfiguration = [BlockingConfiguration.providerRulesKey: payload.data, "deliveryRevision": revision]
        config.filterBrowsers = true
        config.filterSockets = true
        config.filterDataProviderBundleIdentifier = BlockingConfiguration.extensionID
        manager.providerConfiguration = config
        manager.localizedDescription = "BrowserDaddy site blocking"
        manager.isEnabled = true
        try await save()
    }

    private func save() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            manager.saveToPreferences { error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }
}

@MainActor
final class BlockingController: NSObject, ObservableObject, OSSystemExtensionRequestDelegate {
    private enum RuleDelivery { case current, pending, failed }
    private static let runtimeStatus = "Pause support unverified · update the Mac filter"
    private static let mismatchStatus = "Saved rules differ from filter · apply protected rules"
    private var ruleDelivery = RuleDelivery.current
    @Published private(set) var nativeRulesMatch = false
    static let shared = BlockingController()
    @Published private(set) var ready = false
    @Published private(set) var pendingApproval = false
    private var activationRequest: OSSystemExtensionRequest?
    private var activationVerified = false
    private var activationMayEnable = false
    private let extensionActivation: ((@escaping @MainActor () -> Void) -> Void)?
    private var committed: CommittedBlockingRules?
    private var payload: CommittedBlockingPayload?
    @Published private(set) var configuration = BlockingConfiguration()
    @Published private(set) var status = "Checking filter…"
    @Published private(set) var enabled = false
    @Published private(set) var busy = false
    @Published var error = ""
    @Published private(set) var loadError = ""
    @Published private(set) var nativeRepairWarning = ""
    @Published private(set) var nativeRecoveryNote = ""
    var showsRuleDeliveryRetry: Bool {
        enabled && ready && (status == Self.mismatchStatus || status == Self.runtimeStatus || ruleDelivery == .failed)
    }
    var pauseUnconfirmed: Bool { !nativeRulesMatch || !enabled || busy }
    private var refreshGeneration: UInt64 = 0
    private let preview: Bool
    private var rulesURL: URL?
    private let preferences: any BlockingPreferences
    private let extensionAvailable: Bool?
    private let pauseSupport: @MainActor () async -> Bool

    init(rulesURL suppliedURL: URL? = nil, preview suppliedPreview: Bool? = nil,
         preferences: (any BlockingPreferences)? = nil, extensionAvailable: Bool? = nil,
         pauseSupport: (@MainActor () async -> Bool)? = nil,
         extensionActivation: ((@escaping @MainActor () -> Void) -> Void)? = nil) {
        self.pauseSupport = pauseSupport ?? { await FilterRuntime().check() }
        self.preferences = preferences ?? SystemBlockingPreferences()
        self.extensionAvailable = extensionAvailable
        self.extensionActivation = extensionActivation
        preview = suppliedPreview ?? (CommandLine.arguments.contains("--preview-fixture")
            || Bundle.main.bundleIdentifier?.hasSuffix(".preview") == true)
        super.init()
        let unifiedRules = Bundle.main.bundleIdentifier == "com.significanthobbies.daddyrad"
            ? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
                .appendingPathComponent("daddyrad/Browser/Filter").appendingPathComponent(BlockingConfiguration.filename)
            : nil
        rulesURL = suppliedURL ?? (preview
            ? FileManager.default.temporaryDirectory.appendingPathComponent("BrowserDaddy-blocking-preview-\(UUID().uuidString).json")
            : unifiedRules ?? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: BlockingConfiguration.group)?
                .appendingPathComponent(BlockingConfiguration.filename))
        loadRules()
    }

    private func loadRules() {
        guard !busy else { return }
        let url = rulesURL
        status = "Loading local rules…"
        busy = true
        Task {
            do {
                let state = preview || !extensionBundled ? BlockingFilterState(enabled: false, payload: nil) : try await self.preferences.load()
                enabled = state.enabled
                let loaded = try await Task.detached(priority: .userInitiated) {
                    guard let url else { throw CocoaError(.fileNoSuchFile) }
                    let local = FileManager.default.fileExists(atPath: url.path)
                        ? try BlockingConfiguration.load(from: url) : nil
                    let (native, warning, incomplete) = try state.maintenanceRules(catalog: Self.bundledListCatalog)
                    let rules = try CommittedBlockingRules(local: local, preserving: native.map { [$0] } ?? [],
                        catalog: Self.bundledListCatalog)
                    let payload = try rules.providerPayload()
                    if !warning.isEmpty { try state.preserveNativeRecovery(beside: url, incomplete: incomplete) }
                    let note = try BlockingFilterState.incompleteRecoveryNote(beside: url)
                    try rules.save(to: url)
                    return (rules, payload, warning, note)
                }.value
                committed = loaded.0
                payload = loaded.1
                configuration = loaded.0.configuration
                nativeRepairWarning = loaded.2
                nativeRecoveryNote = loaded.3
                error = loaded.2
                loadError = ""
                if !loaded.2.isEmpty && state.enabled && extensionBundled && !preview { ruleDelivery = .pending }
                ready = true
                busy = false
                refresh()
            } catch {
                busy = false
                self.error = "Could not prepare protected blocking rules. Saved data is preserved and editing is unavailable. The running filter keeps its last valid rules; a filter without valid rules protects only the built-in websites. Refresh status to retry; assisted Codex maintenance may be required: \(error.localizedDescription)"
                loadError = self.error
                status = "Rules unavailable · saved file preserved"
            }
        }
    }

    nonisolated static let bundledListCatalog = BlockingListCatalog { category in
        let name = category == .adult ? "Adult" : "Gambling"
        guard let url = Bundle.module.url(forResource: name, withExtension: "txt") else {
            throw BlockingTransportError.missingResource
        }
        return try Data(contentsOf: url)
    }

    static var hostIncludesFilter: Bool {
        FileManager.default.fileExists(atPath: Bundle.main.bundleURL.appendingPathComponent("Contents/Library/SystemExtensions/\(BlockingConfiguration.extensionID).systemextension").path)
    }

    var extensionBundled: Bool { extensionAvailable ?? Self.hostIncludesFilter }

    func refresh() {
        nativeRulesMatch = false
        if !ready { loadRules(); return }
        refreshGeneration &+= 1
        let generation = refreshGeneration
        guard !busy else { return }
        guard !pendingApproval else { status = "Approve BrowserDaddy in System Settings → Login Items & Extensions"; return }
        guard !preview else { status = "Preview · filter inactive"; return }
        guard extensionBundled else { status = "Filter not installed in this build"; return }
        Task {
            do {
                let state = try await preferences.load()
                guard refreshGeneration == generation else { return }
                enabled = state.enabled
                if ruleDelivery == .pending && enabled && !busy { sync(); return }
                guard self.enabled else {
                    ruleDelivery = .current
                    self.status = "Filter disabled in macOS · Your rules are saved"
                    return
                }
                guard self.ready else { self.status = "Filter configured · local rules unavailable"; return }
                guard let payload else { return }
                let matches = payload.matches(state.payload)
                guard self.refreshGeneration == generation else { return }
                if matches && configuration.pauses.values.contains(where: { $0 > Date() }) {
                    let compatible = await pauseSupport()
                    guard self.refreshGeneration == generation else { return }
                    if !compatible {
                        activationVerified = false
                        status = Self.runtimeStatus
                        return
                    }
                }
                self.nativeRulesMatch = matches && ruleDelivery == .current
                self.status = matches ? "Filter configured · runtime unverified" : Self.mismatchStatus
            } catch {
                guard refreshGeneration == generation else { return }
                let message = "Could not read filter preferences: \(error.localizedDescription)"
                if self.error.isEmpty { self.error = message }
                else if !self.error.contains(message) { self.error += " " + message }
                status = "Filter status unavailable"
            }
        }
    }

    func addSite(_ input: String) -> Bool {
        guard ready, !busy else { return false }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = BlockingHostname(text) else {
            error = "Enter a domain such as example.com, without a path or scheme."
            return false
        }
        return saveRuleChange { try $0.addingSite(host) }
    }

    func addScheduledSite(_ schedule: ScheduledSiteBlock) -> Bool {
        saveRuleChange { try $0.addingScheduledSite(schedule) }
    }

    func editSite(_ original: BlockingHostname, replacement: BlockingHostname) -> Bool {
        saveRuleChange { try $0.replacingSite(original, with: replacement) }
    }

    func editScheduledSite(_ original: ScheduledSiteBlock, replacement: ScheduledSiteBlock) -> Bool {
        saveRuleChange { try $0.replacingScheduledSite(original, with: replacement) }
    }

    func setEnabled(_ requested: Bool) {
        guard ready, !busy, !pendingApproval, !preview, extensionBundled, requested != enabled else { return }
        if requested {
            activationVerified = false
            enable()
            return
        }
        refreshGeneration &+= 1
        busy = true
        nativeRulesMatch = false
        status = "Turning off blocking…"
        Task {
            do {
                try await preferences.disable()
                enabled = false
                activationVerified = false
                ruleDelivery = .current
                error = ""
            } catch {
                self.error = "Could not turn off blocking. \(error.localizedDescription)"
            }
            busy = false
            refresh()
        }
    }

    func setPause(_ rule: BlockingRule, until end: Date?) {
        _ = saveRuleChange { try $0.settingPause(rule, until: end) }
    }

    func removeRule(_ rule: BlockingRule) {
        _ = saveRuleChange { try $0.removingRule(rule) }
    }

    private func saveRuleChange(_ change: @escaping @Sendable (CommittedBlockingRules) throws -> CommittedBlockingRules) -> Bool {
        guard ready, !busy, !pendingApproval, let committed, let rulesURL else { return false }
        status = enabled ? "Syncing changes…" : "Saving rules…"
        refreshGeneration &+= 1
        busy = true
        Task {
            do {
                let state = preview || !extensionBundled ? BlockingFilterState(enabled: false, payload: nil) : try await preferences.load()
                let value = try await Task.detached(priority: .userInitiated) {
                    let (previous, warning, incomplete) = try state.maintenanceRules(catalog: Self.bundledListCatalog)
                    let merged = try previous.map { try committed.preserving($0) } ?? committed
                    // Validate the combined size, but keep new native-only
                    // imports staged until the snapshot-checked write succeeds.
                    let combined = try change(merged)
                    let value = try state.enabled && merged != committed ? change(committed) : combined
                    let payload = try value.providerPayload()
                    if !warning.isEmpty { try state.preserveNativeRecovery(beside: rulesURL, incomplete: incomplete) }
                    let note = try BlockingFilterState.incompleteRecoveryNote(beside: rulesURL)
                    try value.save(to: rulesURL)
                    return (value, payload, warning, note)
                }.value
                self.committed = value.0
                payload = value.1
                configuration = value.0.configuration
                ruleDelivery = .pending
                nativeRulesMatch = false
                if !value.2.isEmpty { nativeRepairWarning = value.2 }
                if !value.3.isEmpty { nativeRecoveryNote = value.3 }
                error = ""
                if state.enabled && !preview && extensionBundled {
                    // Reuse a running, compatible provider instead of activating it
                    // for every edit. A disabled filter must stay off.
                    if extensionActivation == nil {
                        activationVerified = await pauseSupport()
                    }
                    busy = false
                    sync()
                } else {
                    ruleDelivery = .current
                    busy = false
                    refresh()
                }
            } catch {
                busy = false
                self.error = "Rules were not saved: \(error.localizedDescription)"
                refresh()
            }
        }
        return true
    }

    private func activate(mayEnable: Bool) {
        guard !preview, ready, extensionBundled, !pendingApproval, !busy else { return }
        refreshGeneration &+= 1
        activationMayEnable = mayEnable
        activationVerified = false
        nativeRulesMatch = false
        busy = true
        status = "Waiting for macOS approval…"
        if let extensionActivation {
            extensionActivation { [weak self] in self?.finishActivation() }
            return
        }
        let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: BlockingConfiguration.extensionID, queue: .main)
        activationRequest = request
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func enable() { sync(mayEnable: true) }

    func sync(mayEnable: Bool = false, afterActivation: Bool = false) {
        guard !preview, !busy, !pendingApproval, ready, let committed, let rulesURL else { return }
        if !activationVerified { activate(mayEnable: mayEnable); return }
        status = "Syncing changes…"
        refreshGeneration &+= 1
        busy = true
        Task {
            do {
                let state = try await preferences.load()
                guard state.enabled || mayEnable else {
                    ruleDelivery = .current
                    finish(nil)
                    return
                }
                let value = try await Task.detached(priority: .userInitiated) {
                    let (previous, warning, incomplete) = try state.maintenanceRules(catalog: Self.bundledListCatalog)
                    let value = try previous.map { try committed.preserving($0) } ?? committed
                    let payload = try value.providerPayload()
                    if !warning.isEmpty { try state.preserveNativeRecovery(beside: rulesURL, incomplete: incomplete) }
                    let note = try BlockingFilterState.incompleteRecoveryNote(beside: rulesURL)
                    if value != committed { _ = try value.configuration.localData() }
                    return (value, payload, warning, note)
                }.value
                if !value.2.isEmpty { nativeRepairWarning = value.2 }
                try await preferences.apply(value.1, expected: state, afterActivation: afterActivation)
                if value.0 != committed {
                    do {
                        try await Task.detached(priority: .userInitiated) { try value.0.save(to: rulesURL) }.value
                    } catch {
                        ruleDelivery = .failed
                        self.error = "macOS received the rules, but the local copy could not be updated. \(error.localizedDescription)"
                        finish(nil)
                        return
                    }
                }
                self.committed = value.0
                payload = value.1
                configuration = value.0.configuration
                if !value.3.isEmpty { nativeRecoveryNote = value.3 }
                else if !nativeRepairWarning.isEmpty { nativeRecoveryNote = "Protected rules were applied. " + nativeRepairWarning }
                nativeRepairWarning = ""
                error = ""
                ruleDelivery = .current
                finish(nil)
            } catch {
                ruleDelivery = .failed
                finish(error)
            }
        }
    }

    private func finishActivation() {
        activationVerified = true
        busy = false
        sync(mayEnable: activationMayEnable, afterActivation: true)
    }

    private func finish(_ failure: Error?) {
        busy = false
        if let failure { error = "Filter preferences were not updated; saved local rules may differ: \(failure.localizedDescription)" }
        refresh()
    }

    nonisolated func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        Task { @MainActor in
            self.pendingApproval = true
            self.busy = false
            self.status = "Approve BrowserDaddy in System Settings → Login Items & Extensions"
        }
    }
    nonisolated func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                            withExtension ext: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        return Self.replacementAction(hostExecutable: Bundle.main.object(forInfoDictionaryKey: "CFBundleExecutable") as? String,
                                      installed: existing.bundleVersion, candidate: ext.bundleVersion)
    }

    nonisolated static func replacementAction(hostExecutable: String?, installed: String, candidate: String) -> OSSystemExtensionRequest.ReplacementAction {
        guard hostExecutable == "daddyrad" else { return .replace }
        return candidate.compare(installed, options: .numeric) == .orderedAscending ? .cancel : .replace
    }
    nonisolated func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        Task { @MainActor in
            self.activationRequest = nil
            self.pendingApproval = false
            self.activationVerified = false
            self.ruleDelivery = .failed
            self.busy = false
            self.error = "The site filter could not be activated. \(error.localizedDescription)"
            self.refresh()
        }
    }
    nonisolated func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        Task { @MainActor in
            self.activationRequest = nil
            self.pendingApproval = false
            self.busy = false
            if result == .completed { self.finishActivation() }
            else {
                self.activationVerified = false
                self.ruleDelivery = .failed
                self.status = "Restart your Mac to finish installing the filter"
            }
        }
    }
}
