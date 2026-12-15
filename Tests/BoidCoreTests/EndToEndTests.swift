import XCTest
@testable import BoidCore

/// boid's real adapters, session manager and bot engine, driving `fakeagent`
/// pretending to be each CLI. No model calls, no quota; runs in CI on Linux and macOS.
final class EndToEndSessionTests: XCTestCase {
    private func run(_ agent: AgentKind, _ prompt: String, manager: SessionManager, store: BoidStore) async throws -> Session {
        let session = try await manager.launch(goalID: nil, title: "t", agent: agent, prompt: prompt,
                                               workdir: try temporaryDirectory())
        await manager.wait(for: session.id)
        let stored = try await store.session(id: session.id)
        return try XCTUnwrap(stored)
    }

    func testEachCLIAnswersAndAFollowUpResumesIt() async throws {
        let fake = try FakeCLI()
        let store = try BoidStore.inMemory()
        let manager = await fake.manager(store: store)
        for agent in AgentKind.allCases {
            let first = try await run(agent, "hello there", manager: manager, store: store)
            XCTAssertEqual(first.status, .done, "\(agent)")
            XCTAssertEqual(first.summary, "Fake \(agent.fakeName) answer to: hello there", "\(agent)")
            let externalID = try XCTUnwrap(first.externalID, "\(agent) session id")

            try await manager.send(sessionID: first.id, message: "and again")
            await manager.wait(for: first.id)
            let second = try await store.session(id: first.id)
            XCTAssertEqual(second?.status, .done)
            XCTAssertEqual(second?.summary, "Fake \(agent.fakeName) answer to: and again")
            XCTAssertEqual(second?.externalID, externalID, "\(agent) keeps its CLI session")
            let last = try XCTUnwrap(try fake.launches().last)
            XCTAssertEqual(last.kind, agent.fakeName)
            XCTAssertEqual(last.resume, externalID, "\(agent) follow-up resumes")
            XCTAssertEqual(last.env["BOID_SESSION_ID"], first.id)
        }
    }

    func testFailuresAndUsageLimits() async throws {
        let fake = try FakeCLI()
        let store = try BoidStore.inMemory()
        let manager = await fake.manager(store: store)
        for agent in AgentKind.allCases {
            let failed = try await run(agent, "x [[fake:error]]", manager: manager, store: store)
            XCTAssertEqual(failed.status, .failed, "\(agent)")
            XCTAssertTrue(failed.summary.contains("Fake failure"), "\(agent): \(failed.summary)")

            let account = try await store.addAccount(agent: agent, name: "a-\(agent.fakeName)", configDir: "/tmp/acc")
            let limited = try await run(agent, "x [[fake:ratelimit]]", manager: manager, store: store)
            XCTAssertEqual(limited.status, .failed, "\(agent)")
            XCTAssertTrue(limited.summary.hasPrefix("Rate limited"), "\(agent): \(limited.summary)")
            let cooled = try await store.account(id: account.id)
            XCTAssertEqual(cooled?.state, .cooling, "\(agent) account cools down")

            let crashed = try await run(agent, "x [[fake:crash]]", manager: manager, store: store)
            XCTAssertEqual(crashed.status, .failed, "\(agent)")
            XCTAssertTrue(crashed.summary.contains("fake crash"), "\(agent): \(crashed.summary)")
        }
    }

    func testAntigravityOutputShapes() async throws {
        let fake = try FakeCLI()
        let store = try BoidStore.inMemory()
        let manager = await fake.manager(store: store)

        let nested = try await run(.antigravity, "nested please [[fake:nested]]", manager: manager, store: store)
        XCTAssertEqual(nested.status, .done)
        XCTAssertEqual(nested.summary, "Fake agy answer to: nested please")
        XCTAssertNotNil(nested.externalID)

        let plain = try await run(.antigravity, "plain please [[fake:plaintext]]", manager: manager, store: store)
        XCTAssertEqual(plain.status, .done)
        let texts = try await store.events(sessionID: plain.id).compactMap { stored -> String? in
            if case .text(let text) = stored.event { return text } else { return nil }
        }
        XCTAssertTrue(texts.joined().contains("Fake agy answer to: plain please"))

        let empty = try await run(.antigravity, "[[fake:empty]]", manager: manager, store: store)
        XCTAssertEqual(empty.status, .failed)
        XCTAssertTrue(empty.summary.contains("printed nothing"))
    }

