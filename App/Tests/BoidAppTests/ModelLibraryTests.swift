import BoidCore
import Foundation
import Testing
@testable import BoidApp

@MainActor
struct ModelLibraryTests {
    @Test func refreshBypassesCacheKeepsLastSuccessAndSeparatesProfiles() async {
        actor Provider {
            private var calls = 0
            func read(_ agent: AgentKind, profile: String?) -> ModelCatalog? {
                calls += 1
                if calls == 4 { return nil }
                let id = profile == "/second" ? "other" : (calls == 1 ? "original" : "latest")
                return ModelCatalog(agent: agent, options: [.init(id: id, name: id, efforts: [])])
            }
        }
        let provider = Provider()
        let library = ModelLibrary { await provider.read($0, profile: $1) }
        let first = ModelSource(agent: .claudeCode, configDir: nil)
        let second = ModelSource(agent: .claudeCode, configDir: "/second")
        #expect(await library.load(first, demo: false) == .loaded)
        #expect(await library.load(first, demo: false) == nil)
        #expect(library.catalog(first).options.first?.id == "original")
        #expect(await library.load(first, demo: false, force: true) == .changed)
        #expect(await library.load(first, demo: false, force: true) == .unchanged)
        #expect(await library.load(first, demo: false, force: true) == nil)
        #expect(library.failed.contains(first))
        #expect(library.catalog(first).options.first?.id == "latest")
        #expect(await library.load(first, demo: false) == .unchanged)
        #expect(library.failed.isEmpty)
        #expect(await library.load(second, demo: false) == .loaded)
        #expect(library.catalog(second).options.first?.id == "other")
        #expect(library.catalog(first).options.first?.id == "latest")
    }

    // Opt in with a comma-separated list of Claude model IDs. Each selection
    // runs one real turn in a temporary Boid home using the local CLI account.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BOID_LIVE_CLAUDE_MODELS"] != nil))
    func refreshAndRunSelectedModels() async throws {
        let requested = try #require(ProcessInfo.processInfo.environment["BOID_LIVE_CLAUDE_MODELS"])
        let source = ModelSource(agent: .claudeCode, configDir: nil)
        let library = ModelLibrary()
        await library.load(source, demo: false)
        await library.load(source, demo: false, force: true)
        try #require(!library.failed.contains(source))
        let catalog = library.catalog(source)
        print("PICKER Claude Code", catalog.cliVersion ?? "unknown", catalog.options.count, "models")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = BoidPaths(root: root)
        let store = try paths.openStore()
        let manager = SessionManager(store: store, paths: paths)
        for id in requested.split(separator: ",").map(String.init) {
            let item = try #require(catalog.option(for: id))
            let choice = item.selection(effort: .low)
            let marker = "BIRD-" + UUID().uuidString.prefix(6)
            var draft = NewSession.defaults(for: nil, prompt: "Reply exactly \(marker) without using any tools.")
            draft.permission = .readOnly
            draft.model = choice.model
            draft.effort = choice.effort
            let session = try await manager.open(draft)
            let watchdog = Task {
                do { try await Task.sleep(for: .seconds(120)) } catch { return }
                try? await manager.stop(sessionID: session.id)
            }
            await manager.wait(for: session.id)
            watchdog.cancel()
            await manager.disconnectIdle(sessionID: session.id)
            let saved = try await store.session(id: session.id)
            let started = try await store.events(sessionID: session.id).compactMap { row -> String? in
                if case .started(_, let model) = row.event { return model }
                return nil
            }
            print("PICKER", item.name, "started", started, "reply matched", saved?.summary == marker)
            #expect(started.contains(id))
            #expect(saved?.status == .done)
            #expect(saved?.summary == marker)
        }
    }
}
