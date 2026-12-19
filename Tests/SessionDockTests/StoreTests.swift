import Foundation
import GRDB
import Testing
@testable import SessionDock

@Suite struct StoreTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    private func open() throws -> Store { try Store(folder: folder) }

    @Test func startsWithOnlyTheStandardProfile() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let profiles = try open().profiles()
        #expect(profiles.map(\.command) == ["claude"])
        #expect(profiles.map(\.configDir) == ["~/.claude"])
    }

    /// Profiles saved by the first version have no `models`.
    @Test func profilesFromTheFirstVersionStillOpen() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try open()
        let database = try DatabaseQueue(path: folder.appending(path: "SessionDock.sqlite").path)
        try database.write { db in
            try db.execute(sql: """
                DELETE FROM grdb_migrations WHERE identifier LIKE 'v3%';
                UPDATE profile SET value = CAST(json_remove(CAST(value AS TEXT), '$.models') AS BLOB);
                UPDATE profile SET value = CAST(json_set(CAST(value AS TEXT), '$.name', 'Mine') AS BLOB);
                """)
        }
        try database.close()

        let profiles = try open().profiles()
        #expect(profiles.map(\.name) == ["Mine"])
        #expect(profiles.map(\.models) == [""])
    }

    @Test func profileChangesSurviveReopening() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var store = try open()
        var profiles = try store.profiles()
        profiles[0].isEnabled = false
        profiles.append(Profile(name: "Work", command: "claude-work", configDir: "~/.claude-work", color: .pink))
        try store.save(profiles)

        store = try open()
        #expect(try store.profiles() == profiles)
    }

    @Test func metadataSurvivesReopening() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var metadata = SessionMetadata()
        metadata.isPinned = true
        metadata.alias = "It's mine"
        metadata.tags = ["thesis", "urgent, really"]
        metadata.notes = "Line 1\nLine 2"
        metadata.isArchived = true
        metadata.locatedFolder = "/new/place"
        try open().save(metadata, for: "work/abc")

        #expect(try open().metadata() == ["work/abc": metadata])
    }

    @Test func cacheSurvivesReopeningAndCanBeRemoved() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        var transcript = Transcript()
        transcript.consume(line: Data(#"{"type":"user","cwd":"/a","message":{"content":"Hi"}}"#.utf8), folderName: "-a")
        let entry = CachedFile(path: "/x/a.jsonl", modified: .now, size: 10, inode: 7, transcript: transcript)
        try open().saveCache([entry])

        let cached = try #require(try open().cache()["/x/a.jsonl"])
        #expect(cached.transcript == transcript)
        #expect(cached.size == 10)
        #expect(cached.inode == 7)
        #expect(cached.modified == entry.modified, "Must match exactly or every file is reparsed")

        try open().removeCache(paths: ["/x/a.jsonl"])
        #expect(try open().cache().isEmpty)
    }

    @Test func databaseIsPrivateToTheUser() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        _ = try open()
        let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)
    }
}
