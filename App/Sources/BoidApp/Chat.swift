#if os(macOS)
import BoidCore
import SwiftUI

enum ChatLayout {
    static let width: CGFloat = 744
    static let sizeKey = "boid.chatTextSize"
    static let defaultSize = 14
    static let sizes = 12...18
}

extension EnvironmentValues {
    @Entry var chatTextSize: CGFloat = CGFloat(ChatLayout.defaultSize)
}

private struct ChatFont: ViewModifier {
    @Environment(\.chatTextSize) private var size

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: .regular))
    }
}

struct PromptBubble: View {
    let text: String

    var body: some View {
        HStack {
            Spacer(minLength: 32)
            Text(verbatim: text)
                .chatFont()
                .lineSpacing(5)
                .textSelection(.enabled)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(Theme.bubble, in: RoundedRectangle(cornerRadius: 15))
        }
    }
}

extension MessageDelivery {
    var title: LocalizedStringKey { self == .queue ? "Queue" : "Steer" }
    var icon: String { self == .queue ? "text.badge.plus" : "arrow.turn.up.right" }
    var hint: LocalizedStringKey {
        self == .queue ? "Send after this turn finishes" : "Send to the running agent now"
    }
}

struct DeliveryLabel: View {
    let mode: MessageDelivery

    var body: some View {
        Label(mode.title, systemImage: mode.icon)
            .font(.caption).foregroundStyle(Theme.muted)
    }
}

/// Return belongs to the focused text field. Only the other button registers a shortcut.
struct RunningShortcuts {
    static let key = "boid.runningReturnAction"
    static let initial = MessageDelivery.queue
    let enter: MessageDelivery
    let commandEnter: MessageDelivery?

    init?(preference: MessageDelivery, running: Bool, command: Bool) {
        guard running else { return nil }
        enter = command ? .queue : preference
        commandEnter = command ? nil : (preference == .queue ? .steer : .queue)
    }
}

struct RunningActions: View {
    let enabled: Bool
    let shortcuts: RunningShortcuts
    let perform: (MessageDelivery) -> Void

    var body: some View {
        HStack(spacing: 4) {
            action(.steer)
            action(.queue)
        }
        .fixedSize()
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.55)
    }

    private func action(_ mode: MessageDelivery) -> some View {
        let primary = mode == shortcuts.enter
        let alternate = mode == shortcuts.commandEnter
        let available = primary || alternate
        return Button { perform(mode) } label: {
            HStack(spacing: 6) {
                Label(mode.title, systemImage: mode.icon)
                    .font(.callout.weight(.medium))
                if available {
                    Text(verbatim: primary ? "↩" : "⌘↩")
                        .font(.caption).opacity(0.75).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 8).frame(height: 28)
        }
        .buttonStyle(QuietButton(selected: primary))
        .keyboardShortcut(alternate ? KeyboardShortcut(.return, modifiers: .command) : nil)
        .disabled(!available)
        .help(available ? mode.hint : "Press Return to queue a command. Steer accepts messages only.")
    }
}

struct SendButton: View {
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Send", systemImage: "arrow.up")
                .labelStyle(.iconOnly).font(.system(size: 15, weight: .semibold))
                .foregroundStyle(enabled ? Theme.canvas : Theme.muted)
                .frame(width: 29, height: 29)
                .background(enabled ? Theme.ink : Theme.ink.opacity(0.08), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help("Send")
    }
}

extension View {
    func chatFont() -> some View { modifier(ChatFont()) }

    func messageBox() -> some View {
        self.padding(.horizontal, 12)
            .padding(.top, 14).padding(.bottom, 10)
            .background(Theme.paper, in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).stroke(Theme.ink.opacity(0.15)))
            .shadow(color: .black.opacity(0.045), radius: 5, y: 2)
    }
}
#endif