    func testACLIThatLingersAfterItsResultIsStopped() async throws {
        let fake = try FakeCLI()
        let store = try BoidStore.inMemory()
        let manager = await fake.manager(store: store, ["FAKEAGENT_LINGER": "60"])
        await manager.setExitGrace(0.5)
        let start = Date()
        let session = try await run(.claudeCode, "hi [[fake:linger]]", manager: manager, store: store)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        XCTAssertEqual(session.status, .done, "the answer counts, even though the process was stopped")
        let running = await manager.isRunning(session.id)
        XCTAssertFalse(running)
    }

    func testAChildHoldingStdoutOpenDoesNotKeepTheRunAlive() async throws {
        let fake = try FakeCLI()
        let store = try BoidStore.inMemory()
        let manager = await fake.manager(store: store, ["FAKEAGENT_LINGER": "60"])
        let start = Date()
        let session = try await run(.claudeCode, "hi [[fake:orphan]]", manager: manager, store: store)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        XCTAssertEqual(session.status, .done)
        XCTAssertEqual(session.summary, "Fake claude answer to: hi")
    }

    func testObserversHearWhenTheProcessIsGone() async throws {
        let fake = try FakeCLI()
        let store = try BoidStore.inMemory()
        let manager = await fake.manager(store: store)
        let changes = await manager.subscribe()
        let session = try await manager.launch(goalID: nil, title: "t", agent: .claudeCode, prompt: "hi",
                                               workdir: try temporaryDirectory())
        // Some notification must arrive at a moment when isRunning is already false;
        // otherwise a UI that refreshes on notifications shows the run forever.
        let heard = Task {
            for await id in changes where id == session.id {
                if await !manager.isRunning(session.id) { return true }
            }
            return false
        }
        let timeout = Task { try await Task.sleep(nanoseconds: 10_000_000_000); heard.cancel() }
        let result = await heard.value
        timeout.cancel()
        XCTAssertTrue(result)
    }

    func testRunStartResetsOnFollowUpAndClearsAfterStop() async throws {
        let fake = try FakeCLI()
        let store = try BoidStore.inMemory()
        let manager = await fake.manager(store: store)
        let session = try await manager.launch(goalID: nil, title: "Timer", agent: .codex,
                                               prompt: "[[fake:hang]]", workdir: try temporaryDirectory())
        let id = session.id
        let first = await manager.runStartedAt(id)
        try await store.setSummary(id, "Running a tool")
        let during = await manager.runStartedAt(id)
        XCTAssertEqual(first, during)
        try await manager.stop(sessionID: id)
        await manager.wait(for: id)
        let stopped = await manager.runStartedAt(id)
        XCTAssertNil(stopped)

        try await manager.send(sessionID: id, message: "[[fake:hang]]")
        let next = await manager.runStartedAt(id)
        try await manager.stop(sessionID: id)
        await manager.wait(for: id)
        XCTAssertGreaterThan(try XCTUnwrap(next), try XCTUnwrap(first))
    }

    func testStopEndsAHungRun() async throws {
        let fake = try FakeCLI()
        let store = try BoidStore.inMemory()
        let manager = await fake.manager(store: store)
        let session = try await manager.launch(goalID: nil, title: "t", agent: .codex, prompt: "[[fake:hang]]",
                                               workdir: try temporaryDirectory())
        let started = await eventually { (try? await store.events(sessionID: session.id).isEmpty == false) ?? false }
        XCTAssertTrue(started)
        try await manager.stop(sessionID: session.id)
        await manager.wait(for: session.id)
        let stopped = try await store.session(id: session.id)
        XCTAssertEqual(stopped?.status, .cancelled)
    }
}

final class EndToEndBotTests: XCTestCase {
    private struct Setup {
        let fake: FakeCLI
        let paths: BoidPaths
        let store: BoidStore
        let manager: SessionManager
        let engine: BotEngine
    }

    private func setup(_ extra: [String: String] = [:], exitGrace: TimeInterval = 10) async throws -> Setup {
        let fake = try FakeCLI()
        let paths = BoidPaths(root: URL(fileURLWithPath: try temporaryDirectory()))
        let store = try paths.openStore()
        var env = extra
        env["BOID_HOME"] = paths.root.path
        let manager = await fake.manager(store: store, env)
        await manager.setExitGrace(exitGrace)
        let engine = BotEngine(store: store, manager: manager, paths: paths, boidctl: FakeCLI.boidctl)
        await engine.start()
        return Setup(fake: fake, paths: paths, store: store, manager: manager, engine: engine)
    }

    private func chat(_ s: Setup, _ bot: Bot) async -> [MailMessage] {
        (try? await s.store.conversation(botID: bot.id)) ?? []
    }

