#if os(macOS)
import BoidCore
import Darwin
import Foundation

/// Metadata requests never include a model prompt. Parse only the intended
/// response and keep account information out of the app's persistent store.
enum CLIReader {
    private enum Query: Sendable {
        case plan(configDir: String?)
        case models(configDir: String?)
        case instructions(configDir: String?, cwd: String)
        case commands(configDir: String?, cwd: String)
    }

    static func plan(_ agent: AgentKind, configDir: String? = nil) async -> PlanUsage? {
        guard let data = await read(agent, query: .plan(configDir: configDir)) else { return nil }
        return PlanUsage.parse(data, agent: agent)
    }

    static func models(_ agent: AgentKind, configDir: String?) async -> ModelCatalog? {
        guard let data = await read(agent, query: .models(configDir: configDir)) else { return nil }
        // Read notices after initialize, when Claude has refreshed this profile.
        // A missing or incompatible local cache must not hide live options.
        let cache = agent == .claudeCode ? claudeModelCache(configDir: configDir) : nil
        return ModelCatalog.parse(data, agent: agent, claudeModelCache: cache)
    }

    private static func claudeModelCache(configDir: String?) -> Data? {
        let directory = configDir ?? ShellEnvironment.current["CLAUDE_CONFIG_DIR"]
        let root = directory.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser
        let url = root.appendingPathComponent(".claude.json")
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, let size = info.fileSize, size <= 4_000_000 else { return nil }
        return try? Data(contentsOf: url)
    }

    static func commands(_ agent: AgentKind, configDir: String?, cwd: String) async -> [AgentCommand]? {
        guard let data = await read(agent, query: .commands(configDir: configDir, cwd: cwd)) else { return nil }
        return AgentCommand.parse(data, agent: agent)
    }

