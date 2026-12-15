#if os(macOS)
import BoidCore
import Foundation
import Observation

/// What the main area shows.
enum Selection: Hashable {
    case project(String)
    case session(String)
    case draft(UUID)
}

/// An unsent conversation lives in the window, outside the CLI and session store.
@MainActor
@Observable
final class SessionDraft: Identifiable {
    let id = UUID()
    let project: Project
    let source: Session?
    let canIsolate: Bool
    var options: NewSession
    private let preferences: SessionModelPreferences
    private var previousChoices: [AgentKind: SessionModelPreferences.Choice] = [:]
    var sending = false
    var error: String?

    init(project: Project, preferences: SessionModelPreferences, source: Session? = nil, context: String = "") {
        self.project = project
        self.preferences = preferences
        self.source = source
        canIsolate = source == nil && GitWorktree.isRepository(project.path)
        var options = NewSession.defaults(for: project, prompt: context)
        // A pinned project model wins. An effort alone is a fallback for first use.
        if options.model == nil, let saved = preferences.choice(for: options.agent) {
            options.model = saved.model
            options.effort = saved.effort
        }
        if let source {
            options.handoffFrom = source.id
            options.isolation = .folder
            options.permission = .readOnly
        }
        self.options = options
    }

    func switchAgent(to agent: AgentKind) {
        guard options.agent != agent else { return }
        previousChoices[options.agent] = .init(model: options.model, effort: options.effort)
        options.setAgent(agent)
        let saved = previousChoices[agent] ?? preferences.choice(for: agent)
        options.model = saved?.model
        options.effort = saved?.effort
    }

    func chooseModel(_ model: String?, effort: Effort?) {
        options.model = model
        options.effort = effort
        preferences.remember(model, effort: effort, for: options.agent)
    }

