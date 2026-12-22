#if os(macOS)
import BoidCore
import SwiftUI

/// The bot owns one long-lived conversation. Its work can be inspected on demand.
struct BotToolbar: View {
    @Environment(AppModel.self) private var model
    let bot: Bot
    @Binding var showingThreads: Bool

    var body: some View {
        let threads = model.threads(for: bot)
        let running = threads.filter(SessionFilter.active.matches).count
        HStack(spacing: 9) {
            BotAvatar(size: 26)
            Text(verbatim: bot.name)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.ink)
                .help(Text(verbatim: bot.name))
        }
        Spacer(minLength: 0)
        Button { showingThreads.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: running > 0 ? "waveform" : "text.bubble")
                    .foregroundStyle(running > 0 ? Theme.blue : Theme.muted)
                Text("Threads")
                if !threads.isEmpty {
                    Text(verbatim: "\(threads.count)").font(.caption).monospacedDigit()
                        .padding(.horizontal, 5).frame(minWidth: 19, minHeight: 18)
                        .background(Theme.muted.opacity(0.11), in: Capsule())
                }
            }
            .padding(.horizontal, 8).frame(height: 30)
        }
        .buttonStyle(QuietButton(selected: showingThreads))
        .help("Threads").keyboardShortcut("b", modifiers: [.command, .option])
        Hairline(vertical: true).frame(height: 18)
        IconButton(title: "Memory", icon: "book.closed") {
            model.memoryEditor = MemoryEntry(scope: .bot(bot))
        }
        IconButton(title: "Bot Settings", icon: "gearshape") { model.editingBot = bot }
    }
}

struct BotThreads: View {
    @Environment(AppModel.self) private var model
    let bot: Bot
    var close: () -> Void

    var body: some View {
        let threads = model.threads(for: bot)
        VStack(spacing: 0) {
            HStack {
                Text("Threads").font(.system(size: 13, weight: .medium))
                Spacer()
                IconButton(title: "Close", icon: "xmark", action: close)
            }
            .padding(.horizontal, 16)
            .frame(height: 56)
            .background(WindowDragArea())
            Hairline()
            if threads.isEmpty {
                ContentUnavailableView {
                    Label("No Threads Yet", systemImage: "text.bubble")
                } description: {
                    Text("Ask this bot to start a task, or choose it under Report To.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(threads) { session in
                            ThreadLink(session: session, compact: true)
                        }
                    }
                    .padding(10)
                }
            }
        }
    }
}

private struct ThreadLink: View {
    @Environment(AppModel.self) private var model
    let session: Session
    var compact = false

    var body: some View {
        Button { model.select(.session(session.id)) } label: {
            HStack(spacing: 10) {
                AgentBadge(agent: session.agent, size: compact ? 21 : 18)
                if compact {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: session.title).font(.system(size: 13)).lineLimit(2)
                        HStack(spacing: 6) {
                            Text(verbatim: session.agent.displayName)
                            Spacer(minLength: 0)
                            status
                        }
                        .font(.callout).foregroundStyle(Theme.muted)
                    }
                } else {
                    Text(verbatim: session.title).lineLimit(1)
                    if let project = model.project(session.projectID) {
                        Text(verbatim: project.name).foregroundStyle(Theme.muted).lineLimit(1)
                            .layoutPriority(-1)
                    }
                    status
                    Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(Theme.muted)
                }
            }
            .font(.callout)
            .padding(compact ? 10 : 8)
            .contentShape(Rectangle())
            .background(Theme.panel.opacity(compact ? 0 : 1), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(QuietButton())
        .accessibilityLabel(Text(verbatim: session.title))
        .accessibilityValue(Text(verbatim: session.agent.displayName) + Text(verbatim: " · ") + Text(session.status.label))
        .contextMenu { SessionActions(session: session) }
    }

    @ViewBuilder private var status: some View {
        if session.status == .done {
            Label("Done", systemImage: "checkmark").font(.caption).foregroundStyle(Theme.muted).fixedSize()
        } else {
            StatusLabel(status: session.status)
        }
    }
}

struct BotConversation: View {
    @Environment(AppModel.self) private var model
    @Environment(\.controlActiveState) private var active
    let bot: Bot
    @State private var showingOptions = false
    @FocusState private var focused: Bool
    @State private var nearBottom = true

    var body: some View {
        VStack(spacing: 0) {
            if !model.botChatLoaded {
                Spacer()
            } else if model.botChat.isEmpty && !model.busyBots.contains(bot.id) {
                VStack(spacing: 12) {
                    FlightIllustration().frame(maxWidth: 300, maxHeight: 106).layoutPriority(-1)
                    Text(verbatim: bot.name).font(.system(size: 24, weight: .medium))
                    Text("What would you like to work on?")
                        .font(.system(size: 14)).lineSpacing(4).foregroundStyle(Theme.muted)
                        .multilineTextAlignment(.center).frame(maxWidth: 360).fixedSize(horizontal: false, vertical: true)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                chat
            }
            composer(bot)
        }
        .onAppear { focused = true }
        .onChange(of: model.botChat.last?.id, initial: true) { markRead() }
        .onChange(of: active) { markRead() }
        .onChange(of: nearBottom) { markRead() }
    }

    private func markRead() {
        guard active == .key, nearBottom else { return }
        Task { await model.markBotRead(bot.id) }
    }

    private var chat: some View {
        ConversationScroll(scope: "bot.\(bot.id)", history: .init(bot: model.botChat),
                           spacing: 24, busy: model.busyBots.contains(bot.id),
                           onBottomChange: { nearBottom = $0 }) { message in
            BotMessageRow(message: message, bot: bot)
        } activity: {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Thinking…").foregroundStyle(Theme.muted)
            }
        }
    }

