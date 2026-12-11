import Foundation

/// Drives Codex headless: `codex exec --json <prompt>`, resumed with
/// `codex exec --json resume <thread_id> <prompt>`.
///
/// Account isolation: `CODEX_HOME` points at the account's directory.
public struct CodexAdapter: AgentAdapter {
    public let kind = AgentKind.codex
    public var binary: String
    /// `--sandbox` value. "workspace-write" lets the agent edit files in its workdir.
    public var sandbox: String?

    public init(binary: String = "codex", sandbox: String? = "workspace-write") {
        self.binary = binary
        self.sandbox = sandbox
    }

    public func command(for request: LaunchRequest) -> CommandSpec {
        let (executable, leading) = Executable.resolve(binary)
        // Options go before the `resume` subcommand.
        var args = leading + ["exec", "--json", "--skip-git-repo-check"]
        if let sandbox = request.permission.map(Self.sandbox(for:)) ?? sandbox { args += ["--sandbox", sandbox] }
        if let model = request.model { args += ["--model", model] }
        if let effort = request.effort {
            args += ["-c", "model_reasoning_effort=\"\(effort.clamped(to: .codex).rawValue)\""]
        }
        if let resume = request.resumeID {
            args += ["resume", resume, request.prompt]
        } else {
            args += [request.prompt]
        }
        var env = request.environment
        if let account = request.account { env["CODEX_HOME"] = account.configDir }
        return CommandSpec(executable: executable, arguments: args, environment: env, workdir: request.workdir)
    }

    public func makeParser() -> any AgentEventParser { CodexParser() }

    static func sandbox(for level: PermissionLevel) -> String {
        switch level {
        case .readOnly: return "read-only"
        case .edit: return "workspace-write"
        case .full: return "danger-full-access"
        }
    }
}

public final class CodexParser: AgentEventParser {
    private var lastMessage = ""

    public init() {}

    public func parse(line: String) -> [AgentEvent] {
        guard let json = JSONLine.object(line) else { return [] }
        let type = json["type"] as? String ?? ""
        switch type {
        case "thread.started":
            return [.started(externalID: json["thread_id"] as? String, model: nil)]

        case "turn.started":
            return []

        case "item.started":
            guard let item = json["item"] as? [String: Any] else { return [] }
            return toolEvent(for: item).map { [$0] } ?? []

        case "item.completed":
            guard let item = json["item"] as? [String: Any] else { return [] }
            switch item["type"] as? String {
            case "agent_message":
                let text = item["text"] as? String ?? ""
                guard !text.isEmpty else { return [] }
                lastMessage = text
                return [.text(text)]
            case "file_change":
                let changes = item["changes"] as? [[String: Any]] ?? []
                let paths = changes.compactMap { $0["path"] as? String }
                return [.toolUse(name: "file_change", detail: JSONLine.clip(paths.joined(separator: ", "), 160))]
            default:
                return []
            }

        case "turn.completed":
            let usageJSON = json["usage"] as? [String: Any]
            let usage = TokenUsage(
                inputTokens: JSONLine.int(usageJSON?["input_tokens"]),
                outputTokens: JSONLine.int(usageJSON?["output_tokens"])
            )
            return [.completed(result: lastMessage, isError: false, usage: usage)]

        case "turn.failed":
            let message = Self.errorMessage(json["error"]) ?? "turn failed"
            if RateLimitDetector.isRateLimit(message) {
                return [.rateLimited(message: message, resetsAt: RateLimitDetector.resetDate(in: message))]
            }
            return [.completed(result: message, isError: true, usage: nil)]

        case "error":
            // Codex also uses `error` for transient issues (e.g. reconnecting),
            // so only a rate limit is treated as more than a notice here.
            let message = json["message"] as? String ?? Self.errorMessage(json["error"]) ?? "error"
            if RateLimitDetector.isRateLimit(message) {
                return [.rateLimited(message: message, resetsAt: RateLimitDetector.resetDate(in: message))]
            }
            return [.notice(message)]

        default:
            return [.other(type: type.isEmpty ? "unknown" : type)]
        }
    }

    private func toolEvent(for item: [String: Any]) -> AgentEvent? {
        switch item["type"] as? String {
        case "command_execution":
            return .toolUse(name: "command", detail: JSONLine.clip(item["command"] as? String ?? "", 160))
        case "mcp_tool_call":
            let server = item["server"] as? String
            let tool = item["tool"] as? String ?? "mcp"
            return .toolUse(name: server.map { "\($0).\(tool)" } ?? tool, detail: JSONLine.summarize(item["arguments"]))
        case "web_search":
            return .toolUse(name: "web_search", detail: JSONLine.clip(item["query"] as? String ?? "", 160))
        default:
            return nil
        }
    }

    private static func errorMessage(_ value: Any?) -> String? {
        if let s = value as? String { return s }
        if let dict = value as? [String: Any] { return dict["message"] as? String }
        return nil
    }
}
