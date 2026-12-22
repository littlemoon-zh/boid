#if os(macOS)
import BoidCore
import Foundation
import Observation

/// What the main area shows.
enum Selection: Hashable, Codable {
    case bot(String)
    case project(String)
    case session(String)
    case draft(UUID)
}

/// An unsent conversation lives in the window, outside the CLI and session store.
@MainActor
@Observable
final class SessionDraft: Identifiable {
    let id = UUID()
    var project: Project? { options.project }
    let source: Session?
    private(set) var canIsolate: Bool
    var options: NewSession
    private let preferences: SessionModelPreferences
    private var previousChoices: [AgentKind: SessionModelPreferences.Choice] = [:]
    var sending = false
    var error: String?
    var handoffContext = ""
    var preparingContext = false

    enum Purpose {
        case review, continueTask

        var instruction: String {
            switch self {
            case .review: String(localized: "Review the work and suggest next steps.")
            case .continueTask: String(localized: "Continue the task from the latest user guidance. Check the current files before acting.")
            }
        }
    }

    var purpose = Purpose.review {
        didSet {
            guard source != nil, oldValue != purpose else { return }
            let original = oldValue.instruction
            var notes = options.prompt
            if notes.hasPrefix(original) { notes.removeFirst(original.count) }
            notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
            options.prompt = purpose.instruction + (notes.isEmpty ? "" : "\n\n" + notes)
        }
    }

    init(project: Project?, preferences: SessionModelPreferences, source: Session? = nil, context: String = "") {
        self.preferences = preferences
        self.source = source
        canIsolate = source == nil && project.map { GitWorktree.isRepository($0.path) } == true
        var options = NewSession.defaults(for: project, prompt: context)
        // A pinned project model wins. An effort alone is a fallback for first use.
        if options.model == nil, let saved = preferences.choice(for: options.agent) {
            options.model = saved.model
            options.effort = saved.effort
        }
        if let source {
            options.handoffFrom = source.id
            options.prompt = Purpose.review.instruction
            handoffContext = context
            options.isolation = .folder
            options.permission = .readOnly
        }
        self.options = options
    }

    func changeProject(to project: Project?) {
        guard source == nil, !sending, options.project?.id != project?.id else { return }
        // Preserve the prompt and agent choices. Folder permissions and routing
        // belong to the old location and need a fresh selection.
        options.project = project
        options.isolation = project?.defaultIsolation ?? .folder
        options.permission = (project?.defaultPermission ?? .edit).supported(by: options.agent)
        options.startedBy = Address.you
        canIsolate = project.map { GitWorktree.isRepository($0.path) } == true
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
    var delivery: MessageDelivery? = nil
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
    private(set) var botSessionByID: [String: Session] = [:]
    private var nextModelProfiles: [AgentKind: String] = [:]

    func modelSource(for agent: AgentKind, session: Session? = nil) -> ModelSource {
        if let session, session.agent == agent {
            if let id = session.accountID {
                let profile = accounts.first { $0.id == id && $0.agent == agent }
                return ModelSource(agent: agent, configDir: profile?.configDir, blocked: profile?.isAvailable() != true)
            }
            if session.attempts > 0 || session.externalID != nil {
                return ModelSource(agent: agent, configDir: nil)
            }
        }
        let dir = nextModelProfiles[agent]
        let blocked = dir == nil && accounts.contains { $0.agent == agent && !$0.isRemoved }
        return ModelSource(agent: agent, configDir: dir, blocked: blocked)
    }
    var selection: Selection?
    var transcript: [TranscriptItem] = []
    var queuedInputs: [QueuedInput] = []
    var activeSessionID: String?
    var queuedBotMessages: Set<Int64> = []
    @ObservationIgnored private var transcriptRevision = 0
    @ObservationIgnored private var resolvedScreenshots: [Int64: [URL]] = [:]
    @ObservationIgnored private var resolvedThrough: Int64 = 0
    var drafts: [SessionDraft] = []
    var selectedDraft: SessionDraft? {
        guard case .draft(let id) = selection else { return nil }
        return drafts.first { $0.id == id }
    }
    var memoryEditor: MemoryEntry?
    var terminals: [TerminalKey: NativeTerminal] = [:]
    var sessionDrafts: [String: String] = [:]
    var botDrafts: [String: String] = [:]
    var unread: [String: Int] = [:]
    var installedAgents: Set<AgentKind>?
    var sending: Set<String> = []
    var sendingToBots: Set<String> = []
    var renameTarget: Session?
    var renameText = ""
    var showNewBot = false
    var editingBot: Bot?
    private(set) var lastBotID: String?
    private(set) var botChatLoaded = false
    var botChat: [MailMessage] = []
    var busyBots: Set<String> = []
    var errorMessage: String?

    let paths: BoidPaths
    let store: BoidStore?
    private let runtime: RuntimeClient?
    private var live: RuntimeSnapshot?
    private(set) var connectionIssue: String?
    private var selectionKey: String { "boid.lastSelection." + paths.root.path }

    func commands(for source: SlashSource, refresh: Bool) async -> [AgentCommand]? {
        guard !isDemo else { return [] }
        if !refresh, let id = source.sessionID,
           case .commands(let commands?) = try? await runtime?.perform(.commands(id)) { return commands }
        let session = source.sessionID.flatMap { sessionByID[$0] ?? botSessionByID[$0] }
        let profile = modelSource(for: source.agent, session: session)
        guard !profile.blocked, source.accountID == session?.accountID else { return nil }
        return await CLIReader.commands(source.agent, configDir: profile.configDir, cwd: source.cwd)
    }

    func releaseIdleSession(_ id: String) async {
        _ = try? await runtime?.perform(.disconnectIdle(id))
    }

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
            if isDemo {
                let env = try DemoMode.environment(paths: paths, fakeagent: Self.helperPath("fakeagent"))
                let manager = SessionManager(store: store, paths: paths, boidctl: Self.boidctlPath(), baseEnvironment: env)
                let engine = BotEngine(store: store, manager: manager, paths: paths, boidctl: Self.boidctlPath())
                let demo = RuntimeService(paths: paths, manager: manager, engine: engine)
                self.store = store
                self.runtime = RuntimeClient(demo: demo)
                tasks.append(Task { [weak self] in
                    await demo.start()
                    await self?.startDemo(store: store, manager: manager, engine: engine)
                })
            } else {
                self.runtime = try RuntimeClient(root: paths.root) { try await DaemonLauncher.launch(paths: paths) }
                self.store = store
            }
        } catch {
            self.store = nil
            self.runtime = nil
            self.errorMessage = isDemo ? "Demo mode: \(error)" :
                String(localized: "Could not open the database: \(String(describing: error))")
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
        tasks.append(Task { [weak self] in await self?.observeRuntime() })
    }

