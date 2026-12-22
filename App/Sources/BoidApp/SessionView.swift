#if os(macOS)
import AppKit
import BoidCore
import SwiftUI

struct SessionView: View {
    @Environment(AppModel.self) private var model
    let session: Session
    @State private var reviewing = false
    @State private var focusRequest = 0
    private var draft: String { model.sessionDrafts[session.id] ?? "" }

    private var related: [Session] {
        guard let goal = session.goalID else { return [] }
        return model.sessions.filter { $0.goalID == goal && $0.id != session.id }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            ConversationScroll(scope: "session.\(session.id)", history: .init(session: model.transcript),
                               spacing: 18, busy: running) { item in
                TranscriptRow(item: item, session: session)
            } activity: {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(verbatim: session.summary).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(.leading, 34)
            }
            if session.status == .failed || session.status == .cancelled {
                HStack {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(session.status.color)
                    if let item = model.transcript.last, case .event(.rateLimited(_, let reset?)) = item.kind {
                        Group {
                            if reset > Date() { Text("Usage limit reached") }
                            else { Text("The reported reset time has passed.") }
                        }
                            .font(.callout).lineLimit(2)
                    } else {
                        Text(verbatim: session.summary).font(.callout).lineLimit(2).textSelection(.enabled)
                    }
                    Spacer()
                    if let last = model.transcript.last(where: { if case .prompt = $0.kind { return true }; return false }) {
                        Button("Edit & Retry") {
                            model.sessionDrafts[session.id] = last.text
                            focusRequest += 1
                        }
                        .disabled(!draft.isEmpty)
                    }
                }
                .padding(.horizontal, 22).padding(.vertical, 12)
                .frame(maxWidth: ChatLayout.width)
            }
            if session.status == .done, let last = model.transcript.last,
               case .event(.completed(_, false, let usage)) = last.kind {
                TurnSummary(session: session, usage: usage, date: last.date).id(last.id)
            }
            if model.inTerminal(session) {
                Text("Exit the Antigravity terminal to send in chat again.").font(.callout).foregroundStyle(Theme.muted)
            }
            if !model.queuedInputs.isEmpty {
                queueView
            }
            composer.zIndex(1)
        }
        .sheet(isPresented: $reviewing) { ChangeReview(session: session) }
    }

    private var header: some View {
        HStack(spacing: 12) {
            AgentBadge(agent: session.agent, size: 38)
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: session.title)
                    .font(.system(size: 17, weight: .medium)).tracking(-0.4)
                    .lineLimit(2).help(Text(verbatim: session.title))
                HStack(spacing: 6) {
                    StatusLabel(status: session.status)
                    Text(verbatim: "·")
                    Text(verbatim: session.agent.displayName)
                    if let effort = session.effort {
                        EffortBars(effort: effort, agent: session.agent)
                        Text(effort.label)
                    }
                    if let branch = session.branch {
                        Text(verbatim: "·")
                        Text(verbatim: branch).font(.caption.monospaced())
                    }
                }
                .font(.callout).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
            if running {
                Button { Task { await model.stop(session.id) } } label: {
                    Label("Stop", systemImage: "stop.fill")
                        .font(.callout.weight(.semibold)).foregroundStyle(Theme.red).padding(7)
                }
                .buttonStyle(QuietButton())
            }
            IconButton(title: "Hand Off", icon: "arrowshape.turn.up.right") {
                model.startHandoff(session)
            }
            IconButton(title: "Review Changes", icon: "plus.forwardslash.minus") { reviewing = true }
            Menu {
                SessionActions(session: session)
                if !related.isEmpty {
                    Section("Related Sessions") {
                        ForEach(related) { other in
                            Button { model.select(.session(other.id)) } label: {
                                Text(verbatim: other.agent.displayName + " · " + other.title)
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 25, height: 28)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Session Actions")
        }
        .padding(.horizontal, 22).padding(.vertical, 19)
    }

    private var running: Bool {
        session.status == .running && model.activeSessionID == session.id
    }

    private var queueView: some View {
        VStack(spacing: 4) {
            HStack {
                Label(running ? "Queued" : "Queue paused", systemImage: "text.line.first.and.arrowtriangle.forward")
                Text(verbatim: "\(model.queuedInputs.count)").monospacedDigit()
                Spacer()
                if !running {
                    Button("Resume queue") { Task { await model.resumeQueue(session) } }
                        .disabled(model.inTerminal(session) || model.sending.contains(session.id))
                }
            }
            .font(.callout.weight(.medium)).foregroundStyle(Theme.muted)
            if model.queuedInputs.count > 3 {
                ScrollView {
                    LazyVStack(spacing: 0) { queueRows }
                }.frame(height: 78)
            } else {
                VStack(spacing: 0) { queueRows }
            }
        }
        .padding(.horizontal, 32).padding(.vertical, 8)
        .frame(maxWidth: ChatLayout.width)
    }

    private var queueRows: some View {
        ForEach(model.queuedInputs) { input in
            HStack(spacing: 8) {
                Text(verbatim: input.body).font(.callout).lineLimit(1)
                    .help(Text(verbatim: input.body))
                Spacer()
                Button { Task { await model.removeQueued(input) } } label: {
                    Image(systemName: "xmark").font(.caption).frame(width: 24, height: 24)
                }
                .buttonStyle(QuietButton())
                .help("Remove from queue").accessibilityLabel("Remove from queue")
            }
            .frame(height: 26)
        }
    }

    private var composer: some View {
        let blocked = model.sending.contains(session.id) || model.inTerminal(session)
            || (!running && (!model.queuedInputs.isEmpty || session.status == .running))
        let busy = running || blocked
        let steer: (() -> Void)? = running ? { sendDraft(.steer) } : nil
        return AgentComposer(agent: session.agent, model: session.model, effort: session.effort,
                             permission: session.permission, session: session,
                             text: Binding(get: { draft }, set: { model.sessionDrafts[session.id] = $0 }),
                             canSend: !blocked && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                             busy: busy, steer: steer, focusRequest: focusRequest, review: { reviewing = true },
                             setMode: { mode in Task { await model.setPermission(mode, for: session) } },
                             configure: { id, effort in Task { await model.setModel(id, effort: effort, for: session) } },
                             send: { sendDraft(running ? .queue : .send) })
            .padding(.horizontal, 20).padding(.bottom, 16)
            .frame(maxWidth: ChatLayout.width)
    }

    private func sendDraft(_ mode: AppModel.SendMode) {
        let text = draft
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task { await model.send(text, to: session.id, mode: mode) }
    }
}

struct TranscriptRow: View {
    @Environment(AppModel.self) private var model
    let item: TranscriptItem
    let session: Session

    var body: some View {
        switch item.kind {
        case .prompt(let from):
            VStack(alignment: .trailing, spacing: 4) {
                if from != Address.human, let bot = model.bot(String(from.dropFirst(4))) {
                    Text(verbatim: bot.name).font(.caption).foregroundStyle(Theme.accent)
                }
                PromptBubble(text: item.text)
                if let mode = item.delivery { DeliveryLabel(mode: mode) }
            }
        case .event(let event):
            switch event {
            case .text(let text):
                HStack(alignment: .top, spacing: 10) {
                    AgentBadge(agent: session.agent, size: 24)
                    ReplyMarkdown(source: text, directory: session.workdir)
                        .equatable()
                        .padding(.top, 2)
                        .contextMenu {
                            ReplyActions(text: text, scope: model.project(session.projectID).map(MemoryEntry.Scope.project) ?? .global)
                        }
                }
            case .image(let url):
                ReplyImage(url: url, label: "").padding(.leading, 34)
            case .toolUse(let name, let detail):
                if name == "cua_repl.js", let data = detail.data(using: .utf8),
                   let args = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let title = args["title"] as? String, !title.isEmpty {
                    Label { Text(verbatim: title) } icon: { Image(systemName: "display") }
                        .font(.callout).foregroundStyle(Theme.muted)
                        .help(detail).padding(.leading, 34)
                } else {
                    HStack(spacing: 7) {
                        Image(systemName: "terminal")
                        Text(verbatim: name).fontWeight(.medium)
                        Text(verbatim: detail).foregroundStyle(Theme.muted).lineLimit(2)
                    }
                    .font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                    .padding(9)
                    .background(Theme.sidebar, in: RoundedRectangle(cornerRadius: 8))
                    .padding(.leading, 34)
                }
            case .completed(let result, let isError, _):
                if isError {
                    Text(verbatim: result).foregroundStyle(Theme.red).textSelection(.enabled)
                        .padding(.leading, 34)
                }
            case .rateLimited(let message, let reset):
                VStack(alignment: .leading, spacing: 5) {
                    let reason = reset == nil ? message : String(message.split(separator: "|").first ?? "")
                    Text(verbatim: reason).textSelection(.enabled)
                    if let reset {
                        HStack {
                            Text("Resets")
                            Text(reset, format: .dateTime.month().day().hour().minute())
                        }
                        .font(.callout)
                    }
                }
                .foregroundStyle(Theme.gold).padding(.leading, 34)
            case .notice(let message):
                Label { Text(verbatim: message).textSelection(.enabled) } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .foregroundStyle(Theme.gold)
                .padding(.leading, 34)
            default:
                Text(verbatim: item.text).font(.caption).foregroundStyle(Theme.muted)
            }
        }
    }
}

private struct TurnSummary: View {
    @Environment(AppModel.self) private var model
    @State private var report: SessionUsage?
    let session: Session
    let usage: TokenUsage?
    let date: Date

    var body: some View {
        HStack(spacing: 10) {
            StatusLabel(status: .done)
            if let report { UsagePriceButton(report: report) }
            if let input = report?.total.inputTokens ?? usage?.inputTokens {
                Label { Text(input, format: .number) } icon: { Image(systemName: "arrow.up") }
                    .help("Input tokens")
            }
            if let output = report?.total.output.tokens ?? usage?.outputTokens {
                Label { Text(output, format: .number) } icon: { Image(systemName: "arrow.down") }
                    .help("Output tokens")
            }
            Spacer(minLength: 0)
            Text(date, style: .time)
        }
        .font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.muted)
        .lineLimit(1).minimumScaleFactor(0.85)
        .padding(.horizontal, 26).padding(.bottom, 9)
        .frame(maxWidth: ChatLayout.width)
        .task { report = await model.usageReport(for: session) }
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
                    LabeledContent("Permissions") { Text(session.permission.title(for: session.agent)) }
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
            .frame(width: 340, height: 465)
        } else {
            Text("Select a session").foregroundStyle(.secondary)
        }
    }
}
#endif
