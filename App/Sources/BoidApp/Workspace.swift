#if os(macOS)
import AppKit
import BoidCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(ChatLayout.sizeKey) private var textSize = ChatLayout.defaultSize
    @State private var sidebarVisible = true
    @State private var showingThreads = false
    @State private var showingDetails = false
    @State private var showingDefaults = false
    @State private var query = ""
    @State private var filter = SessionFilter.all
    @FocusState private var searching: Bool

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            GeometryReader { bounds in
                workspace(height: bounds.size.height)
            }
            Hairline()
            PlanUsageBar()
        }
        .foregroundStyle(Theme.ink)
        .tint(Theme.accent)
        .environment(\.chatTextSize, CGFloat(ChatLayout.sizes.contains(textSize) ? textSize : ChatLayout.defaultSize))
        .onChange(of: model.selection) { _, selection in
            if case .project = selection { query = "" }
            if case .bot = selection {
                query = ""
                searching = false
            }
            if model.selectedSession == nil { filter = .all }
            showingDetails = false
        }
        .sheet(item: $model.memoryEditor) { MemoryEditor($0) }
        .alert("Rename Session", isPresented: Binding(
            get: { model.renameTarget != nil },
            set: { if !$0 { model.renameTarget = nil } }
        ), presenting: model.renameTarget) { target in
            TextField("Name", text: $model.renameText)
            Button("Save") { Task { await model.rename(target) } }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $model.showNewBot) { BotSheet() }
        .sheet(item: $model.editingBot) { BotSheet(existing: $0) }
        .sheet(isPresented: $showingDefaults) {
            if let project = model.selectedProject { ProjectSettings(project: project) }
        }
        .overlay(alignment: .top) {
            if let issue = model.connectionIssue {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reconnecting to Boid…")
                }
                .font(.callout)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(.regularMaterial, in: Capsule())
                .help(issue)
                .padding(.top, 8)
            }
        }
        .overlay(alignment: .bottom) {
            if let error = model.errorMessage {
                HStack {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.red)
                    Text(verbatim: error).textSelection(.enabled)
                    IconButton(title: "Dismiss", icon: "xmark") { model.errorMessage = nil }
                }
                .padding(12)
                .background(Theme.paper, in: RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.15), radius: 15, y: 3)
                .padding()
            }
        }
    }

    // NSSplitView otherwise takes its height from the shortest pane when
    // the selected bot has no messages, leaving the window mostly blank.
    private func workspace(height: CGFloat) -> some View {
        HSplitView {
            if sidebarVisible {
                Sidebar(query: $query, searching: $searching, toggleSidebar: toggleSidebar)
                    .frame(minWidth: 202, idealWidth: 242, maxWidth: 340)
                    .frame(height: height)
                    .background(Theme.sidebar)
                    .ignoresSafeArea(.container, edges: .top)
            }
            VStack(spacing: 0) {
                toolbar
                Hairline()
                if let bot = model.selectedBot {
                    BotConversation(bot: bot).id(bot.id)
                } else if let draft = model.selectedDraft {
                    DraftSessionView(draft: draft).id(draft.id)
                } else if let session = model.selectedSession {
                    SessionView(session: session).id(session.id)
                } else if model.projects.isEmpty && model.sessions.isEmpty {
                    Welcome()
                } else {
                    SessionBoard(project: model.selectedProject, query: $query, filter: $filter)
                }
            }
            .frame(minWidth: 410, maxWidth: .infinity)
            .frame(height: height, alignment: .top)
            .layoutPriority(1)
            .background(Theme.canvas)
            .ignoresSafeArea(.container, edges: .top)
            if showingThreads, let bot = model.selectedBot {
                BotThreads(bot: bot) { showingThreads = false }
                    .id(bot.id)
                    .frame(minWidth: 260, idealWidth: 312, maxWidth: 420)
                    .frame(height: height)
                    .background(Theme.panel)
                    .ignoresSafeArea(.container, edges: .top)
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 9) {
            if !sidebarVisible {
                IconButton(title: "Toggle Sidebar", icon: "sidebar.left", action: toggleSidebar)
                    .keyboardShortcut("s", modifiers: [.command, .control])
            }
            if let bot = model.selectedBot {
                BotToolbar(bot: bot, showingThreads: $showingThreads)
            } else {
                sessionTools
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(Theme.muted)
        .lineLimit(1)
        .padding(.leading, sidebarVisible ? 24 : 90)
        .padding(.trailing, 16)
        .frame(height: 56)
        .background(WindowDragArea())
    }

    @ViewBuilder private var sessionTools: some View {
        if let bot = model.reportingBot {
            Button { model.selectBot(bot.id) } label: {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.left")
                    BotAvatar(size: 22)
                    Text(verbatim: bot.name)
                }
                .padding(.horizontal, 6).frame(height: 30)
            }
            .buttonStyle(QuietButton()).help("Back to Chat").keyboardShortcut("[")
        } else if model.selectedSession != nil || model.selectedDraft != nil {
            IconButton(title: "Back to Sessions", icon: "chevron.left") {
                model.select(model.selectedProject.map { .project($0.id) })
            }
            .keyboardShortcut("[")
        }
        if let project = model.selectedProject {
            Button { model.select(.project(project.id)) } label: {
                Label { Text(verbatim: project.name) } icon: { Image(systemName: "folder") }
            }
            .buttonStyle(.plain)
            .help(Text(verbatim: project.path))
        } else if model.reportingBot == nil {
            Label("Workspace", systemImage: "square.grid.2x2")
        }
        Spacer(minLength: 0)
        if model.canOpenTerminal {
            Button { model.openTerminal() } label: {
                Label("Terminal", systemImage: "terminal").padding(.horizontal, 7).frame(height: 28)
            }
            .buttonStyle(QuietButton(selected: model.terminalKey.map { model.terminals[$0] != nil } ?? false))
            .help(model.terminalHelp)
            .keyboardShortcut("t", modifiers: [.command, .shift])
        }
        if model.selectedSession != nil {
            IconButton(title: "Session Details", icon: "info.circle", selected: showingDetails) {
                showingDetails.toggle()
            }
            .popover(isPresented: $showingDetails) { SessionInspector() }
        } else if model.selectedProject != nil && model.selectedDraft == nil {
            IconButton(title: "Project Settings", icon: "slider.horizontal.3") { showingDefaults = true }
        }
        NewSessionButton()
        if model.reportingBot == nil {
            IconButton(title: "Show Bot", icon: "bubble.left.and.bubble.right") {
                if let bot = model.bot(model.lastBotID) ?? model.bots.first { model.selectBot(bot.id) }
                else { model.showNewBot = true }
            }
            .overlay(alignment: .topTrailing) {
                if model.unread.values.contains(where: { $0 > 0 }) {
                    Circle().fill(Theme.orange).frame(width: 7, height: 7)
                }
            }
            .keyboardShortcut("b", modifiers: [.command, .option])
        }
    }

    private func toggleSidebar() {
        sidebarVisible.toggle()
    }
}

/// The custom headers extend below the hidden title bar. Only their background
/// receives these clicks, so buttons and split view dividers keep their own behavior.
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                guard !window.styleMask.contains(.fullScreen) else { return }
                window.performZoom(nil)
            } else {
                window.performDrag(with: event)
            }
        }
    }
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

