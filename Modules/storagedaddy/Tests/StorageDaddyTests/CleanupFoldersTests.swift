import Foundation
import Testing
import DiskCore
@testable import StorageDaddy

struct CleanupFoldersTests {
    @Test func toggleAndRemoveDescendants() {
        var selection = CleanupFolders()
        selection.toggle(["/project"])
        selection.toggle(["/project", "/project/build", "/project2"])
        #expect(selection.paths.count == 3)
        selection.moved("/project")
        #expect(selection.paths == ["/project2"])
        selection.toggle(["/project2"])
        #expect(selection.paths.isEmpty)
    }

    @Test func eligibility() {
        let home = NSHomeDirectory()
        #expect(CleanupFolders.eligible(DiskBreakdown.root + home + "/Desktop/demo", kind: .source))
        #expect(!CleanupFolders.eligible(home + "/Desktop", kind: .other))
        #expect(!CleanupFolders.eligible(home + "/Demo/.git", kind: .history))
        #expect(!CleanupFolders.eligible(home + "/.ssh", kind: .other))
        #expect(!CleanupFolders.eligible(home + "/linked", kind: .workspaces))
        #expect(!CleanupFolders.eligible(home + "/.fleet/task-evidence", kind: .ai))
        #expect(!CleanupFolders.eligible(home + "/Library/Application Support/Fleet/Agent Workspaces.noindex", kind: .support))
        #expect(!CleanupFolders.eligible(home + "/.nvm/versions/node/v20/lib/node_modules", kind: .dependencies))
        #expect(!CleanupFolders.eligible(home + "/Library/Containers/example", kind: .support))
        #expect(!CleanupFolders.eligible("/Applications", kind: .apps))
    }

    @MainActor @Test func exactFolderReview() async throws {
        let fm = FileManager.default
        let root = fm.homeDirectoryForCurrentUser.appendingPathComponent("CleanupTest-" + UUID().uuidString)
        let project = root.appendingPathComponent("Example")
        let nested = project.appendingPathComponent("Sources")
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = nested.appendingPathComponent("test.swift")
        try Data([1]).write(to: file)
        let suite = UUID().uuidString
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let model = ExplorerModel(developerCleanupPreferences: nil, exclusionPreferences: preferences)
        model.openSpaceTarget(nil, home: root)
        await model.waitForCurrentStorageOperation()
        model.cancelCulpritInventory()
        await #expect(throws: (any Error).self) {
            _ = try await CleanupFolders.prepare(project.path, excluding: [nested.path])
        }
        let first = try await CleanupFolders.prepare(DiskBreakdown.root + project.path, excluding: [])
        #expect(first.id == project.path)
        try Data([1,2]).write(to: file)
        await #expect(throws: (any Error).self) {
            try await model.trashLargeItem(first) { _ in Issue.record("Changed folder"); return nil }
        }
        let second = try await CleanupFolders.prepare(project.path, excluding: [])
        var destination: URL?
        try await model.trashLargeItem(second) { url in destination = url; return nil }
        #expect(destination?.path == project.path)
        #expect(fm.fileExists(atPath: file.path))
        let derived = root.appendingPathComponent("DerivedData")
        try fm.createDirectory(at: derived.appendingPathComponent("Example/Build/Products/Debug/Example.app"), withIntermediateDirectories: true)
        try Data([1]).write(to: derived.appendingPathComponent("worktrees"))
        let generated = try await CleanupFolders.prepare(derived.path, excluding: [])
        #expect(generated.id == derived.path)
        let linked = root.appendingPathComponent("Linked")
        try fm.createDirectory(at: linked.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: linked.appendingPathComponent(".git/worktrees"), withDestinationURL: nested)
        await #expect(throws: (any Error).self) {
            _ = try await CleanupFolders.prepare(linked.path, excluding: [])
        }
        for marker in ["Build/Products/Personal.app", "node-runtime/bin", "bare.git/worktrees/linked", "node-tools/lib/node_modules"] {
            let parent = root.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: parent.appendingPathComponent(marker), withIntermediateDirectories: true)
            await #expect(throws: (any Error).self) {
                _ = try await CleanupFolders.prepare(parent.path, excluding: [])
            }
        }
        try fm.createDirectory(at: project.appendingPathComponent(".git/worktrees/linked"), withIntermediateDirectories: true)
        await #expect(throws: (any Error).self) {
            _ = try await CleanupFolders.prepare(project.path, excluding: [])
        }
    }
}