    private func startDemo(store: BoidStore, manager: SessionManager, engine: BotEngine) async {
        do {
            let seeded = try await DemoMode.seed(store: store, manager: manager, engine: engine, paths: paths)
            await refresh()
            if selection == nil { selectBot(seeded.bot.id) }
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
        live?.started[sessionID]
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
        case .draft: return project(selectedDraft?.project?.id)
        case .bot, nil: return nil
        }
    }

    var selectedBot: Bot? {
        guard case .bot(let id) = selection else { return nil }
        return bot(id)
    }

    var reportingBot: Bot? { bot(selectedSession?.botID) }

    func threads(for bot: Bot) -> [Session] {
        sessions.filter { $0.botID == bot.id }.sorted { a, b in
            let active = SessionFilter.active
            if active.matches(a) != active.matches(b) { return active.matches(a) }
            return a.updatedAt > b.updatedAt
        }
    }

    // MARK: Observing

    /// The daemon only signals revisions. Re-read SQLite on first attach and
    /// after every gap, so a missed notification cannot lose transcript rows.
    private func observeRuntime() async {
        guard let runtime, let store else { return }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev"
        await refresh()
        if !isDemo, selection == nil, let data = UserDefaults.standard.data(forKey: selectionKey),
           let saved = try? JSONDecoder().decode(Selection.self, from: data) {
            switch saved {
            case .session(let id) where sessionByID[id] != nil: select(saved)
            case .bot(let id) where bot(id) != nil: select(saved)
            case .project(let id) where project(id) != nil: select(saved)
            default: break
            }
        }
        var previous: UUID?
        var failures = 0
        while !Task.isCancelled {
            do {
                let state = try await runtime.snapshot(after: previous, build: build)
                connectionIssue = nil
                failures = 0
                if previous != state.revision {
                    previous = state.revision
                    live = state
                    await refresh()
                    await refreshBusy()
                    if selectedSession != nil { await loadTranscript() }
                    if selectedBot != nil { await loadBotChat() }
                    await refreshUnread()
                    // Coalesce bursts of tool and token events from parallel agents.
                    try await Task.sleep(for: .milliseconds(75))
                } else if let latest = try? await store.projects(), latest != projects {
                    projects = latest
                }
            } catch {
                previous = nil
                failures += 1
                if failures >= 2 { connectionIssue = (error as? LocalizedError)?.errorDescription ?? "\(error)" }
                try? await Task.sleep(for: .seconds(min(10, failures)))
            }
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
            botSessionByID = Dictionary(uniqueKeysWithValues: try await store.botSessions().map { ($0.id, $0) })
            accounts = try await store.accounts()
            // A draft has no account ID until its first send. Use the same
            // profile selection as SessionManager instead of the shell default.
            var profiles: [AgentKind: String] = [:]
            for agent in Set(accounts.map(\.agent)) {
                profiles[agent] = try await store.pickAccount(for: agent, requiringDirectory: true)?.configDir
            }
            nextModelProfiles = profiles
        } catch {
            errorMessage = "\(error)"
        }
    }

