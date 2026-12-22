import Foundation
import XCTest
@testable import BoidCore

final class AccountProfileTests: XCTestCase {
    func testSelectedLoginDoesNotInheritShellAPIKeys() {
        let shell = ["PATH": "/bin", "ANTHROPIC_API_KEY": "placeholder", "OPENAI_API_KEY": "placeholder"]
        XCTAssertEqual(ShellEnvironment.applying([:], to: shell), shell)
        let profile = ShellEnvironment.applying(["CLAUDE_CONFIG_DIR": "/profile", "CODEX_HOME": "/other"], to: shell)
        XCTAssertEqual(profile, ["PATH": "/bin", "CLAUDE_CONFIG_DIR": "/profile", "CODEX_HOME": "/other"])
    }

    func testUnrenderedWorkPreventsReplay() {
        XCTAssertFalse(NativeSession.beforeWork(["type": "stream_event"]))
        XCTAssertFalse(NativeSession.beforeWork(["type": "result", "is_error": true, "usage": ["output_tokens": 1]]))
        XCTAssertFalse(NativeSession.beforeWork(["type": "assistant", "error": "rate_limit",
                                                "message": ["content": [["type": "tool_use"]]]]))
        XCTAssertFalse(NativeSession.beforeWork(["method": "item/reasoning/textDelta"]))
        XCTAssertFalse(NativeSession.beforeWork(["method": "turn/completed", "params": [
            "turn": ["items": [["type": "commandExecution"]]]]]))
    }

    func testProfileRegistrationAcrossProcessesAndRestore() async throws {
        let path = try temporaryDirectory() + "/db"
        let ui = try BoidStore(path: path)
        let host = try BoidStore(path: path)
        let dir = try temporaryDirectory()
        let first = try await ui.registerProfile(agent: .codex, name: "A", configDir: dir)
        let alias = try temporaryDirectory() + "/alias"
        try FileManager.default.createSymbolicLink(atPath: alias, withDestinationPath: dir)
        do {
            try await ui.registerProfile(agent: .codex, name: "Duplicate", configDir: alias)
            XCTFail("Alias should not be eligible for a retry")
        } catch ProfileError.duplicate {}
        do {
            try await ui.registerProfile(agent: .antigravity, name: "Unsupported", configDir: dir)
            XCTFail("Antigravity does not have isolated profiles")
        } catch ProfileError.unsupported {}
        do {
            try await ui.registerProfile(agent: .codex, name: "Missing", configDir: dir + "/missing")
            XCTFail("Invalid directory")
        } catch ProfileError.invalidDirectory {}
        do {
            try await ui.setAccountFailover(true, for: .codex)
            XCTFail("Needs a second profile")
        } catch ProfileError.insufficientProfiles {}
        try await ui.registerProfile(agent: .codex, name: "B", configDir: try temporaryDirectory())
        try await ui.setAccountFailover(true, for: .codex)
        let enabled = try await host.accountFailover(for: .codex)
        XCTAssertTrue(enabled)
        try await ui.removeAccount(first.id)
        let removed = try await host.account(id: first.id)
        XCTAssertEqual(removed?.isRemoved, true)
        let disabled = try await host.accountFailover(for: .codex)
        XCTAssertFalse(disabled)
        let restored = try await ui.registerProfile(agent: .codex, name: "Restored", configDir: dir)
        XCTAssertEqual(first.id, restored.id)
        XCTAssertTrue(restored.isAvailable())
    }

    func testQuotaRetryIsFreshAndDoesNotRepeatTheMailboxEntry() async throws {
        for agent in [AgentKind.claudeCode, .codex] {
            let fake = try FakeCLI()
            let store = try BoidStore.inMemory()
            let first = try await store.registerProfile(agent: agent, name: "A", configDir: try temporaryDirectory())
            let second = try await store.registerProfile(agent: agent, name: "B", configDir: try temporaryDirectory())
            try await store.setAccountFailover(true, for: agent)
            let manager = await fake.manager(store: store, ["FAKEAGENT_LIMIT_PROFILE": first.configDir,
                                                           "FAKEAGENT_TYPED_LIMIT": "1"])
            let session = try await store.createSession(goalID: nil, title: "t", agent: agent, workdir: try temporaryDirectory())
            try await manager.send(sessionID: session.id, message: "Hello")
            await manager.wait(for: session.id)
            let current = try await store.session(id: session.id)
            XCTAssertEqual(current?.status, .done)
            XCTAssertEqual(current?.accountID, second.id)
            XCTAssertEqual(current?.attempts, 2)
            let key = agent == .claudeCode ? "CLAUDE_CONFIG_DIR" : "CODEX_HOME"
            let launches = try fake.launches()
            XCTAssertEqual(launches.map(\.prompt), ["Hello", "Hello"])
            XCTAssertEqual(launches.map { $0.env[key] }, [first.configDir, second.configDir])
            XCTAssertTrue(launches.allSatisfy { $0.resume == nil })
            let messages = try await store.inbox(session.id, unreadOnly: false)
            XCTAssertEqual(messages.map(\.body), ["Hello"])
            let events = try await store.events(sessionID: session.id)
            XCTAssertTrue(events.contains { if case .notice = $0.event { return true }; return false })
            let cooled = try await store.account(id: first.id)
            XCTAssertEqual(cooled?.state, .cooling)
            try await store.setAccountState(first.id, .available)
            try await manager.send(sessionID: session.id, message: "Follow up")
            await manager.wait(for: session.id)
            let followUp = try fake.launches().last
            XCTAssertEqual(followUp?.env[key], second.configDir)
            XCTAssertEqual(followUp?.resume, current?.externalID)
        }
    }

