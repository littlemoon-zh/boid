#if os(macOS)
import BoidCore
import SwiftUI

/// A session is ready to type in immediately. Its first Send is the only
/// operation that creates a worktree, writes to history, or runs an agent.
struct DraftSessionView: View {
    @Environment(AppModel.self) private var model
    @Bindable var draft: SessionDraft

    private var options: NewSession { draft.options }
    private var missingAgent: Bool { model.installedAgents?.contains(options.agent) == false }
    private var bots: [Bot] { model.bots.filter { $0.projectIDs.contains(draft.project.id) } }
    private var invalidBot: Bool { options.startedBy != Address.you && !bots.contains { $0.id == options.startedBy } }
    private var canSend: Bool { !draft.empty && !draft.sending && !missingAgent && !invalidBot }
    private var sharedFolder: Bool {
        options.isolation == .folder && options.permission != .readOnly && model.sessions.contains {
            $0.workdir == (draft.source?.workdir ?? draft.project.path) && $0.permission != .readOnly && $0.status == .running
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 12)
            if let source = draft.source {
                Text("Hand Off").font(.title2.weight(.semibold))
                Text("New conversation in the same folder as “\(source.title)”. Edit the handoff below.")
                    .foregroundStyle(Theme.muted).lineLimit(2).multilineTextAlignment(.center)
                    .padding(.top, 6).padding(.bottom, 18)
            } else {
                FlightIllustration().frame(maxWidth: 285, maxHeight: 102)
                    .layoutPriority(-1).padding(.bottom, 16)
            }
            agentPicker
            composer.padding(.top, 15).zIndex(1)
            controls.padding(.top, 10)
            notice.font(.callout).lineLimit(3).padding(.top, 9)
            Spacer(minLength: 12)
            Spacer(minLength: 0).frame(maxHeight: 52).layoutPriority(-1)
        }
        .frame(maxWidth: 590)
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .disabled(draft.sending)
        .onChange(of: options) { draft.error = nil }
    }

    private var agentPicker: some View {
        HStack(spacing: 3) {
            ForEach(AgentKind.allCases) { agent in
                let selected = options.agent == agent
                Button {
                    draft.switchAgent(to: agent)
                } label: {
                    HStack(spacing: 7) {
                        AgentBadge(agent: agent, size: 23)
                        Text(verbatim: agent.displayName)
                            .font(.system(size: 13, weight: selected ? .semibold : .medium))
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(selected ? Theme.ink : Theme.muted)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: 9).fill(Theme.color(0xFFFFFF, 0x45464C))
                                .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: agent.displayName))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Theme.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 13))
    }

    private var composer: some View {
        AgentComposer(agent: options.agent, model: options.model, effort: options.effort,
                      permission: options.permission, text: $draft.options.prompt, canSend: canSend,
                      busy: draft.sending, setMode: { draft.options.permission = $0 },
                      configure: { id, effort in
                          draft.options.model = id
                          draft.options.effort = effort
                      }, send: send)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            if draft.canIsolate || options.isolation == .worktree {
                Menu {
                    Picker("Where It Works", selection: $draft.options.isolation) {
                        ForEach(Isolation.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label(options.isolation.label, systemImage: options.isolation == .folder ? "folder" : "arrow.triangle.branch")
                }
                .fixedSize().help("Where It Works")
            }
            Spacer(minLength: 0)
            if !bots.isEmpty || invalidBot {
                Menu {
                    Picker("Report To", selection: $draft.options.startedBy) {
                        Text("Nobody").tag(Address.you)
                        ForEach(bots) { Text(verbatim: $0.name).tag($0.id) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    if let bot = model.bot(options.startedBy) {
                        Label { Text(verbatim: bot.name) } icon: { Image(systemName: "bubble.left.fill") }
                    } else {
                        Label("Report To", systemImage: "bubble.left")
                    }
                }
                .fixedSize(horizontal: options.startedBy == Address.you && !draft.canIsolate, vertical: true)
                .help(options.startedBy == Address.you ? "Only you see it. No bot context." : "The bot hears when it finishes or needs you.")
            }
        }
        .font(.callout)
        .menuStyle(.borderlessButton)
        .tint(Theme.muted).foregroundStyle(Theme.muted)
        .lineLimit(1).minimumScaleFactor(0.8)
        .padding(.horizontal, 5)
    }

    @ViewBuilder private var notice: some View {
        if let error = draft.error {
            Text(verbatim: error).foregroundStyle(Theme.red).textSelection(.enabled)
        } else if missingAgent {
            Text("Can’t find \(options.agent.displayName) on your PATH. Install its CLI and reopen boid.")
                .foregroundStyle(Theme.red)
        } else if invalidBot {
            Text("This bot no longer has access. Choose another bot or Nobody.").foregroundStyle(Theme.red)
        } else if sharedFolder {
            Text(draft.canIsolate ? "Another agent can edit this folder. Use a worktree or read-only access to avoid conflicts."
                            : "Another agent can edit this folder. Choose read-only access to avoid conflicts.")
                .foregroundStyle(Theme.gold)
        } else if options.isolation == .worktree {
            Text("New branch from HEAD. Uncommitted changes stay in the original folder.")
                .foregroundStyle(Theme.muted)
        }
    }

    private func send() {
        guard canSend else { return }
        Task { await model.sendFirstMessage(in: draft) }
    }
}
#endif
