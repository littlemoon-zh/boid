#if os(macOS)
import AppKit
import BoidCore
import QuickLook
import UniformTypeIdentifiers
import SwiftUI

struct ReplyActions: View {
    @Environment(AppModel.self) private var model
    let text: String
    let scope: MemoryEntry.Scope

    var body: some View {
        Button("Copy Markdown") { copyText(text) }
        Button("Save to Memory…") {
            model.memoryEditor = MemoryEntry(scope: scope, suggestion: text)
        }
    }
}

private func copyText(_ value: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value, forType: .string)
}

struct ReplyMarkdown: View, Equatable {
    let source: String
    let directory: String
    @State private var report: Report?
    @State private var missingFile = false
    @State private var mediaPreview: URL?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.source == rhs.source && lhs.directory == rhs.directory
    }

    private struct Report: Identifiable {
        let id: URL
        let source: String
    }

    var body: some View {
        MarkdownBody(source: source, directory: directory)
            .environment(\.openURL, linkHandler(in: directory))
            .quickLookPreview($mediaPreview)
            .sheet(item: $report) { file in
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "doc.text").foregroundStyle(Theme.accent)
                        Text(verbatim: file.id.lastPathComponent).font(.headline).lineLimit(1)
                        Spacer()
                        IconButton(title: "Copy Markdown", icon: "doc.on.doc") { copyText(file.source) }
                        IconButton(title: "Show in Finder", icon: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([file.id])
                        }
                        Button("Done") { report = nil }.keyboardShortcut(.cancelAction)
                    }
                    .padding(16)
                    Hairline()
                    ScrollView {
                        MarkdownBody(source: file.source, directory: file.id.deletingLastPathComponent().path)
                            .environment(\.openURL, linkHandler(in: file.id.deletingLastPathComponent().path))
                            .quickLookPreview($mediaPreview)
                            .padding(28)
                    }
                }
                .frame(width: 740, height: 500)
                .background(Theme.canvas)
            }
            .alert("File not found", isPresented: $missingFile) {
                Button("OK", role: .cancel) {}
            }
    }

    private func linkHandler(in folder: String) -> OpenURLAction {
        OpenURLAction { url in
            guard ReplyLink.supported(url) else { return .discarded }
            guard let local = ReplyLink.file(url, directory: folder) else { return .systemAction }
            guard FileManager.default.fileExists(atPath: local.path) else {
                missingFile = true
                return .handled
            }
            // Never execute a file from model output. Preview supported media
            // in Quick Look on click and reveal other files in Finder.
            if ["md", "markdown"].contains(local.pathExtension.lowercased()),
               (try? local.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
               let body = try? WorkspaceMemory.read(local) {
                report = Report(id: local, source: body)
            } else if let type = UTType(filenameExtension: local.pathExtension),
                      type.conforms(to: .image) || type.conforms(to: .movie) || type.conforms(to: .audio),
                      (try? local.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
                mediaPreview = local
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([local])
            }
            return .handled
        }
    }
}

// Leave the parsed Markdown intact. Use semibold for strong text without
// applying SwiftUI's default bold on top of the explicit font.
enum ReplyTypography {
    static func styled(_ text: AttributedString, size: CGFloat) -> AttributedString {
        var output = text
        for run in text.runs {
            guard let intent = run.inlinePresentationIntent else { continue }
            let code = intent.contains(.code)
            let strong = intent.contains(.stronglyEmphasized)
            guard code || strong else { continue }
            output[run.range].font = Font.system(size: code ? size - 1 : size,
                                                weight: strong ? .semibold : .regular,
                                                design: code ? .monospaced : .default)
            if strong {
                output[run.range].inlinePresentationIntent = intent.subtracting(.stronglyEmphasized)
            }
        }
        return output
    }
}

private struct MarkdownBody: View {
    @Environment(\.chatTextSize) private var size
    let source: String
    let directory: String

    var body: some View {
        let document = ReplyDocument(source)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(document.blocks) { block in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if block.depth > 0 {
                        Text(verbatim: block.marker ?? "")
                            .foregroundStyle(Theme.muted)
                            .font(.system(size: size - 1).monospacedDigit())
                            .frame(minWidth: 15, alignment: .trailing)
                    }
                    content(block)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, CGFloat(min(max(block.depth - 1, 0), 8)) * 21 + (block.quoted ? 14 : 0))
                .overlay(alignment: .leading) {
                    if block.quoted { Capsule().fill(Theme.orange.opacity(0.6)).frame(width: 3) }
                }
                .padding(.top, document.blocks.first?.id == block.id ? 0 : spacing(block))
            }
        }
        .chatFont()
        .tint(Theme.blue)
        .textSelection(.enabled)
    }

    private func spacing(_ block: ReplyDocument.Block) -> CGFloat {
        if case .heading = block.style { return 20 }
        return block.depth > 0 ? 10 : 15
    }

    @ViewBuilder private func content(_ block: ReplyDocument.Block) -> some View {
        switch block.style {
        case .heading(let level):
            let headingSize = size * (level == 1 ? 1.5 : level == 2 ? 1.25 : level == 3 ? 1.125 : 1)
            Text(ReplyTypography.styled(block.text, size: headingSize))
                .font(.system(size: headingSize, weight: .semibold))
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
        case .paragraph:
            let parts = ReplyDocument.fragments(block.text, directory: directory)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(parts.indices, id: \.self) { index in
                    switch parts[index] {
                    case .text(let text):
                        Text(ReplyTypography.styled(text, size: size))
                            .lineSpacing(6).fixedSize(horizontal: false, vertical: true)
                    case .image(let file, let label):
                        ReplyImage(url: file, label: label)
                    }
                }
            }
        case .rule:
            Hairline()
        case .code(let language):
            CodeBlock(language: language, text: String(block.text.characters))
        case .table:
            ScrollView(.horizontal) {
                Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                    ForEach(block.table.indices, id: \.self) { row in
                        GridRow {
                            ForEach(block.columns.indices, id: \.self) { column in
                                let align = block.columns[column].alignment
                                Text(ReplyTypography.styled(block.table[row][column], size: size - 1))
                                    .font(.system(size: size - 1, weight: row == 0 ? .semibold : .regular))
                                    .lineSpacing(3)
                                    .frame(maxWidth: .infinity, alignment: align == .right ? .trailing : align == .center ? .center : .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.horizontal, 12).padding(.vertical, 8)
                            }
                        }
                        .background(row == 0 ? Theme.sidebar : Color.clear)
                        if row < block.table.count - 1 { Hairline().gridCellUnsizedAxes(.horizontal) }
                    }
                }
                .containerRelativeFrame(.horizontal) { width, _ in
                    max(width, CGFloat(block.columns.count) * 120)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.line))
        }
    }
}

private struct CodeBlock: View {
    @Environment(\.chatTextSize) private var size
    let language: String?
    let text: String
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: language ?? "").font(.caption.monospaced())
                Spacer()
                IconButton(title: copied ? "Copied" : "Copy Code", icon: copied ? "checkmark" : "doc.on.doc") {
                    copyText(text)
                    copied = true
                }
                .task(id: copied) {
                    if copied { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                }
            }
            .foregroundStyle(Theme.muted).padding(.horizontal, 10).padding(.vertical, 3)
            Hairline()
            ScrollView(.horizontal) {
                Text(verbatim: text.hasSuffix("\n") ? String(text.dropLast()) : text)
                    .font(.system(size: size - 1, design: .monospaced)).lineSpacing(4)
                    .fixedSize().padding(14)
            }
        }
        .background(Theme.sidebar, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.line))
    }
}
#endif
