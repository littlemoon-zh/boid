import BoidCore
import Foundation
import Testing
@testable import BoidApp

struct SlashComposerTests {
    @Test func runningShortcutsPreserveBothActions() throws {
        #expect(RunningShortcuts.initial == .queue)
        for mode in [MessageDelivery.queue, .steer] {
            #expect(RunningShortcuts(preference: mode, running: false, command: false) == nil)
            let message = try #require(RunningShortcuts(preference: mode, running: true, command: false))
            #expect(message.enter == mode)
            #expect(message.commandEnter == (mode == .steer ? .queue : .steer))
            let command = try #require(RunningShortcuts(preference: mode, running: true, command: true))
            #expect(command.enter == .queue)
            #expect(command.commandEnter == nil)
        }
    }

    @Test func keepLocalActionsAddressableWhenAgentOwnsTheName() {
        let model = SlashAction(id: "model", title: "Pick model", icon: "cpu")
        let items = SlashAction.menu(agent: .claudeCode, commands: [.init(id: "model", description: "Native")],
                                     local: [model], demo: false)
        #expect(SlashAction.matching("model", in: items).map(\.spelling) == ["model", "boid:model"])
        #expect(SlashAction.matching("boid:model", in: items) == [model])
        #expect(SlashAction.matching("pick", in: items) == [model])
        #expect(SlashAction.matching("missing", in: items).isEmpty)
    }

    @Test func codexActionsOnlyAppearForRealCodex() {
        let items = SlashAction.menu(agent: .codex, commands: [], local: [], demo: false)
        #expect(Set(items.map(\.id)) == AgentCommand.codexNames)
        #expect(SlashAction.menu(agent: .antigravity, commands: [], local: [], demo: false).isEmpty)
        #expect(SlashAction.menu(agent: .codex, commands: [], local: [], demo: true).isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["BOID_LIVE_SLASH_TESTS"] == "1"))
    func discoverNewCommandsInTheRightFolder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let name = "boid-" + UUID().uuidString.prefix(6).lowercased()
        let description = "Test slash command."
        for path in [".agents", ".claude"] {
            let dir = root.appendingPathComponent("\(path)/skills/\(name)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try "---\nname: \(name)\ndescription: \(description)\n---\nHello".write(
                to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        }
        for agent in AgentKind.allCases {
            let commands = await CLIReader.commands(agent, configDir: nil, cwd: root.path)
            let found = commands?.first { $0.id == name }
            print("PICKER", agent, commands?.count ?? 0, "project skill found:", found != nil)
            #expect(found?.description.hasPrefix(description) == true)
        }
    }
}
