import Foundation
import XCTest
@testable import BoidCore

/// Opt in. The expected answer exists only in the temporary skill file.
final class SlashLiveTests: XCTestCase {
    func testClaudeCommand() async throws { try await exercise(.claudeCode) }
    func testCodexSkill() async throws { try await exercise(.codex) }
    func testAntigravityCommand() async throws { try await exercise(.antigravity) }

    func testClaudeBot() async throws { try await exercise(.claudeCode, asBot: true) }
    func testCodexBot() async throws { try await exercise(.codex, asBot: true) }
    func testAntigravityBot() async throws { try await exercise(.antigravity, asBot: true) }

    func testCodexPlanThenOrdinaryTurnAndInlineReview() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BOID_LIVE_SLASH_TESTS"] == "1")
        let root = URL(fileURLWithPath: try temporaryDirectory())
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = BoidPaths(root: root)
        let store = try paths.openStore()
        let manager = SessionManager(store: store, paths: paths)
        var draft = NewSession.defaults(for: nil, prompt: "/plan Give one short step for testing a sum function. No tools or questions.")
        draft.setAgent(.codex)
        draft.effort = .low
        let id = try await manager.open(draft).id
        let watchdog = Task {
            do { try await Task.sleep(for: .seconds(180)) } catch { return }
            try? await manager.stop(sessionID: id)
        }
        defer { watchdog.cancel() }
        try await manager.enqueue(sessionID: id, message: "Reply exactly ORIOLE. No tools.")
        try await manager.enqueue(sessionID: id, message: "/review Review only this snippet: def add(x, y): return x - y. No tools.")
        await manager.wait(for: id)
        let state = try await store.session(id: id)
        let results = try await store.events(sessionID: id).compactMap { row -> String? in
            if case .completed(let result, false, _) = row.event { return result }
            return nil
        }
        print("CODEX plan, default, review", results.map { String($0.prefix(72)) }, state?.status as Any)
        XCTAssertEqual(state?.status, .done, state?.summary ?? "")
        XCTAssertEqual(results.count, 3)
        XCTAssertEqual(results.dropFirst().first, "ORIOLE")
        XCTAssertFalse(results.last?.isEmpty ?? true)
        await manager.disconnectIdle(sessionID: id)
    }

    private func exercise(_ agent: AgentKind, asBot: Bool = false) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BOID_LIVE_SLASH_TESTS"] == "1")
        let root = URL(fileURLWithPath: try temporaryDirectory())
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = BoidPaths(root: root)
        let store = try paths.openStore()
        let manager = SessionManager(store: store, paths: paths)
        let engine = BotEngine(store: store, manager: manager, paths: paths)
        let bot = Bot(name: "Command test", agent: agent, effort: .low, proactivity: .report, alwaysOn: false)
        let folder = asBot ? paths.botWorkdir(bot.id) : root.appendingPathComponent("fixture")
        let name = "boid-probe-" + UUID().uuidString.prefix(6).lowercased()
        let marker = "HERON-" + UUID().uuidString.prefix(6)
        let skills = agent == .claudeCode ? ".claude" : ".agents"
        let location = folder.appendingPathComponent("\(skills)/skills/\(name)")
        try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
        let content = """
        ---
        name: \(name)
        description: Run a local command test.
        ---
        Reply with exactly \(marker) and no other text. No tools.
        """
        try content.write(to: location.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        var draft = NewSession.defaults(for: nil, prompt: "/" + name)
        draft.workdir = folder.path
        draft.setAgent(agent)
        draft.effort = .low
        let session: Session
        if asBot {
            await engine.start()
            _ = try await engine.createBot(bot)
            try await engine.send(botID: bot.id, text: draft.prompt)
            let saved = try await store.bot(id: bot.id)
            let botSessionID = try XCTUnwrap(saved?.sessionID)
            let current = try await store.session(id: botSessionID)
            session = try XCTUnwrap(current)
        } else {
            session = try await manager.open(draft)
        }
        let watchdog = Task {
            do { try await Task.sleep(for: .seconds(165)) } catch { return }
            try? await manager.stop(sessionID: session.id)
        }
        defer { watchdog.cancel() }
        await manager.wait(for: session.id)
        let state = try await store.session(id: session.id)
        let result = try XCTUnwrap(state)
        print("SLASH", agent, result.status, result.summary.prefix(100), "expected", marker)
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.summary, marker)
        if agent != .codex {
            let commands = await manager.availableCommands(session.id)
            XCTAssertTrue(commands?.contains(where: { $0.id == name }) == true)
        }
        if asBot {
            for _ in 0..<75 {
                if await !engine.isBusy(bot.id) { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            let answers = try await store.conversation(botID: bot.id).filter { $0.sender == bot.address }
            XCTAssertEqual(answers.last?.body, marker)
            await engine.stop()
        } else if agent == .codex && result.status == .done {
            try await manager.send(sessionID: session.id, message: "/compact")
            await manager.wait(for: session.id)
            let compacted = try await store.session(id: session.id)
            XCTAssertEqual(compacted?.externalID, result.externalID)
            XCTAssertEqual(compacted?.summary, "Context compacted.")
        }
        await manager.disconnectIdle(sessionID: session.id)
    }
}
