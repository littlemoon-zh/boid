import Foundation

/// What a running CLI produces: normalized events, then exactly one `exited`.
public enum RunOutput: Sendable, Equatable {
    case event(AgentEvent)
    case exited(status: Int32, stderrTail: String)
}

/// Runs one CLI process, splitting stdout into lines and feeding them to a parser.
///
/// stdin is always /dev/null: boid never types into a CLI. Follow-up messages
/// start a new run that resumes the CLI's session instead.
public final class ProcessRunner: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var started = false
    public let spec: CommandSpec

    public init(spec: CommandSpec) {
        self.spec = spec
    }

    public var processIdentifier: Int32 { process.processIdentifier }

    /// Starts the process. The stream finishes after the `.exited` element.
    public func start(parser: any AgentEventParser) throws -> AsyncStream<RunOutput> {
        lock.lock()
        defer { lock.unlock() }
        precondition(!started, "ProcessRunner can only be started once")
        started = true

        process.executableURL = URL(fileURLWithPath: spec.executable)
        process.arguments = spec.arguments
        var environment = ProcessInfo.processInfo.environment
        for (key, value) in spec.environment { environment[key] = value }
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: spec.workdir, isDirectory: true)

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice

        let (stream, continuation) = AsyncStream<RunOutput>.makeStream(bufferingPolicy: .unbounded)
        try process.run()

        let state = ReaderState(
            process: process,
            stdout: stdout.fileHandleForReading,
            stderr: stderr.fileHandleForReading,
            parser: parser,
            continuation: continuation
        )
        Thread.detachNewThread {
            state.drainStderr()
            state.stderrDone.signal()
        }
        Thread.detachNewThread {
            state.readStdout()
            state.process.waitUntilExit()
            state.stderrDone.wait()
            state.continuation.yield(.exited(status: state.process.terminationStatus, stderrTail: state.stderrTail()))
            state.continuation.finish()
        }
        return stream
    }

    /// Asks the process to stop with SIGTERM, then SIGKILLs it if it is still
    /// running after `grace` seconds. (On Linux, Foundation can spawn children
    /// that ignore SIGTERM, so the fallback matters.)
    public func terminate(grace: TimeInterval = 2) {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [self] in
            if self.process.isRunning { kill(pid, SIGKILL) }
        }
    }
}

/// Everything the reader threads touch. Each field is used by one thread only,
/// except `stderrData`, which is guarded by `lock`.
private final class ReaderState: @unchecked Sendable {
    let process: Process
    let stdout: FileHandle
    let stderr: FileHandle
    let parser: any AgentEventParser
    let continuation: AsyncStream<RunOutput>.Continuation
    let stderrDone = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var stderrData = Data()
    private static let stderrLimit = 16 * 1024

    init(process: Process, stdout: FileHandle, stderr: FileHandle,
         parser: any AgentEventParser, continuation: AsyncStream<RunOutput>.Continuation) {
        self.process = process
        self.stdout = stdout
        self.stderr = stderr
        self.parser = parser
        self.continuation = continuation
    }

    func readStdout() {
        var buffer = Data()
        while true {
            let chunk = stdout.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer.subdata(in: buffer.startIndex..<newline)
                buffer = buffer.subdata(in: buffer.index(after: newline)..<buffer.endIndex)
                emit(lineData)
            }
        }
        if !buffer.isEmpty { emit(buffer) }
        for event in parser.finish() { continuation.yield(.event(event)) }
    }

    private func emit(_ lineData: Data) {
        guard let line = String(data: lineData, encoding: .utf8) else { return }
        for event in parser.parse(line: line) {
            continuation.yield(.event(event))
        }
    }

    func drainStderr() {
        while true {
            let chunk = stderr.availableData
            if chunk.isEmpty { break }
            lock.lock()
            stderrData.append(chunk)
            if stderrData.count > Self.stderrLimit {
                stderrData = stderrData.suffix(Self.stderrLimit)
            }
            lock.unlock()
        }
    }

    func stderrTail(maxLines: Int = 20) -> String {
        lock.lock()
        let data = stderrData
        lock.unlock()
        let text = String(decoding: data, as: UTF8.self)
        return text.split(separator: "\n", omittingEmptySubsequences: true)
            .suffix(maxLines)
            .joined(separator: "\n")
    }
}
