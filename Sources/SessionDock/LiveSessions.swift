import Darwin
import Foundation

/// Reads Claude Code's own list of running processes: `<config dir>/sessions/<pid>.json`.
enum LiveSessions {
    private struct Entry: Decodable {
        let pid: Int32
        let sessionId: String
        let startedAt: Double  // milliseconds since 1970
    }

    /// IDs of sessions that are open right now, or nil if this profile has no registry.
    static func ids(configDir: String) -> Set<String>? {
        let folder = URL(filePath: configDir).appending(path: "sessions")
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else {
            return nil
        }
        let entries = files
            .filter { $0.pathExtension == "json" }  // the .key files next to them are secrets
            .compactMap { try? JSONDecoder().decode(Entry.self, from: Data(contentsOf: $0)) }
        return Set(entries.filter(isRunning).map(\.sessionId))
    }

    /// Without a registry, a recent change is the only sign that a session is open.
    static func isLive(_ id: String, registry: Set<String>?, modified: Date, now: Date) -> Bool {
        registry?.contains(id) ?? (now.timeIntervalSince(modified) < 30)
    }

    /// A process that started after the entry was written is a different one that got the same pid.
    private static func isRunning(_ entry: Entry) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(entry.pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        return Double(info.pbi_start_tvsec) <= entry.startedAt / 1000 + 1
    }
}
