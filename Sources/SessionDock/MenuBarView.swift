import SwiftUI

struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let sessions = model.visibleSessions.filter(SidebarItem.all.includes)
        Text("\(sessions.count(where: \.isLive)) live of \(sessions.count) sessions")
        Divider()
        ForEach(sessions.prefix(5)) { session in  // already sorted by last activity
            Button("\(session.isLive ? "● " : "")\(session.title.prefix(50)) (\(session.profile.name))") {
                model.resume(session)
            }
        }
        Divider()
        Button("Open Dashboard") {
            openWindow(id: "dashboard")
            NSApp.activate()
        }
        SettingsLink { Text("Settings…") }
        Button("Quit SessionDock") { NSApp.terminate(nil) }
    }
}
