#if os(macOS)
import BoidCore
import SwiftUI

/// What a session or a bot runs on.
struct AgentChoice: Equatable {
    var agent: AgentKind
    var model: String?
    var effort: Effort?

    init(agent: AgentKind, model: String? = nil, effort: Effort? = nil) {
        self.agent = agent
        self.model = model
        self.effort = effort
    }

    init(_ session: Session) {
        self.init(agent: session.agent, model: session.model, effort: session.effort)
    }

    init(defaultsOf project: Project) {
        self.init(agent: project.defaultAgent, model: project.defaultModel,
                  effort: project.defaultEffort?.clamped(to: project.defaultAgent))
    }

    /// A model name belongs to one CLI, so switching agent drops it; effort moves
    /// to the nearest level the new agent supports.
    mutating func switchAgent(to agent: AgentKind) {
        guard agent != self.agent else { return }
        self.agent = agent
        model = nil
        effort = effort?.clamped(to: agent)
    }
}

/// Model names the picker offers. Any other name can be typed in.
enum ModelCatalog {
    struct Entry: Identifiable {
        var value: String
        var note: LocalizedStringKey?
        var id: String { value }
    }

    static func known(for agent: AgentKind) -> [Entry] {
        switch agent {
        case .claudeCode:
            return [Entry(value: "opus", note: "Best for hard work"),
                    Entry(value: "sonnet", note: "Fast, everyday"),
                    Entry(value: "haiku", note: "Cheapest")]
        case .codex, .antigravity:
            return []
        }
    }

    /// "Opus" for Claude Code's alias "opus"; any other name as typed.
    static func title(_ value: String) -> String {
        switch value {
        case "opus", "sonnet", "haiku": return value.prefix(1).uppercased() + value.dropFirst()
        default: return value
        }
    }
}

/// "· Opus · High", or "· Default" when the CLI decides.
struct AgentDetail: View {
    let choice: AgentChoice
    var showsEffort = true

    var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: "·")
            if let model = choice.model {
                Text(verbatim: ModelCatalog.title(model))
            } else {
                Text("Default")
            }
            if showsEffort, let effort = choice.effort {
                Text(verbatim: "·")
                Text(effort.label)
            }
        }
    }
}

/// The chip in a message box that shows agent · model · effort and opens the picker.
struct AgentChip: View {
    @Binding var choice: AgentChoice
    /// A session keeps its agent; only model and effort can change.
    var lockAgent = false
    var showsEffort = true
    var note: LocalizedStringKey?
    @Environment(AppModel.self) private var model
    @State private var open = false

    var body: some View {
        Button {
            open.toggle()
        } label: {
            ChipLabel(active: open) {
                AgentGlyph(agent: choice.agent)
                Text(verbatim: choice.agent.displayName).fontWeight(.medium)
                AgentDetail(choice: choice, showsEffort: showsEffort)
                    .foregroundStyle(Theme.text2)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Theme.text3)
            }
        }
        .buttonStyle(.plain)
        .help("Agent, model and thinking effort")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            AgentPicker(choice: $choice, lockAgent: lockAgent, showsEffort: showsEffort, note: note,
                        used: Dictionary(uniqueKeysWithValues: AgentKind.allCases.map { ($0, model.usedModels(for: $0)) }),
                        close: { open = false })
        }
    }
}

