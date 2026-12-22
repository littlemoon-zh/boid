import Foundation

/// The editable part of a project's settings. Never resolve permissions,
/// working directories, project identities or bot access from this file.
struct ProjectDefaults: Codable, Equatable {
    let agent: AgentKind
    let model: String?
    let effort: Effort?

    init(_ project: Project) {
        agent = project.defaultAgent
        model = project.defaultModel
        effort = project.defaultEffort
    }

    private var valid: Bool {
        guard let model else { return true }
        return !model.isEmpty && !model.hasPrefix("-") && model.utf8.count <= 512 &&
            model == model.trimmingCharacters(in: .whitespacesAndNewlines) &&
            model.rangeOfCharacter(from: .controlCharacters) == nil
    }

    func apply(to project: inout Project) {
        project.defaultAgent = agent
        project.defaultModel = model
        project.defaultEffort = effort?.clamped(to: agent, model: model)
        project.defaultPermission = project.defaultPermission.supported(by: agent)
    }

    struct File: Sendable {
        let directory: URL
        var url: URL { directory.appendingPathComponent("defaults.json") }

        // The project folder may be writable by a sandboxed CLI. Do not let
        // it redirect the app to another project's settings or to a device.
        private func validateDirectory() throws {
            for folder in [directory.deletingLastPathComponent(), directory] {
                if (try? folder.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
                    throw CocoaError(.fileReadNoPermission)
                }
            }
        }

        func prepare() throws {
            try validateDirectory()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }

        func read() throws -> ProjectDefaults? {
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            try validateDirectory()
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) < 16384 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let defaults = try JSONDecoder().decode(ProjectDefaults.self, from: Data(contentsOf: url))
            guard defaults.valid else { throw CocoaError(.fileReadCorruptFile) }
            return defaults
        }

        /// Lock the directory, since atomic replacement changes the file inode.
        func withLock<T>(_ body: () throws -> T) throws -> T {
            try prepare()
            let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
            defer { close(fd) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw CocoaError(.fileLocking) }
            return try body()
        }

        func write(_ defaults: ProjectDefaults) throws {
            guard defaults.valid else { throw CocoaError(.fileWriteInvalidFileName) }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(defaults).write(to: url, options: .atomic)
        }
    }
}

extension BoidPaths {
    func defaultsFile(_ project: Project) -> ProjectDefaults.File {
        let parent = memoryDir.deletingLastPathComponent()
        return ProjectDefaults.File(directory: parent.appendingPathComponent("projects/\(project.id)", isDirectory: true))
    }
}
