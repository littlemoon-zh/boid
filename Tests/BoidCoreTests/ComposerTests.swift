import XCTest
@testable import BoidCore

final class ComposerTests: XCTestCase {
    func testLeadingSlashAndArguments() {
        XCTAssertNil(ComposerCommand("see /tmp"))
        XCTAssertNil(ComposerCommand("/Users/example/Library"))
        XCTAssertNil(ComposerCommand("https://example.com"))
        XCTAssertEqual(ComposerCommand("/")?.editingName, true)
        XCTAssertEqual(ComposerCommand("/compact  save tests\nand docs")?.arguments, "save tests\nand docs")
        XCTAssertEqual(ComposerCommand("/plugin:run ")?.editingName, false)
        XCTAssertEqual(ComposerCommand("/plan")?.permission(for: .claudeCode, current: .readOnly), .manual)
        XCTAssertEqual(ComposerCommand("/plan")?.permission(for: .claudeCode, current: .edit), .readOnly)
        XCTAssertNil(ComposerCommand("/plan")?.permission(for: .codex, current: .readOnly))
        XCTAssertNil(ComposerCommand("/full")?.permission(for: .claudeCode, current: .readOnly))
        XCTAssertEqual(ComposerCommand("/edit")?.permission(for: .antigravity, current: .readOnly), .edit)
    }

