#if os(macOS)
import BoidCore
import SwiftUI

/// The message box used everywhere: text on top, chips and the send (or stop)
/// button below. ↩ sends, ⌥↩ adds a line, ⌘↩ presses the send button.
struct Composer<Chips: View>: View {
    @Binding var text: String
    var placeholder: LocalizedStringKey
    /// The project page's larger box.
    var big = false
    var running = false
    /// The send button works with nothing typed (the project page opens a blank session).
    var sendsEmpty = false
    var sendHelp: LocalizedStringKey = "Send"
    /// Bumped to put the cursor in the box.
    var focusTick = 0
    var autofocus = false
    let send: () -> Void
    var stop: (() -> Void)?
    var chips: () -> Chips
    @FocusState private var focused: Bool

    init(text: Binding<String>, placeholder: LocalizedStringKey, big: Bool = false, running: Bool = false,
         sendsEmpty: Bool = false, sendHelp: LocalizedStringKey = "Send", focusTick: Int = 0, autofocus: Bool = false,
         send: @escaping () -> Void, stop: (() -> Void)? = nil, @ViewBuilder chips: @escaping () -> Chips) {
        _text = text
        self.placeholder = placeholder
        self.big = big
        self.running = running
        self.sendsEmpty = sendsEmpty
        self.sendHelp = sendHelp
        self.focusTick = focusTick
        self.autofocus = autofocus
        self.send = send
        self.stop = stop
        self.chips = chips
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField(placeholder, text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: big ? 13.5 : 13))
                .lineSpacing(2)
                .lineLimit(big ? 3...12 : 1...10)
                .focused($focused)
                .onSubmit {
                    if !text.isBlank, !running { send() }
                }
                .padding(.horizontal, 4)
                .padding(.top, 2)
                .padding(.bottom, 12)
            HStack(spacing: 4) {
                chips()
                Spacer(minLength: 6)
                if running, let stop {
                    StopButton(action: stop)
                } else {
                    SendButton(enabled: !running && (sendsEmpty || !text.isBlank),
                               filled: !text.isBlank && !running,
                               help: sendHelp,
                               action: send)
                        .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.top, 11)
        .padding(.bottom, 9)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.card))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(focused && big ? Theme.accent : Theme.strongLine, lineWidth: 1)
        )
        .onChange(of: focusTick) { focused = true }
        .onAppear {
            if autofocus { focused = true }
        }
    }
}
#endif
