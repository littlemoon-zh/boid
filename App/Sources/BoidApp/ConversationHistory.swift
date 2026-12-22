import BoidCore
import Foundation

/// The rail and transcript use the same stable mailbox IDs. A tool call,
/// progress update or screenshot belongs to the turn that initiated it.
struct ConversationHistory<Item> {
    struct Row: Identifiable {
        let id: String
        let item: Item
        let turn: Int?
    }

    private(set) var rows: [Row] = []
    private(set) var turns: [ConversationTurn] = []

    init(session: [TranscriptItem]) where Item == TranscriptItem {
        for item in session {
            switch item.kind {
            case .prompt(let sender):
                turns.append(ConversationTurn(id: item.id, prompt: item.text, fromUser: sender == Address.human))
            case .event(.text(let text)), .event(.completed(let text, true, _)),
                 .event(.rateLimited(let text, _)):
                answer(text)
            case .event(.completed(_, false, _)): continue
            default: break
            }
            rows.append(Row(id: item.id, item: item, turn: turns.indices.last))
        }
    }

    init(bot: [MailMessage]) where Item == MailMessage {
        for message in bot {
            let id = "m\(message.id)"
            if message.sender == Address.human {
                turns.append(ConversationTurn(id: id, prompt: message.body))
            } else if turns.isEmpty || message.kind == .done {
                // A bot can also post a standalone notification without a prompt.
                turns.append(ConversationTurn(id: id, prompt: message.body, fromUser: false))
            } else {
                answer(message.body)
            }
            rows.append(Row(id: id, item: message, turn: turns.indices.last))
        }
    }

    private mutating func answer(_ text: String) {
        guard let index = turns.indices.last, !text.isEmpty else { return }
        turns[index].reply = text
    }
}

struct ConversationTurn: Identifiable, Equatable {
    let id: String
    let prompt: String
    var fromUser = true
    var reply = ""

    // Parse only the hovered excerpt. Never render an entire report, load
    // remote resources or display the Markdown destination in the preview.
    static func excerpt(_ source: String) -> String {
        let prefix = String(source.prefix(512))
        var text = prefix
        if let parsed = try? AttributedString(markdown: prefix) {
            // Foundation drops newlines between Markdown blocks. Preserve a
            // word boundary between paragraphs, headings and list items.
            text = ""
            var block: Int?
            for run in parsed.runs {
                let next = run.presentationIntent?.components.first?.identity
                if block != next && !text.isEmpty { text.append(" ") }
                text += String(parsed[run.range].characters)
                block = next
            }
        }
        return text.replacingOccurrences(of: "\u{FFFC}", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// Only local message IDs are stored. Text, agent output and attachments
/// stay in the original conversation.
struct TurnBookmarks: RawRepresentable, Equatable {
    private var ids: Set<String>

    init(rawValue: String = "") {
        ids = Set(rawValue.split(separator: ",").map(String.init))
    }

    var rawValue: String { ids.sorted().joined(separator: ",") }

    func contains(_ id: String) -> Bool { ids.contains(id) }

    mutating func toggle(_ id: String) {
        if ids.remove(id) == nil { ids.insert(id) }
    }
}
