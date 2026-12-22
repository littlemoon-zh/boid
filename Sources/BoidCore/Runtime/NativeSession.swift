import Foundation

enum NativeTransport: Sendable, Equatable {
    case claude
    case codex(sandbox: String?)
    case antigravity(mode: String)
}

typealias WireObject = [String: Any]

/// All calls run on the connection's serial queue. One turn may span many
/// messages. A provider's terminal frame ends the turn, not the process.
protocol NativeDriver: AnyObject {
    func start(_ session: NativeSession) throws
    func steer(_ message: String, id: String, on session: NativeSession) throws
    func receive(_ frame: WireObject, on session: NativeSession) throws
}

struct ProtocolFailure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

/// Keeps the process reader independent of the connection lifetime.
private final class LineSink: AgentEventParser {
    weak var owner: NativeSession?
    init(_ owner: NativeSession) { self.owner = owner }
    func parse(line: String) -> [AgentEvent] {
        owner?.accept(line)
        return []
    }
}

final class NativeSession: @unchecked Sendable {
    private let queue = DispatchQueue(label: "boid.native.events")
    private let writes = DispatchQueue(label: "boid.native.writes")
    private let input = Pipe()
    let runner: ProcessRunner
    let options: LaunchRequest
    let mediaDirectory: URL?
    private let driver: any NativeDriver
    private var turn: AsyncStream<RunOutput>.Continuation?
    private var generation = 0
    private var closed = false
    private var submitted = false
    // An initial quota rejection can be retried only before *any* work. Track
    // wire activity too, including tool starts and deltas the UI doesn't render.
    private var noWorkObserved = true
    var rejectedBeforeWork: Bool {
        queue.sync { generation == 1 && submitted && closed && noWorkObserved }
    }
    // A steer belongs to exactly one generation. A cold start can take seconds,
    // so buffer until the provider has returned its native turn/session ID.
    private var readyForSteering = false
    private var early: [(id: String, message: String)] = []
    private var receipts: [String: CheckedContinuation<Void, Error>] = [:]
    private var advertised: [AgentCommand]?
    var availableCommands: [AgentCommand]? { queue.sync { closed ? nil : advertised } }
    func updateCommands(_ commands: [AgentCommand]) { advertised = commands }

    private(set) var prompt = ""
    private(set) var externalID: String?

    init(spec: CommandSpec, transport: NativeTransport, request: LaunchRequest, mediaDirectory: URL?,
         previousCost: Double?) {
        runner = ProcessRunner(spec: spec)
        var settings = request
        settings.prompt = ""
        settings.resumeID = nil
        options = settings
        externalID = request.resumeID
        self.mediaDirectory = mediaDirectory
        switch transport {
        case .claude: driver = ClaudeStream(previousCost: previousCost)
        case .codex(let sandbox): driver = CodexServer(sandbox: sandbox)
        case .antigravity(let mode): driver = AntigravityACP(mode: mode)
        }
    }

    deinit { runner.terminate() }

    func launch() throws {
        #if os(macOS)
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        #endif
        let output = try runner.start(parser: LineSink(self), input: input)
        Task { [weak self] in
            for await event in output {
                if case .exited(let status, let tail) = event {
                    self?.disconnected(status, tail)
                }
            }
        }
    }

    func matches(_ request: LaunchRequest, spec: CommandSpec) -> Bool {
        var settings = request
        settings.prompt = ""
        settings.resumeID = nil
        guard options == settings, spec.transport == runner.spec.transport,
              spec.executable == runner.spec.executable, runner.isRunning else { return false }
        return queue.sync { !closed && turn == nil && externalID != nil && externalID == request.resumeID }
    }

    func begin(_ message: String) -> AsyncStream<RunOutput> {
        let (stream, sink) = AsyncStream<RunOutput>.makeStream()
        queue.async { [self] in
            guard !closed else {
                sink.yield(.exited(status: 1, stderrTail: "Agent connection closed before delivery."))
                sink.finish()
                return
            }
            generation += 1
            let token = generation
            turn = sink
            prompt = message
            submitted = false
            do { try driver.start(self) } catch { fail(String(describing: error)) }
            queue.asyncAfter(deadline: .now() + 45) { [weak self] in
                guard let self, self.generation == token, self.turn != nil, !self.submitted else { return }
                self.fail("Timed out setting up the agent session.")
            }
        }
        return stream
    }

    func steer(_ message: String) async throws {
        try await withCheckedThrowingContinuation { (receipt: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard !closed, turn != nil else {
                    receipt.resume(throwing: SessionManagerError.notActive)
                    return
                }
                let id = UUID().uuidString.lowercased()
                noWorkObserved = false
                receipts[id] = receipt
                early.append((id, message))
                drainEarly()
            }
        }
    }

    func allowSteering() {
        readyForSteering = true
        drainEarly()
    }

    func pauseSteering() { readyForSteering = false }

    private func drainEarly() {
        while readyForSteering, !early.isEmpty {
            let input = early.removeFirst()
            dispatch(input.message, id: input.id)
        }
    }

    private func dispatch(_ message: String, id: String) {
        do {
            try driver.steer(message, id: id, on: self)
            guard receipts[id] != nil else { return }
            queue.asyncAfter(deadline: .now() + 30) { [weak self] in
                self?.resolve(id, error: SessionManagerError.deliveryUnknown)
            }
        } catch { resolve(id, error: error) }
    }

