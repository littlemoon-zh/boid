#if os(macOS)
import AppKit
import BoidCore
import SwiftUI

/// One prompt and what the agent did about it.
struct TranscriptRun: Identifiable {
    var id: String
    var prompt: TranscriptItem?
    var events: [TranscriptItem] = []
    var completed: TranscriptItem?

    /// Splits a transcript at each message sent to the session.
    static func split(_ items: [TranscriptItem]) -> [TranscriptRun] {
        var runs: [TranscriptRun] = []
        for item in items {
            if case .prompt = item.kind {
                runs.append(TranscriptRun(id: item.id, prompt: item))
                continue
            }
            if runs.isEmpty || runs[runs.count - 1].completed != nil {
                runs.append(TranscriptRun(id: item.id))
            }
            if case .event(.completed) = item.kind {
                runs[runs.count - 1].completed = item
            } else {
                runs[runs.count - 1].events.append(item)
            }
        }
        return runs
    }

    /// The last thing the agent said, shown in full after a finished run.
    var answer: TranscriptItem? {
        guard completed != nil else { return nil }
        return events.last { if case .event(.text) = $0.kind { return true } else { return false } }
    }

    /// Everything a finished run folds into "N steps".
    var steps: [TranscriptItem] {
        events.filter { item in
            if item.id == answer?.id { return false }
            if case .event(.rateLimited) = item.kind { return false }
            return true
        }
    }

    var rateLimits: [TranscriptItem] {
        events.filter { if case .event(.rateLimited) = $0.kind { return true } else { return false } }
    }

    var duration: TimeInterval? {
        guard let start = prompt?.date ?? events.first?.date, let end = completed?.date else { return nil }
        return end.timeIntervalSince(start)
    }
}

/// A session: its transcript and a message box that resumes it.
struct SessionView: View {
    @Environment(AppModel.self) private var model
    let session: Session
    @State private var draft = ""

    var body: some View {
        let runs = TranscriptRun.split(model.transcript)
        let running = session.status == .running
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if runs.isEmpty, !running {
                            EmptySessionNote(session: session)
                        }
                        ForEach(Array(runs.enumerated()), id: \.element.id) { index, run in
                            RunView(run: run, session: session, isCurrent: index == runs.count - 1 && running)
                        }
                        if running {
                            WorkingRow(since: runs.last?.prompt?.date ?? session.updatedAt)
                        }
                        if session.status == .waitingHuman {
                            WaitingCard(session: session)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, 18)
                    .padding(.bottom, 12)
                    .frame(maxWidth: 800, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .defaultScrollAnchor(.bottom)
                .onChange(of: model.transcript.count) {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
                .onChange(of: session.status) {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            Composer(text: $draft,
                     placeholder: placeholder(running: running, empty: runs.isEmpty),
                     running: running,
                     send: { sendDraft() },
                     stop: { Task { await model.stop(session.id) } }) {
                AgentChip(choice: choiceBinding, lockAgent: true, note: "Changes apply from the next message.")
                if let branch = session.branch {
                    BranchTag(branch: branch)
                }
            }
            .frame(maxWidth: 800)
            .padding(.horizontal, 18)
            .padding(.top, 6)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.background)
        .navigationTitle(Text(verbatim: session.title))
        .navigationSubtitle(Text(verbatim: subtitle))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if running {
                    Button {
                        Task { await model.stop(session.id) }
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .help("Stop this run")
                }
                Menu {
                    Button("Open Folder") { NSWorkspace.shared.open(URL(fileURLWithPath: session.workdir)) }
                    Button("Copy Resume Command") {
                        if let id = session.externalID { copyResumeCommand(session, externalID: id) }
                    }
                    .disabled(session.externalID == nil)
                    if let project = model.project(session.projectID) {
                        Divider()
                        Button("Make Default for \(project.name)") { Task { await model.makeDefault(from: session) } }
                    }
                } label: {
                    Label("More", systemImage: "ellipsis.circle")
                }
                .help("More")
            }
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if let name = model.project(session.projectID)?.name { parts.append(name) }
        if let branch = session.branch { parts.append(branch) }
        return parts.joined(separator: " · ")
    }

    private func placeholder(running: Bool, empty: Bool) -> LocalizedStringKey {
        if running { return "It's working. Stop it, or wait to send a follow-up…" }
        if empty { return "Write the first message…" }
        if session.status == .waitingHuman { return "Reply…" }
        return "Ask for more changes…"
    }

    private var choiceBinding: Binding<AgentChoice> {
        Binding(
            get: { AgentChoice(session) },
            set: { choice in
                Task { await model.setModel(choice.model, effort: choice.effort, for: session) }
            }
        )
    }

    private func sendDraft() {
        let text = draft
        guard !text.isBlank, session.status != .running else { return }
        draft = ""
        Task { await model.send(text) }
    }
}

private struct EmptySessionNote: View {
    let session: Session

    var body: some View {
        HStack(spacing: 8) {
            AgentGlyph(agent: session.agent, size: 18)
            Text("\(session.agent.displayName) is ready. Nothing has run yet.")
                .foregroundStyle(Theme.text3)
        }
        .font(.system(size: 12.5))
        .padding(.top, 8)
    }
}

/// A prompt, then the agent's steps and answer. A finished run folds its steps.
private struct RunView: View {
    @Environment(AppModel.self) private var model
    let run: TranscriptRun
    let session: Session
    let isCurrent: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if let prompt = run.prompt, case .prompt(let from) = prompt.kind {
                PromptBlock(text: prompt.text, from: from)
            }
            if let completed = run.completed {
                let steps = run.steps
                if !steps.isEmpty {
                    Button {
                        withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))
                                .frame(width: 10)
                            Text("^[\(steps.count) step](inflect: true)")
                            if let duration = run.duration {
                                Text(verbatim: "· " + shortDuration(duration))
                            }
                            Group {
                                if expanded { Text("hide") } else { Text("show") }
                            }
                            .foregroundStyle(Theme.text3)
                        }
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.text2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if expanded {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(steps) { item in EventLine(item: item) }
                        }
                        .padding(.leading, 4)
                    }
                }
                ForEach(run.rateLimits) { item in EventLine(item: item) }
                if let answer = run.answer {
                    EventLine(item: answer)
                }
                CompletedLine(item: completed, duration: run.duration)
            } else {
                ForEach(run.events) { item in EventLine(item: item) }
            }
        }
    }
}