    /// A command-line override replaces Codex's developer instructions. Read the
    /// effective value for this folder and account so the terminal can append.
    static func codexInstructions(configDir: String?, cwd: String) async -> String? {
        guard let data = await read(.codex, query: .instructions(configDir: configDir, cwd: cwd)),
              let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = reply["result"] as? [String: Any],
              let config = result["config"] as? [String: Any] else { return nil }
        return config["developer_instructions"] as? String ?? ""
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
        var commandFolder: String?
        switch query {
        case .plan, .instructions: listing = false
        case .models: listing = true
        case .commands(_, let cwd):
            listing = false
            commandFolder = cwd
        }
        let process = Process()
        let output = Pipe()
        let input = Pipe()
        process.currentDirectoryURL = commandFolder.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        var profile: [String: String] = [:]
        switch query {
        case .instructions(let configDir?, _), .models(let configDir?), .commands(let configDir?, _), .plan(let configDir?):
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: configDir, isDirectory: &directory), directory.boolValue else { return nil }
            switch agent {
            case .codex: profile["CODEX_HOME"] = configDir
            case .claudeCode: profile["CLAUDE_CONFIG_DIR"] = configDir
            case .antigravity: break
            }
        default: break
        }
        process.environment = ShellEnvironment.applying(profile, to: ShellEnvironment.current)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let plainOutput = agent == .antigravity && commandFolder == nil
        process.standardInput = plainOutput ? FileHandle.nullDevice : input
        let initialize: String
        let request: String
        switch agent {
        case .claudeCode:
            process.arguments = ["claude", "--input-format", "stream-json", "--output-format", "stream-json",
                                 "--verbose", "--no-session-persistence", "--strict-mcp-config",
                                 "--settings", #"{"disableAllHooks":true}"#]
            // Safe mode deliberately hides skills. Only the explicit command
            // lookup uses the real project scope. Never run hooks or MCP servers.
            if commandFolder == nil {
                process.arguments? += ["--setting-sources", "user", "--tools", ""]
                if !listing { process.arguments?.append("--disable-slash-commands") }
                process.environment?["CLAUDE_CODE_SAFE_MODE"] = "1"
            }
            initialize = #"{"type":"control_request","request_id":"init","request":{"subtype":"initialize"}}"#
            request = #"{"type":"control_request","request_id":"usage","request":{"subtype":"get_usage","skip_behaviors":true}}"#
        case .codex:
            process.arguments = ["codex", "app-server", "--listen", "stdio://"]
            initialize = #"{"method":"initialize","id":1,"params":{"clientInfo":{"name":"boid","title":"boid","version":"1"}}}"#
            let call: String
            if let commandFolder {
                let data = try JSONSerialization.data(withJSONObject: [
                    "method": "skills/list", "id": 2, "params": ["cwds": [commandFolder], "forceReload": true],
                ] as [String: Any])
                call = String(decoding: data, as: UTF8.self)
            } else if case .instructions(_, let cwd) = query {
                let data = try JSONSerialization.data(withJSONObject: [
                    "method": "config/read", "id": 2, "params": ["cwd": cwd],
                ])
                call = String(decoding: data, as: UTF8.self)
            } else {
                call = listing
                    ? #"{"method":"model/list","id":2,"params":{"limit":100,"includeHidden":false}}"#
                    : #"{"method":"account/rateLimits/read","id":2,"params":{}}"#
            }
            request = #"{"method":"initialized"}"# + "\n" + call
        case .antigravity:
            if let commandFolder {
                process.arguments = ["agy", "acp"]
                initialize = #"{"jsonrpc":"2.0","method":"initialize","id":1,"params":{"protocolVersion":1,"clientCapabilities":{},"clientInfo":{"name":"boid","version":"1"}}}"#
                let data = try JSONSerialization.data(withJSONObject: [
                    "jsonrpc": "2.0", "method": "session/new", "id": 2,
                    "params": ["cwd": commandFolder, "mcpServers": [String]()],
                ] as [String: Any])
                request = String(decoding: data, as: UTF8.self)
            } else {
                process.arguments = listing ? ["agy", "models"] : ["agy", "usage", "--json"]
                initialize = ""
                request = ""
            }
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
        let timeout: TimeInterval
        if case .instructions = query { timeout = 3 } else { timeout = 18 }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var pending = Data()
        var bytes = 0
        var initialized = false
        var acpSession: String?
        var acpCommands: Data?
        var models: [[String: Any]] = []
        var cursors = Set<String>()
        while bytes < 2_000_000 && ProcessInfo.processInfo.systemUptime < deadline {
            var descriptor = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let result = poll(&descriptor, 1, 500)
            if result == 0 || (result < 0 && errno == EINTR) { continue }
            guard result > 0 else { return nil }
            let chunk = reader.availableData
            if chunk.isEmpty { return plainOutput ? pending : nil }
            bytes += chunk.count
            pending.append(chunk)
            if plainOutput { continue }
            while let end = pending.firstIndex(of: 10) {
                let line = Data(pending[..<end])
                pending.removeSubrange(...end)
                guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                let response = json["response"] as? [String: Any]
                let id = response?["request_id"] as? String
                if !initialized && (json["id"] as? Int == 1 || id == "init") {
                    guard json["error"] == nil && response?["subtype"] as? String != "error" else { return nil }
                    if (listing || commandFolder != nil) && agent == .claudeCode { return line }
                    initialized = true
                    try writer.write(contentsOf: Data((request + "\n").utf8))
                } else if initialized && agent == .antigravity {
                    // Cold draft only. No session/prompt. Close the empty ACP session
                    // as soon as it publishes its menu, before releasing the process.
                    if json["id"] as? Int == 2 {
                        guard let result = json["result"] as? [String: Any],
                              let sid = result["sessionId"] as? String else { return nil }
                        acpSession = sid
                    } else if json["id"] as? Int == 3 {
                        return acpCommands
                    } else if json["method"] as? String == "session/update",
                              let params = json["params"] as? [String: Any],
                              let sid = params["sessionId"] as? String, sid == acpSession, acpCommands == nil,
                              AgentCommand.parse(line, agent: .antigravity) != nil {
                        acpCommands = line
                        var close = try JSONSerialization.data(withJSONObject: [
                            "jsonrpc": "2.0", "method": "session/close", "id": 3, "params": ["sessionId": sid],
                        ] as [String: Any])
                        close.append(10)
                        try writer.write(contentsOf: close)
                    }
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
