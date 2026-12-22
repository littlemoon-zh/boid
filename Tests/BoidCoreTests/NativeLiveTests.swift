import Foundation
import XCTest
@testable import BoidCore

/// Opt in locally. Uses the CLI accounts on this Mac and incurs model usage.
final class NativeLiveTests: XCTestCase {
    func testClaude() async throws { try await check(.claudeCode) }
    func testCodex() async throws { try await check(.codex) }
    func testAntigravity() async throws { try await check(.antigravity) }

    private func check(_ agent: AgentKind) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BOID_LIVE_TESTS"] == "1")
        let root = URL(fileURLWithPath: try temporaryDirectory())
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = BoidPaths(root: root)
        let store = try paths.openStore()
        let manager = SessionManager(store: store, paths: paths)
        let marker = "CEDAR-" + UUID().uuidString.prefix(6)
        var draft = NewSession.defaults(for: nil, prompt: "Reply exactly \(marker) without using tools.")
        draft.setAgent(agent)
        draft.effort = .low
        let session = try await manager.open(draft)
        let watchdog = Task {
            do { try await Task.sleep(for: .seconds(150)) } catch { return }
            try? await manager.stop(sessionID: session.id)
        }
        defer { watchdog.cancel() }
        var original: String?
        var pid: Int32?
        for index in 0..<3 {
            if index == 2 { await manager.disconnectIdle(sessionID: session.id) }
            if index > 0 {
                try await manager.send(sessionID: session.id,
                                       message: "Repeat only the code from my first message. No tools.")
            }
            await manager.wait(for: session.id)
            let state = try await store.session(id: session.id)
            let saved = try XCTUnwrap(state)
            XCTAssertEqual(saved.status, .done, saved.summary)
            XCTAssertEqual(saved.summary, marker)
            let external = try XCTUnwrap(saved.externalID)
            let current = await manager.connectionPID(session.id)
            let process = try XCTUnwrap(current)
            if index == 0 { original = external; pid = process }
            XCTAssertEqual(external, original)
            XCTAssertEqual(pid == process, index != 2)
        }
        await manager.disconnectIdle(sessionID: session.id)
        let events = try await store.events(sessionID: session.id)
        let turns = events.compactMap { row -> TokenUsage? in
            if case .completed(_, false, let usage) = row.event { return usage }
            return nil
        }
        XCTAssertEqual(turns.count, 3)
        if agent == .claudeCode {
            let total = try XCTUnwrap(turns.last?.cumulativeCostUSD)
            XCTAssertEqual(turns.compactMap(\.costUSD).reduce(0, +), total, accuracy: 0.000001)
        }
    }
}
