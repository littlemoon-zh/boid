#if os(macOS)
import BoidCore
import SwiftUI

struct MemoryEntry: Identifiable {
    enum Scope: Hashable {
        case global
        case project(Project)
        case bot(Bot)

        var title: Text {
            switch self {
            case .global: return Text("Global")
            case .project(let project): return Text("Project · \(project.name)")
            case .bot(let bot): return Text("Bot · \(bot.name)")
            }
        }

        var hint: LocalizedStringKey {
            switch self {
            case .global: return "Shared with every worker and bot on their next run."
            case .project: return "Shared with sessions in this project, including its worktrees."
            case .bot: return "Included in this bot’s instructions. Its workers do not receive these notes."
            }
        }

        func url(in paths: BoidPaths) -> URL {
            switch self {
            case .global: return paths.globalMemory
            case .project(let project): return paths.projectMemory(project)
            case .bot(let bot): return paths.botMemory(bot.id)
            }
        }
    }
    let id = UUID()
    var scope: Scope
    var suggestion = ""
}

struct MemoryEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var current: MemoryEntry.Scope
    @State private var text = ""
    @State private var original = ""
    @State private var error: String?
    @State private var loaded = false
    let entry: MemoryEntry

    init(_ entry: MemoryEntry) {
        self.entry = entry
        _current = State(initialValue: entry.scope)
    }

    private var changed: Bool { text != original }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("Memory", systemImage: "book.closed").font(.title2.weight(.semibold))
                Spacer()
                Picker("Scope", selection: $current) {
                    Text("Global").tag(MemoryEntry.Scope.global)
                    ForEach(model.projects) { project in
                        MemoryEntry.Scope.project(project).title.tag(MemoryEntry.Scope.project(project))
                    }
                    ForEach(model.bots) { bot in
                        MemoryEntry.Scope.bot(bot).title.tag(MemoryEntry.Scope.bot(bot))
                    }
                }
                .labelsHidden().frame(maxWidth: 265).disabled(changed)
            }
            Text(current.hint).foregroundStyle(Theme.muted)
            TextEditor(text: $text)
                .font(.system(size: 14, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(12)
                .background(Theme.paper, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
                .disabled(!loaded)
                .accessibilityLabel("Memory")
            if let error {
                Text(verbatim: error).foregroundStyle(Theme.red).textSelection(.enabled)
            }
            HStack {
                Text("Local Markdown · Don’t store credentials here.").font(.callout).foregroundStyle(Theme.muted)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .buttonStyle(PrimaryButton()).disabled(!loaded || !changed).keyboardShortcut("s")
            }
        }
        .padding(24).frame(width: 600, height: 480)
        .background(Theme.canvas).tint(Theme.accent)
        .interactiveDismissDisabled(changed)
        .onAppear { load(suggestion: entry.suggestion) }
        .onChange(of: current) { load() }
    }

    private func load(suggestion: String = "") {
        loaded = false
        original = ""
        text = ""
        error = nil
        do {
            original = try WorkspaceMemory.read(current.url(in: model.paths))
            text = original
            if !suggestion.isEmpty { text += (text.isEmpty ? "" : "\n\n") + suggestion }
            loaded = true
        } catch { self.error = String(describing: error) }
    }

    private func save() {
        do {
            try WorkspaceMemory.save(text, to: current.url(in: model.paths), replacing: original)
            dismiss()
        } catch WorkspaceMemory.Failure.changedOnDisk {
            error = String(localized: "This note changed on disk. Copy your edits and reopen it before saving.")
        } catch WorkspaceMemory.Failure.tooLarge {
            error = String(localized: "Keep each note under 24 KB.")
        } catch { self.error = String(describing: error) }
    }
}
#endif
