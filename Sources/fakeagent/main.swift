import Foundation

// A stand-in for the `claude`, `codex` and `agy` CLIs, used by tests and by the
// app's demo mode. It takes the same arguments as the real CLI and prints the
// kind of output that CLI prints, so boid's adapters, session manager and bot
// loop run exactly as they do with the real thing, without spending quota.
//
// Which CLI it pretends to be: the name it was started as (link it as
// `claude`, `codex` or `agy`), or FAKEAGENT_KIND.
//
// What happens: a tag in the prompt such as `[[fake:linger]]`, else
// FAKEAGENT_SCENARIO, else `success`. See `Scenario` for the list.
//
// FAKEAGENT_LOG=<file> appends one JSON line per turn (args, cwd, scenario),
// so tests can check what boid asked for.
// FAKEAGENT_RUN=<shell command> is run by the `run` scenario before answering
// (e.g. a fake bot calling `boidctl session new`).
// FAKEAGENT_DELAY=<seconds> pauses between lines (default 0.02).
// FAKEAGENT_LINGER=<seconds> is how long an orphan child stays alive (default 30).

enum Kind: String { case claude, codex, agy }

enum Scenario: String, CaseIterable {
    case success     // text, a tool call, more text, a successful result
    case error       // the CLI reports a failed run
    case ratelimit   // usage limit / quota exhausted
    case linger      // successful result, then the process stays alive
    case orphan      // successful result and exit, but a child keeps stdout open
    case steer       // wait for a second native input before answering
    case slow        // like success, half a second between lines
    case crash       // one line, then exit 2 with an error on stderr
    case empty       // prints nothing, exits 0
    case plaintext   // prints plain text instead of JSON
    case nested      // split the ACP reply into two chunks
    case hang        // starts, then never answers (for Stop)
    case run         // runs FAKEAGENT_RUN, then answers with its output
}

// Do not leave a simulated long-running task alive after its app exits.
func waitForStop() {
    let parent = getppid()
    for _ in 0..<600 {
        if parent == 1 || getppid() != parent { return }
        Thread.sleep(forTimeInterval: 1)
    }
}

let env = ProcessInfo.processInfo.environment
let args = Array(CommandLine.arguments.dropFirst())

@MainActor func value(after flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    return args[i + 1]
}

let invokedAs = URL(fileURLWithPath: CommandLine.arguments[0]).lastPathComponent
let kind: Kind = {
    if let forced = env["FAKEAGENT_KIND"].flatMap(Kind.init(rawValue:)) { return forced }
    if let named = Kind(rawValue: invokedAs) { return named }
    if args.first == "app-server" { return .codex }
    if args.contains("--verbose") { return .claude }
    return .agy
}()

if args.contains("--version") {
    print("fakeagent (\(kind.rawValue)) 0.0.0")
    exit(0)
}

// MARK: Output helpers

var lineDelay = 0.0

@MainActor func emit(_ object: [String: Any]) {
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    FileHandle.standardOutput.write(data + Data("\n".utf8))
    if lineDelay > 0 { Thread.sleep(forTimeInterval: lineDelay) }
}

@MainActor func emitText(_ text: String) {
    FileHandle.standardOutput.write(Data((text + "\n").utf8))
}

@MainActor func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