    /// A terminal response raced a submitted input. Never hold a finished
    /// turn indefinitely if the provider drops the associated receipt.
    func checkDelivery(_ stillPending: @escaping () -> Bool) {
        let token = generation
        let check = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token, self.turn != nil, stillPending() else { return }
            self.fail(SessionManagerError.deliveryUnknown.description)
        }
        queue.asyncAfter(deadline: .now() + 30, execute: check)
    }

    func resolve(_ id: String, error: Error? = nil) {
        guard let receipt = receipts.removeValue(forKey: id) else { return }
        if let error { receipt.resume(throwing: error) }
        else { receipt.resume() }
    }

    private func disconnected(_ status: Int32, _ tail: String) {
        queue.async { [weak self] in
            guard let self else { return }
            self.closed = true
            if self.turn != nil {
                let reason = tail.isEmpty ? "Agent disconnected before completing the turn." : tail
                self.turn?.yield(.exited(status: status == 0 ? 1 : status, stderrTail: reason))
                self.end()
            }
        }
    }

    fileprivate func accept(_ line: String) {
        queue.async { [weak self] in
            guard let self, !self.closed else { return }
            guard let frame = JSONLine.object(line) else {
                if self.submitted { self.noWorkObserved = false }
                return
            }
            // ACP may refresh its command list while the session is idle.
            if self.turn == nil {
                guard frame["method"] as? String == "session/update",
                      let params = frame["params"] as? WireObject, let update = params["update"] as? WireObject,
                      update["sessionUpdate"] as? String == "available_commands_update" else { return }
            }
            if self.submitted && self.noWorkObserved {
                self.noWorkObserved = Self.beforeWork(frame)
            }
            do { try self.driver.receive(frame, on: self) }
            catch { self.fail(String(describing: error)) }
        }
    }

    static func beforeWork(_ frame: WireObject) -> Bool {
        if let type = frame["type"] as? String {
            switch type {
            case "system": return frame["subtype"] as? String == "init"
            case "rate_limit_event", "command_lifecycle": return true
            case "user": return (frame["message"] as? WireObject)?["content"] is String
            case "assistant":
                // Claude emits a synthetic API error message before the final
                // result. It is not model output if no tokens or tools were used.
                guard frame["error"] as? String == "rate_limit", frame["agent_id"] == nil,
                      let message = frame["message"] as? WireObject,
                      let blocks = message["content"] as? [WireObject],
                      blocks.allSatisfy({ $0["type"] as? String == "text" }) else { return false }
                return noUsage(message)
            case "result":
                return JSONLine.bool(frame["is_error"]) == true
                    && (JSONLine.int(frame["num_turns"]) ?? 0) <= 1
                    && noUsage(frame)
            default: return false
            }
        }
        // Codex may reject turn/start directly or end a turn with an error.
        guard let method = frame["method"] as? String else { return frame["id"] != nil }
        guard frame["id"] == nil else { return false }
        let params = frame["params"] as? WireObject
        switch method {
        case "thread/started", "thread/status/changed", "account/rateLimits/updated", "error": return true
        case "turn/started", "turn/completed":
            let turn = params?["turn"] as? WireObject
            return (turn?["items"] as? [WireObject] ?? []).allSatisfy { $0["type"] as? String == "userMessage" }
        case "item/started", "item/completed":
            return (params?["item"] as? WireObject)?["type"] as? String == "userMessage"
        default: return false
        }
    }

    private static func noUsage(_ frame: WireObject) -> Bool {
        let usage = frame["usage"] as? WireObject ?? [:]
        return (JSONLine.double(frame["total_cost_usd"]) ?? 0) == 0
            && ["input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens"]
                .allSatisfy { (JSONLine.int(usage[$0]) ?? 0) == 0 }
    }

    func send(_ frame: WireObject, submitsPrompt: Bool = false) throws {
        var bytes = try JSONSerialization.data(withJSONObject: frame, options: [.withoutEscapingSlashes])
        bytes.append(10)
        if submitsPrompt { submitted = true; prompt = "" }
        // Never block the stdout reader while the peer is writing a large reply.
        writes.async { [weak self, bytes] in
            guard let writer = self?.input.fileHandleForWriting else { return }
            #if os(Linux)
            var blocked = sigset_t()
            sigemptyset(&blocked)
            sigaddset(&blocked, SIGPIPE)
            var previous = sigset_t()
            pthread_sigmask(SIG_BLOCK, &blocked, &previous)
            defer {
                var timeout = timespec()
                _ = sigtimedwait(&blocked, nil, &timeout)
                pthread_sigmask(SIG_SETMASK, &previous, nil)
            }
            #endif
            do { try writer.write(contentsOf: bytes) }
            catch {
                self?.queue.async { [weak self] in
                    self?.fail("Agent input closed. Delivery is uncertain. Check the session before retrying.")
                }
            }
        }
    }

    func emit(_ event: AgentEvent) {
        guard let turn else { return }
        switch event {
        case .started, .sessionIdentified, .notice, .rateLimited: break
        default: noWorkObserved = false
        }
        if case .started(let id?, _) = event { externalID = id }
        turn.yield(.event(event))
        switch event {
        case .completed(_, false, _): end()
        case .completed, .rateLimited:
            closed = true
            end()
            runner.terminate()
        default: break
        }
    }

    func fail(_ message: String) {
        if RateLimitDetector.isRateLimit(message) {
            emit(.rateLimited(message: message, resetsAt: RateLimitDetector.resetDate(in: message)))
        } else {
            emit(.completed(result: message, isError: true, usage: nil))
        }
    }

    private func end() {
        readyForSteering = false
        for input in early { resolve(input.id, error: SessionManagerError.notActive) }
        early.removeAll()
        for id in receipts.keys { resolve(id, error: SessionManagerError.deliveryUnknown) }
        prompt = ""
        turn?.finish()
        turn = nil
    }
}
