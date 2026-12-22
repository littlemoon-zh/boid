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
    public let memoryDir: URL

    /// Explicit roots (including demos and tests) stay self-contained.
    public init(root: URL, memoryDir: URL? = nil) {
        self.root = root
        self.memoryDir = memoryDir ?? root.appendingPathComponent("memory", isDirectory: true)
    }

    /// Keep the runtime database where installed versions expect it. Personal
    /// Markdown belongs to the user, independent of the current working folder.
    public static func `default`() -> BoidPaths {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? home.appendingPathComponent(".local/share")
        let env = ProcessInfo.processInfo.environment
        let custom = env["BOID_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        // Agent account isolation may change HOME. Child helpers inherit both roots.
        if let custom, let memory = env["BOID_MEMORY_DIR"], memory.hasPrefix("/") {
            return BoidPaths(root: custom, memoryDir: URL(fileURLWithPath: memory, isDirectory: true))
        }
        return profile(home: home, support: support, override: custom)
    }

    static func profile(home: URL, support: URL, override: URL?) -> BoidPaths {
        let standard = support.appendingPathComponent("boid", isDirectory: true)
        let local = support.appendingPathComponent("boid-local", isDirectory: true)
        let root = (override ?? standard).standardizedFileURL
        let directory: String
        switch root.path {
        case standard.standardizedFileURL.path: directory = ".boid/memory"
        case local.standardizedFileURL.path: directory = ".boid/local/memory"
        default: return BoidPaths(root: root)
        }
        return BoidPaths(root: root, memoryDir: home.appendingPathComponent(directory, isDirectory: true))
    }

    public var database: URL { root.appendingPathComponent("boid.sqlite") }
    public var runsDir: URL { root.appendingPathComponent("runs", isDirectory: true) }
    public var accountsDir: URL { root.appendingPathComponent("accounts", isDirectory: true) }
    /// Each bot's own working folder (its instructions file lives there).
    public var botsDir: URL { root.appendingPathComponent("bots", isDirectory: true) }
    /// Git worktrees for sessions that asked for their own.
    public var worktreesDir: URL { root.appendingPathComponent("worktrees", isDirectory: true) }

    public var globalNotes: URL { memoryDir.appendingPathComponent("global", isDirectory: true) }
    public func botNotes(_ id: String) -> URL { memoryDir.appendingPathComponent("bots/\(id)", isDirectory: true) }
    public func projectNotes(_ project: Project) -> URL {
        memoryDir.appendingPathComponent("projects/\(project.id)", isDirectory: true)
    }

    // Previous single-file stores are still readable as ordinary entries.
    public var globalMemory: URL { globalNotes.appendingPathComponent("user.md") }
    public func botMemory(_ id: String) -> URL { botNotes(id).appendingPathComponent("MEMORY.md") }
    public func projectMemory(_ project: Project) -> URL { projectNotes(project).appendingPathComponent("PROJECT.md") }
    public func botWorkdir(_ botID: String) -> URL { botsDir.appendingPathComponent(botID, isDirectory: true) }

    /// Default working directory for a session that has no project folder.
    public func workdir(forSession id: String) -> URL {
        runsDir.appendingPathComponent(id, isDirectory: true)
    }

    /// A deleted project also has a nil project ID. Only folders created under
    /// runs/ are eligible for standalone delegation.
    public func isRunFolder(_ path: String) -> Bool {
        let folder = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        guard UUID(uuidString: folder.lastPathComponent) != nil,
              folder.deletingLastPathComponent().path == runsDir.standardizedFileURL.path else { return false }
        return (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
    }

    public func createDirectories() throws {
        for dir in [root, runsDir, accountsDir, botsDir, worktreesDir] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try FileManager.default.createDirectory(at: memoryDir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try importLegacyNotes()
        try FileManager.default.createDirectory(at: globalNotes, withIntermediateDirectories: true)
    }

    /// Import only known Markdown notes once. Keep originals for older builds,
    /// never overwrite an existing note, and never resurrect a deleted note.
    private func importLegacyNotes() throws {
        let old = root.appendingPathComponent("memory", isDirectory: true)
        let marker = memoryDir.appendingPathComponent(".imported-v1")
        let fm = FileManager.default
        guard old.standardizedFileURL.path != memoryDir.standardizedFileURL.path,
              !fm.fileExists(atPath: marker.path), fm.fileExists(atPath: old.path),
              try old.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { return }

        func copy(_ source: URL, relative: String) throws {
            let destination = memoryDir.appendingPathComponent(relative)
            guard !fm.fileExists(atPath: destination.path), fm.fileExists(atPath: source.path),
                  try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { return }
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            do { try fm.copyItem(at: source, to: destination) }
            catch CocoaError.fileWriteFileExists { /* Another Boid process imported it. */ }
        }

        let global = old.appendingPathComponent("global")
        if fm.fileExists(atPath: global.path), try global.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            try copy(global.appendingPathComponent("user.md"), relative: "global/user.md")
        }
        for (group, filename) in [("projects", "PROJECT.md"), ("bots", "MEMORY.md")] {
            let parent = old.appendingPathComponent(group)
            guard fm.fileExists(atPath: parent.path),
                  try parent.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { continue }
            let folders = try fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.isDirectoryKey])
            for folder in folders where try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                try copy(folder.appendingPathComponent(filename), relative: "\(group)/\(folder.lastPathComponent)/\(filename)")
            }
        }
        try Data().write(to: marker, options: .atomic)
    }

    /// Opens the store at the default location, creating folders as needed.
    public func openStore() throws -> BoidStore {
        try createDirectories()
        return try BoidStore(path: database.path, paths: self)
    }
}
