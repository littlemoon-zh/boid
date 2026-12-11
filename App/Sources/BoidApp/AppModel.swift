#if os(macOS)
import BoidCore
import Foundation
import Observation

/// UI state. Reads everything from `BoidStore` and refreshes when the
/// session manager reports a change.
@MainActor
@Observable
final class AppModel {
    var board: Board = Board()
    var accounts: [Account] = []
    var selectedSessionID: String?
    var selectedEvents: [StoredEvent] = []
    var errorMessage: String?

    let paths: BoidPaths
    private let store: BoidStore?
    private let manager: SessionManager?
    @ObservationIgnored private var observer: Task<Void, Never>?

    init() {
        let paths = BoidPaths.default()
        self.paths = paths
        do {
            let store = try paths.openStore()
            self.store = store
            self.manager = SessionManager(store: store)
        } catch {
            self.store = nil
            self.manager = nil
            self.errorMessage = String(localized: "Could not open the database: \(String(describing: error))")
        }
        observer = Task { [weak self] in await self?.observe() }
    }

    var selectedSession: Session? {
        guard let id = selectedSessionID else { return nil }
        for group in board.groups {
            if let session = group.sessions.first(where: { $0.id == id }) { return session }
        }
        return nil
    }

    private func observe() async {
        await refresh()
        guard let manager else { return }
        for await sessionID in manager.changes {
            await refresh()
            if sessionID == selectedSessionID { await loadEvents() }
        }
    }

    func refresh() async {
        guard let store else { return }
        do {
            board = try await store.board()
            accounts = try await store.accounts()
        } catch {
            errorMessage = "\(error)"
        }
    }

    func select(_ sessionID: String?) {
        selectedSessionID = sessionID
        selectedEvents = []
        Task { await loadEvents() }
    }

    func loadEvents() async {
        guard let store, let id = selectedSessionID else { return }
        selectedEvents = (try? await store.events(sessionID: id)) ?? []
    }

    /// Opens a new session under a new or existing goal. Until the Bot exists (M2),
    /// this is how sessions are started from the left pane.
    func launch(agent: AgentKind, prompt: String, goalTitle: String, model: String?, workdir: String?) async {
        guard let store, let manager else { return }
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else { return }
        do {
            let title = goalTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let goalID: String
            if let existing = board.groups.compactMap(\.goal).first(where: { $0.title == title }) {
                goalID = existing.id
            } else {
                goalID = try await store.createGoal(title: title.isEmpty ? Self.shortTitle(trimmedPrompt) : title).id
            }
            let sessionID = UUID().uuidString
            let folder = workdir.flatMap { $0.isEmpty ? nil : $0 } ?? paths.workdir(forSession: sessionID).path
            let session = try await store.createSession(goalID: goalID, title: Self.shortTitle(trimmedPrompt),
                                                        agent: agent, workdir: folder,
                                                        model: (model?.isEmpty ?? true) ? nil : model)
            try await manager.start(sessionID: session.id, prompt: trimmedPrompt)
            await refresh()
        } catch {
            errorMessage = "\(error)"
        }
    }

    func send(_ message: String) async {
        guard let manager, let id = selectedSessionID else { return }
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        do {
            try await manager.send(sessionID: id, message: text)
        } catch {
            errorMessage = "\(error)"
        }
    }

    func stop() async {
        guard let manager, let id = selectedSessionID else { return }
        do {
            try await manager.stop(sessionID: id)
        } catch {
            errorMessage = "\(error)"
        }
    }

    func archive(goalID: String) async {
        guard let store else { return }
        try? await store.setGoalStatus(goalID, .archived)
        await refresh()
    }

    static func shortTitle(_ text: String) -> String {
        let line = text.split(separator: "\n").first.map(String.init) ?? text
        return line.count <= 40 ? line : String(line.prefix(39)) + "…"
    }
}
#endif
