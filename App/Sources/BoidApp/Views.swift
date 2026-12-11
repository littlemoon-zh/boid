#if os(macOS)
import AppKit
import BoidCore
import SwiftUI

// MARK: - Main window

/// Projects and their sessions on the left, the selected session (or project) in
/// the middle, and on the right either the session's details or the bots.
struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 220, ideal: 270, max: 380)
        } detail: {
            DetailView()
        }
        .inspector(isPresented: Binding(
            get: { model.showBots || model.selectedSession != nil },
            set: { shown in
                if !shown {
                    if model.showBots { model.showBots = false } else { model.select(nil) }
                }
            }
        )) {
            Group {
                if model.showBots {
                    BotPanel()
                } else {
                    SessionInspector()
                }
            }
            .inspectorColumnWidth(min: 280, ideal: 340, max: 520)
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.showBots.toggle()
                    if model.showBots { Task { await model.loadBotChat() } }
                } label: {
                    Label("Bots", systemImage: model.showBots ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right")
                }
                .help("Show your bots")
            }
        }
        .sheet(item: $model.newSessionProject) { project in
            NewSessionSheet(project: project)
        }
        .sheet(isPresented: $model.showNewBot) {
            NewBotSheet()
        }
        .overlay(alignment: .bottom) {
            if let error = model.errorMessage {
                Text(verbatim: error)
                    .font(.callout)
                    .padding(10)
                    .background(.red.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                    .padding()
                    .onTapGesture { model.errorMessage = nil }
            }
        }
        .tint(Theme.accent)
    }
}

enum Theme {
    static let accent = Color(red: 0.29, green: 0.345, blue: 0.83)

    static func color(for agent: AgentKind) -> Color {
        switch agent {
        case .claudeCode: return Color(red: 0.78, green: 0.39, blue: 0.25)
        case .codex: return Color(red: 0.23, green: 0.23, blue: 0.25)
        case .antigravity: return Color(red: 0.18, green: 0.44, blue: 0.89)
        }
    }

    /// A stable color for a bot, from its id.
    static func color(forBot id: String) -> Color {
        let palette: [Color] = [accent, .orange, .purple, .teal, .pink, .brown]
        let index = id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff } % palette.count
        return palette[index]
    }
}

extension AgentKind {
    var monogram: String {
        switch self {
        case .claudeCode: return "CC"
        case .codex: return "CX"
        case .antigravity: return "AG"
        }
    }

    /// Model names offered in pickers. Any other name can be typed in.
    var suggestedModels: [String] {
        switch self {
        case .claudeCode: return ["opus", "sonnet", "haiku"]
        case .codex, .antigravity: return []
        }
    }
}

extension Effort {
    var label: LocalizedStringKey {
        switch self {
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .xhigh: return "Extra High"
        case .max: return "Max"
        }
    }
}

extension PermissionLevel {
    var label: LocalizedStringKey {
        switch self {
        case .readOnly: return "Read Only"
        case .edit: return "Edit"
        case .full: return "Full Access"
        }
    }
}

extension Isolation {
    var label: LocalizedStringKey {
        switch self {
        case .folder: return "This Folder"
        case .worktree: return "New Git Worktree"
        }
    }
}

extension Proactivity {
    var label: LocalizedStringKey {
        switch self {
        case .report: return "Report"
        case .suggest: return "Suggest"
        case .act: return "Act"
        }
    }

    var explanation: LocalizedStringKey {
        switch self {
        case .report: return "Tells you what happened. Never starts work on its own."
        case .suggest: return "Spots work and asks before starting it."
        case .act: return "Opens sessions on its own within your rules, then reports back."
        }
    }
}

struct AgentBadge: View {
    let agent: AgentKind
    var size: CGFloat = 18

    var body: some View {
        Text(verbatim: agent.monogram)
            .font(.system(size: size * 0.45, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Theme.color(for: agent), in: RoundedRectangle(cornerRadius: size * 0.28))
            .help(Text(verbatim: agent.displayName))
    }
}

struct EffortBars: View {
    let effort: Effort?
    let agent: AgentKind

