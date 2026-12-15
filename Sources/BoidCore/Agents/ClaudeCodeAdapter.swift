import Foundation

/// Drives Claude Code headless: `claude -p <prompt> --output-format stream-json --verbose`.
///
/// Account isolation: `CLAUDE_CONFIG_DIR` points at the account's config directory.
public struct ClaudeCodeAdapter: AgentAdapter {
    public let kind = AgentKind.claudeCode
    public var binary: String
    /// Passed as `--permission-mode` when set (e.g. "acceptEdits", "plan").
    public var permissionMode: String?

    public init(binary: String = "claude", permissionMode: String? = nil) {
        self.binary = binary
        self.permissionMode = permissionMode
    }

    public func command(for request: LaunchRequest) -> CommandSpec {
        let (executable, leading) = Executable.resolve(binary)
        var args = leading + ["-p", request.prompt, "--output-format", "stream-json", "--verbose"]
        if let model = request.model { args += ["--model", model] }
        if let effort = request.effort { args += ["--effort", effort.clamped(to: .claudeCode).rawValue] }
        if let resume = request.resumeID { args += ["--resume", resume] }
        if let mode = request.permission.map(Self.permissionMode(for:)) ?? permissionMode {
            args += ["--permission-mode", mode]
        }
        var env = request.environment
        if let account = request.account { env["CLAUDE_CONFIG_DIR"] = account.configDir }
        return CommandSpec(executable: executable, arguments: args, environment: env, workdir: request.workdir)
    }

    public func makeParser() -> any AgentEventParser { ClaudeCodeParser() }

    static func permissionMode(for level: PermissionLevel) -> String {
        switch level {
        case .readOnly: return "plan"
        case .manual: return "manual"
        case .edit: return "acceptEdits"
        case .full: return "bypassPermissions"
        }
    }
}

public final class ClaudeCodeParser: AgentEventParser {
    private var emittedText = false
    public init() {}

    public func parse(line: String) -> [AgentEvent] {
        guard let json = JSONLine.object(line) else { return [] }
        let type = json["type"] as? String ?? ""
        switch type {
        case "system":
            if json["subtype"] as? String == "init" {
                return [.started(externalID: json["session_id"] as? String, model: json["model"] as? String)]
            }
            return [.other(type: "system/\(json["subtype"] as? String ?? "?")")]

        case "assistant":
            let message = json["message"] as? [String: Any]
            let content = message?["content"] as? [[String: Any]] ?? []
            var events: [AgentEvent] = []
            for block in content {
                switch block["type"] as? String {
                case "text":
                    if let text = block["text"] as? String, !text.isEmpty {
                        emittedText = true
                        events.append(.text(text))
                    }
                case "tool_use":
                    let name = block["name"] as? String ?? "tool"
                    events.append(.toolUse(name: name, detail: JSONLine.summarize(block["input"])))
                default:
                    break
                }
            }
            return events

        case "user":
            // Tool results echoed back to the model; not shown on the board.
            return []

        case "result":
            let isError = JSONLine.bool(json["is_error"]) ?? (json["subtype"] as? String != "success")
            let result = json["result"] as? String ?? ""
            if isError && RateLimitDetector.isRateLimit(result) {
                return [.rateLimited(message: result, resetsAt: RateLimitDetector.resetDate(in: result))]
            }
            let usageJSON = json["usage"] as? [String: Any]
            let usage = TokenUsage.claude(usageJSON ?? [:], cost: JSONLine.double(json["total_cost_usd"]))
            var message = result
            if message.isEmpty, isError { message = json["subtype"] as? String ?? "error" }
            // A local slash command may return only a result, with no assistant block.
            var events: [AgentEvent] = []
            if !emittedText && !isError && !message.isEmpty { events.append(.text(message)) }
            events.append(.completed(result: message, isError: isError, usage: usage))
            return events

        default:
            return [.other(type: type.isEmpty ? "unknown" : type)]
        }
    }
}
