#if os(macOS)
import AppKit
import BoidCore
import SwiftUI

struct MemoryEntry: Identifiable {
    enum Scope: Hashable {
        case global
        case project(Project)
        case bot(Bot)

        var label: Text {
            switch self {
            case .global: Text("Global")
            case .project(let project): Text(verbatim: project.name)
            case .bot(let bot): Text(verbatim: bot.name)
            }
        }

        var hint: LocalizedStringKey {
            switch self {
            case .global: "Shared with all sessions and bots."
            case .project: "Shared with sessions in this project, including its worktrees."
            case .bot: "Only this bot reads these notes. They stay private when it delegates a task."
            }
        }

        var example: LocalizedStringKey {
            switch self {
            case .global: "Agents can keep useful context here across projects. Tell one how you like to work and it can pick that up next time."
            case .project: "Agents working on this project can keep notes here and refer to them in later sessions."
            case .bot: "This bot can keep its own notes and organize them as it works."
            }
        }

        func folder(in paths: BoidPaths) -> URL {
            switch self {
            case .global: paths.globalNotes
            case .project(let project): paths.projectNotes(project)
            case .bot(let bot): paths.botNotes(bot.id)
            }
        }
    }
    let id = UUID()
    var scope: Scope
    var suggestion = ""
}

struct MemoryDraft {
    let file: URL?
    let original: String
    let suggestion: String
    var filename = ""
    var body: String

    init(file: URL? = nil, original: String = "", suggestion: String = "") {
        self.file = file
        self.original = original
        self.suggestion = suggestion
        body = file == nil ? suggestion : original
    }

    var edited: Bool { !filename.isEmpty || body != (file == nil ? suggestion : original) }
    var canSave: Bool {
        if file != nil { return edited }
        return !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !filename.hasPrefix(".") && !filename.contains("/") && !filename.contains(":")
    }

    func save(in folder: URL) throws {
        if let file {
            let parent = file.deletingLastPathComponent().resolvingSymlinksInPath()
            guard parent.path == folder.resolvingSymlinksInPath().path else { throw WorkspaceMemory.Failure.unavailable }
            try WorkspaceMemory.save(body, to: file, replacing: original)
        } else {
            guard canSave else { throw WorkspaceMemory.Failure.unavailable }
            let name = filename.trimmingCharacters(in: .whitespacesAndNewlines)
            let base = name.isEmpty ? "Note-\(UUID().uuidString.prefix(8))" : name
            let url = folder.appendingPathComponent(base)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(body.utf8).write(to: url.pathExtension.isEmpty ? url.appendingPathExtension("md") : url,
                                      options: .withoutOverwriting)
        }
    }
}

struct MemoryEditor: View {
    private enum Destination {
        case library, close, scope(MemoryEntry.Scope)
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var current: MemoryEntry.Scope
    @State private var notes: [WorkspaceMemory.Entry] = []
    @State private var query = ""
    @State private var editing: Bool
    @State private var draft: MemoryDraft
    @State private var next = Destination.library
    @State private var error: String?
    @State private var confirming = false
    @State private var subfolders: [URL] = []
    @State private var showingLocation = false
    @State private var copied = false

    init(_ entry: MemoryEntry) {
        _current = State(initialValue: entry.scope)
        _draft = State(initialValue: MemoryDraft(suggestion: entry.suggestion))
        _editing = State(initialValue: !entry.suggestion.isEmpty)
    }