    var body: some View {
        let levels = Effort.supported(by: agent)
        let rank = effort.map { levels.firstIndex(of: $0.clamped(to: agent)) ?? 0 } ?? -1
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(Array(levels.enumerated()), id: \.offset) { index, _ in
                RoundedRectangle(cornerRadius: 1)
                    .fill(index <= rank ? Theme.accent : Color.secondary.opacity(0.3))
                    .frame(width: 3, height: CGFloat(5 + index * 2))
            }
        }
        .accessibilityHidden(true)
    }
}

/// "opus · High", or the CLI defaults when nothing is set.
struct ModelLine: View {
    let agent: AgentKind
    let model: String?
    let effort: Effort?

    var body: some View {
        HStack(spacing: 4) {
            if let model { Text(verbatim: model) } else { Text("Default model") }
            Text(verbatim: "·")
            if let effort { Text(effort.label) } else { Text("Default effort") }
        }
    }
}

// MARK: - Sidebar

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @State private var collapsed: Set<String> = []

    var body: some View {
        List(selection: Binding(get: { model.selection }, set: { model.select($0) })) {
            Section("Projects") {
                ForEach(model.projects) { project in
                    DisclosureGroup(isExpanded: Binding(
                        get: { !collapsed.contains(project.id) },
                        set: { if $0 { collapsed.remove(project.id) } else { collapsed.insert(project.id) } }
                    )) {
                        ForEach(model.sessions(in: project.id).reversed()) { session in
                            SessionRow(session: session)
                                .tag(Selection.session(session.id))
                        }
                    } label: {
                        ProjectRow(project: project)
                            .tag(Selection.project(project.id))
                    }
                }
            }
            if !model.looseSessions.isEmpty {
                Section("Other Sessions") {
                    ForEach(model.looseSessions.reversed()) { session in
                        SessionRow(session: session)
                            .tag(Selection.session(session.id))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button {
                    chooseProjectFolder()
                } label: {
                    Label("Add Project…", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderless)
                Spacer()
            }
            .padding(10)
        }
    }

    private func chooseProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Add Project")
        if panel.runModal() == .OK, let url = panel.url {
            Task { await model.addProject(at: url) }
        }
    }
}

struct ProjectRow: View {
    @Environment(AppModel.self) private var model
    let project: Project

    var body: some View {
        let sessions = model.sessions(in: project.id)
        HStack(spacing: 6) {
            Image(systemName: "folder")
                .foregroundStyle(.secondary)
            Text(verbatim: project.name)
                .fontWeight(.semibold)
                .lineLimit(1)
            if sessions.contains(where: { $0.status == .waitingHuman }) {
                Circle().fill(.orange).frame(width: 7, height: 7)
            }
            Spacer(minLength: 4)
            Button {
                model.newSessionProject = project
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(.borderless)
            .help("New Session in This Project")
        }
        .contextMenu {
            Button("New Session…") { model.newSessionProject = project }
            Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: project.path)) }
            Divider()
            Button("Remove from boid") { Task { await model.removeProject(project.id) } }
        }
    }
}

struct SessionRow: View {
    @Environment(AppModel.self) private var model
    let session: Session

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            AgentBadge(agent: session.agent)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: session.title)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Circle().fill(session.status.color).frame(width: 7, height: 7)
                }
                HStack(spacing: 6) {
                    ModelLine(agent: session.agent, model: session.model, effort: session.effort)
                    if let bot = model.bot(session.botID) {
                        Label {
                            Text(verbatim: bot.name)
                        } icon: {
                            RoundedRectangle(cornerRadius: 2).fill(Theme.color(forBot: bot.id)).frame(width: 8, height: 8)
                        }
                        .foregroundStyle(Theme.color(forBot: bot.id))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Detail

struct DetailView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.selection {
        case .session?:
            if let session = model.selectedSession {
                SessionView(session: session)
                    .id(session.id)
            } else {
                Text("Select a session").foregroundStyle(.secondary)
            }
        case .project(let id)?:
            if let project = model.project(id) {
                ProjectHome(project: project)
                    .id(project.id)
            }
        case nil:
            ContentUnavailableView {
                Label("Start with a Project", systemImage: "folder.badge.plus")
            } description: {
                Text("Add a folder you work in. Each session in it picks its own agent, model and thinking effort.")
            }
        }
    }
}

// MARK: - Session

