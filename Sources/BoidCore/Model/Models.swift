import Foundation

/// The coding agents boid can drive. Raw values are stored in SQLite.
public enum AgentKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case claudeCode = "claude"
    case codex = "codex"
    case antigravity = "antigravity"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }

    /// The instructions file each CLI reads from its working directory.
    /// Antigravity's exact name still needs to be confirmed on a real install.
    public var instructionsFileName: String {
        switch self {
        case .claudeCode: return "CLAUDE.md"
        case .codex: return "AGENTS.md"
        case .antigravity: return "GEMINI.md"
        }
    }
}

/// Lifecycle of one worker session.
///
///     pending ──▶ running ──▶ done
///        │          │  ▲ ──▶ failed
///        │          ▼  │ ──▶ cancelled
///        │      waitingHuman
///        └──▶ cancelled
///
/// Any finished session (done / failed / cancelled) may go back to `running`
/// when the user sends a follow-up message, which resumes the same CLI session.
public enum SessionStatus: String, Codable, Sendable, CaseIterable {
    case pending
    case running
    case waitingHuman = "waiting_human"
    case done
    case failed
    case cancelled

    public var isFinished: Bool {
        switch self {
        case .done, .failed, .cancelled: return true
        case .pending, .running, .waitingHuman: return false
        }
    }

    public func canTransition(to next: SessionStatus) -> Bool {
        if next == self { return true }
        switch (self, next) {
        case (.pending, .running), (.pending, .cancelled):
            return true
        case (.running, .waitingHuman), (.running, .done), (.running, .failed), (.running, .cancelled):
            return true
        case (.waitingHuman, .running), (.waitingHuman, .done), (.waitingHuman, .failed), (.waitingHuman, .cancelled):
            return true
        case (.done, .running), (.failed, .running), (.cancelled, .running):
            return true
        default:
            return false
        }
    }

    /// Board ordering: sessions that need you first, then active ones, then finished.
    public var boardRank: Int {
        switch self {
        case .waitingHuman: return 0
        case .failed: return 1
        case .running: return 2
        case .pending: return 3
        case .done: return 4
        case .cancelled: return 5
        }
    }
}

public enum GoalStatus: String, Codable, Sendable {
    case active
    case archived
}

/// Something the user asked for. Sessions hang under a goal.
public struct Goal: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var title: String
    public var status: GoalStatus
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: String = UUID().uuidString, title: String, status: GoalStatus = .active,
                createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// One worker session: a single Claude Code / Codex / Antigravity conversation.
public struct Session: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var goalID: String?
    public var title: String
    public var agent: AgentKind
    public var model: String?
    public var accountID: String?
    public var status: SessionStatus
    /// One line shown on the board card.
    public var summary: String
    public var workdir: String
    /// The CLI's own session / thread / conversation id, used to resume.
    public var externalID: String?
    public var specPath: String?
    public var resultPath: String?
    public var attempts: Int
    public var createdAt: Date
    public var updatedAt: Date
    /// The project it belongs to (nil for loose sessions and bot chats).
    public var projectID: String?
    public var effort: Effort?
    public var permission: PermissionLevel
    /// `Address.you`, or a bot id when a bot opened it.
    public var startedBy: String
    /// Git branch when the session works in its own worktree.
    public var branch: String?
    public var kind: SessionKind
    /// First prompt of a session queued by `boidctl session new`, started by the app.
    public var pendingPrompt: String?

    public init(id: String = UUID().uuidString, goalID: String?, title: String, agent: AgentKind,
                model: String? = nil, accountID: String? = nil, status: SessionStatus = .pending,
                summary: String = "", workdir: String, externalID: String? = nil,
                specPath: String? = nil, resultPath: String? = nil, attempts: Int = 0,
                createdAt: Date = Date(), updatedAt: Date = Date(),
                projectID: String? = nil, effort: Effort? = nil, permission: PermissionLevel = .edit,
                startedBy: String = Address.you, branch: String? = nil, kind: SessionKind = .work,
                pendingPrompt: String? = nil) {
        self.projectID = projectID
        self.effort = effort
        self.permission = permission
        self.startedBy = startedBy
        self.branch = branch
        self.kind = kind
        self.pendingPrompt = pendingPrompt
        self.id = id
        self.goalID = goalID
        self.title = title
        self.agent = agent
        self.model = model
        self.accountID = accountID
        self.status = status
        self.summary = summary
        self.workdir = workdir
        self.externalID = externalID
        self.specPath = specPath
        self.resultPath = resultPath
        self.attempts = attempts
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Mailbox message kinds. Workers report with ask / escalate / done;
/// the user and the Bot talk with `chat`.
public enum MessageKind: String, Codable, Sendable, CaseIterable {
    case chat
    case ask
    case escalate
    case done
}

/// Well-known mailbox addresses. Workers are addressed by their session id.
public enum Address {
    public static let human = "human"
    public static let bot = "bot"
}

public extension Session {
    /// The bot id that opened this session, if any.
    var botID: String? { startedBy == Address.you ? nil : startedBy }
}

/// Only follow-ups submitted during an active turn have a delivery choice.
public enum MessageDelivery: String, Codable, Sendable {
    case queue, steer
}

public struct MailMessage: Codable, Sendable, Identifiable, Equatable {
    public var id: Int64
    public var sender: String
    public var recipient: String
    public var kind: MessageKind
    public var body: String
    public var sessionID: String?
    public var createdAt: Date
    public var readAt: Date?
    public var delivery: MessageDelivery? = nil
}

public enum AccountState: String, Codable, Sendable {
    case available
    case paused
    case cooling
}

/// One login of one CLI, isolated in its own config directory.
public struct Account: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var agent: AgentKind
    public var name: String
    public var configDir: String
    public var state: AccountState
    public var cooldownUntil: Date?
    public var removed: Bool?
    public var priority: Int
    public var createdAt: Date

    public init(id: String = UUID().uuidString, agent: AgentKind, name: String, configDir: String,
                state: AccountState = .available, cooldownUntil: Date? = nil, priority: Int = 0,
                createdAt: Date = Date()) {
        self.id = id
        self.agent = agent
        self.name = name
        self.configDir = configDir
        self.state = state
        self.cooldownUntil = cooldownUntil
        self.priority = priority
        self.createdAt = createdAt
    }
}

