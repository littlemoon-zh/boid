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
// FAKEAGENT_LOG=<file> appends one JSON line per launch (args, cwd, scenario),
// so tests can check what boid asked for.
// FAKEAGENT_RUN=<shell command> is run by the `run` scenario before answering
// (e.g. a fake bot calling `boidctl session new`).
// FAKEAGENT_DELAY=<seconds> pauses between lines (default 0.02).
// FAKEAGENT_LINGER=<seconds> is how long `linger` stays alive after its result (default 30).

enum Kind: String { case claude, codex, agy }

enum Scenario: String, CaseIterable {
    case success     // text, a tool call, more text, a successful result
    case error       // the CLI reports a failed run
    case ratelimit   // usage limit / quota exhausted
    case linger      // successful result, then the process stays alive
    case orphan      // successful result and exit, but a child keeps stdout open
    case slow        // like success, half a second between lines
    case crash       // one line, then exit 2 with an error on stderr
    case empty       // prints nothing, exits 0
    case plaintext   // prints plain text instead of JSON
    case nested      // agy's newer nested event shape (others: success)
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
    if args.first == "exec" { return .codex }
    if args.contains("--verbose") { return .claude }
    return .agy
}()

if args.contains("--version") {
    print("fakeagent (\(kind.rawValue)) 0.0.0")
    exit(0)
}

let prompt: String
let resumeID: String?
switch kind {
case .claude:
    prompt = value(after: "-p") ?? ""
    resumeID = value(after: "--resume")
case .agy:
    prompt = value(after: "-p") ?? ""
    resumeID = value(after: "--conversation")
case .codex:
    prompt = args.last ?? ""
    resumeID = value(after: "resume")
}

