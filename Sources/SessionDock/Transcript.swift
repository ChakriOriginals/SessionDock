import Foundation

/// What SessionDock knows about one session, built record by record from its `.jsonl` file.
///
/// The format is undocumented, so every field is optional and anything unexpected is skipped.
/// The value is saved between runs, which lets `update` read only the bytes added since last time.
struct Transcript: Codable, Equatable, Sendable {
    /// Bytes already parsed. Always just after a newline.
    private(set) var offset: UInt64 = 0
    private(set) var cwd: String?
    private(set) var gitBranch: String?
    private(set) var created: Date?
    private(set) var lastActivity: Date?
    private(set) var messageCount = 0
    private(set) var firstPrompt: String?
    /// The first model that answered and is not one of Anthropic's. Set when a wrapper such as `claude-work` ran it.
    private(set) var otherModel: String?

    /// The server refused the whole conversation, so any new message fails the same way. Limits and expired logins don't count.
    private(set) var isRejected = false

    private var cwdMatchesFolder = false
    private var customTitle: String?
    private var automaticTitle: String?
    private var firstCommand: String?
    private var lastReplyID: String?
    private var entrypoints: Set<String> = []

    var title: String {
        customTitle ?? automaticTitle ?? firstPrompt ?? firstCommand ?? "Untitled session"
    }

    /// Sessions with no recorded origin count as terminal sessions, so they are never hidden by mistake.
    var startedInTerminal: Bool {
        entrypoints.isEmpty || entrypoints.contains("cli")
    }

    var source: String {
        if startedInTerminal { return "Terminal" }
        return entrypoints.contains("claude-desktop") ? "Desktop" : "Headless"
    }

    /// Parses everything after `offset`. A last line without a newline is left for the next call,
    /// because Claude may still be writing it.
    mutating func update(from url: URL, folderName: String) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        try file.seek(toOffset: offset)

        var pending = Data()
        var reachedEnd = false
        while !reachedEnd {
            try autoreleasepool {
                guard let chunk = try file.read(upToCount: 4 << 20), !chunk.isEmpty else {
                    reachedEnd = true
                    return
                }
                pending.append(chunk)
                guard let newline = pending.lastIndex(of: UInt8(ascii: "\n")) else { return }
                for line in pending[..<newline].split(separator: UInt8(ascii: "\n")) {
                    consume(line: line, folderName: folderName)
                }
                offset += UInt64(newline + 1 - pending.startIndex)
                pending = Data(pending[(newline + 1)...])
            }
        }
    }

    mutating func consume(line: Data, folderName: String) {
        guard let record = Self.record(from: line) else { return }

        if let entrypoint = record["entrypoint"] as? String { entrypoints.insert(entrypoint) }
        if let path = record["cwd"] as? String { noteCwd(path, folderName: folderName) }
        if let branch = record["gitBranch"] as? String, !branch.isEmpty { gitBranch = branch }

        switch record["type"] as? String {
        case "custom-title": customTitle = Self.oneLine(record["customTitle"])
        case "ai-title": automaticTitle = Self.oneLine(record["aiTitle"]) ?? automaticTitle
        case "summary": automaticTitle = Self.oneLine(record["summary"]) ?? automaticTitle
        case "user", "assistant": noteMessage(record)
        default: break
        }
    }

    /// `cwd` changes when Claude runs `cd`. The session belongs to the folder its transcript is filed under.
    private mutating func noteCwd(_ path: String, folderName: String) {
        guard !cwdMatchesFolder else { return }
        cwdMatchesFolder = Self.encodedFolderName(for: path) == folderName
        if cwdMatchesFolder || cwd == nil { cwd = path }
    }

    private mutating func noteMessage(_ record: [String: Any]) {
        if let text = record["timestamp"] as? String,
           let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
            created = min(created ?? date, date)
            lastActivity = max(lastActivity ?? date, date)
        }
        if otherModel == nil, let model = (record["message"] as? [String: Any])?["model"] as? String,
           !model.contains("claude"), model != "<synthetic>" {
            otherModel = model
        }
        if record["type"] as? String == "assistant", record["isSidechain"] as? Bool != true {
            isRejected = record["isApiErrorMessage"] as? Bool == true
                && (record["error"] as? String == "invalid_request" || [400, 413].contains(record["apiErrorStatus"] as? Int))
        }
        guard let message = Self.message(in: record) else { return }

        if message.isUser {
            messageCount += 1
            if message.text.hasPrefix("/") {
                firstCommand = firstCommand ?? Self.oneLine(message.text)
            } else {
                firstPrompt = firstPrompt ?? Self.oneLine(message.text)
            }
        } else {
            // One reply is written as several records that share an id.
            let id = (record["message"] as? [String: Any])?["id"] as? String
            if id == nil || id != lastReplyID { messageCount += 1 }
            lastReplyID = id
        }
    }
}

