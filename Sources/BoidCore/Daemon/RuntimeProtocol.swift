import Foundation

/// The store is the durable transcript. Only ephemeral state and commands cross
/// this boundary. A revision belongs to one process and is never a replay cursor.
public struct RuntimeSnapshot: Codable, Sendable {
    public let instance: UUID
    public let build: String
    public let revision: UUID
    public let started: [String: Date]
    public let pending: [String: Set<Int64>]
    public let processes: [String: Int32]
}

public enum RuntimeCommand: Codable, Sendable {
    case watch(after: UUID?, build: String)
    case commands(String)
    case disconnectIdle(String)
    case open(NewSession, UUID)
    case send(String, String)
    case enqueue(String, String)
    case remove(QueuedInput)
    case resume(String)
    case steer(String, String)
    case stop(String)
    case createBot(Bot)
    case messageBot(String, String, steer: Bool)
}

struct RuntimeRequest: Codable, Sendable {
    let version: Int
    let command: RuntimeCommand
}

public enum RuntimeResponse: Codable, Sendable {
    case ok
    case snapshot(RuntimeSnapshot)
    case commands([AgentCommand]?)
    case session(Session)
    case bot(Bot)
    case notReady
    case failed(String)
}

public struct RuntimeFailure: Error, CustomStringConvertible, LocalizedError, Sendable {
    public let description: String
    public init(_ message: String) { description = message }
    public var errorDescription: String? { description }
}

/// No fallback to a second local SessionManager. After a write, a lost reply
/// is ambiguous. Only failed connects and explicit pre-dispatch refusals retry.
public actor RuntimeClient {
    private let socket: LocalSocket?
    private let embedded: RuntimeService?
    private let launch: (@Sendable () async throws -> Void)?
    private var startup: Task<Void, Error>?

    public init(root: URL, launch: (@Sendable () async throws -> Void)? = nil) throws {
        self.socket = try LocalSocket(root: root)
        self.launch = launch
        self.embedded = nil
    }

    /// Demo mode must never start a background service with real credentials.
    public init(demo: RuntimeService) {
        self.embedded = demo
        self.launch = nil
        self.socket = nil
    }

    private func connect() async throws {
        if let startup { return try await startup.value }
        guard let launch, let socket else { throw LocalSocketError.unavailable }
        let task = Task {
            try await launch()
            let ping = try JSONEncoder().encode(RuntimeRequest(version: 1, command: .watch(after: nil, build: "")))
            for _ in 0..<80 {
                try await Task.sleep(for: .milliseconds(100))
                do {
                    let data = try await socket.request(ping)
                    switch try JSONDecoder().decode(RuntimeResponse.self, from: data) {
                    case .notReady: continue
                    case .failed(let detail): throw RuntimeFailure(detail)
                    default: return
                    }
                } catch LocalSocketError.unavailable { continue }
            }
            throw RuntimeFailure("Boid could not start its background service. Reopen the app to retry.")
        }
        startup = task
        defer { startup = nil }
        try await task.value
    }

    @discardableResult
    public func perform(_ command: RuntimeCommand) async throws -> RuntimeResponse {
        let reply: RuntimeResponse
        if let embedded {
            reply = try await embedded.perform(command)
        } else if let socket {
            let data = try JSONEncoder().encode(RuntimeRequest(version: 1, command: command))
            var connected = false
            var attempts = 0
            while true {
                do {
                    let bytes = try await socket.request(data, timeout: 30)
                    let result = try JSONDecoder().decode(RuntimeResponse.self, from: bytes)
                    if case .notReady = result {
                        guard attempts < 60 else { throw RuntimeFailure("Boid is still starting.") }
                        attempts += 1
                        try await Task.sleep(for: .milliseconds(100))
                        continue
                    }
                    reply = result
                    break
                } catch LocalSocketError.unavailable where !connected {
                    connected = true
                    try await connect()
                }
            }
        } else { throw LocalSocketError.unavailable }
        if case .failed(let message) = reply { throw RuntimeFailure(message) }
        return reply
    }

    public func snapshot(after: UUID? = nil, build: String = "") async throws -> RuntimeSnapshot {
        guard case .snapshot(let state) = try await perform(.watch(after: after, build: build)) else {
            throw RuntimeFailure("Invalid response from the Boid service.")
        }
        return state
    }
}
