import CryptoKit
import Foundation
import Testing
@testable import SessionDock

/// A throwaway Claude config dir and SessionDock database.
private struct Sandbox {
    let root: URL
    let configDir: String
    let store: Store

    init() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder.appending(path: "config/projects"), withIntermediateDirectories: true)
        let profile = Profile(name: "Test", command: "claude", configDir: folder.appending(path: "config").path, color: .blue)
        configDir = profile.resolvedConfigDir
        root = URL(filePath: configDir).deletingLastPathComponent()
        store = try Store(folder: root.appending(path: "db"))
        try store.save([profile])
    }

    func path(_ id: String, project: String = "-tmp") -> String { "\(configDir)/projects/\(project)/\(id).jsonl" }

    @discardableResult
    func append(_ text: String, to id: String, project: String = "-tmp") throws -> String {
        let path = path(id, project: project)
        let folder = URL(filePath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        let handle = try #require(FileHandle(forWritingAtPath: path))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((#"{"type":"user","cwd":"/tmp","message":{"content":"\#(text)"}}"# + "\n").utf8))
        try handle.close()
        return path
    }

    func setRunning(_ id: String, _ isRunning: Bool) throws {
        let folder = URL(filePath: configDir).appending(path: "sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "\(id).json")
        guard isRunning else { return try FileManager.default.removeItem(at: file) }
        let pid = ProcessInfo.processInfo.processIdentifier
        let now = Int(Date.now.timeIntervalSince1970 * 1000)
        try Data(#"{"pid":\#(pid),"sessionId":"\#(id)","startedAt":\#(now)}"#.utf8).write(to: file)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Suite struct IndexerTests {
    @Test func findsSessionsButNotSubagentFiles() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let path = try sandbox.append("Hello", to: "a")
        try sandbox.append("Agent", to: "agent-1", project: "-tmp/a/subagents")

        let files = try await Indexer(store: sandbox.store).scan(configDirs: [sandbox.configDir])
        #expect(files.map(\.path) == [path])
        #expect(files.first?.transcript.title == "Hello")
    }

    @Test func parsesOnlyNewBytesAndSurvivesRestart() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let path = try sandbox.append("One", to: "a")
        _ = try await Indexer(store: sandbox.store).scan(configDirs: [sandbox.configDir])

        // Damage the part that was already parsed, keeping its length. Only a full reparse would notice.
        let handle = try #require(FileHandle(forWritingAtPath: path))
        try handle.write(contentsOf: Data("xxxxx".utf8))
        try handle.close()
        try sandbox.append("Two", to: "a")

        let files = try await Indexer(store: sandbox.store).scan(configDirs: [sandbox.configDir])
        #expect(files.first?.transcript.messageCount == 2)
        #expect(files.first?.transcript.title == "One")
    }

    @Test func reparsesAReplacedFile() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let path = try sandbox.append("Old", to: "a")
        let indexer = Indexer(store: sandbox.store)
        _ = try await indexer.scan(configDirs: [sandbox.configDir])

        let line = #"{"type":"user","message":{"content":"New and longer than the one before it, to be sure"}}"# + "\n"
        try Data(line.utf8).write(to: URL(filePath: path), options: .atomic)
        let change = try await indexer.update(paths: [path])
        #expect(change.updated.first?.transcript.title == "New and longer than the one before it, to be sure")
    }

    @Test func reportsDeletedFiles() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let path = try sandbox.append("Hello", to: "a")
        let indexer = Indexer(store: sandbox.store)
        _ = try await indexer.scan(configDirs: [sandbox.configDir])
        try FileManager.default.removeItem(atPath: path)

        #expect(try await indexer.update(paths: [path]).removed == [path])
        #expect(try sandbox.store.cache().isEmpty)
    }

    @Test func indexesAThousandSessionsWithoutChangingThem() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        for number in 0..<1_000 {
            for _ in 0..<20 { try sandbox.append("Message", to: "s\(number)", project: "-p\(number % 40)") }
        }
        let before = try checksum(of: sandbox)

        let clock = ContinuousClock()
        var counts: [Int] = []
        let first = try await clock.measure {
            counts.append(try await Indexer(store: sandbox.store).scan(configDirs: [sandbox.configDir]).count)
        }
        let second = try await clock.measure {
            counts.append(try await Indexer(store: sandbox.store).scan(configDirs: [sandbox.configDir]).count)
        }
        #expect(counts == [1_000, 1_000])
        #expect(first < .seconds(5))
        #expect(second < .seconds(1))
        #expect(try checksum(of: sandbox) == before)
    }

    private func checksum(of sandbox: Sandbox) throws -> String {
        var hash = SHA256()
        let files = FileManager.default.enumerator(atPath: sandbox.configDir)?.compactMap { $0 as? String }.sorted() ?? []
        for file in files {
            hash.update(data: Data(file.utf8))
            hash.update(data: (try? Data(contentsOf: URL(filePath: "\(sandbox.configDir)/\(file)"))) ?? Data())
        }
        return hash.finalize().description
    }
}