// MARK: - Reading records

extension Transcript {
    struct Message: Equatable, Sendable {
        let isUser: Bool
        let text: String
    }

    /// The last visible messages, read backwards from the end so that huge files open quickly.
    static func preview(of url: URL, limit: Int) throws -> [Message] {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        var window: UInt64 = 1 << 20
        while true {
            let start = size > window ? size - window : 0
            try file.seek(toOffset: start)
            var lines = (try file.readToEnd() ?? Data()).split(separator: UInt8(ascii: "\n"))
            if start > 0, !lines.isEmpty { lines.removeFirst() }  // probably cut in half
            let messages = lines.compactMap { record(from: $0).flatMap(message(in:)) }
            if messages.count >= limit || start == 0 { return Array(messages.suffix(limit)) }
            window *= 4
        }
    }

    static func encodedFolderName(for path: String) -> String {
        String(path.utf16.map { unit in
            let isPlain = (48...57).contains(unit) || (65...90).contains(unit) || (97...122).contains(unit)
            return isPlain ? Character(UnicodeScalar(UInt8(unit))) : "-"
        })
    }

    private static func record(from line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }

    /// The visible text of a user or assistant record, or nil for tool traffic, injected text and errors.
    private static func message(in record: [String: Any]) -> Message? {
        guard let type = record["type"] as? String, type == "user" || type == "assistant",
              record["isSidechain"] as? Bool != true,
              record["isMeta"] as? Bool != true,
              record["isCompactSummary"] as? Bool != true,
              record["isApiErrorMessage"] as? Bool != true,
              let content = (record["message"] as? [String: Any])?["content"]
        else { return nil }

        let raw: String
        if let text = content as? String {
            raw = text
        } else if let blocks = content as? [Any] {
            raw = blocks
                .compactMap { $0 as? [String: Any] }
                .filter { $0["type"] as? String == "text" }
                .compactMap { $0["text"] as? String }
                .joined(separator: "\n")
        } else {
            return nil
        }
        let isUser = type == "user"
        let text = isUser ? promptText(raw) : raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : Message(isUser: isUser, text: text)
    }

    /// Removes the markup Claude Code wraps around what the user typed.
    private static func promptText(_ raw: String) -> String {
        if let name = raw.firstMatch(of: /<command-name>(.*?)<\/command-name>/.dotMatchesNewlines()) {
            let arguments = raw.firstMatch(of: /<command-args>(.*?)<\/command-args>/.dotMatchesNewlines())
            return "\(name.1) \(arguments?.1 ?? "")".trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if raw.hasPrefix("<local-command-") || raw.hasPrefix("[Request interrupted") { return "" }
        return raw
            .replacing(/<system-reminder>.*?<\/system-reminder>/.dotMatchesNewlines(), with: "")
            .replacing(/<\/?pasted_content[^>]*>/, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The first line of a title, kept short enough for one row.
    private static func oneLine(_ value: Any?) -> String? {
        guard let text = value as? String,
              let line = text.split(whereSeparator: \.isNewline)
                  .map({ $0.trimmingCharacters(in: .whitespaces) })
                  .first(where: { !$0.isEmpty })
        else { return nil }
        return line.count > 120 ? line.prefix(120) + "…" : line
    }
}
