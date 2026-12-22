import Foundation

extension Bot {
    func canWork(in projectID: String?, folder: String, paths: BoidPaths) -> Bool {
        if let projectID { return projectIDs.contains(projectID) }
        return paths.isRunFolder(folder)
    }
}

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
    private struct Delivery {
        let prompt: String
        let sourceID: String?
        var messageID: Int64?
    }
    private var queue: [String: [Delivery]] = [:]
    private var sourceByBot: [String: String] = [:]
    /// The last event id seen before the current run, per bot, to collect its answer.
    private var runStart: [String: Int64] = [:]
    /// Bots whose next run is being set up (not started yet).
    private var preparing: Set<String> = []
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

    /// Steer only the active conversation. Keep work reports and the normal
    /// message queue on their existing delivery path.
    public func steer(botID: String, text: String) async throws {
        guard let bot = try await store.bot(id: botID), let id = bot.sessionID,
              runStart[botID] != nil, !preparing.contains(botID) else { throw SessionManagerError.notActive }
        try await manager.steerCurrent(id, message: text, recipient: bot.address)
        changesContinuation.yield(botID)
    }

    /// You wrote to a bot.
    public func send(botID: String, text: String) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let bot = try await store.bot(id: botID) else { return }
        let message = try await store.send(from: Address.human, to: bot.address, kind: .chat, body: trimmed,
                                           delivery: isBusy(botID) ? .queue : nil)
        changesContinuation.yield(botID)
        try await deliver(Delivery(prompt: trimmed, sourceID: nil, messageID: message.id), to: bot)
    }

    public func queuedMessageIDs(_ botID: String) -> Set<Int64> {
        Set((queue[botID] ?? []).compactMap(\.messageID))
    }

    /// True while the bot owes an answer: from a message (or event) until its
    /// reply is in the chat, and while more messages wait in its queue.
    ///
    /// This is about the conversation, not the process: a CLI can take a moment
    /// (or, when something holds it open, much longer) to exit after it answered,
    /// and the chat must not keep saying "Thinking…" meanwhile.
    public func isBusy(_ botID: String) -> Bool {
        runStart[botID] != nil || preparing.contains(botID) || !(queue[botID] ?? []).isEmpty
    }

    // An empty set still means the bot is busy, with no waiting user messages.
    func pendingDeliveries() -> [String: Set<Int64>] {
        let ids = Set(runStart.keys).union(preparing).union(queue.keys)
        return Dictionary(uniqueKeysWithValues: ids.filter(isBusy).map { ($0, queuedMessageIDs($0)) })
    }

    // MARK: Delivery

    private func deliver(_ prompt: Delivery, to bot: Bot) async throws {
        // Busy (answer not posted yet, or the CLI still exiting): wait in line.
        if isBusy(bot.id) {
            queue[bot.id, default: []].append(prompt)
            changesContinuation.yield(bot.id)
            return
        }
        if let sessionID = bot.sessionID, await manager.isRunning(sessionID) {
            queue[bot.id, default: []].append(prompt)
            changesContinuation.yield(bot.id)
            return
        }
        try await run(prompt, for: bot)
    }

    /// Starts one run of the bot's conversation.
    private func run(_ delivery: Delivery, for bot: Bot) async throws {
        preparing.insert(bot.id)
        defer { preparing.remove(bot.id) }
        var bot = bot
        try prepareFolders(for: bot)
        let workdir = paths.botWorkdir(bot.id).path
        let projects = try await store.projects()
        let brief = try BotBrief.render(bot: bot, projects: projects, paths: paths, boidctl: boidctl)
        let changed = try Instructions.writeBot(agent: bot.agent, content: brief, workdir: workdir)
        let session: Session
        if let id = bot.sessionID, let existing = try await store.session(id: id), existing.agent == bot.agent {
            session = existing
            if existing.model != bot.model || existing.effort != bot.effort {
                try await store.setModel(existing.id, model: bot.model, effort: bot.effort)
            }
        } else {
            // First message, or the bot switched CLI: start a fresh conversation.
            session = try await store.createSession(goalID: nil, title: bot.name, agent: bot.agent, workdir: workdir,
                                                    model: bot.model, effort: bot.effort, permission: .full, startedBy: bot.id,
                                                    kind: .bot)
            bot.sessionID = session.id
            try await store.updateBot(bot)
        }
        sourceByBot[bot.id] = delivery.sourceID
        runStart[bot.id] = try await store.events(sessionID: session.id).last?.id ?? 0
        do {
            var prompt = delivery.prompt
            // Command expansion requires the slash at byte zero.
            if changed, session.externalID != nil, ComposerCommand(prompt) != nil {
                await manager.disconnectIdle(sessionID: session.id)
            } else if changed, session.externalID != nil {
                // Resumed CLIs may still have the previous instructions in context.
                prompt = """
                [boid update] Read \(bot.agent.instructionsFileName) again for your current instructions.
                Standalone sessions are available without a project. For example, to delegate to Claude:
                \(CommandSpec.quote(boidctl)) session new --by \(bot.id) --agent claude "<prompt>"

                \(prompt)
                """
            }
            try await manager.start(sessionID: session.id, prompt: prompt)
        } catch {
            // A launch failure already marked the session failed, and the bot
            // posts that; anything else would otherwise leave it "Thinking…".
            if let stored = try? await store.session(id: session.id), !stored.status.isFinished {
                runStart[bot.id] = nil
            }
            changesContinuation.yield(bot.id)
            throw error
        }
        changesContinuation.yield(bot.id)
    }

    private func prepareFolders(for bot: Bot) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: paths.botWorkdir(bot.id), withIntermediateDirectories: true)
        try fm.createDirectory(at: paths.botNotes(bot.id), withIntermediateDirectories: true)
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
              let bot = try? await store.bot(id: botID),
              bot.canWork(in: session.projectID, folder: session.workdir, paths: paths) else { return }
        var projectName: String?
        if let id = session.projectID { projectName = try? await store.project(id: id)?.name }
        let event = BotBrief.event(for: session, projectName: projectName)
        switch bot.alwaysOn ? bot.proactivity : .report {
        case .report:
            _ = try? await store.send(from: bot.address, to: Address.human, kind: .done, body: event.note,
                                      sessionID: session.id)
            changesContinuation.yield(bot.id)
        case .suggest, .act:
            do {
                try await deliver(Delivery(prompt: event.prompt, sourceID: session.id), to: bot)
            } catch {
                _ = try? await store.send(from: bot.address, to: Address.human, kind: .escalate,
                                          body: event.note, sessionID: session.id)
                changesContinuation.yield(bot.id)
            }
        }
    }

    private func botSessionChanged(_ session: Session) async {
        let botID = session.startedBy
        if session.status.isFinished, let start = runStart[botID] {
            let sourceID = sourceByBot.removeValue(forKey: botID)
            // Reading attachments and posting to the mailbox both yield. Keep
            // new commands queued until this answer is actually in the chat.
            await postAnswer(of: session, botID: botID, after: start, sourceID: sourceID)
            runStart[botID] = nil
            changesContinuation.yield(botID)
        }
        // Next queued message: only once the answer is posted and the CLI has
        // exited (a resumed run cannot start while the old process is alive).
        // The manager reports the exit too, so this runs again when it happens.
        guard runStart[botID] == nil, !preparing.contains(botID), !(queue[botID] ?? []).isEmpty else { return }
        guard !(await manager.isRunning(session.id)) else { return }
        guard let bot = try? await store.bot(id: botID),
              var waiting = queue[botID], !waiting.isEmpty, runStart[botID] == nil, !preparing.contains(botID) else { return }
        let next = waiting.removeFirst()
        queue[botID] = waiting
        changesContinuation.yield(botID)
        if let id = next.sourceID {
            guard let work = try? await store.session(id: id), work.botID == bot.id,
                  bot.canWork(in: work.projectID, folder: work.workdir, paths: paths) else {
                await botSessionChanged(session)
                return
            }
            if !bot.alwaysOn || bot.proactivity == .report {
                _ = try? await store.send(from: bot.address, to: Address.human, kind: .done,
                                          body: BotBrief.event(for: work, projectName: nil).note, sessionID: id)
                changesContinuation.yield(botID)
                await botSessionChanged(session)
                return
            }
        }
        do {
            try await run(next, for: bot)
        } catch {
            _ = try? await store.send(from: bot.address, to: Address.human, kind: .escalate,
                                      body: "Could not start: \(error)")
            changesContinuation.yield(botID)
        }
    }

    private func postAnswer(of session: Session, botID: String, after start: Int64, sourceID: String?) async {
        let events = (try? await store.events(sessionID: session.id, after: start)) ?? []
        var screenshots: [Int64: [URL]] = [:]
        if session.agent == .codex {
            var config: String?
            if let id = session.accountID { config = try? await store.account(id: id)?.configDir }
            screenshots = CodexScreenshots.read(events: events, configDir: config, directory: paths.mediaDir)
        }
        var texts: [String] = []
        var failure: String?
        var result = ""
        for stored in events {
            switch stored.event {
            case .text(let text): texts.append(text)
            case .image(let url): texts.append("![](<\(url.absoluteString)>)")
            case .toolUse:
                for url in screenshots[stored.id] ?? [] { texts.append("![](<\(url.absoluteString)>)") }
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
                                      kind: failure == nil ? .chat : .escalate, body: body, sessionID: sourceID)
        }
    }
}

