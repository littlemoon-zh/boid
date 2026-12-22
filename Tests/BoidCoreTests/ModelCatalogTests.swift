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
        XCTAssertEqual(selected.model, "gpt-6.3-astra")
        XCTAssertEqual(selected.effort, .ultra)
        XCTAssertEqual(args, ["codex", "app-server", "--listen", "stdio://"])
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

    func testClaudeUpdateRequirementsAreNotSelectableAndExpireOnUpgrade() throws {
        let reply = #"""
        {"response":{"subtype":"success","response":{"claude_code_version":"2.1.99","models":[
          {"value":"default","resolvedModel":"claude-opus-5-5"},
          {"value":"opus","resolvedModel":"claude-opus-5-5","displayName":"Opus 5.5"},
          {"value":"cc-update-required-1","displayName":"Opus 5.6 (disabled)"},
          {"value":"locked","displayName":"Locked","disabled":true}
        ]}}}
        """#
        let cache = Data(#"""
        {"additionalModelOptionsCache":[
          {"value":"cc-update-required-1","disabled":true,"label":"Opus 5.6 (disabled)","description":"Update to 2.1.354+ to use Opus 5.6"},
          {"value":"cc-update-required-2","disabled":true,"label":"Sonnet 5.6 (disabled)","description":"Update to 2.1.354+ to use Sonnet 5.6"},
          {"value":"cc-update-required-3","disabled":true,"label":"Opus 5.5 (disabled)","description":"Update to 2.1.354+"},
          {"value":"unknown","disabled":true,"label":"Other","description":"Requires 2.1.354"},
          {"value":"cc-update-required-4","disabled":true,"label":"Missing version"}
        ]}
        """#.utf8)
        let old = try XCTUnwrap(ModelCatalog.parse(Data(reply.utf8), agent: .claudeCode, claudeModelCache: cache))
        XCTAssertEqual(old.cliVersion, "2.1.99")
        XCTAssertEqual(old.options.map(\.id), ["claude-opus-5-5"])
        XCTAssertEqual(old.updateRequirements.map(\.name), ["Opus 5.6", "Sonnet 5.6"])
        XCTAssertEqual(old.updateRequirements.map(\.minimumVersion), ["2.1.354", "2.1.354"])
        let upgraded = reply.replacingOccurrences(of: "2.1.99", with: "2.1.354")
        let new = try XCTUnwrap(ModelCatalog.parse(Data(upgraded.utf8), agent: .claudeCode, claudeModelCache: cache))
        XCTAssertTrue(new.updateRequirements.isEmpty)
        let broken = try XCTUnwrap(ModelCatalog.parse(Data(reply.utf8), agent: .claudeCode, claudeModelCache: Data()))
        XCTAssertEqual(broken.options, old.options)
        XCTAssertTrue(broken.updateRequirements.isEmpty)
    }

    func testClaudeLatestAliasAndRecommendedModelCanDiffer() throws {
        let reply = Data(#"""
        {"response":{"subtype":"success","response":{"claude_code_version":"2.1.355","models":[
          {"value":"default","resolvedModel":"claude-opus-5-5"},
          {"value":"opus","resolvedModel":"claude-opus-5-6","displayName":"Opus 5.6","supportedEffortLevels":["low","xhigh","max"]},
          {"value":"claude-opus-5-5","resolvedModel":"claude-opus-5-5","displayName":"Opus 5.5"}
        ]}}}
        """#.utf8)
        let list = try XCTUnwrap(ModelCatalog.parse(reply, agent: .claudeCode))
        XCTAssertEqual(list.option(for: "opus")?.selection(effort: .xhigh).model, "claude-opus-5-6")
        XCTAssertEqual(list.options.filter(\.recommended).map(\.name), ["Opus 5.5"])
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
        XCTAssertEqual(args, ["agy", "acp"])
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
