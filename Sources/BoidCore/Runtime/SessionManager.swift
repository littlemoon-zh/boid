import Foundation

public enum SessionManagerError: Error, Equatable, CustomStringConvertible {
    case notFound(String)
    case alreadyRunning(String)
    case botAccessDenied
    case notActive
    case deliveryUnknown
    case pausedQueue

    public var description: String {
        switch self {
        case .notActive: return "No active turn. Your draft was not sent."
        case .deliveryUnknown: return "Delivery is uncertain. Check the conversation before sending again."
        case .pausedQueue: return "Resume or remove queued messages before starting another turn."
        case .notFound(let id): return "session not found: \(id)"
        case .botAccessDenied: return "This bot does not have access to the session folder."
        case .alreadyRunning(let id): return "session already running: \(id)"
        }
    }
}

/// Starts, follows and stops worker sessions.
///
/// Each run is one turn. Every event is stored, and the session's status
/// and one-line summary are kept current so the board can just read the store.
public actor SessionManager {
    public typealias OutputHandler = @Sendable (_ sessionID: String, _ output: RunOutput) -> Void

    private let store: BoidStore
    private let paths: BoidPaths?
    private let boidctl: String
    private var adapters: [AgentKind: any AgentAdapter]
    private var runners: [String: (process: ProcessRunner, startedAt: Date)] = [:]
    // Only active turns count as running. Keep a bounded set of warm connections.
    private var connections: [String: NativeSession] = [:]
    private let maxIdleConnections = 6
    private let idleTimeout: Duration = .seconds(120)
    private var idle: [String] = []
    private var expiry: [String: Task<Void, Never>] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    private var starting: [String: Date] = [:]
    private var finalized: Set<String> = []
    private var nextInput: [String: QueuedInput] = [:]
    private var pendingSteers: [String: Int] = [:]
    private var waitingForSteers: [String: CheckedContinuation<Void, Never>] = [:]
    private var stopRequested: Set<String> = []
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

    public init(store: BoidStore, paths: BoidPaths? = nil, boidctl: String = "boidctl",
                baseEnvironment: [String: String] = [:],
                adapters: [AgentKind: any AgentAdapter] = [:],
                onOutput: OutputHandler? = nil) {
        self.store = store
        self.paths = paths
        self.boidctl = boidctl
        self.baseEnvironment = baseEnvironment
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
        if let paths {
            env["BOIDCTL"] = boidctl
            env["BOID_HOME"] = paths.root.path
            env["BOID_MEMORY_DIR"] = paths.memoryDir.path
        }
        env["BOID_SESSION_ID"] = session.id
        if let botID = session.botID ?? (session.kind == .bot ? session.startedBy : nil) { env["BOID_BOT_ID"] = botID }
        return env
    }

    public func setAdapter(_ adapter: any AgentAdapter) {
        adapters[adapter.kind] = adapter
        for id in idle { disconnectIdle(sessionID: id) }
    }

    private func expire(_ id: String) {
        guard !Task.isCancelled else { return }
        disconnectIdle(sessionID: id)
    }

    /// Release a warm connection before another client opens the same native session.
    public func disconnectIdle(sessionID: String) {
        guard runners[sessionID] == nil else { return }
        expiry.removeValue(forKey: sessionID)?.cancel()
        idle.removeAll { $0 == sessionID }
        connections.removeValue(forKey: sessionID)?.runner.terminate()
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
    public func open(_ draft: NewSession, worktreesDir: URL? = nil, queue: Bool = false,
                     sessionID: UUID = UUID()) async throws -> Session {
        let id = sessionID.uuidString
        let home = paths ?? BoidPaths.default()
        var workdir = draft.workdir ?? draft.project?.path ?? home.workdir(forSession: id).path
        var branch: String?
        var group: String?
        if let sourceID = draft.handoffFrom {
            guard let source = try await store.session(id: sourceID), source.kind == .work,
                  source.projectID == draft.project?.id else { throw SessionManagerError.notFound(sourceID) }
            group = try await store.taskGroup(for: sourceID)
            if draft.isolation == .folder {
                workdir = source.workdir
                branch = source.branch
            }
        }
        if draft.startedBy != Address.you {
            guard let bot = try await store.bot(id: draft.startedBy),
                  bot.canWork(in: draft.project?.id, folder: workdir, paths: home) else {
                throw SessionManagerError.botAccessDenied
            }
        }
        if draft.isolation == .worktree {
            guard let project = draft.project, let worktreesDir, GitWorktree.isRepository(project.path) else {
                throw GitWorktree.Failure(message: "A new worktree requires a Git project and a worktrees folder.")
            }
            let name = GitWorktree.branchName(for: draft.title, id: id)
            let dir = worktreesDir.appendingPathComponent(project.id, isDirectory: true)
                .appendingPathComponent(name.replacingOccurrences(of: "/", with: "-"), isDirectory: true)
            try GitWorktree.create(repo: project.path, branch: name, at: dir.path)
            workdir = dir.path
            branch = name
        }
        let session = try await store.createSession(
            id: id, goalID: group, title: draft.title, agent: draft.agent, workdir: workdir, model: draft.model,
            projectID: draft.project?.id, effort: draft.effort, permission: draft.permission,
            startedBy: draft.startedBy, branch: branch, pendingPrompt: queue ? draft.prompt : nil)
        // The first prompt goes in the mailbox like every later message, so the
        // transcript can show what the session was asked.
        let sender = draft.startedBy == Address.you ? Address.human : Address.botAddress(draft.startedBy)
        try await store.send(from: sender, to: session.id, kind: .chat, body: draft.prompt, sessionID: session.id)
        notifyChanged(session.id)
        if !queue {
            do {
                try await start(sessionID: session.id, prompt: draft.prompt)
            } catch {
                if let stored = try? await store.session(id: session.id), stored.status == .pending {
                    _ = try? await store.setStatus(session.id, .cancelled, summary: String(describing: error))
                    notifyChanged(session.id)
                }
                throw error
            }
        }
        return try await store.session(id: session.id) ?? session
    }

    /// Starts sessions that `boidctl session new` queued. Returns how many started.
    @discardableResult
    public func startQueued() async -> Int {
        guard let queued = try? await store.queuedSessions() else { return 0 }
        var started = 0
        for session in queued where runners[session.id] == nil {
            guard let prompt = session.pendingPrompt else { continue }
            do {
                guard try await store.claimQueued(session.id) else { continue }
                if let botID = session.botID {
                    guard let bot = try await store.bot(id: botID),
                          let current = try await store.session(id: session.id),
                          bot.canWork(in: current.projectID, folder: current.workdir, paths: paths ?? .default()) else {
                        throw SessionManagerError.botAccessDenied
                    }
                }
                try await start(sessionID: session.id, prompt: prompt)
                started += 1
            } catch {
                if let pending = try? await store.session(id: session.id), pending.status == .pending,
                   pending.pendingPrompt == nil {
                    _ = try? await store.setStatus(session.id, .cancelled, summary: String(describing: error))
                    notifyChanged(session.id)
                }
            }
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
        try await startRun(sessionID: sessionID, prompt: prompt, recordMessage: false)
    }

    private func startRun(sessionID: String, prompt: String, recordMessage: Bool,
                          queued: QueuedInput? = nil) async throws {
        guard runners[sessionID] == nil, starting[sessionID] == nil else {
            throw SessionManagerError.alreadyRunning(sessionID)
        }
        starting[sessionID] = Date()
        defer { starting[sessionID] = nil; stopRequested.remove(sessionID) }
        if recordMessage, queued == nil, try await store.nextQueuedInput(sessionID) != nil {
            throw SessionManagerError.pausedQueue
        }

        guard let session = try await store.session(id: sessionID) else {
            throw SessionManagerError.notFound(sessionID)
        }
        let adapter = adapters[session.agent] ?? session.agent.defaultAdapter()

        let account = try await store.accountForLaunch(session)
        var retryPrompt: String?
        if session.attempts == 0, session.externalID == nil, account != nil, queued == nil,
           ComposerCommand(prompt.trimmingCharacters(in: .whitespacesAndNewlines)) == nil,
           try await store.accountFailover(for: session.agent) {
            retryPrompt = prompt
        }

        var request = LaunchRequest(prompt: prompt, workdir: session.workdir, model: session.model,
                                    resumeID: session.externalID, account: account, effort: session.effort,
                                    permission: session.permission, environment: environment(for: session))
        if let paths {
            let context = try await WorkspaceMemory.Context.resolve(session, store: store, paths: paths)
            request.additionalDirectories = try context.prepare(permission: session.permission)
            request.environment.merge(context.environment) { _, new in new }
            request.instructions = context.guide(permission: session.permission)
        }
        let spec = adapter.command(for: request)
        if session.projectID != nil || session.branch != nil {
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: session.workdir, isDirectory: &directory), directory.boolValue,
                  session.branch == nil || GitWorktree.isRepository(session.workdir) else {
                throw GitWorktree.Failure(message: "The session folder is missing. Restore it before resuming.")
            }
        } else {
            try FileManager.default.createDirectory(atPath: session.workdir, withIntermediateDirectories: true)
        }
        if recordMessage && queued == nil {
            try await store.send(from: Address.human, to: sessionID, kind: .chat, body: prompt, sessionID: sessionID)
        }

        try await store.incrementAttempts(sessionID)
        try await store.setStatus(sessionID, .running, summary: "Starting…")
        finalized.remove(sessionID)
        notifyChanged(sessionID)

        let runner: ProcessRunner
        let stream: AsyncStream<RunOutput>
        do {
            let connection: NativeSession?
            if let transport = spec.transport {
                if let existing = connections[sessionID], existing.matches(request, spec: spec) {
                    connection = existing
                    idle.removeAll { $0 == sessionID }
                    expiry.removeValue(forKey: sessionID)?.cancel()
                } else {
                    disconnectIdle(sessionID: sessionID)
                    let previousCost = transport == .claude && request.resumeID != nil
                        ? try await store.lastClaudeCost(sessionID: sessionID) : nil
                    let opened = NativeSession(spec: spec, transport: transport, request: request,
                                               mediaDirectory: paths?.mediaDir, previousCost: previousCost)
                    try opened.launch()
                    connections[sessionID] = opened
                    connection = opened
                }
            } else {
                connection = nil
                disconnectIdle(sessionID: sessionID)
            }
            // Finish local setup before moving the entry to the transcript.
            // A missing CLI or a stop during setup leaves the FIFO intact.
            guard !stopRequested.contains(sessionID) else {
                disconnectIdle(sessionID: sessionID)
                try await store.setStatus(sessionID, .cancelled, summary: "Stopped")
                notifyChanged(sessionID)
                return
            }
            if let queued, try await !store.dispatchInput(queued) {
                throw SessionManagerError.notActive
            }
            if let connection {
                runner = connection.runner
                stream = connection.begin(prompt)
            } else {
                runner = ProcessRunner(spec: spec)
                let parser = paths.map { adapter.makeParser(savingImagesTo: $0.mediaDir) } ?? adapter.makeParser()
                stream = try runner.start(parser: parser)
            }
        } catch {
            disconnectIdle(sessionID: sessionID)
            _ = try? await store.setStatus(sessionID, .failed, summary: "Could not launch \(spec.executable): \(error)")
            notifyChanged(sessionID)
            throw error
        }
        runners[sessionID] = (runner, Date())
        if queued != nil { notifyChanged(sessionID) }
        tasks[sessionID] = Task {
            var retry: String?
            for await output in stream {
                if let retryPrompt, case .event(.rateLimited(let message, let reset)) = output,
                   await self.prepareRetry(sessionID, message: message, resetsAt: reset) {
                    retry = retryPrompt
                    continue
                }
                // Capture the launch model before the user can switch the next turn.
                if case .event(.started(let id, nil)) = output {
                    await self.handle(sessionID, .event(.started(externalID: id, model: request.model)))
                } else {
                    await self.handle(sessionID, output)
                }
            }
            await self.runEnded(sessionID, retry: retry)
        }
    }

    /// Records the message in the mailbox and sends it on a warm or resumed session.
    public func send(sessionID: String, message: String) async throws {
        try await startRun(sessionID: sessionID, prompt: message, recordMessage: true)
    }

    /// Dispatch to this connection only. A late/rejected steer must not turn
    /// into a new prompt, or migrate to another session after a user switch.
    public func steer(sessionID: String, message: String) async throws {
        try await steerCurrent(sessionID, message: message, recipient: sessionID)
    }

    func steerCurrent(_ sessionID: String, message: String, recipient: String) async throws {
        guard runners[sessionID] != nil, !finalized.contains(sessionID),
              let connection = connections[sessionID] else { throw SessionManagerError.notActive }
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        pendingSteers[sessionID, default: 0] += 1
        defer {
            pendingSteers[sessionID, default: 0] -= 1
            if pendingSteers[sessionID] == 0 {
                pendingSteers[sessionID] = nil
                waitingForSteers.removeValue(forKey: sessionID)?.resume()
            }
        }
        try await connection.steer(text)
        try await store.send(from: Address.human, to: recipient, kind: .chat, body: text,
                             sessionID: recipient == sessionID ? sessionID : nil, delivery: .steer)
        notifyChanged(sessionID)
    }

    public func enqueue(sessionID: String, message: String) async throws {
        guard (runners[sessionID] != nil && !finalized.contains(sessionID)) || starting[sessionID] != nil,
              !stopRequested.contains(sessionID) else { throw SessionManagerError.notActive }
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        try await store.enqueue(text, for: sessionID)
        notifyChanged(sessionID)
    }

    public func removeQueued(_ input: QueuedInput) async throws {
        guard !finalized.contains(input.sessionID) || runners[input.sessionID] == nil,
              starting[input.sessionID] == nil,
              try await store.removeInput(input) else { throw SessionManagerError.notActive }
        notifyChanged(input.sessionID)
    }

    /// Explicit user action after an interruption. Merely reopening the app
    /// or navigating to the session does not grant permission to resume.
    public func resumeQueue(sessionID: String) async throws {
        guard let first = try await store.nextQueuedInput(sessionID) else { return }
        try await startRun(sessionID: sessionID, prompt: first.body, recordMessage: true, queued: first)
    }

    /// Stops a running session and marks it cancelled.
    public func stop(sessionID: String) async throws {
        guard runners[sessionID] != nil || starting[sessionID] != nil else { return }
        stopRequested.insert(sessionID)
        guard let runner = runners[sessionID]?.process else { return }
        nextInput[sessionID] = nil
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
        runners[sessionID] != nil || starting[sessionID] != nil
    }

    /// Stable for one turn, even as messages update the session's timestamp.
    public func runStartedAt(_ sessionID: String) -> Date? {
        runners[sessionID]?.startedAt
    }

    public func availableCommands(_ sessionID: String) -> [AgentCommand]? {
        connections[sessionID]?.availableCommands
    }

    func connectionPID(_ sessionID: String) -> Int32? {
        connections[sessionID]?.runner.processIdentifier
    }

    public var runningSessionIDs: [String] { Array(Set(runners.keys).union(starting.keys)) }

    /// Sample the PID and active turn together. A queued turn is already busy
    /// during its database lookups, before the new runner has been installed.
    func runningState() -> (started: [String: Date], pids: [String: Int32]) {
        var started = starting
        for (id, runner) in runners { started[id] = runner.startedAt }
        var pids: [String: Int32] = [:]
        for id in started.keys { pids[id] = connectionPID(id) }
        return (started, pids)
    }

    /// Includes follow-ups started by a successful run.
    public func wait(for sessionID: String) async {
        while let task = tasks[sessionID] { await task.value }
    }

    // MARK: Event handling

    private func handle(_ sessionID: String, _ output: RunOutput) async {
        // The native stream resolves outstanding receipts when it ends. Its
        // single consumer must let accepted steers reach the mailbox before
        // recording the final reply and dispatching the next queued input.
        switch output {
        case .event(.completed), .event(.rateLimited), .exited:
            if pendingSteers[sessionID] != nil {
                await withCheckedContinuation { waitingForSteers[sessionID] = $0 }
            }
        default: break
        }
        onOutput?(sessionID, output)
        switch output {
        case .event(let event):
            _ = try? await store.appendEvent(sessionID: sessionID, event)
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
        case .notice, .other, .image:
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
        guard let runner = runners[sessionID]?.process else { return }
        guard connections[sessionID] == nil else { return }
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
            try? await store.coolProfile(accountID, until: until)
        }
    }

    // A generic 429, disconnect or stderr diagnostic is never permission to replay.
    private func prepareRetry(_ id: String, message: String, resetsAt: Date?) async -> Bool {
        let rejection = message.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalized.contains(id), !stopRequested.contains(id), connections[id]?.rejectedBeforeWork == true,
              ["claude ai usage limit reached", "you've hit your usage limit", "you’ve hit your usage limit",
               "usage limit reached", "you have reached your usage limit"].contains(where: rejection.hasPrefix)
        else { return false }
        let until = resetsAt ?? Date().addingTimeInterval(defaultCooldown)
        guard (try? await store.prepareQuotaRetry(id, until: until)) == true else { return false }
        finalized.insert(id)
        notifyChanged(id)
        return true
    }

    private func finalize(_ sessionID: String, _ status: SessionStatus, summary: String) async {
        guard !finalized.contains(sessionID) else { return }
        finalized.insert(sessionID)
        if status == .done, let input = try? await store.nextQueuedInput(sessionID),
           !stopRequested.contains(sessionID) {
            // Keep a single busy interval for the UI and reporting bot.
            nextInput[sessionID] = input
            return
        }
        _ = try? await store.setStatus(sessionID, status, summary: summary)
    }

    private func runEnded(_ sessionID: String, retry: String?) async {
        runners[sessionID] = nil
        if let retry, !stopRequested.contains(sessionID) {
            disconnectIdle(sessionID: sessionID)
            do {
                try await startRun(sessionID: sessionID, prompt: retry, recordMessage: false)
                if runners[sessionID] != nil { return }
            } catch {
                if let session = try? await store.session(id: sessionID), session.status == .running {
                    _ = try? await store.setStatus(sessionID, .failed, summary: "Retry stopped. \(error)")
                }
            }
        } else if let connection = connections[sessionID] {
            if connection.runner.isRunning {
                idle.append(sessionID)
                if idle.count > maxIdleConnections, let oldest = idle.first { disconnectIdle(sessionID: oldest) }
                expiry[sessionID] = Task { [weak self, idleTimeout] in
                    do { try await Task.sleep(for: idleTimeout) } catch { return }
                    await self?.expire(sessionID)
                }
            } else {
                disconnectIdle(sessionID: sessionID)
            }
        }
        stopRequested.remove(sessionID)
        if let input = nextInput.removeValue(forKey: sessionID) {
            do {
                try await startRun(sessionID: sessionID, prompt: input.body, recordMessage: true, queued: input)
                if runners[sessionID] != nil { return }
            } catch {
                if let session = try? await store.session(id: sessionID), session.status == .running {
                    _ = try? await store.setStatus(sessionID, .failed, summary: "Queue paused. \(error)")
                }
            }
        }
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