// MARK: - Projects, effort and bots (v4: sessions live under projects)

/// How hard the model thinks. Each CLI supports a subset; see `supported(by:)`.
public enum Effort: String, Codable, Sendable, CaseIterable, Identifiable {
    case low, medium, high, xhigh, max, ultra

    public var id: String { rawValue }

    /// Levels the picker offers for an agent. Codex levels also depend on the model.
    public static func supported(by agent: AgentKind, model: String? = nil) -> [Effort] {
        switch agent {
        case .claudeCode, .antigravity: return [.low, .medium, .high, .xhigh, .max]
        case .codex: return model == nil ? [.low, .medium, .high, .xhigh] : allCases
        }
    }

    /// The closest level `agent` supports.
    public func clamped(to agent: AgentKind, model: String? = nil) -> Effort {
        let levels = Effort.supported(by: agent, model: model)
        if levels.contains(self) { return self }
        return levels.last { $0.rank <= rank } ?? levels.first ?? .medium
    }

    public var rank: Int { Effort.allCases.firstIndex(of: self) ?? 0 }
}

/// What a session may touch.
public enum PermissionLevel: String, Codable, Sendable, CaseIterable, Identifiable {
    case readOnly = "read_only"
    case manual
    case edit
    case full

    public var id: String { rawValue }

    public static func choices(for agent: AgentKind) -> [Self] {
        agent == .claudeCode ? allCases : [.readOnly, .edit, .full]
    }

    public func supported(by agent: AgentKind) -> Self {
        Self.choices(for: agent).contains(self) ? self : .readOnly
    }
}

/// Where a session works: the project folder itself, or its own git worktree.
public enum Isolation: String, Codable, Sendable, CaseIterable, Identifiable {
    case folder
    case worktree

    public var id: String { rawValue }
}

/// How much a bot does without being asked.
public enum Proactivity: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Tells you what happened; never starts work.
    case report
    /// Spots work and asks before starting it.
    case suggest
    /// Starts sessions on its own within your rules, then reports back.
    case act

    public var id: String { rawValue }
}

/// A folder you work in. Sessions hang under a project; its defaults pre-fill new sessions.
public struct Project: Codable, Sendable, Identifiable, Equatable, Hashable {
    public var id: String
    public var name: String
    public var path: String
    public var defaultAgent: AgentKind
    public var defaultModel: String?
    public var defaultEffort: Effort?
    public var defaultPermission: PermissionLevel
    public var defaultIsolation: Isolation
    public var createdAt: Date

    public init(id: String = UUID().uuidString, name: String, path: String,
                defaultAgent: AgentKind = .claudeCode, defaultModel: String? = nil, defaultEffort: Effort? = nil,
                defaultPermission: PermissionLevel = .edit, defaultIsolation: Isolation = .folder,
                createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.path = path
        self.defaultAgent = defaultAgent
        self.defaultModel = defaultModel
        self.defaultEffort = defaultEffort
        self.defaultPermission = defaultPermission
        self.defaultIsolation = defaultIsolation
        self.createdAt = createdAt
    }
}

/// A long-lived assistant. It talks to you in its own chat (a hidden session of
/// kind `.bot`) and can open work sessions in the projects it is allowed into.
public struct Bot: Codable, Sendable, Identifiable, Equatable, Hashable {
    public var id: String
    public var name: String
    public var agent: AgentKind
    public var model: String?
    public var effort: Effort?
    public var proactivity: Proactivity
    public var alwaysOn: Bool
    /// Projects it may open sessions in. Empty means none.
    public var projectIDs: [String]
    /// Its personality and standing instructions (SOUL.md).
    public var soul: String
    /// The hidden session that holds its conversation.
    public var sessionID: String?
    public var createdAt: Date

    public init(id: String = UUID().uuidString, name: String, agent: AgentKind = .claudeCode, model: String? = nil,
                effort: Effort? = nil, proactivity: Proactivity = .suggest, alwaysOn: Bool = true, projectIDs: [String] = [],
                soul: String = "", sessionID: String? = nil, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.agent = agent
        self.model = model
        self.effort = effort?.clamped(to: agent, model: model)
        self.proactivity = proactivity
        self.alwaysOn = alwaysOn
        self.projectIDs = projectIDs
        self.soul = soul
        self.sessionID = sessionID
        self.createdAt = createdAt
    }

    /// Mailbox address of this bot.
    public var address: String { Address.botAddress(id) }
}

/// Work sessions show in the sidebar; bot sessions hold a bot's own chat and stay hidden.
public enum SessionKind: String, Codable, Sendable {
    case work
    case bot
}

public extension Address {
    /// Who started a session by hand.
    static let you = "you"
    static func botAddress(_ id: String) -> String { "bot:\(id)" }
}
