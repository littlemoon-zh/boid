import XCTest
@testable import BoidCore

final class ProjectConfigTests: XCTestCase {
    private func command(_ paths: BoidPaths, _ context: [String: String], _ args: [String],
                         success: Bool = true, line: UInt = #line) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: FakeCLI.boidctl)
        process.environment = context.merging(["BOID_HOME": paths.root.path]) { _, new in new }
        process.arguments = ["project"] + args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let result = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, success ? 0 : 1, String(decoding: result, as: UTF8.self), line: line)
        return result
    }

    func testWorkerChangesDefaultsOnlyForFutureSessions() async throws {
        let paths = BoidPaths(root: URL(fileURLWithPath: try temporaryDirectory()))
        let store = try paths.openStore()
        let project = try await store.addProject(path: try temporaryDirectory(), defaultModel: "opus")
        let fake = try FakeCLI()
        let manager = SessionManager(store: store, paths: paths, boidctl: FakeCLI.boidctl)
        await manager.setBaseEnvironment(fake.environment(["FAKEAGENT_RUN":
            "\"$BOIDCTL\" project set --agent codex --model fixture --effort high"]))
        let first = try await manager.open(.defaults(for: project, prompt: "Configure [[fake:run]]"))
        await manager.wait(for: first.id)
        let launch = try XCTUnwrap(fake.launches().first)
        XCTAssertTrue(launch.args.contains(paths.defaultsFile(project).directory.path))
        XCTAssertFalse(launch.args.contains(paths.root.path))
        XCTAssertTrue(launch.instructions.contains("project config"))
        let context = ["BOID_SESSION_ID": first.id]
        let settings = try JSONDecoder().decode(Project.self, from: command(paths, context, ["config"]))
        XCTAssertEqual(settings.defaultAgent, .codex)
        XCTAssertEqual(settings.defaultModel, "fixture")
        XCTAssertEqual(settings.defaultEffort, .high)
        XCTAssertEqual(settings.defaultPermission, project.defaultPermission)
        XCTAssertEqual(settings.defaultIsolation, project.defaultIsolation)
        let next = try await manager.open(.defaults(for: settings, prompt: "New task"))
        await manager.wait(for: next.id)
        XCTAssertEqual(next.agent, .codex)
        XCTAssertEqual(next.model, "fixture")
        let unchanged = try await store.session(id: first.id)
        XCTAssertEqual(unchanged?.agent, .claudeCode)
        XCTAssertEqual(unchanged?.model, "opus")
        let stale = try await store.updateProject(project, replacing: project)
        XCTAssertFalse(stale)
        let other = try await store.addProject(path: try temporaryDirectory())
        _ = try command(paths, context, ["set", "--project", other.id, "--effort", "low"], success: false)
        try await store.setPermission(first.id, permission: .readOnly)
        _ = try command(paths, context, ["set", "--effort", "low"], success: false)
        let current = try await store.project(id: project.id)
        XCTAssertEqual(current, settings)
    }

    func testEditableFileAndAppShareOnlyAgentModelAndEffort() async throws {
        let paths = BoidPaths(root: URL(fileURLWithPath: try temporaryDirectory()))
        let store = try paths.openStore()
        let project = try await store.addProject(path: try temporaryDirectory(), defaultPermission: .readOnly)
        let file = paths.defaultsFile(project)
        let context = WorkspaceMemory.Context(paths: paths, project: project)
        XCTAssertEqual(try context.prepare(permission: .readOnly), [])
        XCTAssertTrue(try context.prepare(permission: .edit).contains(file.directory.path))
        let json = #"{"agent":"codex","model":"fixture","effort":"high","defaultPermission":"full","path":"/"}"#
        try json.write(to: file.url, atomically: true, encoding: .utf8)
        let projects = try await store.projects()
        let current = try XCTUnwrap(projects.first)
        XCTAssertEqual(current.defaultAgent, .codex)
        XCTAssertEqual(current.defaultModel, "fixture")
        XCTAssertEqual(current.defaultEffort, .high)
        XCTAssertEqual(current.defaultPermission, .readOnly)
        XCTAssertEqual(current.path, project.path)
        var updated = current
        updated.defaultEffort = .low
        try await store.updateProject(updated)
        XCTAssertEqual(try file.read()?.effort, .low)
        let checked = try await paths.openStore().project(named: project.path)
        XCTAssertEqual(checked, updated)
        try Data("{".utf8).write(to: file.url)
        XCTAssertThrowsError(try file.read())
        let visible = try await store.projects()
        XCTAssertEqual(visible.count, 1)
        try FileManager.default.removeItem(at: file.url)
        let restored = try await store.project(id: project.id)
        XCTAssertEqual(restored?.defaultAgent, project.defaultAgent)
    }

    func testBotScopeResetsAndValidation() async throws {
        let paths = BoidPaths(root: URL(fileURLWithPath: try temporaryDirectory()))
        let store = try paths.openStore()
        let project = try await store.addProject(path: try temporaryDirectory(), defaultModel: "opus", defaultEffort: .max)
        let other = try await store.addProject(path: try temporaryDirectory())
        let bot = try await store.addBot(Bot(name: "Planner", projectIDs: [project.id]))
        let context = ["BOID_BOT_ID": bot.id]
        let set = ["set", "--project", project.id]
        _ = try command(paths, context, ["config", "--project", other.id], success: false)
        _ = try command(paths, context, ["set", "--project", other.id, "--model", "test"], success: false)
        for options in [[], ["--permission", "full"], ["--effort", "unknown"], ["--model"],
                        ["--agent", "codex", "--agent", "claude"]] {
            _ = try command(paths, context, set + options, success: false)
        }
        let reset = try command(paths, context, set + ["--agent", "codex", "--effort", "default"])
        let changed = try JSONDecoder().decode(Project.self, from: reset)
        XCTAssertNil(changed.defaultModel)
        XCTAssertNil(changed.defaultEffort)
        XCTAssertEqual(changed.defaultAgent, .codex)
        XCTAssertEqual(changed.defaultPermission, project.defaultPermission)
    }
}
