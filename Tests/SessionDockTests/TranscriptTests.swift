import Foundation
import Testing
@testable import SessionDock

private let appFolder = "-Users-alex-Code-Alex-s-App"

private func fixtureURL() throws -> URL {
    try #require(Bundle.module.url(forResource: "Fixtures/terminal-session", withExtension: "jsonl"))
}

/// Parses records given as JSON lines, as if they were one transcript file.
private func parse(_ lines: String..., folder: String = appFolder) -> Transcript {
    var transcript = Transcript()
    for line in lines { transcript.consume(line: Data(line.utf8), folderName: folder) }
    return transcript
}

private func prompt(_ text: String, extra: String = "") -> String {
    let encoded = String(decoding: try! JSONEncoder().encode(text), as: UTF8.self)
    return #"{"type":"user","message":{"role":"user","content":\#(encoded)}\#(extra)}"#
}

@Suite struct TranscriptTests {
    @Test func readsRealSessionAndSkipsBadLines() throws {
        var transcript = Transcript()
        try transcript.update(from: fixtureURL(), folderName: appFolder)

        #expect(transcript.cwd == "/Users/alex/Code/Alex's App")
        #expect(transcript.gitBranch == "main")
        #expect(transcript.title == "Fix the login bug")
        #expect(transcript.startedInTerminal)
        // 1 slash command + 3 prompts + 2 replies that contain text
        #expect(transcript.messageCount == 6)
        #expect(transcript.created == ISO8601DateFormatter().date(from: "2026-12-11T17:00:39Z")?.addingTimeInterval(0.125))
        #expect(try #require(transcript.lastActivity) > #require(transcript.created))
    }

    @Test func prefersTheCwdThatMatchesTheFolderName() {
        let transcript = parse(
            prompt("a", extra: #","cwd":"/somewhere/else""#),
            prompt("b", extra: #","cwd":"/Users/alex/Code/Alex's App""#),
            prompt("c", extra: #","cwd":"/Users/alex/Code/Alex's App/sub""#)
        )
        #expect(transcript.cwd == "/Users/alex/Code/Alex's App")
    }

    @Test func fallsBackToTheFirstCwd() {
        let transcript = parse(prompt("a", extra: #","cwd":"/one""#), prompt("b", extra: #","cwd":"/two""#))
        #expect(transcript.cwd == "/one")
    }

    @Test func titlePrefersCustomThenAutomaticThenPrompt() {
        let ai = #"{"type":"ai-title","aiTitle":"AI title"}"#
        let summary = #"{"type":"summary","summary":"Summary"}"#
        let custom = #"{"type":"custom-title","customTitle":"Mine"}"#
        #expect(parse(prompt("Hello")).title == "Hello")
        #expect(parse(prompt("Hello"), ai).title == "AI title")
        #expect(parse(prompt("Hello"), summary).title == "Summary")
        #expect(parse(custom, prompt("Hello"), ai).title == "Mine")
        #expect(parse().title == "Untitled session")
    }

    @Test func titleSkipsInjectedTextAndCommands() {
        let transcript = parse(
            prompt("Injected", extra: #","isMeta":true"#),
            prompt("<local-command-stdout>ok</local-command-stdout>"),
            prompt("<command-name>/model</command-name>\n<command-args>opus</command-args>"),
            prompt("<system-reminder>secret</system-reminder>\n<pasted_content id=\"1\">\n# Real request\n</pasted_content id=\"1\">")
        )
        #expect(transcript.title == "# Real request")
        #expect(transcript.messageCount == 2)
    }

    @Test func titleUsesACommandWhenThereIsNothingElse() {
        #expect(parse(prompt("<command-name>/review</command-name><command-args>the diff</command-args>")).title == "/review the diff")
    }

    @Test func longPromptIsTrimmedToOneShortLine() {
        let title = parse(prompt(String(repeating: "word ", count: 100))).title
        #expect(title.count <= 121)
        #expect(title.hasSuffix("…"))
    }

    @Test func ignoresSubagentMessagesAndCountsSplitRepliesOnce() {
        let reply = #"{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"Hi"}]}}"#
        let sidechain = #"{"type":"assistant","isSidechain":true,"message":{"id":"m2","content":[{"type":"text","text":"Hi"}]}}"#
        #expect(parse(reply, reply, sidechain).messageCount == 1)
    }

    @Test func apiErrorsAreNotReplies() {
        let error = #"{"type":"assistant","isApiErrorMessage":true,"message":{"id":"e","content":[{"type":"text","text":"Please run /login"}]}}"#
        #expect(parse(prompt("Hi"), error).messageCount == 1)
    }

    /// The server refused the conversation itself, for example because of a file in it, so every new message fails too.
    @Test func knowsWhetherTheConversationWasRejected() {
        func error(_ fields: String) -> String {
            #"{"type":"assistant","isApiErrorMessage":true,\#(fields),"message":{"id":"2","content":[{"type":"text","text":"API Error"}]}}"#
        }
        let reply = #"{"type":"assistant","message":{"id":"1","content":[{"type":"text","text":"Hi"}]}}"#
        let rejected = error(#""error":"unknown","apiErrorStatus":400"#)
        #expect(!parse(prompt("a"), reply).isRejected)
        #expect(parse(prompt("a"), reply, prompt("b"), rejected).isRejected)
        #expect(parse(prompt("a"), rejected, prompt("again")).isRejected)
        #expect(!parse(prompt("a"), rejected, prompt("again"), reply).isRejected)
        #expect(parse(prompt("a"), error(#""error":"invalid_request""#)).isRejected)
        #expect(!parse(prompt("a"), reply, error(#""isSidechain":true,"apiErrorStatus":400"#)).isRejected)
        // These go away without changing the conversation.
        #expect(!parse(prompt("a"), error(#""error":"rate_limit","apiErrorStatus":429"#)).isRejected)
        #expect(!parse(prompt("a"), error(#""error":"authentication_failed""#)).isRejected)
    }

    @Test func desktopSessionIsNotATerminalSession() {
        #expect(!parse(prompt("a", extra: #","entrypoint":"claude-desktop""#)).startedInTerminal)
        #expect(parse(prompt("a")).startedInTerminal, "Unknown origin must stay visible")
    }

    @Test func appendedLinesContinueWhereParsingStopped() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).jsonl")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data((prompt("one") + "\n" + prompt("half")).utf8).write(to: url)

        var transcript = Transcript()
        try transcript.update(from: url, folderName: appFolder)
        #expect(transcript.messageCount == 1, "An unfinished last line waits for its newline")

        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(("\n" + prompt("three") + "\n").utf8))
        try handle.close()
        try transcript.update(from: url, folderName: appFolder)
        #expect(transcript.messageCount == 3)
        #expect(transcript.title == "one")
    }

    @Test func previewReturnsTheLastMessagesInOrder() throws {
        let messages = try Transcript.preview(of: fixtureURL(), limit: 3)
        #expect(messages.map(\.isUser) == [true, false, true])
        #expect(messages.allSatisfy { !$0.text.isEmpty })
    }
}
