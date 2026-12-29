import Foundation
import GRDB

/// SessionDock's own database. Nothing here touches Claude's files.
struct Store: Sendable {
    static let defaultFolder = URL.applicationSupportDirectory.appending(path: "SessionDock")

    private let database: DatabaseQueue

    init(folder: URL) throws {
        // Titles and first prompts are cached here, so other users must not be able to read it.
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        database = try DatabaseQueue(path: folder.appending(path: "SessionDock.sqlite").path)
        try Self.migrator.migrate(database)
    }

    // To change how transcripts are parsed, add a migration that empties cachedFile.
    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "profile") { table in
                table.primaryKey("id", .text)
                table.column("position", .integer).notNull()
                table.column("value", .blob).notNull()
            }
            try db.create(table: "metadata") { table in
                table.primaryKey("sessionKey", .text)
                table.column("value", .blob).notNull()
            }
            try db.create(table: "cachedFile") { table in
                table.primaryKey("path", .text)
                table.column("value", .blob).notNull()
            }
            try insert(.standard, at: 0, in: db)
        }
        migrator.registerMigration("v2: errors are not messages") { db in
            try db.execute(sql: "DELETE FROM cachedFile")
        }
        migrator.registerMigration("v3: profiles know their models") { db in
            try db.execute(sql: """
                UPDATE profile SET value = CAST(json_insert(CAST(value AS TEXT), '$.models', '') AS BLOB)
                """)
            try db.execute(sql: "DELETE FROM cachedFile")
        }
        migrator.registerMigration("v4: transcripts know if they were rejected") { db in
            try db.execute(sql: "DELETE FROM cachedFile")
        }
        return migrator
    }

    // MARK: Profiles

    func profiles() throws -> [Profile] {
        try database.read { db in
            try Data.fetchAll(db, sql: "SELECT value FROM profile ORDER BY position").map(Self.decode)
        }
    }

    func save(_ profiles: [Profile]) throws {
        try database.write { db in
            try db.execute(sql: "DELETE FROM profile")
            for (position, profile) in profiles.enumerated() {
                try Self.insert(profile, at: position, in: db)
            }
        }
    }

    private static func insert(_ profile: Profile, at position: Int, in db: Database) throws {
        try db.execute(
            sql: "INSERT INTO profile (id, position, value) VALUES (?, ?, ?)",
            arguments: [profile.id, position, try encode(profile)])
    }

    // MARK: Metadata, keyed by Session.id

    func metadata() throws -> [String: SessionMetadata] {
        try allValues(sql: "SELECT sessionKey, value FROM metadata")
    }

    func save(_ metadata: SessionMetadata, for sessionKey: String) throws {
        try database.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO metadata (sessionKey, value) VALUES (?, ?)",
                arguments: [sessionKey, try Self.encode(metadata)])
        }
    }

    // MARK: Parse cache, keyed by file path

    func cache() throws -> [String: CachedFile] {
        try allValues(sql: "SELECT path, value FROM cachedFile")
    }

    func saveCache(_ files: [CachedFile]) throws {
        try database.write { db in
            for file in files {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO cachedFile (path, value) VALUES (?, ?)",
                    arguments: [file.path, try Self.encode(file)])
            }
        }
    }

    func removeCache(paths: Set<String>) throws {
        try database.write { db in
            for path in paths {
                try db.execute(sql: "DELETE FROM cachedFile WHERE path = ?", arguments: [path])
            }
        }
    }

    // MARK: JSON values

    private func allValues<Value: Decodable>(sql: String) throws -> [String: Value] {
        try database.read { db in
            var values: [String: Value] = [:]
            for row in try Row.fetchAll(db, sql: sql) {
                values[row[0]] = try Self.decode(row[1])
            }
            return values
        }
    }

    private static func encode(_ value: some Encodable) throws -> Data { try JSONEncoder().encode(value) }
    private static func decode<Value: Decodable>(_ data: Data) throws -> Value {
        try JSONDecoder().decode(Value.self, from: data)
    }
}
