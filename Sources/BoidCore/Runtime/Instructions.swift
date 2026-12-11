import Foundation

/// Writes the session brief and selected memory into the instructions file the
/// session's CLI reads (CLAUDE.md / AGENTS.md / GEMINI.md), so all three agents
/// start with the same background.
///
/// boid only owns the block between its markers; anything else in the file is kept.
public enum Instructions {
    public static let beginMarker = "<!-- boid:begin -->"
    public static let endMarker = "<!-- boid:end -->"

    public static func render(spec: String, memory: String) -> String {
        var parts: [String] = []
        if !memory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("## Background (from boid memory)\n\n" + memory.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if !spec.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append("## Your task\n\n" + spec.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return parts.joined(separator: "\n\n")
    }

    /// Returns `existing` with boid's block replaced by `block` (or appended).
    public static func merge(existing: String, block: String) -> String {
        let wrapped = "\(beginMarker)\n\(block)\n\(endMarker)"
        if let begin = existing.range(of: beginMarker),
           let end = existing.range(of: endMarker, range: begin.upperBound..<existing.endIndex) {
            return existing.replacingCharacters(in: begin.lowerBound..<end.upperBound, with: wrapped)
        }
        if existing.isEmpty { return wrapped + "\n" }
        let separator = existing.hasSuffix("\n") ? "\n" : "\n\n"
        return existing + separator + wrapped + "\n"
    }

    /// Writes the instructions file for `agent` into `workdir` and returns its path.
    @discardableResult
    public static func write(agent: AgentKind, spec: String, memory: String, workdir: String) throws -> String {
        let url = URL(fileURLWithPath: workdir).appendingPathComponent(agent.instructionsFileName)
        try FileManager.default.createDirectory(atPath: workdir, withIntermediateDirectories: true)
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let merged = merge(existing: existing, block: render(spec: spec, memory: memory))
        try merged.write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }
}

/// Where boid keeps its files.
public struct BoidPaths: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// `$BOID_HOME`, or `~/Library/Application Support/boid` on macOS
    /// (`~/.local/share/boid` on Linux).
    public static func `default`() -> BoidPaths {
        if let custom = ProcessInfo.processInfo.environment["BOID_HOME"], !custom.isEmpty {
            return BoidPaths(root: URL(fileURLWithPath: custom, isDirectory: true))
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/share")
        return BoidPaths(root: base.appendingPathComponent("boid", isDirectory: true))
    }

    public var database: URL { root.appendingPathComponent("boid.sqlite") }
    public var memoryDir: URL { root.appendingPathComponent("memory", isDirectory: true) }
    public var runsDir: URL { root.appendingPathComponent("runs", isDirectory: true) }
    public var accountsDir: URL { root.appendingPathComponent("accounts", isDirectory: true) }

    /// Default working directory for a session that has no project folder.
    public func workdir(forSession id: String) -> URL {
        runsDir.appendingPathComponent(id, isDirectory: true)
    }

    public func createDirectories() throws {
        for dir in [root, memoryDir, runsDir, accountsDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    /// Opens the store at the default location, creating folders as needed.
    public func openStore() throws -> BoidStore {
        try createDirectories()
        return try BoidStore(path: database.path)
    }
}
