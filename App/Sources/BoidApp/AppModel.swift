#if os(macOS)
import AppKit
import BoidCore
import Foundation
import Observation

/// What the main area shows.
enum Selection: Hashable {
    case project(String)
    case session(String)
}

/// One line of a session's transcript: a message sent to it, or something it did.
struct TranscriptItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case prompt(from: String)
        case event(AgentEvent)
    }

    var id: String
    var date: Date
    var kind: Kind
    var text: String
}

/// Asks for the bot sheet: a new bot (optionally pre-filled) or an existing one to edit.
struct BotSheetRequest: Identifiable {
    let id = UUID()
    var existing: Bot?
    var preset: Bot?
}

/// UI state. Reads everything from `BoidStore` and refreshes when the session
/// manager or the bot engine report a change.
@MainActor
@Observable
final class AppModel {
    var projects: [Project] = []
    var sessions: [Session] = []
    var bots: [Bot] = []
    var accounts: [Account] = []
    var selection: Selection?
    var transcript: [TranscriptItem] = []
    var showBots = false
    var botSheet: BotSheetRequest?
    /// The project whose settings sheet is open.
    var settingsProject: Project?
    /// Asks before deleting this bot.
    var confirmDeleteBot: Bot?
    /// Bumped to put the cursor in the project page's message box (⌘N).
    var composerFocusTick = 0
    /// Git folders found in the usual places, offered on the welcome screen.
    var suggestedFolders: [URL] = []
    var selectedBotID: String?
    var botChat: [MailMessage] = []
    var busyBots: Set<String> = []
    var errorMessage: String?

    let paths: BoidPaths
    private let store: BoidStore?
    private let manager: SessionManager?
    private let engine: BotEngine?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []

    /// `boid --demo` (or BOID_DEMO=1): throwaway data, fake CLIs, sample content.
    let isDemo: Bool

    init() {
        let isDemo = DemoMode.isRequested()
        self.isDemo = isDemo
        let paths = isDemo ? DemoMode.makePaths() : BoidPaths.default()
        self.paths = paths
        do {
            let store = try paths.openStore()
            let manager = SessionManager(store: store)
            self.store = store
            self.manager = manager
            self.engine = BotEngine(store: store, manager: manager, paths: paths, boidctl: Self.boidctlPath())
        } catch {
            self.store = nil
            self.manager = nil
            self.engine = nil
            self.errorMessage = String(localized: "Could not open the database: \(String(describing: error))")
        }
        if isDemo { tasks.append(Task { [weak self] in await self?.startDemo() }) }
        tasks.append(Task { [weak self] in await self?.observeSessions() })
        tasks.append(Task { [weak self] in await self?.observeBots() })
        tasks.append(Task { [weak self] in await self?.pollQueue() })
    }

    private func startDemo() async {
        guard let store, let manager, let engine else { return }
        do {
            let env = try DemoMode.environment(paths: paths, fakeagent: Self.helperPath("fakeagent"))
            await manager.setBaseEnvironment(env)
            let seeded = try await DemoMode.seed(store: store, manager: manager, engine: engine, paths: paths)
            selectedBotID = seeded.bot.id
            showBots = true
            await refresh()
            // BOID_DEMO_OPEN=session opens the first session instead of the project page.
            if ProcessInfo.processInfo.environment["BOID_DEMO_OPEN"] == "session", let first = sessions.first {
                select(.session(first.id))
            }
            await loadBotChat()
        } catch {
            errorMessage = "Demo mode: \(error)"
        }
    }

    /// A helper binary shipped next to the app's executable, else found on PATH.
    static func helperPath(_ name: String) -> String {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/\(name)").path
        if FileManager.default.isExecutableFile(atPath: bundled) { return bundled }
        let sibling = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(name).path
        if let sibling, FileManager.default.isExecutableFile(atPath: sibling) { return sibling }
        return name
    }

    /// boidctl ships inside boid.app; under `swift run` it is found on PATH.
    static func boidctlPath() -> String {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/boidctl").path
        return FileManager.default.isExecutableFile(atPath: bundled) ? bundled : "boidctl"
    }

    // MARK: Derived

    func sessions(in projectID: String) -> [Session] {
        sessions.filter { $0.projectID == projectID }
    }

