import Foundation

/// Everything needed to open a session. Built from a project's defaults, then
/// adjusted by the person (or bot) opening it.
public struct NewSession: Codable, Sendable, Equatable {
    public var project: Project?
    public var title: String
    public var prompt: String
    public var agent: AgentKind
    public var model: String?
    public var effort: Effort?
    public var permission: PermissionLevel
    public var isolation: Isolation
    /// `Address.you`, or the id of the bot opening it.
    public var startedBy: String
    /// Folder for a session without a project.
    public var workdir: String?
    /// Open a new conversation linked to the original task, with its own CLI identity.
    public var handoffFrom: String?

    public init(project: Project?, title: String, prompt: String, agent: AgentKind, model: String? = nil,
                effort: Effort? = nil, permission: PermissionLevel = .edit, isolation: Isolation = .folder,
                startedBy: String = Address.you, workdir: String? = nil) {
        self.handoffFrom = nil
        self.project = project
        self.title = title
        self.prompt = prompt
        self.agent = agent
        self.model = model
        self.effort = effort
        self.permission = permission
        self.isolation = isolation
        self.startedBy = startedBy
        self.workdir = workdir
    }

    /// A standalone draft uses its own folder and has no project defaults.
    public static func defaults(for project: Project?, prompt: String = "", title: String? = nil,
                                startedBy: String = Address.you) -> NewSession {
        guard let project else {
            return NewSession(project: nil, title: title ?? Self.title(from: prompt), prompt: prompt,
                              agent: .claudeCode, startedBy: startedBy)
        }
        return NewSession(project: project, title: title ?? Self.title(from: prompt), prompt: prompt,
                   agent: project.defaultAgent, model: project.defaultModel,
                   effort: project.defaultEffort?.clamped(to: project.defaultAgent, model: project.defaultModel),
                   permission: project.defaultPermission, isolation: project.defaultIsolation,
                   startedBy: startedBy)
    }

    /// Switches agent, dropping a model name that belongs to another CLI and
    /// moving effort to the nearest level the new agent supports.
    public mutating func setAgent(_ agent: AgentKind) {
        guard agent != self.agent else { return }
        self.agent = agent
        permission = permission.supported(by: agent)
        model = project?.defaultAgent == agent ? project?.defaultModel : nil
        effort = effort?.clamped(to: agent, model: model)
    }

    /// Freeze the first message and its options only when the user presses Send.
    public func preparedForSend() -> Self? {
        var ready = self
        ready.prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ready.prompt.isEmpty else { return nil }
        ready.title = Self.title(from: ready.prompt)
        if let name = model?.trimmingCharacters(in: .whitespacesAndNewlines) {
            ready.model = name.isEmpty ? nil : name
        }
        return ready
    }

    /// A short title from the first line of a prompt.
    public static func title(from prompt: String) -> String {
        let line = prompt.split(separator: "\n").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        if line.isEmpty { return "New session" }
        return line.count <= 48 ? line : String(line.prefix(47)) + "…"
    }
}

/// Minimal git worktree support, so sessions in the same repo don't step on each other.
public enum GitWorktree {
    public static func isRepository(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: URL(fileURLWithPath: path).appendingPathComponent(".git").path)
    }

    /// `boid/<slug>-<id prefix>`, safe as a branch and folder name.
    public static func branchName(for title: String, id: String) -> String {
        let lowered = title.lowercased()
        var slug = ""
        var lastWasDash = false
        for scalar in lowered.unicodeScalars {
            if (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") {
                slug.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash, !slug.isEmpty {
                slug += "-"
                lastWasDash = true
            }
            if slug.count >= 32 { break }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        let suffix = String(id.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(6))
        return "boid/" + (slug.isEmpty ? "session" : slug) + "-" + suffix
    }

    public struct Failure: Error, CustomStringConvertible {
        public let message: String
        public var description: String { "git worktree failed: \(message)" }
    }

    /// Runs `git -C repo worktree add -b branch path`.
    public static func create(repo: String, branch: String, at path: String) throws {
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["git", "-C", repo, "worktree", "add", "-b", branch, path]
        var environment = ShellEnvironment.current
        environment["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = environment
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw Failure(message: text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