struct NewSessionButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button { model.newSession() } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                Text("New Session")
            }
            .fixedSize()
        }
        .buttonStyle(PrimaryButton())
        .keyboardShortcut("n", modifiers: [.command, .shift])
        .help("New Session")

    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @Binding var query: String
    var searching: FocusState<Bool>.Binding
    var toggleSidebar: () -> Void
    @State private var collapsed: Set<String> = []

    var body: some View {
        // A delegated thread lives under its bot. The session boards still index all work.
        let independent = model.sessions.filter { model.bot($0.botID) == nil }
        let byProject = Dictionary(grouping: independent, by: \.projectID)
        let loose = model.looseSessions.filter { model.bot($0.botID) == nil }
        VStack(spacing: 0) {
            HStack {
                Spacer()
                IconButton(title: "Toggle Sidebar", icon: "sidebar.left", action: toggleSidebar)
                    .keyboardShortcut("s", modifiers: [.command, .control])
            }
            .frame(height: 52)
            .background(WindowDragArea())
            HStack(spacing: 7) {
                SwiftMark().frame(width: 24)
                Text(verbatim: "boid")
                    .font(.system(size: 21, weight: .semibold)).tracking(-0.6)
                if model.isDemo {
                    Text("Demo")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Theme.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                }
                Spacer()
            }
            .padding(.leading, 9)
            .padding(.bottom, 20)
            searchBox
            Button {
                searching.wrappedValue = false
                query = ""
                model.select(nil)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "square.stack.3d.up")
                    Text("All Sessions")
                    Spacer()
                    Text(verbatim: "\(model.sessions.count)").monospacedDigit().font(.callout)
                }
                .padding(.horizontal, 11).frame(height: 36)
            }
            .buttonStyle(QuietButton(selected: model.selection == nil))
            .keyboardShortcut("1")
            .padding(.top, 12)

            Button {
                model.memoryEditor = MemoryEntry(scope: .global)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "book.closed").frame(width: 15)
                    Text("Global Memory")
                    Spacer()
                }
                .padding(.horizontal, 11).frame(height: 34)
            }
            .buttonStyle(QuietButton())
            .keyboardShortcut("m", modifiers: [.command, .shift])

            ScrollView {
                VStack(spacing: 3) {
                    HStack {
                        Text("Bots").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.muted)
                        Spacer()
                        IconButton(title: "New Bot", icon: "plus") { model.showNewBot = true }
                    }
                    .padding(.leading, 10).padding(.top, 14)
                    ForEach(model.bots) { bot in
                        let working = model.sessions.contains { $0.botID == bot.id && SessionFilter.active.matches($0) }
                        Button {
                            model.selectBot(bot.id)
                        } label: {
                            HStack(spacing: 9) {
                                BotAvatar(size: 21)
                                Text(verbatim: bot.name).lineLimit(1)
                                Spacer()
                                if model.busyBots.contains(bot.id) {
                                    ProgressView().controlSize(.small)
                                } else if working {
                                    SidebarStatusIcon(status: .running).font(.caption).help("Running")
                                }
                                if let count = model.unread[bot.id], count > 0 {
                                    Text(verbatim: String(count)).font(.caption.weight(.semibold))
                                        .foregroundStyle(Theme.accent)
                                }
                            }
                            .frame(height: 34).padding(.horizontal, 10)
                        }
                        .buttonStyle(QuietButton(selected: model.selection == .bot(bot.id) || model.reportingBot?.id == bot.id))
                        .contextMenu {
                            Button("Bot Settings") { model.editingBot = bot }
                            Button("Memory") { model.memoryEditor = MemoryEntry(scope: .bot(bot)) }
                        }
                    }
                }
                LazyVStack(alignment: .leading, spacing: 3) {
                    let standalone = model.drafts.filter { $0.project == nil }
                    if !loose.isEmpty || !standalone.isEmpty {
                        HStack {
                            Text("Standalone Sessions").font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(Theme.muted)
                            Spacer()
                            IconButton(title: "New Standalone Session", icon: "square.and.pencil") {
                                model.newSession(in: nil)
                            }
                        }
                        .padding(.leading, 10).padding(.top, 12)
                        ForEach(standalone) { draft in SidebarDraft(draft: draft) }
                        ForEach(loose.reversed()) { session in SidebarSession(session: session) }
                    }
                }
                HStack {
                    Text("Projects").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.muted)
                    Spacer()
                    IconButton(title: "Add Project", icon: "plus") { model.chooseProjectFolder() }
                }
                .padding(.leading, 10).padding(.top, 14).padding(.bottom, 4)

                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(model.projects) { project in
                        projectHeader(project, sessions: byProject[project.id] ?? [])
                        if !collapsed.contains(project.id) {
                            ForEach(model.drafts.filter { $0.project?.id == project.id }) { draft in
                                SidebarDraft(draft: draft)
                            }
                            ForEach((byProject[project.id] ?? []).reversed()) { session in
                                SidebarSession(session: session)
                            }
                        }
                    }
                }
            }
            Hairline()
            HStack {
                Button { model.chooseProjectFolder() } label: {
                    Label("Add Project", systemImage: "folder.badge.plus").padding(8)
                }
                .buttonStyle(QuietButton())
                .keyboardShortcut("o")
                Spacer()
                SettingsLink {
                    Image(systemName: "gearshape").font(.system(size: 15)).frame(width: 30, height: 30)
                }
                .buttonStyle(QuietButton())
                .help("Settings")
            }
            .padding(.vertical, 13)
        }
        .padding(.horizontal, 12)
        .onChange(of: model.selectedDraft?.project?.id) { _, id in
            if let id { collapsed.remove(id) }
        }
    }

    private var searchBox: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
            TextField("Search sessions", text: $query)
                .textFieldStyle(.plain)
                .focused(searching)
                .foregroundStyle(Theme.ink)
                .onChange(of: query) {
                    if !query.isEmpty { model.select(nil) }
                }
                .onExitCommand { query = ""; searching.wrappedValue = false }
            if query.isEmpty {
                Button { searching.wrappedValue = true } label: {
                    Text(verbatim: "⌘F").font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.plain)
                .keyboardShortcut("f")
            } else {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).help("Clear Search")
            }
        }
        .foregroundStyle(Theme.muted)
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(Theme.paper, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(searching.wrappedValue ? Theme.accent : Theme.line))
    }

    private func projectHeader(_ project: Project, sessions: [Session]) -> some View {
        let closed = collapsed.contains(project.id)
        return HStack(spacing: 2) {
            Button {
                if closed { collapsed.remove(project.id) } else { collapsed.insert(project.id) }
            } label: {
                Image(systemName: closed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold)).frame(width: 21, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(closed ? Text("Expand") : Text("Collapse"))
            Button {
                collapsed.remove(project.id)
                model.select(.project(project.id))
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "folder").foregroundStyle(Theme.muted)
                    Text(verbatim: project.name).fontWeight(.medium).lineLimit(1)
                    Spacer(minLength: 2)
                    if closed {
                        ForEach([SessionStatus.waitingHuman, .running], id: \.self) { status in
                            let count = sessions.filter { $0.status == status }.count
                            if count > 0 {
                                HStack(spacing: 3) {
                                    SidebarStatusIcon(status: status)
                                    Text(verbatim: String(count)).monospacedDigit()
                                }
                                .font(.caption.weight(.medium)).foregroundStyle(status.color)
                                .fixedSize().help(status.label)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(Text(status.label) + Text(verbatim: " \(count)"))
                            }
                        }
                    }
                }
                .frame(height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(Text(verbatim: project.path))
            IconButton(title: "New Session in This Project", icon: "square.and.pencil") {
                model.newSession(in: project)
            }
        }
        .background(model.selection == .project(project.id) ? Theme.ink.opacity(0.07) : .clear,
                    in: RoundedRectangle(cornerRadius: 8))
        .contextMenu {
            Button("New Session") { model.newSession(in: project) }
            Button("Project Memory") { model.memoryEditor = MemoryEntry(scope: .project(project)) }
            Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: project.path)) }
            Divider()
            Button("Remove from boid", role: .destructive) { Task { await model.removeProject(project.id) } }
        }
    }

}

