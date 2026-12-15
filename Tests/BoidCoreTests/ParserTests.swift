import XCTest
@testable import BoidCore

final class ParserTests: XCTestCase {
    func testClaudeCodeStream() throws {
        let events = try Fixture.parse("claude-success.jsonl", with: ClaudeCodeParser())
        XCTAssertEqual(events, [
            .started(externalID: "c0ffee00-1111-2222-3333-444455556666", model: "claude-sonnet-5-5"),
            .text("I'll look at the project layout first."),
            .toolUse(name: "Bash", detail: "ls -la"),
            .text("The folder is empty.\nNothing to change."),
            .completed(result: "The folder is empty.\nNothing to change.", isError: false,
                       usage: TokenUsage(inputTokens: 1200, outputTokens: 85, costUSD: 0.0123)),
        ])
    }

    func testClaudeCodeRateLimit() throws {
        let events = try Fixture.parse("claude-ratelimit.jsonl", with: ClaudeCodeParser())
        XCTAssertEqual(events.last, .rateLimited(message: "Claude AI usage limit reached|1765450800",
                                                 resetsAt: Date(timeIntervalSince1970: 1_765_450_800)))
    }

    func testCodexStream() throws {
        let events = try Fixture.parse("codex-success.jsonl", with: CodexParser())
        XCTAssertEqual(events, [
            .started(externalID: "0199a213-81c0-7800-8aa1-bbab2a035a53", model: nil),
            .toolUse(name: "command", detail: "bash -lc ls"),
            .toolUse(name: "file_change", detail: "README.md"),
            .text("Updated the README."),
            .completed(result: "Updated the README.", isError: false,
                       usage: TokenUsage(inputTokens: 24763, outputTokens: 122,
                                         cachedInputTokens: 24448, reasoningOutputTokens: 64)),
        ])
    }

    func testCodexFailedTurnWithQuota() throws {
        let events = try Fixture.parse("codex-failed.jsonl", with: CodexParser())
        XCTAssertEqual(events[1], .notice("Reconnecting... 1/5"))
        guard case .rateLimited(let message, let resetsAt)? = events.last else {
            return XCTFail("expected a rate limit, got \(String(describing: events.last))")
        }
        XCTAssertTrue(message.contains("usage limit"))
        XCTAssertNil(resetsAt)
    }

    func testAntigravityStream() throws {
        let events = try Fixture.parse("antigravity-success.jsonl", with: AntigravityParser())
        XCTAssertEqual(events, [
            .started(externalID: nil, model: "gemini-3-pro"),
            .sessionIdentified("conv-42"),
            .toolUse(name: "run_command", detail: "ls"),
            .text("All done."),
            .completed(result: "All done.", isError: false, usage: TokenUsage(inputTokens: 900, outputTokens: 12)),
        ])
    }

    func testAntigravityError() throws {
        let events = try Fixture.parse("antigravity-error.jsonl", with: AntigravityParser())
        XCTAssertEqual(events.last, .completed(result: "unknown model: nope", isError: true, usage: nil))
    }

    func testAntigravityNestedStream() throws {
        // The documented shape: each payload sits under the event's own name.
        let events = try Fixture.parse("antigravity-nested.jsonl", with: AntigravityParser())
        XCTAssertEqual(events, [
            .started(externalID: "c-7", model: "gemini-3-pro"),
            .sessionIdentified("c-7"),
            .text("Hello there."),
            .completed(result: "Hello there.", isError: false, usage: TokenUsage(inputTokens: 50, outputTokens: 3)),
        ])
    }

    func testAntigravityPlainTextAndSilence() {
        let plain = AntigravityParser()
        XCTAssertEqual(plain.parse(line: "Hi, I am Gemini."), [])
        XCTAssertEqual(plain.finish(), [.text("Hi, I am Gemini."),
                                        .completed(result: "Hi, I am Gemini.", isError: false, usage: nil)])
        guard case .completed(_, true, _)? = AntigravityParser().finish().last else {
            return XCTFail("an empty run must be reported as a failure")
        }
    }

    func testGarbageLinesAreIgnored() {
        for parser in AgentKind.allCases.map({ $0.defaultAdapter().makeParser() }) {
            XCTAssertEqual(parser.parse(line: "not json"), [])
            XCTAssertEqual(parser.parse(line: ""), [])
            XCTAssertEqual(parser.parse(line: "[1,2]"), [])
        }
    }

