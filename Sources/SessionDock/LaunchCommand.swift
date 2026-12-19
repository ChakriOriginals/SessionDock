import Foundation

enum LaunchError: LocalizedError, Equatable {
    case missingFolder(String)
    case unsafeFolder(String)
    case invalidSessionID
    case invalidCommand(String)

    var errorDescription: String? {
        switch self {
        case .missingFolder(let path): "The folder “\(path)” no longer exists."
        case .unsafeFolder: "The folder name contains a line break or control character, so it can't be typed into a terminal safely."
        case .invalidSessionID: "This file's name is not a valid session ID."
        case .invalidCommand(let command): "“\(command)” is not a usable launch command. Use a command name with plain arguments, without shell syntax."
        }
    }
}

/// Builds the one line that is typed into the terminal.
///
/// It must be a string because aliases and shell functions only exist inside an interactive shell.
/// Nothing reaches that string without being quoted (folder) or strictly checked (id, command).
enum LaunchCommand {
    /// `transcript` is needed only if the file is outside the command's own config folder, where Claude
    /// Code can't find it by id.
    static func resume(sessionID: String, command: String, folder: String, transcript: String? = nil) throws -> String {
        guard UUID(uuidString: sessionID) != nil else { throw LaunchError.invalidSessionID }
        if let transcript { try refuseControlCharacters(in: transcript) }
        return try newSession(command: command, folder: folder) + " --resume \(transcript.map(quoted) ?? sessionID)"
    }

    static func newSession(command: String, folder: String) throws -> String {
        guard isPlain(command: command) else { throw LaunchError.invalidCommand(command) }
        guard folder.hasPrefix("/"), folderExists(folder) else { throw LaunchError.missingFolder(folder) }
        try refuseControlCharacters(in: folder)
        // `&&` means a failed `cd` never starts Claude in the wrong folder.
        return "cd -- \(quoted(folder)) && \(command)"
    }

    /// Words separated by single spaces, with no character that a shell treats specially.
    static func isPlain(command: String) -> Bool {
        command.wholeMatch(of: /[A-Za-z0-9_.\/~+:@%=,-]+( [A-Za-z0-9_.\/~+:@%=,-]+)*/) != nil
    }

    static func folderExists(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private static func refuseControlCharacters(in path: String) throws {
        guard !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            throw LaunchError.unsafeFolder(path)
        }
    }

    private static func quoted(_ text: String) -> String {
        "'" + text.replacing("'", with: #"'\''"#) + "'"
    }
}
