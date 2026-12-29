import SwiftUI

struct DashboardView: View {
    @Environment(AppModel.self) private var model
    @State private var sidebarItem: SidebarItem? = .all
    @State private var selectedID: Session.ID?
    @State private var search = ""
    @State private var showsDetail = true
    @State private var showsNewSession = false

    private var sessions: [Session] {
        let item = sidebarItem ?? .all
        return model.visibleSessions.filter { item.includes($0) && $0.matches(search: search) }
    }

    private var selectedSession: Session? { sessions.first { $0.id == selectedID } }

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $sidebarItem)
                .navigationSplitViewColumnWidth(min: 190, ideal: 230)
        } detail: {
            SessionTable(sessions: sessions, selectedID: $selectedID)
                .overlay { emptyMessage }
                .inspector(isPresented: $showsDetail) {
                    detail.inspectorColumnWidth(min: 280, ideal: 340, max: 520)
                }
        }
        .searchable(text: $search, prompt: "Title, folder or first prompt")
        .navigationSubtitle(
            "\(sessions.count) sessions, \(sessions.count(where: \.isLive)) live"
                + (model.hiddenCount > 0 ? ", \(model.hiddenCount) hidden by your filters" : ""))
        .toolbar { toolbar }
        .sheet(isPresented: $showsNewSession) {
            NewSessionView(folder: selectedSession.flatMap { $0.folderExists ? $0.folder : nil })
        }
        .alert("Something went wrong", isPresented: .constant(model.problem != nil)) {
            Button("OK") { model.problem = nil }
        } message: {
            Text(model.problem ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.recheck()  // a project folder may have been moved in the meantime
        }
    }

    @ViewBuilder private var detail: some View {
        if let selectedSession {
            SessionDetailView(session: selectedSession).id(selectedSession.id)
        } else {
            ContentUnavailableView("No Session Selected", systemImage: "text.bubble")
        }
    }

    @ViewBuilder private var emptyMessage: some View {
        if sessions.isEmpty {
            if model.isScanning {
                ProgressView("Reading sessions…")
            } else if !search.isEmpty {
                ContentUnavailableView.search(text: search)
            } else {
                ContentUnavailableView(
                    "No Sessions Here", systemImage: "rectangle.stack",
                    description: Text(
                        model.showsAllSources
                            ? "Start one with New Session."
                            : "Only sessions started in a terminal are shown. The filter button also shows desktop-app sessions."))
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        @Bindable var model = model
        ToolbarItemGroup {
            Button("Resume", systemImage: "play.fill") {
                if let selectedSession { model.resume(selectedSession) }
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(selectedSession == nil)
            .help("Resume in \(model.terminal.name) (⌘↩)")

            Button("New Session", systemImage: "plus") { showsNewSession = true }
                .keyboardShortcut("n")
                .help("Start a new session (⌘N)")

            Button("Refresh", systemImage: "arrow.clockwise") { model.refresh() }
                .keyboardShortcut("r")
                .disabled(model.isScanning)
                .help("Read all profiles again (⌘R)")

            Toggle("Show Desktop and Headless Sessions", systemImage: "line.3.horizontal.decrease.circle",
                   isOn: $model.showsAllSources)
                .help("Turn off to list only sessions started in a terminal")

            Button("Details", systemImage: "sidebar.trailing") { showsDetail.toggle() }
                .help("Show or hide details")
        }
    }
}

private struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: SidebarItem?

    var body: some View {
        let sessions = model.visibleSessions
        List(selection: $selection) {
            row("All", systemImage: "rectangle.stack", item: .all, sessions)
            row("Pinned", systemImage: "pin", item: .pinned, sessions)
            row("Archived", systemImage: "archivebox", item: .archived, sessions)
            Section("Profiles") {
                ForEach(model.enabledProfiles) { profile in
                    Label {
                        Text(profile.name)
                    } icon: {
                        Image(systemName: "person.crop.circle").foregroundStyle(profile.color.color)
                    }
                    .badge(count(.profile(profile.id), sessions))
                    .tag(SidebarItem.profile(profile.id))
                }
            }
            Section("Projects") {
                ForEach(folders(of: sessions), id: \.self) { folder in
                    row(URL(filePath: folder).lastPathComponent, systemImage: "folder", item: .folder(folder), sessions)
                        .help(folder)
                }
            }
        }
    }

    private func folders(of sessions: [Session]) -> [String] {
        Set(sessions.filter { !$0.metadata.isArchived }.map(\.folder))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func count(_ item: SidebarItem, _ sessions: [Session]) -> Int {
        sessions.count(where: item.includes)
    }

    private func row(_ title: String, systemImage: String, item: SidebarItem, _ sessions: [Session]) -> some View {
        Label(title, systemImage: systemImage).badge(count(item, sessions)).tag(item)
    }
}

private struct SessionTable: View {
    @Environment(AppModel.self) private var model
    let sessions: [Session]
    @Binding var selectedID: Session.ID?
    @State private var sortOrder = [KeyPathComparator(\Session.lastActivity, order: .reverse)]

    var body: some View {
        Table(sessions.sorted(using: sortOrder), selection: $selectedID, sortOrder: $sortOrder) {
            TableColumn("Title", value: \.title) { session in
                HStack(spacing: 6) {
                    StatusDot(status: session.status)
                    if session.metadata.isPinned {
                        Image(systemName: "pin.fill").foregroundStyle(.secondary).accessibilityLabel("Pinned")
                    }
                    if session.file.transcript.isRejected {
                        Image(systemName: "exclamationmark.bubble.fill").foregroundStyle(.red)
                            .accessibilityLabel("Stuck on an error").help("Stuck on an error: the server rejected this conversation")
                    }
                    Text(session.title).help(session.title)
                }
            }
            .width(min: 160, ideal: 260)
            TableColumn("Last Activity", value: \.lastActivity) { session in
                TimeAgo(date: session.lastActivity)
            }
            .width(min: 80, ideal: 100)
            TableColumn("Messages", value: \.messageCount) { Text($0.messageCount, format: .number).monospacedDigit() }
                .width(min: 50, ideal: 65)
            TableColumn("Profile", value: \.profile.name) { session in
                Text(session.profile.name).foregroundStyle(session.profile.color.color)
            }
            .width(min: 50, ideal: 60)
            TableColumn("Source", value: \.file.transcript.source).width(min: 55, ideal: 65)
            TableColumn("Folder", value: \.folder) { session in
                Text(session.folder.abbreviatingHome).truncationMode(.head).help(session.folder)
            }
            .width(min: 100, ideal: 180)
            TableColumn("Branch", value: \.branch).width(min: 40, ideal: 70)
            TableColumn("Created", value: \.created) { Text($0.created, format: .dateTime.day().month().year()) }
                .width(min: 80, ideal: 95)
            TableColumn("Size", value: \.file.size) { Text(Int64($0.file.size), format: .byteCount(style: .file)) }
                .width(min: 50, ideal: 65)
        }
        .contextMenu(forSelectionType: Session.ID.self) { ids in
            if let session = session(in: ids) { SessionMenu(session: session) }
        } primaryAction: { ids in
            if let session = session(in: ids) { model.resume(session) }
        }
    }

    private func session(in ids: Set<Session.ID>) -> Session? { sessions.first { ids.contains($0.id) } }
}

private struct SessionMenu: View {
    @Environment(AppModel.self) private var model
    let session: Session

    var body: some View {
        Button("Resume in \(model.terminal.name)") { model.resume(session) }
        Divider()
        Button(session.metadata.isPinned ? "Unpin" : "Pin") {
            model.updateMetadata(of: session.id) { $0.isPinned.toggle() }
        }
        Button(session.metadata.isArchived ? "Unarchive" : "Archive") {
            model.updateMetadata(of: session.id) { $0.isArchived.toggle() }
        }
        Divider()
        if session.folderExists {
            Button("Show Folder in Finder") {
                // Reveals instead of opening, because opening a folder named "X.app" would launch it.
                NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: session.folder)])
            }
        } else {
            Button("Locate Folder…") { model.offerToLocateFolder(of: session) }
        }
        Button("Copy Session ID") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(session.sessionID, forType: .string)
        }
    }
}

