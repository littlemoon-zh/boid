import Foundation

/// The name shown in a picker and the CLI argument are deliberately separate.
/// Some CLIs expose one model ID per effort level.
public struct ModelOption: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let alias: String?
    public let recommended: Bool
    public let efforts: [Effort]
    public let variants: [Effort: String]

    public init(id: String, name: String, alias: String? = nil, recommended: Bool = false,
                efforts: [Effort], variants: [Effort: String] = [:]) {
        self.id = id
        self.name = name
        self.alias = alias
        self.recommended = recommended
        self.efforts = efforts
        self.variants = variants
    }

    public func matches(_ value: String) -> Bool {
        value == id || value == alias || variants.values.contains(value)
    }

    public func selection(effort: Effort?) -> (model: String, effort: Effort?) {
        let level = effort.flatMap { requested in efforts.last { $0.rank <= requested.rank } }
        if !variants.isEmpty {
            if let level, let variant = variants[level] { return (variant, level) }
            return (id, variants.first { $0.value == id }?.key)
        }
        return (id, level)
    }
}

public struct AgentCommand: Equatable, Sendable, Identifiable {
    public let id: String
    public let description: String
}

public struct ModelCatalog: Equatable, Sendable {
    public let agent: AgentKind
    public let options: [ModelOption]
    public private(set) var commands: [AgentCommand] = []

    public init(agent: AgentKind, options: [ModelOption]) {
        self.agent = agent
        var seen = Set<String>()
        self.options = options.filter { !$0.id.isEmpty && !$0.name.isEmpty && seen.insert($0.id).inserted }
    }

    public func option(for value: String?) -> ModelOption? {
        guard let value else { return nil }
        return options.first { $0.matches(value) }
    }

    public func efforts(for value: String?) -> [Effort] {
        if let item = option(for: value) { return item.efforts }
        // Unknown models may use an older CLI. Offer the common levels only.
        return Effort.supported(by: agent)
    }

    public static func parse(_ data: Data, agent: AgentKind) -> ModelCatalog? {
        typealias Object = [String: Any]
        var options: [ModelOption] = []
        var commands: [AgentCommand] = []
        func levels(_ names: [String]) -> [Effort] {
            Effort.allCases.filter { names.contains($0.rawValue) && (agent == .codex || $0 != .ultra) }
        }
        switch agent {
        case .codex:
            guard let json = try? JSONSerialization.jsonObject(with: data) as? Object,
                  let result = json["result"] as? Object,
                  let rows = result["data"] as? [Object] else { return nil }
            for row in rows where row["hidden"] as? Bool != true {
                guard let id = (row["model"] ?? row["id"]) as? String else { continue }
                let label = row["displayName"] as? String ?? id
                let supported = (row["supportedReasoningEfforts"] as? [Object])?.compactMap { $0["reasoningEffort"] as? String }
                options.append(.init(id: id, name: codexName(label), recommended: row["isDefault"] as? Bool == true,
                                     efforts: supported.map(levels) ?? [.low, .medium, .high, .xhigh]))
            }
        case .claudeCode:
            guard let json = try? JSONSerialization.jsonObject(with: data) as? Object,
                  let response = json["response"] as? Object, response["subtype"] as? String == "success",
                  let result = response["response"] as? Object,
                  let rows = result["models"] as? [Object] else { return nil }
            // The initialize response also advertises non-interactive commands.
            // Keep private commands and account-management actions out of suggestions.
            var seen = Set<String>()
            for entry in result["commands"] as? [Object] ?? [] {
                guard let name = entry["name"] as? String, !name.isEmpty, !name.hasPrefix("_"),
                      name.allSatisfy({ $0.isLetter || $0.isNumber || "-_:.".contains($0) }),
                      !["clear", "heapdump", "extra-usage", "usage-credits", "workflow-launch-exec"].contains(name),
                      seen.insert(name).inserted else { continue }
                commands.append(.init(id: name, description: entry["description"] as? String ?? ""))
            }
            let recommended = rows.first { $0["value"] as? String == "default" }?["resolvedModel"] as? String
            for row in rows {
                guard let alias = row["value"] as? String, alias != "default", !alias.isEmpty else { continue }
                let id = row["resolvedModel"] as? String ?? alias
                let supported = row["supportedEffortLevels"] as? [String]
                let fallback = row["supportsEffort"] as? Bool == true ? Effort.supported(by: agent) : []
                options.append(.init(id: id, name: row["displayName"] as? String ?? id, alias: alias,
                                     recommended: id == recommended, efforts: supported.map(levels) ?? fallback))
            }
        case .antigravity:
            // 'agy models' prints tab-separated ID and label pairs. Collapse
            // variants only when both the ID suffix and the label agree.
            var variants: [String: [Effort: String]] = [:]
            var rows: [(id: String, name: String, family: String?)] = []
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let pair = line.split(separator: "\t", maxSplits: 1)
                guard pair.count == 2 else { continue }
                let id = pair[0].trimmingCharacters(in: .whitespaces)
                let label = pair[1].trimmingCharacters(in: .whitespaces)
                guard !id.isEmpty, !id.contains(where: \.isWhitespace), !label.isEmpty else { continue }
                if let suffix = id.split(separator: "-").last, let effort = Effort(rawValue: String(suffix)),
                   label.lowercased().hasSuffix(" (\(suffix))") {
                    let family = String(id.dropLast(suffix.count + 1))
                    if variants[family] == nil {
                        rows.append((id, String(label.dropLast(suffix.count + 3)), family))
                    }
                    variants[family, default: [:]][effort] = id
                } else {
                    rows.append((id, label, nil))
                }
            }
            for row in rows {
                let ids = row.family.flatMap { variants[$0] } ?? [:]
                options.append(.init(id: row.id, name: row.name, efforts: Effort.supported(by: agent).filter {
                    ids.isEmpty || ids[$0] != nil
                }, variants: ids))
            }
        }
        var catalog = ModelCatalog(agent: agent, options: options)
        catalog.commands = commands
        return catalog.options.isEmpty ? nil : catalog
    }

    private static func codexName(_ label: String) -> String {
        // Keep the GPT version hyphen and separate its family name, as in Codex.
        let parts = label.split(separator: "-", maxSplits: 2)
        guard parts.count == 3, parts[0].uppercased() == "GPT", parts[1].first?.isNumber == true else { return label }
        let family = parts[2].split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return "GPT-\(parts[1]) " + family.joined(separator: " ")
    }
}
