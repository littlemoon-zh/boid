import Foundation

public struct SessionUsage: Equatable, Sendable {
    public let total: APIQuote
    public let lastTurn: APIQuote
    public let turns: Int

    /// Called off the UI thread when a completed session is opened or updated.
    public static func read(agent: AgentKind, events: [StoredEvent], configDir: String?, demo: Bool) -> Self? {
        report(agent: agent, events: events) { id, created in
            guard !demo else { return CodexUsageLog() }
            let home = (configDir ?? ShellEnvironment.current["CODEX_HOME"])
                .map { URL(fileURLWithPath: $0) }
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
            return CodexUsageLog.read(id: id, created: created, home: home)
        }
    }

    static func report(agent: AgentKind, events: [StoredEvent],
                       rollout: (String, Date) -> CodexUsageLog) -> Self? {
        var model: String?
        var thread: String?
        var previous: TokenUsage?
        var entries: ArraySlice<CodexUsageLog.Entry> = []
        var total: APIQuote?
        var last: APIQuote?
        var turns = 0
        var incomplete = false
        for item in events {
            switch item.event {
            case .started(let id, let name):
                model = name
                if agent == .codex, let id, id != thread {
                    thread = id
                    entries = rollout(id, item.createdAt).entries[...]
                    previous = nil
                }
            case .completed(_, let failed, let usage):
                guard let usage else {
                    if !failed { incomplete = true }
                    continue
                }
                var turn: APIQuote?
                if agent == .codex {
                    // A single Boid turn may contain many API requests. Match the
                    // exact counters so a later CLI resume can't change an old total.
                    if let end = entries.firstIndex(where: {
                        $0.total.inputTokens == usage.inputTokens && $0.total.outputTokens == usage.outputTokens
                    }) {
                        for entry in entries[...end] {
                            var request = entry.request
                            request.serviceTier = request.serviceTier ?? usage.serviceTier
                            let quote = APIQuote.price(request, model: entry.model ?? model, date: item.createdAt,
                                                       estimated: entry.estimated || request.serviceTier == nil)
                            if let quote { turn = turn.map { $0 + quote } ?? quote } else { incomplete = true }
                        }
                        previous = entries[end].total
                        entries = entries[(end + 1)...]
                    } else {
                        let delta = usage.subtracting(previous) ?? usage
                        turn = APIQuote.price(delta, model: model, date: item.createdAt, estimated: true)
                        previous = usage
                        // A gap prevents reliable per-request matching beyond this point.
                        entries = []
                    }
                } else {
                    turn = APIQuote.price(usage, model: model, date: item.createdAt)
                }
                guard let turn else { incomplete = true; continue }
                total = total.map { $0 + turn } ?? turn
                last = turn
                turns += 1
            default: continue
            }
        }
        guard var total, let last else { return nil }
        if incomplete { total.dollars = nil }
        return Self(total: total, lastTurn: last, turns: turns)
    }
}
