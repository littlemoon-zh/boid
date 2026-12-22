import Foundation

public struct TokenUsage: Codable, Sendable, Equatable {
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var costUSD: Double?
    /// Claude restores this counter on resume. Keep it separate from the per-turn price.
    var cumulativeCostUSD: Double?
    // Input includes reads and writes. Reasoning is already part of output.
    // Optional fields keep pre-metering events decodable without inventing a cache miss.
    public var cachedInputTokens: Int?
    public var cacheWriteInputTokens: Int?
    public var longCacheWriteTokens: Int?
    public var reasoningOutputTokens: Int?
    public var serviceTier: String?

    public init(inputTokens: Int? = nil, outputTokens: Int? = nil, costUSD: Double? = nil,
                cachedInputTokens: Int? = nil, cacheWriteInputTokens: Int? = nil,
                longCacheWriteTokens: Int? = nil, reasoningOutputTokens: Int? = nil, serviceTier: String? = nil) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.costUSD = costUSD
        self.cachedInputTokens = cachedInputTokens
        self.cacheWriteInputTokens = cacheWriteInputTokens
        self.longCacheWriteTokens = longCacheWriteTokens
        self.reasoningOutputTokens = reasoningOutputTokens
        self.serviceTier = serviceTier
    }

    static func codex(_ data: [String: Any]) -> Self {
        let details = data["input_tokens_details"] as? [String: Any]
        let writes = JSONLine.int(data["cache_write_input_tokens"] ?? details?["cache_write_tokens"])
        return Self(inputTokens: JSONLine.int(data["input_tokens"]),
                    outputTokens: JSONLine.int(data["output_tokens"]),
                    cachedInputTokens: JSONLine.int(data["cached_input_tokens"] ?? details?["cached_tokens"]),
                    cacheWriteInputTokens: writes,
                    longCacheWriteTokens: (data["prompt_cache_retention"] as? String) == "12h" ? writes : nil,
                    reasoningOutputTokens: JSONLine.int(data["reasoning_output_tokens"]),
                    serviceTier: data["service_tier"] as? String)
    }

    static func claude(_ data: [String: Any], cost: Double?) -> Self {
        let reads = JSONLine.int(data["cache_read_input_tokens"])
        let split = data["cache_creation"] as? [String: Any]
        let hour = JSONLine.int(split?["ephemeral_1h_input_tokens"])
        let short = JSONLine.int(split?["ephemeral_5m_input_tokens"])
        let writes = JSONLine.int(data["cache_creation_input_tokens"])
            ?? (split == nil ? nil : (short ?? 0) + (hour ?? 0))
        // Anthropic reports the uncached portion separately from both cache buckets.
        let input = JSONLine.int(data["input_tokens"]).map { $0 + (reads ?? 0) + (writes ?? 0) }
        return Self(inputTokens: input, outputTokens: JSONLine.int(data["output_tokens"]), costUSD: cost,
                    cachedInputTokens: reads, cacheWriteInputTokens: writes, longCacheWriteTokens: hour)
    }
}

/// The one event vocabulary that all three CLIs are normalized into.
public enum AgentEvent: Codable, Sendable, Equatable {
    /// The CLI started. `externalID` is its session id when the CLI reports it up front.
    case started(externalID: String?, model: String?)
    /// The CLI reported its session id later in the stream (Antigravity does this).
    case sessionIdentified(String)
    /// A complete piece of assistant text.
    case text(String)
    /// The agent called a tool (shell command, file edit, MCP tool, web search...).
    case toolUse(name: String, detail: String)
    /// An image returned by a tool, saved in the local media directory.
    case image(URL)
    /// A non-fatal warning or error line from the CLI.
    case notice(String)
    /// The run hit a rate limit or quota. `resetsAt` is parsed when the CLI says it.
    case rateLimited(message: String, resetsAt: Date?)
    /// The run finished. `isError` is true when the CLI reports a failed turn.
    case completed(result: String, isError: Bool, usage: TokenUsage?)
    /// An event type boid does not interpret yet. Kept so nothing is silently lost.
    case other(type: String)

    /// Short stable name, stored in the `session_events.kind` column.
    public var kind: String {
        switch self {
        case .started: return "started"
        case .sessionIdentified: return "session_identified"
        case .text: return "text"
        case .toolUse: return "tool_use"
        case .image: return "image"
        case .notice: return "notice"
        case .rateLimited: return "rate_limited"
        case .completed: return "completed"
        case .other: return "other"
        }
    }
}

