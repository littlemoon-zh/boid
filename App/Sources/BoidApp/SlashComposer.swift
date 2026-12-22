#if os(macOS)
import AppKit
import BoidCore
import SwiftUI

struct SlashSource: Hashable {
    let agent: AgentKind
    let sessionID: String?
    let accountID: String?
    let cwd: String
}

struct SlashAction: Identifiable, Equatable {
    let id: String
    let title: String
    let icon: String
    var native = false

    var spelling: String { native ? id : "boid:" + id }

    static func menu(agent: AgentKind, commands: [AgentCommand], local: [Self], demo: Bool) -> [Self] {
        var actions: [Self] = []
        if agent == .codex && !demo {
            actions = [
                .init(id: "compact", title: String(localized: "Compact this conversation"), icon: "text.badge.minus", native: true),
                .init(id: "plan", title: String(localized: "Plan a task for one turn"), icon: "list.clipboard", native: true),
                .init(id: "review", title: String(localized: "Review uncommitted changes or add instructions"), icon: "doc.text.magnifyingglass", native: true)
            ]
        }
        let priority = ["compact", "context", "plan", "model", "effort", "review"]
        var seen = Set(actions.map(\.id))
        for item in commands where seen.insert(item.id.lowercased()).inserted {
            actions.append(Self(id: item.id, title: item.description, icon: "terminal", native: true))
        }
        actions.sort {
            let a = priority.firstIndex(of: $0.id) ?? priority.count
            let b = priority.firstIndex(of: $1.id) ?? priority.count
            return a == b ? $0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending : a < b
        }
        return merge(native: actions, local: local)
    }

    static func merge(native: [Self], local: [Self]) -> [Self] {
        let ids = Set(native.map { $0.id.lowercased() })
        return native + local.filter { !ids.contains($0.spelling) }
    }

    // Local shortcuts remain available only when no native command owns that name.
    static func matching(_ term: String, in menu: [Self]) -> [Self] {
        if term.isEmpty { return menu }
        if term == "boid" || term.hasPrefix("boid:") {
            return menu.filter { $0.spelling.lowercased().hasPrefix(term) }
        }
        var exact: [Self] = [], starts: [Self] = [], other: [Self] = []
        for item in menu {
            let spelling = item.spelling.lowercased()
            if spelling == term || item.id.lowercased() == term { exact.append(item) }
            else if spelling.hasPrefix(term) || item.id.lowercased().hasPrefix(term) { starts.append(item) }
            else if spelling.contains(term) || item.title.localizedCaseInsensitiveContains(term) { other.append(item) }
        }
        return exact + starts + other
    }
}

/// Both chat surfaces use the same command discovery, completion and dispatch.
struct SlashComposer<Controls: View>: View {
    @Environment(AppModel.self) private var app
    let agent: AgentKind
    var session: Session? = nil
    var bot: Bot? = nil
    @Binding var text: String
    @FocusState.Binding var focused: Bool
    let placeholder: LocalizedStringKey
    let lines: Int
    let canSend: Bool
    let blocked: Bool
    let steer: (() -> Void)?
    let send: () -> Void
    var local: [SlashAction] = []
    var perform: (SlashAction, ComposerCommand?) -> Void = { _, _ in }
    @ViewBuilder let controls: () -> Controls

    @AppStorage(RunningShortcuts.key) private var preference = RunningShortcuts.initial
    @State private var compact = false
    @State private var browsing = false
    @State private var dismissed = false
    @State private var index = 0
    @State private var loaded: SlashSource?
    @State private var commands: [SlashAction] = []
    @State private var failed = false
    @State private var refresh = 0

    private var source: SlashSource {
        let current = session ?? bot?.sessionID.flatMap { app.botSessionByID[$0] }
        let draft = app.selectedDraft
        let folder = session?.workdir ?? bot.map { app.paths.botWorkdir($0.id).path }
            ?? draft?.source?.workdir ?? draft?.project?.path ?? FileManager.default.temporaryDirectory.path
        return SlashSource(agent: agent, sessionID: current?.agent == agent ? current?.id : nil,
                           accountID: current?.agent == agent ? current?.accountID : nil, cwd: folder)
    }

