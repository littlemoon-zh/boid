import Foundation

/// A note is a local Markdown file. Save only over the version the editor read.
public enum WorkspaceMemory {
    public enum Failure: Error, Equatable {
        case changedOnDisk
        case tooLarge
    }

    public static let byteLimit = 24 * 1024

    public static func read(_ url: URL) throws -> String {
        guard FileManager.default.fileExists(atPath: url.path) else { return "" }
        return try String(contentsOf: url, encoding: .utf8)
    }

    public static func save(_ text: String, to url: URL, replacing original: String) throws {
        guard text.utf8.count <= byteLimit else { throw Failure.tooLarge }
        guard try read(url) == original else { throw Failure.changedOnDisk }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Include user-approved notes on every worker turn, including CLI resumes.
    /// The transcript keeps the original message. No project files are rewritten.
    static func prompt(_ request: String, project: Project?, paths: BoidPaths) throws -> String {
        var sections: [String] = []
        func include(_ url: URL, label: String) throws {
            let body = try read(url).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return }
            guard body.utf8.count <= byteLimit else { throw Failure.tooLarge }
            sections.append("### \(label)\n\(body)")
        }
        try include(paths.globalMemory, label: "User preferences")
        if let project { try include(paths.projectMemory(project), label: "Project notes") }
        guard !sections.isEmpty else { return request }
        return Instructions.render(spec: request, memory: sections.joined(separator: "\n\n"))
    }
}
