#if os(macOS)
import BoidCore
import SwiftUI

struct BotPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.controlActiveState) private var active
    @State private var showingOptions = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                BotAvatar()
                if let bot = model.selectedBot {
                    Menu {
                        ForEach(model.bots) { choice in
                            Button {
                                model.selectBot(choice.id)
                                if model.botFilterID != nil { model.botFilterID = choice.id }
                            } label: {
                                if choice.id == bot.id {
                                    Label { Text(verbatim: choice.name) } icon: { Image(systemName: "checkmark") }
                                } else {
                                    Text(verbatim: choice.name)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(verbatim: bot.name).lineLimit(1).font(.system(size: 14, weight: .semibold))
                            Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                        }
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden)
                    .fixedSize(horizontal: false, vertical: true)
                    .help("Switch Bot")
                } else {
                    Text("Bots").font(.headline)
                }
                Spacer(minLength: 0)
                if let bot = model.selectedBot {
                    IconButton(title: "Memory", icon: "book.closed") {
                        model.memoryEditor = MemoryEntry(scope: .bot(bot))
                    }
                }
                if let bot = model.selectedBot {
                    IconButton(title: "Bot Settings", icon: "gearshape") { model.editingBot = bot }
                } else {
                    IconButton(title: "New Bot", icon: "plus") { model.showNewBot = true }
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 56)
            .background(WindowDragArea())
            Hairline()
            if let bot = model.selectedBot {
                chat(bot)
                composer(bot)
            } else {
                ContentUnavailableView {
                    Label("No Bots Yet", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text("A bot is an assistant beside your projects. It can open sessions for you, watch them and tell you when they finish.")
                } actions: {
                    Button("Create a Bot…") { model.showNewBot = true }.buttonStyle(PrimaryButton())
                }
            }
        }
        .task { await model.loadBotChat() }
        .onChange(of: model.botChat.last?.id, initial: true) { markRead() }
        .onChange(of: active) { markRead() }
    }

    private func markRead() {
        guard active == .key, let id = model.selectedBot?.id else { return }
        Task { await model.markBotRead(id) }
    }

    private func chat(_ bot: Bot) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    let names = model.projects.filter { bot.projectIDs.contains($0.id) }.map(\.name)
                    HStack(spacing: 6) {
                        Image(systemName: "folder")
                        if names.isEmpty {
                            Text("No projects yet. Allow it in a project's page.")
                        } else {
                            Text("Works in \(names.joined(separator: ", "))")
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(model.botChat) { message in
                        BotMessageRow(message: message, bot: bot)
                    }
                    if model.busyBots.contains(bot.id) {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Thinking…").foregroundStyle(Theme.muted)
                        }
                        .id(Int64(-1))
                    }
                }
                .padding(18)
            }
            .onChange(of: model.botChat.last?.id, initial: true) {
                if let last = model.botChat.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private func composer(_ bot: Bot) -> some View {
        VStack(alignment: .leading, spacing: 13) {
            TextField("Ask \(bot.name)…", text: Binding(
                get: { model.botDrafts[bot.id] ?? "" },
                set: { model.botDrafts[bot.id] = $0 }
            ), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .lineLimit(1...6)
                .onSubmit { send(bot) }
            HStack(spacing: 5) {
                Button { showingOptions.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3")
                        Text(bot.alwaysOn ? bot.proactivity.label : "Report")
                        Image(systemName: "chevron.down").font(.caption2)
                    }
                    .font(.callout.weight(.medium))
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
                Spacer()
                SendButton(enabled: !(model.botDrafts[bot.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                    send(bot)
                }
            }
        }
        .messageBox()
        .padding(14)
    }

    private func send(_ bot: Bot) {
        guard let text = model.botDrafts[bot.id], !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        Task { await model.sendToBot(text, to: bot) }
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
            PromptBubble(text: message.body)
        } else {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    BotAvatar(size: 22)
                    Text(verbatim: bot.name).fontWeight(.semibold).lineLimit(1)
                    Text(message.createdAt, style: .time).font(.caption).foregroundStyle(Theme.muted)
                }
                Text(verbatim: message.body)
                    .font(.system(size: 14)).lineSpacing(4)
                    .textSelection(.enabled)
                    .foregroundStyle(message.kind == .escalate ? Theme.red : Theme.ink)
                    .contextMenu {
                        Button("Save to Memory…") {
                            model.memoryEditor = MemoryEntry(scope: .bot(bot), suggestion: message.body)
                        }
                    }
                if let sessionID = message.sessionID, let session = model.sessions.first(where: { $0.id == sessionID }) {
                    Button { model.select(.session(session.id)) } label: {
                        HStack(spacing: 8) {
                            AgentBadge(agent: session.agent)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: session.title).lineLimit(1)
                                Text(verbatim: session.model ?? session.agent.displayName)
                                    .font(.caption).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right")
                        }
                        .padding(10)
                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.line))
                    }
                    .buttonStyle(QuietButton())
                }
            }
        }
    }
}
#endif