    var looseSessions: [Session] {
        let known = Set(projects.map(\.id))
        return sessions.filter { $0.projectID == nil || !known.contains($0.projectID!) }
    }

    func project(_ id: String?) -> Project? {
        guard let id else { return nil }
        return projects.first { $0.id == id }
    }

    func bot(_ id: String?) -> Bot? {
        guard let id else { return nil }
        return bots.first { $0.id == id }
    }

    var selectedSession: Session? {
        guard case .session(let id) = selection else { return nil }
        return sessions.first { $0.id == id }
    }

    var selectedProject: Project? {
        switch selection {
        case .project(let id): return project(id)
        case .session: return project(selectedSession?.projectID)
        case nil: return nil
        }
    }

    var selectedBot: Bot? { bot(selectedBotID) ?? bots.first }

    // MARK: Observing

    private func observeSessions() async {
        if !isDemo {
            // Bots' boidctl calls must use this app's data folder (the beta has its own).
            await manager?.setBaseEnvironment(["BOID_HOME": paths.root.path])
        }
        await engine?.start()
        await refresh()
        guard let manager else { return }
        for await sessionID in manager.changes {
            await refresh()
            if case .session(sessionID) = selection { await loadTranscript() }
        }
    }

    private func observeBots() async {
        guard let engine else { return }
        for await botID in engine.changes {
            if botID == selectedBot?.id { await loadBotChat() }
            await refreshBusy()
        }
    }

