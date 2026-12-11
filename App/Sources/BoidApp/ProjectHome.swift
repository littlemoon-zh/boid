#if os(macOS)
import AppKit
import BoidCore
import SwiftUI

/// First launch: one button, plus git folders found on this Mac.
struct WelcomeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            Text("Add a project to start")
                .font(.system(size: 20, weight: .semibold))
            Text("A project is a folder on your Mac. Every session lives inside one.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.text2)
                .multilineTextAlignment(.center)
                .padding(.top, 6)
                .padding(.bottom, 18)
            Button {
                model.chooseProjectFolder()
            } label: {
                Label("Add Project…", systemImage: "plus")
            }
            .buttonStyle(PrimaryButtonStyle())
            if !model.suggestedFolders.isEmpty {
                SectionLabel("Found on this Mac")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 26)
                    .padding(.bottom, 6)
                VStack(spacing: 4) {
                    ForEach(model.suggestedFolders, id: \.self) { url in
                        SuggestionRow(url: url)
                    }
                }
            }
            Text("or drop a folder anywhere in this window")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.text3)
                .padding(.top, 14)
        }
        .frame(maxWidth: 480)
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
        .navigationTitle(Text("Welcome"))
        .task { await model.findSuggestedFolders() }
    }
}

private struct SuggestionRow: View {
    @Environment(AppModel.self) private var model
    let url: URL
    @State private var hovering = false

    var body: some View {
        Button {
            Task { await model.addProject(at: url) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "folder")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.text3)
                Text(verbatim: url.lastPathComponent).fontWeight(.semibold)
                Text(verbatim: abbreviatedPath(url.path))
                    .font(Theme.mono(11))
                    .foregroundStyle(Theme.text3)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if let branch = GitInfo.branch(at: url.path) {
                    Text(verbatim: "git · \(branch)")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.text3)
                        .lineLimit(1)
                }
                Text("Add")
                    .fontWeight(.medium)
                    .foregroundStyle(Theme.accent)
                    .padding(.leading, 6)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Theme.hover : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// A project's page. Its message box is how a session starts: type a task and
/// press ↩, or leave it empty and press the send button to open a blank session.
struct ProjectHome: View {
    @Environment(AppModel.self) private var model
    let project: Project
    @State private var draft = ""
    @State private var choice: AgentChoice
    @State private var isolation: Isolation

    init(project: Project) {
        self.project = project
        _choice = State(initialValue: AgentChoice(defaultsOf: project))
        _isolation = State(initialValue: project.defaultIsolation)
    }

    var body: some View {
        let sessions = model.sessions(in: project.id).sorted { $0.createdAt > $1.createdAt }
        let isRepo = GitWorktree.isRepository(project.path)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("What should we work on in \(project.name)?")
                    .font(.system(size: 20, weight: .semibold))
                    .padding(.bottom, 16)
                Composer(text: $draft,
                         placeholder: "Describe a task, or leave it empty to just open a session…",
                         big: true,
                         sendsEmpty: true,
                         sendHelp: "Start (⌘↩). With an empty box, opens a blank session.",
                         focusTick: model.composerFocusTick,
                         autofocus: true,
                         send: { start() }) {
                    AgentChip(choice: $choice)
                    IsolationChip(isolation: $isolation, worktreeAvailable: isRepo)
                }
                Group {
                    if draft.isBlank {
                        Text("Leave it empty and press ⌘↩ to open a blank session. Defaults live in project settings.")
                    } else {
                        Text("↩ starts it · ⌥↩ adds a line · the title comes from your message")
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.text3)
                .padding(.top, 10)
                SectionLabel("Sessions")
                    .padding(.top, 28)
                    .padding(.bottom, 6)
                if sessions.isEmpty {
                    Text("None yet. ⌘N or the box above starts one.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.text3)
                } else {
                    VStack(spacing: 1) {
                        ForEach(sessions) { session in
                            ProjectSessionRow(session: session)
                        }
                    }
                }
            }
            .padding(.horizontal, 40)
            .padding(.top, 52)
            .padding(.bottom, 40)
            .frame(maxWidth: 780)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background)
        .navigationTitle(Text(verbatim: project.name))
        .navigationSubtitle(Text(verbatim: subtitle))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.settingsProject = project
                } label: {
                    Label("Project Settings", systemImage: "slider.horizontal.3")
                }
                .help("Project Settings")
            }
        }
        .onChange(of: AgentChoice(defaultsOf: project)) { _, defaults in
            if draft.isBlank { choice = defaults }
        }
        .onChange(of: project.defaultIsolation) { _, value in
            isolation = value
        }
    }

    private var subtitle: String {
        let path = abbreviatedPath(project.path)
        guard let branch = GitInfo.branch(at: project.path) else { return path }
        return path + " · " + branch
    }

    private func start() {
        var session = NewSession.defaults(for: project, prompt: draft)
        session.agent = choice.agent
        session.model = choice.model
        session.effort = choice.effort?.clamped(to: choice.agent)
        session.isolation = GitWorktree.isRepository(project.path) ? isolation : .folder
        draft = ""
        Task { await model.open(session) }
    }
}

/// A session in the project page's list.
private struct ProjectSessionRow: View {
    @Environment(AppModel.self) private var model
    let session: Session
    @State private var hovering = false

    var body: some View {
        Button {
            model.select(.session(session.id))
        } label: {
            HStack(spacing: 10) {
                StatusMark(status: session.status)
                Text(verbatim: session.title)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)
                if let bot = model.bot(session.botID) {
                    BotAvatar(name: bot.name, size: 14)
                        .help(Text("Started by \(bot.name)"))
                }
                AgentGlyph(agent: session.agent, size: 14)
                if session.model != nil || session.effort != nil {
                    AgentDetail(choice: AgentChoice(session))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.text3)
                        .lineLimit(1)
                }
                Text(verbatim: session.updatedAt.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.text3)
                    .lineLimit(1)
                    .fixedSize()
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RowFill(selected: false, hovering: hovering))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
#endif