struct SessionView: View {
    @Environment(AppModel.self) private var model
    let session: Session
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(model.transcript) { item in
                            TranscriptRow(item: item, session: session)
                                .id(item.id)
                        }
                        if session.status == .running {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text(verbatim: session.summary).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .padding(.leading, 34)
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: 780, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: model.transcript.count) {
                    if let last = model.transcript.last { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            composer
        }
        .navigationTitle(Text(verbatim: session.title))
        .task { await model.loadTranscript() }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(verbatim: session.title).font(.title3.weight(.semibold)).lineLimit(1)
                    Text(session.status.label)
                        .font(.caption)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(session.status.color.opacity(0.15), in: Capsule())
                        .foregroundStyle(session.status.color)
                }
                HStack(spacing: 6) {
                    Text(verbatim: session.agent.displayName)
                    if let branch = session.branch {
                        Text(verbatim: "·")
                        Text(verbatim: branch).font(.caption.monospaced())
                    }
                    Text(verbatim: "·")
                    if let bot = model.bot(session.botID) {
                        Text("Started by \(bot.name), reports back to it")
                            .foregroundStyle(Theme.color(forBot: bot.id))
                    } else {
                        Text("Started by you")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
            if session.status == .running {
                Button("Stop", role: .destructive) { Task { await model.stop() } }
            }
            Button("Open Folder") { NSWorkspace.shared.open(URL(fileURLWithPath: session.workdir)) }
        }
        .controlSize(.small)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Message \(session.agent.displayName)…", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .onSubmit(sendDraft)
            HStack(spacing: 8) {
                ModelEffortMenu(session: session)
                Text(session.permission.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: sendDraft) {
                    Image(systemName: "arrow.up")
                        .fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent)
                .clipShape(Circle())
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(session.status == .running || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Send (resumes this session)")
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.2)))
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
        .frame(maxWidth: 820)
    }

    private func sendDraft() {
        let text = draft
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, session.status != .running else { return }
        draft = ""
        Task { await model.send(text) }
    }
}

/// The chip under the message box: model and thinking effort for the next message.
struct ModelEffortMenu: View {
    @Environment(AppModel.self) private var model
    let session: Session
    @State private var askingForModel = false
    @State private var customModel = ""

