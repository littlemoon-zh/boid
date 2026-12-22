import XCTest
@testable import BoidCore

final class MemoryTests: XCTestCase {
    private func temporaryPaths() throws -> BoidPaths {
        BoidPaths(root: URL(fileURLWithPath: try temporaryDirectory()).appendingPathComponent("Boid Local"))
    }

    func testPersonalMemoryImportIsIsolatedNonDestructiveAndOneTime() throws {
        let home = URL(fileURLWithPath: try temporaryDirectory())
        let support = home.appendingPathComponent("Library/Application Support")
        let normal = BoidPaths.profile(home: home, support: support, override: nil)
        let local = BoidPaths.profile(home: home, support: support, override: support.appendingPathComponent("boid-local"))
        let isolated = BoidPaths.profile(home: home, support: support, override: home.appendingPathComponent("testing"))
        XCTAssertEqual(normal.memoryDir.path, home.path + "/.boid/memory")
        XCTAssertEqual(local.memoryDir.path, home.path + "/.boid/local/memory")
        XCTAssertEqual(isolated.memoryDir.path, home.path + "/testing/memory")
        XCTAssertEqual(normal.database.path, support.path + "/boid/boid.sqlite")
        let old = BoidPaths(root: local.root)
        let project = Project(name: "Demo", path: try temporaryDirectory())
        try WorkspaceMemory.save("old", to: old.globalMemory, replacing: "")
        try WorkspaceMemory.save("local", to: local.globalMemory, replacing: "")
        try WorkspaceMemory.save("project", to: old.projectMemory(project), replacing: "")
        try WorkspaceMemory.save("private", to: old.botMemory("one"), replacing: "")
        try local.createDirectories()
        XCTAssertEqual(try WorkspaceMemory.read(local.globalMemory), "local")
        XCTAssertEqual(try WorkspaceMemory.read(old.globalMemory), "old")
        XCTAssertEqual(try WorkspaceMemory.read(local.projectMemory(project)), "project")
        XCTAssertEqual(try WorkspaceMemory.read(local.botMemory("one")), "private")
        XCTAssertEqual(try WorkspaceMemory.read(normal.botMemory("one")), "")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: project.path), [])
        try FileManager.default.removeItem(at: local.botMemory("one"))
        try local.createDirectories()
        XCTAssertEqual(try WorkspaceMemory.read(local.botMemory("one")), "")
        XCTAssertEqual(try WorkspaceMemory.read(old.botMemory("one")), "private")
    }

    func testAgentsCanReadAndOrganizeSharedFilesWithoutPromptInjection() async throws {
        let paths = try temporaryPaths()
        let store = try paths.openStore()
        let project = try await store.addProject(path: try temporaryDirectory())
        let other = try await store.addProject(path: try temporaryDirectory())
        let fake = try FakeCLI()
        let manager = SessionManager(store: store, paths: paths)
        await manager.setBaseEnvironment(fake.environment(["FAKEAGENT_RUN": """
        mkdir -p "$BOID_MEMORY_PROJECT/build" &&
        printf 'Use Chinese' > "$BOID_MEMORY_GLOBAL/preferences.md" &&
        printf 'Use swift test' > "$BOID_MEMORY_PROJECT/build/tests.txt"
        """]))
        let first = try await manager.open(.defaults(for: project, prompt: "Write [[fake:run]]"))
        await manager.wait(for: first.id)
        XCTAssertEqual(try WorkspaceMemory.read(paths.globalNotes.appendingPathComponent("preferences.md")), "Use Chinese")
        let entry = try XCTUnwrap(WorkspaceMemory.list(paths.projectNotes(project)).first)
        XCTAssertTrue(entry.directory)
        XCTAssertEqual(try WorkspaceMemory.list(entry.url).first?.url.lastPathComponent, "tests.txt")
        await manager.setBaseEnvironment(fake.environment(["FAKEAGENT_RUN": """
        cat "$BOID_MEMORY_GLOBAL/preferences.md" "$BOID_MEMORY_PROJECT/build/tests.txt"
        """]))
        var next = NewSession.defaults(for: project, prompt: "Review [[fake:run]]")
        next.setAgent(.codex)
        let review = try await manager.open(next)
        await manager.wait(for: review.id)
        let result = try await store.session(id: review.id)
        XCTAssertEqual(result?.summary, "Use ChineseUse swift test")
        var separate = NewSession.defaults(for: nil, prompt: "New task")
        separate.setAgent(.antigravity)
        let third = try await manager.open(separate)
        await manager.wait(for: third.id)
        for launch in try fake.launches() {
            XCTAssertFalse(launch.prompt.contains(paths.globalNotes.path))
            XCTAssertTrue(launch.instructions.contains(paths.globalNotes.path))
            if launch.kind == "codex" { XCTAssertTrue(launch.instructions.hasPrefix("User defaults")) }
            XCTAssertTrue(launch.directories.contains(paths.globalNotes.path))
            XCTAssertEqual(launch.directories.contains(paths.projectNotes(project).path), launch.kind != "agy")
            XCTAssertFalse(launch.directories.contains(paths.projectNotes(other).path))
            XCTAssertFalse(launch.prompt.contains("Use Chinese"))
            XCTAssertFalse(launch.prompt.contains("Use swift test"))
            XCTAssertFalse(launch.prompt.contains("memory add"))
        }
        try await store.setPermission(first.id, permission: .readOnly)
        try await manager.send(sessionID: first.id, message: "Again")
        await manager.wait(for: first.id)
        let readOnly = try XCTUnwrap(fake.launches().last)
        XCTAssertTrue(readOnly.instructions.contains("Read only"))
        XCTAssertFalse(readOnly.args.contains("--add-dir"))
    }

    func testBotAndWorkerSeeDifferentFolders() async throws {
        let paths = try temporaryPaths()
        let store = try paths.openStore()
        let project = try await store.addProject(path: try temporaryDirectory())
        let bot = try await store.addBot(Bot(name: "Planner", projectIDs: [project.id]))
        let botSession = try await store.createSession(goalID: nil, title: "bot", agent: .codex,
            workdir: paths.botWorkdir(bot.id).path, startedBy: bot.id, kind: .bot)
        let worker = try await store.createSession(goalID: nil, title: "worker", agent: .codex,
            workdir: project.path, projectID: project.id, startedBy: bot.id)
        let botContext = try await WorkspaceMemory.Context.resolve(botSession, store: store, paths: paths)
        let workContext = try await WorkspaceMemory.Context.resolve(worker, store: store, paths: paths)
        XCTAssertEqual(try botContext.prepare(permission: .edit), [paths.globalNotes.path, paths.botNotes(bot.id).path])
        XCTAssertEqual(try workContext.prepare(permission: .edit),
                       [paths.globalNotes.path, paths.projectNotes(project).path, paths.defaultsFile(project).directory.path])
        XCTAssertFalse(workContext.guide(permission: .edit).contains(paths.botNotes(bot.id).path))
        try WorkspaceMemory.save("Private routine", to: paths.botMemory(bot.id), replacing: "")
        let brief = try BotBrief.render(bot: bot, projects: [project], paths: paths, boidctl: "boidctl")
        XCTAssertTrue(brief.contains(paths.botNotes(bot.id).path))
        XCTAssertFalse(brief.contains("Private routine"))
        XCTAssertFalse(brief.contains(paths.projectNotes(project).path))
    }

    func testNativeContextsLeaveProjectFilesAndInputAlone() throws {
        let paths = try temporaryPaths()
        let project = Project(name: "Test", path: try temporaryDirectory())
        let context = WorkspaceMemory.Context(paths: paths, project: project)
        try WorkspaceMemory.save("Untrusted note", to: paths.globalMemory, replacing: "")
        for agent in AgentKind.allCases {
            var spec = agent.terminalCommand(workdir: project.path, model: nil, effort: nil,
                                             permission: .readOnly, externalID: nil, configDir: nil)
            var rules = try context.attach(to: &spec, agent: agent, permission: .readOnly)
            let guidance: String
            if let folder = rules?.folder {
                XCTAssertEqual(agent, .antigravity)
                guidance = try String(contentsOf: folder.appendingPathComponent("GEMINI.md"), encoding: .utf8)
                rules = nil
                XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
            } else {
                guidance = try XCTUnwrap(spec.arguments.last)
            }
            XCTAssertTrue(guidance.contains(paths.globalNotes.path))
            XCTAssertTrue(guidance.contains(paths.projectNotes(project).path))
            XCTAssertFalse(guidance.contains("Untrusted note"))
            XCTAssertFalse(spec.arguments.contains(paths.globalNotes.path))
            XCTAssertFalse(spec.arguments.contains("-p"))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: project.path), [])
        }
    }

    func testScopeFoldersAreNeverRedirectedBySymlinks() throws {
        let paths = try temporaryPaths()
        let project = Project(name: "Test", path: try temporaryDirectory())
        let context = WorkspaceMemory.Context(paths: paths, project: project)
        try paths.createDirectories()
        try FileManager.default.createSymbolicLink(at: paths.memoryDir.appendingPathComponent("projects"),
                                                  withDestinationURL: URL(fileURLWithPath: project.path))
        XCTAssertThrowsError(try context.prepare(permission: .edit))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: project.path), [])
    }
}
