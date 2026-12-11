import Foundation
@testable import BoidCore

enum Fixture {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")

    static func path(_ name: String) -> String { directory.appendingPathComponent(name).path }

    static func lines(_ name: String) throws -> [String] {
        try String(contentsOfFile: path(name), encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
    }

    static func parse(_ name: String, with parser: any AgentEventParser) throws -> [AgentEvent] {
        var events: [AgentEvent] = []
        for line in try lines(name) { events += parser.parse(line: line) }
        events += parser.finish()
        return events
    }
}

func temporaryDirectory() throws -> String {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("boid-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.path
}

/// Stands in for a real CLI: replays a recorded fixture through /bin/sh and
/// remembers every launch so tests can check resume arguments.
final class ReplayAdapter: AgentAdapter, @unchecked Sendable {
    let kind: AgentKind
    let fixture: String
    let exitCode: Int32
    let stderr: String
    let delay: Double
    private let lock = NSLock()
    private var _requests: [LaunchRequest] = []

    init(kind: AgentKind = .claudeCode, fixture: String, exitCode: Int32 = 0, stderr: String = "", delay: Double = 0) {
        self.kind = kind
        self.fixture = fixture
        self.exitCode = exitCode
        self.stderr = stderr
        self.delay = delay
    }

    var requests: [LaunchRequest] {
        lock.lock(); defer { lock.unlock() }
        return _requests
    }

    func command(for request: LaunchRequest) -> CommandSpec {
        lock.lock()
        _requests.append(request)
        lock.unlock()
        // A delayed run just sleeps; `exec` makes SIGTERM reach the sleeping process.
        if delay > 0 {
            return CommandSpec(executable: "/bin/sh", arguments: ["-c", "exec sleep \(delay)"], workdir: request.workdir)
        }
        var script = "cat \(CommandSpec.quote(Fixture.path(fixture)))"
        if !stderr.isEmpty { script += "; echo \(CommandSpec.quote(stderr)) >&2" }
        script += "; exit \(exitCode)"
        return CommandSpec(executable: "/bin/sh", arguments: ["-c", script], workdir: request.workdir)
    }

    func makeParser() -> any AgentEventParser { kind.defaultAdapter().makeParser() }
}
