#if os(macOS)
import AppKit
import BoidCore
import SwiftUI

enum SessionFilter: CaseIterable {
    case all, attention, active, finished

    var label: LocalizedStringKey {
        switch self {
        case .all: return "All"
        case .attention: return "Attention"
        case .active: return "Active"
        case .finished: return "Finished"
        }
    }

    func matches(_ session: Session) -> Bool {
        switch self {
        case .all: return true
        case .attention: return session.status == .failed || session.status == .waitingHuman
        case .active: return session.status == .running || session.status == .pending
        case .finished: return session.status == .done || session.status == .cancelled
        }
    }
}

struct SessionBoard: View {
    @Environment(AppModel.self) private var model
    let project: Project?
    @Binding var query: String
    @Binding var filter: SessionFilter
    @State private var compact = false

    private var sessions: [Session] {
        let source: [Session]
        if let project { source = model.sessions(in: project.id) }
        else if let id = model.botFilterID { source = model.sessions.filter { $0.botID == id } }
        else { source = model.sessions }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return source }
        return source.filter { session in
            [session.title, session.agent.displayName, session.model, session.branch,
             model.project(session.projectID)?.name, model.bot(session.botID)?.name]
                .compactMap { $0 }.contains { $0.localizedStandardContains(term) }
        }
    }

    var body: some View {
        let results = sessions
        let visible = results.filter(filter.matches).sorted { a, b in
            if a.status.boardRank != b.status.boardRank { return a.status.boardRank < b.status.boardRank }
            return a.updatedAt > b.updatedAt
        }
        VStack(spacing: 0) {
            heading
            tabs(results)
            Hairline()
            if visible.isEmpty {
                empty
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visible) { session in
                            BoardRow(session: session, showProject: project == nil, compact: compact)
                            Hairline().padding(.horizontal, 10)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                }
                .id(filter)
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 550 } action: { compact = $0 }
        .frame(maxWidth: 1000, maxHeight: .infinity, alignment: .top)
        .frame(maxWidth: .infinity)
    }

    private var heading: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                if let bot = model.bot(model.botFilterID) {
                    Text(verbatim: bot.name).font(.system(size: 28, weight: .semibold)).tracking(-0.9)
                    HStack {
                        Text(verbatim: bot.agent.displayName)
                        Text(verbatim: "·")
                        Text(bot.proactivity.label)
                    }
                    .foregroundStyle(Theme.muted)
                } else if let project {
                    Text(verbatim: project.name).font(.system(size: 28, weight: .semibold)).tracking(-0.9)
                    Button { NSWorkspace.shared.open(URL(fileURLWithPath: project.path)) } label: {
                        HStack(spacing: 4) {
                            Text(verbatim: (project.path as NSString).abbreviatingWithTildeInPath)
                                .font(.system(size: 11, design: .monospaced)).truncationMode(.middle)
                            Image(systemName: "arrow.up.right").font(.caption)
                        }
                        .foregroundStyle(Theme.muted)
                    }
                    .buttonStyle(.plain)
                    .help("Show in Finder")
                } else {
                    Text(Date.now, format: .dateTime.weekday(.wide).month(.wide).day())
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.muted)
                    Group {
                        if query.isEmpty { Text("All Sessions") } else { Text("Search Results") }
                    }
                    .font(.system(size: 32, weight: .semibold)).tracking(-1.1)
                }
            }
            .lineLimit(1)
            .layoutPriority(1)
            .frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)
            FlightIllustration().frame(maxWidth: 350)
        }
        .frame(height: 138)
        .padding(.leading, 28).padding(.trailing, 10)
    }

    private func tabs(_ sessions: [Session]) -> some View {
        ViewThatFits(in: .horizontal) {
            tabStrip(sessions, showCounts: true)
            tabStrip(sessions, showCounts: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 26)
    }

    private func tabStrip(_ sessions: [Session], showCounts: Bool) -> some View {
        HStack(spacing: showCounts ? 22 : 16) {
            ForEach(SessionFilter.allCases, id: \.self) { tab in
                let selected = filter == tab
                let count = sessions.filter(tab.matches).count
                Button { filter = tab } label: {
                    HStack(spacing: 6) {
                        Text(tab.label)
                            .font(.system(size: 13, weight: selected ? .semibold : .medium))
                        if showCounts {
                            Text(verbatim: "\(count)")
                                .font(.system(size: 11, weight: .medium)).monospacedDigit()
                                .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                                .foregroundStyle(selected ? Theme.accent : Theme.muted)
                                .background(selected ? Theme.orange.opacity(0.13) : Theme.ink.opacity(0.055),
                                            in: RoundedRectangle(cornerRadius: 5))
                        }
                    }
                    .foregroundStyle(selected ? Theme.ink : Theme.muted)
                    .frame(height: 40)
                    .contentShape(Rectangle())
                    .overlay(alignment: .bottom) {
                        if selected { Capsule().fill(Theme.orange).frame(height: 2.5) }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .fixedSize()
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: query.isEmpty ? "square.stack.3d.up" : "magnifyingglass")
                .font(.title).foregroundStyle(Theme.muted)
            if !query.isEmpty || filter != .all {
                Text("No matching sessions").font(.headline)
                Button("Show All") { filter = .all; query = "" }
            } else {
                Text("No Sessions Yet").font(.headline)
                if model.botFilterID != nil {
                    Text("Ask this bot to start a task, or choose it under Report To.").foregroundStyle(Theme.muted)
                } else {
                    Text("Start a session with the New Session button above.").foregroundStyle(Theme.muted)
                }
            }
        }
        .multilineTextAlignment(.center).padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct BoardRow: View {
    @Environment(AppModel.self) private var model
    let session: Session
    let showProject: Bool
    let compact: Bool

    var body: some View {
        Button { model.select(.session(session.id)) } label: {
            HStack(spacing: 13) {
                AgentBadge(agent: session.agent, size: 36)
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: session.title)
                        .font(.system(size: 14, weight: .semibold))
                    HStack(spacing: 6) {
                        Text(verbatim: session.agent.displayName).layoutPriority(1)
                        if showProject, let project = model.project(session.projectID) {
                            Text(verbatim: "·")
                            Text(verbatim: project.name)
                        } else if let name = session.model {
                            Text(verbatim: "·")
                            Text(verbatim: name)
                        }
                        if let bot = model.bot(session.botID) {
                            Image(systemName: "bubble.left")
                            Text(verbatim: bot.name)
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                StatusLabel(status: session.status)
                    .frame(width: 95, alignment: .leading)
                if !compact {
                    Group {
                        if Calendar.current.isDateInToday(session.updatedAt) {
                            Text(session.updatedAt, style: .time)
                        } else {
                            Text(session.updatedAt, format: .dateTime.month(.abbreviated).day())
                        }
                    }
                    .font(.system(size: 12)).monospacedDigit()
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .frame(width: 74, alignment: .trailing)
                    .help(Text(session.updatedAt, format: .dateTime))
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 68)
        }
        .buttonStyle(QuietButton())
        .padding(.vertical, 3)
        .contextMenu { SessionActions(session: session) }
        .help(Text(verbatim: session.summary.isEmpty ? session.title : session.summary))
    }
}
#endif
