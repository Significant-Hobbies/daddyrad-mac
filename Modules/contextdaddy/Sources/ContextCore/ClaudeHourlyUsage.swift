import Foundation

/// Local output tokens only. Never persist messages or mix them into the daily ledger.
public struct ClaudeHourlyUsage: Sendable {
    public let start: Date
    public let counts: [Int]
    public let partial: Bool

    public static func read(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                            now: Date = Date(), calendar: Calendar = .current) throws -> Self {
        let start = (calendar.dateInterval(of: .hour, for: now)?.start ?? now).addingTimeInterval(-23 * 3600)
        let root = home.resolvingSymlinksInPath().appendingPathComponent(".claude/projects", isDirectory: true)
        let deadline = Date().addingTimeInterval(8)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey, .fileSizeKey]
        var partial = false
        guard root.resolvingSymlinksInPath().path == home.resolvingSymlinksInPath().appendingPathComponent(".claude/projects").path,
              let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                  options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in
                      partial = true
                      return true
                  }) else { throw CocoaError(.fileReadNoPermission) }

        var counts = Array(repeating: 0, count: 24)
        var seen = Set<String>()
        for case let file as URL in files {
            try Task.checkCancellation()
            if Date() >= deadline { partial = true; break }
            guard file.pathExtension == "jsonl" else { continue }
            guard files.level == 2 || (files.level == 4 && file.deletingLastPathComponent().lastPathComponent == "subagents") else { continue }
            do {
                let info = try file.resourceValues(forKeys: keys)
                guard info.isRegularFile == true, info.isSymbolicLink == false,
                      (info.contentModificationDate ?? now) >= start else { continue }
                guard let size = info.fileSize, size <= 128 * 1024 * 1024 else { partial = true; continue }
                let skipped = try SessionTimeLines.read(file, maximumLineBytes: 4_000_000, deadline: deadline) { data in
                    guard let row = SessionTimeLines.object(data) else { partial = true; return true }
                    guard row["type"] as? String == "assistant" else { return true }
                    guard let time = SessionTimeLines.timestamp(row["timestamp"]) else { partial = true; return true }
                    guard time >= start.timeIntervalSince1970, time <= now.timeIntervalSince1970 else { return true }
                    guard let message = row["message"] as? [String: Any],
                          let id = message["id"] as? String, !id.isEmpty,
                          let usage = message["usage"] as? [String: Any],
                          let count = usage["output_tokens"] as? Int, (0...100_000_000).contains(count)
                    else { partial = true; return true }
                    if seen.insert(id).inserted {
                        counts[Int((time - start.timeIntervalSince1970) / 3600)] += count
                    }
                    return true
                }
                if skipped > 0 { partial = true }
            } catch { partial = true }
        }
        return Self(start: start, counts: counts, partial: partial)
    }
}
