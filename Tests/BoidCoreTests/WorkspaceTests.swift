import XCTest
@testable import BoidCore

final class WorkspaceTests: XCTestCase {
    private func setup() throws -> (BoidPaths, BoidStore, SessionManager, ReplayAdapter) {
        let paths = BoidPaths(root: URL(fileURLWithPath: try temporaryDirectory()))
        let store = try paths.openStore()
        let adapter = ReplayAdapter(fixture: "claude-success.jsonl")
        let manager = SessionManager(store: store, paths: paths, adapters: [.claudeCode: adapter])
        return (paths, store, manager, adapter)
    }

    func testDraftOnlyBecomesAConversationOnFirstSend() async throws {
        let (_, store, manager, _) = try setup()
        let project = try await store.addProject(path: try temporaryDirectory())
        let codex = ReplayAdapter(kind: .codex, fixture: "codex-success.jsonl")
        await manager.setAdapter(codex)
        var draft = NewSession.defaults(for: project)
        draft.prompt = " \n "
        draft.setAgent(.codex)
        draft.permission = .readOnly
        draft.effort = .xhigh
        draft.model = "  custom  "
        XCTAssertNil(draft.preparedForSend())
        let history = try await store.sessions()
        XCTAssertTrue(history.isEmpty)
        XCTAssertTrue(codex.requests.isEmpty)

        draft.prompt = "  Read the project\nList dependencies.  "
        let first = try XCTUnwrap(draft.preparedForSend())
        let session = try await manager.open(first)
        await manager.wait(for: session.id)
        XCTAssertEqual(session.title, "Read the project")
        XCTAssertEqual(session.agent, .codex)
        XCTAssertEqual(session.effort, .xhigh)
        XCTAssertEqual(session.permission, .readOnly)
        XCTAssertEqual(session.model, "custom")
        XCTAssertEqual(codex.requests.count, 1)
        let recorded = try await store.inbox(session.id, unreadOnly: false)
        XCTAssertEqual(recorded.map(\.body), ["Read the project\nList dependencies."])
    }

    func testStandaloneSessionsHaveSeparateFoldersAndOnlyGlobalMemory() async throws {
        let (paths, store, manager, adapter) = try setup()
        let other = try await store.addProject(path: try temporaryDirectory())
        try WorkspaceMemory.save("shared preference", to: paths.globalMemory, replacing: "")
        try WorkspaceMemory.save("private project note", to: paths.projectMemory(other), replacing: "")
        let draft = NewSession.defaults(for: nil, prompt: "Research photography")
        let first = try await manager.open(draft)
        await manager.wait(for: first.id)
        let second = try await manager.open(draft)
        await manager.wait(for: second.id)
        XCTAssertNil(first.projectID)
        XCTAssertNotEqual(first.workdir, second.workdir)
        XCTAssertEqual(first.workdir, paths.workdir(forSession: first.id).path)
        XCTAssertTrue(paths.isRunFolder(second.workdir))
        var review = NewSession.defaults(for: nil, prompt: "Review")
        review.handoffFrom = first.id
        let linked = try await manager.open(review)
        await manager.wait(for: linked.id)
        XCTAssertEqual(linked.workdir, first.workdir)
        for request in adapter.requests {
            XCTAssertFalse(request.prompt.contains(paths.globalNotes.path))
            XCTAssertTrue(request.instructions?.contains(paths.globalNotes.path) == true)
            XCTAssertFalse(request.instructions?.contains(paths.projectNotes(other).path) == true)
            XCTAssertFalse(request.prompt.contains("shared preference"))
            XCTAssertFalse(request.prompt.contains(paths.projectNotes(other).path))
            XCTAssertFalse(request.prompt.contains("private project note"))
        }
    }

    func testStandaloneDoesNotGrantProjectAccessOrRunRevokedWork() async throws {
        let (paths, store, manager, adapter) = try setup()
        let project = try await store.addProject(path: try temporaryDirectory())
        var bot = try await store.addBot(Bot(name: "Research"))
        let projectTask = NewSession.defaults(for: project, prompt: "Go", startedBy: bot.id)
        var disguised = NewSession.defaults(for: nil, prompt: "Go", startedBy: bot.id)
        disguised.workdir = project.path
        for task in [projectTask, disguised] {
            do {
                _ = try await manager.open(task, queue: true)
                XCTFail("Unassigned project folder must be rejected")
            } catch SessionManagerError.botAccessDenied {}
        }
        bot.projectIDs = [project.id]
        try await store.updateBot(bot)
        let queued = try await manager.open(projectTask, queue: true)
        try await store.removeProject(project.id)
        let started = await manager.startQueued()
        let cancelled = try await store.session(id: queued.id)
        XCTAssertEqual(started, 0)
        XCTAssertEqual(cancelled?.status, .cancelled)
        XCTAssertTrue(adapter.requests.isEmpty)
        XCTAssertFalse(paths.isRunFolder(project.path))
    }

