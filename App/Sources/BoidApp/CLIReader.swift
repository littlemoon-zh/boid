#if os(macOS)
import BoidCore
import Darwin
import Foundation

/// Metadata requests never include a model prompt. Parse only the intended
/// response and keep account information out of the app's persistent store.
enum CLIReader {
    private enum Query: Sendable {
        case plan
        case models(configDir: String?)
    }

    static func plan(_ agent: AgentKind) async -> PlanUsage? {
        guard let data = await read(agent, query: .plan) else { return nil }
        return PlanUsage.parse(data, agent: agent)
    }

    static func models(_ agent: AgentKind, configDir: String?) async -> ModelCatalog? {
        guard let data = await read(agent, query: .models(configDir: configDir)) else { return nil }
        return ModelCatalog.parse(data, agent: agent)
    }

    private static func read(_ agent: AgentKind, query: Query) async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: try? run(agent, query: query))
            }
        }
    }

    private static func run(_ agent: AgentKind, query: Query) throws -> Data? {
        let listing: Bool
        switch query {
        case .plan: listing = false
        case .models: listing = true
        }
        let process = Process()
        let output = Pipe()
        let input = Pipe()
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        process.environment = ShellEnvironment.current
        if case .models(let configDir?) = query {
            switch agent {
            case .codex: process.environment?["CODEX_HOME"] = configDir
            case .claudeCode: process.environment?["CLAUDE_CONFIG_DIR"] = configDir
            case .antigravity: break
            }
        }
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = agent == .antigravity ? FileHandle.nullDevice : input
        let initialize: String
        let request: String
        switch agent {
        case .claudeCode:
            process.arguments = ["claude", "-p", "--input-format", "stream-json", "--output-format", "stream-json",
                                 "--verbose", "--no-session-persistence", "--strict-mcp-config",
                                 "--setting-sources", "user", "--tools", "", "--settings", #"{"disableAllHooks":true}"#]
            if !listing { process.arguments?.append("--disable-slash-commands") }
            process.environment?["CLAUDE_CODE_SAFE_MODE"] = "1"
            initialize = #"{"type":"control_request","request_id":"init","request":{"subtype":"initialize"}}"#
            request = #"{"type":"control_request","request_id":"usage","request":{"subtype":"get_usage","skip_behaviors":true}}"#
        case .codex:
            process.arguments = ["codex", "app-server", "--listen", "stdio://"]
            initialize = #"{"method":"initialize","id":1,"params":{"clientInfo":{"name":"boid","title":"boid","version":"1"}}}"#
            let call = listing
                ? #"{"method":"model/list","id":2,"params":{"limit":100,"includeHidden":false}}"#
                : #"{"method":"account/rateLimits/read","id":2,"params":{}}"#
            request = #"{"method":"initialized"}"# + "\n" + call
        case .antigravity:
            process.arguments = listing ? ["agy", "models"] : ["agy", "usage", "--json"]
            initialize = ""
            request = ""
        }

        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        defer {
            try? writer.close()
            try? reader.close()
            if process.isRunning {
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
        }
        if !initialize.isEmpty { try writer.write(contentsOf: Data((initialize + "\n").utf8)) }

        // Both stdio protocols require the connection to stay open through the reply.
        let deadline = ProcessInfo.processInfo.systemUptime + 18
        var pending = Data()
        var bytes = 0
        var initialized = false
        var models: [[String: Any]] = []
        var cursors = Set<String>()
        while bytes < 2_000_000 && ProcessInfo.processInfo.systemUptime < deadline {
            var descriptor = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let result = poll(&descriptor, 1, 500)
            if result == 0 || (result < 0 && errno == EINTR) { continue }
            guard result > 0 else { return nil }
            let chunk = reader.availableData
            if chunk.isEmpty { return agent == .antigravity ? pending : nil }
            bytes += chunk.count
            pending.append(chunk)
            if agent == .antigravity { continue }
            while let end = pending.firstIndex(of: 10) {
                let line = Data(pending[..<end])
                pending.removeSubrange(...end)
                guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                let response = json["response"] as? [String: Any]
                let id = response?["request_id"] as? String
                if !initialized && (json["id"] as? Int == 1 || id == "init") {
                    guard json["error"] == nil && response?["subtype"] as? String != "error" else { return nil }
                    if listing && agent == .claudeCode { return line }
                    initialized = true
                    try writer.write(contentsOf: Data((request + "\n").utf8))
                } else if initialized && (json["id"] as? Int == 2 || id == "usage") {
                    guard listing && agent == .codex else { return line }
                    guard let result = json["result"] as? [String: Any],
                          let rows = result["data"] as? [[String: Any]] else { return nil }
                    models.append(contentsOf: rows)
                    guard let cursor = result["nextCursor"] as? String, !cursor.isEmpty else {
                        return try JSONSerialization.data(withJSONObject: ["result": ["data": models]])
                    }
                    guard cursors.insert(cursor).inserted else { return nil }
                    let params: [String: Any] = ["cursor": cursor, "limit": 100, "includeHidden": false]
                    var page = try JSONSerialization.data(withJSONObject: ["method": "model/list", "params": params, "id": 2])
                    page.append(10)
                    try writer.write(contentsOf: page)
                }
            }
        }
        return nil
    }
}
#endif
