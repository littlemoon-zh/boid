import Foundation

final class CodexServer: NativeDriver {
    private let rpc = SessionRPC()
    private let sandbox: String?
    private var thread: String?
    private var turn: String?
    private var model: String?
    private var tier: String?
    private var lastMessage = ""
    private var usage: TokenUsage?
    private var steering = Set<String>()
    private var finished = false
    private var compacting = false
    private var planning = false

    init(sandbox: String?) { self.sandbox = sandbox }

    func start(_ session: NativeSession) throws {
        turn = nil
        finished = false
        compacting = false
        usage = nil
        lastMessage = ""
        if let thread { try submit(thread, on: session) }
        else {
            try rpc.request("initialize", ["clientInfo": ["name": "boid", "title": "Boid", "version": "1"],
                                           "capabilities": ["experimentalApi": true]],
                            on: session)
        }
    }

    private func open(_ session: NativeSession, config: WireObject) throws {
        let options = session.options
        var params: WireObject = ["cwd": options.workdir, "approvalPolicy": "never"]
        params["model"] = options.model
        params["sandbox"] = sandbox
        if let guide = options.instructions {
            let user = config["developer_instructions"] as? String ?? ""
            params["developerInstructions"] = user.isEmpty ? guide : user + "\n\n" + guide
        }
        if sandbox == "workspace-write", !options.additionalDirectories.isEmpty {
            var policy = config["sandbox_workspace_write"] as? WireObject ?? [:]
            let roots = policy["writable_roots"] as? [String] ?? []
            policy["writable_roots"] = roots + options.additionalDirectories
            params["config"] = ["sandbox_workspace_write": policy]
        }
        if let id = session.externalID {
            params["threadId"] = id
            params["excludeTurns"] = true
            try rpc.request("thread/resume", params, on: session)
        } else {
            try rpc.request("thread/start", params, on: session)
        }
    }

    private func submit(_ id: String, on session: NativeSession) throws {
        session.emit(.started(externalID: id, model: model))
        guard let command = ComposerCommand(session.prompt) else {
            return try startTurn(id, text: session.prompt, on: session)
        }
        switch command.name {
        case "compact":
            guard command.arguments.isEmpty else { throw ProtocolFailure("Codex /compact takes no arguments.") }
            compacting = true
            try rpc.request("thread/compact/start", ["threadId": id], on: session, prompt: true)
        case "review":
            let target = command.arguments.isEmpty ? ["type": "uncommittedChanges"]
                : ["type": "custom", "instructions": command.arguments]
            try rpc.request("review/start", ["threadId": id, "target": target, "delivery": "inline"],
                            on: session, prompt: true)
        case "plan":
            guard !command.arguments.isEmpty else { throw ProtocolFailure("Add a task after /plan.") }
            try startTurn(id, text: command.arguments, plan: true, on: session)
        default:
            // A queued command may outlive the picker, change accounts or run in a new worktree.
            try rpc.request("skills/list", ["cwds": [session.options.workdir], "forceReload": true], on: session)
        }
    }

    private func startTurn(_ id: String, text: String, plan: Bool = false,
                           skill: AgentCommand? = nil, on session: NativeSession) throws {
        var input: [WireObject] = [["type": "text", "text": text]]
        if let name = skill?.skillName, let path = skill?.skillPath {
            input.append(["type": "skill", "name": name, "path": path])
        }
        var params: WireObject = ["threadId": id, "input": input]
        let effort = session.options.effort?.clamped(to: .codex, model: session.options.model).rawValue
        params["model"] = session.options.model
        params["effort"] = effort
        // /plan applies to one turn. Explicitly leave Plan for the next regular prompt.
        if plan || planning {
            guard let selected = session.options.model ?? model else { throw ProtocolFailure("Unknown Codex model.") }
            var settings: WireObject = ["model": selected, "developer_instructions": NSNull()]
            settings["reasoning_effort"] = effort
            params["collaborationMode"] = ["mode": plan ? "plan" : "default", "settings": settings] as WireObject
        }
        planning = plan
        try rpc.request("turn/start", params, on: session, prompt: true)
    }

    func steer(_ message: String, id: String, on session: NativeSession) throws {
        guard let thread, let turn, !finished else { throw SessionManagerError.notActive }
        let params: WireObject = ["threadId": thread, "expectedTurnId": turn,
                                  "input": [["type": "text", "text": message]]]
        try session.send(["jsonrpc": "2.0", "id": id, "method": "turn/steer", "params": params])
        steering.insert(id)
    }

    private func finishIfReady(_ session: NativeSession) {
        if finished && steering.isEmpty {
            session.emit(.completed(result: lastMessage, isError: false, usage: usage))
        }
    }

