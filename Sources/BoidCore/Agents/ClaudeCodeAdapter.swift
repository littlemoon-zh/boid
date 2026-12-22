import Foundation

/// Claude Code SDK stream over stdio.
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
        var args = leading + ["--input-format", "stream-json", "--output-format", "stream-json",
                              "--verbose", "--replay-user-messages"]
        if let guide = request.instructions { args += ["--append-system-prompt", guide] }
        if let model = request.model { args += ["--model", model] }
        if let effort = request.effort { args += ["--effort", effort.clamped(to: .claudeCode).rawValue] }
        if let resume = request.resumeID { args += ["--resume", resume] }
        if let mode = request.permission.map(Self.permissionMode(for:)) ?? permissionMode {
            args += ["--permission-mode", mode]
        }
        args += request.directoryArguments
        var env = request.environment
        if let account = request.account { env["CLAUDE_CONFIG_DIR"] = account.configDir }
        var spec = CommandSpec(executable: executable, arguments: args, environment: env, workdir: request.workdir)
        spec.transport = .claude
        return spec
    }

    public func makeParser() -> any AgentEventParser { ClaudeCodeParser() }
    public func makeParser(savingImagesTo directory: URL) -> any AgentEventParser {
        ClaudeCodeParser(mediaDirectory: directory)
    }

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
    private let images: ToolImages?

    public init(mediaDirectory: URL? = nil) {
        images = mediaDirectory.map(ToolImages.init(directory:))
    }

    public func parse(line: String) -> [AgentEvent] {
        guard let json = JSONLine.object(line) else { return [] }
        return parse(json)
    }

    func parse(_ json: [String: Any]) -> [AgentEvent] {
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
                case "image":
                    events += images?.extract([block]) ?? []
                case "tool_use":
                    let name = block["name"] as? String ?? "tool"
                    events.append(.toolUse(name: name, detail: JSONLine.summarize(block["input"])))
                default:
                    break
                }
            }
            return events

        case "user":
            guard let images, let message = json["message"] as? [String: Any],
                  let blocks = message["content"] as? [[String: Any]] else { return [] }
            return blocks.filter { $0["type"] as? String == "tool_result" }
                .flatMap { images.extract($0["content"], nested: false) }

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

/// Same bidirectional control and user frames used by the Claude Agent SDK.
final class ClaudeStream: NativeDriver {
    private var ready = false
    private var parser = ClaudeCodeParser()
    private var previousCost: Double
    private var waitingForStart = Set<String>()
    private var earlierUsage: TokenUsage?
    private var rejectedQuota = false
    private var quotaReset: Date?

    init(previousCost: Double?) { self.previousCost = previousCost ?? 0 }

    func start(_ session: NativeSession) throws {
        rejectedQuota = false
        quotaReset = nil
        parser = ClaudeCodeParser(mediaDirectory: session.mediaDirectory)
        if ready { try submit(session) }
        else {
            try session.send(["type": "control_request", "request_id": "init",
                              "request": ["subtype": "initialize"]])
        }
    }

    private func submit(_ session: NativeSession) throws {
        try send(session.prompt, id: UUID().uuidString.lowercased(), on: session, initial: true)
        session.allowSteering()
    }

    private func send(_ message: String, id: String, on session: NativeSession, initial: Bool) throws {
        try session.send(["type": "user", "uuid": id, "message": ["role": "user", "content": message],
                          "parent_tool_use_id": NSNull(), "session_id": session.externalID ?? ""],
                         submitsPrompt: initial)
    }

    func steer(_ message: String, id: String, on session: NativeSession) throws {
        try send(message, id: id, on: session, initial: false)
        waitingForStart.insert(id)
    }

    func receive(_ frame: WireObject, on session: NativeSession) throws {
        // Warnings and transient throttling must never trigger a profile switch.
        // Even a rejected limit needs a terminal error before any retry.
        if frame["type"] as? String == "rate_limit_event", let info = frame["rate_limit_info"] as? WireObject {
            let reset = JSONLine.double(info["resetsAt"]).map { Date(timeIntervalSince1970: $0) }
            rejectedQuota = info["status"] as? String == "rejected" &&
                (info["errorCode"] as? String == "credits_required" || (JSONLine.double(info["utilization"]) ?? 0) >= 1)
            quotaReset = reset.flatMap { $0 > Date() ? $0 : nil }
            return
        }
        if rejectedQuota, frame["type"] as? String == "assistant", NativeSession.beforeWork(frame) { return }
        if rejectedQuota, frame["type"] as? String == "result", JSONLine.bool(frame["is_error"]) == true {
            session.emit(.rateLimited(message: "Claude AI usage limit reached", resetsAt: quotaReset))
            return
        }
        if frame["type"] as? String == "command_lifecycle",
           let id = frame["command_uuid"] as? String, waitingForStart.contains(id) {
            switch frame["state"] as? String {
            case "queued": session.resolve(id)
            case "started", "completed":
                waitingForStart.remove(id)
                session.resolve(id)
            default: break
            }
        }
        if frame["type"] as? String == "user", let id = frame["uuid"] as? String,
           waitingForStart.remove(id) != nil { session.resolve(id) }
        if let response = frame["response"] as? WireObject,
           response["request_id"] as? String == "init", !ready {
            guard response["subtype"] as? String == "success" else {
                throw ProtocolFailure(response["error"] as? String ?? "Claude initialization failed.")
            }
            if let result = response["response"] as? WireObject, result["commands"] != nil {
                session.updateCommands(AgentCommand.claude(result))
            }
            ready = true
            try submit(session)
            return
        }
        if frame["type"] as? String == "control_request", let id = frame["request_id"] {
            try session.send(["type": "control_response", "response": [
                "subtype": "error", "request_id": id, "error": "Interactive approval unavailable in chat."
            ] as WireObject])
            session.emit(.notice("Claude requested interactive input. Open Terminal to continue."))
            return
        }
        if frame["type"] as? String == "system", frame["subtype"] as? String == "init",
           let expected = session.externalID, let actual = frame["session_id"] as? String, actual != expected {
            throw ProtocolFailure("Claude returned an unexpected session.")
        }
        for event in parser.parse(frame) {
            switch event {
            case .other: continue
            case .completed(let text, let failed, var usage):
                // Token counters reset per turn, but USD accumulates across native resumes.
                if let total = usage?.costUSD {
                    usage?.cumulativeCostUSD = total
                    usage?.costUSD = total >= previousCost ? total - previousCost : total
                    previousCost = total
                }
                if let earlierUsage { usage = earlierUsage.adding(usage) }
                // Claude can finish generating the old answer before it starts
                // consuming the steer. Do not release the FIFO on that result.
                if !failed && !waitingForStart.isEmpty {
                    earlierUsage = usage
                    parser = ClaudeCodeParser(mediaDirectory: session.mediaDirectory)
                    let pending = waitingForStart
                    session.checkDelivery { [weak self] in
                        self?.waitingForStart.isDisjoint(with: pending) == false
                    }
                    return
                }
                earlierUsage = nil
                session.emit(.completed(result: text, isError: failed, usage: usage))
            default: session.emit(event)
            }
        }
    }
}