    var empty: Bool { options.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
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

/// UI state. Reads everything from `BoidStore` and refreshes when the session
/// manager or the bot engine report a change.
@MainActor
@Observable
final class AppModel {
    let models = ModelLibrary()
    private let modelPreferences: SessionModelPreferences
    private var seededModelPreferences = false
    var projects: [Project] = []
    var sessions: [Session] = [] {
        didSet { sessionByID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) }) }
    }
    private(set) var sessionByID: [String: Session] = [:]
    var bots: [Bot] = []
    var accounts: [Account] = []
    var selection: Selection?
    var transcript: [TranscriptItem] = []
    var showBots = false
    var drafts: [SessionDraft] = []
    var choosingProject = false
    var selectedDraft: SessionDraft? {
        guard case .draft(let id) = selection else { return nil }
        return drafts.first { $0.id == id }
    }
    var memoryEditor: MemoryEntry?
    var terminals: [TerminalKey: NativeTerminal] = [:]
    var sessionDrafts: [String: String] = [:]
    var botDrafts: [String: String] = [:]
    var botFilterID: String?
    var unread: [String: Int] = [:]
    var installedAgents: Set<AgentKind>?
    var sending: Set<String> = []
    var sendingToBots: Set<String> = []
    var renameTarget: Session?
    var renameText = ""
    var showNewBot = false
    var editingBot: Bot?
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
        modelPreferences = SessionModelPreferences(demo: isDemo)
        let paths = isDemo ? DemoMode.makePaths() : BoidPaths.default()
        self.paths = paths
        do {
            let store = try paths.openStore()
            let manager = SessionManager(store: store, paths: paths)
            self.store = store
            self.manager = manager
            self.engine = BotEngine(store: store, manager: manager, paths: paths, boidctl: Self.boidctlPath())
        } catch {
            self.store = nil
            self.manager = nil
            self.engine = nil
            self.errorMessage = String(localized: "Could not open the database: \(String(describing: error))")
        }
        tasks.append(Task { [weak self] in
            let installed = await Task.detached {
                let directories = (ShellEnvironment.current["PATH"] ?? "").split(separator: ":")
                return Set(AgentKind.allCases.filter { agent in
                    let binary = agent == .antigravity ? "agy" : agent.rawValue
                    return directories.contains { FileManager.default.isExecutableFile(atPath: String($0) + "/" + binary) }
                })
            }.value
            self?.installedAgents = isDemo ? Set(AgentKind.allCases) : installed
        })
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

    func runStartedAt(_ sessionID: String) async -> Date? {
        await manager?.runStartedAt(sessionID)
    }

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
        return sessionByID[id]
    }

    var selectedProject: Project? {
        switch selection {
        case .project(let id): return project(id)
        case .session: return project(selectedSession?.projectID)
        case .draft: return project(selectedDraft?.project.id)
        case nil: return nil
        }
    }

    var selectedBot: Bot? { bot(selectedBotID) ?? bots.first }

    // MARK: Observing

    private func observeSessions() async {
        await engine?.start()
        await refresh()
        await refreshUnread()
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
            await refreshUnread()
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
            let latest = try await store.sessions()
            if !seededModelPreferences {
                modelPreferences.seed(from: latest)
                seededModelPreferences = true
            }
            if latest != sessions { sessions = latest }
            bots = try await store.bots()
            accounts = try await store.accounts()
        } catch {
            errorMessage = "\(error)"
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
        if selection != nil { botFilterID = nil }
        guard self.selection != selection else { return }
        if let previous = selectedDraft, previous.empty, !previous.sending {
            drafts.removeAll { $0.id == previous.id }
        }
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
        guard selection == .session(id), !Task.isCancelled else { return }
        transcript = items.sorted { $0.date == $1.date ? $0.id < $1.id : $0.date < $1.date }
    }

    func usageReport(for session: Session) async -> SessionUsage? {
        guard let store, let events = try? await store.events(sessionID: session.id) else { return nil }
        let directory = accounts.first { $0.id == session.accountID }?.configDir
        let demo = isDemo
        return await Task.detached(priority: .utility) {
            SessionUsage.read(agent: session.agent, events: events, configDir: directory, demo: demo)
        }.value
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
        if selection == .project(id) || selectedDraft?.project.id == id { select(nil) }
        drafts.removeAll { $0.project.id == id }
        await refresh()
    }

    // MARK: Sessions

    private func handoffContext(_ source: Session) -> String {
        let task = transcript.first { if case .prompt = $0.kind { return true }; return false }?.text ?? source.title
        let answer = transcript.reversed().compactMap { item -> String? in
            if case .event(.text(let text)) = item.kind { return text }
            return nil
        }.first ?? source.summary
        return String(localized: "Review the work and suggest next steps.\n\nOriginal request\n\(String(task.prefix(2000)))\n\nFrom \(source.agent.displayName)\n\(String(answer.prefix(6000)))")
    }

    func startHandoff(_ session: Session) {
        guard let project = project(session.projectID) else { return }
        let draft = SessionDraft(project: project, preferences: modelPreferences, source: session,
                                 context: handoffContext(session))
        drafts.insert(draft, at: 0)
        select(.draft(draft.id))
    }

    func newSession(in project: Project? = nil) {
        guard let project = project ?? selectedProject ?? (projects.count == 1 ? projects.first : nil) else {
            choosingProject = true
            return
        }
        let draft = SessionDraft(project: project, preferences: modelPreferences)
        drafts.insert(draft, at: 0)
        select(.draft(draft.id))
    }

    func discard(_ draft: SessionDraft) {
        guard !draft.sending else { return }
        if selection == .draft(draft.id) { select(.project(draft.project.id)) }
        drafts.removeAll { $0.id == draft.id }
    }

    func rename(_ session: Session) async {
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        do {
            try await store?.renameSession(session.id, title: name)
            await refresh()
        } catch { errorMessage = String(describing: error) }
    }

    func sendFirstMessage(in draft: SessionDraft) async {
        guard let manager, !draft.sending, drafts.contains(where: { $0.id == draft.id }),
              var ready = draft.options.preparedForSend() else { return }
        if let source = draft.source {
            ready.title = String(localized: "Review · \(source.title)")
        }
        draft.error = nil
        draft.sending = true
        defer { draft.sending = false }
        do {
            let session = try await manager.open(ready, worktreesDir: paths.worktreesDir)
            await refresh()
            if selection == .draft(draft.id) { select(.session(session.id)) }
            drafts.removeAll { $0.id == draft.id }
        } catch {
            draft.error = String(describing: error)
        }
    }

    func send(_ message: String, to id: String) async {
        guard let manager, let target = sessionByID[id], !inTerminal(target), sending.insert(id).inserted else { return }
        defer { sending.remove(id) }
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        do {
            try await manager.send(sessionID: id, message: text)
            if sessionDrafts[id] == message { sessionDrafts[id] = nil }
            if selection == .session(id) { await loadTranscript() }
        } catch {
            errorMessage = "\(error)"
        }
    }

    func stop(_ id: String) async {
        do { try await manager?.stop(sessionID: id) }
        catch { errorMessage = "\(error)" }
    }

    func setPermission(_ permission: PermissionLevel, for session: Session) async {
        guard let store, !sending.contains(session.id), session.status != .running else { return }
        do {
            try await store.setPermission(session.id, permission: permission)
            await refresh()
        } catch { errorMessage = error.localizedDescription }
    }

    /// Takes effect from the session's next message.
    func setModel(_ model: String?, effort: Effort?, for session: Session) async {
        guard let store else { return }
        do {
            try await store.setModel(session.id, model: model, effort: effort)
            modelPreferences.remember(model, effort: effort, for: session.agent)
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

    // MARK: Bots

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
            var updated = bot
            // The bot may have opened its first conversation while its sheet was visible.
            updated.sessionID = try await store.bot(id: bot.id)?.sessionID
            try await store.updateBot(updated)
            await refresh()
        } catch {
            errorMessage = "\(error)"
        }
    }

    func removeBot(_ id: String) async {
        try? await store?.removeBot(id)
        if selectedBotID == id { selectedBotID = nil }
        if botFilterID == id { botFilterID = nil }
        unread[id] = nil
        await refresh()
        await loadBotChat()
    }

    func selectBot(_ id: String) {
        if selectedBotID != id { botChat = [] }
        selectedBotID = id
        showBots = true
        Task { await loadBotChat() }
    }

    func loadBotChat() async {
        guard let store, let bot = selectedBot else { botChat = []; return }
        let messages = (try? await store.conversation(botID: bot.id)) ?? []
        guard selectedBot?.id == bot.id else { return }
        botChat = messages
    }

    func markBotRead(_ id: String) async {
        guard let store, selectedBot?.id == id, showBots else { return }
        let ids = botChat.filter { $0.sender == Address.botAddress(id) && $0.readAt == nil }.map(\.id)
        guard !ids.isEmpty else { return }
        try? await store.markRead(ids)
        await refreshUnread()
    }

    private func refreshUnread() async {
        guard let inbox = try? await store?.inbox(Address.human) else { return }
        let grouped = Dictionary(grouping: inbox, by: \.sender)
        unread = Dictionary(uniqueKeysWithValues: bots.map { ($0.id, grouped[$0.address]?.count ?? 0) })
    }

    func sendToBot(_ text: String, to bot: Bot) async {
        guard let engine, sendingToBots.insert(bot.id).inserted else { return }
        defer { sendingToBots.remove(bot.id) }
        do {
            try await engine.send(botID: bot.id, text: text)
            if botDrafts[bot.id] == text { botDrafts[bot.id] = nil }
            await loadBotChat()
            await refreshBusy()
        } catch {
            errorMessage = "\(error)"
        }
    }
}
#endif
