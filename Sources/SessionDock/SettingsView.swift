import ServiceManagement
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            ProfileSettings().tabItem { Label("Profiles", systemImage: "person.2") }
            IgnoredFolderSettings().tabItem { Label("Ignored Folders", systemImage: "eye.slash") }
        }
        .frame(width: 620, height: 460)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @State private var loginStatus = SMAppService.mainApp.status
    @State private var loginProblem: String?

    var body: some View {
        @Bindable var model = model
        Form {
            Picker("Open sessions in", selection: $model.terminal) {
                ForEach(TerminalApp.installed) { Text($0.name).tag($0) }
            }
            Toggle("Show sessions from the desktop app and headless runs", isOn: $model.showsAllSources)
            Toggle("Launch at login", isOn: Binding(get: { loginStatus == .enabled }, set: setLaunchAtLogin))
            if loginStatus == .requiresApproval {
                Text("macOS is waiting for your approval in System Settings > General > Login Items.")
                    .foregroundStyle(.secondary)
                Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
            }
            if let loginProblem { Text(loginProblem).foregroundStyle(.red) }
        }
        .formStyle(.grouped)
    }

    private func setLaunchAtLogin(_ isOn: Bool) {
        do {
            if isOn { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginProblem = nil
        } catch {
            loginProblem = "This could not be changed: \(error.localizedDescription)"
        }
        loginStatus = SMAppService.mainApp.status
    }
}

/// Edits a copy, so a half-typed path never starts a scan.
private struct ProfileSettings: View {
    @Environment(AppModel.self) private var model
    @State private var draft: [Profile] = []

    var body: some View {
        VStack(spacing: 0) {
            Form {
                ForEach($draft) { $profile in
                    Section {
                        Toggle("Enabled", isOn: $profile.isEnabled)
                        TextField("Name", text: $profile.name)
                        TextField("Command", text: $profile.command, prompt: Text("claude-work"))
                        if !LaunchCommand.isPlain(command: profile.command) {
                            Text("Use a command name with plain arguments, without shell syntax.").foregroundStyle(.red)
                        }
                        TextField("Config folder", text: $profile.configDir, prompt: Text("~/.claude-work"))
                        if !LaunchCommand.folderExists(profile.resolvedConfigDir) {
                            Text("This folder does not exist yet.").foregroundStyle(.secondary)
                        }
                        TextField("Models only this command runs", text: $profile.models, prompt: Text("Optional, separated by commas"))
                        Picker("Color", selection: $profile.color) {
                            ForEach(ProfileColor.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                        }
                        Button("Remove Profile", role: .destructive) { draft.removeAll { $0.id == profile.id } }
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Button("Add Profile") {
                    draft.append(Profile(name: "New profile", command: "", configDir: "", color: .blue))
                }
                Spacer()
                Button("Revert") { draft = model.profiles }.disabled(draft == model.profiles)
                Button("Save") { model.save(draft) }
                    .buttonStyle(.borderedProminent)
                    .disabled(draft == model.profiles || !draft.allSatisfy(isValid))
            }
            .padding()
        }
        .onAppear { draft = model.profiles }
    }

    private func isValid(_ profile: Profile) -> Bool {
        !profile.name.isEmpty && LaunchCommand.isPlain(command: profile.command)
            && profile.resolvedConfigDir.hasPrefix("/")
    }
}

private struct IgnoredFolderSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("Sessions in these folders, and in folders inside them, are hidden.") {
                ForEach(model.ignoredFolders, id: \.self) { folder in
                    LabeledContent(folder.abbreviatingHome) {
                        Button("Remove") { model.ignoredFolders.removeAll { $0 == folder } }
                    }
                }
                Button("Add Folder…") {
                    if let folder = AppModel.chooseFolder(message: "Which folder should be ignored?"),
                       !model.ignoredFolders.contains(folder) {
                        model.ignoredFolders.append(folder)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
