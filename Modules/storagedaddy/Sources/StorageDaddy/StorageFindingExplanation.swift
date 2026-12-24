import DiskCore
import SaaSMakerUI
import SwiftUI

struct StorageFindingExplanation: Identifiable, Sendable {
    enum Kind: String, Sendable {
        case uv = "uv's Python package cache"
        case history = "local application history or snapshots"
        case backup = "local backups for recovery or rollback"
        case releaseBuild = "previous macOS release builds"
        case model = "a downloaded on-device model"
        case file = "a personal or project file whose purpose is unknown"
        case vm = "a stopped local virtual machine with guest files and tools"
        case containerStorage = "OrbStack storage for containers, images and local volumes"
        case worktree = "a Git worktree, which is a separate checkout"
        case dependencies = "installed project dependencies"
        case cache = "a generated application or developer cache"
        case unknown = "a local storage finding without a confirmed purpose"
        case macHealth = "a Mac health overview showing startup disk capacity, CPU load, and memory pressure"
        case performance = "a macOS workload ranking by CPU cores and resident memory"
        case network = "a Mac Wi-Fi monitor showing link rate, signal-to-noise ratio, and a separate internet speed test"
        case usage = "coding-agent provider allowances and locally recorded token usage"
        case protection = "macOS website blocking with a network filter, protected rules, schedules, and a connection check"

        var policy: String {
            switch self {
            case .uv: "Use uv’s cache controls and keep the folder itself. Check for environments that link to it. Shared blocks can reduce the space reclaimed."
            case .history, .backup, .releaseBuild: "Keep anything you still need for history, undo, or recovery."
            case .model: "The app may need to download the model again to restore the feature."
            case .file: "Verify the file’s contents and whether you still need it. Moving it to Trash preserves a recovery path until Trash is emptied."
            case .vm: "A separate VM review is required. Deleting the VM removes the files and tools inside it."
            case .containerStorage: "Review containers, images and volumes in OrbStack. Volumes can hold databases or other local data."
            case .worktree: "Check for active work and local changes before removing a checkout."
            case .dependencies: "Check whether the project is active and whether its lockfile can restore the dependencies."
            case .cache: "Apps or tools may need to download or rebuild this data. Keep it while the tool is actively using it."
            case .unknown: "Inspect the item before deciding whether to remove it."
            case .macHealth: "Compare readings while the problem is happening. Use Storage to find reclaimable space and Performance to measure a slowdown."
            case .performance: "A brief CPU spike can be normal. Compare samples and look at memory pressure before stopping an app. Save work first."
            case .network: "The link rate describes the connection from your Mac to the access point. Use the separate internet speed test for throughput beyond it."
            case .usage: "Use the provider’s allowance to check what remains. Local usage covers the agents and sessions this Mac could read."
            case .protection: "Run Check protection for a fresh connection test. The saved rules and filter status alone cannot confirm the result for every website."
            }
        }

        private var question: String {
            switch self {
            case .macHealth, .performance, .network, .usage, .protection:
                "Explain the readings and a common mistake when interpreting them."
            default:
                "Explain what usually uses this item and what removing it would affect."
            }
        }

        var prompt: String {
            """
            Explain this topic in plain English: \(rawValue).
            This is generic guidance. You have no evidence from the user's computer.
            \(question) Limit each field to 160 characters.
            Give context only, in plain sentences without Markdown. Leave recommendations to the app.
            Do not invoke tools, name command-line subcommands, give deletion instructions,
            claim the item is safe to remove, or estimate how many bytes could be freed.
            """
        }
    }

    let title: String
    let bytes: Int64?
    let detail: String
    let kind: Kind
    let id = UUID()

    struct Answer: Sendable {
        let purpose: String
        let consequence: String

        static func decode(_ text: String) throws -> Self {
            guard let fields = try? JSONDecoder().decode([String: String].self, from: Data(text.utf8)),
                  fields.count == 2, let purpose = fields["purpose"], let consequence = fields["consequence"],
                  [purpose, consequence].allSatisfy(isDisplayable) else {
                throw CodexStorageDiscovery.DiscoveryError.invalidResponse
            }
            return Self(purpose: plainText(purpose), consequence: plainText(consequence))
        }

