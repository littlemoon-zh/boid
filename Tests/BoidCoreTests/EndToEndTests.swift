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

            let start = try XCTUnwrap(fake.launches().last)
            XCTAssertNil(start.resume)
            XCTAssertTrue(Set(start.args).isDisjoint(with: ["-p", "--print", "exec", "hello there"]))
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
            XCTAssertEqual(start.pid, last.pid)
            XCTAssertEqual(last.prompt, "and again")
            await manager.disconnectIdle(sessionID: first.id)
            try await manager.send(sessionID: first.id, message: "after disconnect")
            await manager.wait(for: first.id)
            let cold = try XCTUnwrap(fake.launches().last)
            XCTAssertNotEqual(cold.pid, start.pid)
            XCTAssertEqual(cold.resume, externalID)
            let saved = try await store.session(id: first.id)
            XCTAssertEqual(saved?.summary, "Fake \(agent.fakeName) answer to: after disconnect")
            let history = try await store.events(sessionID: first.id)
            XCTAssertFalse(history.contains { if case .text("previous turn") = $0.event { return true }; return false })
            if agent == .claudeCode {
                let prices = history.compactMap { row -> Double? in
                    guard case .completed(_, _, let usage) = row.event else { return nil }
                    return usage?.costUSD
                }
                XCTAssertEqual(prices.count, 3)
                for price in prices { XCTAssertEqual(price, 0.0012, accuracy: 0.0000001) }
            }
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

            let account = try await store.addAccount(agent: agent, name: "a-\(agent.fakeName)", configDir: try temporaryDirectory())
            let limited = try await run(agent, "x [[fake:ratelimit]]", manager: manager, store: store)
            XCTAssertEqual(limited.status, .failed, "\(agent)")
            XCTAssertTrue(limited.summary.hasPrefix("Rate limited"), "\(agent): \(limited.summary)")
            let cooled = try await store.account(id: account.id)
            XCTAssertEqual(cooled?.state, .cooling, "\(agent) account cools down")
            try await store.setAccountState(account.id, .available)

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
        XCTAssertEqual(plain.status, .failed, "Text without a protocol response cannot confirm completion.")
        let empty = try await run(.antigravity, "[[fake:empty]]", manager: manager, store: store)
        XCTAssertEqual(empty.status, .failed)
        XCTAssertTrue(empty.summary.contains("disconnected"))
    }

    func testWarmProcessDoesNotBlockTurnCompletion() async throws {
        let fake = try FakeCLI()
        let store = try BoidStore.inMemory()
        let manager = await fake.manager(store: store, ["FAKEAGENT_LINGER": "60"])
        await manager.setExitGrace(0.5)
        let start = Date()
        let session = try await run(.claudeCode, "hi [[fake:linger]]", manager: manager, store: store)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
        XCTAssertEqual(session.status, .done, "a completed turn does not require process exit")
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
        let manager = SessionManager(store: store, paths: paths)
        await manager.setBaseEnvironment(fake.environment(env))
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

    func testSteeringTheBotReachesItsActiveSessionBeforeTheNextDelivery() async throws {
        let s = try await setup()
        let bot = try await s.engine.createBot(Bot(name: "Steering", proactivity: .suggest))
        try await s.engine.send(botID: bot.id, text: "original [[fake:steer]]")
        try await s.engine.send(botID: bot.id, text: "next")
        let prior = await chat(s, bot)
        let pending = await s.engine.queuedMessageIDs(bot.id)
        XCTAssertEqual(pending, Set(prior.filter { $0.body == "next" }.map(\.id)))
        try await s.engine.steer(botID: bot.id, text: "changed")
        let done = await eventually(timeout: 10) { await self.chat(s, bot).count == 5 }
        XCTAssertTrue(done)
        let messages = await chat(s, bot)
        let answers = messages.filter { $0.sender == bot.address }
        let remaining = await s.engine.queuedMessageIDs(bot.id)
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertEqual(messages.filter { $0.body == "changed" && $0.sender == Address.human }.count, 1)
        XCTAssertTrue(answers.first?.body.hasSuffix("changed") == true)
        XCTAssertTrue(answers.last?.body.hasSuffix("next") == true)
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

    func testBotWithoutProjectsDelegatesToClaudeAndGetsTheSessionLink() async throws {
        let s = try await setup()
        let bot = try await s.engine.createBot(Bot(name: "General", proactivity: .suggest))
        let ctl = CommandSpec.quote(FakeCLI.boidctl)
        let command = "\(ctl) session new --agent claude --effort high 'Research color science'"
        await s.manager.setBaseEnvironment(s.fake.environment(["FAKEAGENT_RUN": command]))
        try await s.engine.send(botID: bot.id, text: "Delegate this research [[fake:run]]")
        let queued = try await eventually(timeout: 12) { try await s.store.queuedSessions().count == 1 }
        XCTAssertTrue(queued)
        let sessions = try await s.store.queuedSessions()
        let worker = try XCTUnwrap(sessions.first)
        XCTAssertNil(worker.projectID)
        XCTAssertEqual(worker.agent, .claudeCode)
        XCTAssertEqual(worker.effort, .high)
        XCTAssertEqual(worker.botID, bot.id)
        XCTAssertEqual(worker.workdir, s.paths.workdir(forSession: worker.id).path)
        let brief = try String(contentsOf: s.paths.botWorkdir(bot.id).appendingPathComponent("CLAUDE.md"),
                               encoding: .utf8)
        XCTAssertTrue(brief.contains("session new --by \(bot.id) --agent claude"))
        XCTAssertFalse(brief.contains("you cannot open sessions"))
        let started = await s.manager.startQueued()
        XCTAssertEqual(started, 1)
        let linked = await eventually(timeout: 15) {
            await self.chat(s, bot).contains { $0.sessionID == worker.id && $0.body.contains("[boid event]") }
        }
        XCTAssertTrue(linked)
        let finished = try await s.store.session(id: worker.id)
        XCTAssertEqual(finished?.status, .done)
        XCTAssertTrue(FileManager.default.fileExists(atPath: worker.workdir))
        let projects = try await s.store.projects()
        XCTAssertTrue(projects.isEmpty)
        await s.engine.stop()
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
    func testDemoNeverFallsBackToInstalledAgents() throws {
        let paths = DemoMode.makePaths(environment: [:])
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let tool = FakeCLI.productsDirectory.appendingPathComponent("fakeagent")
        _ = try FakeCLI()
        XCTAssertThrowsError(try DemoMode.environment(paths: paths, fakeagent: "fakeagent", base: [:]))
        let env = try DemoMode.environment(paths: paths, fakeagent: "fakeagent",
                                           base: ["PATH": "\(FakeCLI.productsDirectory.path):/usr/bin:/bin"])
        let bin = paths.root.appendingPathComponent("bin")
        XCTAssertEqual(env["PATH"], bin.path)
        for name in ["claude", "codex", "agy"] {
            let link = bin.appendingPathComponent(name)
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), tool.path)
        }
    }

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
