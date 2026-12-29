import SwiftUI

struct SessionDetailView: View {
    @Environment(AppModel.self) private var model
    let session: Session
    @State private var alias: String
    @State private var tags: String
    @State private var notes: String
    @State private var messages: [Transcript.Message]?

    init(session: Session) {
        self.session = session
        _alias = State(initialValue: session.metadata.alias)
        _tags = State(initialValue: session.metadata.tags.joined(separator: ", "))
        _notes = State(initialValue: session.metadata.notes)
    }

    var body: some View {
        Form {
            Section {
                Text(session.title).font(.headline).textSelection(.enabled)
                if session.status == .missingFolder {
                    Label("This folder no longer exists, so the session can't be resumed here.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Button("Locate Folder…") { model.offerToLocateFolder(of: session) }
                }
                if session.file.transcript.isRejected {
                    Label("The server rejected this conversation, so new messages will fail too. After you resume it, press Esc twice and go back to before the error started.",
                          systemImage: "exclamationmark.bubble.fill")
                        .foregroundStyle(.red)
                }
                HStack {
                    Button("Resume", systemImage: "play.fill") { model.resume(session) }
                        .buttonStyle(.borderedProminent)
                    Button(session.metadata.isPinned ? "Unpin" : "Pin") {
                        model.updateMetadata(of: session.id) { $0.isPinned.toggle() }
                    }
                    Button(session.metadata.isArchived ? "Unarchive" : "Archive") {
                        model.updateMetadata(of: session.id) { $0.isArchived.toggle() }
                    }
                }
            }
            Section("My Notes") {
                TextField("Name", text: $alias, prompt: Text(session.file.transcript.title))
                TextField("Tags", text: $tags, prompt: Text("Separated by commas"))
                TextField("Notes", text: $notes, axis: .vertical).lineLimit(2...8)
            }
            Section("Session") {
                LabeledContent("Status", value: session.status.rawValue)
                LabeledContent("Profile", value: session.profile.name)
                LabeledContent("Started in", value: session.file.transcript.source)
                LabeledContent("Folder", value: session.folder.abbreviatingHome)
                if !session.branch.isEmpty { LabeledContent("Branch", value: session.branch) }
                LabeledContent("Created", value: session.created.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("Last activity", value: session.lastActivity.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("Messages", value: session.messageCount.formatted())
                LabeledContent("ID", value: session.sessionID)
            }
            .textSelection(.enabled)
            Section("Last Messages") { preview }
        }
        .formStyle(.grouped)
        .onChange(of: alias) { model.updateMetadata(of: session.id) { $0.alias = trimmed(alias) } }
        .onChange(of: notes) { model.updateMetadata(of: session.id) { $0.notes = notes } }
        .onChange(of: tags) {
            let list = tags.split(separator: ",").map { trimmed(String($0)) }.filter { !$0.isEmpty }
            model.updateMetadata(of: session.id) { $0.tags = list }
        }
        .task(id: session.file.modified) {
            let url = URL(filePath: session.file.path)
            messages = await Task.detached { (try? Transcript.preview(of: url, limit: 6)) ?? [] }.value
        }
    }

    @ViewBuilder private var preview: some View {
        if let messages {
            if messages.isEmpty { Text("No messages to show.").foregroundStyle(.secondary) }
            ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                VStack(alignment: .leading, spacing: 2) {
                    Text(message.isUser ? "You" : "Claude").font(.caption.bold()).foregroundStyle(.secondary)
                    Text(verbatim: String(message.text.prefix(2_000))).textSelection(.enabled)
                }
            }
        } else {
            ProgressView().controlSize(.small)
        }
    }

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespaces) }
}