        private static func isDisplayable(_ value: String) -> Bool {
            let text = plainText(value)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.count <= 600 else { return false }
            let command = #"(?i)(?:^|\s)\$ |\brm\s+[-~/.]|\bsudo\s+|\buv\s+cache\s+(?:clean|prune)\b"#
            let approval = #"(?i)\b(?:safe|fine|okay) to (?:delete|remove|clear|clean|trash|erase|purge)\b|\bcan be safely (?:deleted|removed|cleared|cleaned|trashed|erased|purged)\b|\b(?:can|may) safely (?:delete|remove|clear|clean|trash|erase|purge)\b"#
            return !value.contains("```") && [command, approval].allSatisfy {
                text.range(of: $0, options: .regularExpression) == nil
            }
        }

        private static func plainText(_ value: String) -> String {
            value.replacingOccurrences(of: "`", with: "")
        }

        static let schema = """
        {"type":"object","properties":{"purpose":{"type":"string"},"consequence":{"type":"string"}},
         "required":["purpose","consequence"],"additionalProperties":false}
        """
    }

    func explain(home: URL) async throws -> Answer {
        try await CodexStorageDiscovery.request(home: home, prompt: kind.prompt, schema: Answer.schema, decode: Answer.decode)
    }
}

struct StorageFindingExplanationSheet: View {
    let finding: StorageFindingExplanation
    @Environment(\.dismiss) private var dismiss
    @State private var answer: StorageFindingExplanation.Answer?
    @State private var error: String?
    @State private var request = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(finding.title).font(.title2.weight(.semibold))
                    .lineLimit(2).truncationMode(.middle)
                Spacer()
                if let bytes = finding.bytes {
                    Text(DiskFormat.bytes(bytes)).monospacedDigit().fontWeight(.medium)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    section("On this Mac", finding.detail)
                    section(finding.bytes == nil ? "What to check" : "Before you clean", finding.kind.policy)
                    Divider()
                    if let answer {
                        section("Codex explanation · general context", answer.purpose + "\n\n" + answer.consequence)
                    } else if let error {
                        section("Codex unavailable", error)
                        Button("Try again") { request += 1 }.buttonStyle(SMMacButtonStyle(.secondary))
                    } else {
                        ProgressView("Getting a Codex explanation…").controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Text("Codex receives the topic. The readings and personal data shown here stay on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                    .buttonStyle(SMMacButtonStyle(.primary))
            }
        }
        .padding(24)
        .frame(width: 550, height: 432)
        .background(AppColors.canvas)
        .environment(\.smPalette, DaddyTheme.palette)
        .task(id: request) {
            error = nil
            do {
                answer = try await finding.explain(home: FileManager.default.homeDirectoryForCurrentUser)
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func section(_ heading: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(heading).font(.callout.weight(.semibold))
            Text(detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The host can show the same explanation sheet without handing its readings to Codex.
public struct CodexWorkspaceExplanation: Identifiable, Sendable {
    public enum Topic: Sendable {
        case macHealth, performance, network, usage, protection

        fileprivate var presentation: (title: String, kind: StorageFindingExplanation.Kind) {
            switch self {
            case .macHealth: ("Mac health", .macHealth)
            case .performance: ("CPU and memory measurements", .performance)
            case .network: ("Wi-Fi readings", .network)
            case .usage: ("Agent usage and allowances", .usage)
            case .protection: ("Browser protection", .protection)
            }
        }
    }

    let finding: StorageFindingExplanation
    public var id: UUID { finding.id }

    public init(_ topic: Topic, reading: String) {
        let presentation = topic.presentation
        finding = StorageFindingExplanation(title: presentation.title, bytes: nil, detail: reading, kind: presentation.kind)
    }

    @MainActor public func sheet() -> some View { StorageFindingExplanationSheet(finding: finding) }
}