    var body: some View {
        Menu {
            Picker("Model", selection: Binding(
                get: { session.model ?? "" },
                set: { value in Task { await model.setModel(value.isEmpty ? nil : value, effort: session.effort, for: session) } }
            )) {
                Text("CLI Default").tag("")
                ForEach(modelChoices, id: \.self) { name in
                    Text(verbatim: name).tag(name)
                }
            }
            .pickerStyle(.inline)
            Button("Other Model…") {
                customModel = session.model ?? ""
                askingForModel = true
            }
            Divider()
            Picker("Thinking Effort", selection: Binding(
                get: { session.effort },
                set: { value in Task { await model.setModel(session.model, effort: value, for: session) } }
            )) {
                Text("CLI Default").tag(Effort?.none)
                ForEach(Effort.supported(by: session.agent)) { effort in
                    Text(effort.label).tag(Effort?.some(effort))
                }
            }
            .pickerStyle(.inline)
            if let project = model.project(session.projectID) {
                Divider()
                Button("Make Default for \(project.name)") { Task { await model.makeDefault(from: session) } }
            }
        } label: {
            HStack(spacing: 6) {
                AgentBadge(agent: session.agent, size: 16)
                Text(verbatim: session.model ?? String(localized: "Default model"))
                EffortBars(effort: session.effort, agent: session.agent)
                if let effort = session.effort { Text(effort.label) }
            }
            .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Model and thinking effort. Changes apply from the next message.")
        .alert("Model Name", isPresented: $askingForModel) {
            TextField("Model", text: $customModel)
            Button("Use") {
                let name = customModel.trimmingCharacters(in: .whitespaces)
                Task { await model.setModel(name.isEmpty ? nil : name, effort: session.effort, for: session) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Any name the CLI accepts with --model.")
        }
    }

    private var modelChoices: [String] {
        var names = session.agent.suggestedModels
        if let current = session.model, !names.contains(current) { names.append(current) }
        return names
    }
}

struct TranscriptRow: View {
    @Environment(AppModel.self) private var model
    let item: TranscriptItem
    let session: Session

    var body: some View {
        switch item.kind {
        case .prompt(let from):
            HStack {
                Spacer(minLength: 80)
                VStack(alignment: .trailing, spacing: 3) {
                    if from != Address.human, let bot = model.bot(String(from.dropFirst(4))) {
                        Text(verbatim: bot.name).font(.caption2).foregroundStyle(Theme.color(forBot: bot.id))
                    }
                    Text(verbatim: item.text)
                        .textSelection(.enabled)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .foregroundStyle(.white)
                        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 14))
                }
            }
        case .event(let event):
            switch event {
            case .text(let text):
                HStack(alignment: .top, spacing: 10) {
                    AgentBadge(agent: session.agent, size: 22)
                    Text(verbatim: text).textSelection(.enabled)
                }
            case .toolUse(let name, let detail):
                HStack(spacing: 8) {
                    Text(verbatim: name)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                    Text(verbatim: detail).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(.leading, 32)
            case .completed(let result, let isError, let usage):
                HStack(spacing: 6) {
                    Image(systemName: isError ? "xmark.circle" : "checkmark.circle")
                        .foregroundStyle(isError ? .red : .green)
                    Text(verbatim: isError ? result : (usage.flatMap(\.costUSD).map { String(format: "$%.2f", $0) } ?? ""))
                        .lineLimit(2)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, 32)
            default:
                Text(verbatim: item.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 32)
            }
        }
    }
}

struct SessionInspector: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let session = model.selectedSession {
            Form {
                Section("Session") {
                    LabeledContent("Project") { Text(verbatim: model.project(session.projectID)?.name ?? "—") }
                    LabeledContent("Agent") { Text(verbatim: session.agent.displayName) }
                    LabeledContent("Model") { Text(verbatim: session.model ?? String(localized: "CLI Default")) }
                    LabeledContent("Thinking Effort") {
                        if let effort = session.effort { Text(effort.label) } else { Text("CLI Default") }
                    }
                    LabeledContent("Permissions") { Text(session.permission.label) }
                    LabeledContent("Account") {
                        Text(verbatim: model.accounts.first { $0.id == session.accountID }?.name ?? String(localized: "CLI login"))
                    }
                    LabeledContent("Branch") { Text(verbatim: session.branch ?? "—") }
                    LabeledContent("Runs") { Text(verbatim: "\(session.attempts)") }
                }
                Section("Folder") {
                    Text(verbatim: session.workdir).font(.caption.monospaced()).textSelection(.enabled)
                    if let externalID = session.externalID {
                        Button("Copy Resume Command") {
                            let line = "cd \(CommandSpec.quote(session.workdir)) && "
                                + session.agent.interactiveResumeCommand(externalID: externalID)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(line, forType: .string)
                        }
                    }
                }
                Section {
                    Text("Change model or effort from the chip under the message box. It applies from the next message; the agent resumes the same conversation.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        } else {
            Text("Select a session").foregroundStyle(.secondary)
        }
    }
}

// MARK: - Project home

struct ProjectHome: View {
    @Environment(AppModel.self) private var model
    let project: Project

    var body: some View {
        Form {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: project.name).font(.title2.weight(.bold))
                        Text(verbatim: project.path).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("New Session…") { model.newSessionProject = project }
                        .buttonStyle(.borderedProminent)
                }
            }
            Section {
                Picker("Agent", selection: binding(\.defaultAgent)) {
                    ForEach(AgentKind.allCases) { Text(verbatim: $0.displayName).tag($0) }
                }
                ModelField(agent: project.defaultAgent, model: binding(\.defaultModel))
                Picker("Thinking Effort", selection: binding(\.defaultEffort)) {
                    Text("CLI Default").tag(Effort?.none)
                    ForEach(Effort.supported(by: project.defaultAgent)) { Text($0.label).tag(Effort?.some($0)) }
                }
                Picker("Permissions", selection: binding(\.defaultPermission)) {
                    ForEach(PermissionLevel.allCases) { Text($0.label).tag($0) }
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
            Section("Sessions") {
                let sessions = model.sessions(in: project.id)
                if sessions.isEmpty {
                    Text("No sessions yet.").foregroundStyle(.secondary)
                }
                ForEach(sessions.reversed()) { session in
                    Button {
                        model.select(.session(session.id))
                    } label: {
                        SessionRow(session: session)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(Text(verbatim: project.name))
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<Project, Value>) -> Binding<Value> {
        Binding(
            get: { project[keyPath: keyPath] },
            set: { value in
                var updated = project
                updated[keyPath: keyPath] = value
                if (keyPath as AnyKeyPath) == (\Project.defaultAgent as AnyKeyPath) {
                    updated.defaultModel = nil
                    updated.defaultEffort = updated.defaultEffort?.clamped(to: updated.defaultAgent)
                }
                Task { await model.update(updated) }
            }
        )
    }
}

/// A model picker with the usual names for the agent plus free text.
struct ModelField: View {
    let agent: AgentKind
    @Binding var model: String?

    var body: some View {
        LabeledContent("Model") {
            HStack {
                TextField("CLI Default", text: Binding(
                    get: { model ?? "" },
                    set: { model = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
                ))
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 180)
                if !agent.suggestedModels.isEmpty {
                    Menu {
                        Button("CLI Default") { model = nil }
                        ForEach(agent.suggestedModels, id: \.self) { name in
                            Button(name) { model = name }
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }
        }
    }
}

// MARK: - New session

struct NewSessionSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let project: Project
    @State private var draft: NewSession

    init(project: Project) {
        self.project = project
        _draft = State(initialValue: NewSession.defaults(for: project))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("New Session").font(.title3.weight(.semibold))
                Text(verbatim: project.name + " · " + project.path).font(.caption).foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], 20)
            Form {
                Picker("Agent", selection: Binding(get: { draft.agent }, set: { draft.setAgent($0) })) {
                    ForEach(AgentKind.allCases) { Text(verbatim: $0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                ModelField(agent: draft.agent, model: $draft.model)
                Picker("Thinking Effort", selection: $draft.effort) {
                    Text("Default").tag(Effort?.none)
                    ForEach(Effort.supported(by: draft.agent)) { Text($0.label).tag(Effort?.some($0)) }
                }
                .pickerStyle(.segmented)
                Picker("Where It Works", selection: $draft.isolation) {
                    ForEach(Isolation.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Permissions", selection: $draft.permission) {
                    ForEach(PermissionLevel.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Report To", selection: $draft.startedBy) {
                    Text("Nobody").tag(Address.you)
                    ForEach(model.bots.filter { $0.projectIDs.contains(project.id) }) { bot in
                        Text(verbatim: bot.name).tag(bot.id)
                    }
                }
                Section("First Message") {
                    TextEditor(text: $draft.prompt)
                        .font(.body)
                        .frame(minHeight: 110)
                }
            }
            .formStyle(.grouped)
            HStack {
                Group {
                    if draft.startedBy == Address.you {
                        Text("Only you see it. No bot context.")
                    } else {
                        Text("The bot hears when it finishes or needs you.")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Start") {
                    var ready = draft
                    ready.title = NewSession.title(from: draft.prompt)
                    Task { await model.open(ready) }
                    dismiss()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(draft.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(20)
        }
        .frame(width: 600)
    }
}

// MARK: - Bots

struct BotPanel: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if model.bots.isEmpty {
                    Text("Bots").font(.headline)
                } else {
                    Picker("Bot", selection: Binding(
                        get: { model.selectedBot?.id ?? "" },
                        set: { model.selectBot($0) }
                    )) {
                        ForEach(model.bots) { bot in
                            Text(verbatim: bot.name).tag(bot.id)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                Spacer()
                Button {
                    model.showNewBot = true
                } label: {
                    Label("New Bot", systemImage: "plus")
                }
                .labelStyle(.iconOnly)
                .help("New Bot")
            }
            .padding(12)
            Divider()
            if let bot = model.selectedBot {
                botHeader(bot)
                Divider()
                chat(bot)
                composer(bot)
            } else {
                ContentUnavailableView {
                    Label("No Bots Yet", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text("A bot is an assistant beside your projects. It can open sessions for you, watch them and tell you when they finish.")
                } actions: {
                    Button("Create a Bot…") { model.showNewBot = true }
                }
            }
        }
        .task { await model.loadBotChat() }
    }

    private func botHeader(_ bot: Bot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("How Proactive", selection: Binding(
                get: { bot.proactivity },
                set: { value in
                    var updated = bot
                    updated.proactivity = value
                    Task { await model.update(updated) }
                }
            )) {
                ForEach(Proactivity.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(bot.proactivity.explanation).font(.caption).foregroundStyle(.secondary)
            let names = model.projects.filter { bot.projectIDs.contains($0.id) }.map(\.name)
            Group {
                if names.isEmpty {
                    Text("No projects yet. Allow it in a project's page.")
                } else {
                    Text("Works in \(names.joined(separator: ", "))")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(12)
    }

    private func chat(_ bot: Bot) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(model.botChat) { message in
                        BotMessageRow(message: message, bot: bot)
                            .id(message.id)
                    }
                    if model.busyBots.contains(bot.id) {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Thinking…").foregroundStyle(.secondary)
                        }
                        .id(Int64(-1))
                    }
                }
                .padding(12)
            }
            .onChange(of: model.botChat.count) {
                if let last = model.botChat.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private func composer(_ bot: Bot) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Ask \(bot.name)…", text: $draft, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...6)
                .onSubmit(send)
            Button(action: send) { Image(systemName: "arrow.up") }
                .buttonStyle(.borderedProminent)
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(12)
    }

    private func send() {
        let text = draft
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        draft = ""
        Task { await model.sendToBot(text) }
    }
}

struct BotMessageRow: View {
    @Environment(AppModel.self) private var model
    let message: MailMessage
    let bot: Bot

    var body: some View {
        if message.sender == Address.human {
            HStack {
                Spacer(minLength: 40)
                Text(verbatim: message.body)
                    .textSelection(.enabled)
                    .padding(.horizontal, 11).padding(.vertical, 7)
                    .foregroundStyle(.white)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 13))
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(message.createdAt, style: .time).font(.caption2).foregroundStyle(.tertiary)
                Text(verbatim: message.body)
                    .textSelection(.enabled)
                    .foregroundStyle(message.kind == .escalate ? Color.red : Color.primary)
                if let sessionID = message.sessionID, let session = model.sessions.first(where: { $0.id == sessionID }) {
                    Button {
                        model.select(.session(session.id))
                        model.showBots = false
                    } label: {
                        HStack(spacing: 8) {
                            AgentBadge(agent: session.agent)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: session.title).lineLimit(1)
                                ModelLine(agent: session.agent, model: session.model, effort: session.effort)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("Open").foregroundStyle(Theme.accent)
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 9).stroke(Color.secondary.opacity(0.25)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

struct NewBotSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var bot = Bot(name: "")

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("New Bot").font(.title3.weight(.semibold)).padding([.horizontal, .top], 20)
            Form {
                TextField("Name", text: $bot.name, prompt: Text("Work, Travel, Research…"))
                Picker("Thinks With", selection: $bot.agent) {
                    ForEach(AgentKind.allCases) { Text(verbatim: $0.displayName).tag($0) }
                }
                ModelField(agent: bot.agent, model: $bot.model)
                Picker("How Proactive", selection: $bot.proactivity) {
                    ForEach(Proactivity.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(bot.proactivity.explanation).font(.caption).foregroundStyle(.secondary)
                Section("Projects It Can Work In") {
                    if model.projects.isEmpty {
                        Text("Add a project first; you can allow it later.").foregroundStyle(.secondary)
                    }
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
                Button("Create Bot") {
                    var ready = bot
                    ready.name = bot.name.trimmingCharacters(in: .whitespaces)
                    Task { await model.createBot(ready) }
                    model.showBots = true
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(bot.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(20)
        }
        .frame(width: 520)
    }
}

// MARK: - Status

extension SessionStatus {
    var color: Color {
        switch self {
        case .pending: return .gray
        case .running: return Theme.accent
        case .waitingHuman: return .orange
        case .done: return .green
        case .failed: return .red
        case .cancelled: return .secondary
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .pending: return "Pending"
        case .running: return "Running"
        case .waitingHuman: return "Needs You"
        case .done: return "Done"
        case .failed: return "Failed"
        case .cancelled: return "Stopped"
        }
    }
}
#endif
