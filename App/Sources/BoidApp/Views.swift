#if os(macOS)
import AppKit
import BoidCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            AccountBar()
            Divider()
            HSplitView {
                LauncherPane()
                    .frame(minWidth: 300, idealWidth: 340, maxWidth: 480)
                BoardPane()
                    .frame(minWidth: 480)
            }
        }
        .inspector(isPresented: Binding(
            get: { model.selectedSessionID != nil },
            set: { if !$0 { model.select(nil) } }
        )) {
            SessionDetailView()
                .inspectorColumnWidth(min: 320, ideal: 420, max: 640)
        }
        .overlay(alignment: .bottom) {
            if let error = model.errorMessage {
                Text(error)
                    .font(.callout)
                    .padding(8)
                    .background(.red.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
                    .padding()
                    .onTapGesture { model.errorMessage = nil }
            }
        }
    }
}

// MARK: Account bar

struct AccountBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            if model.accounts.isEmpty {
                Text("Accounts: using each CLI's default login (account pool comes in M4)")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.accounts) { account in
                    HStack(spacing: 4) {
                        Circle().fill(color(for: account)).frame(width: 7, height: 7)
                        Text("\(account.agent.displayName) · \(account.name)")
                    }
                    .font(.caption)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
                }
            }
            Spacer()
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func color(for account: Account) -> Color {
        switch account.state {
        case .available: return .green
        case .paused: return .gray
        case .cooling: return .orange
        }
    }
}

// MARK: Left pane (Bot comes in M2; for now a launcher)

struct LauncherPane: View {
    @Environment(AppModel.self) private var model
    @State private var agent: AgentKind = .claudeCode
    @State private var goalTitle = ""
    @State private var modelName = ""
    @State private var workdir = ""
    @State private var prompt = ""
    @State private var isLaunching = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Start a Session").font(.headline)
            Text("The Bot arrives in M2. For now, start sessions by hand.")
                .font(.caption).foregroundStyle(.secondary)

            Picker("Agent", selection: $agent) {
                ForEach(AgentKind.allCases) { kind in
                    Text(kind.displayName).tag(kind)
                }
            }
            .pickerStyle(.segmented)

            TextField("Goal (defaults to the task's first line)", text: $goalTitle)
            TextField("Model (optional)", text: $modelName)
            HStack {
                TextField("Working folder (optional)", text: $workdir)
                Button("Choose…") { chooseFolder() }
            }

            Text("Task").font(.subheadline)
            TextEditor(text: $prompt)
                .font(.body)
                .frame(minHeight: 120)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(.quaternary))

            HStack {
                Spacer()
                Button {
                    isLaunching = true
                    let request = (agent, prompt, goalTitle, modelName, workdir)
                    Task {
                        await model.launch(agent: request.0, prompt: request.1, goalTitle: request.2,
                                           model: request.3, workdir: request.4)
                        prompt = ""
                        isLaunching = false
                    }
                } label: {
                    Label("Start", systemImage: "play.fill")
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLaunching)
            }
            Spacer()
        }
        .textFieldStyle(.roundedBorder)
        .padding()
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            workdir = url.path
        }
    }
}

// MARK: Board

struct BoardPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if model.board.groups.isEmpty {
                    ContentUnavailableView("No Sessions Yet", systemImage: "rectangle.stack",
                                           description: Text("Write a task on the left to start your first session."))
                        .padding(.top, 80)
                }
                ForEach(model.board.groups) { group in
                    GoalSection(group: group)
                }
            }
            .padding()
        }
    }
}

struct GoalSection: View {
    @Environment(AppModel.self) private var model
    let group: Board.Group
    @State private var expanded: Bool?

    var body: some View {
        DisclosureGroup(isExpanded: Binding(
            get: { expanded ?? !group.isFinished },
            set: { expanded = $0 }
        )) {
            VStack(spacing: 8) {
                ForEach(group.sessions) { session in
                    SessionCard(session: session, isSelected: model.selectedSessionID == session.id)
                        .onTapGesture { model.select(session.id) }
                }
            }
            .padding(.top, 6)
        } label: {
            HStack {
                (group.goal.map { Text(verbatim: $0.title) } ?? Text("Ungrouped")).font(.headline)
                Text("\(group.sessions.count)").font(.caption).foregroundStyle(.secondary)
                if group.needsHuman {
                    Text("Needs You").font(.caption.bold()).foregroundStyle(.orange)
                }
                Spacer()
                if let goal = group.goal, group.isFinished {
                    Button("Archive") { Task { await model.archive(goalID: goal.id) } }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
            }
        }
    }
}

struct SessionCard: View {
    let session: Session
    let isSelected: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(session.status.color)
                .frame(width: 9, height: 9)
                .padding(.top, 5)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(session.title).font(.body.weight(.medium)).lineLimit(1)
                    Spacer()
                    Text(session.agent.displayName)
                        .font(.caption2)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
                Text(session.summary.isEmpty ? session.status.label : session.summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(session.status == .waitingHuman ? Color.orange.opacity(0.12) : Color.secondary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isSelected ? Color.accentColor : .clear, lineWidth: 1.5)
        )
        .contentShape(Rectangle())
    }
}

// MARK: Session detail

struct SessionDetailView: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""

    var body: some View {
        if let session = model.selectedSession {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Circle().fill(session.status.color).frame(width: 9, height: 9)
                    Text(session.title).font(.headline).lineLimit(2)
                }
                Text("\(session.agent.displayName) · \(session.status.label) · run \(session.attempts)")
                    .font(.caption).foregroundStyle(.secondary)

                HStack {
                    if session.status == .running {
                        Button("Stop") { Task { await model.stop() } }
                    }
                    if let externalID = session.externalID {
                        Button("Copy Resume Command") {
                            let line = "cd \(CommandSpec.quote(session.workdir)) && "
                                + session.agent.interactiveResumeCommand(externalID: externalID)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(line, forType: .string)
                        }
                    }
                    Button("Open Folder") {
                        NSWorkspace.shared.open(URL(fileURLWithPath: session.workdir))
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Divider()
                ScrollViewReader { proxy in
                    List(model.selectedEvents) { stored in
                        Text(stored.event.displayText)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                            .id(stored.id)
                    }
                    .onChange(of: model.selectedEvents.count) {
                        if let last = model.selectedEvents.last { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }

                HStack {
                    TextField("Message (resumes this session)", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(sendDraft)
                    Button("Send", action: sendDraft)
                        .disabled(session.status == .running || draft.isEmpty)
                }
            }
            .padding()
        } else {
            Text("Select a session").foregroundStyle(.secondary)
        }
    }

    private func sendDraft() {
        let text = draft
        draft = ""
        Task { await model.send(text) }
    }
}

extension SessionStatus {
    var color: Color {
        switch self {
        case .pending: return .gray
        case .running: return .blue
        case .waitingHuman: return .orange
        case .done: return .green
        case .failed: return .red
        case .cancelled: return .secondary
        }
    }

    var label: String {
        switch self {
        case .pending: return String(localized: "Pending")
        case .running: return String(localized: "Running")
        case .waitingHuman: return String(localized: "Needs You")
        case .done: return String(localized: "Done")
        case .failed: return String(localized: "Failed")
        case .cancelled: return String(localized: "Stopped")
        }
    }
}
#endif
