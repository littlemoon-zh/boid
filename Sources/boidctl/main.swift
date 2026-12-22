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
  boidctl runtime status
  boidctl steer|queue <session-id> "<message>"
  boidctl resume-queue|stop <session-id>
  boidctl board
  boidctl events <session-id>
  boidctl parse <claude|codex|antigravity> <file.jsonl>
  boidctl command <claude|codex|antigravity> "<prompt>" [--model M] [--effort E]

  boidctl project add <folder> [--name N] [--agent A] [--model M] [--effort E] [--isolation folder|worktree]
  boidctl projects
  boidctl project config [--project <name|id|path>]  (JSON, defaults to this session's project)
  boidctl project set [--project <name|id|path>] [--agent A] [--model M|default] [--effort E|default]
  boidctl session new [--project <name|id|path>] [--agent A] [--model M] [--effort E] [--isolation folder|worktree] [--title T] [--by BOT] "<prompt>"
  boidctl sessions [--project <name>]
  boidctl bot add <name> [--agent A] [--model M] [--effort E] [--proactivity report|suggest|act] [--projects p1,p2]
  boidctl bots

`session new` only queues the session; the boid app starts it within a few seconds.
Omit --project to work in a new standalone folder. Worktrees require a Git project.
Effort is one of low, medium, high, xhigh, max, ultra.

Runtime data lives in $BOID_HOME (default: ~/Library/Application Support/boid).
Personal memory lives in ~/.boid/memory (Boid Local: ~/.boid/local/memory).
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

case "runtime", "steer", "queue", "resume-queue", "stop":
    guard ProcessInfo.processInfo.environment["BOID_SESSION_ID"] == nil else {
        fail("Use the Boid app or a separate user terminal to control a running session.")
    }
    do {
        let client = try RuntimeClient(root: BoidPaths.default().root)
        switch command {
        case "runtime":
            guard positional == ["status"] else { fail(usage) }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            print(String(decoding: try encoder.encode(await client.snapshot()), as: UTF8.self))
        case "steer", "queue":
            guard positional.count == 2 else { fail(usage) }
            let id = positional[0], text = positional[1]
            try await client.perform(command == "steer" ? .steer(id, text) : .enqueue(id, text))
        default:
            guard positional.count == 1 else { fail(usage) }
            try await client.perform(command == "stop" ? .stop(positional[0]) : .resume(positional[0]))
        }
    } catch { fail("Boid: \(error)") }

case "run", "send":
    do { try await runOrSend() } catch { fail("Boid: \(error)") }
case "project" where positional.first == "config" || positional.first == "set":
    do {
        try await configureProject()
    } catch { fail("Project settings: \(error)") }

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
    var project: Project?
    if let key = options["project"] {
        guard let match = try await store.project(named: key) else {
            fail("no project '\(key)'. See: boidctl projects")
        }
        project = match
    }
    let caller = ProcessInfo.processInfo.environment["BOID_BOT_ID"]
    if let caller, let requested = options["by"], caller != requested {
        fail("a bot may only start sessions under its own ID")
    }
    var owner: Bot?
    if let botKey = caller ?? options["by"] {
        guard let bot = try await store.bot(id: botKey) else { fail("no bot '\(botKey)'") }
        if let project, !bot.projectIDs.contains(project.id) {
            fail("bot \(bot.name) may not open sessions in \(project.name)")
        }
        owner = bot
    }
    var draft = NewSession.defaults(for: project, prompt: positional[1], title: options["title"],
                                    startedBy: owner?.id ?? Address.you)
    if let agent = options["agent"] { draft.setAgent(agentKind(agent)) }
    else if project == nil, let owner { draft.setAgent(owner.agent) }
    if let model = options["model"] { draft.model = model }
    if let effort = options["effort"] { draft.effort = effortValue(effort).clamped(to: draft.agent, model: draft.model) }
    if let isolation = options["isolation"] {
        guard let choice = Isolation(rawValue: isolation) else { fail("expected --isolation folder|worktree") }
        if project == nil && choice == .worktree { fail("--isolation worktree requires --project") }
        if owner != nil && project?.defaultIsolation == .worktree && choice == .folder {
            fail("a bot cannot override this project's worktree isolation")
        }
        draft.isolation = choice
    }
    let manager = SessionManager(store: store, paths: paths)
    let session = try await manager.open(draft, worktreesDir: paths.worktreesDir, queue: true)
    print("queued \(session.id) · \(project?.name ?? "Standalone") · \(session.agent.displayName)"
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

/// The CLI and the desktop edit the same project defaults. Never grant a
/// worker another project's settings just because it reports to a bot.
func configureProject() async throws {
    let write = positional.first == "set"
    let allowed = write ? ["project", "agent", "model", "effort"] : ["project"]
    guard positional.count == 1, arguments.count == 3 + options.count * 2,
          options.allSatisfy({ allowed.contains($0.key) && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              && !$0.value.hasPrefix("--") }),
          !write || options.keys.contains(where: { $0 != "project" }) else { fail(usage) }

    let env = ProcessInfo.processInfo.environment
    let store = try BoidPaths.default().openStore()
    var currentID: String?
    var owner: String?
    if let id = env["BOID_SESSION_ID"], !id.isEmpty {
        guard let session = try await store.session(id: id) else { fail("Unknown session.") }
        if write && session.permission == .readOnly { fail("This session is read-only.") }
        if session.kind == .bot {
            owner = session.startedBy
        } else {
            guard let id = session.projectID else { fail("This session has no project.") }
            currentID = id
        }
    } else if let draftID = env["BOID_DRAFT_PROJECT"] {
        guard !draftID.isEmpty else { fail("This terminal has no project.") }
        if write && env["BOID_DRAFT_PERMISSION"] == PermissionLevel.readOnly.rawValue { fail("This terminal is read-only.") }
        currentID = draftID
    } else { owner = env["BOID_BOT_ID"] }

    guard let key = options["project"] ?? currentID else { fail("Specify --project <name|id|path>.") }
    let projects = try await store.projects()
    let matches = projects.filter { $0.id == key || $0.name == key || $0.path == key }
    guard matches.count == 1, let original = matches.first else {
        fail("Project missing or ambiguous. Use the full project path or ID.")
    }
    if let currentID, original.id != currentID { fail("Choose the current session's project.") }
    if let owner {
        guard let bot = try await store.bot(id: owner), bot.projectIDs.contains(original.id) else {
            fail("This project is not assigned to the bot.")
        }
    }

    var project = original
    if write {
        var defaults = NewSession.defaults(for: original)
        if let name = options["agent"] { defaults.setAgent(agentKind(name)) }
        if let name = options["model"] { defaults.model = name == "default" ? nil : name }
        if let name = options["effort"] { defaults.effort = name == "default" ? nil : effortValue(name) }
        project.defaultAgent = defaults.agent
        project.defaultModel = defaults.model
        project.defaultEffort = defaults.effort?.clamped(to: defaults.agent, model: defaults.model)
        project.defaultPermission = defaults.permission
        guard try await store.updateProject(project, replacing: original) else {
            fail("The project changed. Read its settings again.")
        }
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    print(String(decoding: try encoder.encode(project), as: UTF8.self))
}

/// Makes a short title from a prompt until the Bot names sessions itself.
enum TitleMaker {
    static func make(from prompt: String) -> String {
        let line = prompt.split(separator: "\n").first.map(String.init) ?? prompt
        return line.count <= 40 ? line : String(line.prefix(39)) + "…"
    }
}

func runOrSend() async throws {
    let paths = BoidPaths.default()
    let store = try paths.openStore()
    let manager = SessionManager(store: store, paths: paths, boidctl: Bundle.main.executablePath ?? "boidctl") { _, output in
        switch output {
        case .event(let event): print(describe(event))
        case .exited(let status, let stderr):
            print("■ exited \(status)")
            if status != 0, !stderr.isEmpty { print(stderr) }
        }
    }
    guard positional.count == 2 else { fail(usage) }
    let client = try RuntimeClient(root: paths.root)
    // Select a single owner before sending anything. Never fall back to
    // foreground execution if delivery to the service could have happened.
    let attached: Bool
    do { _ = try await client.snapshot(); attached = true }
    catch LocalSocketError.unavailable { attached = false }
    let sessionID: String
    if command == "run" {
        let agent = agentKind(positional[0])
        let prompt = positional[1]
        let goal = try await store.createGoal(title: options["goal"] ?? TitleMaker.make(from: prompt))
        let id = UUID().uuidString
        let workdir = options["cwd"] ?? paths.workdir(forSession: id).path
        let session = try await store.createSession(goalID: goal.id,
                                                    title: options["title"] ?? TitleMaker.make(from: prompt),
                                                    agent: agent, workdir: workdir, model: options["model"])
        print("session \(session.id) · \(agent.displayName) · \(workdir)")
        sessionID = session.id
    } else {
        sessionID = positional[0]
        guard let session = try await store.session(id: sessionID), session.kind == .work,
              session.status.isFinished else { fail("Choose a finished worker session. Use queue or steer during a run.") }
    }
    if attached {
        let lastID = try await store.events(sessionID: sessionID).last?.id ?? 0
        try await client.perform(.send(sessionID, positional[1]))
        var state = try await client.snapshot()
        while state.started[sessionID] != nil {
            state = try await client.snapshot(after: state.revision)
        }
        for row in try await store.events(sessionID: sessionID) where row.id > lastID {
            print(describe(row.event))
        }
    } else {
        try await manager.send(sessionID: sessionID, message: positional[1])
        await manager.wait(for: sessionID)
    }
    if let session = try await store.session(id: sessionID) {
        print("status: \(session.status.rawValue) — \(session.summary)")
    }
}