    private var command: ComposerCommand? {
        ComposerCommand(String(text.drop(while: \.isWhitespace)))
    }
    private var visible: Bool { !blocked && !dismissed && (browsing || (focused && command?.editingName == true)) }
    private var loading: Bool { loaded != source }
    private var actions: [SlashAction] {
        let native = loading ? SlashAction.menu(agent: agent, commands: [], local: [], demo: app.isDemo) : commands
        return SlashAction.merge(native: native, local: local)
    }
    private var matches: [SlashAction] { SlashAction.matching(command?.name ?? "", in: actions) }

    private var shortcuts: RunningShortcuts? {
        RunningShortcuts(preference: preference, running: steer != nil, command: visible || command != nil)
    }

    private var toolbar: AnyLayout {
        compact && steer != nil ? AnyLayout(VStackLayout(alignment: .trailing, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 8))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField(placeholder, text: $text, axis: .vertical)
                .focused($focused)
                .textFieldStyle(.plain).chatFont().lineLimit(lines...8)
                .onSubmit { submit(steering: shortcuts?.enter == .steer) }
                .padding(.horizontal, 3)
            toolbar {
                HStack(spacing: 8) {
                    Button {
                        if visible { dismiss() }
                        else { focused = true; browsing = true; dismissed = false; index = 0 }
                    } label: {
                        Text(verbatim: "/").font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .frame(width: 19, height: 19)
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.muted.opacity(0.42)))
                            .frame(width: 26, height: 28)
                    }
                    .accessibilityLabel("Slash commands").help("Slash commands")
                    .buttonStyle(QuietButton(selected: visible)).disabled(blocked)
                    .keyboardShortcut("/", modifiers: .command)
                    controls()
                    Spacer(minLength: 0)
                }
                if let shortcuts {
                    RunningActions(enabled: canSend, shortcuts: shortcuts) { submit(steering: $0 == .steer) }
                } else {
                    SendButton(enabled: canSend || visible) { submit() }
                        .keyboardShortcut(.return, modifiers: .command)
                }
            }
            .lineLimit(1)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 560 } action: { compact = $0 }
        .messageBox()
        .overlay(alignment: .topLeading) {
            if visible { picker }
        }
        .background {
            if visible {
                CommandKeys { key in
                    guard visible else { return false }
                    let count = max(1, matches.count)
                    switch key {
                    case 53: dismiss()
                    case 125: index = (index + 1) % count
                    case 126: index = (index + count - 1) % count
                    case 48: if matches.indices.contains(index) { select(matches[index]) }
                    case 36, 76: submit()
                    default: return false
                    }
                    return true
                }
            }
        }
        .onChange(of: source) { dismissed = false; browsing = false; index = 0; refresh = 0 }
        .onChange(of: text) { index = 0; dismissed = false; browsing = false }
        .onChange(of: focused) { if !focused { browsing = false } }
        .task(id: (browsing || command != nil) ? Lookup(source: source, revision: refresh) : nil) {
            guard browsing || command != nil else { return }
            let key = source
            if refresh > 0 { loaded = nil }
            // Skip transient slashes, e.g. when typing an absolute file path.
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            let result = await app.commands(for: key, refresh: refresh > 0)
            guard !Task.isCancelled, source == key else { return }
            failed = result == nil
            commands = SlashAction.menu(agent: agent, commands: result ?? [], local: [], demo: app.isDemo)
            loaded = key
            index = 0
        }
    }

    private struct Lookup: Equatable {
        let source: SlashSource
        let revision: Int
    }

    private func submit(steering: Bool = false) {
        guard !blocked else { return }
        if command != nil, steering {
            app.errorMessage = String(localized: "Press Return to queue a command. Steer accepts messages only.")
            return
        }
        if visible {
            if command?.name == "boid" && !local.isEmpty && !actions.contains(where: { $0.id == "boid" }) {
                text = "/boid:"
                return
            }
            let rows = matches
            if rows.indices.contains(index) {
                let selected = rows[index]
                if browsing || index != 0 || command?.name != selected.id.lowercased() {
                    // Do not execute a partial local match before the native
                    // command with that name has had a chance to arrive.
                    guard selected.native || index != 0 || command?.name.hasPrefix("boid:") == true
                            || (!loading && !failed) else { return }
                    select(selected)
                    return
                }
            }
        }
        guard canSend else { return }
        if let command {
            guard let action = actions.first(where: {
                $0.spelling.lowercased() == command.name || $0.id.lowercased() == command.name
            }) else {
                app.errorMessage = loading ? String(localized: "Still loading commands. Your draft is saved.")
                    : String(localized: "Command unavailable here. Your draft was not sent.")
                return
            }
            if !action.native {
                if (loading || failed) && command.name != action.spelling {
                    app.errorMessage = String(localized: "Use /boid: to choose a local action while commands are unavailable.")
                    return
                }
                return select(action)
            }
            if agent == .codex && command.name == "plan" && command.arguments.isEmpty { return select(action) }
            if agent == .codex && command.name == "compact" && !command.arguments.isEmpty {
                app.errorMessage = String(localized: "Codex /compact takes no arguments.")
                return
            }
        }
        dismiss()
        if steering { steer?() } else { send() }
    }

    private func select(_ item: SlashAction) {
        let typed = command
        if item.native {
            text = "/" + item.id + " " + (typed?.arguments ?? text)
        } else {
            if typed != nil { text = typed?.arguments ?? "" }
            perform(item, typed)
        }
        dismiss()
        focused = true
    }

    private func dismiss() {
        browsing = false
        dismissed = true
    }

    private var picker: some View {
        let rows = matches
        let height = CGFloat(min(lines == 3 ? 5 : 7, max(rows.count, 1))) * 32
        return VStack(spacing: 3) {
            HStack(spacing: 7) {
                AgentBadge(agent: agent, size: 15)
                Text(verbatim: agent.displayName).font(.callout.weight(.medium))
                if loading { ProgressView().controlSize(.mini) }
                else if failed { Text("Commands unavailable").font(.caption) }
                Spacer()
                if !local.isEmpty && command?.editingName == true {
                    Button("/boid") { text = "/boid:"; focused = true }
                        .buttonStyle(.plain).font(.callout)
                }
                Button { refresh += 1 } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 23, height: 23)
                }.buttonStyle(QuietButton()).disabled(loading).help("Refresh commands")
            }
            .foregroundStyle(Theme.muted).padding(.horizontal, 8).frame(height: 28)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if rows.isEmpty {
                            if !loading && app.canOpenTerminal && bot == nil {
                                Button { dismiss(); app.openTerminal() } label: {
                                    Label("Try this command in Terminal", systemImage: "terminal")
                                        .padding(.horizontal, 9).frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                                }.buttonStyle(QuietButton())
                            } else {
                                Text(loading ? "Loading commands…" : "No matching commands")
                                    .foregroundStyle(Theme.muted).frame(height: 32)
                            }
                        }
                        ForEach(Array(rows.enumerated()), id: \.element.spelling) { offset, item in
                            Button { select(item) } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: item.icon).frame(width: 17).foregroundStyle(Theme.muted)
                                    Text(verbatim: "/" + item.spelling).fontWeight(.medium)
                                    Text(verbatim: item.title).foregroundStyle(Theme.muted).truncationMode(.tail)
                                    Spacer(minLength: 0)
                                    if offset == index { Image(systemName: "return").font(.caption).foregroundStyle(Theme.muted) }
                                }
                                .lineLimit(1).padding(.horizontal, 9).frame(height: 32).contentShape(Rectangle())
                            }
                            .buttonStyle(QuietButton(selected: offset == index))
                            .help(Text(verbatim: item.title))
                            .id(offset)
                        }
                    }
                }
                .frame(height: height)
                .onChange(of: index) { proxy.scrollTo(index) }
            }
        }
        .padding(5).frame(maxWidth: 480)
        .background(Theme.paper, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
        .shadow(color: .black.opacity(0.11), radius: 12, y: 4)
        .offset(y: -height - 48)
    }
}

/// SwiftUI's multiline AppKit field consumes Tab and arrow keys before onKeyPress.
/// Intercept only while the command list is active in this window, outside IME composition.
private struct CommandKeys: NSViewRepresentable {
    let handler: (UInt16) -> Bool
    final class Monitor: NSView {
        var handler: ((UInt16) -> Bool)?
        var token: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === window, event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
                      (window?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true else { return event }
                return handler?(event.keyCode) == true ? nil : event
            }
        }
        func stop() { if let token { NSEvent.removeMonitor(token); self.token = nil } }
    }
    func makeNSView(context: Context) -> Monitor { Monitor() }
    func updateNSView(_ view: Monitor, context: Context) { view.handler = handler }
    static func dismantleNSView(_ view: Monitor, coordinator: ()) { view.stop() }
}
#endif
