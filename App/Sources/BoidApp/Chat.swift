#if os(macOS)
import SwiftUI

struct PromptBubble: View {
    let text: String

    var body: some View {
        HStack {
            Spacer(minLength: 32)
            Text(verbatim: text)
                .font(.system(size: 14))
                .lineSpacing(3)
                .textSelection(.enabled)
                .padding(.horizontal, 14).padding(.vertical, 11)
                .background(Theme.orange.opacity(0.105),
                            in: UnevenRoundedRectangle(topLeadingRadius: 15, bottomLeadingRadius: 15,
                                                       bottomTrailingRadius: 15, topTrailingRadius: 5))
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
    func messageBox() -> some View {
        self.padding(.horizontal, 12)
            .padding(.top, 14).padding(.bottom, 10)
            .background(Theme.paper, in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).stroke(Theme.ink.opacity(0.15)))
            .shadow(color: .black.opacity(0.045), radius: 5, y: 2)
    }
}
#endif
