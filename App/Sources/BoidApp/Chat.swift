#if os(macOS)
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

/// The same two actions are available in sessions and the main bot chat.
/// Keep Return non-disruptive. Command-Return is an explicit change of course.
struct RunningActions: View {
    let enabled: Bool
    let queue: () -> Void
    let steer: () -> Void
    var allowSteer = true

    var body: some View {
        ViewThatFits(in: .horizontal) {
            actions.fixedSize()
            actions.labelStyle(.iconOnly).fixedSize()
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.5)
    }

    private var actions: some View {
        HStack(spacing: 6) {
            Button(action: steer) {
                Label("Steer", systemImage: "arrow.turn.up.right").font(.callout.weight(.medium))
                    .padding(.horizontal, 7).frame(height: 28)
            }
            .keyboardShortcut(.return, modifiers: .command)
            .buttonStyle(QuietButton())
            .disabled(!allowSteer)
            .help(allowSteer ? "Send to the running agent now (⌘↩)" : "Press Return to queue a command. Steer accepts messages only.")
            Button(action: queue) {
                Label("Queue", systemImage: "text.badge.plus").font(.callout.weight(.medium))
                    .padding(.horizontal, 8).frame(height: 28)
            }
            .buttonStyle(QuietButton(selected: true))
            .help("Send after this turn finishes (↩)")
        }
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