@MainActor func runHook() -> String {
    guard let command = env["FAKEAGENT_RUN"], !command.isEmpty else { return "(FAKEAGENT_RUN not set)" }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    process.standardInput = FileHandle.nullDevice
    do { try process.run() } catch { return "could not run: \(error)" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

let resetEpoch = Int(Date().timeIntervalSince1970) + 3600


typealias Object = [String: Any]
let cwd = FileManager.default.currentDirectoryPath
var resumeID = value(after: "--resume")
var sessionID = resumeID ?? UUID().uuidString.lowercased()
var model = value(after: "--model") ?? "\(kind.rawValue)-fake"
var effort = value(after: "--effort")
var mode = value(after: "--permission-mode")
var guide = value(after: "--append-system-prompt")
var roots = args.indices.compactMap { i in i > 0 && args[i - 1] == "--add-dir" ? args[i] : nil }
var turns = 0

@MainActor func respond(to frame: Object) {
    let id = frame["id"] ?? NSNull()
    let params = frame["params"] as? Object ?? [:]
    func reply(_ result: Object = [:]) {
        emit(["jsonrpc": "2.0", "id": id, "result": result])
    }
    func notify(_ method: String, _ params: Object) {
        emit(["jsonrpc": "2.0", "method": method, "params": params])
    }
    let prompt: String
    if kind == .claude {
        if frame["type"] as? String == "control_request" {
            emit(["type": "control_response", "response": ["request_id": frame["request_id"] ?? "", "subtype": "success"]])
            return
        }
        guard let content = (frame["message"] as? Object)?["content"] as? String else { return }
        prompt = content
    } else {
        switch frame["method"] as? String {
        case "initialize":
            let capabilities: Object = ["sessionCapabilities": ["resume": Object()],
                                        "_meta": ["antigravity": ["systemPrompt": ["append": true]]]]
            return reply(["agentCapabilities": capabilities])
        case "config/read":
            return reply(["config": ["developer_instructions": "User defaults"]])
        case "thread/start", "thread/resume":
            resumeID = params["threadId"] as? String
            sessionID = resumeID ?? sessionID
            mode = params["sandbox"] as? String
            guide = params["developerInstructions"] as? String
            let config = params["config"] as? Object
            let policy = config?["sandbox_workspace_write"] as? Object
            roots = policy?["writable_roots"] as? [String] ?? []
            model = params["model"] as? String ?? model
            return reply(["thread": ["id": sessionID], "model": model])
        case "session/new", "session/resume":
            resumeID = params["sessionId"] as? String
            sessionID = resumeID ?? sessionID
            let meta = params["_meta"] as? Object
            let agy = meta?["antigravity"] as? Object
            guide = (agy?["systemPrompt"] as? Object)?["append"] as? String
            return reply(["sessionId": sessionID, "models": ["currentModelId": model]])
        case "session/set_mode":
            mode = params["modeId"] as? String
            return reply()
        case "session/set_model":
            model = params["modelId"] as? String ?? model
            return reply()
        case "session/set_config_option":
            effort = params["value"] as? String
            return reply()
        case "skills/list":
            let skill: Object = ["name": "probe", "enabled": true, "path": "/fixture/probe/SKILL.md"]
            return reply(["data": [["cwd": cwd, "skills": [skill]] as Object]])
        case "thread/compact/start":
            let turn = UUID().uuidString
            reply()
            notify("turn/started", ["threadId": sessionID, "turn": ["id": turn]])
            notify("turn/completed", ["threadId": sessionID, "turn": ["id": turn, "status": "completed"]])
            return
        case "review/start":
            prompt = "review " + ((params["target"] as? Object)?["type"] as? String ?? "")
        case "turn/start":
            effort = params["effort"] as? String
            let items = params["input"] as? [Object] ?? []
            let text = items.first?["text"] as? String ?? ""
            if let skill = items.first(where: { $0["type"] as? String == "skill" }) {
                prompt = (skill["path"] as? String ?? "") + " " + text
            } else if let collaboration = params["collaborationMode"] as? Object {
                prompt = (collaboration["mode"] as? String ?? "") + " " + text
            } else { prompt = text }
        case "session/prompt":
            prompt = (params["prompt"] as? [Object])?.first?["text"] as? String ?? ""
        default: return
        }
    }
    turns += 1
    defer { resumeID = sessionID }
    let input = prompt
    let task: String
    if input.hasPrefix("[boid update] "), let split = input.range(of: "\n\n") {
        task = String(input[split.upperBound...])
    } else {
        task = input
    }

    let scenario: Scenario = {
        if let limited = env["FAKEAGENT_LIMIT_PROFILE"],
           limited == env[kind == .claude ? "CLAUDE_CONFIG_DIR" : "CODEX_HOME"] { return .ratelimit }
        if let range = task.range(of: #"\[\[fake:([a-z]+)\]\]"#, options: .regularExpression) {
            let name = task[range].dropFirst(7).dropLast(2)
            if let s = Scenario(rawValue: String(name)) { return s }
        }
        return env["FAKEAGENT_SCENARIO"].flatMap(Scenario.init(rawValue:)) ?? .success
    }()
    let cleanPrompt = task.replacingOccurrences(of: #"\[\[fake:[a-z]+\]\]"#, with: "", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
    let firstLine = cleanPrompt.split(separator: "\n").first.map(String.init) ?? ""
    let quoted = firstLine.count > 80 ? String(firstLine.prefix(79)) + "…" : firstLine
    var answer = "Fake \(kind.rawValue) answer to: \(quoted)"

    // MARK: Log

    if let logPath = env["FAKEAGENT_LOG"], !logPath.isEmpty {
        let record: [String: Any] = [
            "kind": kind.rawValue, "args": args, "cwd": cwd, "scenario": scenario.rawValue,
            "prompt": prompt, "instructions": guide ?? "", "directories": roots,
            "mode": mode ?? "", "pid": getpid(), "model": model, "effort": effort ?? "", "resume": resumeID ?? NSNull(),
            "env": env.filter { $0.key.hasPrefix("BOID_") || $0.key == "CLAUDE_CONFIG_DIR" || $0.key == "CODEX_HOME" },
        ]
        if let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) {
            let url = URL(fileURLWithPath: logPath)
            if !FileManager.default.fileExists(atPath: logPath) { FileManager.default.createFile(atPath: logPath, contents: nil) }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data + Data("\n".utf8))
                try? handle.close()
            }
        }
    }

    lineDelay = scenario == .slow ? 0.5 : (env["FAKEAGENT_DELAY"].flatMap(Double.init) ?? 0.02)
    switch scenario {
    case .empty:
        exit(0)
    case .plaintext:
        emitText("Starting up…")
        emitText(answer)
        exit(0)
    case .crash:
        if kind == .claude {
            emit(["type": "system", "subtype": "init", "cwd": cwd, "session_id": sessionID, "tools": [], "model": model])
        } else {
            emitText("Starting up…")
        }
        fail("fatal: fake crash (segmentation fault)", code: 2)
    default:
        break
    }

    if scenario == .steer {
        // Force the ordering that is most likely to break each native client.
        let turn = UUID().uuidString
        if kind == .codex { reply(["turn": ["id": turn]]) }
        if kind == .claude {
            emit(["type": "system", "subtype": "init", "session_id": sessionID, "model": model])
        }
        guard let line = readLine(), let update = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? Object
        else { return }
        let secondID = update["id"] ?? NSNull()
        let request = update["params"] as? Object ?? [:]
        switch kind {
        case .claude:
            guard let uuid = update["uuid"] as? String,
                  let message = (update["message"] as? Object)?["content"] as? String else { exit(2) }
            emit(["type": "command_lifecycle", "command_uuid": uuid, "state": "queued"])
            emit(["type": "result", "subtype": "success", "result": "old", "total_cost_usd": 0.01,
                  "usage": ["input_tokens": 10]])
            emit(["type": "command_lifecycle", "command_uuid": uuid, "state": "started"])
            emit(["type": "result", "subtype": "success", "result": message, "total_cost_usd": 0.03,
                  "usage": ["input_tokens": 20]])
        case .codex:
            guard update["method"] as? String == "turn/steer",
                  request["expectedTurnId"] as? String == turn, request["threadId"] as? String == sessionID,
                  let message = (request["input"] as? [Object])?.first?["text"] as? String else { exit(2) }
            notify("item/completed", ["threadId": sessionID, "turnId": turn,
                                      "item": ["type": "agentMessage", "text": message == "reject" ? "old" : message]])
            notify("turn/completed", ["threadId": sessionID, "turn": ["id": turn, "status": "completed"]])
            if message == "reject" {
                emit(["id": secondID, "error": ["message": "Turn ended"]])
            } else {
                emit(["id": secondID, "result": ["turnId": turn]])
            }
        case .agy:
            guard update["method"] as? String == "session/prompt", request["sessionId"] as? String == sessionID,
                  let message = (request["prompt"] as? [Object])?.first?["text"] as? String else { exit(2) }
            reply(["stopReason": "end_turn"])
            let chunk: Object = ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": message]]
            notify("session/update", ["sessionId": sessionID, "update": chunk])
            emit(["id": secondID, "result": ["stopReason": "end_turn"]])
        }
        return
    }

    func claude() {
        func assistant(_ block: [String: Any]) {
            emit(["type": "assistant", "session_id": sessionID,
                  "message": ["id": "msg_" + UUID().uuidString.prefix(8), "type": "message", "role": "assistant",
                              "content": [block]]])
        }
        func result(_ text: String, isError: Bool, subtype: String) {
            emit(["type": "result", "subtype": subtype, "is_error": isError, "duration_ms": 1234, "num_turns": 2,
                  "result": text, "session_id": sessionID, "total_cost_usd": 0.0012 * Double(turns),
                  "usage": ["input_tokens": 1200, "output_tokens": 85]])
        }
        emit(["type": "system", "subtype": "init", "cwd": cwd, "session_id": sessionID,
              "tools": ["Bash", "Read", "Edit"], "model": model, "permissionMode": value(after: "--permission-mode") ?? "default"])
        // A scripted exchange for the app's local demo, using the real worker event path.
        if env["FAKEAGENT_DEMO"] == "1" && env["BOID_BOT_ID"] != nil {
            let response: String?
            if task == "Keep an eye on the release notes for me." {
                response = "I’ll let you know when the release notes are ready."
            } else if task.hasPrefix("[boid event]"), task.contains("Write release notes") {
                response = "Codex finished the release notes. Open the session to review them or hand them off to another agent."
            } else {
                response = nil
            }
            if let response {
                assistant(["type": "text", "text": response])
                result(response, isError: false, subtype: "success")
                return
            }
        }
        switch scenario {
        case .error:
            result("Fake failure: the model returned an error.", isError: true, subtype: "error_during_execution")
            return
        case .ratelimit:
            if env["FAKEAGENT_LIMIT_AFTER_TOOL"] == "1" {
                assistant(["type": "tool_use", "name": "Bash", "input": ["command": "ls"]])
            }
            if env["FAKEAGENT_TYPED_LIMIT"] == "1" {
                emit(["type": "rate_limit_event", "rate_limit_info": [
                    "status": "rejected", "errorCode": "credits_required", "resetsAt": resetEpoch] as Object])
                emit(["type": "assistant", "error": "rate_limit", "message": [
                    "content": [["type": "text", "text": "No credits"]]]])
                emit(["type": "result", "is_error": true, "result": "No credits", "num_turns": 1, "total_cost_usd": 0])
                return
            }
            emit(["type": "result", "is_error": true, "result": "Claude AI usage limit reached|\(resetEpoch)",
                  "num_turns": 1, "total_cost_usd": 0])
            return
        case .hang:
            waitForStop()
            return
        case .run:
            assistant(["type": "tool_use", "id": "toolu_run", "name": "Bash", "input": ["command": env["FAKEAGENT_RUN"] ?? ""]])
            answer = runHook()
        default:
            assistant(["type": "text", "text": "Let me look first."])
            assistant(["type": "tool_use", "id": "toolu_1", "name": "Bash", "input": ["command": "ls", "description": "List files"]])
            emit(["type": "user", "session_id": sessionID,
                  "message": ["role": "user", "content": [["tool_use_id": "toolu_1", "type": "tool_result", "content": "README.md", "is_error": false]]]])
        }
        assistant(["type": "text", "text": answer])
        result(answer, isError: false, subtype: "success")
    }

    if kind == .claude {
        claude()
    } else {
        if scenario == .error || scenario == .ratelimit {
            let error = scenario == .error ? "Fake failure: unknown model." : "You've hit your usage limit."
            if kind == .codex, scenario == .ratelimit,
               env["FAKEAGENT_LIMIT_AFTER_TOOL"] == "1" || env["FAKEAGENT_TYPED_LIMIT"] == "1" {
                let turn = UUID().uuidString
                reply(["turn": ["id": turn]])
                if env["FAKEAGENT_LIMIT_AFTER_TOOL"] == "1" {
                    notify("item/started", ["threadId": sessionID, "turnId": turn, "item": ["type": "fileChange"]])
                }
                return notify("turn/completed", ["threadId": sessionID, "turn": [
                    "id": turn, "status": "failed", "error": ["codexErrorInfo": "usageLimitExceeded",
                                                               "message": "No credits"]] as Object])
            }
            return emit(["id": id, "jsonrpc": "2.0", "error": ["code": -32000, "message": error] as Object])
        }
        if scenario == .hang { return waitForStop() }
        if scenario == .run { answer = runHook() }
        let usage = ["inputTokens": 900 * turns, "outputTokens": 12 * turns, "cachedInputTokens": 100 * turns]
        if kind == .codex {
            let turn = UUID().uuidString
            reply(["turn": ["id": turn]])
            notify("item/completed", ["threadId": sessionID, "turnId": "stale",
                                      "item": ["type": "agentMessage", "text": "previous turn"]])
            notify("item/completed", ["threadId": sessionID, "turnId": turn,
                                      "item": ["type": "agentMessage", "text": answer]])
            notify("thread/tokenUsage/updated", ["threadId": sessionID, "turnId": turn, "tokenUsage": ["total": usage]])
            notify("turn/completed", ["threadId": sessionID, "turn": ["id": turn, "status": "completed"]])
        } else {
            let mid = answer.index(answer.startIndex, offsetBy: answer.count / 2)
            for part in [answer[..<mid], answer[mid...]] {
                let update: Object = ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": String(part)]]
                notify("session/update", ["sessionId": sessionID, "update": update])
            }
            reply(["stopReason": "end_turn", "usage": ["inputTokens": 900, "outputTokens": 12]])
        }
    }
    if scenario == .orphan {
        // Like a CLI that leaves a background shell behind: the child inherits
        // stdout, so the pipe stays open after this process is gone.
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sh")
        child.arguments = ["-c", "sleep \(env["FAKEAGENT_LINGER"] ?? "30")"]
        try? child.run()
        exit(0)
    }
}

while let line = readLine() {
    if let frame = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? Object {
        respond(to: frame)
    }
}