    func testStandaloneReportIsLinkedWithoutAWakeup() async throws {
        let (paths, store, manager, adapter) = try setup()
        let engine = BotEngine(store: store, manager: manager, paths: paths)
        await engine.start()
        let bot = try await engine.createBot(Bot(name: "General", proactivity: .report))
        let session = try await manager.open(.defaults(for: nil, prompt: "Report", startedBy: bot.id))
        await manager.wait(for: session.id)
        let linked = try await eventually { try await store.conversation(botID: bot.id).first?.sessionID == session.id }
        XCTAssertTrue(linked)
        XCTAssertEqual(adapter.requests.count, 1)
        await engine.stop()
    }

    func testMemoryIsScopedOnFirstTurnAndResume() async throws {
        let (paths, store, manager, adapter) = try setup()
        let a = try await store.addProject(path: try temporaryDirectory(), name: "web")
        let b = try await store.addProject(path: try temporaryDirectory(), name: "web")
        try WorkspaceMemory.save("reply briefly", to: paths.globalMemory, replacing: "")
        try WorkspaceMemory.save("use pnpm", to: paths.projectMemory(a), replacing: "")
        try WorkspaceMemory.save("use yarn", to: paths.projectMemory(b), replacing: "")
        try WorkspaceMemory.save("bot notes", to: paths.botMemory("bot"), replacing: "")
        let session = try await manager.open(.defaults(for: a, prompt: "Testing"))
        await manager.wait(for: session.id)
        try WorkspaceMemory.save("use npm", to: paths.projectMemory(a), replacing: "use pnpm")
        try await manager.send(sessionID: session.id, message: "Again")
        await manager.wait(for: session.id)
        let prompts = adapter.requests.map { $0.instructions ?? "" }
        XCTAssertTrue(adapter.requests.allSatisfy { !$0.prompt.contains(paths.globalNotes.path) })
        XCTAssertEqual(prompts.count, 2)
        for prompt in prompts {
            XCTAssertTrue(prompt.contains(paths.globalNotes.path))
            XCTAssertTrue(prompt.contains(paths.projectNotes(a).path))
            XCTAssertFalse(prompt.contains(paths.projectNotes(b).path))
            XCTAssertFalse(prompt.contains(paths.botNotes("bot").path))
            XCTAssertFalse(prompt.contains("use pnpm"))
            XCTAssertFalse(prompt.contains("use npm"))
            XCTAssertFalse(prompt.contains("reply briefly"))
            XCTAssertFalse(prompt.contains("use yarn"))
            XCTAssertFalse(prompt.contains("bot notes"))
        }
        let recorded = try await store.inbox(session.id, unreadOnly: false)
        XCTAssertEqual(recorded.map(\.body), ["Testing", "Again"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.path + "/CLAUDE.md"))
    }

    func testMemoryEditorRejectsStaleWrites() throws {
        let (paths, _, _, _) = try setup()
        try WorkspaceMemory.save("newer", to: paths.globalMemory, replacing: "")
        XCTAssertThrowsError(try WorkspaceMemory.save("old", to: paths.globalMemory, replacing: "")) {
            XCTAssertEqual($0 as? WorkspaceMemory.Failure, .changedOnDisk)
        }
        XCTAssertEqual(try WorkspaceMemory.read(paths.globalMemory), "newer")
    }

    func testHandoffGroupsFreshSessionsAcrossAgents() async throws {
        let (_, store, manager, _) = try setup()
        let project = try await store.addProject(path: try temporaryDirectory())
        let source = try await manager.open(.defaults(for: project, prompt: "build"))
        await manager.wait(for: source.id)
        let codex = ReplayAdapter(kind: .codex, fixture: "codex-success.jsonl")
        await manager.setAdapter(codex)
        var draft = NewSession.defaults(for: project, prompt: "review")
        draft.setAgent(.codex)
        draft.handoffFrom = source.id
        draft.permission = .readOnly
        let review = try await manager.open(draft)
        await manager.wait(for: review.id)
        let original = try await store.session(id: source.id)
        XCTAssertNotNil(original?.goalID)
        XCTAssertEqual(review.goalID, original?.goalID)
        XCTAssertEqual(review.workdir, source.workdir)
        XCTAssertNil(codex.requests.first?.resumeID)
        XCTAssertEqual(codex.requests.first?.permission, .readOnly)
    }

    func testNoSilentFallbackToSharedFolder() async throws {
        let (paths, store, manager, adapter) = try setup()
        let project = try await store.addProject(path: try temporaryDirectory(), defaultIsolation: .worktree)
        do {
            try await manager.open(.defaults(for: project, prompt: "edit"), worktreesDir: paths.worktreesDir)
            XCTFail("Expected a non-Git project to refuse isolation")
        } catch is GitWorktree.Failure {}
        XCTAssertTrue(adapter.requests.isEmpty)
        let sessions = try await store.sessions()
        XCTAssertTrue(sessions.isEmpty)
    }