let scenario: Scenario = {
    if let range = prompt.range(of: #"\[\[fake:([a-z]+)\]\]"#, options: .regularExpression) {
        let name = prompt[range].dropFirst(7).dropLast(2)
        if let s = Scenario(rawValue: String(name)) { return s }
    }
    return env["FAKEAGENT_SCENARIO"].flatMap(Scenario.init(rawValue:)) ?? .success
}()
let model = value(after: "--model") ?? (kind == .claude ? "claude-fake" : kind == .codex ? "gpt-fake" : "gemini-fake")
let sessionID = resumeID ?? {
    switch kind {
    case .claude: return UUID().uuidString.lowercased()
    case .codex: return UUID().uuidString.lowercased()
    case .agy: return "conv-" + UUID().uuidString.prefix(8).lowercased()
    }
}()
let cwd = FileManager.default.currentDirectoryPath
let cleanPrompt = prompt.replacingOccurrences(of: #"\[\[fake:[a-z]+\]\]"#, with: "", options: .regularExpression)
    .trimmingCharacters(in: .whitespacesAndNewlines)
let firstLine = cleanPrompt.split(separator: "\n").first.map(String.init) ?? ""
let quoted = firstLine.count > 80 ? String(firstLine.prefix(79)) + "…" : firstLine
var answer = "Fake \(kind.rawValue) answer to: \(quoted)"

// MARK: Log

if let logPath = env["FAKEAGENT_LOG"], !logPath.isEmpty {
    let record: [String: Any] = [
        "kind": kind.rawValue, "args": args, "cwd": cwd, "scenario": scenario.rawValue,
        "prompt": prompt, "resume": resumeID ?? NSNull(),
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

// MARK: Output helpers

let lineDelay = scenario == .slow ? 0.5 : (env["FAKEAGENT_DELAY"].flatMap(Double.init) ?? 0.02)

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

// MARK: Claude Code (`claude -p … --output-format stream-json --verbose`)

@MainActor func claude() {
    func assistant(_ block: [String: Any]) {
        emit(["type": "assistant", "session_id": sessionID,
              "message": ["id": "msg_" + UUID().uuidString.prefix(8), "type": "message", "role": "assistant",
                          "content": [block]]])
    }
    func result(_ text: String, isError: Bool, subtype: String) {
        emit(["type": "result", "subtype": subtype, "is_error": isError, "duration_ms": 1234, "num_turns": 2,
              "result": text, "session_id": sessionID, "total_cost_usd": 0.0012,
              "usage": ["input_tokens": 1200, "output_tokens": 85]])
    }
    emit(["type": "system", "subtype": "init", "cwd": cwd, "session_id": sessionID,
          "tools": ["Bash", "Read", "Edit"], "model": model, "permissionMode": value(after: "--permission-mode") ?? "default"])
    // A scripted exchange for the app's local demo, using the real worker event path.
    if env["FAKEAGENT_DEMO"] == "1" && env["BOID_BOT_ID"] != nil {
        let response: String?
        if prompt == "Keep an eye on the release notes for me." {
            response = "I’ll let you know when the release notes are ready."
        } else if prompt.hasPrefix("[boid event]"), prompt.contains("Write release notes") {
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
        result("Claude AI usage limit reached|\(resetEpoch)", isError: true, subtype: "error_during_execution")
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

// MARK: Codex (`codex exec --json …`)

@MainActor func codex() {
    emit(["type": "thread.started", "thread_id": sessionID])
    emit(["type": "turn.started"])
    switch scenario {
    case .error:
        emit(["type": "error", "message": "Reconnecting... 1/5"])
        emit(["type": "turn.failed", "error": ["message": "Fake failure: stream disconnected."]])
        return
    case .ratelimit:
        emit(["type": "turn.failed", "error": ["message": "You've hit your usage limit. Try again later."]])
        return
    case .hang:
        waitForStop()
        return
    case .run:
        answer = runHook()
    default:
        emit(["type": "item.completed", "item": ["id": "item_0", "type": "reasoning", "text": "**Looking around**"]])
        emit(["type": "item.started", "item": ["id": "item_1", "type": "command_execution", "command": "bash -lc ls",
                                                 "aggregated_output": "", "exit_code": NSNull(), "status": "in_progress"]])
        emit(["type": "item.completed", "item": ["id": "item_1", "type": "command_execution", "command": "bash -lc ls",
                                                   "aggregated_output": "README.md\n", "exit_code": 0, "status": "completed"]])
    }
    emit(["type": "item.completed", "item": ["id": "item_2", "type": "agent_message", "text": answer]])
    emit(["type": "turn.completed", "usage": ["input_tokens": 2400, "cached_input_tokens": 2000, "output_tokens": 60]])
}

// MARK: Antigravity (`agy --output-format stream-json … -p`)

@MainActor func agy() {
    let nested = scenario == .nested
    // Flat: {"type":"step_update","conversation_id":…,…}. Nested: {"event":"step_update","step_update":{…}}.
    func event(_ name: String, _ payload: [String: Any]) {
        if nested {
            emit(["event": name, name: payload])
        } else {
            var flat = payload
            flat["type"] = name
            emit(flat)
        }
    }
    func step(_ index: Int, _ state: String, _ type: String, _ extra: [String: Any] = [:]) {
        var payload: [String: Any] = ["conversation_id": sessionID, "step_index": index, "state": state, "step_type": type]
        for (k, v) in extra { payload[k] = v }
        event("step_update", payload)
    }
    func result(status: String, response: String, error: String? = nil) {
        var payload: [String: Any] = ["conversation_id": sessionID, "status": status, "response": response,
                                      "duration_seconds": 1.5, "num_turns": 1,
                                      "usage": ["input_tokens": 900, "output_tokens": 12]]
        if let error { payload["error"] = error }
        event("result", payload)
    }
    let initPayload: [String: Any] = ["cwd": cwd, "tools": ["run_command", "write_file"], "permission_mode": "auto", "model": model]
    if nested {
        emit(["event": "init", "conversation_id": sessionID, "init": initPayload])
    } else {
        event("init", initPayload)
    }
    step(0, "DONE", "user_input")
    switch scenario {
    case .error:
        result(status: "ERROR", response: "", error: "Fake failure: unknown model.")
        return
    case .ratelimit:
        result(status: "ERROR", response: "", error: "RESOURCE_EXHAUSTED: quota exceeded for this account.")
        return
    case .hang:
        waitForStop()
        return
    case .run:
        answer = runHook()
    default:
        step(1, "ACTIVE", "tool", ["tool_name": "run_command", "tool_info": ["command": "ls"]])
        step(1, "DONE", "tool", ["tool_name": "run_command", "duration_seconds": 0.4])
    }
    // Text arrives as deltas, like the real CLI.
    let mid = answer.index(answer.startIndex, offsetBy: answer.count / 2)
    step(2, "ACTIVE", "agent_response", ["text_delta": String(answer[..<mid])])
    step(2, "ACTIVE", "agent_response", ["text_delta": String(answer[mid...])])
    step(2, "DONE", "agent_response")
    result(status: "SUCCESS", response: answer)
}

// MARK: Main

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

switch kind {
case .claude: claude()
case .codex: codex()
case .agy: agy()
}

if scenario == .error || scenario == .ratelimit { exit(1) }
if scenario == .orphan {
    // Like a CLI that leaves a background shell behind: the child inherits
    // stdout, so the pipe stays open after this process is gone.
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/sh")
    child.arguments = ["-c", "sleep \(env["FAKEAGENT_LINGER"] ?? "30")"]
    try? child.run()
}
if scenario == .linger {
    // The answer is out, but the process keeps stdout open, like a CLI that
    // waits on a child process or slow shutdown work.
    Thread.sleep(forTimeInterval: env["FAKEAGENT_LINGER"].flatMap(Double.init) ?? 30)
}
exit(0)
