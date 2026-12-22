import Foundation

final class AntigravityACP: NativeDriver {
    private let rpc = SessionRPC()
    private let mode: String
    private var id: String?
    private var model: String?
    private var ready = false
    private var text = ""
    private var messageID: String?
    private var lastMessage = ""
    private var usage: TokenUsage?
    private var displacedUsage: TokenUsage?
    private var pendingSteer: String?
    private var approvalDeclined = false
    private var awaitingProgress = false

    init(mode: String) { self.mode = mode }

    func start(_ session: NativeSession) throws {
        text = ""
        messageID = nil
        lastMessage = ""
        usage = nil
        displacedUsage = nil
        approvalDeclined = false
        awaitingProgress = false
        if ready { try submit(session) }
        else {
            try rpc.request("initialize", ["protocolVersion": 1, "clientCapabilities": WireObject(),
                                           "clientInfo": ["name": "boid", "version": "1"]], on: session)
        }
    }

    private func open(_ session: NativeSession, capabilities: WireObject) throws {
        var params: WireObject = ["cwd": session.options.workdir, "mcpServers": [WireObject]()]
        let metadata = capabilities["_meta"] as? WireObject
        let agy = metadata?["antigravity"] as? WireObject
        if let guide = session.options.instructions {
            if (agy?["systemPrompt"] as? WireObject)?["append"] as? Bool == true {
                params["_meta"] = ["antigravity": ["systemPrompt": ["append": guide]]]
            } else {
                session.emit(.notice("This agy version cannot attach Boid memory guidance. Update agy."))
            }
        }
        if let previous = session.externalID {
            params["sessionId"] = previous
            let features = capabilities["sessionCapabilities"] as? WireObject
            if features?["resume"] != nil {
                try rpc.request("session/resume", params, on: session)
            } else if capabilities["loadSession"] as? Bool == true {
                try rpc.request("session/load", params, on: session)
            } else {
                throw ProtocolFailure("This agy version cannot resume sessions.")
            }
        } else {
            try rpc.request("session/new", params, on: session)
        }
    }

    private func setEffort(_ session: NativeSession) throws {
        if let effort = session.options.effort {
            guard let id else { throw ProtocolFailure("Missing Antigravity session ID.") }
            try rpc.request("session/set_config_option", ["sessionId": id, "configId": "thought_level",
                                                          "value": effort.clamped(to: .antigravity).rawValue], on: session)
        } else {
            try submit(session)
        }
    }

    private func submit(_ session: NativeSession) throws {
        guard let id else { throw ProtocolFailure("Missing Antigravity session ID.") }
        ready = true
        session.emit(.started(externalID: id, model: model))
        try rpc.request("session/prompt", ["sessionId": id, "prompt": [["type": "text", "text": session.prompt]]],
                        on: session, prompt: true)
        session.allowSteering()
    }

    func steer(_ message: String, id inputID: String, on session: NativeSession) throws {
        guard let id, rpc.hasOutstandingPrompts else { throw SessionManagerError.notActive }
        flush(session)
        try rpc.request("session/prompt", ["sessionId": id, "prompt": [["type": "text", "text": message]]],
                        on: session)
        // agy can lose the middle prompt when three requests overlap.
        // Wait for displacement before writing the next steering input.
        pendingSteer = inputID
        session.pauseSteering()
        session.checkDelivery { [weak self] in self?.pendingSteer == inputID }
    }

