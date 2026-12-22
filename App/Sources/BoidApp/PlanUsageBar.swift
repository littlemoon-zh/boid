#if os(macOS)
import BoidCore
import SwiftUI

struct PlanUsageBar: View {
    @Environment(AppModel.self) private var model
    @State private var snapshots: [ModelSource: PlanUsage] = [:]
    @State private var loading: Set<AgentKind> = []
    @State private var refreshID = 0

    private var agents: [AgentKind] {
        AgentKind.allCases.filter { model.installedAgents?.contains($0) == true }
    }

    private var sources: [ModelSource] {
        let current = model.selectedSession ?? model.selectedBot?.sessionID.flatMap { model.botSessionByID[$0] }
        return agents.map { model.modelSource(for: $0, session: current) }
    }

    var body: some View {
        let profiles = sources
        TimelineView(.everyMinute) { timeline in
            HStack(spacing: 6) {
                Text("Remaining").padding(.leading, 9)
                if agents.isEmpty {
                    Spacer()
                    Text(model.installedAgents == nil ? "Checking agents…" : "No agents found")
                    Spacer()
                }
                ForEach(profiles, id: \.agent) { source in
                    let profile = model.accounts.first { $0.agent == source.agent && $0.configDir == source.configDir }
                    Hairline(vertical: true).frame(height: 14)
                    PlanMeter(agent: source.agent, profile: profile?.name, usage: snapshots[source], now: timeline.date,
                              loading: loading.contains(source.agent), demo: model.isDemo)
                }
                Button { refreshID += 1 } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(QuietButton())
                .disabled(!loading.isEmpty || agents.isEmpty || model.isDemo)
                .help("Refresh Plan Usage")
                .accessibilityLabel("Refresh Plan Usage")
            }
            .lineLimit(1)
            .font(.system(size: 11.5)).monospacedDigit()
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 9)
            .frame(height: 35)
            .background(Theme.sidebar)
        }
        .task(id: RefreshKey(profiles: profiles, revision: refreshID)) {
            let installed = profiles.filter { !$0.blocked }
            guard !installed.isEmpty else { loading = []; snapshots = [:]; return }
            if model.isDemo {
                let examples = Self.examples()
                snapshots = [:]
                for source in installed { snapshots[source] = examples[source.agent] }
                return
            }
            snapshots = snapshots.filter { installed.contains($0.key) }
            while !Task.isCancelled {
                loading = Set(installed.map(\.agent))
                await withTaskGroup(of: (ModelSource, PlanUsage?).self) { group in
                    for source in installed {
                        group.addTask { (source, await CLIReader.plan(source.agent, configDir: source.configDir)) }
                    }
                    for await (source, result) in group {
                        guard !Task.isCancelled else { return }
                        snapshots[source] = result
                        loading.remove(source.agent)
                    }
                }
                let nextReset = snapshots.values.flatMap(\.windows).compactMap(\.reset).min()
                let interval = min(300, max(30, (nextReset?.timeIntervalSinceNow ?? 300) + 2))
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    private struct RefreshKey: Equatable {
        let profiles: [ModelSource]
        let revision: Int
    }

    // Demo mode must not contact any of the user's real accounts.
    private static func examples() -> [AgentKind: PlanUsage] {
        func pair(_ short: Double, _ week: Double, _ hours: Double, _ days: Double,
                  group: String? = nil) -> [PlanUsage.Window] {
            [.init(minutes: 300, group: group, used: short, reset: Date().addingTimeInterval(hours * 3600)),
             .init(minutes: 10080, group: group, used: week, reset: Date().addingTimeInterval(days * 86400))]
        }
        return [
            .claudeCode: PlanUsage(plan: "Max", windows: pair(32, 19, 2.5, 4.2)),
            .codex: PlanUsage(plan: "Pro", windows: pair(14, 42, 3.4, 2.5)),
            .antigravity: PlanUsage(plan: nil, windows: pair(8, 24, 4.1, 6.1, group: "Gemini Models")
                + pair(0, 7, 4.2, 6.2, group: "Claude and GPT models"))
        ]
    }
}

private struct PlanMeter: View {
    let agent: AgentKind
    let profile: String?
    let usage: PlanUsage?
    let now: Date
    let loading: Bool
    let demo: Bool
    @State private var showing = false

    var body: some View {
        let summary = usage?.summary(at: now) ?? []
        Button { showing.toggle() } label: {
            HStack(spacing: 9) {
                AgentBadge(agent: agent, size: 16).accessibilityHidden(true)
                Text(verbatim: agent.displayName).foregroundStyle(Theme.muted)
                if summary.isEmpty {
                    Text(loading ? "Checking…" : "Unavailable")
                } else {
                    ViewThatFits(in: .horizontal) {
                        meters(summary, resets: true)
                        meters(summary, resets: false)
                        meters(summary, resets: false, compact: true)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 27)
            .contentShape(Rectangle())
        }
        .buttonStyle(QuietButton(selected: showing))
        .help("Plan usage and reset times")
        .popover(isPresented: $showing, arrowEdge: .top) {
            details
        }
    }

    private func meters(_ windows: [PlanUsage.Window], resets: Bool, compact: Bool = false) -> some View {
        HStack(spacing: compact ? 5 : 12) {
            ForEach(windows.prefix(2), id: \.minutes) { window in
                HStack(spacing: 4) {
                    Text(window.label(compact: compact))
                    Text(verbatim: percentage(window.remaining))
                        .fontWeight(.medium).foregroundStyle(tint(window))
                    if resets, let reset = window.reset {
                        HStack(spacing: 2) {
                            Image(systemName: "arrow.clockwise").font(.system(size: 9))
                            countdown(to: reset)
                        }
                    }
                }
            }
        }
        .fixedSize()
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                AgentBadge(agent: agent, size: 23)
                Text(verbatim: agent.displayName).font(.headline)
                if let profile { Text(verbatim: profile).foregroundStyle(Theme.muted).lineLimit(1) }
                Spacer()
                if demo { Text("Demo").foregroundStyle(Theme.accent) }
                if let plan = usage?.plan { Text(verbatim: plan.capitalized).foregroundStyle(Theme.muted) }
            }
            Hairline()
            if let usage, !usage.summary(at: now).isEmpty {
                let active = usage.windows.filter { $0.isCurrent(at: now) }
                ForEach(Array(active.enumerated()), id: \.offset) { _, window in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            if let group = window.group { Text(verbatim: group).lineLimit(1) }
                            Text(window.label(compact: false)).foregroundStyle(Theme.muted)
                            Spacer()
                            Text("\(percentage(window.remaining)) left").fontWeight(.medium)
                        }
                        ProgressView(value: window.remaining, total: 100).tint(tint(window))
                        HStack {
                            Text("\(percentage(window.used)) used")
                            Spacer()
                            if let reset = window.reset {
                                Text("Resets")
                                Text(reset, format: .dateTime.month().day().hour().minute())
                            }
                        }
                        .font(.caption).foregroundStyle(Theme.muted)
                    }
                }
                Hairline()
                if active.contains(where: { $0.group != nil }) {
                    Text("Each period shows the overall quota, or the lowest remaining quota across model groups.")
                        .font(.caption).foregroundStyle(Theme.muted)
                }
                HStack {
                    Text("Updated")
                    Text(usage.updated, style: .time)
                    Spacer()
                    if loading { ProgressView().controlSize(.mini) }
                }
                .font(.caption).foregroundStyle(Theme.muted)
            } else {
                Text(loading ? "Checking…" : "No plan limits reported. Check the CLI login or update the CLI, then refresh.")
                    .foregroundStyle(Theme.muted)
            }
        }
        .lineLimit(nil).font(.callout).foregroundStyle(Theme.ink)
        .padding(17).frame(width: 346)
    }

    private func countdown(to reset: Date) -> Text {
        let minutes = max(1, Int(ceil(reset.timeIntervalSince(max(now, usage?.updated ?? now)) / 60)))
        if minutes >= 1440 { return Text("\(minutes / 1440)d \(minutes % 1440 / 60)h") }
        if minutes >= 60 { return Text("\(minutes / 60)h \(minutes % 60)m") }
        return Text("\(minutes)m")
    }

    private func percentage(_ value: Double) -> String {
        if value > 0 && value < 1 { return "<1%" }
        if value < 100 && value > 99 { return ">99%" }
        return "\(Int(value.rounded()))%"
    }

    private func tint(_ window: PlanUsage.Window) -> Color {
        window.remaining < 10 ? Theme.red : window.remaining < 25 ? Theme.gold : Theme.ink
    }
}

private extension PlanUsage.Window {
    func label(compact: Bool) -> LocalizedStringKey {
        switch minutes {
        case 300: return "5h"
        case 1440: return compact ? "1d" : "Daily"
        case 10080: return compact ? "7d" : "Weekly"
        default: return "\(minutes) min"
        }
    }
}
#endif