    private var root: URL { current.folder(in: model.paths) }
    private var folder: URL { subfolders.last ?? root }
    private var locationURL: URL { editing ? draft.file ?? folder : folder }
    private var filtered: [WorkspaceMemory.Entry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.isEmpty { return notes }
        return notes.filter { $0.url.lastPathComponent.localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Hairline(vertical: true)
            VStack(alignment: .leading, spacing: 0) {
                header
                if editing {
                    editor
                } else if notes.isEmpty {
                    empty
                } else {
                    library
                }
                if let error {
                    Text(verbatim: error).foregroundStyle(Theme.red).textSelection(.enabled)
                        .padding(.horizontal, 22).padding(.vertical, 8)
                }
                footer
            }
        }
        .frame(width: 810, height: 508)
        .background(Theme.canvas).tint(Theme.accent)
        .interactiveDismissDisabled(editing && draft.edited)
        .task(id: folder) {
            // Refresh after other agents write, without touching an open draft.
            let url = folder
            while !Task.isCancelled {
                if !editing {
                    do {
                        let items = try await Task.detached { try WorkspaceMemory.list(url) }.value
                        guard !Task.isCancelled else { return }
                        if items != notes { notes = items }
                    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
                }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
        .alert("Save changes to this note?", isPresented: $confirming) {
            Button("Save") { save(then: next) }.disabled(!draft.canSave)
            Button("Discard Changes", role: .destructive) { proceed(to: next) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label("Memory", systemImage: "book.closed")
                .font(.system(size: 17, weight: .semibold))
                .padding(.horizontal, 10).padding(.top, 24).padding(.bottom, 18)
            row(.global)
            Hairline().padding(.vertical, 12).padding(.horizontal, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if !model.projects.isEmpty {
                        groupTitle("Projects")
                        ForEach(model.projects) { project in
                            row(.project(project)).help(project.path)
                        }
                    }
                    if !model.bots.isEmpty {
                        groupTitle("Bots").padding(.top, model.projects.isEmpty ? 0 : 16)
                        ForEach(model.bots) { bot in row(.bot(bot)) }
                    }
                }
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 14)
        .frame(width: 208).background(Theme.sidebar)
    }

    private func groupTitle(_ title: LocalizedStringKey) -> some View {
        Text(title).font(.callout.weight(.semibold)).foregroundStyle(Theme.muted)
            .padding(.horizontal, 10).padding(.vertical, 5)
    }

    private func row(_ scope: MemoryEntry.Scope) -> some View {
        let selected = root == scope.folder(in: model.paths)
        return Button { if !selected || !subfolders.isEmpty { leave(for: .scope(scope)) } } label: {
            HStack(spacing: 9) {
                Group {
                    switch scope {
                    case .global: Image(systemName: "globe")
                    case .project: Image(systemName: "folder")
                    case .bot: BotAvatar(size: 20)
                    }
                }.frame(width: 20)
                scope.label.lineLimit(1).fontWeight(selected ? .semibold : .medium)
                Spacer(minLength: 0)
                if editing && draft.edited && selected { Circle().fill(Theme.accent).frame(width: 6, height: 6) }
            }.padding(.horizontal, 9).frame(height: 34)
        }
        .buttonStyle(QuietButton(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                if !subfolders.isEmpty && !editing {
                    Button { subfolders.removeLast(); query = ""; reload() } label: {
                        Image(systemName: "chevron.left").frame(width: 24, height: 26)
                    }.buttonStyle(QuietButton()).help("Back")
                }
                Group {
                    if let last = subfolders.last { Text(verbatim: last.lastPathComponent) }
                    else { switch current {
                    case .global: Text("Global Memory")
                    case .project(let project): Text("Project · \(project.name)")
                    case .bot(let bot): Text("Bot · \(bot.name)")
                    } }
                }.font(.system(size: 21, weight: .semibold)).lineLimit(1)
                Spacer()
                if !editing {
                    Button { edit(nil) } label: {
                        Image(systemName: "square.and.pencil").font(.system(size: 16)).frame(width: 30, height: 30)
                    }
                    .buttonStyle(QuietButton()).help("Add Memory").accessibilityLabel("Add Memory")
                }
            }.frame(height: 30)
            Text(current.hint).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }.padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 16)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                if case .bot(let bot) = current {
                    BotAvatar(size: 40)
                    AgentBadge(agent: bot.agent, size: 37)
                } else {
                    ForEach(AgentKind.allCases) { agent in AgentBadge(agent: agent, size: 36).help(agent.displayName) }
                }
            }.padding(.bottom, 6)
            Text("No memories yet").font(.system(size: 17, weight: .semibold))
            Text(current.example).font(.system(size: 13)).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center).lineSpacing(4).frame(maxWidth: 365)
        }
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var library: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted)
                TextField("Search memories", text: $query).textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(Theme.muted).accessibilityLabel("Clear Search")
                }
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(Theme.ink.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 24)
            if filtered.isEmpty {
                Text("No matching memories").foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filtered) { note in
                            noteRow(note)
                            Hairline().padding(.horizontal, 9)
                        }
                    }.padding(.horizontal, 15)
                }.id(folder)
            }
        }
    }

    private func noteRow(_ note: WorkspaceMemory.Entry) -> some View {
        Button { edit(note) } label: {
            HStack(spacing: 12) {
                Image(systemName: note.directory ? "folder.fill" : "doc.text")
                    .font(.system(size: 19)).foregroundStyle(note.directory ? Theme.blue : Theme.muted)
                    .frame(width: 24)
                Text(verbatim: note.url.lastPathComponent).fontWeight(.medium)
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(note.modified, format: .dateTime.month().day().hour().minute())
                    .font(.callout).foregroundStyle(Theme.muted)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.muted)
            }.padding(.horizontal, 9).frame(height: 46)
        }
        .buttonStyle(QuietButton())
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([note.url]) }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let file = draft.file {
                Text(verbatim: file.lastPathComponent).font(.title3.weight(.semibold)).lineLimit(1)
            } else {
                TextField("File name (optional)", text: $draft.filename).textFieldStyle(.plain)
                    .font(.title3.weight(.semibold))
            }
            Hairline()
            TextEditor(text: $draft.body).font(.system(size: 14)).lineSpacing(4)
                .padding(.horizontal, -5).scrollContentBackground(.hidden).accessibilityLabel("Memory")
            Text("Keep passwords and API keys out of memory.").font(.callout).foregroundStyle(Theme.muted)
        }
        .padding(16).background(Theme.paper, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line)).padding(.horizontal, 24)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button { copied = false; showingLocation = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: editing && draft.file != nil ? "doc.text" : "folder")
                    Text(verbatim: (locationURL.path as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.caption2)
                }.font(.callout).foregroundStyle(Theme.muted).padding(.horizontal, 7).frame(height: 26)
            }
            .buttonStyle(QuietButton()).help(locationURL.path)
            .popover(isPresented: $showingLocation, arrowEdge: .bottom) { location }
            Spacer(minLength: 10)
            if editing {
                Button("Cancel") { leave(for: draft.suggestion.isEmpty ? .library : .close) }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save(then: draft.suggestion.isEmpty ? .library : .close) }
                    .buttonStyle(PrimaryButton()).disabled(!draft.canSave).keyboardShortcut("s")
            } else {
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(.leading, 17).padding(.trailing, 24).frame(height: 60)
        .overlay(alignment: .top) { if !editing { Hairline() } }
    }

    private var location: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: locationURL.path).font(.system(.callout, design: .monospaced))
                .foregroundStyle(Theme.muted).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(copied ? "Copied" : "Copy Path") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(locationURL.path, forType: .string)
                }
                Button("Show in Finder") {
                    do {
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        if locationURL == folder { NSWorkspace.shared.open(folder) }
                        else { NSWorkspace.shared.activateFileViewerSelecting([locationURL]) }
                    } catch { show(error) }
                }
            }
        }.frame(width: 320, alignment: .leading).padding(16)
    }

    private func edit(_ note: WorkspaceMemory.Entry?) {
        error = nil
        if let note {
            if note.directory {
                subfolders.append(note.url)
                query = ""
                reload()
                return
            }
            do {
                let text = try WorkspaceMemory.read(note.url)
                guard !text.utf8.contains(0) else { throw WorkspaceMemory.Failure.unavailable }
                draft = MemoryDraft(file: note.url, original: text)
            } catch {
                NSWorkspace.shared.activateFileViewerSelecting([note.url])
                return
            }
        } else {
            draft = MemoryDraft()
        }
        editing = true
    }

    private func leave(for destination: Destination) {
        if editing && draft.edited {
            next = destination
            confirming = true
        } else { proceed(to: destination) }
    }

    private func proceed(to destination: Destination) {
        if case .close = destination { dismiss(); return }
        let reroute = !draft.suggestion.isEmpty && !draft.edited
        if case .scope(let scope) = destination {
            current = scope
            subfolders = []
            query = ""
            if reroute { return }
        }
        editing = false
        draft = MemoryDraft()
        reload()
    }

    private func reload() {
        error = nil
        do { notes = try WorkspaceMemory.list(folder) }
        catch { notes = []; show(error) }
    }

    private func save(then destination: Destination) {
        do {
            try draft.save(in: folder)
            draft = MemoryDraft()
            query = ""
            proceed(to: destination)
        } catch { show(error) }
    }

    private func show(_ failure: Error) {
        switch failure {
        case WorkspaceMemory.Failure.changedOnDisk:
            error = String(localized: "This note changed on disk. Copy your edits and reopen it before saving.")
        case WorkspaceMemory.Failure.tooLarge:
            error = String(localized: "This file is too large to edit here. Open it in Finder.")
        case CocoaError.fileWriteFileExists:
            error = String(localized: "That filename is taken. Choose another name.")
        default: error = failure.localizedDescription
        }
    }
}
#endif
