import Foundation
import XCTest
@testable import BoidCore

/// Explicit opt-in. Bots use the same CLI privileges as the app, in a fresh
/// temporary Boid home with no projects. Never runs on a normal test invocation.
final class BotSteeringLiveTests: XCTestCase {
    func testClaude() async throws { try await check(.claudeCode) }
    func testCodex() async throws { try await check(.codex) }
    func testAntigravity() async throws { try await check(.antigravity) }

    private func check(_ agent: AgentKind) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BOID_LIVE_BOT_TESTS"] == "1")
        let root = URL(fileURLWithPath: try temporaryDirectory())
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = BoidPaths(root: root)
        let store = try paths.openStore()
        let manager = SessionManager(store: store, paths: paths)
        let engine = BotEngine(store: store, manager: manager, paths: paths)
        await engine.start()
        let bot = try await engine.createBot(Bot(name: "Timing test", agent: agent, effort: .low,
                                                 proactivity: .report, alwaysOn: false))
        let suffix = UUID().uuidString.prefix(6)
        let change = "IRIS-\(suffix)"
        let next = "ROSE-\(suffix)"
        try await engine.send(botID: bot.id, text: """
        Timing test. Do this yourself with no delegation. Only use the shell tool for 'sleep 6' once and wait.
        Then reply with exactly LILY unless a later message changes the code. No other tools or commentary.
        """)
        let saved = try await store.bot(id: bot.id)
        let id = try XCTUnwrap(saved?.sessionID)
        do {
            let began = Date()
            while await manager.isRunning(id), Date().timeIntervalSince(began) < 60 {
                if try await store.events(sessionID: id).contains(where: { $0.event.kind == "tool_use" }) { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let started = try await store.events(sessionID: id)
            XCTAssertTrue(started.contains { $0.event.kind == "tool_use" })
            let process = await manager.connectionPID(id)
            try await engine.send(botID: bot.id, text: "Next turn: reply only \(next), no tools.")
            try await engine.steer(botID: bot.id, text: "Replace LILY with \(change) now. Only reply \(change).")
            while Date().timeIntervalSince(began) < 120 {
                let replies = try await store.conversation(botID: bot.id).filter { $0.sender == bot.address }
                if replies.count >= 2 { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            let answers = try await store.conversation(botID: bot.id).filter { $0.sender == bot.address }
            let state = try await store.session(id: id)
            let current = await manager.connectionPID(id)
            print("BOT \(agent) attempts=\(state?.attempts ?? 0) answers=\(answers.map { $0.body.suffix(30) })")
            XCTAssertEqual(answers.count, 2)
            XCTAssertTrue(answers.first?.body.hasSuffix(change) == true)
            XCTAssertTrue(answers.last?.body.hasSuffix(next) == true)
            XCTAssertNotNil(process)
            XCTAssertEqual(current, process)
            XCTAssertEqual(state?.attempts, 2)
            XCTAssertEqual(state?.status, .done)
        } catch {
            await engine.stop()
            try? await manager.stop(sessionID: id)
            await manager.wait(for: id)
            await manager.disconnectIdle(sessionID: id)
            throw error
        }
        await engine.stop()
        if await manager.isRunning(id) { try await manager.stop(sessionID: id) }
        await manager.wait(for: id)
        await manager.disconnectIdle(sessionID: id)
    }
}