    func testPausedBotPostsLinkWithoutModelCall() async throws {
        let (paths, store, manager, adapter) = try setup()
        let engine = BotEngine(store: store, manager: manager, paths: paths)
        await engine.start()
        let project = try await store.addProject(path: try temporaryDirectory())
        let bot = try await engine.createBot(Bot(name: "A", proactivity: .suggest, alwaysOn: false, projectIDs: [project.id]))
        let session = try await manager.open(.defaults(for: project, prompt: "test", startedBy: bot.id))
        await manager.wait(for: session.id)
        let linked = try await eventually { try await store.conversation(botID: bot.id).first?.sessionID == session.id }
        XCTAssertTrue(linked)
        XCTAssertEqual(adapter.requests.count, 1)
        await engine.stop()
    }

    func testBusyWorkerDoesNotRecordUndeliveredPrompt() async throws {
        let (_, store, manager, _) = try setup()
        await manager.setAdapter(ReplayAdapter(fixture: "claude-success.jsonl", delay: 3))
        let project = try await store.addProject(path: try temporaryDirectory())
        let session = try await manager.open(.defaults(for: project, prompt: "one"))
        do {
            try await manager.send(sessionID: session.id, message: "two")
            XCTFail("Concurrent send must fail")
        } catch SessionManagerError.alreadyRunning {}
        try await manager.stop(sessionID: session.id)
        await manager.wait(for: session.id)
        let messages = try await store.inbox(session.id, unreadOnly: false)
        XCTAssertEqual(messages.map(\.body), ["one"])
    }

    func testWorktreeReviewIncludesLocalChangesOnly() async throws {
        let (paths, store, manager, _) = try setup()
        let folder = try temporaryDirectory()
        func git(_ args: [String]) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            p.arguments = ["git", "-C", folder, "-c", "user.name=Boid", "-c", "user.email=boid@example.com",
                           "-c", "commit.gpgSign=false", "-c", "core.hooksPath=/dev/null"] + args
            p.standardOutput = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0)
        }
        try git(["init", "-q"])
        try "old\n".write(toFile: folder + "/a", atomically: true, encoding: .utf8)
        try git(["add", "a"])
        try git(["commit", "-qm", "fixture"])
        let project = try await store.addProject(path: folder, defaultIsolation: .worktree)
        let session = try await manager.open(.defaults(for: project, prompt: "edit"), worktreesDir: paths.worktreesDir)
        await manager.wait(for: session.id)
        XCTAssertNotEqual(session.workdir, folder)
        try "new\n".write(toFile: session.workdir + "/a", atomically: true, encoding: .utf8)
        try "untracked\n".write(toFile: session.workdir + "/b", atomically: true, encoding: .utf8)
        let review = try GitReview.load(in: session.workdir)
        XCTAssertTrue(review.files.contains("?? b"))
        XCTAssertTrue(review.patch.contains("+new"))
        XCTAssertTrue(try GitReview.load(in: folder).files.isEmpty)
    }

    func testBotUsesItsOwnEffortAndAppliesChangesOnResume() async throws {
        let (paths, store, manager, adapter) = try setup()
        let engine = BotEngine(store: store, manager: manager, paths: paths)
        await engine.start()
        let bot = try await engine.createBot(Bot(name: "Router", effort: .low))
        try await engine.send(botID: bot.id, text: "first")
        let first = try await eventually { try await store.conversation(botID: bot.id).count == 2 }
        XCTAssertTrue(first)
        let persisted = try await store.bot(id: bot.id)
        var saved = try XCTUnwrap(persisted)
        XCTAssertEqual(saved.effort, .low)
        saved.effort = .high
        try await store.updateBot(saved)
        try await engine.send(botID: bot.id, text: "second")
        let second = try await eventually { try await store.conversation(botID: bot.id).count == 4 }
        XCTAssertTrue(second)
        XCTAssertEqual(adapter.requests.map(\.effort), [.low, .high])
        XCTAssertNotNil(adapter.requests.last?.resumeID)
        await engine.stop()
    }

    func testTwoManagersClaimAQueuedTaskOnlyOnce() async throws {
        let (paths, store, first, adapter) = try setup()
        let secondStore = try paths.openStore()
        let second = SessionManager(store: secondStore, paths: paths, adapters: [.claudeCode: adapter])
        let project = try await store.addProject(path: try temporaryDirectory())
        let session = try await first.open(.defaults(for: project, prompt: "only once"), queue: true)
        async let a = first.startQueued()
        async let b = second.startQueued()
        let total = await a + b
        await first.wait(for: session.id)
        await second.wait(for: session.id)
        XCTAssertEqual(total, 1)
        XCTAssertEqual(adapter.requests.count, 1)
    }

    func testBotResultLinksBackToWorker() async throws {
        let (paths, store, manager, _) = try setup()
        let engine = BotEngine(store: store, manager: manager, paths: paths)
        await engine.start()
        let project = try await store.addProject(path: try temporaryDirectory())
        let bot = try await engine.createBot(Bot(name: "Router", projectIDs: [project.id]))
        let worker = try await manager.open(.defaults(for: project, prompt: "hello", startedBy: bot.id))
        let linked = try await eventually { try await store.conversation(botID: bot.id).first?.sessionID == worker.id }
        XCTAssertTrue(linked)
        await engine.stop()
    }
}
