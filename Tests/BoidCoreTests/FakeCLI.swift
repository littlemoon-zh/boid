import Foundation
import XCTest
@testable import BoidCore

/// Puts the `fakeagent` binary on PATH as `claude`, `codex` and `agy`, so the
/// real adapters run it exactly as they would run the real CLIs.
struct FakeCLI {
    let bin: URL
    let log: URL

    /// Where SwiftPM put the package's executables (fakeagent, boidctl).
    static var productsDirectory: URL {
        #if os(macOS)
        for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
            return bundle.bundleURL.deletingLastPathComponent()
        }
        #endif
        let main = Bundle.main.bundleURL
        if FileManager.default.isExecutableFile(atPath: main.appendingPathComponent("fakeagent").path) { return main }
        // Fallback: <repo>/.build/debug
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/debug")
    }

    static var boidctl: String { productsDirectory.appendingPathComponent("boidctl").path }

    init() throws {
        let fakeagent = Self.productsDirectory.appendingPathComponent("fakeagent")
        guard FileManager.default.isExecutableFile(atPath: fakeagent.path) else {
            throw XCTSkip("fakeagent not built at \(fakeagent.path)")
        }
        let root = URL(fileURLWithPath: try temporaryDirectory())
        bin = root.appendingPathComponent("bin")
        log = root.appendingPathComponent("launches.jsonl")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for name in ["claude", "codex", "agy"] {
            try FileManager.default.createSymbolicLink(at: bin.appendingPathComponent(name), withDestinationURL: fakeagent)
        }
    }

    /// Environment for every run: fake CLIs first on PATH, launches logged.
    func environment(_ extra: [String: String] = [:]) -> [String: String] {
        let path = ShellEnvironment.current["PATH"] ?? "/usr/bin:/bin"
        var env = ["PATH": bin.path + ":" + path, "FAKEAGENT_LOG": log.path, "FAKEAGENT_DELAY": "0"]
        for (key, value) in extra { env[key] = value }
        return env
    }

    /// A session manager that uses boid's real adapters against the fake CLIs.
    func manager(store: BoidStore, _ extra: [String: String] = [:]) async -> SessionManager {
        let manager = SessionManager(store: store)
        await manager.setBaseEnvironment(environment(extra))
        return manager
    }

    struct Launch: Decodable {
        var kind: String
        var args: [String]
        var instructions: String
        var directories: [String]
        var mode: String
        var pid: Int32
        var model: String
        var effort: String
        var scenario: String
        var prompt: String
        var resume: String?
        var env: [String: String]
    }

    /// Every launch so far, oldest first.
    func launches() throws -> [Launch] {
        guard let text = try? String(contentsOf: log, encoding: .utf8) else { return [] }
        return try text.split(separator: "\n").map { try JSONDecoder().decode(Launch.self, from: Data($0.utf8)) }
    }
}

extension AgentKind {
    var fakeName: String {
        switch self {
        case .claudeCode: return "claude"
        case .codex: return "codex"
        case .antigravity: return "agy"
        }
    }
}
