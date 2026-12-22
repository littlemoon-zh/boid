import Foundation

/// Only a leading standalone command token belongs to the command picker.
/// Absolute paths, URLs and slash characters in prose remain ordinary messages.
public struct ComposerCommand: Equatable, Sendable {
    public let name: String
    public let arguments: String
    public let editingName: Bool

    public init?(_ text: String) {
        guard text.first == "/" else { return nil }
        let word = text.dropFirst().prefix { !$0.isWhitespace }
        guard word.allSatisfy({ $0.isLetter || $0.isNumber || "-_:.".contains($0) }) else { return nil }
        let rest = text.dropFirst(1 + word.count)
        name = word.lowercased()
        arguments = String(rest.drop(while: \.isWhitespace))
        editingName = rest.isEmpty
    }

    public func permission(for agent: AgentKind, current: PermissionLevel) -> PermissionLevel? {
        switch name {
        case "manual" where agent == .claudeCode: .manual
        case "plan" where agent == .claudeCode && current == .readOnly: .manual
        case "plan" where agent != .codex, "readonly" where agent == .codex: .readOnly
        case "edit": .edit
        default: nil
        }
    }
}

/// A command advertised by the provider, not a local UI action. Skill paths
/// come only from the active app-server, never from text typed into a chat.
public struct AgentCommand: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let description: String
    let skillPath: String?
    let skillName: String?

    public init(id: String, description: String) {
        self.id = id
        self.description = description
        skillPath = nil
        skillName = nil
    }

    private init(skill: String, path: String, description: String) {
        id = Self.codexNames.contains(skill.lowercased()) ? "skill:" + skill : skill
        self.description = description
        skillName = skill
        skillPath = path
    }

    public static let codexNames: Set<String> = ["compact", "plan", "review"]

    public static func parse(_ data: Data, agent: AgentKind) -> [Self]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? WireObject else { return nil }
        switch agent {
        case .claudeCode:
            guard let response = object["response"] as? WireObject, response["subtype"] as? String == "success",
                  let result = response["response"] as? WireObject, result["commands"] is [WireObject] else { return nil }
            return claude(result)
        case .antigravity:
            guard let params = object["params"] as? WireObject, let update = params["update"] as? WireObject else { return nil }
            return antigravity(update)
        case .codex:
            guard let result = object["result"] as? WireObject else { return nil }
            return skills(result)
        }
    }

    static func claude(_ result: WireObject) -> [Self] {
        let hidden = ["clear", "heapdump", "extra-usage", "usage-credits", "workflow-launch-exec"]
        return commands(result["commands"] as? [WireObject] ?? []).filter { !hidden.contains($0.id.lowercased()) }
    }

    static func antigravity(_ update: WireObject) -> [Self]? {
        guard update["sessionUpdate"] as? String == "available_commands_update",
              let rows = update["availableCommands"] as? [WireObject] else { return nil }
        return commands(rows)
    }

    private static func commands(_ rows: [WireObject]) -> [Self] {
        var seen = Set<String>()
        return rows.compactMap { row in
            guard let name = row["name"] as? String, valid(name),
                  seen.insert(name.lowercased()).inserted else { return nil }
            return Self(id: name, description: row["description"] as? String ?? "")
        }
    }

    static func skills(_ result: WireObject) -> [Self]? {
        // Only one cwd was requested. Never mix commands from other roots.
        guard let data = result["data"] as? [WireObject], data.count == 1,
              let rows = data.first?["skills"] as? [WireObject] else { return nil }
        var seen = Set<String>()
        return rows.compactMap { row in
            guard row["enabled"] as? Bool == true, let name = row["name"] as? String, valid(name),
                  let path = row["path"] as? String, !path.isEmpty,
                  seen.insert(name.lowercased()).inserted else { return nil }
            let interface = row["interface"] as? WireObject
            let label = interface?["shortDescription"] ?? row["shortDescription"] ?? row["description"]
            return Self(skill: name, path: path, description: label as? String ?? "")
        }
    }

    private static func valid(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("_") && name.count <= 160 &&
            ComposerCommand("/" + name)?.editingName == true
    }
}