    func receive(_ frame: WireObject, on session: NativeSession) throws {
        if let (method, result) = try rpc.response(frame) {
            switch method {
            case "initialize":
                try open(session, capabilities: result["agentCapabilities"] as? WireObject ?? [:])
            case "session/new", "session/resume", "session/load":
                guard let id = result["sessionId"] as? String ?? session.externalID, !id.isEmpty,
                      session.externalID == nil || id == session.externalID else {
                    throw ProtocolFailure("Antigravity returned an unexpected session.")
                }
                self.id = id
                let models = result["models"] as? WireObject
                model = session.options.model ?? models?["currentModelId"] as? String
                // Resume can reset mode and thought_level. Reapply before any input.
                try rpc.request("session/set_mode", ["sessionId": id, "modeId": mode], on: session)
            case "session/set_mode":
                if let requested = session.options.model, let id {
                    try rpc.request("session/set_model", ["sessionId": id, "modelId": requested], on: session)
                } else {
                    try setEffort(session)
                }
            case "session/set_model":
                try setEffort(session)
            case "session/set_config_option":
                let config = result["configOptions"] as? [WireObject] ?? []
                if let level = config.first(where: { $0["id"] as? String == "thought_level" })?["currentValue"] as? String,
                   level != session.options.effort?.clamped(to: .antigravity).rawValue {
                    throw ProtocolFailure("Antigravity did not apply the requested thinking level.")
                }
                try submit(session)
            case "session/prompt":
                flush(session)
                // agy returns end_turn for the displaced request while tools
                // are still running. Only the last outstanding reply is final.
                if rpc.hasOutstandingPrompts, result["stopReason"] as? String == "end_turn" {
                    if let data = result["usage"] as? WireObject {
                        let part = TokenUsage.native(data)
                        displacedUsage = displacedUsage?.adding(part) ?? part
                    }
                    usage = nil
                    if let input = pendingSteer {
                        pendingSteer = nil
                        session.resolve(input)
                        session.allowSteering()
                    }
                    return
                }
                if let data = result["usage"] as? WireObject { usage = .native(data) }
                guard result["stopReason"] as? String == "end_turn" else {
                    throw ProtocolFailure("Antigravity stopped: \(result["stopReason"] as? String ?? "unknown reason")")
                }
                if approvalDeclined && lastMessage.isEmpty {
                    throw ProtocolFailure("Antigravity needs permission. Continue in Terminal.")
                }
                if let displacedUsage { usage = displacedUsage.adding(usage) }
                session.emit(.completed(result: lastMessage, isError: false, usage: usage))
            default: break
            }
            return
        }
        guard let method = frame["method"] as? String else { return }
        if let request = frame["id"] {
            if method == "session/request_permission" {
                approvalDeclined = true
                // Some agy builds leave a displaced prompt unresolved after
                // permission denial. Stop on silence rather than draining
                // queued work against an uncertain state.
                awaitingProgress = true
                session.checkDelivery { [weak self] in self?.awaitingProgress == true }
            }
            return try rpc.decline(method, id: request, on: session)
        }
        if method == "session/update", let params = frame["params"] as? WireObject,
           let sid = params["sessionId"] as? String, sid == id || (id == nil && sid == session.externalID),
           let update = params["update"] as? WireObject, let commands = AgentCommand.antigravity(update) {
            session.updateCommands(commands)
            return
        }
        // session/load can replay the entire history before acknowledging.
        guard ready, method == "session/update", let params = frame["params"] as? WireObject,
              params["sessionId"] as? String == id, let update = params["update"] as? WireObject else { return }
        switch update["sessionUpdate"] as? String {
        case "agent_thought_chunk":
            awaitingProgress = false
        case "agent_message_chunk":
            awaitingProgress = false
            guard let part = update["content"] as? WireObject else { return }
            let next = update["messageId"] as? String
            if messageID != next { flush(session) }
            messageID = next
            if part["type"] as? String == "text" { text += part["text"] as? String ?? "" }
            else { flush(session); images([part], on: session) }
        case "tool_call", "tool_call_update":
            if update["sessionUpdate"] as? String == "tool_call" {
                awaitingProgress = false
                flush(session)
                session.emit(.toolUse(name: update["title"] as? String ?? "tool",
                                      detail: JSONLine.summarize(update["rawInput"])))
            }
            let blocks = update["content"] as? [WireObject] ?? []
            images(blocks.compactMap { $0["content"] as? WireObject }, on: session)
        case "usage_update":
            let meta = update["_meta"] as? WireObject
            if let data = (meta?["antigravity"] as? WireObject)?["turnUsage"] as? WireObject {
                usage = .native(data)
            }
        default: break
        }
    }

    private func images(_ parts: [WireObject], on session: NativeSession) {
        guard !parts.isEmpty, let directory = session.mediaDirectory else { return }
        ToolImages(directory: directory).extract(parts).forEach(session.emit)
    }

    private func flush(_ session: NativeSession) {
        guard !text.isEmpty else { return }
        lastMessage = text
        session.emit(.text(text))
        text = ""
    }
}
