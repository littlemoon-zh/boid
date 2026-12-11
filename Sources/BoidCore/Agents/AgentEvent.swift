import Foundation

public struct TokenUsage: Codable, Sendable, Equatable {
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var costUSD: Double?

    public init(inputTokens: Int? = nil, outputTokens: Int? = nil, costUSD: Double? = nil) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.costUSD = costUSD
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
