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
  boidctl command <claude|codex|antigravity> "<prompt>" [--model M] [--effort E]

  boidctl project add <folder> [--name N] [--agent A] [--model M] [--effort E] [--isolation folder|worktree]
  boidctl projects
  boidctl session new --project <name|id|path> [--agent A] [--model M] [--effort E] [--isolation folder|worktree] [--title T] [--by BOT] "<prompt>"
  boidctl sessions [--project <name>]
  boidctl bot add <name> [--agent A] [--model M] [--effort E] [--proactivity report|suggest|act] [--projects p1,p2]
  boidctl bots

`session new` only queues the session; the boid app starts it within a few seconds.
Effort is one of low, medium, high, xhigh, max.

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

func effortValue(_ name: String) -> Effort {
    guard let effort = Effort(rawValue: name.lowercased()) else {
        fail("unknown effort '\(name)'. Use low, medium, high, xhigh, max or ultra.")
    }
    return effort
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
                                                  model: options["model"], effort: options["effort"].map(effortValue)))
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
    let manager = SessionManager(store: store, paths: paths) { _, output in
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

case "project":
    guard positional.first == "add", positional.count == 2 else { fail(usage) }
    let store = try BoidPaths.default().openStore()
    let path = URL(fileURLWithPath: positional[1]).standardizedFileURL.path
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
        fail("not a folder: \(path)")
    }
    let project = try await store.addProject(
        path: path, name: options["name"], defaultAgent: options["agent"].map(agentKind) ?? .claudeCode,
        defaultModel: options["model"], defaultEffort: options["effort"].map(effortValue),
        defaultIsolation: options["isolation"].map { Isolation(rawValue: $0) ?? .folder } ?? .folder)
    print("project \(project.name) · \(project.path) · \(project.id)")

case "projects":
    let store = try BoidPaths.default().openStore()
    let projects = try await store.projects()
    if projects.isEmpty { print("(no projects yet: boidctl project add <folder>)") }
    for project in projects {
        let effort = project.defaultEffort.map { " · \($0.rawValue)" } ?? ""
        let model = project.defaultModel.map { " \($0)" } ?? ""
        print("\(project.name)  \(project.path)  [\(project.defaultAgent.rawValue)\(model)\(effort) · \(project.defaultIsolation.rawValue)]")
    }

case "session":
    guard positional.first == "new", positional.count == 2 else { fail(usage) }
    let paths = BoidPaths.default()
    let store = try paths.openStore()
    guard let key = options["project"] else { fail("--project is required") }
    guard let project = try await store.project(named: key) else {
        fail("no project '\(key)'. See: boidctl projects")
    }
    var startedBy = Address.you
    if let botKey = options["by"] ?? ProcessInfo.processInfo.environment["BOID_BOT_ID"] {
        guard let bot = try await store.bot(id: botKey) else { fail("no bot '\(botKey)'") }
        guard bot.projectIDs.contains(project.id) else {
            fail("bot \(bot.name) may not open sessions in \(project.name)")
        }
        startedBy = bot.id
    }
    var draft = NewSession.defaults(for: project, prompt: positional[1], title: options["title"], startedBy: startedBy)
    if let agent = options["agent"] { draft.setAgent(agentKind(agent)) }
    if let model = options["model"] { draft.model = model }
    if let effort = options["effort"] { draft.effort = effortValue(effort).clamped(to: draft.agent, model: draft.model) }
    if let isolation = options["isolation"] {
        guard let choice = Isolation(rawValue: isolation) else { fail("expected --isolation folder|worktree") }
        if startedBy != Address.you && project.defaultIsolation == .worktree && choice == .folder {
            fail("a bot cannot override this project's worktree isolation")
        }
        draft.isolation = choice
    }
    let manager = SessionManager(store: store, paths: paths)
    let session = try await manager.open(draft, worktreesDir: paths.worktreesDir, queue: true)
    print("queued \(session.id) · \(project.name) · \(session.agent.displayName)"
        + (session.model.map { " \($0)" } ?? "") + (session.effort.map { " · \($0.rawValue)" } ?? ""))

case "sessions":
    let store = try BoidPaths.default().openStore()
    var sessions = try await store.sessions()
    if let key = options["project"] {
        guard let project = try await store.project(named: key) else { fail("no project '\(key)'") }
        sessions = sessions.filter { $0.projectID == project.id }
    }
    for session in sessions.suffix(40) {
        let effort = session.effort.map { " · \($0.rawValue)" } ?? ""
        print("[\(session.status.rawValue)] \(session.title)  (\(session.agent.displayName)\(effort), by \(session.startedBy))  \(session.id)")
        if !session.summary.isEmpty { print("    \(session.summary)") }
    }

case "bot":
    guard positional.first == "add", positional.count == 2 else { fail(usage) }
    let store = try BoidPaths.default().openStore()
    var projectIDs: [String] = []
    for key in (options["projects"] ?? "").split(separator: ",").map(String.init) where !key.isEmpty {
        guard let project = try await store.project(named: key) else { fail("no project '\(key)'") }
        projectIDs.append(project.id)
    }
    let bot = try await store.addBot(Bot(
        name: positional[1], agent: options["agent"].map(agentKind) ?? .claudeCode, model: options["model"],
        effort: options["effort"].map(effortValue), proactivity: options["proactivity"].map { Proactivity(rawValue: $0) ?? .suggest } ?? .suggest,
        projectIDs: projectIDs))
    print("bot \(bot.name) · \(bot.id)")

case "bots":
    let store = try BoidPaths.default().openStore()
    for bot in try await store.bots() {
        print("\(bot.name)  \(bot.agent.displayName) · \(bot.proactivity.rawValue) · \(bot.projectIDs.count) projects  \(bot.id)")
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
