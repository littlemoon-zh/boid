import XCTest
@testable import BoidCore

/// Waits until `condition` holds, checking every 20 ms, for at most `timeout` seconds.
func eventually(timeout: Double = 5, _ condition: () async throws -> Bool) async rethrows -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if try await condition() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return try await condition()
}

final class ProjectsTests: XCTestCase {
    func testAddingAProjectTwiceReturnsTheSameOne() async throws {
        let store = try BoidStore.inMemory()
        let dir = try temporaryDirectory()
        let first = try await store.addProject(path: dir, defaultAgent: .codex, defaultEffort: .high)
        let again = try await store.addProject(path: dir + "/")
        XCTAssertEqual(first.id, again.id)
        let byName = try await store.project(named: first.name)
        XCTAssertEqual(byName?.defaultAgent, .codex)
        XCTAssertEqual(byName?.defaultEffort, .high)
        let all = try await store.projects()
        XCTAssertEqual(all.count, 1)
    }

    func testProjectDefaultsCanBeChanged() async throws {
        let store = try BoidStore.inMemory()
        var project = try await store.addProject(path: try temporaryDirectory())
        project.defaultModel = "opus"
        project.defaultEffort = .max
        project.defaultIsolation = .worktree
        try await store.updateProject(project)
        let reloaded = try await store.project(id: project.id)
        XCTAssertEqual(reloaded?.defaultModel, "opus")
        XCTAssertEqual(reloaded?.defaultEffort, .max)
        XCTAssertEqual(reloaded?.defaultIsolation, .worktree)
    }

    func testSessionKeepsProjectEffortAndStarter() async throws {
        let store = try BoidStore.inMemory()
        let project = try await store.addProject(path: try temporaryDirectory())
        let session = try await store.createSession(goalID: nil, title: "t", agent: .claudeCode, workdir: project.path,
                                                    model: "sonnet", projectID: project.id, effort: .low,
                                                    permission: .readOnly, startedBy: "bot-1", branch: "boid/t-1")
        let reloaded = try await store.session(id: session.id)
        XCTAssertEqual(reloaded?.projectID, project.id)
        XCTAssertEqual(reloaded?.effort, .low)
        XCTAssertEqual(reloaded?.permission, .readOnly)
        XCTAssertEqual(reloaded?.branch, "boid/t-1")
        XCTAssertEqual(reloaded?.botID, "bot-1")
        try await store.setModel(session.id, model: "opus", effort: .xhigh)
        let changed = try await store.session(id: session.id)
        XCTAssertEqual(changed?.model, "opus")
        XCTAssertEqual(changed?.effort, .xhigh)
        let inProject = try await store.sessions(projectID: project.id)
        XCTAssertEqual(inProject.map(\.id), [session.id])
    }

    func testBotChatsAreHiddenFromTheSessionList() async throws {
        let store = try BoidStore.inMemory()
        try await store.createSession(goalID: nil, title: "work", agent: .codex, workdir: "/tmp")
        try await store.createSession(goalID: nil, title: "bot chat", agent: .claudeCode, workdir: "/tmp", kind: .bot)
        let titles = try await store.sessions().map(\.title)
        XCTAssertEqual(titles, ["work"])
    }

    func testDraftFromProjectDefaultsAndAgentSwitch() async throws {
        let project = Project(name: "p", path: "/p", defaultAgent: .claudeCode, defaultModel: "opus",
                              defaultEffort: .max, defaultIsolation: .worktree)
        var draft = NewSession.defaults(for: project, prompt: "Fix the flaky test\nmore detail")
        XCTAssertEqual(draft.title, "Fix the flaky test")
        XCTAssertEqual(draft.model, "opus")
        XCTAssertEqual(draft.effort, .max)
        XCTAssertEqual(draft.isolation, .worktree)
        draft.setAgent(.codex)
        XCTAssertNil(draft.model, "a Claude model name means nothing to Codex")
        XCTAssertEqual(draft.effort, .xhigh)
    }

