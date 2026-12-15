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