/// What you (or a bot) sent: a small name, then the text.
private struct PromptBlock: View {
    @Environment(AppModel.self) private var model
    let text: String
    let from: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Group {
                if from == Address.human {
                    Text("You")
                } else if from.hasPrefix("bot:"), let bot = model.bot(String(from.dropFirst(4))) {
                    Text(verbatim: bot.name)
                } else {
                    Text(verbatim: from)
                }
            }
            .font(.system(size: 11.5, weight: .semibold))
            Text(verbatim: text)
                .font(.system(size: 13))
                .lineSpacing(2)
                .textSelection(.enabled)
        }
        .padding(.top, 6)
    }
}

/// One event: an answer in full, a tool call as a quiet line.
private struct EventLine: View {
    let item: TranscriptItem

    var body: some View {
        if case .event(let event) = item.kind {
            switch event {
            case .text(let text):
                MarkdownText(text: text)
                    .font(.system(size: 13))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .toolUse(let name, let detail):
                HStack(spacing: 7) {
                    Circle().fill(Theme.text3).frame(width: 4, height: 4).padding(.horizontal, 3)
                    Text(verbatim: name).foregroundStyle(Theme.text2)
                    if !detail.isEmpty {
                        Text(verbatim: detail)
                            .font(Theme.mono(11))
                            .foregroundStyle(Theme.text3)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .font(.system(size: 11.5))
                .help(Text(verbatim: detail))
            case .notice(let message):
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.warn)
                    Text(verbatim: message)
                        .foregroundStyle(Theme.text2)
                        .textSelection(.enabled)
                }
                .font(.system(size: 11.5))
            case .rateLimited(let message, let resetsAt):
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "hourglass")
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.warn)
                    VStack(alignment: .leading, spacing: 2) {
                        if let resetsAt {
                            Text("Hit a usage limit. It resets at \(resetsAt.formatted(date: .omitted, time: .shortened)).")
                        } else {
                            Text("Hit a usage limit.")
                        }
                        Text(verbatim: message)
                            .foregroundStyle(Theme.text3)
                            .lineLimit(3)
                    }
                }
                .font(.system(size: 12))
            default:
                EmptyView()
            }
        }
    }
}

/// "✓ Done in 3m 12s · $0.04", or what went wrong.
private struct CompletedLine: View {
    let item: TranscriptItem
    let duration: TimeInterval?

    var body: some View {
        if case .event(.completed(let result, let isError, let usage)) = item.kind {
            if isError {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.bad)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Failed").fontWeight(.medium).foregroundStyle(Theme.bad)
                        if !result.isBlank {
                            Text(verbatim: result)
                                .foregroundStyle(Theme.text2)
                                .textSelection(.enabled)
                                .lineLimit(8)
                        }
                    }
                }
                .font(.system(size: 12))
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.strongLine))
            } else {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.good)
                    if let duration {
                        Text("Done in \(shortDuration(duration))")
                    } else {
                        Text("Done")
                    }
                    if let cost = usage?.costUSD {
                        Text(verbatim: "· " + String(format: "$%.2f", cost))
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.text3)
            }
        }
    }
}

/// Spinner and a running clock while the agent works.
private struct WorkingRow: View {
    let since: Date

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Working")
            Text(since, style: .timer)
                .font(Theme.mono(11))
                .monospacedDigit()
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.text3)
    }
}

/// The agent stopped to ask you something.
private struct WaitingCard: View {
    let session: Session

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Circle().fill(Theme.warn).frame(width: 7, height: 7)
                Text("\(session.agent.displayName) is waiting for you")
            }
            .font(.system(size: 11))
            .foregroundStyle(Theme.text3)
            if !session.summary.isBlank {
                Text(verbatim: session.summary)
                    .font(.system(size: 13))
                    .textSelection(.enabled)
            }
            Text("Reply below.")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.text3)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.strongLine))
        .overlay(alignment: .leading) {
            Rectangle().fill(Theme.warn).frame(width: 2).padding(.vertical, 1)
        }
    }
}

/// Inline Markdown (bold, code, links) with line breaks kept; plain text if it doesn't parse.
struct MarkdownText: View {
    let text: String

    var body: some View {
        if let attributed = try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            Text(attributed)
        } else {
            Text(verbatim: text)
        }
    }
}
#endif
