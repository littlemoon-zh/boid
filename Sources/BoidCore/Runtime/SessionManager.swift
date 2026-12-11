import Foundation

public enum SessionManagerError: Error, Equatable, CustomStringConvertible {
    case notFound(String)
    case alreadyRunning(String)

    public var description: String {
        switch self {
        case .notFound(let id): return "session not found: \(id)"
        case .alreadyRunning(let id): return "session already running: \(id)"
        }
    }
}

/// Starts, follows and stops worker sessions.
///
/// Each run is one CLI process. Every event is stored, and the session's status
/// and one-line summary are kept current so the board can just read the store.
public actor SessionManager {
    public typealias OutputHandler = @Sendable (_ sessionID: String, _ output: RunOutput) -> Void

    private let store: BoidStore
    private var adapters: [AgentKind: any AgentAdapter]
    private var runners: [String: ProcessRunner] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    private var starting: Set<String> = []
    private var finalized: Set<String> = []
    private let onOutput: OutputHandler?

    /// Yields a session id whenever that session's row or events changed.
    /// Single consumer (the app's UI); other observers call `subscribe()`.
    public nonisolated let changes: AsyncStream<String>
    private let changesContinuation: AsyncStream<String>.Continuation
    private var subscribers: [UUID: AsyncStream<String>.Continuation] = [:]

    /// How long an account cools down after a rate limit when the CLI gives no reset time.
    public var defaultCooldown: TimeInterval = 60 * 60

    /// How long a CLI may keep running after it reported its result before boid
    /// stops it. Until the process is gone the session still counts as running.
    public private(set) var exitGrace: TimeInterval = 10

    public func setExitGrace(_ seconds: TimeInterval) {
        exitGrace = seconds
    }

    public init(store: BoidStore,
                adapters: [AgentKind: any AgentAdapter] = [:],
                onOutput: OutputHandler? = nil) {
        self.store = store
        var all: [AgentKind: any AgentAdapter] = [:]
        for kind in AgentKind.allCases { all[kind] = adapters[kind] ?? kind.defaultAdapter() }
        self.adapters = all
        self.onOutput = onOutput
        let (stream, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(256))
        self.changes = stream
        self.changesContinuation = continuation
    }

    /// Variables every run gets, e.g. so a bot's `boidctl` finds the same data folder.
    public var baseEnvironment: [String: String] = [:]

    public func setBaseEnvironment(_ environment: [String: String]) {
        baseEnvironment = environment
    }

    private func environment(for session: Session) -> [String: String] {
        var env = baseEnvironment
        env["BOID_SESSION_ID"] = session.id
        if let botID = session.botID ?? (session.kind == .bot ? session.startedBy : nil) { env["BOID_BOT_ID"] = botID }
        return env
    }

    public func setAdapter(_ adapter: any AgentAdapter) {
        adapters[adapter.kind] = adapter
    }

    /// A separate stream of changed session ids, for observers besides the UI.
    public func subscribe() -> AsyncStream<String> {
        let (stream, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(256))
        let id = UUID()
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        return stream
    }

    private func unsubscribe(_ id: UUID) {
        subscribers[id] = nil
    }

    /// Tells every observer that a session changed.
    public func notifyChanged(_ sessionID: String) {
        changesContinuation.yield(sessionID)
        for continuation in subscribers.values { continuation.yield(sessionID) }
    }

    /// Creates a session from a draft (preparing a git worktree if asked) and starts it.
    /// With `queue: true` it is only stored; the app starts it later (`startQueued()`).
    @discardableResult
    public func open(_ draft: NewSession, worktreesDir: URL? = nil, queue: Bool = false) async throws -> Session {
        let id = UUID().uuidString
        var workdir = draft.workdir ?? draft.project?.path ?? FileManager.default.currentDirectoryPath
        var branch: String?
        if draft.isolation == .worktree, let project = draft.project, let worktreesDir,
           GitWorktree.isRepository(project.path) {
            let name = GitWorktree.branchName(for: draft.title, id: id)
            let dir = worktreesDir.appendingPathComponent(project.name, isDirectory: true)
                .appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"), isDirectory: true)
            try GitWorktree.create(repo: project.path, branch: name, at: dir.path)
            workdir = dir.path
            branch = name
        }
        // An empty prompt opens the session without running anything: the first
        // message the person sends starts it.
        let hasPrompt = !draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let session = try await store.createSession(
            goalID: nil, title: draft.title, agent: draft.agent, workdir: workdir, model: draft.model,
            projectID: draft.project?.id, effort: draft.effort, permission: draft.permission,
            startedBy: draft.startedBy, branch: branch, pendingPrompt: queue && hasPrompt ? draft.prompt : nil)
        if hasPrompt {
            // The first prompt goes in the mailbox like every later message, so the
            // transcript can show what the session was asked.
            let sender = draft.startedBy == Address.you ? Address.human : Address.botAddress(draft.startedBy)
            try await store.send(from: sender, to: session.id, kind: .chat, body: draft.prompt, sessionID: session.id)
        }
        notifyChanged(session.id)
        if !queue && hasPrompt { try await start(sessionID: session.id, prompt: draft.prompt) }
        return try await store.session(id: session.id) ?? session
    }

    /// Starts sessions that `boidctl session new` queued. Returns how many started.
    @discardableResult
    public func startQueued() async -> Int {
        guard let queued = try? await store.queuedSessions() else { return 0 }
        var started = 0
        for session in queued where runners[session.id] == nil {
            guard let prompt = session.pendingPrompt else { continue }
            try? await store.clearPendingPrompt(session.id)
            if (try? await start(sessionID: session.id, prompt: prompt)) != nil { started += 1 }
        }
        return started
    }

    /// Creates a session and starts its first run.
    @discardableResult
    public func launch(goalID: String?, title: String, agent: AgentKind, prompt: String,
                       workdir: String, model: String? = nil) async throws -> Session {
        let session = try await store.createSession(goalID: goalID, title: title, agent: agent,
                                                    workdir: workdir, model: model)
        try await start(sessionID: session.id, prompt: prompt)
        return try await store.session(id: session.id) ?? session
    }

    /// Starts a run. If the session already has a CLI session id, the run resumes it,
    /// so this is also how a follow-up message is delivered.
    public func start(sessionID: String, prompt: String) async throws {
        guard runners[sessionID] == nil, !starting.contains(sessionID) else {
            throw SessionManagerError.alreadyRunning(sessionID)
        }
        starting.insert(sessionID)
        defer { starting.remove(sessionID) }

        guard let session = try await store.session(id: sessionID) else {
            throw SessionManagerError.notFound(sessionID)
        }
        let adapter = adapters[session.agent] ?? session.agent.defaultAdapter()

        var account: Account?
        if let accountID = session.accountID {
            account = try await store.account(id: accountID)
        } else if let picked = try await store.pickAccount(for: session.agent) {
            account = picked
            try await store.setAccount(sessionID, accountID: picked.id)
        }

        let request = LaunchRequest(prompt: prompt, workdir: session.workdir, model: session.model,
                                    resumeID: session.externalID, account: account, effort: session.effort,
                                    permission: session.permission, environment: environment(for: session))
        let spec = adapter.command(for: request)
        try FileManager.default.createDirectory(atPath: session.workdir, withIntermediateDirectories: true)

        try await store.incrementAttempts(sessionID)
        try await store.setStatus(sessionID, .running, summary: "Starting…")
        finalized.remove(sessionID)
        notifyChanged(sessionID)

        let runner = ProcessRunner(spec: spec)
        let stream: AsyncStream<RunOutput>
        do {
            stream = try runner.start(parser: adapter.makeParser())
        } catch {
            try? await store.setStatus(sessionID, .failed, summary: "Could not launch \(spec.executable): \(error)")
            notifyChanged(sessionID)
            throw error
        }
        runners[sessionID] = runner
        tasks[sessionID] = Task {
            for await output in stream {
                await self.handle(sessionID, output)
            }
            self.runEnded(sessionID)
        }
    }

    /// Records the user's message in the mailbox and delivers it by resuming the session.
    public func send(sessionID: String, message: String) async throws {
        try await store.send(from: Address.human, to: sessionID, kind: .chat, body: message, sessionID: sessionID)
        try await start(sessionID: sessionID, prompt: message)
    }

    /// Stops a running session and marks it cancelled.
    public func stop(sessionID: String) async throws {
        guard let runner = runners[sessionID] else { return }
        finalized.insert(sessionID)
        // A run that already gave its result keeps that status; only the
        // lingering process goes.
        if let session = try await store.session(id: sessionID), !session.status.isFinished {
            try await store.setStatus(sessionID, .cancelled, summary: "Stopped")
        }
        notifyChanged(sessionID)
        runner.terminate()
    }

    public func isRunning(_ sessionID: String) -> Bool {
        runners[sessionID] != nil
    }

    public var runningSessionIDs: [String] { Array(runners.keys) }

    /// Waits until the current run of a session has ended.
    public func wait(for sessionID: String) async {
        await tasks[sessionID]?.value
    }

    // MARK: Event handling

    private func handle(_ sessionID: String, _ output: RunOutput) async {
        onOutput?(sessionID, output)
        switch output {
        case .event(let event):
            try? await store.appendEvent(sessionID: sessionID, event)
            await apply(event, to: sessionID)
        case .exited(let status, let stderrTail):
            if !finalized.contains(sessionID) {
                if status == 0 {
                    await finalize(sessionID, .done, summary: "Finished")
                } else {
                    let reason = stderrTail.split(separator: "\n").last.map(String.init) ?? ""
                    if RateLimitDetector.isRateLimit(stderrTail) {
                        await markRateLimited(sessionID, message: reason, resetsAt: RateLimitDetector.resetDate(in: stderrTail))
                    } else {
                        await finalize(sessionID, .failed, summary: "Exited with code \(status)" + (reason.isEmpty ? "" : ": \(reason)"))
                    }
                }
            }
        }
        notifyChanged(sessionID)
    }

    private func apply(_ event: AgentEvent, to sessionID: String) async {
        guard !finalized.contains(sessionID) else { return }
        switch event {
        case .started(let externalID, _):
            if let externalID { try? await store.setExternalID(sessionID, externalID) }
            try? await store.setSummary(sessionID, "Running")
        case .sessionIdentified(let externalID):
            try? await store.setExternalID(sessionID, externalID)
        case .text(let text):
            let line = Self.headline(text)
            if !line.isEmpty { try? await store.setSummary(sessionID, line) }
        case .toolUse(let name, let detail):
            try? await store.setSummary(sessionID, detail.isEmpty ? name : "\(name): \(detail)")
        case .notice, .other:
            break
        case .rateLimited(let message, let resetsAt):
            await markRateLimited(sessionID, message: message, resetsAt: resetsAt)
            stopIfLingering(sessionID)
        case .completed(let result, let isError, _):
            let line = Self.headline(result)
            await finalize(sessionID, isError ? .failed : .done,
                           summary: line.isEmpty ? (isError ? "Failed" : "Done") : line)
            stopIfLingering(sessionID)
        }
    }

    /// The CLI has given its result; if the process is still there after
    /// `exitGrace`, stop it so the session (and a bot's "Thinking…") ends.
    private func stopIfLingering(_ sessionID: String) {
        guard let runner = runners[sessionID] else { return }
        let grace = exitGrace
        Task { [weak runner] in
            try? await Task.sleep(nanoseconds: UInt64(grace * 1_000_000_000))
            guard let runner, runner.isRunning else { return }
            runner.terminate()
        }
    }

    private func markRateLimited(_ sessionID: String, message: String, resetsAt: Date?) async {
        await finalize(sessionID, .failed, summary: "Rate limited: " + Self.headline(message))
        // Put the account on cooldown so the next session picks another one.
        if let session = try? await store.session(id: sessionID), let accountID = session.accountID {
            let until = resetsAt ?? Date().addingTimeInterval(defaultCooldown)
            try? await store.setAccountState(accountID, .cooling, cooldownUntil: until)
        }
    }

    private func finalize(_ sessionID: String, _ status: SessionStatus, summary: String) async {
        guard !finalized.contains(sessionID) else { return }
        finalized.insert(sessionID)
        _ = try? await store.setStatus(sessionID, status, summary: summary)
    }

    private func runEnded(_ sessionID: String) {
        runners[sessionID] = nil
        tasks[sessionID] = nil
        // `isRunning` just changed: tell observers, or a UI that last asked while
        // the process was still exiting keeps showing it as busy.
        notifyChanged(sessionID)
    }

    /// First non-empty line, clipped for a board card.
    static func headline(_ text: String, limit: Int = 140) -> String {
        let line = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return JSONLine.clip(line, limit)
    }
}
