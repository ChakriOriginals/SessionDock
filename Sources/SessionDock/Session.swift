import Foundation

enum ProfileColor: String, Codable, CaseIterable, Sendable {
    case blue, orange, green, pink, purple, teal, red, gray
}

/// One Claude Code account: the command that starts it and the folder where it keeps its sessions.
struct Profile: Codable, Identifiable, Hashable, Sendable {
    var id = UUID().uuidString
    var name: String
    var command: String
    var configDir: String
    var color: ProfileColor
    var isEnabled = true
    /// Models that only this command runs, separated by commas. Tells its sessions apart from those of `claude`
    /// when both were saved in the same config folder.
    var models = ""

    static let standard = Profile(
        id: "claude", name: "Claude", command: "claude", configDir: "~/.claude", color: .orange)

    func runs(model: String) -> Bool {
        models.split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == model }
    }

    /// The plain command talks to Anthropic, so a session with another model was started by some wrapper.
    var isPlainClaude: Bool {
        command.split(separator: " ").first?.split(separator: "/").last == "claude"
    }

    /// Absolute and free of symlinks, so it can be compared with the paths FSEvents reports.
    var resolvedConfigDir: String {
        let path = NSString(string: configDir).expandingTildeInPath
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }
}

/// What the user adds to a session. Stored only in SessionDock's database.
struct SessionMetadata: Codable, Equatable, Sendable {
    var isPinned = false
    var isArchived = false
    var alias = ""
    var tags: [String] = []
    var notes = ""
    /// Chosen by the user when the original folder is gone.
    var locatedFolder: String?
}

/// A parsed transcript and the file details that tell whether it is still current.
struct CachedFile: Codable, Equatable, Sendable {
    var path: String
    var modified: Date
    var size: Int
    var inode: Int
    var transcript: Transcript
}

enum SessionStatus: String, Sendable {
    case live = "Live"
    case idle = "Idle"
    case missingFolder = "Missing folder"
}

/// One row of the dashboard.
struct Session: Identifiable, Equatable, Sendable {
    /// The profile that resumes the session.
    let profile: Profile
    /// The profile whose config folder holds the transcript. Usually the same one.
    let home: Profile
    let file: CachedFile
    var metadata = SessionMetadata()
    var isLive = false
    var folderExists = true

    init(home: Profile, file: CachedFile, among profiles: [Profile]) {
        self.home = home
        self.file = file
        let owner = file.transcript.otherModel.flatMap { model in profiles.first { $0.runs(model: model) } }
        profile = home.isPlainClaude ? owner ?? home : home
    }

    /// Set if the session used a model that `claude` can't have run and no profile claims.
    var unclaimedModel: String? {
        guard profile.isPlainClaude, let model = file.transcript.otherModel, !profile.runs(model: model) else { return nil }
        return model
    }

    var id: String { "\(home.id)/\(sessionID)" }
    var sessionID: String { URL(filePath: file.path).deletingPathExtension().lastPathComponent }
    var title: String { metadata.alias.isEmpty ? file.transcript.title : metadata.alias }
    var folder: String { metadata.locatedFolder ?? file.transcript.cwd ?? "" }
    var branch: String { file.transcript.gitBranch ?? "" }
    var created: Date { file.transcript.created ?? file.modified }
    var lastActivity: Date { file.transcript.lastActivity ?? file.modified }
    var messageCount: Int { file.transcript.messageCount }
    var status: SessionStatus { folderExists ? (isLive ? .live : .idle) : .missingFolder }

    func matches(search: String) -> Bool {
        let fields = [title, file.transcript.title, folder, file.transcript.firstPrompt ?? "", metadata.notes]
            + metadata.tags
        return search.split(separator: " ").allSatisfy { word in
            fields.contains { $0.localizedStandardContains(word) }
        }
    }

    func isInside(anyOf folders: [String]) -> Bool {
        folders.contains { folder == $0 || folder.hasPrefix($0 + "/") }
    }
}

enum SidebarItem: Hashable {
    case all, pinned, archived
    case profile(String)
    case folder(String)

    /// Archived sessions appear only under Archived.
    func includes(_ session: Session) -> Bool {
        switch self {
        case .archived: session.metadata.isArchived
        case .all: !session.metadata.isArchived
        case .pinned: !session.metadata.isArchived && session.metadata.isPinned
        case .profile(let id): !session.metadata.isArchived && session.profile.id == id
        case .folder(let path): !session.metadata.isArchived && session.folder == path
        }
    }
}