    private func refreshBusy() async {
        let busy = Set(live?.pending.keys.map { $0 } ?? [])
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
        guard self.selection != selection else { return }
        if let previous = selectedDraft, previous.empty, !previous.sending {
            drafts.removeAll { $0.id == previous.id }
        }
        self.selection = selection
        if !isDemo {
            if case .draft = selection {
                // Drafts are intentionally not persisted.
            } else if let selection, let data = try? JSONEncoder().encode(selection) {
                UserDefaults.standard.set(data, forKey: selectionKey)
            } else { UserDefaults.standard.removeObject(forKey: selectionKey) }
        }
        transcript = []
        queuedInputs = []
        activeSessionID = nil
        queuedBotMessages = []
        resolvedScreenshots = [:]
        resolvedThrough = 0
        botChat = []
        botChatLoaded = false
        if case .bot(let id) = selection {
            lastBotID = id
            Task { await loadBotChat() }
        } else if case .session = selection {
            Task { await loadTranscript() }
        }
    }

    // Queue changes must not wait on image lookup or get dropped when a
    // newer transcript refresh supersedes the one initiated by the composer.
    private func loadPending(_ id: String) async {
        guard let store, selection == .session(id) else { return }
        let running = live?.started[id] != nil
        let pending = (try? await store.queuedInputs(id)) ?? []
        guard selection == .session(id) else { return }
        queuedInputs = pending
        activeSessionID = running ? id : nil
    }

