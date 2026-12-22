import Foundation

/// What a running CLI produces: normalized events, then exactly one `exited`.
public enum RunOutput: Sendable, Equatable {
    case event(AgentEvent)
    case exited(status: Int32, stderrTail: String)
}

/// Runs one CLI process, splitting stdout into lines and feeding them to a parser.
///
/// Interactive protocols supply an input pipe. Replay adapters use /dev/null.
public final class ProcessRunner: @unchecked Sendable {
    private let process = Process()
    private let lock = NSLock()
    private var started = false
    private var stopping = false
    public let spec: CommandSpec
    /// How long to wait for stdout/stderr to close after the process exited.
    public let pipeGrace: TimeInterval

    public init(spec: CommandSpec, pipeGrace: TimeInterval = 2) {
        self.spec = spec
        self.pipeGrace = pipeGrace
    }

    /// True until the process has exited.
    public var isRunning: Bool { process.isRunning }

    public var processIdentifier: Int32 { process.processIdentifier }

    /// Starts the process. The stream finishes after the `.exited` element.
    public func start(parser: any AgentEventParser, input: Pipe? = nil) throws -> AsyncStream<RunOutput> {
        lock.lock()
        defer { lock.unlock() }
        precondition(!started, "ProcessRunner can only be started once")
        started = true

        process.executableURL = URL(fileURLWithPath: spec.executable)
        process.arguments = spec.arguments
        process.environment = ShellEnvironment.applying(spec.environment, to: ShellEnvironment.current)
        process.currentDirectoryURL = URL(fileURLWithPath: spec.workdir, isDirectory: true)

        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        if let input { process.standardInput = input } else { process.standardInput = FileHandle.nullDevice }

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
            state.stdoutDone.signal()
        }
        let pipeGrace = self.pipeGrace
        Thread.detachNewThread {
            state.process.waitUntilExit()
            // Normally both pipes reach EOF right after the exit. A child the CLI
            // left behind (a background shell, a helper) can keep them open for
            // good, so the run ends anyway once the grace period is over.
            let deadline = DispatchTime.now() + pipeGrace
            _ = state.stdoutDone.wait(timeout: deadline)
            _ = state.stderrDone.wait(timeout: deadline)
            state.close()
            state.continuation.yield(.exited(status: state.process.terminationStatus, stderrTail: state.stderrTail()))
            state.continuation.finish()
        }
        return stream
    }

    /// Asks the process to stop with SIGTERM, then SIGKILLs it if it is still
    /// running after `grace` seconds. (On Linux, Foundation can spawn children
    /// that ignore SIGTERM, so the fallback matters.)
    public func terminate(grace: TimeInterval = 2) {
        lock.lock()
        defer { lock.unlock() }
        guard !stopping, process.isRunning else { return }
        stopping = true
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
    let stdoutDone = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var stderrData = Data()
    /// Guards the parser: once closed, a late stdout reader must not touch it.
    private let parseLock = NSLock()
    private var closed = false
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
    }

    private func emit(_ lineData: Data) {
        guard let line = String(data: lineData, encoding: .utf8) else { return }
        parseLock.lock()
        defer { parseLock.unlock() }
        guard !closed else { return }
        for event in parser.parse(line: line) {
            continuation.yield(.event(event))
        }
    }

    /// Ends parsing: flushes the parser once. Later stdout lines are dropped.
    func close() {
        parseLock.lock()
        defer { parseLock.unlock() }
        guard !closed else { return }
        closed = true
        var events = parser.finish()
        if process.terminationStatus != 0 {
            // A parser may call leftover plain text a successful answer; a
            // non-zero exit says otherwise, so let the exit code decide.
            events.removeAll {
                if case .completed(_, false, _) = $0 { return true }
                return false
            }
        }
        for event in events { continuation.yield(.event(event)) }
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
