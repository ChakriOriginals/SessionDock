import Foundation
import Observation

/// Everything the windows and the menu bar show.
@MainActor
@Observable
final class AppModel {
    private(set) var profiles: [Profile] = []
    private(set) var sessions: [Session] = []
    private(set) var isScanning = false
    /// Moves forward every 15 seconds. Views that show "5 minutes ago" read it to stay correct.
    private(set) var clock = Date.now
    /// The last problem with reading or saving, shown in the dashboard.
    var problem: String?

    var ignoredFolders: [String] { didSet { defaults.set(ignoredFolders, forKey: "ignoredFolders") } }
    var terminal: TerminalApp { didSet { defaults.set(terminal.rawValue, forKey: "terminal") } }
    var showsAllSources: Bool { didSet { defaults.set(showsAllSources, forKey: "showsAllSources") } }

    private let store: Store
    private let defaults: UserDefaults
    private let indexer: Indexer
    private var metadata: [String: SessionMetadata]
    private var files: [String: CachedFile] = [:]
    private var watcher: Task<Void, Never>?
    private var watchedFolders: [String] = []
    private var heartbeat: Task<Void, Never>?

    private enum Event { case rescan, recheck, changed(FileChange) }
    private let events = AsyncStream<Event>.makeStream()

    init(store: Store, defaults: UserDefaults = .standard) throws {
        self.store = store
        self.defaults = defaults
        indexer = Indexer(store: store)
        profiles = try store.profiles()
        metadata = try store.metadata()
        ignoredFolders = defaults.stringArray(forKey: "ignoredFolders") ?? []
        terminal = defaults.string(forKey: "terminal").flatMap(TerminalApp.init) ?? .terminal
        showsAllSources = defaults.object(forKey: "showsAllSources") as? Bool ?? true
    }

    var enabledProfiles: [Profile] { profiles.filter(\.isEnabled) }

    /// Sessions that pass the ignore list and the terminal-only setting.
    var visibleSessions: [Session] {
        sessions.filter {
            (showsAllSources || $0.file.transcript.startedInTerminal) && !$0.isInside(anyOf: ignoredFolders)
        }
    }

    /// Shown next to the session count, so a hidden session never looks like a lost one.
    var hiddenCount: Int { sessions.count - visibleSessions.count }

    // MARK: Keeping up to date

    func start() {
        Task { [weak self, stream = events.stream] in
            // One at a time, so an older result can never overwrite a newer one.
            for await event in stream { await self?.handle(event) }
        }
        // A crashed process leaves no file event, so live sessions are rechecked every two seconds.
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self else { return }
                // FSEvents is silent about a folder that was created after the watching began.
                if self.foldersToWatch != self.watchedFolders { self.watchProfiles() }
                if self.sessions.contains(where: \.isLive) { self.recheck() }
                if Date.now.timeIntervalSince(self.clock) >= 15 { self.clock = .now }
            }
        }
        watchProfiles()
    }

    func refresh() { events.continuation.yield(.rescan) }

    /// Looks again at live processes and missing folders, without reading any transcript.
    func recheck() { events.continuation.yield(.recheck) }

    private var foldersToWatch: [String] {
        enabledProfiles
            .flatMap { ["\($0.resolvedConfigDir)/projects", "\($0.resolvedConfigDir)/sessions"] }
            .filter(LaunchCommand.folderExists)
    }

    private func watchProfiles() {
        watcher?.cancel()
        let folders = foldersToWatch
        watchedFolders = folders
        watcher = Task { [continuation = events.continuation] in
            for await change in FileWatcher.changes(in: folders) { continuation.yield(.changed(change)) }
        }
        refresh()  // after the watcher, so nothing is missed in between
    }

    private func handle(_ event: Event) async {
        let configDirs = enabledProfiles.map(\.resolvedConfigDir)
        do {
            switch event {
            case .rescan:
                try await rescan(configDirs)
            case .changed(let change) where change.needsRescan:
                try await rescan(configDirs)
            case .changed(let change):
                let paths = change.paths.filter { path in
                    configDirs.contains { Indexer.isTranscript(path, configDir: $0) }
                }
                let result = try await indexer.update(paths: paths)
                for file in result.updated { files[file.path] = file }
                for path in result.removed { files[path] = nil }
            case .recheck:
                break
            }
        } catch {
            problem = "Could not update the session index: \(error.localizedDescription)"
        }
        await rebuildSessions()
    }

    private func rescan(_ configDirs: [String]) async throws {
        isScanning = true
        defer { isScanning = false }
        let found = try await indexer.scan(configDirs: configDirs)
        files = Dictionary(uniqueKeysWithValues: found.map { ($0.path, $0) })
    }

    private func rebuildSessions() async {
        let now = Date.now
        var rebuilt: [Session] = []
        let profiles = enabledProfiles
        var registries: [String: Set<String>] = [:]
        for profile in profiles {
            registries[profile.id] = await indexer.liveSessionIDs(configDir: profile.resolvedConfigDir)
        }
        for home in profiles {
            let configDir = home.resolvedConfigDir
            for file in files.values where Indexer.isTranscript(file.path, configDir: configDir) {
                var session = Session(home: home, file: file, among: profiles)
                session.metadata = metadata[session.id] ?? SessionMetadata()
                session.isLive = LiveSessions.isLive(
                    session.sessionID, registry: registries[home.id], modified: file.modified, now: now)
                    || registries[session.profile.id]?.contains(session.sessionID) == true
                rebuilt.append(session)
            }
        }
        let missing = await indexer.missingFolders(among: Set(rebuilt.map(\.folder)))
        for index in rebuilt.indices {
            rebuilt[index].folderExists = !missing.contains(rebuilt[index].folder)
            // Metadata may have been edited while the folders were checked.
            rebuilt[index].metadata = metadata[rebuilt[index].id] ?? SessionMetadata()
        }
        rebuilt.sort { ($0.lastActivity, $0.id) > ($1.lastActivity, $1.id) }
        if rebuilt != sessions { sessions = rebuilt }
    }

    // MARK: Changes made by the user

    func updateMetadata(of sessionKey: String, _ change: (inout SessionMetadata) -> Void) {
        var updated = metadata[sessionKey] ?? SessionMetadata()
        change(&updated)
        do {
            try store.save(updated, for: sessionKey)
        } catch {
            problem = "Could not save your change: \(error.localizedDescription)"
            return
        }
        let folderChanged = metadata[sessionKey]?.locatedFolder != updated.locatedFolder
        metadata[sessionKey] = updated
        if let index = sessions.firstIndex(where: { $0.id == sessionKey }) { sessions[index].metadata = updated }
        if folderChanged { recheck() }
    }

    func save(_ newProfiles: [Profile]) {
        guard newProfiles != profiles else { return }
        do {
            try store.save(newProfiles)
        } catch {
            problem = "Could not save the profiles: \(error.localizedDescription)"
            return
        }
        profiles = newProfiles
        watchProfiles()
    }
}