/// A view of its own, because the table redraws a row only when its session changes.
private struct TimeAgo: View {
    @Environment(AppModel.self) private var model
    let date: Date

    private static let formatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        return formatter
    }()

    var body: some View {
        // `max` keeps activity newer than the last clock tick from showing as "in 5 seconds".
        let now = max(model.clock, date)
        Text(Self.formatter.localizedString(for: date, relativeTo: now))
            .help(date.formatted(date: .complete, time: .standard))
    }
}

private struct StatusDot: View {
    let status: SessionStatus

    var body: some View {
        Image(systemName: status == .missingFolder ? "exclamationmark.triangle.fill" : "circle.fill")
            .imageScale(status == .missingFolder ? .medium : .small)
            .foregroundStyle(color)
            .accessibilityLabel(status.rawValue)
            .help(status.rawValue)
    }

    private var color: Color {
        switch status {
        case .live: .green
        case .idle: .secondary.opacity(0.4)
        case .missingFolder: .yellow
        }
    }
}

extension ProfileColor {
    var color: Color {
        switch self {
        case .blue: .blue
        case .orange: .orange
        case .green: .green
        case .pink: .pink
        case .purple: .purple
        case .teal: .teal
        case .red: .red
        case .gray: .gray
        }
    }
}

extension String {
    var abbreviatingHome: String { NSString(string: self).abbreviatingWithTildeInPath }
}
