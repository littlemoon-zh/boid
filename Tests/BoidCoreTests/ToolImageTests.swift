import Foundation
import XCTest
@testable import BoidCore

final class ToolImageTests: XCTestCase {
    private let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    func testToolResultsPersistAsSmallReferences() throws {
        let codex = CodexAdapter().makeParser(savingImagesTo: root)
        let claude = ClaudeCodeAdapter().makeParser(savingImagesTo: root)
        let image = #"{"type":"image","mimeType":"image/png","data":"\#(png)"}"#
        let inner = #"{"content":[\#(image)]}"#
        let wrapped = String(decoding: try JSONEncoder().encode(inner), as: UTF8.self)
        let events = codex.parse(line: #"{"type":"item.completed","item":{"type":"mcp_tool_call","result":{"content":[\#(image),{"type":"text","text":\#(wrapped)}]}}}"#)
        let echo = claude.parse(line: #"{"type":"user","message":{"content":[{"type":"tool_result","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(png)"}}]}]}}"#)
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(echo.count, 1)
        for event in events + echo {
            guard case .image(let url) = event else { return XCTFail("Missing image") }
            XCTAssertEqual(try Data(contentsOf: url), Data(base64Encoded: png))
            let payload = try JSONEncoder().encode(event)
            XCTAssertFalse(String(decoding: payload, as: UTF8.self).contains(png))
            XCTAssertEqual(try JSONDecoder().decode(AgentEvent.self, from: payload), event)
        }
        XCTAssertEqual(codex.parse(line: #"{"type":"item.completed","item":{"type":"mcp_tool_call","result":{"content":[{"type":"image","mimeType":"image/jpeg","data":"abcd[truncated]efgh"}]}}}"#), [])
    }

    func testOnlyStandaloneBrowserDirectiveIsHidden() {
        let parser = CodexParser()
        XCTAssertEqual(parser.parse(line: #"{"type":"item.completed","item":{"type":"agent_message","text":"Done"}}"#), [.text("Done")])
        XCTAssertEqual(parser.parse(line: #"{"type":"item.completed","item":{"type":"agent_message","text":"::browser-complete{title=\"Captured screenshot\"}"}}"#), [])
        XCTAssertFalse(CodexParser.isBrowserCompletion("Example: ::browser-complete{title=\"Test\"}"))
        guard case .completed(let result, _, _)? = parser.parse(line: #"{"type":"turn.completed"}"#).last
        else { return XCTFail("Missing result") }
        XCTAssertEqual(result, "Done")
    }

    func testTruncatedScreenshotMatchesOnlyItsOwnThreadCallAndTime() throws {
        let id = UUID().uuidString.lowercased()
        let now = Date()
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy/MM/dd"
        let dir = root.appendingPathComponent("sessions/" + date.string(from: now))
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let data = """
        {"type":"event_msg","payload":{"type":"item_completed","started_at_ms":\(Int(now.timeIntervalSince1970 * 1000)),"item":{"id":"correct","type":"McpToolCall","server":"cua_repl","tool":"js","arguments":{"title":"Test"}}}}
        {"type":"response_item","payload":{"type":"function_call_output","call_id":"wrong","output":[{"type":"input_image","image_url":"data:image/png;base64,\(png)"}]}}
        {"type":"response_item","payload":{"type":"message","content":[{"type":"input_image","image_url":"data:image/png;base64,\(png)"}]}}
        {"type":"response_item","payload":{"type":"function_call_output","call_id":"correct","output":[{"type":"input_image","image_url":"data:image/png;base64,\(png)"},{"type":"input_image","image_url":"https://example.com/ignore.png"}]}}
        """
        try Data(data.utf8).write(to: dir.appendingPathComponent("rollout-date-\(id).jsonl"))
        var rows = [
            StoredEvent(id: 1, sessionID: "s", event: .started(externalID: id, model: nil), createdAt: now),
            StoredEvent(id: 2, sessionID: "s", event: .toolUse(name: "cua_repl.js", detail: #"{"title":"Test"}"#), createdAt: now)
        ]
        func read(_ home: URL) -> [Int64: [URL]] {
            CodexScreenshots.read(events: rows, configDir: home.path, directory: root.appendingPathComponent("media"))
        }
        XCTAssertTrue(read(root.appendingPathComponent("another-account")).isEmpty)
        let result = read(root)
        let files = try XCTUnwrap(result[2])
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(try Data(contentsOf: files[0]), Data(base64Encoded: png))
        XCTAssertEqual(read(root), result)
        rows.append(StoredEvent(id: 3, sessionID: "s", event: .image(files[0]), createdAt: now))
        XCTAssertTrue(read(root).isEmpty)
        rows.removeLast()
        rows[1].createdAt = now.addingTimeInterval(100)
        XCTAssertTrue(read(root).isEmpty)
    }
}
