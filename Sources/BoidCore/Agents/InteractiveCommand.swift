import Foundation

public extension AgentKind {
    /// A real interactive CLI, without a shell, initial prompt, or JSON flags.
    /// Fork when supported so the terminal and Boid never append to the same chat.
    func terminalCommand(workdir: String, model: String?, effort: Effort?, permission: PermissionLevel,
                         externalID: String?, configDir: String?) -> CommandSpec {
        var args: [String] = []
        var env = ["TERM": "xterm-256color", "COLORTERM": "truecolor"]
        let id = externalID.flatMap { !$0.isEmpty && !$0.hasPrefix("-") ? $0 : nil }
        switch self {
        case .claudeCode:
            args = ["claude", "--permission-mode", ClaudeCodeAdapter.permissionMode(for: permission)]
            if let id { args += ["--resume", id, "--fork-session"] }
            if let configDir { env["CLAUDE_CONFIG_DIR"] = configDir }
        case .codex:
            args = ["codex"]
            if let id { args += ["fork", id] }
            args += ["--sandbox", CodexAdapter.sandbox(for: permission)]
            if let configDir { env["CODEX_HOME"] = configDir }
        case .antigravity:
            args = ["agy"]
            if let id { args += ["--conversation", id] }
            args += AntigravityAdapter.modeArguments(permission)
        }
        if let model { args += ["--model", model] }
        if let effort {
            let level = effort.clamped(to: self, model: model).rawValue
            args += self == .codex ? ["-c", "model_reasoning_effort=\"\(level)\""] : ["--effort", level]
        }
        return CommandSpec(executable: "/usr/bin/env", arguments: args, environment: env, workdir: workdir)
    }
}

extension WorkspaceMemory.Context {
    /// A private rules directory for one agy process. Never add the entire
    /// memory tree to a workspace or create instructions in the user's repo.
    public final class RulesDirectory: Sendable {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("boid-\(UUID().uuidString)")
        fileprivate init() throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }
        deinit { try? FileManager.default.removeItem(at: folder) }
    }

    /// For native slash commands and interactive launches, keep the input buffer
    /// intact. Give system-level channels routing guidance only, never note text.
    public func attach(to spec: inout CommandSpec, agent: AgentKind,
                       permission: PermissionLevel, codexInstructions: String? = "") throws -> RulesDirectory? {
        spec.environment.merge(environment) { _, new in new }
        for directory in try prepare(permission: permission) { spec.arguments += ["--add-dir", directory] }
        let instructions = guide(permission: permission)
        switch agent {
        case .claudeCode:
            spec.arguments += ["--append-system-prompt", instructions]
        case .codex:
            guard let codexInstructions else { return nil }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            let combined = codexInstructions.isEmpty ? instructions : codexInstructions + "\n\n" + instructions
            let quoted = String(decoding: try encoder.encode(combined), as: UTF8.self)
            spec.arguments += ["-c", "developer_instructions=\(quoted)"]
        case .antigravity:
            let rules = try RulesDirectory()
            try instructions.write(to: rules.folder.appendingPathComponent(agent.instructionsFileName),
                                   atomically: true, encoding: .utf8)
            spec.arguments += ["--add-dir", rules.folder.path]
            return rules
        }
        return nil
    }
}
