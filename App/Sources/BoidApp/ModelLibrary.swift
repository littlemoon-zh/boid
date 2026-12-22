#if os(macOS)
import BoidCore
import Foundation
import Observation

struct ModelSource: Hashable {
    let agent: AgentKind
    let configDir: String?
    var blocked = false
}

@MainActor
@Observable
final class ModelLibrary {
    enum RefreshResult { case loaded, changed, unchanged }
    typealias Loader = @Sendable (AgentKind, String?) async -> ModelCatalog?
    private let loader: Loader
    private var catalogs: [ModelSource: ModelCatalog] = [:]
    private(set) var loading = Set<ModelSource>()
    private(set) var failed = Set<ModelSource>()
    @ObservationIgnored private var refreshed: [ModelSource: Date] = [:]

    init(loader: @escaping Loader = CLIReader.models) {
        self.loader = loader
    }

    func catalog(_ source: ModelSource) -> ModelCatalog {
        catalogs[source] ?? ModelCatalog(agent: source.agent, options: [])
    }

    @discardableResult
    func load(_ source: ModelSource, demo: Bool, force: Bool = false) async -> RefreshResult? {
        guard !source.blocked else { failed.insert(source); return nil }
        if !force, let date = refreshed[source], Date().timeIntervalSince(date) < 600 { return nil }
        guard loading.insert(source).inserted else { return nil }
        defer { loading.remove(source) }
        failed.remove(source)
        let result: ModelCatalog?
        if demo {
            result = Self.example(source.agent)
        } else {
            result = await loader(source.agent, source.configDir)
        }
        guard let result else {
            failed.insert(source)
            refreshed[source] = nil
            return nil
        }
        let previous = catalogs.updateValue(result, forKey: source)
        refreshed[source] = Date()
        guard let previous else { return .loaded }
        return previous.options == result.options && previous.updateRequirements == result.updateRequirements
            ? .unchanged : .changed
    }

    // Keep the demo self-contained and never start a real provider CLI.
    private static func example(_ agent: AgentKind) -> ModelCatalog? {
        switch agent {
        case .codex:
            let names = ["6.3 Astra", "6.2 Astra", "6.2 Sol", "6.1 Terra", "6.1 Sol",
                         "6 Astra", "6 Sol", "6 Luna", "5.6 Luna"]
            return ModelCatalog(agent: agent, options: names.map { name in
                let id = "gpt-" + name.lowercased().replacingOccurrences(of: " ", with: "-")
                let levels = Effort.allCases.filter { $0 != .ultra || !name.hasSuffix("Luna") }
                return ModelOption(id: id, name: "GPT-" + name, recommended: name == names.first, efforts: levels)
            })
        case .claudeCode:
            let names = ["Opus 5.5", "Fable 5.2", "Sonnet 5.5", "Haiku 5.5", "Fable 5.1", "Haiku 4.5",
                         "Sonnet 5", "Opus 5", "Fable 5", "Opus 4.8", "Opus 4.7", "Opus 4.6", "Sonnet 4.6"]
            return ModelCatalog(agent: agent, options: names.enumerated().map { index, name in
                let slug = name.lowercased().replacingOccurrences(of: " ", with: "-").replacingOccurrences(of: ".", with: "-")
                let id = name == "Haiku 4.5" ? "claude-haiku-4-5-20251001" : "claude-" + slug
                let levels = Effort.supported(by: agent).filter { $0 != .xhigh || !name.hasSuffix("4.6") }
                return ModelOption(id: id, name: name, alias: index < 4 ? String(slug.prefix { $0 != "-" }) : nil,
                                   recommended: index == 0, efforts: name == "Haiku 4.5" ? [] : levels)
            })
        case .antigravity:
            var rows: [String] = []
            for (id, label) in [("gemini-4-neon", "Gemini 4 Neon"), ("gemini-4-carbon", "Gemini 4 Carbon"),
                                ("gemini-4-hydrogen", "Gemini 4 Hydrogen"), ("claude-opus-5-5", "Claude Opus 5.5"),
                                ("claude-sonnet-5-5", "Claude Sonnet 5.5")] {
                let levels = id.hasSuffix("neon") || id.hasSuffix("hydrogen") ? ["High", "XHigh", "Medium", "Low"] : ["Medium", "High", "Low"]
                for level in levels { rows.append("\(id)-\(level.lowercased())\t\(label) (\(level))") }
            }
            rows += ["gemini-pro-orchestrator-neon\tOrchestrator (Neon)", "gemini-pro-orchestrator\tOrchestrator (Carbon)",
                     "gemini-pro-orchestrator-argon\tOrchestrator (Argon)"]
            return ModelCatalog.parse(Data(rows.joined(separator: "\n").utf8), agent: agent)
        }
    }
}
#endif
