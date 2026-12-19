import AppKit

enum TerminalApp: String, CaseIterable, Identifiable, Sendable {
    case terminal = "com.apple.Terminal"
    case iterm = "com.googlecode.iterm2"

    var id: String { rawValue }

    var name: String {
        switch self {
        case .terminal: "Terminal"
        case .iterm: "iTerm2"
        }
    }

    static var installed: [TerminalApp] {
        allCases.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.rawValue) != nil }
    }

    /// Both open a new window with a login shell and type the command, so aliases and functions work.
    var script: String {
        switch self {
        case .terminal: """
            on run argv
                tell application id "com.apple.Terminal"
                    do script (item 1 of argv)
                    activate
                end tell
            end run
            """
        case .iterm: """
            on run argv
                tell application id "com.googlecode.iterm2"
                    set newWindow to (create window with default profile)
                    tell current session of newWindow to write text (item 1 of argv)
                    activate
                end tell
            end run
            """
        }
    }

    /// Opens a window and runs one line made by `LaunchCommand`.
    func run(_ line: String) async throws {
        let process = Process()
        let errors = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = ["-e", script, line]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            process.terminationHandler = { _ in done.resume() }
            do { try process.run() } catch { done.resume(throwing: error) }
        }
        guard process.terminationStatus == 0 else {
            let output = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw TerminalError(output: output, app: self)
        }
    }
}

enum TerminalError: LocalizedError, Equatable {
    case automationDenied(TerminalApp)
    case failed(TerminalApp, String)

    init(output: String, app: TerminalApp) {
        self = output.contains("(-1743)")
            ? .automationDenied(app)
            : .failed(app, output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var errorDescription: String? {
        switch self {
        case .automationDenied(let app):
            "SessionDock is not allowed to open \(app.name) windows. In System Settings, go to Privacy & Security > Automation and turn on \(app.name) under SessionDock, then try again."
        case .failed(let app, let output):
            "\(app.name) could not be opened. \(output)"
        }
    }
}
