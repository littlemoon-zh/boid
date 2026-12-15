import Foundation
import XCTest
@testable import BoidCore

final class UsageTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_797_300_000)

    private func events(_ events: [AgentEvent]) -> [StoredEvent] {
        events.enumerated().map { StoredEvent(id: Int64($0.offset), sessionID: "one", event: $0.element, createdAt: now) }
    }

    private func finished(_ input: Int, _ output: Int, cache: Int? = nil) -> AgentEvent {
        .completed(result: "ok", isError: false,
                   usage: TokenUsage(inputTokens: input, outputTokens: output, cachedInputTokens: cache))
    }

    private func cost(_ model: String, _ counts: TokenUsage) -> Decimal? {
        APIQuote.price(counts, model: model, date: now)?.dollars
    }

    func testLegacyCodexThreadRestoresCacheAndPriorityAcrossResume() throws {
        // The old event format omitted cache counters and the model ID.
        let id = "00000000-0000-4000-8000-000000000000"
        let start = AgentEvent.started(externalID: id, model: nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy/MM/dd"
        let directory = root.appendingPathComponent("sessions/" + format.string(from: now))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let log = """
        {"type":"turn_context","payload":{"model":"gpt-6.3-astra"}}
        {"type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"service_tier":"priority"}}}
        {"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":26295,"output_tokens":8,"cached_input_tokens":0},"last_token_usage":{"input_tokens":26295,"output_tokens":8,"cached_input_tokens":0}}}}
        {"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":26295,"output_tokens":8,"cached_input_tokens":0}}}}
        {"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":52717,"output_tokens":16,"cached_input_tokens":26292},"last_token_usage":{"input_tokens":26422,"output_tokens":8,"cached_input_tokens":26292}}}}
        {"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":90000,"output_tokens":60}}}}
        """
        try Data(log.utf8).write(to: directory.appendingPathComponent("rollout-date-\(id).jsonl"))
        let rows = events([start, finished(26295, 8), start, finished(52717, 16)])
        let report = try XCTUnwrap(SessionUsage.read(agent: .codex, events: rows, configDir: root.path, demo: false))
        XCTAssertEqual(report.turns, 2)
        XCTAssertEqual(report.total.tiers, ["Fast"])
        XCTAssertEqual(report.total.dollars, Decimal(string: "0.4451136"))
        XCTAssertEqual(report.total.standardDollars, Decimal(string: "0.2225568"))
        XCTAssertEqual(report.total.reads.dollars, Decimal(string: "0.0210336"))
        XCTAssertEqual(report.total.inputTokens, 52717)
        XCTAssertEqual(report.total.output.tokens, 16)
        XCTAssertEqual(report.lastTurn.dollars, Decimal(string: "0.0237536"))
        XCTAssertEqual(report.lastTurn.input.tokens, 130)
        XCTAssertEqual(report.lastTurn.reads.tokens, 26292)
        XCTAssertFalse(report.total.estimated)
        XCTAssertNil(SessionUsage.read(agent: .codex, events: rows, configDir: root.path, demo: true)?.total.dollars)
    }

    func testCodexPricesRequestsIndividuallyAcrossModelsAndTiers() throws {
        let log = """
        {"type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"model":"gpt-6.3-astra","service_tier":"standard"}}}
        {"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":180000,"output_tokens":100,"cached_input_tokens":0}}}}
        {"type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"model":"gpt-6.2-sol","service_tier":"fast"}}}
        {"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":360000,"output_tokens":200,"cached_input_tokens":100000}}}}
        """
        let rows = events([.started(externalID: "a", model: "new-selection"), finished(360000, 200)])
        let result = try XCTUnwrap(SessionUsage.report(agent: .codex, events: rows) { _, _ in
            CodexUsageLog.parse(Data(log.utf8))
        })
        // Two 180K requests stay at short rates even though their sum exceeds 272K.
        XCTAssertEqual(result.total.dollars, Decimal(string: "1.786"))
        XCTAssertEqual(result.total.standardDollars, Decimal(string: "1.615"))
        XCTAssertEqual(result.total.models, ["gpt-6.3-astra", "gpt-6.2-sol"])
        XCTAssertEqual(result.total.tiers, ["Standard", "Fast"])
        XCTAssertEqual(result.total.inputTokens, 360000)
    }

    func testCodexCacheWriteIsPartOfInputAndReasoningIsPartOfOutput() throws {
        let event = CodexParser().parse(line: """
        {"type":"turn.completed","usage":{"input_tokens":1000,"cached_input_tokens":700,"cache_write_input_tokens":200,"output_tokens":50,"reasoning_output_tokens":44}}
        """).first
        guard case .completed(_, _, var usage?) = event else { return XCTFail() }
        XCTAssertEqual(cost("gpt-6.3-astra", usage), Decimal(string: "0.00508"))
        usage.longCacheWriteTokens = 100
        XCTAssertEqual(cost("gpt-6.3-astra", usage), Decimal(string: "0.00608"))
        usage.longCacheWriteTokens = 300
        XCTAssertNil(cost("gpt-6.3-astra", usage))
    }

    func testLongContextBoundaryAndModelAliases() {
        var u = TokenUsage(inputTokens: 272000, outputTokens: 100, cachedInputTokens: 1000)
        XCTAssertEqual(cost("gpt-6.3-astra", u), Decimal(string: "2.1724"))
        u.inputTokens = 272001
        XCTAssertEqual(cost("openai/gpt-6.3-astra-2026-12-01", u), Decimal(string: "4.342816"))
        u.serviceTier = "priority"
        XCTAssertEqual(cost("gpt-6.3-astra", u), Decimal(string: "8.685632"))
        XCTAssertNil(cost("gpt-6.3-astra-unknown", u))
        u.serviceTier = "unrecognized"
        XCTAssertNil(cost("gpt-6.3-astra", u))
    }

    func testCodexWithoutRolloutUsesStoredDeltasAndLaunchModels() {
        let rows = events([.started(externalID: "a", model: "gpt-6.3-astra"), finished(1000, 50, cache: 500),
                           .started(externalID: "a", model: "gpt-6.2-sol"), finished(2000, 60, cache: 1500)])
        let report = SessionUsage.read(agent: .codex, events: rows, configDir: nil, demo: true)
        XCTAssertEqual(report?.total.inputTokens, 2000)
        XCTAssertEqual(report?.lastTurn.output.tokens, 10)
        XCTAssertEqual(report?.lastTurn.reads.tokens, 1000)
        XCTAssertEqual(report?.lastTurn.dollars, Decimal(string: "0.0002"))
        XCTAssertEqual(report?.total.dollars, Decimal(string: "0.0064"))
        XCTAssertEqual(report?.total.estimated, true)
    }

    func testClaudeCacheDurationsAndCLIReportedTotal() throws {
        let result = ClaudeCodeParser().parse(line: """
        {"type":"result","subtype":"success","usage":{"input_tokens":100,"cache_creation_input_tokens":300,"cache_read_input_tokens":500,"cache_creation":{"ephemeral_5m_input_tokens":200,"ephemeral_1h_input_tokens":100},"output_tokens":30}}
        """)
        guard case .completed(_, _, var usage?) = result.first else { return XCTFail() }
        XCTAssertEqual(usage.inputTokens, 900)
        XCTAssertEqual(cost("claude-opus-5-5", usage), Decimal(string: "0.0029"))
        usage.costUSD = 0.0123
        let rows = events([.completed(result: "", isError: false, usage: usage),
                           .completed(result: "", isError: false, usage: usage)])
        let report = SessionUsage.read(agent: .claudeCode, events: rows, configDir: nil, demo: true)
        XCTAssertEqual(report?.total.inputTokens, 1800)
        XCTAssertEqual(report?.total.reported, true)
        XCTAssertEqual(report?.total.dollars, Decimal(string: "0.0246"))
    }

    func testAntigravityGeminiAndIncompletePricing() throws {
        let event = AntigravityParser().parse(line: """
        {"event":"result","result":{"status":"SUCCESS","usage":{"promptTokenCount":1000,"candidatesTokenCount":40,"thoughtsTokenCount":10,"cachedContentTokenCount":800}}}
        """)
        guard case .completed(_, _, let usage?) = event.first else { return XCTFail() }
        XCTAssertEqual(cost("gemini-4-neon-xhigh", usage), Decimal(string: "0.00147"))
        let rows = events([.started(externalID: "a", model: "gemini-4-neon-xhigh")] + event
                          + [.started(externalID: "b", model: "custom")] + event)
        let report = try XCTUnwrap(SessionUsage.read(agent: .antigravity, events: rows, configDir: nil, demo: true))
        XCTAssertNil(report.total.dollars)
        XCTAssertEqual(report.total.inputTokens, 2000)
    }
}
