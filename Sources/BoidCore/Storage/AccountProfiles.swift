import Foundation

public extension ShellEnvironment {
    /// Explicit CLI profiles sign in via that CLI. Shell API credentials and
    /// alternate endpoints can otherwise silently supersede the selected login.
    static func applying(_ overrides: [String: String], to base: [String: String]) -> [String: String] {
        var environment = base
        if overrides["CLAUDE_CONFIG_DIR"] != nil {
            for key in ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL", "CLAUDE_CODE_OAUTH_TOKEN",
                        "CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR", "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX",
                        "CLAUDE_CODE_USE_FOUNDRY"] { environment.removeValue(forKey: key) }
        }
        if overrides["CODEX_HOME"] != nil {
            for key in ["OPENAI_API_KEY", "OPENAI_BASE_URL", "CODEX_API_KEY", "CODEX_ACCESS_TOKEN"] {
                environment.removeValue(forKey: key)
            }
        }
        return environment.merging(overrides) { _, new in new }
    }
}

public enum ProfileError: Error, CustomStringConvertible, Equatable {
    case invalidDirectory, duplicate, unsupported, insufficientProfiles, unavailable, pinned

    public var description: String {
        switch self {
        case .invalidDirectory: return "Choose an existing CLI profile folder."
        case .duplicate: return "This profile folder is already in use."
        case .unsupported: return "This CLI does not support separate profiles."
        case .insufficientProfiles: return "Add at least two profiles first."
        case .unavailable: return "No profile is available. Check Accounts in Settings."
        case .pinned: return "This session’s profile is unavailable. Restore it in Settings or hand off to a new session."
        }
    }
}

public extension Account {
    var isRemoved: Bool { removed == true }

    func isAvailable(at now: Date = Date()) -> Bool {
        !isRemoved && (state == .available || (state == .cooling && (cooldownUntil ?? .distantFuture) <= now))
    }

    var directoryExists: Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: configDir, isDirectory: &directory) && directory.boolValue
    }
}

extension BoidStore {
    /// Register a directory selected by the user. The CLI owns credentials and sign-in.
    @discardableResult
    public func registerProfile(agent: AgentKind, name: String, configDir: String) throws -> Account {
        guard agent == .claudeCode || agent == .codex else { throw ProfileError.unsupported }
        let expanded = (configDir as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath()
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var directory: ObjCBool = false
        guard expanded.hasPrefix("/"), url.path != "/",
              FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue
        else { throw ProfileError.invalidDirectory }
        let target = try FileManager.default.attributesOfItem(atPath: url.path)
        let title = label.isEmpty ? url.lastPathComponent : label
        return try db.transaction {
            let existing = try accounts(agent: agent).first {
                let path = URL(fileURLWithPath: $0.configDir).standardizedFileURL.resolvingSymlinksInPath().path
                if path == url.path { return true }
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                      let volume = attrs[.systemNumber] as? NSNumber, let inode = attrs[.systemFileNumber] as? NSNumber
                else { return false }
                return volume == target[.systemNumber] as? NSNumber && inode == target[.systemFileNumber] as? NSNumber
            }
            // Changes to the set of possible recipients require renewed consent.
            try setAccountFailover(false, for: agent)
            if let existing {
                guard existing.isRemoved else { throw ProfileError.duplicate }
                try db.run("UPDATE accounts SET removed = 0, name = ?, state = 'available', cooldown_until = NULL WHERE id = ?",
                           [.text(title), .text(existing.id)])
                guard let restored = try account(id: existing.id) else { throw StoreError.notFound(existing.id) }
                return restored
            }
            return try addAccount(agent: agent, name: title, configDir: url.path)
        }
    }

    /// Keep identity and history for pinned sessions. Never touch the directory.
    public func removeAccount(_ id: String) throws {
        try db.transaction {
            guard let existing = try account(id: id) else { throw StoreError.notFound(id) }
            try db.run("UPDATE accounts SET removed = 1, state = 'paused', cooldown_until = NULL WHERE id = ?", [.text(id)])
            try setAccountFailover(false, for: existing.agent)
        }
    }

    public func accountFailover(for agent: AgentKind) throws -> Bool {
        guard agent == .claudeCode || agent == .codex else { return false }
        return try !db.query("SELECT 1 FROM account_failover WHERE agent = ?", [.text(agent.rawValue)]).isEmpty
    }

    public func setAccountFailover(_ enabled: Bool, for agent: AgentKind) throws {
        if enabled {
            guard agent == .claudeCode || agent == .codex else { throw ProfileError.unsupported }
            try db.transaction {
                guard try accounts(agent: agent).filter({ !$0.isRemoved }).count >= 2
                else { throw ProfileError.insufficientProfiles }
                try db.run("INSERT OR IGNORE INTO account_failover(agent) VALUES (?)", [.text(agent.rawValue)])
            }
        } else {
            try db.run("DELETE FROM account_failover WHERE agent = ?", [.text(agent.rawValue)])
        }
    }

    /// Bind once, including the implicit shell profile used before any profiles were registered.
    func accountForLaunch(_ session: Session) throws -> Account? {
        if let id = session.accountID {
            guard let pinned = try account(id: id), pinned.agent == session.agent,
                  pinned.isAvailable(), pinned.directoryExists else { throw ProfileError.pinned }
            return pinned
        }
        guard session.attempts == 0, session.externalID == nil else { return nil }
        if let selected = try pickAccount(for: session.agent, requiringDirectory: true) {
            try setAccount(session.id, accountID: selected.id)
            return selected
        }
        guard try !accounts(agent: session.agent).contains(where: { !$0.isRemoved }) else {
            throw ProfileError.unavailable
        }
        return nil
    }

    /// Never undo a user's pause/removal when a running session reaches its quota.
    func coolProfile(_ id: String, until: Date) throws {
        try db.run("""
            UPDATE accounts SET state = 'cooling', cooldown_until = ?
            WHERE id = ? AND removed = 0 AND state != 'paused'
              AND (cooldown_until IS NULL OR cooldown_until < ?)
            """, [.date(until), .text(id), .date(until)])
    }

    /// The retry starts a new *provider* conversation. Never pass the old thread ID
    /// to another login. Keep the user's single Boid message and audit the change.
    func prepareQuotaRetry(_ id: String, until: Date) throws -> Bool {
        try db.transaction {
            guard let session = try session(id: id), session.status == .running, session.attempts == 1,
                  let previousID = session.accountID, let previous = try account(id: previousID),
                  previous.state != .paused, !previous.isRemoved, try accountFailover(for: session.agent),
                  let next = try pickAccount(for: session.agent, excluding: previousID, requiringDirectory: true)
            else { return false }
            try coolProfile(previousID, until: until)
            try db.run("UPDATE sessions SET account_id = ?, external_id = NULL WHERE id = ?", [.text(next.id), .text(id)])
            try appendEvent(sessionID: id, .notice("\(previous.name) reached its usage limit. Retrying once with \(next.name)."))
            return true
        }
    }
}
