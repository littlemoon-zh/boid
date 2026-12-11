#if os(macOS)
import BoidCore
import SwiftUI

/// The right-hand panel (⌘B): a chat with one bot at a time. The session you
/// were in stays where it is.
struct BotPanel: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 0) {
            if let bot = model.selectedBot {
                BotHeader(bot: bot)
                Rectangle().fill(Theme.line).frame(height: 1)
                chat(bot)
                composer(bot)
            } else {
                HStack {
                    Text("Bots").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    CloseButton()
                }
                .padding(.leading, 14)
                .padding(.trailing, 10)
                .frame(height: 44)
                Rectangle().fill(Theme.line).frame(height: 1)
                BotsEmptyState()
            }
        }
        .background(Theme.panel)
        .task { await model.loadBotChat() }
    }

    private func chat(_ bot: Bot) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if model.botChat.isEmpty, !model.busyBots.contains(bot.id) {
                        BotIntro(bot: bot)
                    }
                    ForEach(model.botChat) { message in
                        BotMessageRow(message: message)
                    }
                    if model.busyBots.contains(bot.id) {
                        HStack(spacing: 7) {
                            ProgressView().controlSize(.small)
                            Text("Thinking…")
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.text3)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: model.botChat.count) {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .onChange(of: model.busyBots) {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
    }

    private func composer(_ bot: Bot) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message \(bot.name)…", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1...6)
                .onSubmit { send() }
                .padding(.vertical, 4)
            SendButton(enabled: !draft.isBlank) { send() }
        }
        .padding(.leading, 11)
        .padding([.trailing, .vertical], 5)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.strongLine))
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 12)
    }

    private func send() {
        let text = draft
        guard !text.isBlank else { return }
        draft = ""
        Task { await model.sendToBot(text) }
    }
}

/// Avatar, a name that switches bots, how proactive it is, ⋯ and close.
private struct BotHeader: View {
    @Environment(AppModel.self) private var model
    let bot: Bot

    var body: some View {
        HStack(spacing: 8) {
            BotAvatar(name: bot.name, size: 22)
            Menu {
                ForEach(model.bots) { other in
                    Button {
                        model.selectBot(other.id)
                    } label: {
                        if other.id == bot.id {
                            Label(other.name, systemImage: "checkmark")
                        } else {
                            Text(verbatim: other.name)
                        }
                    }
                }
                Divider()
                Button("New Bot…") { model.botSheet = BotSheetRequest() }
                Button("Edit \(bot.name)…") { model.botSheet = BotSheetRequest(existing: bot) }
            } label: {
                Text(verbatim: bot.name)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .font(.system(size: 13, weight: .semibold))
            .tint(Color.primary)
            .help("Switch bots")
            Text(bot.proactivity.label)
                .font(.system(size: 11))
                .foregroundStyle(Theme.text3)
                .lineLimit(1)
                .help(Text(bot.proactivity.explanation))
            Spacer(minLength: 4)
            Menu {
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
                Button("Edit \(bot.name)…") { model.botSheet = BotSheetRequest(existing: bot) }
                Divider()
                Button("Delete Bot", role: .destructive) { model.confirmDeleteBot = bot }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .tint(Theme.text3)
            .help("More")
            CloseButton()
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .frame(height: 44)
    }
}

private struct CloseButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            model.toggleBots()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.text3)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Close (⌘B)")
        .accessibilityLabel(Text("Close"))
    }
}

/// Shown above an empty chat: what this bot may do.
private struct BotIntro: View {
    @Environment(AppModel.self) private var model
    let bot: Bot

    var body: some View {
        let names = model.projects.filter { bot.projectIDs.contains($0.id) }.map(\.name)
        VStack(alignment: .leading, spacing: 4) {
            Text("Ask \(bot.name) in plain words.")
            Group {
                if names.isEmpty {
                    Text("It can't open sessions yet. Allow it in a project's settings.")
                } else {
                    Text("It can open sessions in \(names.joined(separator: ", ")).")
                }
            }
            .foregroundStyle(Theme.text3)
        }
        .font(.system(size: 12.5))
    }
}

/// No bots yet: what a bot is, and two examples to start from.
private struct BotsEmptyState: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "bubble.left")
                .font(.system(size: 14))
                .foregroundStyle(Theme.text2)
                .frame(width: 36, height: 36)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.strongLine))
                .padding(.bottom, 12)
            Text("Bots stay on for you")
                .font(.system(size: 16, weight: .semibold))
            Text("Tell a bot what you want in plain words. It opens sessions in your projects, watches them, and tells you what happened.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.text2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)
                .padding(.bottom, 16)
            Button {
                model.botSheet = BotSheetRequest()
            } label: {
                Label("New Bot", systemImage: "plus")
            }
            .buttonStyle(PrimaryButtonStyle())
            VStack(alignment: .leading, spacing: 4) {
                Text("Start from an example")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.text3)
                    .padding(.bottom, 2)
                ExampleRow(name: String(localized: "Work"), note: "Watches your projects") {
                    model.botSheet = BotSheetRequest(preset: Bot(name: String(localized: "Work"), proactivity: .suggest,
                                                                 projectIDs: model.projects.map(\.id)))
                }
                ExampleRow(name: String(localized: "Travel"), note: "No projects, just chat") {
                    model.botSheet = BotSheetRequest(preset: Bot(name: String(localized: "Travel"), proactivity: .report))
                }
            }
            .padding(.top, 24)
        }
        .padding(.horizontal, 20)
        .padding(.top, 34)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

private struct ExampleRow: View {
    let name: String
    let note: LocalizedStringKey
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                BotAvatar(name: name, size: 18)
                Text(verbatim: name).fontWeight(.semibold)
                Text(verbatim: "·").foregroundStyle(Theme.text3)
                Text(note).foregroundStyle(Theme.text3)
                Spacer(minLength: 0)
            }
            .font(.system(size: 12))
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

/// Your message on the right; the bot's on the left, with a card for any session it mentions.
private struct BotMessageRow: View {
    @Environment(AppModel.self) private var model
    let message: MailMessage

    var body: some View {
        if message.sender == Address.human {
            HStack {
                Spacer(minLength: 40)
                Text(verbatim: message.body)
                    .font(.system(size: 13))
                    .lineSpacing(2)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.selection))
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                MarkdownText(text: message.body)
                    .font(.system(size: 13))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let id = message.sessionID, let session = model.sessions.first(where: { $0.id == id }) {
                    SessionCard(session: session)
                        .padding(.top, 8)
                }
            }
            .padding(.leading, message.kind == .escalate ? 10 : 0)
            .overlay(alignment: .leading) {
                if message.kind == .escalate {
                    Rectangle().fill(Theme.warn).frame(width: 2)
                }
            }
        }
    }
}

/// A session a bot opened or reports on. Click to open it.
struct SessionCard: View {
    @Environment(AppModel.self) private var model
    let session: Session
    @State private var hovering = false

    var body: some View {
        Button {
            model.select(.session(session.id))
        } label: {
            HStack(spacing: 9) {
                AgentGlyph(agent: session.agent, size: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: session.title)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        if let name = model.project(session.projectID)?.name {
                            Text(verbatim: name)
                        }
                        AgentDetail(choice: AgentChoice(session))
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.text3)
                    .lineLimit(1)
                }
                Spacer(minLength: 6)
                StatusMark(status: session.status)
                Text(session.status.label)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.text2)
            }
            .font(.system(size: 12.5))
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Theme.hover : Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.strongLine))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
#endif
