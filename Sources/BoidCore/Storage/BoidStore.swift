import Foundation

public enum StoreError: Error, Equatable, CustomStringConvertible {
    case notFound(String)
    case invalidTransition(from: SessionStatus, to: SessionStatus)

    public var description: String {
        switch self {
        case .notFound(let id): return "not found: \(id)"
        case .invalidTransition(let from, let to): return "invalid status change \(from.rawValue) → \(to.rawValue)"
        }
    }
}

public struct QueuedInput: Codable, Identifiable, Sendable, Equatable {
    public let id: Int64
    public let sessionID: String
    public let body: String
}

/// A stored event of one session.
public struct StoredEvent: Sendable, Identifiable, Equatable {
    public var id: Int64
    public var sessionID: String
    public var event: AgentEvent
    public var createdAt: Date
}

/// All runtime state, behind one actor so SQLite is only touched serially.
public actor BoidStore {
    let db: Database
    var runtimeID: String?
    private let paths: BoidPaths?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(path: String, paths: BoidPaths? = nil) throws {
        let db = try Database(path: path)
        try Schema.migrate(db)
        self.db = db
        self.paths = paths
    }

    /// A throwaway store for tests and previews.
    public static func inMemory() throws -> BoidStore {
        try BoidStore(path: ":memory:")
    }

    // MARK: Goals

    @discardableResult
    public func createGoal(title: String) throws -> Goal {
        let goal = Goal(title: title)
        try db.run(
            "INSERT INTO goals (id, title, status, created_at, updated_at) VALUES (?, ?, ?, ?, ?)",
            [.text(goal.id), .text(goal.title), .text(goal.status.rawValue), .date(goal.createdAt), .date(goal.updatedAt)]
        )
        return goal
    }

    public func goal(id: String) throws -> Goal? {
        try db.query("SELECT * FROM goals WHERE id = ?", [.text(id)]).first.map(Self.goal(from:))
    }

    public func goals(includeArchived: Bool = false) throws -> [Goal] {
        let sql = includeArchived
            ? "SELECT * FROM goals ORDER BY created_at DESC"
            : "SELECT * FROM goals WHERE status = 'active' ORDER BY created_at DESC"
        return try db.query(sql).map(Self.goal(from:))
    }

    public func setGoalStatus(_ id: String, _ status: GoalStatus) throws {
        try db.run("UPDATE goals SET status = ?, updated_at = ? WHERE id = ?",
                   [.text(status.rawValue), .date(Date()), .text(id)])
        if db.changes == 0 { throw StoreError.notFound(id) }
    }

    // MARK: Sessions

    @discardableResult
    public func createSession(id: String = UUID().uuidString, goalID: String?, title: String, agent: AgentKind, workdir: String,
                              model: String? = nil, accountID: String? = nil,
                              specPath: String? = nil, projectID: String? = nil, effort: Effort? = nil,
                              permission: PermissionLevel = .edit, startedBy: String = Address.you,
                              branch: String? = nil, kind: SessionKind = .work,
                              pendingPrompt: String? = nil) throws -> Session {
        let session = Session(id: id, goalID: goalID, title: title, agent: agent, model: model,
                              accountID: accountID, workdir: workdir, specPath: specPath,
                              projectID: projectID, effort: effort, permission: permission,
                              startedBy: startedBy, branch: branch, kind: kind, pendingPrompt: pendingPrompt)
        try db.transaction {
            try db.run(
                """
                INSERT INTO sessions (id, goal_id, title, agent, model, account_id, status, summary, workdir,
                                      external_id, spec_path, result_path, attempts, created_at, updated_at,
                                      project_id, effort, permission, started_by, branch, kind, pending_prompt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [.text(session.id), .optional(session.goalID), .text(session.title), .text(session.agent.rawValue),
                 .optional(session.model), .optional(session.accountID), .text(session.status.rawValue),
                 .text(session.summary), .text(session.workdir), .optional(session.externalID),
                 .optional(session.specPath), .optional(session.resultPath), .integer(Int64(session.attempts)),
                 .date(session.createdAt), .date(session.updatedAt),
                 .optional(session.projectID), .optional(session.effort?.rawValue), .text(session.permission.rawValue),
                 .text(session.startedBy), .optional(session.branch), .text(session.kind.rawValue),
                 .optional(session.pendingPrompt)]
            )
            if pendingPrompt == nil { try recordRuntimeOwner(id) }
        }
        return session
    }

    public func session(id: String) throws -> Session? {
        try db.query("SELECT * FROM sessions WHERE id = ?", [.text(id)]).first.map(Self.session(from:))
    }

    /// Work sessions (bot chats are left out), optionally of one goal.
    public func sessions(goalID: String? = nil) throws -> [Session] {
        if let goalID {
            return try db.query("SELECT * FROM sessions WHERE goal_id = ? AND kind = 'work' ORDER BY created_at",
                                [.text(goalID)]).map(Self.session(from:))
        }
        return try db.query("SELECT * FROM sessions WHERE kind = 'work' ORDER BY created_at").map(Self.session(from:))
    }

    /// Work sessions of one project, oldest first.
    public func sessions(projectID: String) throws -> [Session] {
        try db.query("SELECT * FROM sessions WHERE project_id = ? AND kind = 'work' ORDER BY created_at",
                     [.text(projectID)]).map(Self.session(from:))
    }

    /// Current private conversations, separate from sidebar and history entries.
    public func botSessions() throws -> [Session] {
        try db.query("SELECT * FROM sessions WHERE kind = 'bot' AND id IN (SELECT session_id FROM bots)")
            .map(Self.session(from:))
    }

    /// Sessions queued by `boidctl session new` that the app has not started yet.
    public func queuedSessions() throws -> [Session] {
        try db.query("SELECT * FROM sessions WHERE status = 'pending' AND pending_prompt IS NOT NULL ORDER BY created_at")
            .map(Self.session(from:))
    }

    /// A handoff keeps related conversations discoverable without copying CLI ids.
    public func taskGroup(for sessionID: String) throws -> String {
        try db.transaction {
            guard let source = try session(id: sessionID) else { throw StoreError.notFound(sessionID) }
            if let id = source.goalID { return id }
            let goal = try createGoal(title: source.title)
            try db.run("UPDATE sessions SET goal_id = ? WHERE id = ?", [.text(goal.id), .text(sessionID)])
            return goal.id
        }
    }

    /// Only the process that removed the pending prompt may start it.
    func claimQueued(_ id: String) throws -> Bool {
        try db.transaction {
            try db.run("UPDATE sessions SET pending_prompt = NULL WHERE id = ? AND status = 'pending' AND pending_prompt IS NOT NULL",
                       [.text(id)])
            guard db.changes == 1 else { return false }
            try recordRuntimeOwner(id)
            return true
        }
    }

    public func clearPendingPrompt(_ id: String) throws {
        try db.run("UPDATE sessions SET pending_prompt = NULL WHERE id = ?", [.text(id)])
    }

    /// Changes model and effort; takes effect from the session's next run.
    public func setModel(_ id: String, model: String?, effort: Effort?) throws {
        try db.run("UPDATE sessions SET model = ?, effort = ?, updated_at = ? WHERE id = ?",
                   [.optional(model), .optional(effort?.rawValue), .date(Date()), .text(id)])
        if db.changes == 0 { throw StoreError.notFound(id) }
    }

    /// Only this session changes. A later resume reads the new mode without
    /// changing its CLI ID, history or project defaults.
    public func setPermission(_ id: String, permission: PermissionLevel) throws {
        guard let session = try session(id: id) else { throw StoreError.notFound(id) }
        try db.run("UPDATE sessions SET permission = ? WHERE id = ?",
                   [.text(permission.supported(by: session.agent).rawValue), .text(id)])
    }

    public func setWorkdir(_ id: String, workdir: String, branch: String?) throws {
        try db.run("UPDATE sessions SET workdir = ?, branch = ?, updated_at = ? WHERE id = ?",
                   [.text(workdir), .optional(branch), .date(Date()), .text(id)])
    }

    // MARK: Projects

    /// Adds a project folder, or returns the existing one for that path.
    @discardableResult
    public func addProject(path: String, name: String? = nil, defaultAgent: AgentKind = .claudeCode,
                           defaultModel: String? = nil, defaultEffort: Effort? = nil,
                           defaultPermission: PermissionLevel = .edit,
                           defaultIsolation: Isolation = .folder) throws -> Project {
        let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
        if let existing = try project(path: normalized) { return existing }
        let project = Project(name: name ?? URL(fileURLWithPath: normalized).lastPathComponent, path: normalized,
                              defaultAgent: defaultAgent, defaultModel: defaultModel, defaultEffort: defaultEffort,
                              defaultPermission: defaultPermission, defaultIsolation: defaultIsolation)
        try db.run(
            """
            INSERT INTO projects (id, name, path, default_agent, default_model, default_effort,
                                  default_permission, default_isolation, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [.text(project.id), .text(project.name), .text(project.path), .text(project.defaultAgent.rawValue),
             .optional(project.defaultModel), .optional(project.defaultEffort?.rawValue),
             .text(project.defaultPermission.rawValue), .text(project.defaultIsolation.rawValue),
             .date(project.createdAt)]
        )
        return project
    }

    public func project(id: String) throws -> Project? {
        try db.query("SELECT * FROM projects WHERE id = ?", [.text(id)]).first.map(project(from:))
    }

    public func project(path: String) throws -> Project? {
        try db.query("SELECT * FROM projects WHERE path = ?", [.text(path)]).first.map(project(from:))
    }

    /// Finds a project by id, name or path.
    public func project(named key: String) throws -> Project? {
        if let byID = try project(id: key) { return byID }
        if let byName = try db.query("SELECT * FROM projects WHERE name = ? ORDER BY created_at", [.text(key)]).first {
            return project(from: byName)
        }
        return try project(path: URL(fileURLWithPath: key).standardizedFileURL.path)
    }

    public func projects() throws -> [Project] {
        try db.query("SELECT * FROM projects ORDER BY name COLLATE NOCASE").map(project(from:))
    }

    public func updateProject(_ project: Project) throws {
        guard let current = try self.project(id: project.id) else { throw StoreError.notFound(project.id) }
        guard try updateProject(project, replacing: current) else { throw CocoaError(.fileWriteFileExists) }
    }

    private func updateProjectRow(_ project: Project) throws {
        try db.run(
            """
            UPDATE projects SET name = ?, default_agent = ?, default_model = ?, default_effort = ?,
                                default_permission = ?, default_isolation = ? WHERE id = ?
            """,
            [.text(project.name), .text(project.defaultAgent.rawValue), .optional(project.defaultModel),
             .optional(project.defaultEffort?.rawValue), .text(project.defaultPermission.rawValue),
             .text(project.defaultIsolation.rawValue), .text(project.id)]
        )
        if db.changes == 0 { throw StoreError.notFound(project.id) }
    }

    /// Avoid clobbering a simultaneous change from Project Settings or another CLI.
    public func updateProject(_ updated: Project, replacing original: Project) throws -> Bool {
        if let file = paths?.defaultsFile(original) {
            return try file.withLock {
                guard updated.id == original.id, try project(id: original.id) == original else { return false }
                // The database contains the original defaults for projects with no override.
                // A partial or invalid user edit must not be silently overwritten.
                _ = try file.read()
                if ProjectDefaults(updated) != ProjectDefaults(original) {
                    try file.write(ProjectDefaults(updated))
                }
                if updated.name != original.name || updated.defaultIsolation != original.defaultIsolation ||
                    updated.defaultPermission != original.defaultPermission.supported(by: updated.defaultAgent) {
                    try db.run("UPDATE projects SET name = ?, default_permission = ?, default_isolation = ? WHERE id = ?",
                               [.text(updated.name), .text(updated.defaultPermission.rawValue),
                                .text(updated.defaultIsolation.rawValue), .text(original.id)])
                }
                return true
            }
        }
        return try db.transaction {
            guard updated.id == original.id, try project(id: original.id) == original else { return false }
            try updateProjectRow(updated)
            return true
        }
    }

    /// Forgets a project. Its sessions stay, without a project.
    public func removeProject(_ id: String) throws {
        try db.run("DELETE FROM projects WHERE id = ?", [.text(id)])
    }

    // MARK: Bots

    @discardableResult
    public func addBot(_ bot: Bot) throws -> Bot {
        try db.run(
            """
            INSERT INTO bots (id, name, agent, model, proactivity, always_on, project_ids, soul, session_id, created_at, effort)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [.text(bot.id), .text(bot.name), .text(bot.agent.rawValue), .optional(bot.model),
             .text(bot.proactivity.rawValue), .integer(bot.alwaysOn ? 1 : 0),
             .text(bot.projectIDs.joined(separator: ",")), .text(bot.soul), .optional(bot.sessionID),
             .date(bot.createdAt), .optional(bot.effort?.rawValue)]
        )
        return bot
    }

    public func bot(id: String) throws -> Bot? {
        try db.query("SELECT * FROM bots WHERE id = ?", [.text(id)]).first.map(Self.bot(from:))
    }

    public func bots() throws -> [Bot] {
        try db.query("SELECT * FROM bots ORDER BY created_at").map(Self.bot(from:))
    }

    public func updateBot(_ bot: Bot) throws {
        try db.run(
            """
            UPDATE bots SET name = ?, agent = ?, model = ?, proactivity = ?, always_on = ?, project_ids = ?,
                            soul = ?, session_id = ?, effort = ? WHERE id = ?
            """,
            [.text(bot.name), .text(bot.agent.rawValue), .optional(bot.model), .text(bot.proactivity.rawValue),
             .integer(bot.alwaysOn ? 1 : 0), .text(bot.projectIDs.joined(separator: ",")), .text(bot.soul),
             .optional(bot.sessionID), .optional(bot.effort?.rawValue), .text(bot.id)]
        )
        if db.changes == 0 { throw StoreError.notFound(bot.id) }
    }

    public func removeBot(_ id: String) throws {
        try db.run("DELETE FROM bots WHERE id = ?", [.text(id)])
    }

    /// A bot's chat with you, oldest first.
    public func conversation(botID: String) throws -> [MailMessage] {
        let address = Address.botAddress(botID)
        return try db.query("SELECT * FROM messages WHERE (sender = ? AND recipient = ?) OR (sender = ? AND recipient = ?) ORDER BY id",
                            [.text(Address.human), .text(address), .text(address), .text(Address.human)])
            .map(Self.message(from:))
    }

    /// Changes a session's status, enforcing the state machine.
    @discardableResult
    public func setStatus(_ id: String, _ status: SessionStatus, summary: String? = nil) throws -> Session {
        try db.transaction {
            let updated = try updateStatus(id, status, summary: summary)
            if status == .running { try recordRuntimeOwner(id) }
            if status.isFinished {
                try db.run("DELETE FROM runtime_owners WHERE session_id = ?", [.text(id)])
            }
            return updated
        }
    }

    private func updateStatus(_ id: String, _ status: SessionStatus, summary: String?) throws -> Session {
        guard let current = try session(id: id) else { throw StoreError.notFound(id) }
        guard current.status.canTransition(to: status) else {
            throw StoreError.invalidTransition(from: current.status, to: status)
        }
        var updated = current
        updated.status = status
        if let summary { updated.summary = summary }
        updated.updatedAt = Date()
        try db.run("UPDATE sessions SET status = ?, summary = ?, updated_at = ? WHERE id = ?",
                   [.text(updated.status.rawValue), .text(updated.summary), .date(updated.updatedAt), .text(id)])
        return updated
    }

    public func setSummary(_ id: String, _ summary: String) throws {
        try db.run("UPDATE sessions SET summary = ?, updated_at = ? WHERE id = ?",
                   [.text(summary), .date(Date()), .text(id)])
    }

    public func setExternalID(_ id: String, _ externalID: String) throws {
        try db.run("UPDATE sessions SET external_id = ?, updated_at = ? WHERE id = ?",
                   [.text(externalID), .date(Date()), .text(id)])
    }

    public func setAccount(_ id: String, accountID: String?) throws {
        try db.run("UPDATE sessions SET account_id = ?, updated_at = ? WHERE id = ?",
                   [.optional(accountID), .date(Date()), .text(id)])
    }

    public func incrementAttempts(_ id: String) throws {
        try db.run("UPDATE sessions SET attempts = attempts + 1, updated_at = ? WHERE id = ?",
                   [.date(Date()), .text(id)])
    }

    public func renameSession(_ id: String, title: String) throws {
        try db.run("UPDATE sessions SET title = ?, updated_at = ? WHERE id = ?",
                   [.text(title), .date(Date()), .text(id)])
    }

    // MARK: Events

    @discardableResult
    public func appendEvent(sessionID: String, _ event: AgentEvent) throws -> Int64 {
        let payload = String(decoding: try encoder.encode(event), as: UTF8.self)
        try db.run("INSERT INTO session_events (session_id, kind, payload, created_at) VALUES (?, ?, ?, ?)",
                   [.text(sessionID), .text(event.kind), .text(payload), .date(Date())])
        return db.lastInsertRowID
    }

    func lastClaudeCost(sessionID: String) throws -> Double? {
        let rows = try db.query("""
            SELECT payload FROM session_events
            WHERE session_id = ? AND kind = 'completed' ORDER BY id DESC LIMIT 1
            """, [.text(sessionID)])
        guard let json = rows.first?.string("payload"),
              case .completed(_, _, let usage) = try decoder.decode(AgentEvent.self, from: Data(json.utf8)) else {
            return nil
        }
        return usage?.cumulativeCostUSD ?? usage?.costUSD
    }

    public func events(sessionID: String, after lastID: Int64 = 0) throws -> [StoredEvent] {
        try db.query("SELECT * FROM session_events WHERE session_id = ? AND id > ? ORDER BY id",
                     [.text(sessionID), .integer(lastID)]).compactMap { row in
            guard let payload = row.string("payload"),
                  let event = try? decoder.decode(AgentEvent.self, from: Data(payload.utf8)) else { return nil }
            return StoredEvent(id: Int64(row.int("id") ?? 0), sessionID: sessionID,
                               event: event, createdAt: row.date("created_at") ?? Date())
        }
    }

    // MARK: Per-session FIFO

    func nextQueuedInput(_ sessionID: String) throws -> QueuedInput? {
        try queuedInputs(sessionID, limit: 1).first
    }

    public func queuedInputs(_ sessionID: String) throws -> [QueuedInput] {
        try queuedInputs(sessionID, limit: -1)
    }

    private func queuedInputs(_ sessionID: String, limit: Int64) throws -> [QueuedInput] {
        try db.query("SELECT id, body FROM queued_inputs WHERE session_id = ? ORDER BY id LIMIT ?",
                     [.text(sessionID), .integer(limit)])
            .map { QueuedInput(id: Int64($0.int("id") ?? 0), sessionID: sessionID, body: $0.string("body") ?? "") }
    }

    func enqueue(_ body: String, for sessionID: String) throws {
        try db.run("INSERT INTO queued_inputs (session_id, body) VALUES (?, ?)", [.text(sessionID), .text(body)])
    }

    @discardableResult
    func removeInput(_ input: QueuedInput) throws -> Bool {
        try db.run("DELETE FROM queued_inputs WHERE id = ? AND session_id = ?",
                   [.integer(input.id), .text(input.sessionID)])
        return db.changes == 1
    }

    /// Recheck the head under the write lock. A removed or already claimed
    /// message must never be sent from a stale snapshot.
    func dispatchInput(_ input: QueuedInput) throws -> Bool {
        try db.transaction {
            guard try nextQueuedInput(input.sessionID) == input, try removeInput(input) else { return false }
            try send(from: Address.human, to: input.sessionID, kind: .chat, body: input.body,
                     sessionID: input.sessionID, delivery: .queue)
            return true
        }
    }

    // MARK: Mailbox

    @discardableResult
    public func send(from sender: String, to recipient: String, kind: MessageKind, body: String,
                     sessionID: String? = nil, delivery: MessageDelivery? = nil) throws -> MailMessage {
        let now = Date()
        try db.run(
            """
            INSERT INTO messages (sender, recipient, kind, body, session_id, created_at, delivery)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """,
            [.text(sender), .text(recipient), .text(kind.rawValue), .text(body), .optional(sessionID),
             .date(now), .optional(delivery?.rawValue)]
        )
        return MailMessage(id: db.lastInsertRowID, sender: sender, recipient: recipient, kind: kind,
                           body: body, sessionID: sessionID, createdAt: now, readAt: nil, delivery: delivery)
    }

    public func inbox(_ recipient: String, unreadOnly: Bool = true) throws -> [MailMessage] {
        let sql = unreadOnly
            ? "SELECT * FROM messages WHERE recipient = ? AND read_at IS NULL ORDER BY id"
            : "SELECT * FROM messages WHERE recipient = ? ORDER BY id"
        return try db.query(sql, [.text(recipient)]).map(Self.message(from:))
    }

    public func markRead(_ ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        let now = Date()
        try db.transaction {
            for id in ids {
                try db.run("UPDATE messages SET read_at = ? WHERE id = ? AND read_at IS NULL",
                           [.date(now), .integer(id)])
            }
        }
    }

    // MARK: Accounts

    @discardableResult
    public func addAccount(agent: AgentKind, name: String, configDir: String, priority: Int = 0) throws -> Account {
        let account = Account(agent: agent, name: name, configDir: configDir, priority: priority)
        try db.run(
            """
            INSERT INTO accounts (id, agent, name, config_dir, state, cooldown_until, priority, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """,
            [.text(account.id), .text(account.agent.rawValue), .text(account.name), .text(account.configDir),
             .text(account.state.rawValue), .optionalDate(account.cooldownUntil),
             .integer(Int64(account.priority)), .date(account.createdAt)]
        )
        return account
    }

    public func account(id: String) throws -> Account? {
        try db.query("SELECT * FROM accounts WHERE id = ?", [.text(id)]).first.map(Self.account(from:))
    }

    public func accounts(agent: AgentKind? = nil) throws -> [Account] {
        if let agent {
            return try db.query("SELECT * FROM accounts WHERE agent = ? ORDER BY priority DESC, created_at",
                                [.text(agent.rawValue)]).map(Self.account(from:))
        }
        return try db.query("SELECT * FROM accounts ORDER BY agent, priority DESC, created_at").map(Self.account(from:))
    }

    public func setAccountState(_ id: String, _ state: AccountState, cooldownUntil: Date? = nil) throws {
        try db.run("UPDATE accounts SET state = ?, cooldown_until = ? WHERE id = ? AND removed = 0",
                   [.text(state.rawValue), .optionalDate(cooldownUntil), .text(id)])
        if db.changes == 0 { throw StoreError.notFound(id) }
    }

    /// Picks an account for a new session: not paused, not cooling (or cooled down
    /// by `now`), highest priority first, then fewest active sessions.
    public func pickAccount(for agent: AgentKind, now: Date = Date(), excluding: String? = nil,
                            requiringDirectory: Bool = false) throws -> Account? {
        let candidates = try accounts(agent: agent).filter { account in
            account.id != excluding && account.isAvailable(at: now) && (!requiringDirectory || account.directoryExists)
        }
        guard !candidates.isEmpty else { return nil }
        let active = try db.query(
            "SELECT account_id, COUNT(*) AS n FROM sessions WHERE status IN ('running', 'waiting_human') AND account_id IS NOT NULL GROUP BY account_id"
        )
        var load: [String: Int] = [:]
        for row in active {
            if let id = row.string("account_id") { load[id] = row.int("n") ?? 0 }
        }
        return candidates.min { a, b in
            if a.priority != b.priority { return a.priority > b.priority }
            return (load[a.id] ?? 0) < (load[b.id] ?? 0)
        }
    }

    // MARK: Board

    public func board(includeArchived: Bool = false) throws -> Board {
        Board.arrange(goals: try goals(includeArchived: includeArchived), sessions: try sessions())
    }

    // MARK: Row mapping

    private static func goal(from row: Row) -> Goal {
        Goal(id: row.string("id") ?? "",
             title: row.string("title") ?? "",
             status: GoalStatus(rawValue: row.string("status") ?? "") ?? .active,
             createdAt: row.date("created_at") ?? Date(),
             updatedAt: row.date("updated_at") ?? Date())
    }

    private static func session(from row: Row) -> Session {
        Session(id: row.string("id") ?? "",
                goalID: row.string("goal_id"),
                title: row.string("title") ?? "",
                agent: AgentKind(rawValue: row.string("agent") ?? "") ?? .claudeCode,
                model: row.string("model"),
                accountID: row.string("account_id"),
                status: SessionStatus(rawValue: row.string("status") ?? "") ?? .pending,
                summary: row.string("summary") ?? "",
                workdir: row.string("workdir") ?? "",
                externalID: row.string("external_id"),
                specPath: row.string("spec_path"),
                resultPath: row.string("result_path"),
                attempts: row.int("attempts") ?? 0,
                createdAt: row.date("created_at") ?? Date(),
                updatedAt: row.date("updated_at") ?? Date(),
                projectID: row.string("project_id"),
                effort: row.string("effort").flatMap(Effort.init(rawValue:)),
                permission: PermissionLevel(rawValue: row.string("permission") ?? "") ?? .edit,
                startedBy: row.string("started_by") ?? Address.you,
                branch: row.string("branch"),
                kind: SessionKind(rawValue: row.string("kind") ?? "") ?? .work,
                pendingPrompt: row.string("pending_prompt"))
    }

    private func project(from row: Row) -> Project {
        var project = Project(id: row.string("id") ?? "",
                name: row.string("name") ?? "",
                path: row.string("path") ?? "",
                defaultAgent: AgentKind(rawValue: row.string("default_agent") ?? "") ?? .claudeCode,
                defaultModel: row.string("default_model"),
                defaultEffort: row.string("default_effort").flatMap(Effort.init(rawValue:)),
                defaultPermission: PermissionLevel(rawValue: row.string("default_permission") ?? "") ?? .edit,
                defaultIsolation: Isolation(rawValue: row.string("default_isolation") ?? "") ?? .folder,
                createdAt: row.date("created_at") ?? Date())
        // An incomplete JSON edit must not make the entire sidebar disappear.
        if let defaults = try? paths?.defaultsFile(project).read() { defaults.apply(to: &project) }
        return project
    }

    private static func bot(from row: Row) -> Bot {
        Bot(id: row.string("id") ?? "",
            name: row.string("name") ?? "",
            agent: AgentKind(rawValue: row.string("agent") ?? "") ?? .claudeCode,
            model: row.string("model"),
            effort: row.string("effort").flatMap(Effort.init(rawValue:)),
            proactivity: Proactivity(rawValue: row.string("proactivity") ?? "") ?? .suggest,
            alwaysOn: (row.int("always_on") ?? 1) != 0,
            projectIDs: (row.string("project_ids") ?? "").split(separator: ",").map(String.init),
            soul: row.string("soul") ?? "",
            sessionID: row.string("session_id"),
            createdAt: row.date("created_at") ?? Date())
    }

    private static func message(from row: Row) -> MailMessage {
        MailMessage(id: Int64(row.int("id") ?? 0),
                    sender: row.string("sender") ?? "",
                    recipient: row.string("recipient") ?? "",
                    kind: MessageKind(rawValue: row.string("kind") ?? "") ?? .chat,
                    body: row.string("body") ?? "",
                    sessionID: row.string("session_id"),
                    createdAt: row.date("created_at") ?? Date(),
                    readAt: row.date("read_at"),
                    delivery: row.string("delivery").flatMap(MessageDelivery.init(rawValue:)))
    }

    private static func account(from row: Row) -> Account {
        var account = Account(id: row.string("id") ?? "",
                agent: AgentKind(rawValue: row.string("agent") ?? "") ?? .claudeCode,
                name: row.string("name") ?? "",
                configDir: row.string("config_dir") ?? "",
                state: AccountState(rawValue: row.string("state") ?? "") ?? .available,
                cooldownUntil: row.date("cooldown_until"),
                priority: row.int("priority") ?? 0,
                createdAt: row.date("created_at") ?? Date())
        account.removed = row.int("removed") == 1 ? true : nil
        return account
    }
}