    func receive(_ frame: WireObject, on session: NativeSession) throws {
        if frame["method"] == nil, let id = frame["id"] as? String, steering.remove(id) != nil {
            if let error = frame["error"] as? WireObject {
                session.resolve(id, error: ProtocolFailure(error["message"] as? String ?? "Codex rejected the steer."))
            } else if let result = frame["result"] as? WireObject, result["turnId"] as? String == turn {
                session.resolve(id)
            } else {
                session.resolve(id, error: SessionManagerError.deliveryUnknown)
            }
            finishIfReady(session)
            return
        }
        if let (method, result) = try rpc.response(frame) {
            switch method {
            case "initialize":
                try session.send(["method": "initialized"])
                if session.options.instructions != nil || !session.options.additionalDirectories.isEmpty {
                    try rpc.request("config/read", ["cwd": session.options.workdir], on: session)
                } else { try open(session, config: [:]) }
            case "config/read":
                guard let config = result["config"] as? WireObject else {
                    throw ProtocolFailure("Could not read Codex settings.")
                }
                try open(session, config: config)
            case "thread/start", "thread/resume":
                guard let id = (result["thread"] as? WireObject)?["id"] as? String, !id.isEmpty,
                      session.externalID == nil || session.externalID == id else {
                    throw ProtocolFailure("Codex returned an unexpected thread.")
                }
                thread = id
                model = result["model"] as? String
                tier = result["serviceTier"] as? String
                try submit(id, on: session)
            case "skills/list":
                guard let thread, let command = ComposerCommand(session.prompt),
                      let skill = AgentCommand.skills(result)?.first(where: { $0.id.lowercased() == command.name }),
                      let name = skill.skillName else {
                    throw ProtocolFailure("This Codex skill is unavailable in the current folder or account.")
                }
                let suffix = command.arguments.isEmpty ? "" : " " + command.arguments
                try startTurn(thread, text: "$" + name + suffix, skill: skill, on: session)
            case "thread/compact/start":
                // Compaction returns {}. Its turn ID arrives in a separate notification.
                session.checkDelivery { [weak self] in self?.turn == nil && self?.compacting == true }
            case "turn/start", "review/start":
                guard let id = (result["turn"] as? WireObject)?["id"] as? String else {
                    throw ProtocolFailure("Codex did not return a turn ID.")
                }
                turn = id
                session.allowSteering()
            default: break
            }
            return
        }
        guard let method = frame["method"] as? String else { return }
        if let id = frame["id"] { return try rpc.decline(method, id: id, on: session) }
        guard let params = frame["params"] as? WireObject, let thread,
              params["threadId"] as? String == thread else { return }
        if compacting, method == "turn/started", turn == nil {
            turn = (params["turn"] as? WireObject)?["id"] as? String
        }
        guard let turn else { return }
        if let id = params["turnId"] as? String, id != turn { return }
        switch method {
        case "thread/tokenUsage/updated":
            // SessionUsage matches cumulative counters with the native rollout.
            if let total = (params["tokenUsage"] as? WireObject)?["total"] as? WireObject {
                usage = .native(total)
                usage?.serviceTier = tier
            }
        case "item/started", "item/completed":
            if let item = params["item"] as? WireObject {
                show(item, completed: method == "item/completed", on: session)
            }
        case "error":
            if let message = (params["error"] as? WireObject)?["message"] as? String {
                session.emit(.notice(message))
            }
        case "turn/completed":
            guard let end = params["turn"] as? WireObject, end["id"] as? String == turn else { return }
            guard end["status"] as? String == "completed" else {
                let error = end["error"] as? WireObject
                if end["status"] as? String == "failed", error?["codexErrorInfo"] as? String == "usageLimitExceeded" {
                    session.emit(.rateLimited(message: "Usage limit reached. " + (error?["message"] as? String ?? ""),
                                              resetsAt: nil))
                    return
                }
                throw ProtocolFailure(error?["message"] as? String ?? "Codex turn did not complete.")
            }
            if compacting {
                lastMessage = "Context compacted."
                session.emit(.text(lastMessage))
            }
            finished = true
            if !steering.isEmpty {
                session.checkDelivery { [weak self] in self?.steering.isEmpty == false }
            }
            finishIfReady(session)
        default: break
        }
    }

    private func show(_ item: WireObject, completed: Bool, on session: NativeSession) {
        guard let type = item["type"] as? String else { return }
        switch (type, completed) {
        case ("exitedReviewMode", true):
            if let review = item["review"] as? String, !review.isEmpty, review != lastMessage {
                lastMessage = review
                session.emit(.text(review))
            }
        case ("agentMessage", true), ("plan", true):
            guard let text = item["text"] as? String, !text.isEmpty, !CodexParser.isBrowserCompletion(text) else { return }
            lastMessage = text
            session.emit(.text(text))
        case ("commandExecution", false):
            session.emit(.toolUse(name: "command", detail: JSONLine.clip(item["command"] as? String ?? "", 160)))
        case ("mcpToolCall", false):
            let name = [item["server"], item["tool"]].compactMap { $0 as? String }.joined(separator: ".")
            session.emit(.toolUse(name: name, detail: JSONLine.summarize(item["arguments"])))
        case ("mcpToolCall", true):
            if let directory = session.mediaDirectory, let result = item["result"] as? WireObject {
                ToolImages(directory: directory).extract(result["content"]).forEach(session.emit)
            }
        case ("fileChange", true):
            let changes = item["changes"] as? [WireObject] ?? []
            let paths = changes.compactMap { $0["path"] as? String }.joined(separator: ", ")
            session.emit(.toolUse(name: "file_change", detail: JSONLine.clip(paths, 160)))
        case ("webSearch", false):
            session.emit(.toolUse(name: "web_search", detail: JSONLine.clip(item["query"] as? String ?? "", 160)))
        default: break
        }
    }
}