    /// The bug in the screenshot: the bot answered, but "Thinking…" stayed,
    /// because "busy" meant "process alive" and nobody re-checked after it exited.
    func testABotIsNotThinkingOnceItHasAnswered() async throws {
        let s = try await setup(["FAKEAGENT_LINGER": "30"], exitGrace: 30)
        let bot = try await s.engine.createBot(Bot(name: "Test", proactivity: .suggest))
        try await s.engine.send(botID: bot.id, text: "who are you [[fake:linger]]")
        let busyAfterSend = await s.engine.isBusy(bot.id)
        XCTAssertTrue(busyAfterSend)

        let answered = await eventually(timeout: 10) { await self.chat(s, bot).count == 2 }
        XCTAssertTrue(answered)
        let reply = await chat(s, bot).last?.body
        XCTAssertTrue(reply?.hasSuffix("Fake claude answer to: who are you") ?? false, "\(String(describing: reply))")
        let busy = await s.engine.isBusy(bot.id)
        XCTAssertFalse(busy, "the CLI is still alive, but the bot has answered")
    }

    func testEveryBotCLIFinishesWithoutThinking() async throws {
        let s = try await setup()
        for agent in AgentKind.allCases {
            let bot = try await s.engine.createBot(Bot(name: "B-\(agent.fakeName)", agent: agent, proactivity: .suggest))
            try await s.engine.send(botID: bot.id, text: "hi")
            let answered = await eventually(timeout: 10) { await self.chat(s, bot).count == 2 }
            XCTAssertTrue(answered, "\(agent)")
            let reply = await chat(s, bot).last?.body
            XCTAssertTrue(reply?.hasSuffix("Fake \(agent.fakeName) answer to: hi") ?? false, "\(agent): \(String(describing: reply))")
            let idle = await eventually { await !s.engine.isBusy(bot.id) }
            XCTAssertTrue(idle, "\(agent)")
        }
    }

    func testAFailingBotSaysSoAndStopsThinking() async throws {
        let s = try await setup()
        let bot = try await s.engine.createBot(Bot(name: "Test", proactivity: .suggest))
        try await s.engine.send(botID: bot.id, text: "go [[fake:ratelimit]]")
        let answered = await eventually(timeout: 10) { await self.chat(s, bot).count == 2 }
        XCTAssertTrue(answered)
        let reply = await chat(s, bot).last
        XCTAssertEqual(reply?.kind, .escalate)
        XCTAssertTrue(reply?.body.contains("usage limit") ?? false)
        let busy = await s.engine.isBusy(bot.id)
        XCTAssertFalse(busy)
    }

    func testMessagesSentWhileTheBotIsBusyAreAnsweredInOrder() async throws {
        let s = try await setup()
        let bot = try await s.engine.createBot(Bot(name: "Test", proactivity: .suggest))
        try await s.engine.send(botID: bot.id, text: "one [[fake:slow]]")
        try await s.engine.send(botID: bot.id, text: "two")
        try await s.engine.send(botID: bot.id, text: "three")
        let done = await eventually(timeout: 20) { await self.chat(s, bot).count == 6 }
        XCTAssertTrue(done)
        let answers = await chat(s, bot).filter { $0.sender == bot.address }
            .map { $0.body.components(separatedBy: "\n\n").last ?? "" }
        XCTAssertEqual(answers, ["Fake claude answer to: one", "Fake claude answer to: two", "Fake claude answer to: three"])
        let busy = await s.engine.isBusy(bot.id)
        XCTAssertFalse(busy)
        // Every follow-up resumed the same conversation.
        let resumes = try s.fake.launches().map(\.resume)
        XCTAssertNil(resumes[0])
        XCTAssertEqual(Set(resumes.dropFirst()).count, 1)
    }

    func testAMessageSentWhileTheCLIIsStillExitingIsDelivered() async throws {
        let s = try await setup(["FAKEAGENT_LINGER": "30"], exitGrace: 1)
        let bot = try await s.engine.createBot(Bot(name: "Test", proactivity: .suggest))
        try await s.engine.send(botID: bot.id, text: "one [[fake:linger]]")
        let first = await eventually(timeout: 10) { await self.chat(s, bot).count == 2 }
        XCTAssertTrue(first)
        try await s.engine.send(botID: bot.id, text: "two")
        let second = await eventually(timeout: 15) { await self.chat(s, bot).count == 4 }
        XCTAssertTrue(second)
        let reply = await chat(s, bot).last?.body
        XCTAssertTrue(reply?.hasSuffix("Fake claude answer to: two") ?? false, "\(String(describing: reply))")
    }

