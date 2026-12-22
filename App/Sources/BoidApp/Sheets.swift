#if os(macOS)
import AppKit
import BoidCore
import SwiftUI

struct ProjectSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let project: Project

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Project Settings", systemImage: "slider.horizontal.3").font(.title3.weight(.semibold))
                Text(verbatim: project.name).foregroundStyle(Theme.muted).lineLimit(1)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(20)
            Form {
                Section {
                    Picker("Agent", selection: binding(\.defaultAgent)) {
                        ForEach(AgentKind.allCases) { Text(verbatim: $0.displayName).tag($0) }
                    }
                    ModelControls(agent: project.defaultAgent, model: project.defaultModel,
                                  effort: project.defaultEffort, inForm: true) { id, effort in
                        var updated = project
                        updated.defaultModel = id
                        updated.defaultEffort = effort
                        Task { await model.update(updated, replacing: project) }
                    }
                    Picker("Permissions", selection: binding(\.defaultPermission)) {
                        ForEach(PermissionLevel.choices(for: project.defaultAgent)) { Text($0.title(for: project.defaultAgent)).tag($0) }
                    }
                    Picker("Where It Works", selection: binding(\.defaultIsolation)) {
                        ForEach(Isolation.allCases) { Text($0.label).tag($0) }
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
                                if on { updated.projectIDs.append(project.id) } else { updated.projectIDs.removeAll { $0 == project.id } }
                                Task { await model.update(updated) }
                            }
                        )) {
                            HStack {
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
            }
            .formStyle(.grouped)
        }
        .frame(width: 550, height: 520)
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<Project, Value>) -> Binding<Value> {
        Binding(
            get: { project[keyPath: keyPath] },
            set: { value in
                var updated = project
                updated[keyPath: keyPath] = value
                if (keyPath as AnyKeyPath) == (\Project.defaultAgent as AnyKeyPath) {
                    updated.defaultPermission = updated.defaultPermission.supported(by: updated.defaultAgent)
                    updated.defaultModel = nil
                    updated.defaultEffort = updated.defaultEffort?.clamped(to: updated.defaultAgent)
                }
                Task { await model.update(updated, replacing: project) }
            }
        )
    }
}

struct BotSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let existing: Bot?
    @State private var bot: Bot

    init(existing: Bot? = nil) {
        self.existing = existing
        _bot = State(initialValue: existing ?? Bot(name: ""))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                BotAvatar()
                Text(existing == nil ? "New Bot" : "Bot Settings").font(.title2.weight(.semibold))
            }
            .padding([.horizontal, .top], 20)
            Form {
                TextField("Name", text: $bot.name, prompt: Text("Work, Travel, Research…"))
                Picker("Thinks With", selection: $bot.agent) {
                    ForEach(AgentKind.allCases) { Text(verbatim: $0.displayName).tag($0) }
                }
                .onChange(of: bot.agent) {
                    bot.model = nil
                    bot.effort = bot.effort?.clamped(to: bot.agent)
                }
                if let existing, existing.agent != bot.agent {
                    Text("Switching agents starts a new CLI conversation. Saved notes and chat history stay here.")
                        .font(.callout).foregroundStyle(Theme.muted)
                }
                let conversation = bot.sessionID.flatMap { model.botSessionByID[$0] }
                ModelControls(agent: bot.agent, model: bot.model, effort: bot.effort, botSession: conversation, inForm: true) { id, effort in
                    bot.model = id
                    bot.effort = effort
                }
                Picker("How Proactive", selection: $bot.proactivity) {
                    ForEach(Proactivity.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .tint(Theme.ink)
                Text(bot.proactivity.explanation).font(.caption).foregroundStyle(.secondary)
                Section {
                    Text("This bot can start standalone sessions. Select projects only when it needs their files.")
                        .font(.callout).foregroundStyle(.secondary)
                    ForEach(model.projects) { project in
                        Toggle(isOn: Binding(
                            get: { bot.projectIDs.contains(project.id) },
                            set: { on in
                                if on { bot.projectIDs.append(project.id) } else { bot.projectIDs.removeAll { $0 == project.id } }
                            }
                        )) {
                            Text(verbatim: project.name)
                        }
                    }
                } header: {
                    Text("Project Access (Optional)")
                }
                Section("Personality (SOUL.md)") {
                    TextEditor(text: $bot.soul)
                        .font(.body.monospaced())
                        .frame(minHeight: 90)
                }
            }
            .formStyle(.grouped)
            HStack {
                Text("Bots run with full access in their own folder so they can call boidctl.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(existing == nil ? "Create Bot" : "Save") {
                    var ready = bot
                    ready.name = bot.name.trimmingCharacters(in: .whitespaces)
                    Task {
                        if existing == nil { await model.createBot(ready) }
                        else { await model.update(ready) }
                    }
                    dismiss()
                }
                .buttonStyle(PrimaryButton())
                .disabled(bot.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(20)
        }
        .frame(width: 530, height: 565)
        .tint(Theme.accent)
    }
}
#endif
