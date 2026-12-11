#if os(macOS)
import AppKit
import BoidCore
import SwiftUI

/// New bot: four things only (name, what it runs on, how proactive, which
/// projects). Editing adds its personality.
struct BotSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: BotSheetRequest
    @State private var bot: Bot
    @State private var choice: AgentChoice

    init(request: BotSheetRequest) {
        self.request = request
        let start = request.existing ?? request.preset ?? Bot(name: "")
        _bot = State(initialValue: start)
        _choice = State(initialValue: AgentChoice(agent: start.agent, model: start.model))
    }

    private var isNew: Bool { request.existing == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if isNew { Text("New Bot") } else { Text("Edit Bot") }
            }
            .font(.system(size: 14, weight: .semibold))
            .padding(.bottom, 14)

            HStack(alignment: .bottom, spacing: 12) {
                BotAvatar(name: bot.name.isBlank ? "?" : bot.name, size: 40)
                VStack(alignment: .leading, spacing: 5) {
                    FieldLabel("Name")
                    TextField("Work, Travel, Research…", text: $bot.name)
                        .textFieldStyle(.roundedBorder)
                }
            }

            FieldLabel("Runs on")
                .padding(.top, 14)
                .padding(.bottom, 5)
            AgentChip(choice: $choice, showsEffort: false)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))

            FieldLabel("How proactive")
                .padding(.top, 14)
                .padding(.bottom, 5)
            Picker("How Proactive", selection: $bot.proactivity) {
                ForEach(Proactivity.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(bot.proactivity.explanation)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.text2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
            Text("Merging into main, deleting and spending money always ask you first.")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.text3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)

            FieldLabel("Projects it can work in")
                .padding(.top, 14)
                .padding(.bottom, 5)
            if model.projects.isEmpty {
                Text("Add a project first; you can allow it later.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.text3)
            } else {
                FlowLayout(spacing: 6) {
                    ForEach(model.projects) { project in
                        ProjectTag(name: project.name, on: bot.projectIDs.contains(project.id)) {
                            if bot.projectIDs.contains(project.id) {
                                bot.projectIDs.removeAll { $0 == project.id }
                            } else {
                                bot.projectIDs.append(project.id)
                            }
                        }
                    }
                }
            }

            if !isNew {
                FieldLabel("Personality (SOUL.md)")
                    .padding(.top, 14)
                    .padding(.bottom, 5)
                TextEditor(text: $bot.soul)
                    .font(Theme.mono(12))
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(height: 120)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Theme.field))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
            }

            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button {
                    save()
                } label: {
                    if isNew { Text("Create Bot") } else { Text("Save") }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(bot.name.isBlank)
            }
            .padding(.top, 20)
        }
        .padding(18)
        .frame(width: 430)
        .background(Theme.card)
    }

    private func save() {
        var ready = bot
        ready.name = bot.name.trimmingCharacters(in: .whitespacesAndNewlines)
        ready.agent = choice.agent
        ready.model = choice.model
        if isNew {
            Task { await model.createBot(ready) }
            model.showBots = true
        } else {
            Task { await model.editBot(ready) }
        }
        dismiss()
    }
}

/// "✓ okit" when allowed, "+ boid" when not.
private struct ProjectTag: View {
    let name: String
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: on ? "checkmark" : "plus")
                    .font(.system(size: 9, weight: .bold))
                Text(verbatim: name)
            }
            .font(.system(size: 12))
            .foregroundStyle(on ? Color.primary : Theme.text2)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(on ? Theme.text3 : Theme.strongLine))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}

/// Lays out children left to right, wrapping to new rows.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// A project's defaults for new sessions, the bots allowed in it, and removal.
/// Permissions and bot access live here, not in the message box.
struct ProjectSettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let projectID: String
    @State private var confirmRemove = false

    var body: some View {
        VStack(spacing: 0) {
            if let project = model.project(projectID) {
                form(project)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 500)
    }

    private func form(_ project: Project) -> some View {
        Form {
            Section {
                LabeledContent("Agent · Model · Effort") {
                    AgentChip(choice: Binding(
                        get: { AgentChoice(defaultsOf: project) },
                        set: { choice in
                            var updated = project
                            updated.defaultAgent = choice.agent
                            updated.defaultModel = choice.model
                            updated.defaultEffort = choice.effort
                            Task { await model.update(updated) }
                        }
                    ))
                }
                Picker("Where It Works", selection: binding(project, \.defaultIsolation)) {
                    ForEach(Isolation.allCases) { Text($0.label).tag($0) }
                }
                Picker("Permissions", selection: binding(project, \.defaultPermission)) {
                    ForEach(PermissionLevel.allCases) { Text($0.label).tag($0) }
                }
            } header: {
                Text("Defaults for New Sessions")
            } footer: {
                Text("A session can always override these. Bots that open sessions here use them too.")
            }
            Section {
                if model.bots.isEmpty {
                    Text("No bots yet.").foregroundStyle(.secondary)
                }
                ForEach(model.bots) { bot in
                    Toggle(isOn: Binding(
                        get: { bot.projectIDs.contains(project.id) },
                        set: { on in
                            var updated = bot
                            if on {
                                updated.projectIDs.append(project.id)
                            } else {
                                updated.projectIDs.removeAll { $0 == project.id }
                            }
                            Task { await model.update(updated) }
                        }
                    )) {
                        HStack(spacing: 8) {
                            BotAvatar(name: bot.name, size: 16)
                            Text(verbatim: bot.name)
                            Text(bot.proactivity.label).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Bots That Can Work Here")
            } footer: {
                Text("A bot can open and watch sessions in this project. They show up in the sidebar with its name.")
            }
            Section {
                LabeledContent("Folder") {
                    Text(verbatim: abbreviatedPath(project.path))
                        .font(Theme.mono(11))
                        .textSelection(.enabled)
                }
                Button("Remove from boid…", role: .destructive) { confirmRemove = true }
                    .confirmationDialog(Text("Remove \(project.name) from boid?"), isPresented: $confirmRemove) {
                        Button("Remove", role: .destructive) {
                            Task { await model.removeProject(project.id) }
                            dismiss()
                        }
                    } message: {
                        Text("The folder and its files stay on your Mac.")
                    }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(Text(verbatim: project.name))
    }

    private func binding<Value>(_ project: Project, _ keyPath: WritableKeyPath<Project, Value>) -> Binding<Value> {
        Binding(
            get: { project[keyPath: keyPath] },
            set: { value in
                var updated = project
                updated[keyPath: keyPath] = value
                Task { await model.update(updated) }
            }
        )
    }
}
#endif
