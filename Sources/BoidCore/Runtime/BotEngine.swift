import Foundation

/// Runs bots.
///
/// A bot's conversation is a hidden session (kind `.bot`) of its own CLI, working
/// in `bots/<id>/`. A message from you resumes that session; its answer is stored
/// in the mailbox as a message from the bot. A bot opens work sessions by running
/// `boidctl session new … --by <bot id>`; the app then starts them.
///
/// Proactive part: when a session the bot opened finishes, fails or needs you, the
/// bot hears about it. At `.report` boid posts a short note itself (no model call);
/// at `.suggest` and `.act` the bot is woken with the event and answers in its chat.
public actor BotEngine {
    private let store: BoidStore
    private let manager: SessionManager
    private let paths: BoidPaths
    /// How the bot should call boidctl (absolute path inside boid.app, or a name on PATH).
    private let boidctl: String

    /// Prompts waiting while the bot is busy, per bot.
    private var queue: [String: [String]] = [:]
    /// The last event id seen before the current run, per bot, to collect its answer.
    private var runStart: [String: Int64] = [:]
    private var lastStatus: [String: SessionStatus] = [:]
    private var observer: Task<Void, Never>?

    /// Yields a bot id whenever that bot's chat changed.
    public nonisolated let changes: AsyncStream<String>
    private let changesContinuation: AsyncStream<String>.Continuation

    public init(store: BoidStore, manager: SessionManager, paths: BoidPaths, boidctl: String = "boidctl") {
        self.store = store
        self.manager = manager
        self.paths = paths
        self.boidctl = boidctl
        let (stream, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(64))
        self.changes = stream
        self.changesContinuation = continuation
    }

    /// Starts watching sessions. Sessions that already finished are not reported again.
    public func start() async {
        guard observer == nil else { return }
        for session in (try? await store.sessions()) ?? [] { lastStatus[session.id] = session.status }
        let stream = await manager.subscribe()
        observer = Task { [weak self] in
            for await sessionID in stream { await self?.sessionChanged(sessionID) }
        }
    }

    public func stop() {
        observer?.cancel()
        observer = nil
    }

    /// Creates a bot with its memory file.
    @discardableResult
    public func createBot(_ bot: Bot) async throws -> Bot {
        let saved = try await store.addBot(bot)
        try prepareFolders(for: saved)
        return saved
    }

    /// You wrote to a bot.
    public func send(botID: String, text: String) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let bot = try await store.bot(id: botID) else { return }
        try await store.send(from: Address.human, to: bot.address, kind: .chat, body: trimmed)
        changesContinuation.yield(botID)
        try await deliver(trimmed, to: bot)
    }

    /// True while the bot is thinking.
    public func isBusy(_ botID: String) async -> Bool {
        guard let bot = try? await store.bot(id: botID), let sessionID = bot.sessionID else { return false }
        return await manager.isRunning(sessionID)
    }

    // MARK: Delivery

    private func deliver(_ prompt: String, to bot: Bot) async throws {
        var bot = bot
        if let sessionID = bot.sessionID, await manager.isRunning(sessionID) {
            queue[bot.id, default: []].append(prompt)
            return
        }
        try prepareFolders(for: bot)
        let workdir = paths.botWorkdir(bot.id).path
        let projects = try await store.projects()
        try Instructions.writeBot(agent: bot.agent, content: try BotBrief.render(bot: bot, projects: projects,
                                                                                    paths: paths, boidctl: boidctl),
                                  workdir: workdir)
        let session: Session
        if let id = bot.sessionID, let existing = try await store.session(id: id), existing.agent == bot.agent {
            session = existing
            if existing.model != bot.model {
                try await store.setModel(existing.id, model: bot.model, effort: existing.effort)
            }
        } else {
            // First message, or the bot switched CLI: start a fresh conversation.
            session = try await store.createSession(goalID: nil, title: bot.name, agent: bot.agent, workdir: workdir,
                                                    model: bot.model, permission: .full, startedBy: bot.id,
                                                    kind: .bot)
            bot.sessionID = session.id
            try await store.updateBot(bot)
        }
        runStart[bot.id] = try await store.events(sessionID: session.id).last?.id ?? 0
        try await manager.start(sessionID: session.id, prompt: prompt)
        changesContinuation.yield(bot.id)
    }

    private func prepareFolders(for bot: Bot) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: paths.botWorkdir(bot.id), withIntermediateDirectories: true)
        let memory = paths.botMemory(bot.id)
        try fm.createDirectory(at: memory.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: memory.path) {
            try "# \(bot.name)\n".write(to: memory, atomically: true, encoding: .utf8)
        }
    }

    // MARK: Watching sessions

    private func sessionChanged(_ sessionID: String) async {
        guard let session = try? await store.session(id: sessionID) else { return }
        if session.kind == .bot {
            await botSessionChanged(session)
            return
        }
        let previous = lastStatus[session.id]
        lastStatus[session.id] = session.status
        guard previous != session.status, let botID = session.botID,
              session.status.isFinished || session.status == .waitingHuman,
              session.status != .cancelled,
              let bot = try? await store.bot(id: botID) else { return }
        var projectName: String?
        if let projectID = session.projectID { projectName = try? await store.project(id: projectID)?.name }
        let event = BotBrief.event(for: session, projectName: projectName)
        switch bot.proactivity {
        case .report:
            _ = try? await store.send(from: bot.address, to: Address.human, kind: .done, body: event.note,
                                      sessionID: session.id)
            changesContinuation.yield(bot.id)
        case .suggest, .act:
            try? await deliver(event.prompt, to: bot)
        }
    }

    private func botSessionChanged(_ session: Session) async {
        let botID = session.startedBy
        guard session.status.isFinished, let start = runStart[botID] else { return }
        runStart[botID] = nil
        let events = (try? await store.events(sessionID: session.id, after: start)) ?? []
        var texts: [String] = []
        var failure: String?
        var result = ""
        for stored in events {
            switch stored.event {
            case .text(let text): texts.append(text)
            case .completed(let text, let isError, _): if isError { failure = text } else { result = text }
            case .rateLimited(let message, _): failure = message
            default: break
            }
        }
        var body = texts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if let failure { body = body.isEmpty ? failure : body + "\n\n" + failure }
        if body.isEmpty { body = result.isEmpty ? session.summary : result }
        if let bot = try? await store.bot(id: botID) {
            _ = try? await store.send(from: bot.address, to: Address.human,
                                      kind: failure == nil ? .chat : .escalate, body: body)
            changesContinuation.yield(botID)
            if var waiting = queue[botID], !waiting.isEmpty {
                await manager.wait(for: session.id)
                let next = waiting.removeFirst()
                queue[botID] = waiting
                try? await deliver(next, to: bot)
            }
        }
    }
}