private struct SidebarDraft: View {
    @Environment(AppModel.self) private var model
    let draft: SessionDraft
    @State private var confirming = false

    private var title: Text {
        if draft.empty { return Text("New Session") }
        if let source = draft.source { return Text("Review · \(source.title)") }
        return Text(verbatim: NewSession.title(from: draft.options.prompt))
    }

    var body: some View {
        Button { model.select(.draft(draft.id)) } label: {
            SidebarSessionLabel(title: title, agent: draft.options.agent, modelName: draft.options.model,
                                status: draft.sending ? .pending : nil)
        }
        .buttonStyle(QuietButton(selected: model.selection == .draft(draft.id)))
        .contextMenu {
            Button("Discard Draft", role: .destructive) { confirming = true }.disabled(draft.sending)
        }
        .confirmationDialog("Discard Draft?", isPresented: $confirming) {
            Button("Discard Draft", role: .destructive) { model.discard(draft) }
        }
    }
}

private struct SidebarSession: View {
    @Environment(AppModel.self) private var model
    let session: Session

    var body: some View {
        // A project can stay unchanged while its workers stream status changes.
        let session = model.sessionByID[self.session.id] ?? self.session
        let bot = model.bot(session.botID)
        let source = model.modelSource(for: session.agent, session: session)
        let name = model.models.catalog(source).option(for: session.model)?.name ?? session.model
        Button { model.select(.session(session.id)) } label: {
            SidebarSessionLabel(title: Text(verbatim: session.title), agent: session.agent, modelName: name,
                                status: session.status, bot: bot?.name, sessionID: session.id, attempt: session.attempts)
        }
        .buttonStyle(QuietButton(selected: model.selection == .session(session.id)))
        .help(Text(verbatim: [session.title, session.agent.displayName, name, bot?.name].compactMap { $0 }.joined(separator: " · "))
              + Text(verbatim: " · ") + Text(session.status.label))
        .contextMenu { SessionActions(session: session) }
    }
}