    /// Starts sessions that bots (or boidctl) queued.
    private func pollQueue() async {
        while !Task.isCancelled {
            if let manager, await manager.startQueued() > 0 { await refresh() }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }

    func refresh() async {
        guard let store else { return }
        do {
            projects = try await store.projects()
            sessions = try await store.sessions()
            bots = try await store.bots()
            accounts = try await store.accounts()
        } catch {
            errorMessage = "\(error)"
        }
        // Open on a project rather than an empty window once there is one.
        if selection == nil, let first = projects.first {
            select(.project(first.id))
        }
    }

    private func refreshBusy() async {
        guard let engine else { return }
        var busy: Set<String> = []
        for bot in bots {
            if await engine.isBusy(bot.id) { busy.insert(bot.id) }
        }
        busyBots = busy
        if isDemo {
            // Lets the CI smoke test check what the UI shows (e.g. no stuck "Thinking…").
            let state: [String: Any] = ["thinkingBots": bots.filter { busy.contains($0.id) }.map(\.name)]
            if let data = try? JSONSerialization.data(withJSONObject: state) {
                try? data.write(to: paths.root.appendingPathComponent("ui-state.json"))
            }
        }
    }

    func select(_ selection: Selection?) {
        self.selection = selection
        transcript = []
        Task { await loadTranscript() }
    }

    func loadTranscript() async {
        guard let store, case .session(let id) = selection else { return }
        let messages = (try? await store.inbox(id, unreadOnly: false)) ?? []
        let events = (try? await store.events(sessionID: id)) ?? []
        var items = messages.map {
            TranscriptItem(id: "m\($0.id)", date: $0.createdAt, kind: .prompt(from: $0.sender), text: $0.body)
        }
        items += events.compactMap { stored in
            let text = stored.event.displayText
            switch stored.event {
            case .other, .started, .sessionIdentified: return nil
            default: return TranscriptItem(id: "e\(stored.id)", date: stored.createdAt, kind: .event(stored.event), text: text)
            }
        }
        transcript = items.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
    }

    // MARK: Projects

    func addProject(at url: URL) async {
        guard let store else { return }
        do {
            let project = try await store.addProject(path: url.path)
            await refresh()
            select(.project(project.id))
        } catch {
            errorMessage = "\(error)"
        }
    }

    func update(_ project: Project) async {
        guard let store else { return }
        do {
            try await store.updateProject(project)
            await refresh()
        } catch {
            errorMessage = "\(error)"
        }
    }

    func removeProject(_ id: String) async {
        try? await store?.removeProject(id)
        if selection == .project(id) || selectedSession?.projectID == id { selection = nil }
        await refresh()
    }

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

    func findSuggestedFolders() async {
        let found = await Task.detached { FolderSuggestions.find() }.value
        let known = Set(projects.map { URL(fileURLWithPath: $0.path).standardizedFileURL.path })
        suggestedFolders = found.filter { !known.contains($0.standardizedFileURL.path) }
    }

    /// ⌘N: the project's page (the current one by default), cursor in its message box.
    func newSession(in project: Project? = nil) {
        guard let project = project ?? selectedProject ?? projects.first else {
            chooseProjectFolder()
            return
        }
        if selection != .project(project.id) { select(.project(project.id)) }
        composerFocusTick += 1
    }

    // MARK: Sessions

    func open(_ draft: NewSession) async {
        guard let manager else { return }
        do {
            let session = try await manager.open(draft, worktreesDir: paths.worktreesDir)
            await refresh()
            select(.session(session.id))
        } catch {
            errorMessage = "\(error)"
        }
    }

    func send(_ message: String) async {
        guard let manager, let session = selectedSession else { return }
        let id = session.id
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        do {
            // A session opened empty takes its title from the first message.
            if session.externalID == nil, !transcript.contains(where: { if case .prompt = $0.kind { return true } else { return false } }) {
                try await store?.renameSession(id, title: NewSession.title(from: text))
            }
            try await manager.send(sessionID: id, message: text)
            await loadTranscript()
        } catch {
            errorMessage = "\(error)"
        }
    }

    func stop(_ sessionID: String? = nil) async {
        guard let manager, let id = sessionID ?? selectedSession?.id else { return }
        do {
            try await manager.stop(sessionID: id)
        } catch {
            errorMessage = "\(error)"
        }
    }

    /// Takes effect from the session's next message.
    func setModel(_ model: String?, effort: Effort?, for session: Session) async {
        guard let store else { return }
        do {
            try await store.setModel(session.id, model: model, effort: effort)
            await refresh()
        } catch {
            errorMessage = "\(error)"
        }
    }

    /// Saves a session's agent, model and effort as its project's defaults.
    func makeDefault(from session: Session) async {
        guard var project = project(session.projectID) else { return }
        project.defaultAgent = session.agent
        project.defaultModel = session.model
        project.defaultEffort = session.effort
        await update(project)
    }

    /// Model names already used with an agent, newest first, for the picker.
    func usedModels(for agent: AgentKind) -> [String] {
        var seen: [String] = []
        let names = sessions.reversed().filter { $0.agent == agent }.compactMap(\.model)
            + projects.filter { $0.defaultAgent == agent }.compactMap(\.defaultModel)
            + bots.filter { $0.agent == agent }.compactMap(\.model)
        for name in names where !name.isEmpty && !seen.contains(name) { seen.append(name) }
        return seen
    }

    // MARK: Bots

    func toggleBots() {
        showBots.toggle()
        if showBots { Task { await loadBotChat() } }
    }

    /// Opens the bot panel on this bot.
    func openBot(_ id: String) {
        selectedBotID = id
        showBots = true
        Task { await loadBotChat() }
    }

    func editBot(_ bot: Bot) async {
        await update(bot)
        await loadBotChat()
    }

    func createBot(_ bot: Bot) async {
        guard let engine else { return }
        do {
            let saved = try await engine.createBot(bot)
            await refresh()
            selectedBotID = saved.id
            await loadBotChat()
        } catch {
            errorMessage = "\(error)"
        }
    }

    func update(_ bot: Bot) async {
        guard let store else { return }
        do {
            try await store.updateBot(bot)
            await refresh()
        } catch {
            errorMessage = "\(error)"
        }
    }

    func removeBot(_ id: String) async {
        try? await store?.removeBot(id)
        if selectedBotID == id { selectedBotID = nil }
        await refresh()
        await loadBotChat()
    }

    func selectBot(_ id: String) {
        selectedBotID = id
        Task { await loadBotChat() }
    }

    func loadBotChat() async {
        guard let store, let bot = selectedBot else { botChat = []; return }
        botChat = (try? await store.conversation(botID: bot.id)) ?? []
    }

    func sendToBot(_ text: String) async {
        guard let engine, let bot = selectedBot else { return }
        do {
            try await engine.send(botID: bot.id, text: text)
            await loadBotChat()
            await refreshBusy()
        } catch {
            errorMessage = "\(error)"
        }
    }
}
#endif