@MainActor
@Suite struct AppModelTests {
    private func makeModel(_ sandbox: Sandbox) throws -> AppModel {
        let defaults = try #require(UserDefaults(suiteName: "SessionDockTests.\(UUID().uuidString)"))
        return try AppModel(store: sandbox.store, defaults: defaults)
    }

    /// Waits for FSEvents to bring the model to a state. No refresh is ever requested.
    private func eventually(_ condition: () -> Bool) async throws -> Duration {
        let start = ContinuousClock.now
        while !condition(), start.duration(to: .now) < .seconds(8) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(condition())
        return start.duration(to: .now)
    }

    @Test func rowFollowsASessionFromStartToQuit() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let model = try makeModel(sandbox)
        model.start()

        try sandbox.setRunning("a", true)
        try sandbox.append("Hello", to: "a")
        _ = try await eventually { model.sessions.first?.status == .live && model.sessions.first?.messageCount == 1 }

        try sandbox.append("Again", to: "a")
        try sandbox.setRunning("a", false)
        let delay = try await eventually { model.sessions.first?.status == .idle && model.sessions.first?.messageCount == 2 }
        #expect(delay < .seconds(2))

        try FileManager.default.removeItem(atPath: sandbox.path("a"))
        _ = try await eventually { model.sessions.isEmpty }
    }

    /// SessionDock may be opened before Claude Code has ever run.
    @Test func findsTheFirstSessionInAConfigFolderThatDidNotExist() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        try FileManager.default.removeItem(atPath: sandbox.configDir)
        let model = try makeModel(sandbox)
        model.start()
        try await Task.sleep(for: .seconds(1))
        #expect(model.sessions.isEmpty)

        try sandbox.append("Hello", to: "a")
        _ = try await eventually { model.sessions.count == 1 }
    }

    @Test func metadataStaysOnTheRightSession() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.append("One", to: "a")
        try sandbox.append("Two", to: "b")
        let model = try makeModel(sandbox)
        model.start()
        _ = try await eventually { model.sessions.count == 2 }

        let target = try #require(model.sessions.first { $0.sessionID == "b" })
        model.updateMetadata(of: target.id) { $0.alias = "Renamed"; $0.isPinned = true }
        #expect(model.sessions.first { $0.sessionID == "b" }?.title == "Renamed")
        #expect(model.sessions.first { $0.sessionID == "a" }?.title == "One")

        let reopened = try makeModel(sandbox)
        reopened.start()
        _ = try await eventually { reopened.sessions.first { $0.sessionID == "b" }?.metadata.isPinned == true }
    }

    @Test func missingFolderIsReportedAndCanBeLocated() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let path = try sandbox.append("Hi", to: "a")
        let text = try String(contentsOfFile: path, encoding: .utf8).replacing("/tmp", with: "/gone/away")
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        let model = try makeModel(sandbox)
        model.start()
        _ = try await eventually { model.sessions.first?.status == .missingFolder }

        let id = try #require(model.sessions.first?.id)
        model.updateMetadata(of: id) { $0.locatedFolder = "/tmp" }
        _ = try await eventually { model.sessions.first?.folderExists == true }
        #expect(model.sessions.first?.folder == "/tmp")
    }

    @Test func ignoredFoldersAndDesktopSessionsCanBeHidden() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        try sandbox.append("Terminal", to: "a")
        let path = try sandbox.append("Desktop", to: "b")
        let text = try String(contentsOfFile: path, encoding: .utf8)
            .replacing(#""type":"user""#, with: #""type":"user","entrypoint":"claude-desktop""#)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        let model = try makeModel(sandbox)
        model.start()
        _ = try await eventually { model.sessions.count == 2 }

        #expect(model.visibleSessions.count == 2, "Nothing is hidden until the user asks for it")
        #expect(model.hiddenCount == 0)
        model.showsAllSources = false
        #expect(model.visibleSessions.map(\.sessionID) == ["a"])
        #expect(model.hiddenCount == 1)
        model.showsAllSources = true
        model.ignoredFolders = ["/tm"]
        #expect(model.visibleSessions.count == 2, "Only whole folder names match")
        model.ignoredFolders = ["/tmp"]
        #expect(model.visibleSessions.isEmpty)
    }

    /// A wrapper may keep its sessions in `~/.claude`. Resuming those with `claude` would send them to Anthropic.
    @Test func sessionBelongsToTheProfileThatRunsItsModel() async throws {
        let sandbox = try Sandbox()
        defer { sandbox.remove() }
        let home = try #require(try sandbox.store.profiles().first)
        let wrapperDir = sandbox.root.appending(path: "wrapper").path
        let wrapper = Profile(
            name: "Work", command: "claude-work", configDir: wrapperDir, color: .red, models: "model-a, model-b")
        try sandbox.store.save([home, wrapper])
        try sandbox.append("Anthropic", to: "a")
        for (id, modelName) in [("b", "model-b"), ("c", "unknown-model")] {
            let path = try sandbox.append("Other", to: id)
            let reply = #"{"type":"assistant","message":{"model":"\#(modelName)","content":[{"type":"text","text":"Hi"}]}}"#
            let text = try String(contentsOfFile: path, encoding: .utf8) + reply + "\n"
            try text.write(toFile: path, atomically: true, encoding: .utf8)
        }
        let model = try makeModel(sandbox)
        model.start()
        _ = try await eventually { model.sessions.count == 3 }

        let byID = Dictionary(uniqueKeysWithValues: model.sessions.map { ($0.sessionID, $0) })
        #expect(byID["a"]?.profile.id == home.id)
        #expect(byID["a"]?.unclaimedModel == nil)
        #expect(byID["b"]?.profile.id == wrapper.id)
        #expect(byID["b"]?.unclaimedModel == nil)
        #expect(byID["b"]?.id == "\(home.id)/b", "Names and notes saved before must still be found")
        #expect(byID["c"]?.profile.id == home.id)
        #expect(byID["c"]?.unclaimedModel == "unknown-model")

        // Someone who runs `claude` through a gateway can list the model there and is not asked again.
        var gateway = home
        gateway.models = "unknown-model"
        model.save([gateway, wrapper])
        _ = try await eventually { model.sessions.first { $0.sessionID == "c" }?.unclaimedModel == nil }

        // Resumed by the wrapper, the session is listed as running in the wrapper's folder.
        try FileManager.default.createDirectory(atPath: wrapperDir + "/sessions", withIntermediateDirectories: true)
        try sandbox.setRunning("b", true)
        try FileManager.default.moveItem(
            atPath: sandbox.configDir + "/sessions/b.json", toPath: wrapperDir + "/sessions/b.json")
        model.recheck()
        _ = try await eventually { model.sessions.first { $0.sessionID == "b" }?.isLive == true }
    }
}
