import Foundation
import SwiftUI

/// Foundation preserves inline attributes but SwiftUI Text does not lay out
/// block-level presentation intents. Group those runs into native views.
struct ReplyDocument {
    struct Block: Identifiable {
        enum Style: Equatable {
            case paragraph, heading(Int), rule, code(String?), table
        }
        let id: Int
        var style = Style.paragraph
        var text: AttributedString
        var depth = 0
        var marker: String?
        var quoted = false
        var table: [[AttributedString]] = []
        var columns: [PresentationIntent.TableColumn] = []
    }

    enum Fragment: Equatable {
        case text(AttributedString)
        case image(URL, String)
    }

    /// Foundation marks Markdown images with imageURL, but SwiftUI Text only
    /// draws the alt text. Split around those runs without losing text styles.
    static func fragments(_ text: AttributedString, directory: String) -> [Fragment] {
        var parts: [Fragment] = []
        for (url, range) in text.runs[\.imageURL] {
            var part = AttributedString(text[range])
            if let url {
                let alt = String(part.characters).replacingOccurrences(of: "\u{FFFC}", with: "")
                if let file = ReplyLink.file(url, directory: directory) {
                    parts.append(.image(file, alt))
                    continue
                }
                // Do not load a tracking pixel just because a reply appeared.
                part = AttributedString(alt.isEmpty ? (url.host ?? "Image") : alt)
                if ReplyLink.supported(url) { part.link = url }
            }
            parts.append(.text(part))
        }
        return parts
    }

    private(set) var blocks: [Block] = []

    init(_ source: String) {
        guard !source.isEmpty, let parsed = try? AttributedString(markdown: source) else {
            blocks = [Block(id: 0, text: AttributedString(source))]
            return
        }
        var seenItems = Set<Int>()
        let escapedStars = source.contains("\\*")
        for (intent, range) in parsed.runs[\.presentationIntent] {
            guard let parts = intent?.components, let leaf = parts.first else { continue }
            var block = Block(id: leaf.identity, text: "")
            var ordinal: Int?
            var first = false
            for component in parts {
                switch component.kind {
                case .header(let level): block.style = .heading(level)
                case .codeBlock(let language):
                    block.style = .code(language)
                    block.text = AttributedString(parsed[range].characters)
                case .thematicBreak: block.style = .rule
                case .blockQuote: block.quoted = true
                case .listItem(let number):
                    block.depth += 1
                    if ordinal == nil {
                        ordinal = number
                        first = seenItems.insert(component.identity).inserted
                    }
                case .orderedList, .unorderedList:
                    if first, let ordinal {
                        block.marker = component.kind == .orderedList ? "\(ordinal)." : "•"
                        first = false
                    }
                case .table(let columns):
                    block.style = .table
                    block.columns = columns
                default: break
                }
            }
            if case .code = block.style {
                blocks.append(block)
                continue
            }
            block.text = Self.inline(parsed[range], escapedStars: escapedStars)
            if case .tableCell(let column) = leaf.kind,
               let tableID = parts.first(where: { if case .table = $0.kind { true } else { false } })?.identity {
                let row = parts.compactMap { component -> Int? in
                    if case .tableRow(let index) = component.kind { return index }
                    return nil
                }.first ?? 0
                if blocks.last?.id != tableID {
                    blocks.append(Block(id: tableID, style: .table, text: "", depth: block.depth,
                                        marker: block.marker, quoted: block.quoted, columns: block.columns))
                }
                let index = blocks.count - 1
                while blocks[index].table.count <= row {
                    blocks[index].table.append(Array(repeating: "", count: block.columns.count))
                }
                if column < block.columns.count { blocks[index].table[row][column] = block.text }
            } else {
                blocks.append(block)
            }
        }
        if blocks.isEmpty { blocks = [Block(id: 0, text: AttributedString(source))] }
    }

    private static func inline(_ source: AttributedSubstring, escapedStars: Bool) -> AttributedString {
        var result = AttributedString()
        for run in source.runs {
            let intent = run.inlinePresentationIntent ?? []
            if intent.contains(.softBreak) || intent.contains(.lineBreak) {
                result += AttributedString("\n")
                continue
            }
            var part = AttributedString(source[run.range])
            part.presentationIntent = nil
            if intent.contains(.code) {
                part.backgroundColor = Color.secondary.opacity(0.11)
            }
            if let link = part.link, !ReplyLink.supported(link) { part.link = nil }
            if !escapedStars && !intent.contains(.code) && part.characters.contains("*") {
                part = fixStrongDelimiters(part)
            }
            result += part
        }
        return result
    }

    /// CommonMark leaves delimiters literal when a closing punctuation mark
    /// meets a letter without a space. This is common in Chinese agent replies.
    /// Only repair those residual pairs in a single non-code formatting run.
    private static func fixStrongDelimiters(_ part: AttributedString) -> AttributedString {
        let text = String(part.characters)
        guard let attributes = part.runs.first?.attributes else { return part }
        var cursor = text.startIndex
        var result = AttributedString()
        for match in text.matches(of: /\*\*([^*\n]+)\*\*/) {
            let body = match.1
            let before = text[..<match.range.lowerBound].last
            let after = text[match.range.upperBound...].first
            guard body.first?.isWhitespace == false, body.last?.isWhitespace == false,
                  (body.last?.isPunctuation == true && after?.isLetter == true) ||
                  (body.first?.isPunctuation == true && before?.isLetter == true) else { continue }
            result += AttributedString(String(text[cursor..<match.range.lowerBound]), attributes: attributes)
            var strong = AttributedString(String(body), attributes: attributes)
            strong.inlinePresentationIntent = (strong.inlinePresentationIntent ?? []).union(.stronglyEmphasized)
            result += strong
            cursor = match.range.upperBound
        }
        result += AttributedString(String(text[cursor...]), attributes: attributes)
        return result
    }
}

enum ReplyLink {
    static func supported(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "https", "http": return url.host != nil
        case "file", nil:
            return (url.host == nil || url.host == "" || url.host == "localhost") && !url.path.isEmpty
        default: return false
        }
    }

    static func file(_ url: URL, directory: String) -> URL? {
        guard supported(url), url.scheme == nil || url.isFileURL else { return nil }
        let base = URL(fileURLWithPath: directory, isDirectory: true)
        let path = (url.path as NSString).expandingTildeInPath
        return URL(fileURLWithPath: path, relativeTo: base).standardizedFileURL
    }
}