    func testLimitAfterToolOrWithoutOptInDoesNotReplay() async throws {
        for agent in [AgentKind.claudeCode, .codex] {
            for afterTool in [false, true] {
                let fake = try FakeCLI()
                let store = try BoidStore.inMemory()
                let first = try await store.registerProfile(agent: agent, name: "A", configDir: try temporaryDirectory())
                try await store.registerProfile(agent: agent, name: "B", configDir: try temporaryDirectory())
                if afterTool { try await store.setAccountFailover(true, for: agent) }
                let manager = await fake.manager(store: store, ["FAKEAGENT_LIMIT_PROFILE": first.configDir,
                                                               "FAKEAGENT_LIMIT_AFTER_TOOL": afterTool ? "1" : "0"])
                let session = try await manager.launch(goalID: nil, title: "t", agent: agent, prompt: "Hello",
                                                       workdir: try temporaryDirectory())
                await manager.wait(for: session.id)
                let current = try await store.session(id: session.id)
                XCTAssertEqual(current?.status, .failed)
                XCTAssertEqual(current?.accountID, first.id)
                XCTAssertEqual(try fake.launches().count, 1)
            }
        }
    }

    func testRetryOnceOnlyAndExhaustedPoolNeverUsesShellDefault() async throws {
        let fake = try FakeCLI()
        let store = try BoidStore.inMemory()
        var profiles: [Account] = []
        for label in ["A", "B", "C"] {
            let profile = try await store.registerProfile(agent: .codex, name: label, configDir: try temporaryDirectory())
            profiles.append(profile)
        }
        try await store.setAccountFailover(true, for: .codex)
        let manager = await fake.manager(store: store)
        let dir = try temporaryDirectory()
        let first = try await manager.launch(goalID: nil, title: "t", agent: .codex, prompt: "[[fake:ratelimit]]", workdir: dir)
        await manager.wait(for: first.id)
        let failed = try await store.session(id: first.id)
        XCTAssertEqual(failed?.status, .failed)
        XCTAssertEqual(failed?.attempts, 2)
        try await store.setAccountState(profiles[2].id, .paused)
        do {
            _ = try await manager.launch(goalID: nil, title: "t", agent: .codex, prompt: "Hello", workdir: dir)
            XCTFail("Default profile would be a leak")
        } catch ProfileError.unavailable {}
        XCTAssertEqual(try fake.launches().count, 2)
        try await store.setAccountState(profiles[1].id, .available)
        try await manager.send(sessionID: first.id, message: "Recover")
        await manager.wait(for: first.id)
        let recovered = try await store.session(id: first.id)
        XCTAssertEqual(recovered?.status, .done)
        XCTAssertEqual(recovered?.accountID, profiles[1].id)
    }

    func testPinnedAndImplicitDefaultSessionsNeverMigrate() async throws {
        let fake = try FakeCLI()
        let store = try BoidStore.inMemory()
        let manager = await fake.manager(store: store)
        let dir = try temporaryDirectory()
        let original = try await manager.launch(goalID: nil, title: "o", agent: .claudeCode, prompt: "First", workdir: dir)
        await manager.wait(for: original.id)
        let profile = try await store.registerProfile(agent: .claudeCode, name: "A", configDir: try temporaryDirectory())
        try await manager.send(sessionID: original.id, message: "Second")
        await manager.wait(for: original.id)
        let implicit = try await store.session(id: original.id)
        XCTAssertNil(implicit?.accountID)
        let pinned = try await manager.launch(goalID: nil, title: "t", agent: .claudeCode, prompt: "Hello", workdir: dir)
        await manager.wait(for: pinned.id)
        try await store.setAccountState(profile.id, .paused)
        try await store.coolProfile(profile.id, until: .distantFuture)
        let paused = try await store.account(id: profile.id)
        XCTAssertEqual(paused?.state, .paused)
        for remove in [false, true] {
            if remove { try await store.removeAccount(profile.id) }
            do {
                try await manager.send(sessionID: pinned.id, message: "Follow up")
                XCTFail("Should refuse unavailable profile")
            } catch ProfileError.pinned {}
        }
        XCTAssertEqual(try fake.launches().count, 3)
    }
}
