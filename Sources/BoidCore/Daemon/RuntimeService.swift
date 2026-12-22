import Foundation

/// The UI can go away without taking the provider pipes, queue, or bot observer
/// with it. The same service also runs in-process against the isolated demo DB.
public actor RuntimeService {
    private let manager: SessionManager
    private let engine: BotEngine
    private let paths: BoidPaths
    private let instance = UUID()
    private let build: String
    private var revision = UUID()
    private var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var observers: [Task<Void, Never>] = []
    private var activity = ContinuousClock.now
    private var lastContact = ContinuousClock.now
    private var newerBuild = false
    private var writes = 0
    private var retiring = false

    public init(paths: BoidPaths, manager: SessionManager, engine: BotEngine, build: String = "dev") {
        self.paths = paths
        self.manager = manager
        self.engine = engine
        self.build = build
    }

    public func start() async {
        guard observers.isEmpty else { return }
        await engine.start()
        for stream in [manager.changes, engine.changes] {
            observers.append(Task { [weak self] in
                for await _ in stream { await self?.changed() }
            })
        }
    }

    func stop() async {
        observers.forEach { $0.cancel() }
        observers.removeAll()
        await engine.stop()
        changed()
    }

    private func changed() {
        activity = .now
        revision = UUID()
        let pending = waiting
        waiting.removeAll()
        for item in pending.values { item.resume() }
    }

    private func wake(_ id: UUID) {
        waiting.removeValue(forKey: id)?.resume()
    }

    private func snapshot(after previous: UUID?, clientBuild: String) async -> RuntimeSnapshot {
        if let next = Int(clientBuild), let own = Int(build), next > own { newerBuild = true }
        if previous == revision {
            let id = UUID()
            await withCheckedContinuation { continuation in
                waiting[id] = continuation
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    await self?.wake(id)
                }
            }
        }
        let current = revision
        let (started, processes) = await manager.runningState()
        return RuntimeSnapshot(instance: instance, build: build, revision: current, started: started,
                               pending: await engine.pendingDeliveries(), processes: processes)
    }

    /// Only retire at a quiet boundary. An updated UI can use the previous
    /// compatible service until the last active task and its bot report finish.
    func tick() async -> Bool {
        if await manager.startQueued() > 0 { changed() }
        guard (newerBuild || lastContact.duration(to: .now) > .seconds(120)),
              activity.duration(to: .now) > .seconds(5) else { return false }
        let before = revision
        guard await manager.runningSessionIDs.isEmpty, await engine.pendingDeliveries().isEmpty,
              writes == 0, before == revision else { return false }
        retiring = true
        return true
    }

    public func perform(_ command: RuntimeCommand) async throws -> RuntimeResponse {
        guard !retiring else { return .notReady }
        lastContact = .now
        switch command {
        case .watch(let previous, let version):
            return .snapshot(await snapshot(after: previous, clientBuild: version))
        case .commands(let id):
            return .commands(await manager.availableCommands(id))
        default: break
        }
        writes += 1
        defer {
            writes -= 1
            changed()
        }
        switch command {
        case .watch, .commands: preconditionFailure()
        case .disconnectIdle(let id): await manager.disconnectIdle(sessionID: id)
        case .open(let draft, let id):
            return .session(try await manager.open(draft, worktreesDir: paths.worktreesDir, sessionID: id))
        case .send(let id, let text): try await manager.send(sessionID: id, message: text)
        case .steer(let id, let text): try await manager.steer(sessionID: id, message: text)
        case .enqueue(let id, let text): try await manager.enqueue(sessionID: id, message: text)
        case .remove(let input): try await manager.removeQueued(input)
        case .resume(let id): try await manager.resumeQueue(sessionID: id)
        case .stop(let id): try await manager.stop(sessionID: id)
        case .createBot(let bot): return .bot(try await engine.createBot(bot))
        case .messageBot(let id, let text, let steer):
            if steer { try await engine.steer(botID: id, text: text) }
            else { try await engine.send(botID: id, text: text) }
        }
        return .ok
    }
}

public actor DaemonHost {
    private var service: RuntimeService?

    public init() {}

    public func serve(paths: BoidPaths, boidctl: String, build: String) async throws {
        let socket = try LocalSocket(root: paths.root)
        try socket.listen { [weak self] request in
            await self?.handle(request) ?? Data()
        }
        defer { socket.close() }
        let store = try paths.openStore()
        try await store.installRuntime(id: UUID().uuidString)
        let manager = SessionManager(store: store, paths: paths, boidctl: boidctl)
        let engine = BotEngine(store: store, manager: manager, paths: paths, boidctl: boidctl)
        let runtime = RuntimeService(paths: paths, manager: manager, engine: engine, build: build)
        await runtime.start()
        service = runtime
        while !Task.isCancelled {
            if await runtime.tick() { break }
            do { try await Task.sleep(for: .seconds(1)) } catch { break }
        }
        service = nil
        await runtime.stop()
    }

    private func handle(_ bytes: Data) async -> Data {
        let response: RuntimeResponse
        do {
            let request = try JSONDecoder().decode(RuntimeRequest.self, from: bytes)
            guard request.version == 1 else { throw RuntimeFailure("Incompatible Boid service. Finish running tasks and restart.") }
            response = try await service?.perform(request.command) ?? .notReady
        } catch {
            response = .failed(String(describing: error))
        }
        return (try? JSONEncoder().encode(response)) ?? Data()
    }
}
