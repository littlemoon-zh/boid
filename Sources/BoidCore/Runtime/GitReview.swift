import Foundation

/// A snapshot of the folder, not an attribution of edits to a particular worker.
public struct GitReview: Sendable {
    public let files: String
    public let patch: String
    public let truncated: Bool

    public enum Failure: Error { case notRepository }

    public static func load(in folder: String) throws -> GitReview {
        var truncated = false
        func git(_ arguments: [String]) throws -> String? {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["git", "--no-pager", "--no-optional-locks", "-C", folder,
                                 "-c", "core.quotePath=false", "-c", "color.ui=false"] + arguments
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            var bytes = Data()
            var limited = false
            while true {
                let chunk = output.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                if bytes.count + chunk.count > 192 * 1024 {
                    limited = true
                    truncated = true
                    bytes.append(chunk.prefix(192 * 1024 - bytes.count))
                    process.terminate()
                    output.fileHandleForReading.closeFile()
                    break
                }
                bytes.append(chunk)
            }
            process.waitUntilExit()
            guard process.terminationStatus == 0 || limited else { return nil }
            return String(decoding: bytes, as: UTF8.self)
        }
        guard let files = try git(["status", "--short", "--", "."]) else { throw Failure.notRepository }
        var args = ["diff", "--no-ext-diff", "--no-textconv", "--no-color"]
        if try git(["rev-parse", "--verify", "HEAD"]) != nil { args.append("HEAD") }
        guard let patch = try git(args + ["--", "."]) else { throw Failure.notRepository }
        return GitReview(files: files, patch: patch, truncated: truncated)
    }
}
