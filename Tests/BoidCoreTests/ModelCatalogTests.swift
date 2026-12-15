import XCTest
@testable import BoidCore

final class ModelCatalogTests: XCTestCase {
    func testCodexRespectsModelOrderVisibilityAndActualCLIArg() throws {
        let reply = Data(#"""
        {"id":2,"result":{"data":[
          {"id":"row-1","model":"gpt-6.3-astra","displayName":"GPT-6.3-Astra","isDefault":true,
           "supportedReasoningEfforts":[{"reasoningEffort":"high"},{"reasoningEffort":"max"},{"reasoningEffort":"ultra"}]},
          {"id":"hidden","hidden":true},
          {"model":"gpt-6.3-astra","displayName":"Duplicate"},
          {"model":"gpt-6.1-terra","displayName":"GPT-6.1 Terra","supportedReasoningEfforts":[{"reasoningEffort":"low"}]}
        ]}}
        """#.utf8)
        let list = try XCTUnwrap(ModelCatalog.parse(reply, agent: .codex))
        XCTAssertEqual(list.options.map(\.name), ["GPT-6.3 Astra", "GPT-6.1 Terra"])
        XCTAssertTrue(list.options[0].recommended)
        XCTAssertEqual(list.efforts(for: "gpt-6.3-astra"), [.high, .max, .ultra])
        XCTAssertEqual(list.options[1].selection(effort: .ultra).effort, .low)
        let selected = list.options[0].selection(effort: .ultra)
        let args = CodexAdapter().command(for: .init(prompt: "task", workdir: "/w", model: selected.model, effort: selected.effort)).arguments
        XCTAssertTrue(args.contains("gpt-6.3-astra"))
        XCTAssertTrue(args.contains(#"model_reasoning_effort="ultra""#))
        XCTAssertFalse(args.contains("row-1"))
    }

    func testClaudeAliasesAndPerModelThinkingLevels() throws {
        let reply = Data(#"""
        {"response":{"subtype":"success","response":{"models":[
          {"value":"default","resolvedModel":"claude-opus-5-5"},
          {"value":"opus","resolvedModel":"claude-opus-5-5","displayName":"Opus 5.5","supportedEffortLevels":["low","high","max"]},
          {"value":"older","displayName":"Older","supportsEffort":false}
        ]}}}
        """#.utf8)
        let list = try XCTUnwrap(ModelCatalog.parse(reply, agent: .claudeCode))
        XCTAssertEqual(list.options.count, 2)
        let item = try XCTUnwrap(list.option(for: "opus"))
        XCTAssertEqual(item.name, "Opus 5.5")
        XCTAssertEqual(item.id, "claude-opus-5-5")
        XCTAssertTrue(item.recommended)
        XCTAssertEqual(item.selection(effort: .xhigh).effort, .high)
        XCTAssertNil(list.options[1].selection(effort: .high).effort)
        XCTAssertEqual(list.efforts(for: "older"), [])
    }

    func testAntigravityGroupsExactVariantIDsAndPreservesOtherLabels() throws {
        let reply = Data("""
        Fetching available models...
        gemini-4-carbon-medium\tGemini 4 Carbon (Medium)
        gemini-4-carbon-low\tGemini 4 Carbon (Low)
        gemini-pro-orchestrator\tOrchestrator (Carbon)
        gemini-4-carbon-high\tGemini 4 Carbon (High)
        """.utf8)
        let list = try XCTUnwrap(ModelCatalog.parse(reply, agent: .antigravity))
        XCTAssertEqual(list.options.map(\.name), ["Gemini 4 Carbon", "Orchestrator (Carbon)"])
        let item = try XCTUnwrap(list.option(for: "gemini-4-carbon-low"))
        XCTAssertEqual(item.efforts, [.low, .medium, .high])
        XCTAssertEqual(item.selection(effort: nil).model, "gemini-4-carbon-medium")
        let chosen = item.selection(effort: .xhigh)
        XCTAssertEqual(chosen.model, "gemini-4-carbon-high")
        XCTAssertEqual(chosen.effort, .high)
        let args = AntigravityAdapter().command(for: .init(prompt: "task", workdir: "/w", model: chosen.model, effort: chosen.effort)).arguments
        XCTAssertEqual(Array(args.suffix(6)), ["--model", "gemini-4-carbon-high", "--effort", "high", "-p", "task"])
    }

    func testUnknownModelAndUnavailableCatalog() {
        for agent in AgentKind.allCases {
            XCTAssertNil(ModelCatalog.parse(Data("not logged in".utf8), agent: agent))
            XCTAssertNil(ModelCatalog.parse(Data(#"{"error":"unavailable"}"#.utf8), agent: agent))
            let empty = ModelCatalog(agent: agent, options: [])
            XCTAssertNil(empty.option(for: "my-custom-model"))
            XCTAssertFalse(empty.efforts(for: "my-custom-model").isEmpty)
        }
    }

    func testModelAndEffortSurviveProjectDefaultsAndBootstrapping() {
        let project = Project(name: "UI", path: "/ui", defaultAgent: .codex, defaultModel: "gpt-6.3-astra", defaultEffort: .ultra)
        var draft = NewSession.defaults(for: project, prompt: "review")
        XCTAssertEqual(draft.preparedForSend()?.effort, .ultra)
        draft.setAgent(.claudeCode)
        XCTAssertEqual(draft.effort, .max)
        XCTAssertNil(draft.model)
    }
}