    func testEffortClamping() {
        XCTAssertEqual(Effort.max.clamped(to: .codex), .xhigh)
        XCTAssertEqual(Effort.low.clamped(to: .codex), .low)
        XCTAssertEqual(Effort.max.clamped(to: .claudeCode), .max)
    }

    func testBranchNames() {
        XCTAssertEqual(GitWorktree.branchName(for: "Fix the flaky AccountPool test!", id: "AB12-cd34"),
                       "boid/fix-the-flaky-accountpool-test-ab12cd")
        XCTAssertEqual(GitWorktree.branchName(for: "修一个 bug", id: "xyz"), "boid/bug-xyz")
        XCTAssertEqual(GitWorktree.branchName(for: "中文", id: "1"), "boid/session-1")
    }

    func testEffortAndPermissionReachEachCLI() {
        let claude = ClaudeCodeAdapter().command(for: LaunchRequest(prompt: "p", workdir: "/w", model: "opus",
                                                                     effort: .xhigh, permission: .readOnly))
        XCTAssertEqual(Array(claude.arguments.suffix(6)), ["--model", "opus", "--effort", "xhigh",
                                                           "--permission-mode", "plan"])
        let codex = CodexAdapter().command(for: LaunchRequest(prompt: "p", workdir: "/w", effort: .max,
                                                               permission: .full))
        XCTAssertEqual(codex.arguments, ["codex", "app-server", "--listen", "stdio://"])
        XCTAssertEqual(codex.transport, .codex(sandbox: "danger-full-access"))
        let agy = AntigravityAdapter().command(for: LaunchRequest(prompt: "p", workdir: "/w", effort: .low,
                                                                   permission: .edit,
                                                                   environment: ["BOID_HOME": "/b"]))
        XCTAssertEqual(agy.arguments, ["agy", "acp"])
        XCTAssertEqual(agy.transport, .antigravity(mode: "accept-edits"))
        XCTAssertEqual(agy.environment, ["BOID_HOME": "/b"])
    }

    func testQueuedSessionsAreStartedByTheApp() async throws {
        let store = try BoidStore.inMemory()
        let adapter = ReplayAdapter(fixture: "claude-success.jsonl")
        let manager = SessionManager(store: store, adapters: [.claudeCode: adapter])
        let project = try await store.addProject(path: try temporaryDirectory(), defaultEffort: .medium)
        let queued = try await manager.open(NewSession.defaults(for: project, prompt: "look around"), queue: true)
        XCTAssertEqual(queued.status, .pending)
        XCTAssertEqual(adapter.requests.count, 0)

        let started = await manager.startQueued()
        XCTAssertEqual(started, 1)
        await manager.wait(for: queued.id)
        XCTAssertEqual(adapter.requests.map(\.prompt), ["look around"])
        XCTAssertEqual(adapter.requests.first?.effort, .medium)
        XCTAssertEqual(adapter.requests.first?.environment["BOID_SESSION_ID"], queued.id)
        let again = await manager.startQueued()
        XCTAssertEqual(again, 0, "a queued prompt runs once")
    }
}

final class BotEngineTests: XCTestCase {
    private func makeEngine(_ fixture: String = "claude-success.jsonl") throws
        -> (BoidStore, SessionManager, BotEngine, ReplayAdapter) {
        let store = try BoidStore.inMemory()
        let adapter = ReplayAdapter(fixture: fixture)
        let manager = SessionManager(store: store, adapters: [.claudeCode: adapter])
        let paths = BoidPaths(root: URL(fileURLWithPath: try temporaryDirectory()))
        try paths.createDirectories()
        let engine = BotEngine(store: store, manager: manager, paths: paths, boidctl: "/opt/boid/boidctl")
        return (store, manager, engine, adapter)
    }

