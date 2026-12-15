import BoidCore
import Foundation

/// Only explicit choices in the session composer change these preferences.
/// An empty pair means the user chose CLI defaults, even if older sessions used a model.
struct SessionModelPreferences {
    struct Choice: Codable, Equatable {
        var model: String?
        var effort: Effort?
    }

    var defaults: UserDefaults = .standard
    var demo = false

    private func key(for agent: AgentKind) -> String {
        let prefix = demo ? "boid.demo" : "boid"
        return "\(prefix).sessionModel.\(agent.rawValue)"
    }

    func choice(for agent: AgentKind) -> Choice? {
        guard let data = defaults.data(forKey: key(for: agent)) else { return nil }
        return try? JSONDecoder().decode(Choice.self, from: data)
    }

    func remember(_ model: String?, effort: Effort?, for agent: AgentKind) {
        let choice = Choice(model: model, effort: effort)
        if let data = try? JSONEncoder().encode(choice) {
            defaults.set(data, forKey: key(for: agent))
        }
    }

    /// Start upgrades with the most recent personal session for each agent.
    func seed(from sessions: [Session]) {
        guard !demo else { return }
        for agent in AgentKind.allCases where choice(for: agent) == nil {
            let latest = sessions.lazy.filter {
                $0.agent == agent && $0.kind == .work && $0.startedBy == Address.you
            }.max { $0.updatedAt < $1.updatedAt }
            if let latest {
                remember(latest.model, effort: latest.effort, for: agent)
            }
        }
    }
}
