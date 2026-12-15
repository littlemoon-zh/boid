#if os(macOS)
import AppKit
import BoidCore
import SwiftUI

/// First and subsequent messages share command dispatch, mode and model controls.
struct AgentComposer: View {
    @Environment(AppModel.self) private var app
    let agent: AgentKind
    let model: String?
    let effort: Effort?
    let permission: PermissionLevel
    var session: Session? = nil
    @Binding var text: String
    let canSend: Bool
    var busy = false
    var focusRequest = 0
    var review: () -> Void = {}
    let setMode: (PermissionLevel) -> Void
    let configure: (String?, Effort?) -> Void
    let send: () -> Void

    @FocusState private var focused: Bool
    @State private var openModels = 0
    @State private var showModes = false
    @State private var showEffort = false
    @State private var confirmFull = false
    @State private var showCost = false
    @State private var costs: SessionUsage?
    @State private var browsing = false
    @State private var dismissed = false
    @State private var index = 0

    private var catalog: ModelCatalog {
        let dir = app.accounts.first { $0.id == session?.accountID && $0.agent == agent }?.configDir
        return app.models.catalog(.init(agent: agent, configDir: dir))
    }
    private var command: ComposerCommand? { ComposerCommand(text) }
    private var active: Bool { !busy && !dismissed && (browsing || (focused && command?.editingName == true)) }
    private var levels: [Effort] { catalog.efforts(for: model) }
    private var plan: Bool { permission == .readOnly && agent != .codex }

    private struct Item: Identifiable {
        let id: String
        let title: String
        let icon: String
        var native = false
    }

    private var items: [Item] {
        var result: [Item] = []
        if agent != .codex {
            result.append(Item(id: "plan", title: plan && agent == .claudeCode
                               ? String(localized: "Exit Plan Mode") : String(localized: "Plan Mode"), icon: "list.clipboard"))
        } else {
            result.append(Item(id: "readonly", title: String(localized: "Read Only"), icon: "lock"))
        }
        if agent == .claudeCode {
            result.append(Item(id: "manual", title: String(localized: "Manual permissions"), icon: "hand.raised"))
        }
        result.append(Item(id: "edit", title: String(localized: "Allow edits"), icon: "pencil"))
        result.append(Item(id: "permissions", title: String(localized: "Change mode"), icon: "slider.horizontal.3"))
        result.append(Item(id: "model", title: String(localized: "Select model"), icon: "cpu"))
        if !levels.isEmpty {
            result.append(Item(id: "effort", title: String(localized: "Thinking Effort"), icon: "chart.bar.fill"))
        }
        if app.canOpenTerminal {
            result.append(Item(id: "terminal", title: String(localized: "Open native CLI"), icon: "terminal"))
        }
        if let session {
            result.append(Item(id: "cost", title: String(localized: "API cost breakdown"), icon: "dollarsign.circle"))
            result.append(Item(id: "diff", title: String(localized: "Review Changes"), icon: "plus.forwardslash.minus"))
            result.append(Item(id: "rename", title: String(localized: "Rename Session"), icon: "pencil.line"))
            if session.projectID != nil {
                result.append(Item(id: "handoff", title: String(localized: "Hand Off"), icon: "arrowshape.turn.up.right"))
                result.append(Item(id: "new", title: String(localized: "New Session"), icon: "square.and.pencil"))
            }
        }
        result.append(Item(id: "memory", title: String(localized: "Memory"), icon: "book.closed"))
        let local = Set(result.map(\.id))
        for item in catalog.commands where !local.contains(item.id) {
            result.append(Item(id: item.id, title: item.description, icon: "terminal", native: true))
        }
        return result
    }

