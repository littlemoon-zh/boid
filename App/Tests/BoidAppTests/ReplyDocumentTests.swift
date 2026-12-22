import Foundation
import SwiftUI
import Testing
@testable import BoidApp

struct ReplyDocumentTests {
    @Test func inlineImagesKeepTheirPlaceAndResolveFileURLs() throws {
        let source = "**之前** ![截图](<reports/a b.png>) 和 ![](<file:///tmp/B%20C.jpg>) 之后"
        let block = try #require(ReplyDocument(source).blocks.first)
        let parts = ReplyDocument.fragments(block.text, directory: "/tmp/session")
        try #require(parts.count == 5)
        #expect(parts[1] == .image(URL(fileURLWithPath: "/tmp/session/reports/a b.png"), "截图"))
        #expect(parts[3] == .image(URL(fileURLWithPath: "/tmp/B C.jpg"), ""))
        if case .text(let text) = parts[0] {
            #expect(text.runs.first?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
        } else { Issue.record("Expected formatted text before the images") }
        #expect(parts.last == .text(" 之后"))
    }

    @Test func remoteImagesRemainLinksAndImageSyntaxInCodeIsLiteral() throws {
        let block = try #require(ReplyDocument("![Test](https://example.com/a.png) and `![code](shot.png)`").blocks.first)
        let parts = ReplyDocument.fragments(block.text, directory: "/tmp")
        guard case .text(let link) = parts.first else { Issue.record("Missing image link"); return }
        #expect(link.link?.absoluteString == "https://example.com/a.png")
        #expect(parts.allSatisfy {
            if case .text = $0 { return true }
            return false
        })
        #expect(block.text.characters.contains("![code](shot.png)"))
    }

    @Test func imagePreviewDecodesRasterFilesWithoutUsingTheFileExtension() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("screenshot")
        #expect(ReplyImage.decode(url) == nil)
        try Data("abcdef".utf8).write(to: url)
        #expect(ReplyImage.decode(url) == nil)
        let bytes = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        try bytes.write(to: url)
        #expect(ReplyImage.decode(url)?.width == 1)
    }

    @Test func mixedLanguageReport() throws {
        let source = """
        ### 2.4 Apple Log 与 Apple Log 2

        **Apple Log（iPhone 15 Pro，2023）**
        - **编码曲线**（使用 `Rec.709` 预览）
          - R₀ ≤ R < Rₜ：P = c · (R − R₀)²
        - **注意**：检查动态范围。

        > A note with *emphasis*.

        ---

        1. First
        2. Second
        """
        let blocks = ReplyDocument(source).blocks
        #expect(blocks.map(\.marker) == [nil, nil, "•", "•", "•", nil, nil, "1.", "2."])
        #expect(blocks.first?.style == .heading(3))
        let strong = try #require(blocks.first { $0.text.characters.starts(with: "Apple Log（") })
        #expect(strong.text.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
        #expect(blocks.contains { $0.depth == 2 && $0.text.characters.starts(with: "R₀") })
        #expect(blocks.contains { $0.quoted && $0.text.characters.starts(with: "A note") })
        #expect(blocks.contains { $0.style == .rule })
        #expect(!blocks.contains { String($0.text.characters).contains("**") })
    }

    @Test func punctuationAdjacentToChineseLetters() throws {
        let text = "把**肤色底调（Undertones）**做成一级控制。**原彩显示（True Tone）**会偏暖。"
        let block = try #require(ReplyDocument(text).blocks.first)
        #expect(String(block.text.characters) == text.replacingOccurrences(of: "**", with: ""))
        #expect(block.text.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }.count == 2)
        let inline = try #require(ReplyDocument("`\(text)`").blocks.first)
        let fenced = try #require(ReplyDocument("```text\n\(text)\n```").blocks.first)
        #expect(String(inline.text.characters) == text)
        #expect(String(fenced.text.characters).hasPrefix(text))
    }

    @Test func lineBreaksCodeAndTable() throws {
        let blocks = ReplyDocument("""
        One
        Two

        | Format | Notes | Score |
        | --- | --- | ---: |
        | HEIF | | **5** |
        | Log | `SDR` | 4 |

        ```swift
        print("**literal**")
        ```
        """).blocks
        #expect(blocks.count == 3)
        #expect(blocks.first.map { String($0.text.characters) } == "One\nTwo")
        let table = try #require(blocks.first { $0.style == .table })
        #expect(table.table.map { $0.map { String($0.characters) } } ==
                [["Format", "Notes", "Score"], ["HEIF", "", "5"], ["Log", "SDR", "4"]])
        #expect(table.columns.last?.alignment == .right)
        let code = try #require(blocks.last)
        #expect(code.style == .code("swift"))
        #expect(String(code.text.characters).contains("**literal**"))
    }

    @Test func semiboldEmphasisPreservesCodeLinksAndOriginalMarkdown() throws {
        let source = "**[报告](https://example.com)** 和 ***Apple Log***，`HDR`"
        let raw = try #require(ReplyDocument(source).blocks.first?.text)
        for size in [12, 14, 18] {
            let display = ReplyTypography.styled(raw, size: CGFloat(size))
            #expect(display.characters.elementsEqual(raw.characters))
            let link = try #require(display.runs.first { $0.link != nil })
            #expect(link.link?.absoluteString == "https://example.com")
            #expect(link.font == Font.system(size: CGFloat(size), weight: .semibold, design: .default))
            #expect(link.inlinePresentationIntent?.contains(.stronglyEmphasized) != true)
            #expect(display.runs.contains { $0.inlinePresentationIntent?.contains(.emphasized) == true })
            let code = try #require(display.runs.first { $0.inlinePresentationIntent?.contains(.code) == true })
            #expect(code.font == Font.system(size: CGFloat(size - 1), weight: .regular, design: .monospaced))
            #expect(code.backgroundColor != nil)
        }
        #expect(raw.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
    }

    @Test func reportLinksKeepTheirLabelAndResolveAgainstTheWorkingFolder() throws {
        let source = "[Report](file:///tmp/Application%20Support/color-report.md) and [notes](research/notes.md)"
        let text = try #require(ReplyDocument(source).blocks.first?.text)
        #expect(String(text.characters) == "Report and notes")
        let files = text.runs.compactMap(\.link).compactMap { ReplyLink.file($0, directory: "/tmp/session") }
        #expect(files.map(\.path) == ["/tmp/Application Support/color-report.md", "/tmp/session/research/notes.md"])
        let web = try #require(URL(string: "https://example.com"))
        #expect(ReplyLink.supported(web))
        #expect(ReplyLink.file(web, directory: "/tmp") == nil)
        for address in ["file://remote/report.md", "javascript:alert(1)", "custom://open", "//remote/path"] {
            let url = try #require(URL(string: address))
            #expect(!ReplyLink.supported(url))
        }
    }
}
