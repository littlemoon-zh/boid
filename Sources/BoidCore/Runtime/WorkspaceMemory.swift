import Foundation

/// Boid owns the sharing boundaries. Agents work with ordinary files within them.
public enum WorkspaceMemory {
    public enum Failure: Error, Equatable { case changedOnDisk, unavailable, tooLarge }

    public struct Context: Sendable {
        let paths: BoidPaths
        let local: (variable: String, label: String, url: URL)?
        private let settings: ProjectDefaults.File?

        var environment: [String: String] {
            var env = ["BOID_MEMORY_GLOBAL": paths.globalNotes.path]
            if let local { env[local.variable] = local.url.path }
            if let settings { env["BOID_PROJECT_DEFAULTS"] = settings.url.path }
            return env
        }

        public init(paths: BoidPaths, project: Project?) {
            self.paths = paths
            settings = project.map(paths.defaultsFile)
            local = project.map { ("BOID_MEMORY_PROJECT", "Project (all its worktrees)", paths.projectNotes($0)) }
        }

        init(paths: BoidPaths, botID: String) {
            self.paths = paths
            settings = nil
            local = ("BOID_MEMORY_BOT", "Private to this bot, not its workers", paths.botNotes(botID))
        }

        static func resolve(_ session: Session, store: BoidStore, paths: BoidPaths) async throws -> Context {
            if session.kind == .bot {
                guard let bot = try await store.bot(id: session.startedBy) else { throw Failure.unavailable }
                return Context(paths: paths, botID: bot.id)
            }
            if let id = session.projectID { return try await Context(paths: paths, project: store.project(id: id)) }
            return Context(paths: paths, project: nil)
        }

        /// Workspace-write CLIs need explicit access to each directory. Never
        /// add the parent, the runtime database or other users of the workspace.
        func prepare(permission: PermissionLevel) throws -> [String] {
            let folders = [paths.globalNotes] + (local.map { [$0.url] } ?? [])
            for folder in folders {
                let root = paths.memoryDir.standardizedFileURL
                var cursor = folder.standardizedFileURL
                guard cursor.path.hasPrefix(root.path + "/") else { throw Failure.unavailable }
                while cursor.path != root.path {
                    if (try? cursor.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
                        throw Failure.unavailable
                    }
                    cursor.deleteLastPathComponent()
                }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
            }
            guard permission == .edit else { return [] }
            try settings?.prepare()
            return folders.map(\.path) + (settings.map { [$0.directory.path] } ?? [])
        }

        /// Only the locations travel in context. No note contents or index are preloaded.
        func guide(permission: PermissionLevel) -> String {
            var lines = ["Boid memory folders. Use native file tools to consult them when relevant.",
                         "Global (all agents and bots): \(paths.globalNotes.path)"]
            if let local { lines.append("\(local.label): \(local.url.path)") }
            lines.append(permission == .readOnly
                ? "Read only. Do not change memory."
                : "Decide what is worth remembering and how to organize and maintain it here across sessions. Respect the user's wishes and the listed scopes. Never store secrets. Keep private and project details out of global memory.")
            if settings != nil {
                lines.append("Boid controls: run \"$BOIDCTL\" project config to inspect this project's defaults. See \"$BOIDCTL\" --help for more commands.")
                if permission != .readOnly {
                    lines.append("Only at the user's request, use \"$BOIDCTL\" project set to change the default agent, model or effort for future sessions. Verify the result with project config.")
                }
            }
            return lines.joined(separator: "\n")
        }
    }

    /// The browser only lists the folder the user is viewing. Agent-created
    /// subfolders, filenames and formats need no Boid-specific metadata.
    public struct Entry: Identifiable, Hashable, Sendable {
        public let url: URL
        public let directory: Bool
        public let modified: Date
        public let size: Int
        public var id: URL { url }
    }

    public static func list(_ folder: URL) throws -> [Entry] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return [] }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        let urls = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
        return urls.compactMap { url -> Entry? in
            guard let values = try? url.resourceValues(forKeys: keys), values.isSymbolicLink != true,
                  values.isDirectory == true || values.isRegularFile == true else { return nil }
            return Entry(url: url, directory: values.isDirectory == true,
                         modified: values.contentModificationDate ?? .distantPast, size: values.fileSize ?? 0)
        }.sorted {
            if $0.directory != $1.directory { return $0.directory }
            return $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
        }
    }

    /// This is a limit on inline editing only. Agents can work with larger files directly.
    public static let previewLimit = 1024 * 1024

    public static func read(_ url: URL) throws -> String {
        guard FileManager.default.fileExists(atPath: url.path) else { return "" }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true else { throw Failure.unavailable }
        guard (values.fileSize ?? 0) <= previewLimit else { throw Failure.tooLarge }
        return try String(contentsOf: url, encoding: .utf8)
    }

    public static func save(_ text: String, to url: URL, replacing original: String) throws {
        guard text.utf8.count <= previewLimit else { throw Failure.tooLarge }
        guard try read(url) == original else { throw Failure.changedOnDisk }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
}