    private func composer(_ bot: Bot) -> some View {
        let text = Binding(get: { model.botDrafts[bot.id] ?? "" }, set: { model.botDrafts[bot.id] = $0 })
        let blocked = model.sendingToBots.contains(bot.id)
        let running = model.busyBots.contains(bot.id)
        let steer: (() -> Void)? = running ? { send(bot, steer: true) } : nil
        return SlashComposer(agent: bot.agent, bot: bot, text: text, focused: $focused,
                             placeholder: "Ask \(bot.name)…", lines: 2,
                             canSend: !blocked && !text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                             blocked: blocked, steer: steer, send: { send(bot) }) {
            Button { model.editingBot = bot } label: {
                HStack(spacing: 6) {
                    AgentBadge(agent: bot.agent, size: 17)
                    let session = bot.sessionID.flatMap { model.botSessionByID[$0] }
                    let catalog = model.models.catalog(model.modelSource(for: bot.agent, session: session))
                    Text(verbatim: catalog.option(for: bot.model)?.name ?? bot.model ?? bot.agent.displayName).lineLimit(1)
                    if let effort = bot.effort {
                        EffortBars(effort: effort, agent: bot.agent)
                        Text(effort.label).lineLimit(1)
                    }
                }
                .font(.callout).padding(6)
            }
            .buttonStyle(QuietButton()).help("Bot Settings")
            Button { showingOptions.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                    Text(bot.alwaysOn ? bot.proactivity.label : "Report")
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .font(.callout)
                .foregroundStyle(Theme.muted)
                .padding(6)
            }
            .buttonStyle(QuietButton())
            .help(bot.proactivity.explanation)
            .popover(isPresented: $showingOptions) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        AgentBadge(agent: bot.agent)
                        Text(verbatim: bot.agent.displayName).font(.headline)
                        if let model = bot.model { Text(verbatim: model).foregroundStyle(Theme.muted) }
                    }
                    if let effort = bot.effort {
                        LabeledContent("Thinking Effort") { Text(effort.label) }
                    }
                    let projects = model.projects.filter { bot.projectIDs.contains($0.id) }.map(\.name)
                    if projects.isEmpty {
                        Label("Standalone sessions", systemImage: "bubble.left")
                    } else {
                        Text("Project access: \(projects.joined(separator: ", "))")
                    }
                    Divider()
                    Toggle("Wake on task updates", isOn: Binding(
                        get: { bot.alwaysOn },
                        set: { enabled in
                            var updated = bot
                            updated.alwaysOn = enabled
                            Task { await model.update(updated) }
                        }
                    ))
                    .toggleStyle(.switch)
                    Text("When off, task updates are posted without a model call.")
                        .font(.callout).foregroundStyle(Theme.muted)
                    Text("How Proactive").font(.headline)
                    ForEach(Proactivity.allCases) { level in
                        Button {
                            var updated = bot
                            updated.proactivity = level
                            Task { await model.update(updated) }
                            showingOptions = false
                        } label: {
                            HStack(alignment: .top) {
                                Image(systemName: bot.proactivity == level ? "checkmark.circle.fill" : "circle")
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(level.label).fontWeight(.medium)
                                    Text(level.explanation).font(.callout).foregroundStyle(Theme.muted)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                            }
                            .padding(9)
                        }
                        .buttonStyle(QuietButton(selected: bot.proactivity == level))
                    }
                }
                .padding(16).frame(width: 290)
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 16)
        .frame(maxWidth: ChatLayout.width)
    }

    private func send(_ bot: Bot, steer: Bool = false) {
        guard let text = model.botDrafts[bot.id], !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        focused = true
        Task { await model.sendToBot(text, to: bot, steer: steer) }
    }
}

struct BotAvatar: View {
    var size: CGFloat = 28

    var body: some View {
        HStack(spacing: size * 0.13) {
            ForEach(0..<2) { _ in
                Capsule().frame(width: size * 0.10, height: size * 0.23)
            }
        }
        .foregroundStyle(Theme.canvas)
        .frame(width: size * 0.68, height: size * 0.48)
        .background(Theme.accent, in: RoundedRectangle(cornerRadius: size * 0.16))
        .frame(width: size, height: size)
        .background(Theme.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: size * 0.32))
        .accessibilityHidden(true)
    }
}

struct BotMessageRow: View {
    @Environment(AppModel.self) private var model
    let message: MailMessage
    let bot: Bot

    var body: some View {
        if message.sender == Address.human {
            VStack(alignment: .trailing, spacing: 5) {
                PromptBubble(text: message.body)
                if model.queuedBotMessages.contains(message.id) {
                    Label("Queued", systemImage: "clock").font(.caption).foregroundStyle(Theme.muted)
                } else if let mode = message.delivery {
                    DeliveryLabel(mode: mode)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    BotAvatar(size: 18)
                    Text(verbatim: bot.name).font(.callout.weight(.medium)).lineLimit(1)
                    Text(message.createdAt, style: .time).font(.caption).foregroundStyle(Theme.muted)
                }
                let session = message.sessionID.flatMap { model.sessionByID[$0] }
                ReplyMarkdown(source: message.body, directory: session?.workdir ?? model.paths.botWorkdir(bot.id).path)
                    .equatable()
                    .foregroundStyle(message.kind == .escalate ? Theme.red : Theme.ink)
                    .contextMenu {
                        ReplyActions(text: message.body, scope: .bot(bot))
                    }
                if let session, session.botID == bot.id {
                    ThreadLink(session: session).padding(.top, 4)
                }
            }
        }
    }
}
#endif
