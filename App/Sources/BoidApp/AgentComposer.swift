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
    var steer: (() -> Void)?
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
    private var catalog: ModelCatalog {
        app.models.catalog(app.modelSource(for: agent, session: session))
    }
    private var levels: [Effort] { catalog.efforts(for: model) }
    private var plan: Bool { permission == .readOnly && agent != .codex }

    private var localCommands: [SlashAction] {
        // Model and permission changes take effect before a turn starts.
        // Never clear a running draft for an action the store would ignore.
        if steer != nil {
            return [
                SlashAction(id: "cost", title: String(localized: "API cost breakdown"), icon: "dollarsign.circle"),
                SlashAction(id: "diff", title: String(localized: "Review Changes"), icon: "plus.forwardslash.minus"),
                SlashAction(id: "memory", title: String(localized: "Memory"), icon: "book.closed")
            ]
        }
        var result: [SlashAction] = []
        if agent != .codex {
            result.append(SlashAction(id: "plan", title: plan && agent == .claudeCode
                               ? String(localized: "Exit Plan Mode") : String(localized: "Plan Mode"), icon: "list.clipboard"))
        } else {
            result.append(SlashAction(id: "readonly", title: String(localized: "Read Only"), icon: "lock"))
        }
        if agent == .claudeCode {
            result.append(SlashAction(id: "manual", title: String(localized: "Manual permissions"), icon: "hand.raised"))
        }
        result.append(SlashAction(id: "edit", title: String(localized: "Allow edits"), icon: "pencil"))
        result.append(SlashAction(id: "permissions", title: String(localized: "Change mode"), icon: "slider.horizontal.3"))
        result.append(SlashAction(id: "model", title: String(localized: "Select model"), icon: "cpu"))
        if !levels.isEmpty {
            result.append(SlashAction(id: "effort", title: String(localized: "Thinking Effort"), icon: "chart.bar.fill"))
        }
        if app.canOpenTerminal {
            result.append(SlashAction(id: "terminal", title: String(localized: "Open native CLI"), icon: "terminal"))
        }
        if session != nil {
            result.append(SlashAction(id: "cost", title: String(localized: "API cost breakdown"), icon: "dollarsign.circle"))
            result.append(SlashAction(id: "diff", title: String(localized: "Review Changes"), icon: "plus.forwardslash.minus"))
            result.append(SlashAction(id: "rename", title: String(localized: "Rename Session"), icon: "pencil.line"))
            result.append(SlashAction(id: "handoff", title: String(localized: "Hand Off"), icon: "arrowshape.turn.up.right"))
            result.append(SlashAction(id: "new", title: String(localized: "New Session"), icon: "square.and.pencil"))
        }
        result.append(SlashAction(id: "memory", title: String(localized: "Memory"), icon: "book.closed"))
        return result
    }

    var body: some View {
        SlashComposer(agent: agent, session: session, text: $text, focused: $focused,
                      placeholder: "Message \(agent.displayName)…", lines: session == nil ? 3 : 1,
                      canSend: canSend, blocked: busy && steer == nil, steer: steer, send: send,
                      local: localCommands, perform: perform) {
            ModelControls(agent: agent, model: model, effort: effort, session: session, showModels: openModels,
                          willChoose: { focused = false }, didChoose: { focused = true }, update: configure)
                .popover(isPresented: $showEffort) { effortPicker }
            modeButton
        }
        .onAppear { focused = true }
        .onChange(of: focusRequest) { focused = true }
        .onChange(of: agent) { focused = true }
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
            focused = false
            showModes = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: permission.symbol(for: agent))
                Text(permission.title(for: agent)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .font(.callout)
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

    private func perform(_ item: SlashAction, typed: ComposerCommand?) {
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

#endif
