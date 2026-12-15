#if os(macOS)
import AppKit
import BoidCore
import SwiftTerm
import SwiftUI

/// An interactive TTY in its own Boid window. Its lifetime is independent of
/// the selected sidebar item. Only the CLI handles keystrokes and slash menus.
@MainActor
final class NativeTerminal: NSWindowController, NSWindowDelegate, LocalProcessTerminalViewDelegate {
    private let terminal = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 960, height: 610))
    private var closed: (() -> Void)?
    private var finished = false

    init(command: CommandSpec, title: String, closed: @escaping () -> Void) {
        let window = NSWindow(contentRect: terminal.frame, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        self.closed = closed
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.title = title
        window.subtitle = command.workdir
        window.contentMinSize = NSSize(width: 520, height: 320)
        window.center()
        window.tabbingMode = .disallowed
        terminal.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        terminal.processDelegate = self
        window.appearance = NSAppearance(named: .darkAqua)
        terminal.nativeBackgroundColor = NSColor(srgbRed: 0.095, green: 0.095, blue: 0.105, alpha: 1)
        terminal.nativeForegroundColor = NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1)
        window.backgroundColor = terminal.nativeBackgroundColor
        let container = NSView(frame: terminal.frame)
        terminal.frame = container.bounds.insetBy(dx: 12, dy: 9)
        terminal.autoresizingMask = [.width, .height]
        container.addSubview(terminal)
        window.contentView = container
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(terminal)
        var env = ShellEnvironment.current
        env.merge(command.environment) { _, new in new }
        terminal.startProcess(executable: command.executable, args: command.arguments,
                              environment: env.map { "\($0.key)=\($0.value)" }, currentDirectory: command.workdir)
    }

    required init?(coder: NSCoder) { nil }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard !finished, terminal.process.running else { return true }
        let alert = NSAlert()
        alert.messageText = String(localized: "Close the running terminal?")
        alert.informativeText = String(localized: "Closing this window stops the interactive CLI.")
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Close Terminal"))
        return alert.runModal() == .alertSecondButtonReturn
    }

    func windowWillClose(_ notification: Notification) {
        if terminal.process.running { terminal.terminate() }
        releaseSession()
    }

    private func releaseSession() {
        finished = true
        closed?()
        closed = nil
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        if exitCode == 0 {
            finished = true
            close()
        } else {
            window?.subtitle = String(localized: "CLI exited")
            releaseSession()
        }
    }

    func processFailedToStart(source: TerminalView, error: LocalProcessError) {
        window?.subtitle = String(localized: "Could not start CLI")
        releaseSession()
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
}

struct TerminalKey: Hashable {
    let selection: Selection
    let agent: AgentKind
}

extension AppModel {
    var terminalKey: TerminalKey? {
        guard let selection, let agent = selectedSession?.agent ?? selectedDraft?.options.agent else { return nil }
        return TerminalKey(selection: selection, agent: agent)
    }

    var canOpenTerminal: Bool {
        guard !isDemo else { return false }
        if let session = selectedSession {
            return session.externalID?.isEmpty == false && session.status != .running && !sending.contains(session.id)
        }
        return selectedDraft.map { !$0.sending && $0.options.isolation == .folder && $0.options.startedBy == Address.you } ?? false
    }

    var terminalHelp: LocalizedStringKey {
        if isDemo { return "Native terminals are available in the local app." }
        if selectedSession?.agent == .antigravity { return "Resume in Antigravity. Exit the terminal to send in chat again." }
        if selectedSession != nil { return "Continue in Terminal with a copy of this conversation." }
        return "Start the CLI in this folder. Draft text stays in chat."
    }

    func openTerminal() {
        guard let selection = terminalKey, canOpenTerminal else { return }
        if let existing = terminals[selection] { existing.window?.makeKeyAndOrderFront(nil); return }
        let spec: CommandSpec
        let title: String
        if let session = selectedSession, let id = session.externalID {
            let directory = accounts.first { $0.id == session.accountID && $0.agent == session.agent }?.configDir
            spec = session.agent.terminalCommand(workdir: session.workdir, model: session.model, effort: session.effort,
                                                 permission: session.permission, externalID: id, configDir: directory)
            title = session.agent.displayName + " · " + (session.agent == .antigravity
                ? String(localized: "Resumed session") : String(localized: "Conversation copy"))
        } else if let draft = selectedDraft {
            let options = draft.options
            spec = options.agent.terminalCommand(workdir: draft.source?.workdir ?? draft.project.path, model: options.model,
                                                 effort: options.effort, permission: options.permission,
                                                 externalID: nil, configDir: nil)
            title = options.agent.displayName + " · " + draft.project.name
        } else { return }
        terminals[selection] = NativeTerminal(command: spec, title: title) { [weak self] in
            self?.terminals.removeValue(forKey: selection)
        }
    }

    func inTerminal(_ session: Session) -> Bool {
        session.agent == .antigravity && terminals[TerminalKey(selection: .session(session.id), agent: session.agent)] != nil
    }
}
#endif