/// The text a bot starts from, and the events it is woken with.
public enum BotBrief {
    public static func render(bot: Bot, projects: [Project], paths: BoidPaths, boidctl: String) throws -> String {
        let mine = projects.filter { bot.projectIDs.contains($0.id) }
        let projectLines = mine.isEmpty
            ? "- (none yet: you cannot open sessions until the user gives you a project)"
            : mine.map { "- \($0.name): \($0.path) · default \($0.defaultAgent.rawValue)"
                + ($0.defaultEffort.map { " · effort \($0.rawValue)" } ?? "") }.joined(separator: "\n")
        let global = (try? String(contentsOf: paths.globalMemory, encoding: .utf8)) ?? ""
        let own = (try? String(contentsOf: paths.botMemory(bot.id), encoding: .utf8)) ?? ""
        let rule: String
        switch bot.proactivity {
        case .report:
            rule = "Report only. Never open a session unless the user asks for it in this chat."
        case .suggest:
            rule = "Suggest. When you see work worth doing, propose it in one or two lines and ask. Open a session only after the user agrees."
        case .act:
            rule = "Act. You may open sessions in your projects without asking when it clearly helps, then say what you started and why."
        }
        let ctl = CommandSpec.quote(boidctl)
        return """
        # You are \(bot.name), a bot in boid

        boid is an agent development environment on the user's Mac. The user works in projects;
        each project has sessions, and each session is one Claude Code, Codex or Antigravity run
        with its own model and thinking effort. You are a long-lived assistant next to that work:
        you talk with the user here and open or watch sessions for them.

        ## Personality and standing instructions
        \(bot.soul.isEmpty ? "(none yet)" : bot.soul)

        ## How proactive you are
        \(rule)
        Whatever the level: never spend money, delete data, or push to main without asking first.

        ## Projects you may work in
        \(projectLines)

        ## Opening and following sessions
        Run these with your shell tool. Keep prompts self-contained: the session does not see this chat.
        - Open: \(ctl) session new --project <name> --by \(bot.id) [--agent claude|codex|antigravity] [--model M] [--effort low|medium|high|xhigh|max] [--title T] "<prompt>"
          Leave out agent, model and effort to use the project's defaults. Pick a cheaper model or
          lower effort for small jobs and a higher one for hard ones.
        - List: \(ctl) sessions [--project <name>]
        - Read what a session did: \(ctl) events <session-id>
        boid starts the session within a few seconds and tells you when it finishes or needs the user.

        ## Memory
        Memory is plain Markdown under \(paths.memoryDir.path):
        - global/user.md: facts about the user. Everyone reads it. Add to it only when the user tells you something about themselves.
        - bots/\(bot.id)/MEMORY.md: your own notes. Keep it short; edit it freely.
        - projects/<name>/PROJECT.md: facts about one project, read by sessions in that project.
        Never read or write another bot's folder; ask that bot instead.

        ## What you remember about the user
        \(global.isEmpty ? "(nothing yet)" : global)

        ## Your notes
        \(own.isEmpty ? "(nothing yet)" : own)

        Answer in the user's language, briefly, results first.
        """
    }

    public struct Event: Sendable, Equatable {
        /// Posted as-is for bots that only report.
        public var note: String
        /// Sent to bots that suggest or act.
        public var prompt: String
    }

    public static func event(for session: Session, projectName: String?) -> Event {
        let place = projectName.map { " in \($0)" } ?? ""
        let what: String
        switch session.status {
        case .done: what = "finished"
        case .failed: what = "failed"
        case .waitingHuman: what = "is waiting for the user"
        default: what = session.status.rawValue
        }
        let summary = session.summary.isEmpty ? "" : ": \(session.summary)"
        let note = "\(session.title)\(place) \(what)\(summary)"
        let prompt = """
        [boid event] Session "\(session.title)" (\(session.id))\(place) \(what)\(summary).
        Tell the user what this means in a line or two, following your proactivity level.
        Use `boidctl events \(session.id)` if you need the details.
        """
        return Event(note: note, prompt: prompt)
    }
}

extension Instructions {
    /// Writes a bot's whole brief into its instructions file (the bot folder is boid's own).
    static func writeBot(agent: AgentKind, content: String, workdir: String) throws {
        let url = URL(fileURLWithPath: workdir).appendingPathComponent(agent.instructionsFileName)
        try FileManager.default.createDirectory(atPath: workdir, withIntermediateDirectories: true)
        try merge(existing: (try? String(contentsOf: url, encoding: .utf8)) ?? "", block: content)
            .write(to: url, atomically: true, encoding: .utf8)
    }
}
