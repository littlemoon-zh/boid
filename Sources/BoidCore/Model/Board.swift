import Foundation

/// The right-hand pane: sessions grouped by goal, ordered so that what needs you comes first.
public struct Board: Sendable, Equatable {
    public struct Group: Sendable, Equatable, Identifiable {
        public var goal: Goal?
        public var sessions: [Session]
        public var id: String { goal?.id ?? "ungrouped" }

        public init(goal: Goal?, sessions: [Session]) {
            self.goal = goal
            self.sessions = sessions
        }

        /// A goal is collapsed by default once every session in it has finished.
        public var isFinished: Bool { !sessions.isEmpty && sessions.allSatisfy { $0.status.isFinished } }
        public var needsHuman: Bool { sessions.contains { $0.status == .waitingHuman } }
    }

    public var groups: [Group]

    public init(groups: [Group] = []) {
        self.groups = groups
    }

    public static func arrange(goals: [Goal], sessions: [Session]) -> Board {
        let byGoal = Dictionary(grouping: sessions) { $0.goalID ?? "" }
        var groups: [Group] = goals.map { goal in
            Group(goal: goal, sessions: sortSessions(byGoal[goal.id] ?? []))
        }
        let knownGoals = Set(goals.map(\.id))
        let loose = sessions.filter { $0.goalID == nil || !knownGoals.contains($0.goalID!) }
        // Sessions of archived goals are hidden unless their goal was passed in.
        let orphaned = loose.filter { $0.goalID == nil }
        if !orphaned.isEmpty { groups.append(Group(goal: nil, sessions: sortSessions(orphaned))) }

        groups.sort { a, b in
            if a.needsHuman != b.needsHuman { return a.needsHuman }
            if a.isFinished != b.isFinished { return !a.isFinished }
            let aDate = a.sessions.map(\.updatedAt).max() ?? a.goal?.updatedAt ?? .distantPast
            let bDate = b.sessions.map(\.updatedAt).max() ?? b.goal?.updatedAt ?? .distantPast
            return aDate > bDate
        }
        return Board(groups: groups)
    }

    static func sortSessions(_ sessions: [Session]) -> [Session] {
        sessions.sorted { a, b in
            if a.status.boardRank != b.status.boardRank { return a.status.boardRank < b.status.boardRank }
            return a.createdAt < b.createdAt
        }
    }
}
