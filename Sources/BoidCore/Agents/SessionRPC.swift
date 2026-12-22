import Foundation

/// Both app-server and ACP support a single outstanding client request for
/// each step of setup. Server requests have their own ID space.
final class SessionRPC {
    private var sequence = 0
    private var pending: [Int: String] = [:]

    var hasOutstandingPrompts: Bool { pending.values.contains("session/prompt") }

    func request(_ method: String, _ params: WireObject, on session: NativeSession, prompt: Bool = false) throws {
        // ACP steering issues another session/prompt before the previous one
        // completes. The two responses can arrive in either order.
        guard pending.isEmpty || (method == "session/prompt" && hasOutstandingPrompts) else {
            throw ProtocolFailure("Unexpected concurrent request: \(method)")
        }
        sequence += 1
        pending[sequence] = method
        try session.send(["jsonrpc": "2.0", "id": sequence, "method": method, "params": params],
                         submitsPrompt: prompt)
    }

    func response(_ frame: WireObject) throws -> (String, WireObject)? {
        guard frame["method"] == nil, let id = frame["id"] as? Int,
              let method = pending.removeValue(forKey: id) else { return nil }
        if let error = frame["error"] as? WireObject {
            throw ProtocolFailure(error["message"] as? String ?? "\(method) failed.")
        }
        guard let result = frame["result"] as? WireObject else {
            throw ProtocolFailure("Invalid response to \(method).")
        }
        return (method, result)
    }

    /// Never grant an escalation merely because the provider asks for it.
    func decline(_ method: String, id: Any, on session: NativeSession) throws {
        let result: WireObject
        switch method {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
            result = ["decision": "decline"]
        case "item/permissions/requestApproval":
            result = ["permissions": WireObject(), "scope": "turn"]
        case "session/request_permission":
            result = ["outcome": ["outcome": "cancelled"]]
        default:
            try session.send(["jsonrpc": "2.0", "id": id, "error": [
                "code": -32601, "message": "Client method unavailable: \(method)"
            ] as WireObject])
            session.emit(.notice("Unsupported agent request: \(method)"))
            return
        }
        try session.send(["jsonrpc": "2.0", "id": id, "result": result])
        session.emit(.notice("Interactive approval required. Open Terminal to continue."))
    }
}

extension TokenUsage {
    static func native(_ data: WireObject) -> TokenUsage {
        TokenUsage(inputTokens: JSONLine.int(data["inputTokens"]),
                   outputTokens: JSONLine.int(data["outputTokens"]),
                   cachedInputTokens: JSONLine.int(data["cachedInputTokens"] ?? data["cachedReadTokens"]),
                   cacheWriteInputTokens: JSONLine.int(data["cacheWriteInputTokens"] ?? data["cachedWriteTokens"]),
                   reasoningOutputTokens: JSONLine.int(data["reasoningOutputTokens"] ?? data["thoughtTokens"]))
    }
}
