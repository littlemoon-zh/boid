import Foundation

/// Antigravity Agent Client Protocol server over stdio.
public struct AntigravityAdapter: AgentAdapter {
    public let kind = AgentKind.antigravity
    public var binary: String
    public var skipPermissions: Bool
    public var isolateAccountsWithHome: Bool

    public init(binary: String = "agy", skipPermissions: Bool = false, isolateAccountsWithHome: Bool = false) {
        self.binary = binary
        self.skipPermissions = skipPermissions
        self.isolateAccountsWithHome = isolateAccountsWithHome
    }

    public func command(for request: LaunchRequest) -> CommandSpec {
        let (executable, leading) = Executable.resolve(binary)
        let permission = request.permission ?? (skipPermissions ? .full : nil)
        var args = leading + ["acp"] + request.directoryArguments
        if permission == .full { args.append("--dangerously-skip-permissions") }
        var env = request.environment
        if isolateAccountsWithHome, let account = request.account { env["HOME"] = account.configDir }
        var spec = CommandSpec(executable: executable, arguments: args, environment: env, workdir: request.workdir)
        spec.transport = .antigravity(mode: permission.map(Self.acpMode) ?? "default")
        return spec
    }

    static func acpMode(_ permission: PermissionLevel) -> String {
        switch permission {
        case .readOnly, .manual: "plan"
        case .edit: "accept-edits"
        case .full: "default" // Full access uses the explicit process flag.
        }
    }

    static func modeArguments(_ permission: PermissionLevel) -> [String] {
        switch permission {
        case .readOnly, .manual: ["--mode", "plan"]
        case .edit: ["--mode", "accept-edits"]
        case .full: ["--dangerously-skip-permissions"]
        }
    }

    public func makeParser() -> any AgentEventParser { AntigravityParser() }
}

public final class AntigravityParser: AgentEventParser {
    private var conversationID: String?
    /// Text deltas per step, flushed as one `.text` when the step is DONE.
    private var pendingText: [Int: String] = [:]
    private var announcedTools: Set<Int> = []
    private var plainText: [String] = []
    private var sawOutput = false
    private var completed = false

    public init() {}

    public func parse(line: String) -> [AgentEvent] {
        guard var json = JSONLine.object(line) else {
            // Plain text (older agy, or a notice): keep it rather than dropping the answer.
            let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { sawOutput = true; plainText.append(text) }
            return []
        }
        let type = (json["event"] as? String) ?? (json["type"] as? String) ?? ""
        // agy nests each payload under the event's own name:
        // {"event":"result","conversation_id":"…","result":{"status":"SUCCESS",…}}
        if let payload = json[type] as? [String: Any] {
            for (key, value) in payload where json[key] == nil || key == type { json[key] = value }
        }
        sawOutput = true
        var events: [AgentEvent] = []

        if let id = json["conversation_id"] as? String, conversationID == nil {
            conversationID = id
            if type != "result" { events.append(.sessionIdentified(id)) }
        }

        switch type {
        case "init":
            events.insert(.started(externalID: conversationID, model: json["model"] as? String), at: 0)

        case "step_update":
            let step = JSONLine.int(json["step_index"]) ?? -1
            let stepType = (json["step_type"] as? String ?? "").lowercased()
            let state = (json["state"] as? String ?? "").uppercased()
            switch stepType {
            case "agent_response":
                if let delta = json["text_delta"] as? String {
                    pendingText[step, default: ""] += delta
                }
                if state == "DONE", let text = pendingText.removeValue(forKey: step), !text.isEmpty {
                    events.append(.text(text))
                }
            case "tool":
                if !announcedTools.contains(step) {
                    announcedTools.insert(step)
                    let name = json["tool_name"] as? String ?? "tool"
                    events.append(.toolUse(name: name, detail: JSONLine.summarize(json["tool_info"])))
                }
            default:
                break
            }

        case "result":
            completed = true
            events.append(contentsOf: flush())
            let status = (json["status"] as? String ?? "").uppercased()
            let response = json["response"] as? String ?? ""
            let errorText = (json["error"] as? String)
                ?? ((json["error"] as? [String: Any])?["message"] as? String)
            let usageJSON = json["usage"] as? [String: Any]
            let usage = usageJSON.map { data -> TokenUsage in
                let cost = JSONLine.double(json["total_cost_usd"] ?? data["cost_usd"])
                if data["cache_read_input_tokens"] != nil || data["cache_creation_input_tokens"] != nil {
                    return .claude(data, cost: cost)
                }
                let reads = data["cached_input_tokens"] ?? data["cachedInputTokens"]
                    ?? data["cached_content_token_count"] ?? data["cachedContentTokenCount"]
                let thoughts = JSONLine.int(data["thoughtsTokenCount"] ?? data["thoughts_token_count"])
                let candidates = JSONLine.int(data["candidatesTokenCount"] ?? data["candidates_token_count"])
                return TokenUsage(inputTokens: JSONLine.int(data["input_tokens"] ?? data["inputTokens"]
                                                            ?? data["promptTokenCount"] ?? data["prompt_token_count"]),
                                  outputTokens: JSONLine.int(data["output_tokens"] ?? data["outputTokens"])
                                      ?? candidates.map { $0 + (thoughts ?? 0) },
                                  costUSD: cost, cachedInputTokens: JSONLine.int(reads),
                                  cacheWriteInputTokens: JSONLine.int(data["cache_write_input_tokens"]),
                                  reasoningOutputTokens: thoughts)
            }
            if status == "SUCCESS" {
                events.append(.completed(result: response, isError: false, usage: usage))
            } else {
                let message = errorText ?? (response.isEmpty ? "status \(status)" : response)
                if RateLimitDetector.isRateLimit(message) {
                    events.append(.rateLimited(message: message, resetsAt: RateLimitDetector.resetDate(in: message)))
                } else {
                    events.append(.completed(result: message, isError: true, usage: usage))
                }
            }

        default:
            events.append(.other(type: type.isEmpty ? "unknown" : type))
        }
        return events
    }

    public func finish() -> [AgentEvent] {
        var events = flush()
        guard !completed else { return events }
        if !plainText.isEmpty {
            let text = plainText.joined(separator: "\n")
            events.append(.text(text))
            events.append(.completed(result: text, isError: false, usage: nil))
        } else if !sawOutput {
            // Known agy bug: print mode can exit 0 with nothing on stdout.
            events.append(.completed(result: "Antigravity printed nothing. Run `agy update`, then try again; "
                                     + "if it keeps happening, check the session in Terminal.",
                                     isError: true, usage: nil))
        }
        return events
    }

    private func flush() -> [AgentEvent] {
        let texts = pendingText.sorted { $0.key < $1.key }.map(\.value).filter { !$0.isEmpty }
        pendingText.removeAll()
        return texts.map { .text($0) }
    }
}
