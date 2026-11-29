import Foundation
import Testing
@testable import StorageDaddy

struct CodexStorageDiscoveryTests {
    @Test func validatesModelNamesAndMeasuresOnlyLocalCacheChildren() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: home) }
        let cache = home.appendingPathComponent("Library/Caches")
        let real = cache.appendingPathComponent("Example")
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        try Data(repeating: 42, count: 11_000_000).write(to: real.appendingPathComponent("payload"))
        try fm.createSymbolicLink(at: cache.appendingPathComponent("Alias"), withDestinationURL: real)
        try fm.createDirectory(at: cache.appendingPathComponent("Tiny"), withIntermediateDirectories: true)
        func response(_ names: [String]) throws -> String {
            let rows = names.map { ["component": $0, "kind": "compiler", "root": "libraryCaches"] }
            return String(decoding: try JSONEncoder().encode(["candidates": rows]), as: UTF8.self)
        }
        let input = try response(["Example", "Example", "Alias", "../Example", "/Example", "Tiny", "secret", "Example;touch sentinel"])
        let matches = try CodexStorageDiscovery.findings(input, home: home, exclusions: [])
        #expect(matches.map(\.title) == ["Example"])
        #expect(matches.first?.url.path == real.path)
        #expect((matches.first?.bytes ?? 0) >= 10_000_000)
        #expect(try CodexStorageDiscovery.findings(input, home: home, exclusions: [real.appendingPathComponent("payload").path]).isEmpty)
        for malformed in [#"{"candidates":[{"component":"Example","kind":"compiler","root":"elsewhere"}]}"#,
                          #"{"candidates":[{"component":"Example","kind":"compiler","root":"libraryCaches","command":"delete"}]}"#,
                          #"{"candidates":[],"shell":"ls"}"#, "invalid"] {
            #expect(throws: CodexStorageDiscovery.DiscoveryError.invalidResponse) {
                try CodexStorageDiscovery.findings(malformed, home: home, exclusions: [])
            }
        }
    }

    @Test func fixedPromptAndReadOnlyFlagsUseNoScannedNamesOrHomePath() {
        let args = CodexStorageDiscovery.arguments(schema: URL(fileURLWithPath: "/private/tmp/schema.json"))
        #expect(args.contains("--ignore-user-config"))
        #expect(args.contains("--ephemeral"))
        #expect(args.contains("read-only"))
        #expect(args.contains("shell_tool"))
        #expect(args.contains("hooks"))
        #expect(args.contains("apps"))
        #expect(args.contains("plugins"))
        #expect(args.contains("memories"))
        #expect(args.contains("web_search=\"disabled\""))
        #expect(args.last == CodexStorageDiscovery.prompt)
        #expect(!args.contains { $0.contains(FileManager.default.homeDirectoryForCurrentUser.path) })
    }
    @Test func explanationSendsTheCategoryAndAcceptsOnlyTheTwoDisplayFields() throws {
        let finding = StorageFindingExplanation(title: "Private project file", bytes: 42_230_000_000,
            detail: "/Users/private/customer-list", kind: .uv)
        let prompt = finding.kind.prompt
        #expect(prompt.contains("Python package cache"))
        #expect(prompt.contains("how many bytes"))
        #expect(!prompt.contains(finding.title))
        #expect(!prompt.contains(finding.kind.policy))
        #expect(!prompt.contains(finding.detail))
        #expect(!prompt.contains("42230000000"))

        let answer = try StorageFindingExplanation.Answer.decode(
            #"{"purpose":"Speeds up installs.","consequence":"Future installs may redownload packages."}"#)
        #expect(answer.purpose == "Speeds up installs.")
        let longerExplanation = String(repeating: "Packages may be downloaded again. ", count: 10)
        let validReply = try JSONEncoder().encode(["purpose": "Speeds up installs.", "consequence": longerExplanation])
        #expect(try StorageFindingExplanation.Answer.decode(String(decoding: validReply, as: UTF8.self)).consequence == longerExplanation)
        let withFormatting = try StorageFindingExplanation.Answer.decode(
            #"{"purpose":"Used by `uv`.","consequence":"Packages may download again."}"#)
        #expect(withFormatting.purpose == "Used by uv.")
        for unsafe in ["Safe to clear.", "It can be safely trashed.", "You can safely delete it.", "Run rm ~/.cache/uv.", "Use `uv cache clean`."] {
            let reply = try JSONEncoder().encode(["purpose": "Cache", "consequence": unsafe])
            #expect(throws: CodexStorageDiscovery.DiscoveryError.invalidResponse) {
                try StorageFindingExplanation.Answer.decode(String(decoding: reply, as: UTF8.self))
            }
        }
        #expect(throws: CodexStorageDiscovery.DiscoveryError.invalidResponse) {
            try StorageFindingExplanation.Answer.decode(#"{"purpose":"Cache","consequence":" ","command":"remove"}"#)
        }
        #expect(throws: CodexStorageDiscovery.DiscoveryError.invalidResponse) {
            try StorageFindingExplanation.Answer.decode(#"{"purpose":"Cache","consequence":" "}"#)
        }
    }
    @Test func workspaceExplanationsSendOnlyTheirTopic() {
        let localReading = "Private home network, signal to noise 37 dB"
        let topics: [(CodexWorkspaceExplanation.Topic, StorageFindingExplanation.Kind)] = [
            (.macHealth, .macHealth), (.performance, .performance), (.network, .network),
            (.usage, .usage), (.protection, .protection),
        ]
        #expect(Set(topics.map { $0.1.prompt }).count == topics.count)
        for (topic, kind) in topics {
            let context = CodexWorkspaceExplanation(topic, reading: localReading).finding
            #expect(context.kind == kind)
            #expect(context.detail == localReading)
            #expect(context.bytes == nil)
            let prompt = context.kind.prompt
            #expect(prompt.contains("a common mistake when interpreting them"))
            #expect(!prompt.contains(context.detail))
            #expect(!prompt.contains(context.title))
            #expect(!prompt.contains(topic.policy))
        }
    }
}
