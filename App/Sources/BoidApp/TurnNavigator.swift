import SwiftUI

/// A narrow strip inside the chat's left margin. Longer histories scroll
/// independently so even the oldest turn keeps its own pointer target.
struct TurnNavigator: View {
    let turns: [ConversationTurn]
    let active: Int
    let jump: (String) -> Void
    @AppStorage private var bookmarks: TurnBookmarks
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered: Int?
    @State private var dismiss: Task<Void, Never>?

    init(scope: String, turns: [ConversationTurn], active: Int, jump: @escaping (String) -> Void) {
        self.turns = turns
        self.active = active
        self.jump = jump
        _bookmarks = AppStorage(wrappedValue: TurnBookmarks(), "boid.turnBookmarks.\(scope)")
    }

    var body: some View {
        GeometryReader { bounds in
            let size = bounds.size
            let height = min(CGFloat(turns.count) * 11, max(0, size.height - 32))
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(turns.indices, id: \.self) { index in
                            marker(index)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: hovered == nil ? 26 : 46, height: height)
                .onChange(of: active, initial: true) {
                    guard hovered == nil else { return }
                    proxy.scrollTo(active, anchor: .center)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .overlayPreferenceValue(HoveredMarker.self) { anchor in
                if let anchor, let hovered, turns.indices.contains(hovered) {
                    let turn = turns[hovered]
                    let width = max(0, min(320, size.width - 60))
                    let center = min(max(bounds[anchor].midY, 74), max(74, size.height - 74))
                    preview(turn)
                        .frame(width: width)
                        .fixedSize(horizontal: false, vertical: true)
                        .position(x: 46 + width / 2, y: center)
                        .frame(width: size.width, height: size.height, alignment: .topLeading)
                }
            }
        }
        .onDisappear { dismiss?.cancel() }
    }

    private func marker(_ index: Int) -> some View {
        let turn = turns[index]
        let saved = bookmarks.contains(turn.id)
        let distance = hovered.map { abs($0 - index) } ?? 4
        let width: CGFloat = switch distance {
        case 0: 26
        case 1: 20
        case 2: 14
        case 3: 9
        default: saved ? 12 : active == index ? 10 : 6
        }
        let highlighted = hovered == index || (hovered == nil && active == index)
        let bookmarkLabel: LocalizedStringKey = saved ? "Remove Bookmark" : "Bookmark Turn"
        return Button { navigate(to: turn) } label: {
            Capsule()
                .fill(saved ? Theme.accent : Theme.ink.opacity(highlighted ? 1 : 0.23))
                .frame(width: width, height: highlighted || saved ? 2 : 1.5)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: width)
                .padding(.leading, 10)
                .frame(maxWidth: .infinity, minHeight: 11, maxHeight: 11, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: String(turn.prompt.prefix(120))))
        .accessibilityAddTraits(active == index ? .isSelected : [])
        .accessibilityAction(named: Text(bookmarkLabel)) { bookmarks.toggle(turn.id) }
        .onHover { inside in
            if inside {
                dismiss?.cancel()
                hovered = index
            } else if hovered == index {
                hideAfterExit()
            }
        }
        .anchorPreference(key: HoveredMarker.self, value: .bounds) { hovered == index ? $0 : nil }
    }

    private func preview(_ turn: ConversationTurn) -> some View {
        let saved = bookmarks.contains(turn.id)
        let answer = ConversationTurn.excerpt(turn.reply)
        let bookmarkLabel: LocalizedStringKey = saved ? "Remove Bookmark" : "Bookmark Turn"
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(verbatim: ConversationTurn.excerpt(turn.prompt))
                    .font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                Button { bookmarks.toggle(turn.id) } label: {
                    Label(bookmarkLabel, systemImage: saved ? "bookmark.fill" : "bookmark")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(saved ? Theme.accent : Theme.muted)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(bookmarkLabel)
            }
            if !answer.isEmpty {
                Text(verbatim: answer)
                    .font(.system(size: 12.5)).lineSpacing(4).lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(Theme.ink)
        .padding(.leading, 12).padding(.trailing, 9).padding(.vertical, 9)
        .background(Theme.paper, in: RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Theme.ink.opacity(0.14)))
        .shadow(color: .black.opacity(0.10), radius: 10, y: 5)
        .contentShape(Rectangle())
        .onTapGesture { navigate(to: turn) }
        .onHover { inside in
            if inside { dismiss?.cancel() } else { hideAfterExit() }
        }
    }

    private func navigate(to turn: ConversationTurn) {
        dismiss?.cancel()
        hovered = nil
        jump(turn.id)
    }

    // Leave enough time to cross from the tick to its preview.
    private func hideAfterExit() {
        dismiss?.cancel()
        dismiss = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            if !Task.isCancelled { hovered = nil }
        }
    }
}

private struct HoveredMarker: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}