/// Recognizes quota / rate-limit errors in any CLI's error text.
public enum RateLimitDetector {
    private static let markers = [
        "usage limit", "rate limit", "rate_limit", "ratelimit", "quota",
        "resource_exhausted", "resource exhausted", "too many requests", "429",
    ]

    public static func isRateLimit(_ text: String) -> Bool {
        let lower = text.lowercased()
        return markers.contains { lower.contains($0) }
    }

    /// Claude Code has reported limits as "Claude AI usage limit reached|1733900400".
    /// Returns that epoch as a date when present.
    public static func resetDate(in text: String) -> Date? {
        guard let bar = text.lastIndex(of: "|") else { return nil }
        let digits = text[text.index(after: bar)...].prefix { $0.isNumber }
        guard digits.count >= 9, let epoch = TimeInterval(digits) else { return nil }
        return Date(timeIntervalSince1970: epoch)
    }
}

/// Helpers for reading loosely-typed JSON lines.
enum JSONLine {
    static func object(_ line: String) -> [String: Any]? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func int(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let n = value as? NSNumber { return n.intValue }
        return nil
    }

    static func double(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let n = value as? NSNumber { return n.doubleValue }
        return nil
    }

    static func bool(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        return nil
    }

    /// A one-line, length-capped rendering of a tool input for the board.
    static func summarize(_ value: Any?, limit: Int = 160) -> String {
        let text: String
        switch value {
        case nil:
            text = ""
        case let s as String:
            text = s
        case let dict as [String: Any]:
            // Prefer the most telling field when there is one.
            for key in ["command", "file_path", "path", "pattern", "query", "url", "description", "prompt"] {
                if let s = dict[key] as? String { return clip(s, limit) }
            }
            if let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
               let s = String(data: data, encoding: .utf8) {
                text = s
            } else {
                text = String(describing: dict)
            }
        default:
            text = String(describing: value!)
        }
        return clip(text, limit)
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        let oneLine = text.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        if oneLine.count <= limit { return oneLine }
        return String(oneLine.prefix(limit - 1)) + "…"
    }
}

public extension AgentEvent {
    /// One human-readable line, used by boidctl and the session detail view.
    var displayText: String {
        switch self {
        case .started(let id, let model):
            return "▶︎ started" + (id.map { " session=\($0)" } ?? "") + (model.map { " model=\($0)" } ?? "")
        case .sessionIdentified(let id):
            return "· session=\(id)"
        case .text(let text):
            return "💬 \(text)"
        case .toolUse(let name, let detail):
            return detail.isEmpty ? "🔧 \(name)" : "🔧 \(name) \(detail)"
        case .image(let url): return "Image " + url.path
        case .notice(let message):
            return "⚠︎ \(message)"
        case .rateLimited(let message, let resetsAt):
            return "⏳ rate limited: \(message)" + (resetsAt.map { " (resets \($0))" } ?? "")
        case .completed(let result, let isError, let usage):
            var line = isError ? "✗ failed: \(result)" : "✓ done: \(result)"
            if let usage {
                var parts: [String] = []
                if let i = usage.inputTokens { parts.append("in=\(i)") }
                if let o = usage.outputTokens { parts.append("out=\(o)") }
                if let c = usage.costUSD { parts.append("$" + String(format: "%.4f", c)) }
                if !parts.isEmpty { line += "  [\(parts.joined(separator: " "))]" }
            }
            return line
        case .other(let type):
            return "· \(type)"
        }
    }
}

public extension AgentKind {
    /// The command that reopens a session interactively in the user's own terminal.
    func interactiveResumeCommand(externalID: String) -> String {
        switch self {
        case .claudeCode: return "claude --resume \(CommandSpec.quote(externalID))"
        case .codex: return "codex resume \(CommandSpec.quote(externalID))"
        case .antigravity: return "agy --conversation \(CommandSpec.quote(externalID))"
        }
    }
}

extension TokenUsage {
    /// Merge metering for separate provider results within one Boid turn.
    func adding(_ next: Self?) -> Self {
        guard let next else { return self }
        var total = next
        for key in [\Self.inputTokens, \.outputTokens, \.cachedInputTokens, \.cacheWriteInputTokens,
                    \.longCacheWriteTokens, \.reasoningOutputTokens] {
            if let count = self[keyPath: key] {
                total[keyPath: key] = (next[keyPath: key] ?? 0) + count
            }
        }
        if let costUSD { total.costUSD = (next.costUSD ?? 0) + costUSD }
        return total
    }
}