    func testResultOnlyCommandIsVisibleWithoutDuplicatingNormalReplies() {
        let parser = ClaudeCodeParser()
        let result = parser.parse(line: #"{"type":"result","subtype":"success","result":"Context is 20% full"}"#)
        XCTAssertEqual(result.first, .text("Context is 20% full"))
        XCTAssertEqual(result.count, 2)
    }

    func testClaudeAdvertisedCommands() throws {
        let data = Data("""
        {"response":{"subtype":"success","response":{"models":[{"value":"opus"}],"commands":[
         {"name":"compact","description":"Shorten"},{"name":"compact"},{"name":"__private"},
         {"name":"plugin:hello"},{"name":"clear"},{"name":"unsafe argument"}]}}}
        """.utf8)
        let list = try XCTUnwrap(ModelCatalog.parse(data, agent: .claudeCode))
        XCTAssertEqual(list.commands.map(\.id), ["compact", "plugin:hello"])
        XCTAssertEqual(list.commands.first?.description, "Shorten")
    }

    func testAgentCommandSourcesAndNamespacing() throws {
        let input = Data("""
        {"result":{"data":[{"skills":[
          {"name":"ship","path":"/tools/ship","enabled":true,"description":"long","interface":{"shortDescription":"short"}},
          {"name":"SHIP","path":"/tools/other","enabled":true},
          {"name":"disabled","path":"/tools/disabled","enabled":false},
          {"name":"invalid/name","path":"/tools/invalid","enabled":true},
          {"name":"review","path":"/tools/review","enabled":true},
          {"name":"missing","enabled":true}
        ]}]}}
        """.utf8)
        let skills = try XCTUnwrap(AgentCommand.parse(input, agent: .codex))
        XCTAssertEqual(skills.map(\.id), ["ship", "skill:review"])
        XCTAssertEqual(skills.first?.description, "short")
        XCTAssertEqual(skills.first?.skillPath, "/tools/ship")
        XCTAssertEqual(skills.last?.skillName, "review")
        let update = Data("""
        {"params":{"update":{"sessionUpdate":"available_commands_update","availableCommands":[
          {"name":"example:run","description":"Workflow"},{"name":"example:run"},{"name":"two words"}
        ]}}}
        """.utf8)
        XCTAssertEqual(AgentCommand.parse(update, agent: .antigravity)?.map(\.id), ["example:run"])
        XCTAssertNil(AgentCommand.parse(update, agent: .codex))
        XCTAssertNil(AgentCommand.parse(input, agent: .claudeCode))
    }

    func testCodexCommandsUseProtocolAndRejectMissingSkills() async throws {
        let fake = try FakeCLI()
        let store = try BoidStore.inMemory()
        let manager = await fake.manager(store: store)
        var draft = NewSession.defaults(for: nil, prompt: "/plan first")
        draft.setAgent(.codex)
        draft.workdir = try temporaryDirectory()
        let session = try await manager.open(draft)
        await manager.wait(for: session.id)
        for body in ["ordinary", "/probe some arguments", "/compact", "/review", "/review details", "/removed"] {
            try await manager.send(sessionID: session.id, message: body)
            await manager.wait(for: session.id)
        }
        let turns = try fake.launches()
        XCTAssertEqual(turns.map(\.prompt), ["plan first", "default ordinary", "/fixture/probe/SKILL.md $probe some arguments",
                                             "review uncommittedChanges", "review custom"])
        XCTAssertEqual(Set(turns.map(\.pid)).count, 1)
        let events = try await store.events(sessionID: session.id)
        XCTAssertTrue(events.contains { $0.event == .text("Context compacted.") })
        let state = try await store.session(id: session.id)
        XCTAssertEqual(state?.status, .failed)
        XCTAssertTrue(state?.summary.contains("unavailable") == true)
    }

    func testModelAndEffortReachNativeSessions() async throws {
        let fake = try FakeCLI()
        let store = try BoidStore.inMemory()
        let manager = await fake.manager(store: store)
        let selections: [(AgentKind, String, Effort)] = [
            (.claudeCode, "opus", .xhigh),
            (.codex, "gpt-6.3-astra", .ultra),
            (.antigravity, "gemini-4-carbon-high", .high)
        ]
        for (agent, model, effort) in selections {
            let prompt = "line one\n\"quoted\" 🪶"
            var draft = NewSession.defaults(for: nil, prompt: prompt)
            draft.setAgent(agent)
            draft.model = model
            draft.effort = effort
            draft.workdir = try temporaryDirectory()
            let session = try await manager.open(draft)
            await manager.wait(for: session.id)
            let turn = try XCTUnwrap(fake.launches().last)
            XCTAssertEqual(turn.kind, agent.fakeName)
            XCTAssertEqual(turn.model, model)
            XCTAssertEqual(turn.effort, effort.rawValue)
            XCTAssertEqual(turn.prompt, prompt)
            XCTAssertFalse(turn.args.contains(prompt))
        }
    }

    func testSessionModeChangesOnResumeOnly() async throws {
        let fake = try FakeCLI()
        let store = try BoidStore.inMemory()
        let project = try await store.addProject(path: try temporaryDirectory(), defaultPermission: .readOnly)
        let manager = await fake.manager(store: store)
        for agent in AgentKind.allCases {
            var draft = NewSession.defaults(for: project, prompt: "First")
            draft.setAgent(agent)
            let session = try await manager.open(draft)
            await manager.wait(for: session.id)
            let stored = try await store.session(id: session.id)
            let original = try XCTUnwrap(stored?.externalID)
            let start = try XCTUnwrap(try fake.launches().last)
            XCTAssertEqual(start.mode, agent == .codex ? "read-only" : "plan")
            let modes: [PermissionLevel] = agent == .claudeCode ? [.manual, .edit, .readOnly] : [.edit, .readOnly]
            for mode in modes {
                let count = try fake.launches().count
                try await store.setPermission(session.id, permission: mode)
                XCTAssertEqual(try fake.launches().count, count)
                try await manager.send(sessionID: session.id, message: "Next")
                await manager.wait(for: session.id)
                let launch = try XCTUnwrap(try fake.launches().last)
                XCTAssertEqual(launch.resume, original)
                let expected: String
                switch agent {
                case .claudeCode: expected = mode == .manual ? "manual" : mode == .edit ? "acceptEdits" : "plan"
                case .codex: expected = mode == .edit ? "workspace-write" : "read-only"
                case .antigravity: expected = mode == .edit ? "accept-edits" : "plan"
                }
                XCTAssertEqual(launch.mode, expected)
            }
        }
        let projectAfter = try await store.project(id: project.id)
        XCTAssertEqual(projectAfter?.defaultPermission, .readOnly)
    }

    func testNativeTerminalLaunchHasNoInitialPrompt() {
        for agent in AgentKind.allCases {
            let spec = agent.terminalCommand(workdir: "/tmp/a b", model: "custom", effort: .low, permission: .readOnly,
                                             externalID: "session-id", configDir: "/accounts/a")
            XCTAssertEqual(spec.workdir, "/tmp/a b")
            XCTAssertTrue(spec.arguments.contains("session-id"))
            XCTAssertTrue(spec.arguments.contains("custom"))
            XCTAssertTrue(spec.arguments.contains(agent == .codex ? "read-only" : "plan"))
            XCTAssertTrue(Set(spec.arguments).isDisjoint(with: ["-p", "--print", "exec", "--json", "--output-format"]))
            switch agent {
            case .claudeCode:
                XCTAssertEqual(spec.environment["CLAUDE_CONFIG_DIR"], "/accounts/a")
                XCTAssertTrue(spec.arguments.contains("--fork-session"))
            case .codex:
                XCTAssertEqual(spec.environment["CODEX_HOME"], "/accounts/a")
                XCTAssertTrue(spec.arguments.contains("fork"))
            case .antigravity: XCTAssertTrue(spec.arguments.contains("--conversation"))
            }
        }
    }

    func testNativeSlashRetainsLeadingPositionWhenMemoryExists() async throws {
        let paths = BoidPaths(root: URL(fileURLWithPath: try temporaryDirectory()))
        let store = try paths.openStore()
        let adapter = ReplayAdapter(fixture: "claude-success.jsonl")
        let manager = SessionManager(store: store, paths: paths, adapters: [.claudeCode: adapter])
        let project = try await store.addProject(path: try temporaryDirectory())
        try WorkspaceMemory.save("remember this", to: paths.globalMemory, replacing: "")
        let session = try await manager.open(.defaults(for: project, prompt: "/compact retain API choices"))
        await manager.wait(for: session.id)
        XCTAssertEqual(adapter.requests.first?.prompt, "/compact retain API choices")
        try await manager.send(sessionID: session.id, message: "/Users/example/Library")
        await manager.wait(for: session.id)
        XCTAssertTrue(adapter.requests.last?.instructions?.contains(paths.globalNotes.path) == true)
        XCTAssertFalse(adapter.requests.last?.prompt.contains("remember this") == true)
    }
}