    private var results: [Item] {
        let term = command?.name ?? ""
        guard !term.isEmpty else { return items }
        let all = items
        return all.filter { $0.id.hasPrefix(term) } + all.filter { !$0.id.hasPrefix(term) && $0.id.contains(term) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Message \(agent.displayName)…", text: $text, axis: .vertical)
                .focused($focused)
                .textFieldStyle(.plain)
                .font(.system(size: session == nil ? 15 : 14))
                .lineLimit((session == nil ? 3 : 1)...8)
                .onSubmit(submit)
                .padding(.horizontal, 3)
            HStack(spacing: 8) {
                Button {
                    if active { dismissList() }
                    else { focused = true; browsing = true; dismissed = false; index = 0 }
                } label: {
                    Text(verbatim: "/").font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .frame(width: 19, height: 19)
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.muted.opacity(0.42)))
                        .frame(width: 26, height: 28)
                }
                .accessibilityLabel("Slash commands").help("Slash commands")
                .buttonStyle(QuietButton(selected: active))
                .disabled(busy)
                .keyboardShortcut("/", modifiers: .command)
                ModelControls(agent: agent, model: model, effort: effort, session: session, showModels: openModels,
                              willChoose: { focused = false }, didChoose: { focused = true }, update: configure)
                    .popover(isPresented: $showEffort) { effortPicker }
                modeButton
                Spacer(minLength: 0)
                SendButton(enabled: canSend || (active && !results.isEmpty), action: submit)
                    .keyboardShortcut(.return, modifiers: .command)
            }
            .lineLimit(1)
        }
        .messageBox()
        .overlay(alignment: .topLeading) {
            if active {
                commandList
            }
        }
        .background {
            if active {
                CommandKeys { key in
                    guard active else { return false }
                    switch key {
                    case 53: dismissList()
                    case 125: index = (index + 1) % max(1, results.count)
                    case 126: index = (index + max(1, results.count) - 1) % max(1, results.count)
                    case 48, 36, 76: submit()
                    default: return false
                    }
                    return true
                }
            }
        }
        .onAppear { focused = true }
        .onChange(of: focusRequest) { focused = true }
        .onChange(of: agent) { dismissed = false; browsing = false; focused = true }
        .onChange(of: text) { index = 0; dismissed = false; browsing = false }
        .onChange(of: focused) { if !focused { browsing = false } }
        .onChange(of: showModes) { if !showModes { focused = true } }
        .onChange(of: showEffort) { if !showEffort { focused = true } }
        .confirmationDialog("Allow full access?", isPresented: $confirmFull) {
            Button("Full Access", role: .destructive) { setMode(.full) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("The agent can run commands and edit files without asking.") }
        .popover(isPresented: $showCost) {
            if let costs { PriceDetails(report: costs) }
            else { Text("No usage recorded yet.").padding() }
        }
    }

    private var modeButton: some View {
        Button {
            dismissList()
            showModes = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: permission.symbol(for: agent))
                Text(permission.title(for: agent)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .font(.callout.weight(.medium))
            .foregroundStyle(plan ? Theme.accent : permission == .full ? Theme.red : Theme.muted)
            .padding(.horizontal, 6).frame(height: 25)
            .background(plan ? Theme.orange.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(QuietButton()).fixedSize()
        .disabled(busy)
        .help(busy ? "Wait for the agent to finish to change mode." : "Change mode")
        .popover(isPresented: $showModes) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Permissions").font(.callout.weight(.semibold)).foregroundStyle(Theme.muted)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                ForEach(PermissionLevel.choices(for: agent)) { mode in
                    Button {
                        showModes = false
                        if mode == .full && permission != .full { confirmFull = true }
                        else { setMode(mode) }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: mode.symbol(for: agent)).frame(width: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(mode.title(for: agent)).fontWeight(.medium)
                                Text(mode.details(for: agent)).font(.callout).foregroundStyle(Theme.muted)
                                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 4)
                            if mode == permission { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 7).contentShape(Rectangle())
                    }
                    .buttonStyle(QuietButton())
                }
            }
            .padding(6).frame(width: 320).background(Theme.paper)
        }
    }

    private var effortPicker: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(levels) { level in
                Button { chooseEffort(level) } label: {
                    HStack {
                        Text(level.label)
                        Spacer()
                        if level == effort { Image(systemName: "checkmark") }
                    }
                    .padding(7).contentShape(Rectangle())
                }.buttonStyle(QuietButton())
            }
        }
        .frame(width: 150).padding(6).background(Theme.paper)
    }

    private func chooseEffort(_ level: Effort) {
        let choice = catalog.option(for: model)?.selection(effort: level)
        configure(choice?.model ?? model, choice?.effort ?? level)
        showEffort = false
    }

    private var commandList: some View {
        let matches = results
        let height = CGFloat(min(session == nil ? 4 : 6, max(matches.count, 1))) * 32
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if matches.isEmpty {
                        if app.canOpenTerminal {
                            Button { dismissList(); app.openTerminal() } label: {
                                Label("Try this command in Terminal", systemImage: "terminal")
                                    .padding(.horizontal, 9).frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                            }
                            .buttonStyle(QuietButton())
                        } else {
                            Text("No matching commands").foregroundStyle(Theme.muted).frame(height: 32)
                        }
                    }
                    ForEach(Array(matches.enumerated()), id: \.element.id) { offset, item in
                        Button { choose(item) } label: {
                            HStack(spacing: 9) {
                                Image(systemName: item.icon).frame(width: 17).foregroundStyle(Theme.muted)
                                Text(verbatim: "/" + item.id).fontWeight(.medium)
                                Text(verbatim: item.title).foregroundStyle(Theme.muted)
                                Spacer(minLength: 0)
                                if item.native { Text(verbatim: agent.displayName).font(.caption).foregroundStyle(Theme.muted) }
                                if offset == index { Image(systemName: "return").font(.caption) }
                            }
                            .lineLimit(1).padding(.horizontal, 9).frame(height: 32).contentShape(Rectangle())
                        }
                        .buttonStyle(QuietButton(selected: offset == index))
                        .id(offset)
                    }
                }
            }
            .frame(height: height)
            .onChange(of: index) { proxy.scrollTo(index) }
        }
        .padding(5)
        .frame(maxWidth: 455)
        .background(Theme.paper, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line))
        .shadow(color: .black.opacity(0.11), radius: 12, y: 4)
        .offset(y: -height - 17)
    }

    private func dismissList() {
        browsing = false
        dismissed = true
    }

    private func submit() {
        guard !busy else { return }
        if active, results.indices.contains(index) { choose(results[index]); return }
        if let command, let item = items.first(where: { $0.id == command.name && !$0.native }) {
            choose(item)
            return
        }
        guard !browsing, text != "/", canSend else { return }
        // exec treats TUI commands as prompts. Do not spend tokens on /compact,
        // /plan, etc. Offer the real CLI and keep the user's draft instead.
        if agent == .codex, let command, !command.name.isEmpty {
            app.errorMessage = String(localized: "Use Terminal for this Codex command. Your draft is still here.")
            return
        }
        send()
    }

    private func choose(_ item: Item) {
        let typed = command
        if item.native {
            text = "/" + item.id + " " + (typed?.arguments ?? text)
            dismissList()
            focused = true
            return
        }
        dismissList()
        if typed != nil { text = typed?.arguments ?? "" }
        focused = true
        if let mode = ComposerCommand("/" + item.id)?.permission(for: agent, current: permission) {
            setMode(mode)
            return
        }
        switch item.id {
        case "permissions": showModes = true
        case "model": openModels += 1
        case "effort":
            if let argument = typed?.arguments, let level = Effort(rawValue: argument), levels.contains(level) {
                text = ""
                chooseEffort(level)
            } else { showEffort = true }
        case "memory":
            let scope = app.selectedProject.map(MemoryEntry.Scope.project) ?? .global
            app.memoryEditor = MemoryEntry(scope: scope)
        case "terminal": app.openTerminal()
        case "diff": review()
        case "new": app.newSession()
        case "handoff": if let session { app.startHandoff(session) }
        case "rename":
            app.renameText = session?.title ?? ""
            app.renameTarget = session
        case "cost":
            if let session {
                Task {
                    costs = await app.usageReport(for: session)
                    showCost = true
                }
            }
        default: break
        }
    }
}

private extension PermissionLevel {
    func symbol(for agent: AgentKind) -> String {
        switch self {
        case .readOnly: agent == .codex ? "lock" : "list.clipboard"
        case .manual: "hand.raised"
        case .edit: "pencil"
        case .full: "lock.open"
        }
    }

    func details(for agent: AgentKind) -> LocalizedStringKey {
        switch self {
        case .readOnly: agent == .codex ? "Inspect the workspace without editing." : "Explore and plan before making changes."
        case .manual: "Exit Plan Mode. Actions that need approval may be skipped in chat."
        case .edit: agent == .codex ? "Allow changes in the workspace." : "Let the agent edit files automatically."
        case .full: "Run commands without permission prompts."
        }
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
