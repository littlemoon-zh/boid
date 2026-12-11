import XCTest
@testable import BoidCore

final class StoreTests: XCTestCase {
    func testGoalsAndSessions() async throws {
        let store = try BoidStore.inMemory()
        let goal = try await store.createGoal(title: "Add 2FA to login")
        let a = try await store.createSession(goalID: goal.id, title: "backend", agent: .claudeCode, workdir: "/tmp/a")
        _ = try await store.createSession(goalID: goal.id, title: "frontend", agent: .codex, workdir: "/tmp/b", model: "gpt-5")

        let sessions = try await store.sessions(goalID: goal.id)
        XCTAssertEqual(sessions.map(\.title), ["backend", "frontend"])
        XCTAssertEqual(sessions[1].agent, .codex)
        XCTAssertEqual(sessions[1].model, "gpt-5")

        try await store.setExternalID(a.id, "ext-1")
        try await store.incrementAttempts(a.id)
        let reloaded = try await store.session(id: a.id)
        XCTAssertEqual(reloaded?.externalID, "ext-1")
        XCTAssertEqual(reloaded?.attempts, 1)
    }

    func testStatusTransitionsAreEnforced() async throws {
        let store = try BoidStore.inMemory()
        let s = try await store.createSession(goalID: nil, title: "x", agent: .claudeCode, workdir: "/tmp")
        do {
            try await store.setStatus(s.id, .done)
            XCTFail("pending → done should be rejected")
        } catch let error as StoreError {
            XCTAssertEqual(error, .invalidTransition(from: .pending, to: .done))
        }
        try await store.setStatus(s.id, .running, summary: "working")
        try await store.setStatus(s.id, .waitingHuman)
        try await store.setStatus(s.id, .running)
        let done = try await store.setStatus(s.id, .done, summary: "finished")
        XCTAssertEqual(done.status, .done)
        XCTAssertEqual(done.summary, "finished")
        // A follow-up message resumes a finished session.
        try await store.setStatus(s.id, .running)
    }

    func testStateMachineTable() {
        XCTAssertTrue(SessionStatus.pending.canTransition(to: .running))
        XCTAssertFalse(SessionStatus.pending.canTransition(to: .failed))
        XCTAssertFalse(SessionStatus.done.canTransition(to: .waitingHuman))
        XCTAssertTrue(SessionStatus.failed.canTransition(to: .running))
        XCTAssertTrue(SessionStatus.running.canTransition(to: .running))
    }

    func testEventsRoundTrip() async throws {
        let store = try BoidStore.inMemory()
        let s = try await store.createSession(goalID: nil, title: "x", agent: .claudeCode, workdir: "/tmp")
        let events: [AgentEvent] = [
            .started(externalID: "abc", model: "m"),
            .toolUse(name: "Bash", detail: "ls"),
            .rateLimited(message: "limit", resetsAt: Date(timeIntervalSince1970: 1_765_450_800)),
            .completed(result: "ok", isError: false, usage: TokenUsage(inputTokens: 1, outputTokens: 2, costUSD: 0.5)),
        ]
        for event in events { try await store.appendEvent(sessionID: s.id, event) }
        let stored = try await store.events(sessionID: s.id)
        XCTAssertEqual(stored.map(\.event), events)
        let tail = try await store.events(sessionID: s.id, after: stored[1].id)
        XCTAssertEqual(tail.count, 2)
    }

    func testMailbox() async throws {
        let store = try BoidStore.inMemory()
        let m1 = try await store.send(from: "worker-1", to: Address.bot, kind: .ask, body: "Which DB?")
        _ = try await store.send(from: "worker-2", to: Address.bot, kind: .done, body: "Finished")
        _ = try await store.send(from: Address.bot, to: Address.human, kind: .chat, body: "Hi")

        let inbox = try await store.inbox(Address.bot)
        XCTAssertEqual(inbox.map(\.kind), [.ask, .done])
        try await store.markRead([m1.id])
        let unread = try await store.inbox(Address.bot)
        XCTAssertEqual(unread.map(\.body), ["Finished"])
        let all = try await store.inbox(Address.bot, unreadOnly: false)
        XCTAssertEqual(all.count, 2)
        XCTAssertNotNil(all.first?.readAt)
    }

    func testAccountPicking() async throws {
        let store = try BoidStore.inMemory()
        let a = try await store.addAccount(agent: .claudeCode, name: "personal", configDir: "/acc/a")
        let b = try await store.addAccount(agent: .claudeCode, name: "work", configDir: "/acc/b")
        _ = try await store.addAccount(agent: .codex, name: "codex", configDir: "/acc/c")

        // Equal priority: the one with fewer active sessions wins.
        let busy = try await store.createSession(goalID: nil, title: "busy", agent: .claudeCode, workdir: "/tmp", accountID: a.id)
        try await store.setStatus(busy.id, .running)
        let picked = try await store.pickAccount(for: .claudeCode)
        XCTAssertEqual(picked?.id, b.id)

        // Cooling accounts are skipped until their cooldown has passed.
        let now = Date()
        try await store.setAccountState(b.id, .cooling, cooldownUntil: now.addingTimeInterval(3600))
        let whileCooling = try await store.pickAccount(for: .claudeCode, now: now)
        XCTAssertEqual(whileCooling?.id, a.id)
        let afterCooling = try await store.pickAccount(for: .claudeCode, now: now.addingTimeInterval(7200))
        XCTAssertEqual(afterCooling?.id, b.id)

        // Paused accounts are never picked.
        try await store.setAccountState(a.id, .paused)
        try await store.setAccountState(b.id, .paused)
        let none = try await store.pickAccount(for: .claudeCode)
        XCTAssertNil(none)
    }

    func testBoardPutsWaitingGoalsFirstAndFinishedLast() async throws {
        let store = try BoidStore.inMemory()
        let finished = try await store.createGoal(title: "finished")
        let waiting = try await store.createGoal(title: "waiting")
        let active = try await store.createGoal(title: "active")

        let f = try await store.createSession(goalID: finished.id, title: "f", agent: .claudeCode, workdir: "/tmp")
        try await store.setStatus(f.id, .running)
        try await store.setStatus(f.id, .done)

        let w1 = try await store.createSession(goalID: waiting.id, title: "w-running", agent: .codex, workdir: "/tmp")
        try await store.setStatus(w1.id, .running)
        let w2 = try await store.createSession(goalID: waiting.id, title: "w-asks", agent: .codex, workdir: "/tmp")
        try await store.setStatus(w2.id, .running)
        try await store.setStatus(w2.id, .waitingHuman)

        let a = try await store.createSession(goalID: active.id, title: "a", agent: .antigravity, workdir: "/tmp")
        try await store.setStatus(a.id, .running)

        _ = try await store.createSession(goalID: nil, title: "loose", agent: .claudeCode, workdir: "/tmp")

        let board = try await store.board()
        XCTAssertEqual(board.groups.first?.goal?.title, "waiting")
        XCTAssertEqual(board.groups.first?.sessions.map(\.title), ["w-asks", "w-running"])
        XCTAssertEqual(board.groups.last?.goal?.title, "finished")
        XCTAssertTrue(board.groups.last?.isFinished ?? false)
        XCTAssertTrue(board.groups.contains { $0.goal == nil && $0.sessions.map(\.title) == ["loose"] })

        try await store.setGoalStatus(finished.id, .archived)
        let afterArchive = try await store.board()
        XCTAssertFalse(afterArchive.groups.contains { $0.goal?.id == finished.id })
    }
}
