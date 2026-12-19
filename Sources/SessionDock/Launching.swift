import AppKit

/// Opening sessions, with the questions that may come first. Uses app-wide alerts because
/// a launch can start from the menu bar while no window is open.
extension AppModel {
    func resume(_ session: Session) {
        guard LaunchCommand.folderExists(session.folder) else { return offerToLocateFolder(of: session) }
        if session.isLive {
            let choice = ask(
                "This session is already open",
                "“\(session.title)” is running in another window. Two copies can mix up the conversation.",
                buttons: ["Cancel", "Open Anyway"])
            guard choice == 1 else { return }
        }
        if let unclaimed = session.unclaimedModel {
            let choice = ask(
                "This session may not belong to “\(session.profile.command)”",
                "It used the model “\(unclaimed)”, which no enabled profile lists. Resuming with "
                    + "“\(session.profile.command)” may send the whole conversation to Anthropic. To avoid that, add "
                    + "the model to the right profile in Settings > Profiles.",
                buttons: ["Cancel", "Resume Anyway"])
            guard choice == 1 else { return }
        }
        launch {
            try LaunchCommand.resume(
                sessionID: session.sessionID, command: session.profile.command, folder: session.folder,
                transcript: session.profile.id == session.home.id ? nil : session.file.path)
        }
    }

    func startSession(profile: Profile, folder: String) {
        launch { try LaunchCommand.newSession(command: profile.command, folder: folder) }
    }

    func offerToLocateFolder(of session: Session) {
        let choice = ask(
            "The folder of this session is missing",
            "“\(session.folder)” was moved or deleted. Nothing was started. If you moved it, choose where it is now.",
            buttons: ["Locate Folder…", "Cancel"])
        guard choice == 0, let folder = Self.chooseFolder(message: "Where is this project now?") else { return }
        updateMetadata(of: session.id) { $0.locatedFolder = folder }
    }

    static func chooseFolder(message: String) -> String? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.message = message
        panel.prompt = "Choose"
        NSApp.activate()
        return panel.runModal() == .OK ? panel.url?.path : nil
    }

    private func launch(_ makeLine: () throws -> String) {
        do {
            let line = try makeLine()
            let app = terminal
            Task {
                do { try await app.run(line) } catch { self.showLaunchFailure(error) }
            }
        } catch {
            showLaunchFailure(error)
        }
    }

    private func showLaunchFailure(_ error: Error) {
        guard case TerminalError.automationDenied = error else {
            _ = ask("The session was not opened", error.localizedDescription, buttons: ["OK"])
            return
        }
        let choice = ask("Permission needed", error.localizedDescription, buttons: ["Open System Settings", "Cancel"])
        if choice == 0, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Returns the index of the button that was clicked.
    private func ask(_ title: String, _ text: String, buttons: [String]) -> Int {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        for button in buttons { alert.addButton(withTitle: button) }
        NSApp.activate()
        return alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }
}
