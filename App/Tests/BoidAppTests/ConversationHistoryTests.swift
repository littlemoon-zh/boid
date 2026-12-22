import BoidCore
import Foundation
import Testing
@testable import BoidApp

struct ConversationHistoryTests {
    private func prompt(_ id: Int, _ text: String, from: String = Address.human) -> TranscriptItem {
        TranscriptItem(id: "m\(id)", date: .now, kind: .prompt(from: from), text: text)
    }

    private func event(_ id: Int, _ value: AgentEvent) -> TranscriptItem {
        TranscriptItem(id: "e\(id)", date: .now, kind: .event(value), text: value.displayText)
    }

    @Test func oneMarkerPerPromptWithFinalReplyAndStableIDs() {
        let rows = [
            prompt(5, "Same question", from: "bot:general"),
            event(1, .text("Checking…")),
            event(2, .toolUse(name: "Read", detail: "notes.md")),
            event(3, .image(URL(fileURLWithPath: "/tmp/screenshot.jpg"))),
            event(4, .text("Final answer")),
            event(5, .completed(result: "Final answer", isError: false, usage: nil)),
            prompt(6, "Same question"),
            event(6, .completed(result: "Failed", isError: true, usage: nil)),
            prompt(7, "Next")
        ]
        let history = ConversationHistory(session: rows)
        #expect(history.turns.map(\.id) == ["m5", "m6", "m7"])
        #expect(history.turns.map(\.fromUser) == [false, true, true])
        #expect(history.turns.map(\.reply) == ["Final answer", "Failed", ""])
        #expect(history.rows.map(\.turn) == [0, 0, 0, 0, 0, 1, 1, 2])
        #expect(history.rows.last?.id == history.turns.last?.id)
    }

    @Test func notificationAndBotConversationStayNavigable() throws {
        func message(_ id: Int, _ sender: String, _ body: String, kind: String = "chat") throws -> MailMessage {
            let data: [String: Any] = ["id": id, "sender": sender, "recipient": sender == "human" ? "bot:g" : "human",
                                       "kind": kind, "body": body, "createdAt": 1]
            return try JSONDecoder().decode(MailMessage.self, from: JSONSerialization.data(withJSONObject: data))
        }
        let history = ConversationHistory(bot: try [
            message(1, "bot:g", "Welcome"),
            message(2, "human", "Please review"),
            message(3, "bot:g", "Reviewed"),
            message(4, "bot:g", "Task done", kind: "done")
        ])
        #expect(history.turns.map(\.id) == ["m1", "m2", "m4"])
        #expect(history.turns.map(\.fromUser) == [false, true, false])
        #expect(history.turns[1].reply == "Reviewed")
    }

    @Test func bookmarksSurviveGrowthWithoutStoringMessageText() {
        let rows = (1...500).map { prompt($0, "Personal question \($0)") }
        let first = ConversationHistory(session: Array(rows.prefix(200)))
        var saved = TurnBookmarks()
        saved.toggle(first.turns[147].id)
        var restored = TurnBookmarks(rawValue: saved.rawValue)
        let all = ConversationHistory(session: rows)
        #expect(all.turns.count == 500)
        #expect(restored.contains(all.turns[147].id))
        #expect(saved.rawValue == "m148")
        restored.toggle("m148")
        #expect(restored.rawValue.isEmpty)
    }

    @Test func previewIsPlainTextAndBounded() {
        let text = ConversationTurn.excerpt("**Answer** [报告](file:///tmp/private.txt)")
        #expect(text == "Answer 报告")
        #expect(ConversationTurn.excerpt(String(repeating: "a", count: 4000)).count == 512)
        #expect(ConversationHistory<TranscriptItem>(session: []).turns.isEmpty)
    }

    @Test func previewSeparatesBlocksWithoutBreakingInlineFormatting() {
        let markdown = "## Summary\n\n- **Saved**.\n- A `second` point\n\nDone!"
        #expect(ConversationTurn.excerpt(markdown) == "Summary Saved. A second point Done!")
    }
}
