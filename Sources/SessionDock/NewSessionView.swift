import SwiftUI

struct NewSessionView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var profileID: Profile.ID?
    @State var folder: String?

    var body: some View {
        let profile = model.enabledProfiles.first { $0.id == profileID } ?? model.enabledProfiles.first
        Form {
            Picker("Profile", selection: Binding(get: { profile?.id }, set: { profileID = $0 })) {
                ForEach(model.enabledProfiles) { Text($0.name).tag(Optional($0.id)) }
            }
            LabeledContent("Folder") {
                HStack {
                    Text(folder?.abbreviatingHome ?? "None chosen")
                        .foregroundStyle(folder == nil ? .secondary : .primary)
                        .lineLimit(1).truncationMode(.head)
                    Button("Choose…") {
                        folder = AppModel.chooseFolder(message: "Where should the new session run?") ?? folder
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("New Session")
        .frame(width: 460)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Start") {
                    if let profile, let folder { model.startSession(profile: profile, folder: folder) }
                    dismiss()
                }
                .disabled(profile == nil || folder == nil)
            }
        }
    }
}