/// The text a bot starts from, and the events it is woken with.
public enum BotBrief {
    public static func render(bot: Bot, projects: [Project], paths: BoidPaths, boidctl: String) throws -> String {
        let mine = projects.filter { bot.projectIDs.contains($0.id) }
        let projectLines = mine.isEmpty
            ? "- No project folders assigned. Standalone sessions are available."
            : mine.map { "- \($0.name): \($0.path) · default \($0.defaultAgent.rawValue)"
                + ($0.defaultEffort.map { " · effort \($0.rawValue)" } ?? "") }.joined(separator: "\n")
        let memory = WorkspaceMemory.Context(paths: paths, botID: bot.id)
        let rule: String
        switch bot.proactivity {
        case .report:
            rule = "Report only. Never open a session unless the user asks for it in this chat."
        case .suggest:
            rule = "Suggest. When you see work worth doing, propose it in one or two lines and ask. Open a session only after the user agrees."
        case .act:
            rule = "Act. You may open standalone sessions or sessions in assigned projects without asking when it clearly helps, then say what you started and why."
        }
        let ctl = CommandSpec.quote(boidctl)
        return """
        # You are \(bot.name), a bot in boid

        You coordinate Claude Code, Codex and Antigravity sessions on the user's Mac.
        Sessions can run independently or in an assigned project. Each has its own model and thinking effort.

        ## Personality and standing instructions
        \(bot.soul.isEmpty ? "(none yet)" : bot.soul)

        ## How proactive you are
        \(rule)
        Whatever the level: never spend money, delete data, or push to main without asking first.

        ## Projects you may work in
        \(projectLines)

        ## Opening and following sessions
        Use your shell tool. Make each prompt self-contained because workers cannot see this chat.
        - For research, writing, planning or other tasks that need no project files, open a standalone session.
          No project is required. Do not ask the user to assign one. An explicit request to start a session is approval.
          Example for Claude: \(ctl) session new --by \(bot.id) --agent claude "<prompt>"
          Each standalone session gets its own folder and global memory. Use the requested agent.
        - For work that needs a project, use --project only with a project listed above.
          If the requested project is missing, ask for access. Never substitute a different folder.
          Use --isolation worktree only for a Git project. Projects supply their own defaults.
        - Options: \(ctl) session new --by \(bot.id) [--project <name>] [--agent claude|codex|antigravity] [--model M] [--effort low|medium|high|xhigh|max|ultra] [--title T] "<prompt>"
        - List: \(ctl) sessions [--project <name>]
        - Read project defaults: \(ctl) project config --project <name>. Only when the user asks, use project set to change them.
        - Read what a session did: \(ctl) events <session-id>
        boid starts the session within a few seconds and tells you when it finishes or needs the user.

        \(memory.guide(permission: .full))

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
    static func writeBot(agent: AgentKind, content: String, workdir: String) throws -> Bool {
        let url = URL(fileURLWithPath: workdir).appendingPathComponent(agent.instructionsFileName)
        try FileManager.default.createDirectory(atPath: workdir, withIntermediateDirectories: true)
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let updated = merge(existing: existing, block: content)
        guard existing != updated else { return false }
        try updated.write(to: url, atomically: true, encoding: .utf8)
        return true
    }
}
