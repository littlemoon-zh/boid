import Foundation
import XCTest
@testable import BoidCore

/// Exercise the shipped executable with independent connections and a real
/// database. The paid tests require an explicit opt-in, even on a developer Mac.
final class RuntimeServiceTests: XCTestCase {
    private final class Host {
        let paths: BoidPaths
        let store: BoidStore
        let fake: FakeCLI?
        var process = Process()

        init(live: Bool = false) throws {
            paths = BoidPaths(root: URL(fileURLWithPath: try temporaryDirectory()))
            store = try paths.openStore()
            fake = live ? nil : try FakeCLI()
        }

        func boot(_ build: String = "10") async throws -> RuntimeClient {
            let executable = FakeCLI.productsDirectory.appendingPathComponent("boidd")
            process = Process()
            process.executableURL = executable
            var env = ProcessInfo.processInfo.environment
            if let fake {
                env = fake.environment(["SHELL": "/usr/bin/false", "HOME": paths.root.path])
                env["PATH"] = fake.bin.path + ":/usr/bin:/bin"
            }
            env["BOID_HOME"] = paths.root.path
            env["BOID_MEMORY_DIR"] = paths.memoryDir.path
            env["BOID_HOST_BUILD"] = build
            process.environment = env
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            let client = try RuntimeClient(root: paths.root)
            for _ in 0..<120 {
                guard process.isRunning else { break }
                if let state = try? await client.snapshot(), state.build == build { return client }
                try await Task.sleep(for: .milliseconds(50))
            }
            throw RuntimeFailure("Background service did not start")
        }

        func close() {
            if process.isRunning {
                process.terminate()
                // Foundation can block waitUntilExit on inherited descriptors
                // from a provider's descendants. Only wait for our own PID.
                for _ in 0..<100 where process.isRunning {
                    if kill(process.processIdentifier, 0) != 0 { break }
                    Thread.sleep(forTimeInterval: 0.02)
                }
            }
            try? FileManager.default.removeItem(at: paths.root)
        }

        func waitForExit() async throws {
            for _ in 0..<120 {
                if !process.isRunning { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw RuntimeFailure("Previous build did not retire")
        }

        func waitForIdle(_ id: String, client: RuntimeClient) async throws {
            var state = try await client.snapshot()
            let deadline = Date().addingTimeInterval(fake == nil ? 150 : 15)
            while state.started[id] != nil {
                if Date() >= deadline { throw RuntimeFailure("Still running after deadline") }
                state = try await client.snapshot(after: state.revision)
            }
        }
    }

    func testReconnectAndUpgrade() async throws {
        let host = try Host()
        defer { host.close() }
        let client = try await host.boot()
        let initial = try await client.snapshot()
        for agent in AgentKind.allCases {
            var draft = NewSession.defaults(for: nil, prompt: "[[fake:steer]]")
            draft.setAgent(agent)
            guard case .session(let session) = try await client.perform(.open(draft, UUID())) else { return XCTFail() }
            let id = session.id
            try await client.perform(.enqueue(id, "later"))
            let fresh = try RuntimeClient(root: host.paths.root)
            let state = try await fresh.snapshot(build: "11")
            XCTAssertEqual(initial.instance, state.instance)
            XCTAssertNotNil(state.started[id])
            try await fresh.perform(.steer(id, "change"))
            try await host.waitForIdle(id, client: fresh)
            let messages = try await host.store.inbox(id, unreadOnly: false)
            XCTAssertEqual(messages.map(\.body), [draft.prompt, "change", "later"])
            XCTAssertEqual(messages.map(\.delivery), [nil, .steer, .queue])
            let sessionAfter = try await host.store.session(id: id)
            XCTAssertEqual(sessionAfter?.status, .done)
        }
        try await host.waitForExit()
        let next = try await host.boot("11")
        let replacement = try await next.snapshot()
        XCTAssertNotEqual(replacement.instance, initial.instance)
        let sessions = try await host.store.sessions()
        XCTAssertEqual(sessions.filter { $0.status == .done }.count, 3)
    }

    func testDaemonCrashPausesOnlyOwnedWork() async throws {
        let host = try Host()
        defer { host.close() }
        let outside = try await host.store.createSession(goalID: nil, title: "Legacy", agent: .codex,
                                                         workdir: host.paths.root.path)
        try await host.store.setStatus(outside.id, .running)
        let client = try await host.boot()
        let draft = NewSession.defaults(for: nil, prompt: "[[fake:hang]]")
        guard case .session(let session) = try await client.perform(.open(draft, UUID())) else { return XCTFail() }
        let id = session.id
        try await client.perform(.enqueue(id, "paused"))
        host.process.terminate()
        try await host.waitForExit()
        let next = try await host.boot()
        let previous = try await host.store.session(id: id)
        let legacy = try await host.store.session(id: outside.id)
        let paused = try await host.store.queuedInputs(id)
        XCTAssertEqual(previous?.status, .failed)
        XCTAssertEqual(legacy?.status, .running)
        XCTAssertEqual(paused.map(\.body), ["paused"])
        try await next.perform(.resume(id))
        try await host.waitForIdle(id, client: next)
        let messages = try await host.store.inbox(id, unreadOnly: false)
        XCTAssertEqual(messages.map(\.body), [draft.prompt, "paused"])
    }

    func testBotKeepsItsMailboxWhileClientsChange() async throws {
        let host = try Host()
        defer { host.close() }
        let bot = Bot(name: "Local")
        do {
            let client = try await host.boot()
            try await client.perform(.createBot(bot))
            try await client.perform(.messageBot(bot.id, "[[fake:steer]]", steer: false))
            try await client.perform(.messageBot(bot.id, "third", steer: false))
        }
        let fresh = try RuntimeClient(root: host.paths.root)
        var state = try await fresh.snapshot()
        XCTAssertEqual(state.pending[bot.id]?.count, 1)
        try await fresh.perform(.messageBot(bot.id, "second", steer: true))
        let deadline = Date().addingTimeInterval(15)
        while state.pending[bot.id] != nil, Date() < deadline {
            state = try await fresh.snapshot(after: state.revision)
        }
        XCTAssertNil(state.pending[bot.id])
        let mail = try await host.store.conversation(botID: bot.id)
        let answers = mail.filter { $0.sender == bot.address }
        XCTAssertEqual(mail.filter { $0.sender == Address.human }.map(\.delivery), [nil, .queue, .steer])
        XCTAssertEqual(answers.count, 2)
        XCTAssertTrue(answers.last?.body.contains("third") == true)
    }

    func testLiveHandoff() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BOID_LIVE_DAEMON_TESTS"] == "1")
        let host = try Host(live: true)
        defer { host.close() }
        let client = try await host.boot()
        let marker = "LIME-\(UUID().uuidString.prefix(6))"
        var source = NewSession.defaults(for: nil, prompt: "Reply exactly \(marker). No tools.")
        source.permission = .readOnly
        source.effort = .low
        guard case .session(let first) = try await client.perform(.open(source, UUID())) else { return XCTFail() }
        try await host.waitForIdle(first.id, client: client)
        let context = try await host.store.handoffContext(for: first.id)
        let instruction = "Return only the LIME code from the prior reply. Do not use tools."
        var draft = NewSession.defaults(for: nil, prompt: Handoff.prompt(instruction, context: context))
        draft.setAgent(.codex)
        draft.handoffFrom = first.id
        draft.effort = .low
        draft.permission = .readOnly
        guard case .session(let second) = try await client.perform(.open(draft, UUID())) else { return XCTFail() }
        try await host.waitForIdle(second.id, client: client)
        let original = try await host.store.session(id: first.id)
        let target = try await host.store.session(id: second.id)
        XCTAssertEqual(original?.summary, marker)
        XCTAssertEqual(target?.summary, marker)
        XCTAssertNotNil(original?.goalID)
        XCTAssertEqual(original?.goalID, target?.goalID)
        XCTAssertEqual(first.workdir, second.workdir)
        XCTAssertNotEqual(original?.externalID, target?.externalID)
        XCTAssertEqual(target?.permission, .readOnly)
    }

