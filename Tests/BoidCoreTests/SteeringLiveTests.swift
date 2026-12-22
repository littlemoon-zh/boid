import Foundation
import XCTest
@testable import BoidCore

/// Opt-in integration test using the three installed, signed-in CLIs. Incurs model usage.
final class SteeringLiveTests: XCTestCase {
    func testClaude() async throws { try await exercise(.claudeCode) }
    func testCodex() async throws { try await exercise(.codex) }
    func testAntigravity() async throws { try await exercise(.antigravity) }

    private func exercise(_ agent: AgentKind) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BOID_LIVE_TESTS"] == "1")
        let root = URL(fileURLWithPath: try temporaryDirectory())
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = BoidPaths(root: root)
        let store = try paths.openStore()
        let manager = SessionManager(store: store, paths: paths)
        let suffix = UUID().uuidString.prefix(5)
        let old = "PINE-\(suffix)"
        let codes = ["FIR", "OAK", "ASH"].map { "\($0)-\(suffix)" }
        var draft = NewSession.defaults(for: nil, prompt: """
        Timing test. Use the shell tool to run just 'sleep 6' now and wait for it to finish.
        Then reply with exactly \(old), unless a newer message changes the code. No other tools or commentary.
        """)
        if agent == .antigravity {
            // agy may require interactive approval even for sleep. Use its
            // native file tool in the same edit mode as a normal session.
            let folder = root.appendingPathComponent("fixture")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try old.write(to: folder.appendingPathComponent("marker.txt"), atomically: true, encoding: .utf8)
            draft.workdir = folder.path
            draft.prompt = """
            Use your file reading tool to read marker.txt in the current folder now, without shell commands.
            Reply exactly with the code in that file unless a newer message changes the code. No other text.
            """
        }
        draft.setAgent(agent)
        draft.effort = .low
        let start = Date()
        let session = try await manager.open(draft)
        let id = session.id
        do {
            try await verify(id: id, store: store, manager: manager, draft: draft, start: start, old: old, codes: codes)
        } catch {
            try? await manager.stop(sessionID: id)
            await manager.wait(for: id)
            await manager.disconnectIdle(sessionID: id)
            throw error
        }
    }

    private func verify(id: String, store: BoidStore, manager: SessionManager, draft: NewSession,
                        start: Date, old: String, codes: [String]) async throws {
        let agent = draft.agent
        let watchdog = Task {
            do { try await Task.sleep(for: .seconds(150)) } catch { return }
            try? await manager.stop(sessionID: id)
        }
        defer { watchdog.cancel() }
        var tool = false
        while await manager.isRunning(id), Date().timeIntervalSince(start) < 60 {
            let rows = try await store.events(sessionID: id)
            if rows.contains(where: { $0.event.kind == "tool_use" }) { tool = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard tool else {
            let state = try await store.session(id: id)
            try await manager.stop(sessionID: id)
            await manager.wait(for: id)
            return XCTFail("No tool event on \(agent): \(state?.summary ?? "")")
        }
        let pid = await manager.connectionPID(id)
        let external = try await store.session(id: id)?.externalID
        let followUps = codes.dropFirst().map { "For this new turn, reply exactly \($0). No tools, no other text." }
        for body in followUps { try await manager.enqueue(sessionID: id, message: body) }
        let pending = try await store.queuedInputs(id)
        XCTAssertEqual(pending.map(\.body), followUps)
        let steer = "Change the answer now. Reply exactly \(codes[0]) instead of the original code. No other text."
        var inputs = [draft.prompt]
        let sent = Date()
        if ProcessInfo.processInfo.environment["BOID_LIVE_BURST"] == "1" {
            let extra = "Update: change the expected code to BEECH for now. A newer update overrides it."
            try await manager.steer(sessionID: id, message: extra)
            inputs.append(extra)
        }
        try await manager.steer(sessionID: id, message: steer)
        let accepted = Date()
        await manager.wait(for: id)
        let finalPID = await manager.connectionPID(id)
        let events = try await store.events(sessionID: id)
        let replies = events.compactMap { row -> String? in
            guard case .completed(let result, false, _) = row.event else { return nil }
            return result.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let models = events.compactMap { row -> String? in
            if case .started(_, let model) = row.event { return model }
            return nil
        }
        let state = try await store.session(id: id)
        let mailbox = try await store.inbox(id, unreadOnly: false)
        let remaining = try await store.queuedInputs(id)
        let times = events.filter { $0.event.kind == "completed" }.map { $0.createdAt.timeIntervalSince(start) }
        print("LIVE \(agent) \(models) steer=\(sent.timeIntervalSince(start)) dispatched=\(accepted.timeIntervalSince(start)) results=\(replies) times=\(times) status=\(state?.summary ?? "")")
        XCTAssertNotNil(pid)
        XCTAssertEqual(pid, finalPID)
        XCTAssertNotNil(external)
        XCTAssertEqual(state?.externalID, external)
        XCTAssertEqual(state?.status, .done)
        XCTAssertEqual(replies, codes)
        XCTAssertFalse(events.contains { $0.event == .text(old) })
        XCTAssertEqual(mailbox.map(\.body), inputs + [steer] + followUps)
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertEqual(state?.attempts, 3)
        await manager.disconnectIdle(sessionID: id)
    }
}