    /// The whole loop: the bot runs `boidctl session new`, the app starts the
    /// queued session, it finishes, and the bot is woken with the event.
    func testABotOpensASessionAndHearsWhenItFinishes() async throws {
        let projectDir = try temporaryDirectory()
        let s = try await setup()
        let project = try await s.store.addProject(path: projectDir, name: "demo")
        let bot = try await s.engine.createBot(Bot(name: "Work", proactivity: .suggest, projectIDs: [project.id]))
        let open = "\(CommandSpec.quote(FakeCLI.boidctl)) session new --project demo --title 'Build it' 'build the thing'"
        await s.manager.setBaseEnvironment(s.fake.environment(["BOID_HOME": s.paths.root.path, "FAKEAGENT_RUN": open]))

        try await s.engine.send(botID: bot.id, text: "please build it [[fake:run]]")
        let queued = await eventually(timeout: 15) {
            _ = await s.manager.startQueued()  // the app polls for this
            return ((try? await s.store.sessions()) ?? []).contains { $0.title == "Build it" }
        }
        XCTAssertTrue(queued, "bot's boidctl call created a session")
        let all = try await s.store.sessions()
        let session = try XCTUnwrap(all.first { $0.title == "Build it" })
        XCTAssertEqual(session.botID, bot.id)
        XCTAssertEqual(session.projectID, project.id)

        let woken = await eventually(timeout: 20) {
            _ = await s.manager.startQueued()
            return await self.chat(s, bot).contains { $0.body.contains("[boid event]") }
        }
        let bodies = await chat(s, bot).map(\.body)
        XCTAssertTrue(woken, "bot hears that its session finished: \(bodies)")
        let finished = try await s.store.session(id: session.id)
        XCTAssertEqual(finished?.status, .done)
        XCTAssertEqual(finished?.summary, "Fake claude answer to: build the thing")
        let idle = await eventually { await !s.engine.isBusy(bot.id) }
        XCTAssertTrue(idle)
    }
}

final class DemoModeTests: XCTestCase {
    func testDemoModeFillsItselfAndTheBotAnswers() async throws {
        _ = try FakeCLI()  // skips if fakeagent is missing
        let paths = DemoMode.makePaths()
        let store = try paths.openStore()
        let manager = SessionManager(store: store)
        let fakeagent = FakeCLI.productsDirectory.appendingPathComponent("fakeagent").path
        var env = try DemoMode.environment(paths: paths, fakeagent: fakeagent)
        env["FAKEAGENT_DELAY"] = "0"
        await manager.setBaseEnvironment(env)
        let engine = BotEngine(store: store, manager: manager, paths: paths, boidctl: FakeCLI.boidctl)
        await engine.start()
        XCTAssertTrue(DemoMode.isRequested(arguments: ["boid", "--demo"], environment: [:]))
        XCTAssertFalse(DemoMode.isRequested(arguments: ["boid"], environment: [:]))

        let seeded = try await DemoMode.seed(store: store, manager: manager, engine: engine, paths: paths)
        let answered = await eventually(timeout: 15) {
            ((try? await store.conversation(botID: seeded.bot.id)) ?? []).count >= 2
        }
        XCTAssertTrue(answered)
        let idle = await eventually { await !engine.isBusy(seeded.bot.id) }
        XCTAssertTrue(idle)
        let settled = await eventually(timeout: 15) {
            let all = ((try? await store.sessions()) ?? []).filter { $0.projectID == seeded.project.id }
            return all.filter { $0.status.isFinished }.count == 4
        }
        XCTAssertTrue(settled)
        let sessions = try await store.sessions()
        let statuses = Dictionary(uniqueKeysWithValues: sessions.map { ($0.title, $0.status) })
        XCTAssertEqual(statuses["Fix the login bug"], .done)
        XCTAssertEqual(statuses["Write release notes"], .done)
        let notes = try XCTUnwrap(sessions.first { $0.title == "Write release notes" })
        let linked = try await eventually(timeout: 15) {
            try await store.conversation(botID: seeded.bot.id).contains { $0.sessionID == notes.id }
        }
        XCTAssertTrue(linked, "the demo coordinator must receive a report linked to the worker")
        XCTAssertEqual(statuses["Try Antigravity"], .done)
        XCTAssertEqual(statuses["Hits a usage limit"], .failed)
        XCTAssertEqual(statuses["Long running task"], .running)
        for id in await manager.runningSessionIDs { try await manager.stop(sessionID: id) }
    }
}
