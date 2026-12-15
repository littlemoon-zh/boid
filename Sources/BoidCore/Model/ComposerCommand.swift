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