    func loadTranscript() async {
        guard let store, case .session(let id) = selection else { return }
        transcriptRevision += 1
        let revision = transcriptRevision
        let session = selectedSession
        await loadPending(id)
        let messages = (try? await store.inbox(id, unreadOnly: false)) ?? []
        let events = (try? await store.events(sessionID: id)) ?? []
        var newImages: [Int64: [URL]] = [:]
        if let session, session.agent == .codex, !isDemo {
            let config = accounts.first { $0.id == session.accountID }?.configDir
            let directory = paths.mediaDir
            let through = resolvedThrough
            newImages = await Task.detached(priority: .utility) {
                CodexScreenshots.read(events: events, configDir: config, directory: directory, after: through)
            }.value
        }
        guard revision == transcriptRevision, selection == .session(id), !Task.isCancelled else { return }
        // Recheck the current turn while the CLI flushes results, including
        // cases where an intact image event arrives after the rollout.
        resolvedScreenshots = resolvedScreenshots.filter { $0.key <= resolvedThrough }
        resolvedScreenshots.merge(newImages) { _, new in new }
        var items = messages.map {
            TranscriptItem(id: "m\($0.id)", date: $0.createdAt, kind: .prompt(from: $0.sender),
                           text: $0.body, delivery: $0.delivery)
        }
        for stored in events {
            switch stored.event {
            case .other, .started, .sessionIdentified: continue
            case .completed: resolvedThrough = stored.id
            case .text(let text) where session?.agent == .codex && CodexParser.isBrowserCompletion(text): continue
            default: break
            }
            let key = "e\(stored.id)"
            items.append(TranscriptItem(id: key, date: stored.createdAt, kind: .event(stored.event), text: stored.event.displayText))
            for (index, url) in (resolvedScreenshots[stored.id] ?? []).enumerated() {
                items.append(TranscriptItem(id: "\(key)-\(index)", date: stored.createdAt, kind: .event(.image(url)), text: ""))
            }
        }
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

    func update(_ project: Project, replacing original: Project) async {
        guard let store else { return }
        do {
            let saved = try await store.updateProject(project, replacing: original)
            if !saved {
                errorMessage = String(localized: "Project settings changed. Review the current values and try again.")
            }
            await refresh()
        } catch {
            errorMessage = "\(error)"
        }
    }

    func removeProject(_ id: String) async {
        try? await store?.removeProject(id)
        if selection == .project(id) || selectedDraft?.project?.id == id { select(nil) }
        drafts.removeAll { $0.project?.id == id }
        await refresh()
    }

    // MARK: Sessions

    func startHandoff(_ session: Session) {
        let draft = SessionDraft(project: project(session.projectID), preferences: modelPreferences, source: session)
        draft.preparingContext = true
        drafts.insert(draft, at: 0)
        select(.draft(draft.id))
        Task {
            defer { draft.preparingContext = false }
            guard let context = try? await store?.handoffContext(for: session.id) else {
                draft.error = String(localized: "Couldn’t load the handoff context. You can add it manually.")
                return
            }
            draft.handoffContext = context
        }
    }

    func newSession() { newSession(in: selectedProject) }

    func newSession(in project: Project?) {
        let draft = SessionDraft(project: project, preferences: modelPreferences)
        if project == nil, let installedAgents, !installedAgents.contains(draft.options.agent),
           let first = AgentKind.allCases.first(where: installedAgents.contains) {
            draft.switchAgent(to: first)
        }
        drafts.insert(draft, at: 0)
        select(.draft(draft.id))
    }

    func discard(_ draft: SessionDraft) {
        guard !draft.sending else { return }
        if selection == .draft(draft.id) { select(draft.project.map { .project($0.id) }) }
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
        guard let runtime, !draft.sending, drafts.contains(where: { $0.id == draft.id }),
              var ready = draft.options.preparedForSend() else { return }
        if let source = draft.source {
            guard !draft.preparingContext else { return }
            ready.title = draft.purpose == .review
                ? String(localized: "Review · \(source.title)") : String(localized: "Continue · \(source.title)")
            ready.prompt = Handoff.prompt(ready.prompt, context: draft.handoffContext)
        }
        draft.error = nil
        draft.sending = true
        defer { draft.sending = false }
        do {
            guard case .session(let session) = try await runtime.perform(.open(ready, draft.id)) else {
                throw RuntimeFailure("Boid did not return a session.")
            }
            await refresh()
            if selection == .draft(draft.id) { select(.session(session.id)) }
            drafts.removeAll { $0.id == draft.id }
        } catch {
            draft.error = String(describing: error)
        }
    }

    func removeQueued(_ input: QueuedInput) async {
        do {
            try await runtime?.perform(.remove(input))
            await loadPending(input.sessionID)
        } catch { errorMessage = "\(error)" }
    }

    func resumeQueue(_ session: Session) async {
        guard let runtime, !inTerminal(session), sending.insert(session.id).inserted else { return }
        defer { sending.remove(session.id) }
        do {
            try await runtime.perform(.resume(session.id))
            await refresh()
            await loadTranscript()
        } catch { errorMessage = "\(error)" }
    }

    enum SendMode { case send, queue, steer }

    func send(_ message: String, to id: String, mode: SendMode = .send) async {
        guard let runtime, let target = sessionByID[id], !inTerminal(target), sending.insert(id).inserted else { return }
        defer { sending.remove(id) }
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        do {
            switch mode {
            case .send: try await runtime.perform(.send(id, text))
            case .queue: try await runtime.perform(.enqueue(id, text))
            case .steer: try await runtime.perform(.steer(id, text))
            }
            if sessionDrafts[id] == message { sessionDrafts[id] = nil }
            if mode == .queue { await loadPending(id) }
            else if selection == .session(id) { await loadTranscript() }
        } catch {
            errorMessage = "\(error)"
        }
    }

    func stop(_ id: String) async {
        do { try await runtime?.perform(.stop(id)) }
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
        guard let original = project(session.projectID) else { return }
        var project = original
        project.defaultAgent = session.agent
        project.defaultPermission = original.defaultPermission.supported(by: session.agent)
        project.defaultModel = session.model
        project.defaultEffort = session.effort
        await update(project, replacing: original)
    }

    // MARK: Bots

    func createBot(_ bot: Bot) async {
        guard let runtime else { return }
        do {
            guard case .bot(let saved) = try await runtime.perform(.createBot(bot)) else {
                throw RuntimeFailure("Boid did not return the new bot.")
            }
            await refresh()
            selectBot(saved.id)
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
        if selection == .bot(id) { select(nil) }
        if lastBotID == id { lastBotID = nil }
        botDrafts[id] = nil
        unread[id] = nil
        await refresh()
    }

    func selectBot(_ id: String) {
        guard bot(id) != nil else { return }
        select(.bot(id))
    }

    func loadBotChat() async {
        guard let store, let bot = selectedBot else { botChat = []; return }
        let messages = (try? await store.conversation(botID: bot.id)) ?? []
        let pending = live?.pending[bot.id] ?? []
        guard selectedBot?.id == bot.id else { return }
        queuedBotMessages = pending
        botChat = messages
        botChatLoaded = true
    }

    func markBotRead(_ id: String) async {
        guard let store, selection == .bot(id) else { return }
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

    func sendToBot(_ text: String, to bot: Bot, steer: Bool = false) async {
        guard let runtime, sendingToBots.insert(bot.id).inserted else { return }
        defer { sendingToBots.remove(bot.id) }
        do {
            try await runtime.perform(.messageBot(bot.id, text, steer: steer))
            if botDrafts[bot.id] == text { botDrafts[bot.id] = nil }
            await loadBotChat()
            await refreshBusy()
        } catch {
            errorMessage = "\(error)"
        }
    }
}
#endif
