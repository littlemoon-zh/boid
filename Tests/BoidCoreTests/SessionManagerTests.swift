import XCTest
@testable import BoidCore

final class SessionManagerTests: XCTestCase {
    func testRunUpdatesStatusSummaryAndEvents() async throws {
        let store = try BoidStore.inMemory()
        let adapter = ReplayAdapter(fixture: "claude-success.jsonl")
        let manager = SessionManager(store: store, adapters: [.claudeCode: adapter])
        let goal = try await store.createGoal(title: "demo")

        let session = try await manager.launch(goalID: goal.id, title: "look", agent: .claudeCode,
                                               prompt: "look around", workdir: try temporaryDirectory())
        await manager.wait(for: session.id)

        let maybeFinished = try await store.session(id: session.id)
        let finished = try XCTUnwrap(maybeFinished)
        XCTAssertEqual(finished.status, .done)
        XCTAssertEqual(finished.summary, "The folder is empty.")
        XCTAssertEqual(finished.externalID, "c0ffee00-1111-2222-3333-444455556666")
        XCTAssertEqual(finished.attempts, 1)
        let isRunning = await manager.isRunning(session.id)
        XCTAssertFalse(isRunning)

        let kinds = try await store.events(sessionID: session.id).map(\.event.kind)
        XCTAssertEqual(kinds, ["started", "text", "tool_use", "text", "completed"])
    }

    func testFollowUpResumesTheCLISession() async throws {
        let store = try BoidStore.inMemory()
        let adapter = ReplayAdapter(fixture: "claude-success.jsonl")
        let manager = SessionManager(store: store, adapters: [.claudeCode: adapter])
        let session = try await manager.launch(goalID: nil, title: "t", agent: .claudeCode,
                                               prompt: "first", workdir: try temporaryDirectory())
        await manager.wait(for: session.id)

        try await manager.send(sessionID: session.id, message: "second")
        await manager.wait(for: session.id)

        XCTAssertEqual(adapter.requests.map(\.prompt), ["first", "second"])
        XCTAssertEqual(adapter.requests.map(\.resumeID), [nil, "c0ffee00-1111-2222-3333-444455556666"])
        let inbox = try await store.inbox(session.id, unreadOnly: false)
        XCTAssertEqual(inbox.map(\.body), ["second"])
        let reloaded = try await store.session(id: session.id)
        XCTAssertEqual(reloaded?.status, .done)
        XCTAssertEqual(reloaded?.attempts, 2)
    }

    func testCodexAndAntigravityRunsToo() async throws {
        let store = try BoidStore.inMemory()
        let manager = SessionManager(store: store, adapters: [
            .codex: ReplayAdapter(kind: .codex, fixture: "codex-success.jsonl"),
            .antigravity: ReplayAdapter(kind: .antigravity, fixture: "antigravity-success.jsonl"),
        ])
        let dir = try temporaryDirectory()
        let codex = try await manager.launch(goalID: nil, title: "c", agent: .codex, prompt: "p", workdir: dir)
        let agy = try await manager.launch(goalID: nil, title: "a", agent: .antigravity, prompt: "p", workdir: dir)
        await manager.wait(for: codex.id)
        await manager.wait(for: agy.id)

        let c = try await store.session(id: codex.id)
        XCTAssertEqual(c?.status, .done)
        XCTAssertEqual(c?.summary, "Updated the README.")
        XCTAssertEqual(c?.externalID, "0199a213-81c0-7800-8aa1-bbab2a035a53")
        let a = try await store.session(id: agy.id)
        XCTAssertEqual(a?.status, .done)
        XCTAssertEqual(a?.externalID, "conv-42")
    }

    func testRateLimitFailsSessionAndCoolsAccount() async throws {
        let store = try BoidStore.inMemory()
        let account = try await store.addAccount(agent: .claudeCode, name: "main", configDir: try temporaryDirectory())
        let manager = SessionManager(store: store, adapters: [.claudeCode: ReplayAdapter(fixture: "claude-ratelimit.jsonl")])
        let session = try await manager.launch(goalID: nil, title: "t", agent: .claudeCode,
                                               prompt: "p", workdir: try temporaryDirectory())
        await manager.wait(for: session.id)

        let reloaded = try await store.session(id: session.id)
        XCTAssertEqual(reloaded?.status, .failed)
        XCTAssertEqual(reloaded?.accountID, account.id)
        XCTAssertTrue(reloaded?.summary.hasPrefix("Rate limited") ?? false)
        let cooled = try await store.account(id: account.id)
        XCTAssertEqual(cooled?.state, .cooling)
        XCTAssertEqual(cooled?.cooldownUntil, Date(timeIntervalSince1970: 1_765_450_800))
    }

    func testNonZeroExitWithoutResultFails() async throws {
        let store = try BoidStore.inMemory()
        // Output with no JSON at all, so only the exit code decides.
        let adapter = ReplayAdapter(fixture: "not-json.txt", exitCode: 3, stderr: "boom: crashed")
        let manager = SessionManager(store: store, adapters: [.claudeCode: adapter])
        let session = try await manager.launch(goalID: nil, title: "t", agent: .claudeCode,
                                               prompt: "p", workdir: try temporaryDirectory())
        await manager.wait(for: session.id)
        let reloaded = try await store.session(id: session.id)
        XCTAssertEqual(reloaded?.status, .failed)
        XCTAssertEqual(reloaded?.summary, "Exited with code 3: boom: crashed")
    }

    func testStopCancelsARunningSession() async throws {
        let store = try BoidStore.inMemory()
        let adapter = ReplayAdapter(fixture: "claude-success.jsonl", delay: 5)
        let manager = SessionManager(store: store, adapters: [.claudeCode: adapter])
        let session = try await manager.launch(goalID: nil, title: "t", agent: .claudeCode,
                                               prompt: "p", workdir: try temporaryDirectory())
        let running = await manager.isRunning(session.id)
        XCTAssertTrue(running)
        let start = Date()
        try await manager.stop(sessionID: session.id)
        await manager.wait(for: session.id)
        XCTAssertLessThan(Date().timeIntervalSince(start), 4, "stop should not wait for the CLI to finish")
        let reloaded = try await store.session(id: session.id)
        XCTAssertEqual(reloaded?.status, .cancelled)
    }

    func testLaunchFailureMarksSessionFailed() async throws {
        let store = try BoidStore.inMemory()
        let manager = SessionManager(store: store, adapters: [
            .claudeCode: ClaudeCodeAdapter(binary: "/nonexistent/claude"),
        ])
        do {
            _ = try await manager.launch(goalID: nil, title: "t", agent: .claudeCode,
                                         prompt: "p", workdir: try temporaryDirectory())
            XCTFail("launch should throw")
        } catch {}
        let sessions = try await store.sessions()
        XCTAssertEqual(sessions.first?.status, .failed)
    }
}
