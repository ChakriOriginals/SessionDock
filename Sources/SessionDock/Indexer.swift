import Foundation
import os

/// Finds and parses transcripts away from the main thread. Opens Claude's files for reading only.
///
/// `AppModel` calls it one request at a time, so two passes never parse the same file at once.
actor Indexer {
    private let store: Store
    private var cache: [String: CachedFile]?

    init(store: Store) { self.store = store }

    /// Every session in the given config dirs. Files that did not change come from the cache.
    func scan(configDirs: [String]) async throws -> [CachedFile] {
        let paths = Set(configDirs.flatMap(Self.transcriptPaths))
        let stale = try loadedCache().keys.filter { path in
            !paths.contains(path) && configDirs.contains { Self.isTranscript(path, configDir: $0) }
        }
        try forget(Set(stale))
        return try await load(paths)
    }

    /// Looks again at files that FSEvents reported.
    func update(paths: Set<String>) async throws -> (updated: [CachedFile], removed: Set<String>) {
        let removed = paths.filter { !FileManager.default.fileExists(atPath: $0) }
        try forget(removed)
        return (try await load(paths.subtracting(removed)), removed)
    }

    func liveSessionIDs(configDir: String) -> Set<String>? { LiveSessions.ids(configDir: configDir) }

    func missingFolders(among folders: Set<String>) -> Set<String> {
        folders.filter { !LaunchCommand.folderExists($0) }
    }

    /// True for `<config dir>/projects/<folder>/<id>.jsonl`. Deeper files belong to subagents.
    static func isTranscript(_ path: String, configDir: String) -> Bool {
        let prefix = configDir + "/projects/"
        return path.hasPrefix(prefix) && path.hasSuffix(".jsonl")
            && path.dropFirst(prefix.count).split(separator: "/").count == 2
    }

    private static func transcriptPaths(configDir: String) -> [String] {
        let projects = configDir + "/projects"
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: projects)) ?? []
        return folders.flatMap { folder in
            ((try? FileManager.default.contentsOfDirectory(atPath: "\(projects)/\(folder)")) ?? [])
                .filter { $0.hasSuffix(".jsonl") }
                .map { "\(projects)/\(folder)/\($0)" }
        }
    }

    private func loadedCache() throws -> [String: CachedFile] {
        if let cache { return cache }
        let loaded = try store.cache()
        cache = loaded
        return loaded
    }

    private func forget(_ paths: Set<String>) throws {
        guard !paths.isEmpty else { return }
        try store.removeCache(paths: paths)
        for path in paths { cache?[path] = nil }
    }

    private func load(_ paths: Set<String>) async throws -> [CachedFile] {
        let known = try loadedCache()
        let files = await withTaskGroup(of: CachedFile?.self) { group in
            for path in paths {
                let previous = known[path]
                group.addTask { Self.parse(path, previous: previous) }
            }
            return await group.reduce(into: [CachedFile]()) { files, file in
                if let file { files.append(file) }
            }
        }
        let changed = files.filter { known[$0.path] != $0 }
        try store.saveCache(changed)
        for file in changed { cache?[file.path] = file }
        return files
    }

    /// Nil if the file can't be read, for example because it was deleted a moment ago.
    private static func parse(_ path: String, previous: CachedFile?) -> CachedFile? {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: path)
            let modified = attributes[.modificationDate] as? Date ?? .distantPast
            let size = attributes[.size] as? Int ?? 0
            let inode = attributes[.systemFileNumber] as? Int ?? 0

            let isSameFile = previous?.inode == inode && (previous?.transcript.offset ?? 0) <= UInt64(size)
            if let previous, isSameFile, previous.size == size, previous.modified == modified { return previous }

            var transcript = isSameFile ? previous?.transcript ?? Transcript() : Transcript()
            let url = URL(filePath: path)
            try transcript.update(from: url, folderName: url.deletingLastPathComponent().lastPathComponent)
            return CachedFile(path: path, modified: modified, size: size, inode: inode, transcript: transcript)
        } catch {
            Logger(subsystem: "SessionDock", category: "index")
                .warning("Skipped \(path, privacy: .private): \(error.localizedDescription, privacy: .private)")
            return nil
        }
    }
}
