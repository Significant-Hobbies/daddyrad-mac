import Foundation

/// A unified host owns an independent archive. Copy the selected SQLite snapshot
/// with its committed WAL rows and publish the completed directory exclusively.
public enum BrowserWorkspaceArchive {
    public enum ImportFailure: Error {
        case unsupportedSchema
    }

    public static func create(at directory: URL, importing source: URL? = nil) throws {
        let fm = FileManager.default
        let parent = directory.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        guard !fm.fileExists(atPath: directory.path) else { throw CocoaError(.fileWriteFileExists) }
        // System-managed replacement storage is on the destination volume and
        // remains reclaimable if the process exits in the middle of a copy.
        let replacement = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                     appropriateFor: parent, create: true)
        defer { try? fm.removeItem(at: replacement) }
        let scratch = replacement.appendingPathComponent("Archive", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let file = scratch.appendingPathComponent("browserdaddy.db")
        do {
            let destination = try ArchiveStore(url: file)
            if let source {
                let snapshot = try importSource(source, in: replacement)
                try importSnapshot(snapshot, immutable: snapshot != source, into: destination.db)
            }
        }
        guard renamex_np(scratch.path, directory.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    // Read-only SQLite can require writable sidecars even for a checkpointed,
    // closed WAL database. Only an isolated copy may bypass SQLite locking.
    // A live database must keep its WAL and SQLite's normal snapshot semantics.
    private static func importSource(_ source: URL, in replacement: URL) throws -> URL {
        func metadata(_ path: String) throws -> stat? {
            var info = stat()
            if lstat(path, &info) != 0 {
                if errno == ENOENT { return nil }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnsupportedScheme) }
            return info
        }
        func hasSidecars() throws -> Bool {
            var present = false
            for suffix in ["-wal", "-shm", "-journal"] {
                if try metadata(source.path + suffix) != nil { present = true }
            }
            return present
        }

        guard let before = try metadata(source.path) else { throw CocoaError(.fileReadNoSuchFile) }
        if try hasSidecars() { return source }
        let copy = replacement.appendingPathComponent("snapshot.db")
        let input = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard input >= 0 else { throw CocoaError(.fileReadNoPermission) }
        defer { close(input) }
        var opened = stat()
        guard fstat(input, &opened) == 0, opened.st_mode & S_IFMT == S_IFREG,
              opened.st_dev == before.st_dev, opened.st_ino == before.st_ino else {
            throw CocoaError(.fileReadUnknown)
        }
        let output = open(copy.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard output >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(output) }
        guard fcopyfile(input, output, nil, copyfile_flags_t(COPYFILE_DATA)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard try !hasSidecars(), let after = try metadata(source.path),
              before.st_dev == after.st_dev, before.st_ino == after.st_ino,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec,
              try metadata(copy.path)?.st_size == before.st_size else {
            throw CocoaError(.fileReadUnknown)
        }
        return copy
    }

    private static func importSnapshot(_ source: URL, immutable: Bool, into db: SQLiteStore) throws {
        try db.execute("PRAGMA trusted_schema=OFF")
        var uri = URLComponents(url: source, resolvingAgainstBaseURL: true)
        uri?.queryItems = [URLQueryItem(name: "mode", value: "ro")]
        if immutable { uri?.queryItems?.append(URLQueryItem(name: "immutable", value: "1")) }
        guard let path = uri?.string else { throw CocoaError(.fileReadInvalidFileName) }
        try db.execute("ATTACH DATABASE ? AS original", [.text(path)])
        defer { _ = try? db.execute("DETACH DATABASE original") }
        let tables = try db.query("SELECT name FROM main.sqlite_master WHERE type='table' AND name NOT GLOB 'sqlite_*'")
            .compactMap { $0["name"]?.text }
        try db.writeTransaction {
            let original = try db.query("""
                SELECT name, type, sql FROM original.sqlite_master
                WHERE type != 'index' AND name NOT GLOB 'sqlite_*'
                """)
            let names = Set(original.compactMap { $0["name"]?.text })
            guard Set(["visits", "focus", "meta"]).isSubset(of: names),
                  original.allSatisfy({ row in
                      row["type"]?.text == "table" &&
                        row["sql"]?.text?.uppercased().hasPrefix("CREATE TABLE") == true
                  })
            else { throw CocoaError(.fileReadCorruptFile) }
            guard names.isSubset(of: Set(tables)) else { throw ImportFailure.unsupportedSchema }
            for table in tables where names.contains(table) {
                let expected = try db.query("PRAGMA main.table_info(\(table))").compactMap { $0["name"]?.text }
                let existing = Set(try db.query("PRAGMA original.table_xinfo(\(table))").compactMap { $0["name"]?.text })
                // Category provenance was added by migration. Older sources can
                // omit it. Unknown data requires a newer importer.
                guard existing.isSubset(of: Set(expected)) else { throw ImportFailure.unsupportedSchema }
                guard Set(expected.filter { $0 != "source" }).isSubset(of: existing) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let columns = expected.filter { existing.contains($0) }.joined(separator: ", ")
                try db.execute("INSERT INTO main.\(table) (\(columns)) SELECT \(columns) FROM original.\(table)")
            }
            try db.execute("DELETE FROM meta WHERE key IN ('onboarded','classify_optin','classify_consent_version')")
        }
    }
}
