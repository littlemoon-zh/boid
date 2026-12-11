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

    public init(id: String = UUID().uuidString, goalID: String?, title: String, agent: AgentKind,
                model: String? = nil, accountID: String? = nil, status: SessionStatus = .pending,
                summary: String = "", workdir: String, externalID: String? = nil,
                specPath: String? = nil, resultPath: String? = nil, attempts: Int = 0,
                createdAt: Date = Date(), updatedAt: Date = Date()) {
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

public struct MailMessage: Codable, Sendable, Identifiable, Equatable {
    public var id: Int64
    public var sender: String
    public var recipient: String
    public var kind: MessageKind
    public var body: String
    public var sessionID: String?
    public var createdAt: Date
    public var readAt: Date?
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