    func testABotAnswersInItsChat() async throws {
        let (store, _, engine, adapter) = try makeEngine()
        await engine.start()
        let bot = try await engine.createBot(Bot(name: "Work", proactivity: .suggest))
        try await engine.send(botID: bot.id, text: "what is in the folder?")

        let answered = await eventually { ((try? await store.conversation(botID: bot.id)) ?? []).count == 2 }
        XCTAssertTrue(answered)
        let chat = try await store.conversation(botID: bot.id)
        XCTAssertEqual(chat.map(\.sender), [Address.human, bot.address])
        XCTAssertTrue(chat[1].body.contains("The folder is empty."))
        XCTAssertEqual(adapter.requests.first?.permission, .full)
        XCTAssertEqual(adapter.requests.first?.environment["BOID_BOT_ID"], bot.id)
        let stored = try await store.bot(id: bot.id)
        let botSession = try await store.session(id: XCTUnwrap(stored?.sessionID))
        XCTAssertEqual(botSession?.kind, .bot)
        let brief = try String(contentsOfFile: XCTUnwrap(botSession?.workdir) + "/CLAUDE.md", encoding: .utf8)
        XCTAssertTrue(brief.contains("/opt/boid/boidctl session new"))
        XCTAssertTrue(brief.contains("--by \(bot.id)"))
    }

    func testAnExistingBotGetsUpdatedInstructionsOnResume() async throws {
        let (store, manager, engine, adapter) = try makeEngine()
        await engine.start()
        let bot = try await engine.createBot(Bot(name: "General"))
        try await engine.send(botID: bot.id, text: "hello")
        let saved = try await store.bot(id: bot.id)
        let id = try XCTUnwrap(saved?.sessionID)
        await manager.wait(for: id)
        let original = try await store.session(id: id)
        let folder = try XCTUnwrap(original?.workdir)
        let old = Instructions.merge(existing: "", block: "Prior instructions requiring a project")
        try old.write(toFile: folder + "/CLAUDE.md", atomically: true, encoding: .utf8)
        try await engine.send(botID: bot.id, text: "delegate research")
        let sent = await eventually { adapter.requests.count == 2 }
        XCTAssertTrue(sent)
        let resumed = try XCTUnwrap(adapter.requests.last)
        XCTAssertNotNil(resumed.resumeID)
        XCTAssertEqual(resumed.resumeID, original?.externalID)
        XCTAssertTrue(resumed.prompt.contains("session new --by \(bot.id) --agent claude"))
        XCTAssertTrue(resumed.prompt.hasSuffix("delegate research"))
        let answered = try await eventually { try await store.conversation(botID: bot.id).count == 4 }
        XCTAssertTrue(answered)
        let userMessages = try await store.conversation(botID: bot.id).filter { $0.sender == Address.human }
        XCTAssertEqual(userMessages.map(\.body), ["hello", "delegate research"])
        await engine.stop()
    }

    func testAReportingBotPostsANoteWhenItsSessionFinishes() async throws {
        let (store, manager, engine, adapter) = try makeEngine()
        await engine.start()
        let project = try await store.addProject(path: try temporaryDirectory())
        let bot = try await engine.createBot(Bot(name: "Work", proactivity: .report, projectIDs: [project.id]))
        let session = try await manager.open(NewSession.defaults(for: project, prompt: "look", startedBy: bot.id))
        await manager.wait(for: session.id)

        let noted = await eventually { ((try? await store.conversation(botID: bot.id)) ?? []).count == 1 }
        XCTAssertTrue(noted)
        let chat = try await store.conversation(botID: bot.id)
        XCTAssertEqual(chat.first?.kind, .done)
        XCTAssertTrue(chat.first?.body.contains("finished") ?? false)
        XCTAssertEqual(adapter.requests.count, 1, "reporting costs no model call")
    }

    func testASuggestingBotIsWokenByTheEvent() async throws {
        let (store, manager, engine, adapter) = try makeEngine()
        await engine.start()
        let project = try await store.addProject(path: try temporaryDirectory())
        let bot = try await engine.createBot(Bot(name: "Work", proactivity: .suggest, projectIDs: [project.id]))
        let session = try await manager.open(NewSession.defaults(for: project, prompt: "look", startedBy: bot.id))
        await manager.wait(for: session.id)

        let answered = await eventually { ((try? await store.conversation(botID: bot.id)) ?? []).count == 1 }
        XCTAssertTrue(answered)
        XCTAssertEqual(adapter.requests.count, 2)
        XCTAssertTrue(adapter.requests[1].prompt.hasPrefix("[boid event]"))
    }
}