    func testRateLimitDetector() {
        XCTAssertTrue(RateLimitDetector.isRateLimit("429 Too Many Requests"))
        XCTAssertTrue(RateLimitDetector.isRateLimit("RESOURCE_EXHAUSTED: quota exceeded"))
        XCTAssertFalse(RateLimitDetector.isRateLimit("file not found"))
        XCTAssertNil(RateLimitDetector.resetDate(in: "no epoch here"))
    }
}

final class AdapterCommandTests: XCTestCase {
    let account = Account(agent: .claudeCode, name: "work", configDir: "/accounts/work")

    func testClaudeCodeCommand() {
        let spec = ClaudeCodeAdapter().command(for: LaunchRequest(
            prompt: "fix the bug", workdir: "/w", model: "opus", resumeID: "s-1", account: account))
        XCTAssertEqual(spec.executable, "/usr/bin/env")
        XCTAssertEqual(spec.arguments, ["claude", "-p", "fix the bug", "--output-format", "stream-json", "--verbose",
                                        "--model", "opus", "--resume", "s-1"])
        XCTAssertEqual(spec.environment, ["CLAUDE_CONFIG_DIR": "/accounts/work"])
        XCTAssertEqual(spec.workdir, "/w")
    }

    func testCodexCommandPutsOptionsBeforeResume() {
        let fresh = CodexAdapter(binary: "/opt/codex").command(for: LaunchRequest(prompt: "hi", workdir: "/w"))
        XCTAssertEqual(fresh.executable, "/opt/codex")
        XCTAssertEqual(fresh.arguments, ["exec", "--json", "--skip-git-repo-check", "--sandbox", "workspace-write", "hi"])

        let resumed = CodexAdapter().command(for: LaunchRequest(
            prompt: "more", workdir: "/w", model: "gpt-5", resumeID: "t-9", account: account))
        XCTAssertEqual(resumed.arguments, ["codex", "exec", "--json", "--skip-git-repo-check", "--sandbox",
                                           "workspace-write", "--model", "gpt-5", "resume", "t-9", "more"])
        XCTAssertEqual(resumed.environment, ["CODEX_HOME": "/accounts/work"])
    }

    func testAntigravityCommandPutsPromptLast() {
        let spec = AntigravityAdapter().command(for: LaunchRequest(
            prompt: "go", workdir: "/w", model: "gemini-3-pro", resumeID: "conv-1", account: account))
        XCTAssertEqual(spec.arguments, ["agy", "--output-format", "stream-json", "--model", "gemini-3-pro",
                                        "--conversation", "conv-1", "-p", "go"])
        XCTAssertEqual(spec.environment, [:], "HOME isolation is opt-in until verified")
    }

    func testShellLineQuoting() {
        let spec = CommandSpec(executable: "/usr/bin/env", arguments: ["claude", "-p", "it's done"], workdir: "/")
        XCTAssertEqual(spec.shellLine, "/usr/bin/env claude -p 'it'\\''s done'")
        XCTAssertEqual(AgentKind.codex.interactiveResumeCommand(externalID: "abc-1"), "codex resume abc-1")
    }
}

final class InstructionsTests: XCTestCase {
    func testMergeKeepsUserContentAndReplacesBoidBlock() {
        let first = Instructions.merge(existing: "# My notes\n", block: "v1")
        XCTAssertEqual(first, "# My notes\n\n<!-- boid:begin -->\nv1\n<!-- boid:end -->\n")
        let second = Instructions.merge(existing: first, block: "v2")
        XCTAssertEqual(second, "# My notes\n\n<!-- boid:begin -->\nv2\n<!-- boid:end -->\n")
    }

    func testWriteUsesEachAgentsFileName() throws {
        let dir = try temporaryDirectory()
        for agent in AgentKind.allCases {
            let path = try Instructions.write(agent: agent, spec: "Do X", memory: "User prefers Swift", workdir: dir)
            XCTAssertTrue(path.hasSuffix(agent.instructionsFileName))
            let text = try String(contentsOfFile: path, encoding: .utf8)
            XCTAssertTrue(text.contains("User prefers Swift"))
            XCTAssertTrue(text.contains("## Your task\n\nDo X"))
        }
    }
}
