import BoidCore
import Foundation

// boidctl: a command-line way to drive boid without the app.
//
//   boidctl run <claude|codex|antigravity> "<prompt>" [--model M] [--cwd DIR] [--goal TITLE] [--title TITLE]
//   boidctl send <session-id> "<message>"
//   boidctl board
//   boidctl events <session-id>
//   boidctl parse <claude|codex|antigravity> <file.jsonl>   (check a recorded stream)
//   boidctl command <claude|codex|antigravity> "<prompt>" [--model M]   (print the CLI line only)

let usage = """
usage:
  boidctl run <claude|codex|antigravity> "<prompt>" [--model M] [--cwd DIR] [--goal TITLE] [--title TITLE]
  boidctl send <session-id> "<message>"
  boidctl board
  boidctl events <session-id>
  boidctl parse <claude|codex|antigravity> <file.jsonl>
  boidctl command <claude|codex|antigravity> "<prompt>" [--model M]

Data lives in $BOID_HOME (default: ~/Library/Application Support/boid).
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func agentKind(_ name: String) -> AgentKind {
    switch name.lowercased() {
    case "claude", "claude-code", "claudecode": return .claudeCode
    case "codex": return .codex
    case "antigravity", "agy", "gemini": return .antigravity
    default: fail("unknown agent '\(name)'. Use claude, codex or antigravity.")
    }
}

/// Splits `--flag value` options from positional arguments.
func parseOptions(_ args: ArraySlice<String>) -> (positional: [String], options: [String: String]) {
    var positional: [String] = []
    var options: [String: String] = [:]
    var iterator = args.makeIterator()
    while let arg = iterator.next() {
        if arg.hasPrefix("--") {
            options[String(arg.dropFirst(2))] = iterator.next() ?? ""
        } else {
            positional.append(arg)
        }
    }
    return (positional, options)
}

func describe(_ event: AgentEvent) -> String { event.displayText }

func printBoard(_ board: Board) {
    if board.groups.isEmpty { print("(no sessions yet)"); return }
    for group in board.groups {
        print("■ \(group.goal?.title ?? "No goal")")
        for session in group.sessions {
            let account = session.accountID.map { " @\($0.prefix(8))" } ?? ""
            print("  [\(session.status.rawValue)] \(session.title)  (\(session.agent.displayName)\(account))  \(session.id)")
            if !session.summary.isEmpty { print("      \(session.summary)") }
        }
    }
}

let arguments = CommandLine.arguments
guard arguments.count >= 2 else { print(usage); exit(0) }
let command = arguments[1]
let (positional, options) = parseOptions(arguments.dropFirst(2))

switch command {
case "parse":
    guard positional.count == 2 else { fail(usage) }
    let parser = agentKind(positional[0]).defaultAdapter().makeParser()
    guard let text = try? String(contentsOfFile: positional[1], encoding: .utf8) else {
        fail("cannot read \(positional[1])")
    }
    for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
        for event in parser.parse(line: String(line)) { print(describe(event)) }
    }
    for event in parser.finish() { print(describe(event)) }

case "command":
    guard positional.count == 2 else { fail(usage) }
    let adapter = agentKind(positional[0]).defaultAdapter()
    let spec = adapter.command(for: LaunchRequest(prompt: positional[1],
                                                  workdir: FileManager.default.currentDirectoryPath,
                                                  model: options["model"]))
    print(spec.shellLine)

case "board":
    let store = try BoidPaths.default().openStore()
    printBoard(try await store.board())

case "events":
    guard positional.count == 1 else { fail(usage) }
    let store = try BoidPaths.default().openStore()
    for stored in try await store.events(sessionID: positional[0]) {
        print(describe(stored.event))
    }

case "run", "send":
    let paths = BoidPaths.default()
    let store = try paths.openStore()
    let manager = SessionManager(store: store) { _, output in
        switch output {
        case .event(let event): print(describe(event))
        case .exited(let status, let stderr):
            print("■ exited \(status)")
            if status != 0, !stderr.isEmpty { print(stderr) }
        }
    }
    let sessionID: String
    if command == "run" {
        guard positional.count == 2 else { fail(usage) }
        let agent = agentKind(positional[0])
        let prompt = positional[1]
        let goal = try await store.createGoal(title: options["goal"] ?? TitleMaker.make(from: prompt))
        let id = UUID().uuidString
        let workdir = options["cwd"] ?? paths.workdir(forSession: id).path
        let session = try await store.createSession(goalID: goal.id,
                                                    title: options["title"] ?? TitleMaker.make(from: prompt),
                                                    agent: agent, workdir: workdir, model: options["model"])
        print("session \(session.id) · \(agent.displayName) · \(workdir)")
        try await manager.start(sessionID: session.id, prompt: prompt)
        sessionID = session.id
    } else {
        guard positional.count == 2 else { fail(usage) }
        sessionID = positional[0]
        try await manager.send(sessionID: sessionID, message: positional[1])
    }
    await manager.wait(for: sessionID)
    if let session = try await store.session(id: sessionID) {
        print("status: \(session.status.rawValue) — \(session.summary)")
    }

default:
    print(usage)
    exit(command == "help" || command == "--help" ? 0 : 1)
}

/// Makes a short title from a prompt until the Bot names sessions itself.
enum TitleMaker {
    static func make(from prompt: String) -> String {
        let line = prompt.split(separator: "\n").first.map(String.init) ?? prompt
        return line.count <= 40 ? line : String(line.prefix(39)) + "…"
    }
}