/// Keep the identity and state visible even when the title needs the entire first line.
private struct SidebarSessionLabel: View {
    let title: Text
    let agent: AgentKind
    let modelName: String?
    let status: SessionStatus?
    var bot: String?
    var sessionID: String?
    var attempt = 0

    var body: some View {
        HStack(spacing: 8) {
            AgentBadge(agent: agent, size: 19).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    title.font(.system(size: 13))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let bot {
                        Image(systemName: "bubble.left").font(.caption)
                            .foregroundStyle(Theme.muted).accessibilityLabel(Text(verbatim: bot)).help(Text(verbatim: bot))
                    }
                    if status == .running, let sessionID {
                        SidebarElapsed(sessionID: sessionID).id(attempt)
                    }
                }
                HStack(spacing: 0) {
                    ViewThatFits(in: .horizontal) {
                        if let modelName, !modelName.isEmpty {
                            Text(verbatim: agent.displayName + " · " + modelName).fixedSize()
                        }
                        Text(verbatim: agent.displayName).minimumScaleFactor(0.9)
                    }
                    Spacer(minLength: 5)
                    if let status {
                        HStack(spacing: 4) {
                            SidebarStatusIcon(status: status)
                            Text(status.label)
                        }
                        .foregroundStyle(status == .done ? Theme.muted : status.color)
                        .fixedSize()
                    } else {
                        Label("Draft", systemImage: "square.and.pencil").fixedSize()
                    }
                }
                .font(.system(size: 11)).foregroundStyle(Theme.muted)
            }
        }
        .lineLimit(1)
        .padding(.leading, 15).padding(.trailing, 8).frame(height: 47)
    }
}

