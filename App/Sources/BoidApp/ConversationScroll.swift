import SwiftUI

/// Both chat surfaces follow incoming replies only while the reader is at the end.
struct ConversationScroll<Item, Row: View, Activity: View>: View {
    let scope: String
    let history: ConversationHistory<Item>
    let spacing: CGFloat
    let busy: Bool
    var onBottomChange: (Bool) -> Void = { _ in }
    @ViewBuilder var row: (Item) -> Row
    @ViewBuilder var activity: () -> Activity

    @State private var nearBottom = true
    @State private var overflows = false
    @State private var reading = 0

    var body: some View {
        GeometryReader { bounds in
            let viewportHeight = bounds.size.height
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: spacing) {
                        ForEach(history.rows) { entry in
                            row(entry.item)
                                .background {
                                    GeometryReader { geometry in
                                        let frame = geometry.frame(in: .scrollView)
                                        Color.clear.preference(key: ReadingTurn.self, value:
                                            frame.minY <= 30 && frame.maxY + spacing > 30 ? entry.turn : nil)
                                    }
                                }
                        }
                        if busy { activity() }
                    }
                    .padding(.horizontal, 26).padding(.top, 26).padding(.bottom, 18)
                    .frame(maxWidth: ChatLayout.width, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: ScrollEdges.self) { geometry in
                        ScrollEdges(content: geometry.frame(in: .scrollView), height: viewportHeight)
                    } action: { edges in
                        overflows = edges.overflows
                        nearBottom = edges.nearBottom
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .onPreferenceChange(ReadingTurn.self) { if let index = $0 { reading = index } }
                .onChange(of: nearBottom) { onBottomChange(nearBottom) }
                .onChange(of: history.rows.last?.id, initial: true) { previous, current in
                    if current != nil && (previous == nil || nearBottom) {
                        proxy.scrollTo("end", anchor: .bottom)
                    }
                }
                // A refresh can contain both a new prompt and its first reply.
                .onChange(of: history.turns.last?.id) {
                    if !nearBottom && history.turns.last?.fromUser == true {
                        proxy.scrollTo("end", anchor: .bottom)
                    }
                }
                .onChange(of: busy) {
                    if nearBottom { proxy.scrollTo("end", anchor: .bottom) }
                }
                .overlay(alignment: .bottom) {
                    if !nearBottom {
                        Button { proxy.scrollTo("end", anchor: .bottom) } label: {
                            Label("Jump to Latest", systemImage: "arrow.down")
                                .labelStyle(.iconOnly).frame(width: 32, height: 32)
                                .background(Theme.paper, in: Circle())
                                .overlay(Circle().stroke(Theme.line))
                        }
                        .buttonStyle(.plain).shadow(color: .black.opacity(0.08), radius: 4, y: 1)
                        .help("Jump to Latest").padding(.bottom, 10)
                    }
                }
                .overlay(alignment: .leading) {
                    if overflows && history.turns.count > 1 {
                        TurnNavigator(scope: scope, turns: history.turns,
                                      active: nearBottom ? history.turns.count - 1 : reading) { id in
                            proxy.scrollTo(id, anchor: .top)
                        }
                    }
                }
            }
        }
    }
}

private struct ReadingTurn: PreferenceKey {
    static let defaultValue: Int? = nil

    static func reduce(value: inout Int?, nextValue: () -> Int?) {
        value = nextValue() ?? value
    }
}

private struct ScrollEdges: Equatable {
    let overflows: Bool
    let nearBottom: Bool

    init(content: CGRect, height: CGFloat) {
        overflows = content.height > height + 1
        nearBottom = content.maxY <= height + 36
    }
}
