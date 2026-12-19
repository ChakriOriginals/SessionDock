import Foundation
import Testing
@testable import SessionDock

private let sessionID = "11111111-2222-4333-8444-555555555555"

@Suite struct LaunchCommandTests {
    @Test func buildsTheResumeCommand() throws {
        let line = try LaunchCommand.resume(sessionID: sessionID, command: "claude-work", folder: "/tmp")
        #expect(line == "cd -- '/tmp' && claude-work --resume \(sessionID)")
    }

    /// `--resume <id>` only finds sessions in the command's own config folder. A full path works from any.
    @Test func resumesATranscriptFromAnotherConfigFolderByPath() throws {
        let path = "/Users/o'neil/.claude/projects/-tmp/\(sessionID).jsonl"
        let line = try LaunchCommand.resume(
            sessionID: sessionID, command: "claude-work", folder: "/tmp", transcript: path)
        #expect(line == #"cd -- '/tmp' && claude-work --resume '/Users/o'\''neil/.claude/projects/-tmp/\#(sessionID).jsonl'"#)
        #expect(throws: LaunchError.unsafeFolder("/a\nb")) {
            try LaunchCommand.resume(sessionID: sessionID, command: "claude-work", folder: "/tmp", transcript: "/a\nb")
        }
    }

    @Test func buildsTheNewSessionCommand() throws {
        #expect(try LaunchCommand.newSession(command: "claude", folder: "/tmp") == "cd -- '/tmp' && claude")
    }

    /// Runs the real line in a real shell, with a command that prints where it ended up and what it received.
    @Test(arguments: [
        "plain", "with space", "Alex's App", #"quote " back\slash"#, "$(touch pwned) `id` $HOME",
        "; echo pwned #", "日本語 é 🚀", "-rf", "!!", "*?[a]",
    ])
    func folderNamesSurviveARealShell(name: String) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let folder = root.appending(path: name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let line = try LaunchCommand.resume(sessionID: sessionID, command: "show", folder: folder.path)
        let shell = Process()
        let output = Pipe()
        shell.executableURL = URL(filePath: "/bin/zsh")
        shell.arguments = ["-f", "-c", #"show() { print -r -- "$(/usr/bin/stat -f %i .)|$*" }; "# + line]
        shell.standardOutput = output
        try shell.run()
        shell.waitUntilExit()

        let inode = try #require(FileManager.default.attributesOfItem(atPath: folder.path)[.systemFileNumber] as? Int)
        let printed = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(printed == "\(inode)|--resume \(sessionID)\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test(arguments: ["", "abc", "\(sessionID); id", "--help", "$(id)"])
    func refusesSessionIDsThatAreNotUUIDs(id: String) {
        #expect(throws: LaunchError.invalidSessionID) {
            try LaunchCommand.resume(sessionID: id, command: "claude", folder: "/tmp")
        }
    }

    @Test(arguments: ["", " ", "claude; id", "claude && id", "$(id)", "claude | tee x", "a\nb", "claude > x", "`id`"])
    func refusesCommandsWithShellSyntax(command: String) {
        #expect(throws: LaunchError.invalidCommand(command)) {
            try LaunchCommand.newSession(command: command, folder: "/tmp")
        }
    }

    @Test func allowsCommandsWithPlainArguments() throws {
        #expect(try LaunchCommand.newSession(command: "~/bin/claude --model opus-5.5", folder: "/tmp")
            .hasSuffix("&& ~/bin/claude --model opus-5.5"))
    }

    @Test func refusesAMissingFolder() {
        let missing = "/tmp/\(UUID().uuidString)"
        #expect(throws: LaunchError.missingFolder(missing)) {
            try LaunchCommand.resume(sessionID: sessionID, command: "claude", folder: missing)
        }
    }

    @Test func refusesAFileOrARelativePath() {
        #expect(throws: LaunchError.missingFolder("/etc/hosts")) {
            try LaunchCommand.newSession(command: "claude", folder: "/etc/hosts")
        }
        #expect(throws: LaunchError.missingFolder("Sources")) {
            try LaunchCommand.newSession(command: "claude", folder: "Sources")
        }
    }

    /// The line is typed into a terminal, where a newline or escape character acts as a key press.
    @Test func refusesControlCharactersInFolderNames() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)\nid").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        #expect(throws: LaunchError.unsafeFolder(folder)) {
            try LaunchCommand.newSession(command: "claude", folder: folder)
        }
    }
}
