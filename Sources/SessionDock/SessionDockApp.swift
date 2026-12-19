import AppKit
import SwiftUI

@main
struct SessionDockApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var model: AppModel

    init() {
        do {
            let model = try AppModel(store: Store(folder: Store.defaultFolder))
            model.start()
            _model = State(initialValue: model)
        } catch {
            let alert = NSAlert()
            alert.messageText = "SessionDock could not open its database"
            alert.informativeText = "\(Store.defaultFolder.path)\n\n\(error.localizedDescription)"
            alert.runModal()
            exit(1)
        }
    }

    var body: some Scene {
        Window("SessionDock", id: "dashboard") {
            DashboardView().environment(model)
        }
        .defaultSize(width: 1360, height: 760)

        Settings { SettingsView().environment(model) }

        MenuBarExtra {
            MenuBarView().environment(model)
        } label: {
            let count = model.visibleSessions.count(where: \.isLive)
            Image(systemName: "rectangle.stack")
            if count > 0 { Text("\(count)") }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The menu bar item keeps working after the dashboard is closed.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