/// One popover, three columns: the CLI on a rail, its models, and thinking effort.
/// Search looks through every CLI's models. Picking an effort closes it.
struct AgentPicker: View {
    @Binding var choice: AgentChoice
    var lockAgent: Bool
    var showsEffort: Bool
    var note: LocalizedStringKey?
    /// Model names already used with each agent, newest first.
    var used: [AgentKind: [String]]
    let close: () -> Void
    @State private var query = ""
    @State private var custom = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.text3)
                TextField("Search models", text: $query)
                    .textFieldStyle(.plain)
                    .onSubmit { useQuery() }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(alignment: .top, spacing: 6) {
                rail
                modelColumn
                    .frame(maxWidth: .infinity, alignment: .leading)
                if showsEffort {
                    effortColumn
                        .frame(width: 128, alignment: .leading)
                        .padding(.leading, 6)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(Theme.strongLine).frame(width: 1)
                        }
                }
            }
            .padding(6)
            if let note {
                Rectangle().fill(Theme.line).frame(height: 1)
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.text3)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
            }
        }
        .font(.system(size: 12.5))
        .frame(width: showsEffort ? 470 : 340)
        .background(Theme.card)
    }

    private var rail: some View {
        VStack(spacing: 3) {
            ForEach(AgentKind.allCases) { agent in
                let on = agent == choice.agent
                Button {
                    choice.switchAgent(to: agent)
                } label: {
                    AgentGlyph(agent: agent, size: 22)
                        .frame(width: 34, height: 34)
                        .background(RoundedRectangle(cornerRadius: 6).fill(on ? Theme.selection : Color.clear))
                        .opacity(on ? 1 : 0.55)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(lockAgent && !on)
                .help(lockAgent && !on
                      ? Text("A session keeps its agent. Start a new session to use another.")
                      : Text(verbatim: agent.displayName))
            }
        }
    }

    private var modelColumn: some View {
        VStack(alignment: .leading, spacing: 1) {
            ColumnHeader(title: "Model")
            if query.isBlank {
                PickerRow(selected: choice.model == nil, title: Text("Default"), note: Text("Whatever the CLI uses")) {
                    choice.model = nil
                }
                ForEach(ModelCatalog.known(for: choice.agent)) { entry in
                    PickerRow(selected: choice.model == entry.value,
                              title: Text(verbatim: ModelCatalog.title(entry.value)),
                              note: entry.note.map { Text($0) }) {
                        choice.model = entry.value
                    }
                }
                ForEach(otherModels, id: \.self) { name in
                    PickerRow(selected: choice.model == name, title: Text(verbatim: name)) {
                        choice.model = name
                    }
                }
                TextField("Other model name", text: $custom)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .onSubmit {
                        let name = custom.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !name.isEmpty { choice.model = name }
                        custom = ""
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.line))
                    .padding(.top, 6)
                    .help("Any name the CLI accepts with --model.")
            } else {
                ForEach(searchResults, id: \.self) { result in
                    PickerRow(selected: choice.agent == result.agent && choice.model == result.value,
                              title: Text(verbatim: ModelCatalog.title(result.value)),
                              note: Text(verbatim: result.agent.displayName),
                              glyph: result.agent) {
                        choice.switchAgent(to: result.agent)
                        choice.model = result.value
                    }
                }
                PickerRow(selected: false,
                          title: Text("Use “\(query.trimmingCharacters(in: .whitespaces))”"),
                          note: Text(verbatim: choice.agent.displayName)) {
                    useQuery()
                }
            }
        }
    }

    private var effortColumn: some View {
        VStack(alignment: .leading, spacing: 1) {
            ColumnHeader(title: "Effort")
            PickerRow(selected: choice.effort == nil, title: Text("Default")) {
                choice.effort = nil
                close()
            }
            ForEach(Effort.supported(by: choice.agent)) { effort in
                PickerRow(selected: choice.effort == effort, title: Text(effort.label)) {
                    choice.effort = effort
                    close()
                }
            }
        }
    }

    /// Names used before that are not in the known list, plus the current one.
    private var otherModels: [String] {
        let known = Set(ModelCatalog.known(for: choice.agent).map(\.value))
        var names = (used[choice.agent] ?? []).filter { !known.contains($0) }
        if let current = choice.model, !known.contains(current), !names.contains(current) {
            names.insert(current, at: 0)
        }
        return Array(names.prefix(6))
    }

    private struct Result: Hashable {
        var agent: AgentKind
        var value: String
    }

    private var searchResults: [Result] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        let agents = lockAgent ? [choice.agent] : AgentKind.allCases
        var results: [Result] = []
        for agent in agents {
            let names = ModelCatalog.known(for: agent).map(\.value) + (used[agent] ?? [])
            for name in names where name.lowercased().contains(needle) || ModelCatalog.title(name).lowercased().contains(needle) {
                let result = Result(agent: agent, value: name)
                if !results.contains(result) { results.append(result) }
            }
        }
        return results
    }

    private func useQuery() {
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let match = searchResults.first(where: { $0.value.lowercased() == name.lowercased() }) {
            choice.switchAgent(to: match.agent)
            choice.model = match.value
        } else {
            choice.model = name
        }
        query = ""
    }
}

private struct ColumnHeader: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(Theme.text3)
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 4)
    }
}

/// A row in a picker list: title, optional note, a check when selected.
struct PickerRow: View {
    var selected: Bool
    var title: Text
    var note: Text?
    var glyph: AgentKind?
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let onAccent = selected && scheme == .light
        Button(action: action) {
            HStack(spacing: 8) {
                if let glyph {
                    AgentGlyph(agent: glyph, size: 14, onAccent: onAccent)
                }
                VStack(alignment: .leading, spacing: 1) {
                    title
                        .foregroundStyle(onAccent ? Color.white : Color.primary)
                        .lineLimit(1)
                    if let note {
                        note
                            .font(.system(size: 11))
                            .foregroundStyle(onAccent ? Color.white.opacity(0.85) : Theme.text3)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(onAccent ? Color.white : Theme.accent)
                    .opacity(selected ? 1 : 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RowFill(selected: selected, hovering: hovering))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Where a new session works: the project folder or its own git worktree.
struct IsolationChip: View {
    @Binding var isolation: Isolation
    /// Worktrees need a git repository.
    var worktreeAvailable = true
    @State private var open = false

    var body: some View {
        Button {
            open.toggle()
        } label: {
            ChipLabel(active: open) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.text2)
                Text(isolation.label)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Theme.text3)
            }
        }
        .buttonStyle(.plain)
        .help("Where the session works")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 1) {
                PickerRow(selected: isolation == .folder, title: Text(Isolation.folder.label),
                          note: Text("Works in the project folder itself")) {
                    isolation = .folder
                    open = false
                }
                PickerRow(selected: isolation == .worktree, title: Text(Isolation.worktree.label),
                          note: worktreeAvailable ? Text("Its own branch, so sessions don't collide")
                                                  : Text("Needs a git repository")) {
                    isolation = .worktree
                    open = false
                }
                .disabled(!worktreeAvailable)
            }
            .font(.system(size: 12.5))
            .padding(6)
            .frame(width: 300)
            .background(Theme.card)
        }
    }
}

/// "⑂ boid/fix-login", shown in a session's message box.
struct BranchTag: View {
    let branch: String

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: 10))
            Text(verbatim: branch).font(Theme.mono(11)).lineLimit(1)
        }
        .foregroundStyle(Theme.text3)
        .padding(.horizontal, 6)
        .help(Text(verbatim: branch))
    }
}
#endif
