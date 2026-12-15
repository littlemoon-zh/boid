#if os(macOS)
import AppKit
import BoidCore
import SwiftUI

extension Effort {
    var label: LocalizedStringKey {
        switch self {
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .xhigh: return "Extra High"
        case .max: return "Max"
        case .ultra: return "Ultra"
        }
    }
}

extension PermissionLevel {
    func title(for agent: AgentKind) -> LocalizedStringKey {
        switch self {
        case .readOnly: return agent == .codex ? "Read Only" : "Plan Mode"
        case .manual: return "Manual"
        case .edit where agent != .codex: return "Accept Edits"
        case .edit: return "Edit"
        case .full: return "Full Access"
        }
    }
}

extension Isolation {
    var label: LocalizedStringKey {
        switch self {
        case .folder: return "This Folder"
        case .worktree: return "New Git Worktree"
        }
    }
}

extension Proactivity {
    var label: LocalizedStringKey {
        switch self {
        case .report: return "Report"
        case .suggest: return "Suggest"
        case .act: return "Act"
        }
    }

    var explanation: LocalizedStringKey {
        switch self {
        case .report: return "Tells you what happened. Never starts work on its own."
        case .suggest: return "Spots work and asks before starting it."
        case .act: return "Opens sessions on its own within your rules, then reports back."
        }
    }
}

struct EffortBars: View {
    let effort: Effort?
    let agent: AgentKind

    var body: some View {
        let levels = agent == .codex ? Effort.allCases : Effort.supported(by: agent)
        let rank = effort?.rank ?? -1
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(Array(levels.enumerated()), id: \.offset) { index, _ in
                RoundedRectangle(cornerRadius: 1)
                    .fill(index <= rank ? Theme.accent : Color.secondary.opacity(0.3))
                    .frame(width: 3, height: CGFloat(5 + index * 2))
            }
        }
        .accessibilityHidden(true)
    }
}

extension SessionStatus {
    var label: LocalizedStringKey {
        switch self {
        case .pending: return "Pending"
        case .running: return "Running"
        case .waitingHuman: return "Needs You"
        case .done: return "Done"
        case .failed: return "Failed"
        case .cancelled: return "Stopped"
        }
    }
}
#endif
