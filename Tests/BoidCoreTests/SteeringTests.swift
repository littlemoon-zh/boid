import Foundation
import XCTest
@testable import BoidCore

final class SteeringTests: XCTestCase {
    func testEarlySteerAndLateNativeResultsDrainFIFOOnce() async throws {
        let fake = try FakeCLI()
        let store = try BoidStore.inMemory()
        let manager = await fake.manager(store: store)
        for agent in AgentKind.allCases {
            let session = try await manager.launch(goalID: nil, title: "Test", agent: agent,
                                                   prompt: "[[fake:steer]]", workdir: try temporaryDirectory())
            let id = session.id
            for text in ["first", "remove", "last"] { try await manager.enqueue(sessionID: id, message: text) }
            let pending = try await store.queuedInputs(id)
            XCTAssertEqual(pending.map(\.body), ["first", "remove", "last"])
            try await manager.removeQueued(pending[1])
            try await manager.steer(sessionID: id, message: "change")
            await manager.wait(for: id)
            let messages = try await store.inbox(id, unreadOnly: false)
            let events = try await store.events(sessionID: id)
            let results = events.compactMap { event -> String? in
                if case .completed(let text, false, _) = event.event { return text }
                return nil
            }
            XCTAssertEqual(messages.map(\.body), ["change", "first", "last"])
            XCTAssertEqual(results.count, 3)
            XCTAssertEqual(results.first, "change")
            XCTAssertTrue(results.last?.hasSuffix("last") == true)
            let remaining = try await store.queuedInputs(id)
            XCTAssertTrue(remaining.isEmpty)
            if agent == .claudeCode {
                let row = try XCTUnwrap(events.first { $0.event.kind == "completed" })
                guard case .completed(_, _, let usage) = row.event else { return XCTFail() }
                XCTAssertEqual(usage?.inputTokens, 30)
                XCTAssertEqual(usage?.costUSD ?? 0, 0.03, accuracy: 0.00001)
            }
            await manager.disconnectIdle(sessionID: id)
        }
    }

    func testStopAndFailedRunLeaveRestPausedAcrossReopen() async throws {
        let fake = try FakeCLI()
        let root = try temporaryDirectory()
        let database = root + "/test.sqlite"
        let store = try BoidStore(path: database)
        let manager = await fake.manager(store: store)
        let session = try await manager.launch(goalID: nil, title: "Stop", agent: .claudeCode,
                                               prompt: "[[fake:hang]]", workdir: root)
        let id = session.id
        try await manager.enqueue(sessionID: id, message: "[[fake:error]]")
        try await manager.enqueue(sessionID: id, message: "later")
        try await manager.stop(sessionID: id)
        await manager.wait(for: id)
        let reopened = try BoidStore(path: database)
        let resumed = await fake.manager(store: reopened)
        let pending = try await reopened.queuedInputs(id)
        let cancelled = try await reopened.session(id: id)
        XCTAssertEqual(cancelled?.status, .cancelled)
        XCTAssertEqual(pending.map(\.body), ["[[fake:error]]", "later"])
        do {
            try await resumed.send(sessionID: id, message: "skip")
            XCTFail("Bypassed paused queue")
        } catch SessionManagerError.pausedQueue {}
        try await resumed.resumeQueue(sessionID: id)
        await resumed.wait(for: id)
        let failed = try await reopened.session(id: id)
        let remaining = try await reopened.queuedInputs(id)
        XCTAssertEqual(failed?.status, .failed)
        XCTAssertEqual(remaining.map(\.body), ["later"])
        try await resumed.resumeQueue(sessionID: id)
        await resumed.wait(for: id)
        let final = try await reopened.session(id: id)
        let messages = try await reopened.inbox(id, unreadOnly: false)
        XCTAssertEqual(final?.status, .done)
        XCTAssertEqual(messages.map(\.body), ["[[fake:error]]", "later"])
    }

    func testCodexRejectionAfterTerminalDoesNotRestartOrEchoInput() async throws {
        let fake = try FakeCLI()
        let store = try BoidStore.inMemory()
        let manager = await fake.manager(store: store)
        let session = try await manager.launch(goalID: nil, title: "Race", agent: .codex,
                                               prompt: "[[fake:steer]]", workdir: try temporaryDirectory())
        do {
            try await manager.steer(sessionID: session.id, message: "reject")
            XCTFail("Rejected steer was recorded")
        } catch { XCTAssertEqual(String(describing: error), "Turn ended") }
        await manager.wait(for: session.id)
        do {
            try await manager.steer(sessionID: session.id, message: "too late")
            XCTFail("Started a new turn")
        } catch SessionManagerError.notActive {}
        let messages = try await store.inbox(session.id, unreadOnly: false)
        let saved = try await store.session(id: session.id)
        XCTAssertTrue(messages.isEmpty)
        XCTAssertEqual(saved?.summary, "old")
        XCTAssertEqual(saved?.attempts, 1)
    }
}
