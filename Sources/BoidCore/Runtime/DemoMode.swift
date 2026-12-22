import Foundation

/// Demo mode (`boid --demo` or BOID_DEMO=1): boid runs on a throwaway data
/// folder with `fakeagent` standing in for claude, codex and agy, and fills
/// itself with a project, a bot and a few sessions. Nothing touches your real
/// data or spends quota. CI launches the app this way to check it end to end.
public enum DemoMode {
    public static func isRequested(arguments: [String] = CommandLine.arguments,
                                   environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        arguments.contains("--demo") || environment["BOID_DEMO"] == "1"
    }

    /// A fresh data folder for this demo run (BOID_DEMO_HOME picks it, e.g. in CI).
    public static func makePaths(environment: [String: String] = ProcessInfo.processInfo.environment) -> BoidPaths {
        if let fixed = environment["BOID_DEMO_HOME"], !fixed.isEmpty {
            return BoidPaths(root: URL(fileURLWithPath: fixed, isDirectory: true))
        }
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("boid-demo-\(UUID().uuidString.prefix(8))", isDirectory: true)
        return BoidPaths(root: root)
    }

    /// Links `fakeagent` as claude, codex and agy in `paths.root/bin` and returns
    /// the environment every run needs (fake CLIs first on PATH, same data folder).
    public static func environment(paths: BoidPaths, fakeagent: String,
                                   base: [String: String] = ProcessInfo.processInfo.environment) throws -> [String: String] {
        let bin = paths.root.appendingPathComponent("bin", isDirectory: true)
        let fm = FileManager.default
        // A relative symlink breaks when launched from a throwaway directory.
        // Resolve the fixture first and never search for real CLIs in demo mode.
        let candidates = fakeagent.hasPrefix("/") ? [fakeagent] :
            (base["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }.map { "\($0)/\(fakeagent)" }
        guard let fixture = candidates.first(where: { fm.isExecutableFile(atPath: $0) }) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: fakeagent])
        }
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        for name in ["claude", "codex", "agy"] {
            let link = bin.appendingPathComponent(name)
            try? fm.removeItem(at: link)
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: fixture)
        }
        return [
            "PATH": bin.path,
            "BOID_HOME": paths.root.path,
            "FAKEAGENT_DELAY": "0.15",
            "FAKEAGENT_DEMO": "1",
            "FAKEAGENT_LOG": paths.root.appendingPathComponent("fake-launches.jsonl").path,
        ]
    }

    public struct Seeded: Sendable {
        public var project: Project
        public var bot: Bot
    }

    /// A project with sessions in every state, and a bot that is asked a question.
    @discardableResult
    public static func seed(store: BoidStore, manager: SessionManager, engine: BotEngine,
                            paths: BoidPaths) async throws -> Seeded {
        let folder = paths.root.appendingPathComponent("demo-project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "# Demo project\n".write(to: folder.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        var project = try await store.addProject(path: folder.path, name: "demo-project")
        let bot = try await engine.createBot(Bot(name: "Robin", effort: .medium, proactivity: .suggest, projectIDs: [project.id]))

        let sessions: [(String, AgentKind, String)] = [
            ("Fix the login bug", .claudeCode, "Fix the login bug"),
            ("Write release notes", .codex, "Write release notes"),
            ("Try Antigravity", .antigravity, "Summarize the repo [[fake:nested]]"),
            ("Hits a usage limit", .claudeCode, "Refactor everything [[fake:ratelimit]]"),
            ("Long running task", .codex, "Migrate the database [[fake:hang]]"),
        ]
        try await engine.send(botID: bot.id, text: "Keep an eye on the release notes for me.")
        for (title, agent, prompt) in sessions {
            var draft = NewSession.defaults(for: project, prompt: prompt, title: title)
            draft.setAgent(agent)
            if title == "Write release notes" {
                draft.startedBy = bot.id
                draft.effort = .high
            }
            try await manager.open(draft)
        }
        // The demo already has a long-running writer. New conversations can
        // inspect its folder without competing for edits.
        project.defaultAgent = .codex
        project.defaultEffort = .xhigh
        project.defaultPermission = .readOnly
        try await store.updateProject(project)
        return Seeded(project: project, bot: bot)
    }
}
