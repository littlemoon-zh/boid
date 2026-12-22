import Foundation

/// Codex app-server. Thread and turn options travel in JSON-RPC.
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
        let args = leading + ["app-server", "--listen", "stdio://"]
        let mode = request.permission.map(Self.sandbox(for:)) ?? sandbox
        var env = request.environment
        if let account = request.account { env["CODEX_HOME"] = account.configDir }
        var spec = CommandSpec(executable: executable, arguments: args, environment: env, workdir: request.workdir)
        spec.transport = .codex(sandbox: mode)
        return spec
    }

    public func makeParser() -> any AgentEventParser { CodexParser() }
    public func makeParser(savingImagesTo directory: URL) -> any AgentEventParser {
        CodexParser(mediaDirectory: directory)
    }

    static func sandbox(for level: PermissionLevel) -> String {
        switch level {
        case .readOnly, .manual: return "read-only"
        case .edit: return "workspace-write"
        case .full: return "danger-full-access"
        }
    }
}

public final class CodexParser: AgentEventParser {
    private var lastMessage = ""

    private let images: ToolImages?

    public init(mediaDirectory: URL? = nil) {
        images = mediaDirectory.map(ToolImages.init(directory:))
    }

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
                guard !text.isEmpty, !Self.isBrowserCompletion(text) else { return [] }
                lastMessage = text
                return [.text(text)]
            case "mcp_tool_call":
                let result = item["result"] as? [String: Any]
                return images?.extract(result?["content"]) ?? []
            case "file_change":
                let changes = item["changes"] as? [[String: Any]] ?? []
                let paths = changes.compactMap { $0["path"] as? String }
                return [.toolUse(name: "file_change", detail: JSONLine.clip(paths.joined(separator: ", "), 160))]
            default:
                return []
            }

        case "turn.completed":
            let usageJSON = json["usage"] as? [String: Any]
            var usage = TokenUsage.codex(usageJSON ?? [:])
            usage.serviceTier = usage.serviceTier ?? json["service_tier"] as? String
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

    public static func isBrowserCompletion(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .wholeMatch(of: /::browser-complete\{title="[^"\n]*"\}/) != nil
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
