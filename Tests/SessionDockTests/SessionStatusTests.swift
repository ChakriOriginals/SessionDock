import Foundation
import Testing
@testable import SessionDock

private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite struct SessionStatusTests {
    private func register(_ id: String, pid: Int32, startedAt: Date, in configDir: URL) throws {
        let folder = configDir.appending(path: "sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let json = #"{"pid":\#(pid),"sessionId":"\#(id)","startedAt":\#(Int(startedAt.timeIntervalSince1970 * 1000))}"#
        try Data(json.utf8).write(to: folder.appending(path: "\(id).json"))
    }

    @Test func findsOnlySessionsWhoseProcessIsReallyRunning() throws {
        let configDir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: configDir) }
        let me = ProcessInfo.processInfo.processIdentifier
        try register("running", pid: me, startedAt: .now, in: configDir)
        try register("reused-pid", pid: me, startedAt: .now.addingTimeInterval(-86_400 * 365), in: configDir)
        try register("dead", pid: 99_999_999, startedAt: .now, in: configDir)
        try Data("broken".utf8).write(to: configDir.appending(path: "sessions/bad.json"))
        try Data("secret".utf8).write(to: configDir.appending(path: "sessions/1.abc.key"))

        #expect(LiveSessions.ids(configDir: configDir.path) == ["running"])
    }

    @Test func reportsAMissingRegistry() throws {
        let configDir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: configDir) }
        #expect(LiveSessions.ids(configDir: configDir.path) == nil)
    }

    @Test func registryDecidesWhetherASessionIsLive() {
        let now = Date.now
        #expect(LiveSessions.isLive("a", registry: ["a"], modified: .distantPast, now: now))
        #expect(!LiveSessions.isLive("a", registry: [], modified: now, now: now), "Idle as soon as the process ends")
    }

    @Test func recentChangesDecideOnlyWithoutARegistry() {
        let now = Date.now
        #expect(LiveSessions.isLive("a", registry: nil, modified: now.addingTimeInterval(-29), now: now))
        #expect(!LiveSessions.isLive("a", registry: nil, modified: now.addingTimeInterval(-31), now: now))
    }
}