    func testLiveClaude() async throws { try await exercise(.claudeCode) }
    func testLiveCodex() async throws { try await exercise(.codex) }
    func testLiveAntigravity() async throws { try await exercise(.antigravity) }

    private func exercise(_ agent: AgentKind) async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BOID_LIVE_DAEMON_TESTS"] == "1")
        let host = try Host(live: true)
        defer { host.close() }
        let suffix = UUID().uuidString.prefix(6)
        let old = "PINE-\(suffix)", change = "FIR-\(suffix)", later = "OAK-\(suffix)"
        var draft = NewSession.defaults(for: nil, prompt: """
        Timing test. Use the shell tool to run just 'sleep 6' now and wait for it to finish.
        Then reply with exactly \(old), unless a newer message changes the code. No other tools or commentary.
        """)
        if agent == .antigravity {
            let folder = host.paths.root.appendingPathComponent("fixture")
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
        let id = UUID()
        let initial: RuntimeSnapshot
        do {
            let original = try await host.boot()
            try await original.perform(.open(draft, id))
            initial = try await original.snapshot()
        }
        let key = id.uuidString
        let deadline = Date().addingTimeInterval(65)
        while try await !host.store.events(sessionID: key).contains(where: { $0.event.kind == "tool_use" }) {
            let state = try await host.store.session(id: key)
            guard state?.status == .running, Date() < deadline else {
                return XCTFail("No tool event from \(agent): \(state?.summary.prefix(160) ?? "")")
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        let fresh = try RuntimeClient(root: host.paths.root)
        let resumed = try await fresh.snapshot(build: "11")
        XCTAssertEqual(initial.instance, resumed.instance)
        XCTAssertNotNil(resumed.processes[key])
        if let originalPID = initial.processes[key] { XCTAssertEqual(originalPID, resumed.processes[key]) }
        let external = try await host.store.session(id: key)?.externalID
        let queue = "For this new turn, reply exactly \(later). No tools, no other text."
        let steer = "Change the answer now. Reply exactly \(change) instead of the original code. No other text."
        try await fresh.perform(.enqueue(key, queue))
        try await fresh.perform(.steer(key, steer))
        try await host.waitForIdle(key, client: fresh)
        let rows = try await host.store.events(sessionID: key)
        let replies = rows.compactMap { row -> String? in
            guard case .completed(let value, false, _) = row.event else { return nil }
            return value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let final = try await host.store.session(id: key)
        let inbox = try await host.store.inbox(key, unreadOnly: false)
        print("LIVE daemon \(agent) pid \(resumed.processes[key] ?? -1) replies \(replies.map { $0.prefix(32) })")
        XCTAssertEqual(replies, [change, later])
        XCTAssertNotNil(external)
        XCTAssertEqual(final?.externalID, external)
        XCTAssertEqual(final?.status, .done)
        XCTAssertEqual(inbox.map(\.body), [draft.prompt, steer, queue])
    }
}
