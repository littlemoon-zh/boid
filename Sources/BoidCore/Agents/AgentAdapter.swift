import Foundation

/// What boid wants a CLI to do in one run.
public struct LaunchRequest: Sendable, Equatable {
    public var prompt: String
    /// Additional scoped folders made available to the native CLI in edit mode.
    public var additionalDirectories: [String] = []
    /// Scope guidance belongs to the provider's instruction channel, never user history.
    public var instructions: String?
    var directoryArguments: [String] { additionalDirectories.flatMap { ["--add-dir", $0] } }
    public var workdir: String
    public var model: String?
    /// The CLI's own session id to resume, if this run continues an earlier one.
    public var resumeID: String?
    /// The account to run under. Its config dir is injected through the environment.
    public var account: Account?
    /// Thinking effort. Each adapter maps it to the provider's native option.
    public var effort: Effort?
    /// When set, overrides the adapter's own default permission setting.
    public var permission: PermissionLevel?
    /// Extra environment for this run (e.g. BOID_HOME for a bot calling boidctl).
    public var environment: [String: String]

    public init(prompt: String, workdir: String, model: String? = nil,
                resumeID: String? = nil, account: Account? = nil, effort: Effort? = nil,
                permission: PermissionLevel? = nil, environment: [String: String] = [:]) {
        self.effort = effort
        self.permission = permission
        self.environment = environment
        self.prompt = prompt
        self.workdir = workdir
        self.model = model
        self.resumeID = resumeID
        self.account = account
    }
}

/// A fully resolved process launch.
public struct CommandSpec: Sendable, Equatable {
    public var executable: String
    public var arguments: [String]
    /// Variables added to (or overriding) the parent environment.
    public var environment: [String: String]
    public var workdir: String

    public init(executable: String, arguments: [String], environment: [String: String] = [:], workdir: String) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workdir = workdir
    }

    // Nil for terminals, fixture replay and custom line-oriented adapters.
    var transport: NativeTransport?

    /// A shell-pasteable rendering, for logs and "open in terminal".
    public var shellLine: String {
        ([executable] + arguments).map(Self.quote).joined(separator: " ")
    }

    public static func quote(_ word: String) -> String {
        let safe = word.allSatisfy { $0.isLetter || $0.isNumber || "-_./=:@".contains($0) }
        if safe && !word.isEmpty { return word }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Turns stdout lines of one run into normalized events.
/// A parser lives for exactly one run and may keep state between lines.
public protocol AgentEventParser: AnyObject {
    func parse(line: String) -> [AgentEvent]
    /// Called once at end of stream; may flush buffered text.
    func finish() -> [AgentEvent]
}

public extension AgentEventParser {
    func finish() -> [AgentEvent] { [] }
}

/// One adapter per CLI: how to launch it and how to read its stream.
public protocol AgentAdapter: Sendable {
    var kind: AgentKind { get }
    func command(for request: LaunchRequest) -> CommandSpec
    func makeParser() -> any AgentEventParser
    func makeParser(savingImagesTo directory: URL) -> any AgentEventParser
}

public extension AgentAdapter {
    func makeParser(savingImagesTo directory: URL) -> any AgentEventParser { makeParser() }
}

/// Launches CLIs by name through `/usr/bin/env`, so whatever is on PATH is used.
/// Pass an absolute path to pin a specific binary.
enum Executable {
    static func resolve(_ nameOrPath: String) -> (executable: String, leadingArgs: [String]) {
        if nameOrPath.hasPrefix("/") { return (nameOrPath, []) }
        return ("/usr/bin/env", [nameOrPath])
    }
}

public extension AgentKind {
    /// The default adapter for this kind.
    func defaultAdapter() -> any AgentAdapter {
        switch self {
        case .claudeCode: return ClaudeCodeAdapter()
        case .codex: return CodexAdapter()
        case .antigravity: return AntigravityAdapter()
        }
    }
}