private struct SidebarStatusIcon: View {
    let status: SessionStatus
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: status.symbol)
            .foregroundStyle(status == .done ? Theme.muted : status.color)
            .symbolEffect(.variableColor.iterative, options: .repeating, isActive: status == .running && !reduceMotion)
            .accessibilityHidden(true)
    }
}

private struct SidebarElapsed: View {
    @Environment(AppModel.self) private var model
    let sessionID: String
    @State private var start: Date?

    var body: some View {
        ZStack {
            if let start {
                Text(start, style: .timer).monospacedDigit().font(.caption)
                    .foregroundStyle(Theme.blue).fixedSize()
            }
        }
        .task { start = await model.runStartedAt(sessionID) }
    }
}

extension AppModel {
    func chooseProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Add Project")
        if panel.runModal() == .OK, let url = panel.url {
            Task { await addProject(at: url) }
        }
    }
}

struct SessionActions: View {
    @Environment(AppModel.self) private var model
    let session: Session

    var body: some View {
        Button("Rename Session") {
            model.renameText = session.title
            model.renameTarget = session
        }
        Button("Open Folder") { NSWorkspace.shared.open(URL(fileURLWithPath: session.workdir)) }
        if let bot = model.bot(session.botID) {
            Button("Show Bot") { model.selectBot(bot.id) }
        }
        if session.status == .running {
            Button("Stop", role: .destructive) { Task { await model.stop(session.id) } }
        }
    }
}

struct Welcome: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 14) {
            FlightIllustration().frame(maxWidth: 380)
            Text("Start a Session").font(.system(size: 24, weight: .medium)).tracking(-0.5)
            Text("Ask a question or start a task. Add a project when you need its files.")
                .font(.system(size: 14)).lineSpacing(3)
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.muted)
                .frame(maxWidth: 310)
            Button { model.newSession(in: nil) } label: {
                Label("New Session", systemImage: "plus")
            }
            .buttonStyle(PrimaryButton())
            .padding(.top, 8)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
#endif
