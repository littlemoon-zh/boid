#if os(macOS)
import AppKit
import BoidCore
import SwiftUI

/// Colors from the approved mock (v7): dark mode follows direction B, a dense
/// neutral "instrument" look with one muted blue; light mode follows direction A,
/// plain native macOS with system blue. No gradients, glows or colored badges.
enum Theme {
    /// One color for light mode and one for dark, as sRGB hex plus alpha.
    struct Tone: Sendable {
        var hex: UInt32
        var alpha: CGFloat = 1
    }

    static func dynamic(_ light: Tone, _ dark: Tone) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let tone = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((tone.hex >> 16) & 0xff) / 255,
                           green: CGFloat((tone.hex >> 8) & 0xff) / 255,
                           blue: CGFloat(tone.hex & 0xff) / 255,
                           alpha: tone.alpha)
        })
    }

    private static func black(_ alpha: CGFloat) -> Tone { Tone(hex: 0x000000, alpha: alpha) }
    private static func white(_ alpha: CGFloat) -> Tone { Tone(hex: 0xFFFFFF, alpha: alpha) }

    static let accent = dynamic(Tone(hex: 0x0A7AFF), Tone(hex: 0x7D8CF2))
    static let background = dynamic(Tone(hex: 0xFFFFFF), Tone(hex: 0x101012))
    /// Light mode keeps the native translucent sidebar.
    static let sidebar = dynamic(Tone(hex: 0xF2F2F4, alpha: 0), Tone(hex: 0x0C0C0E))
    static let panel = dynamic(Tone(hex: 0xFAFAFB), Tone(hex: 0x0E0E10))
    static let card = dynamic(Tone(hex: 0xFFFFFF), Tone(hex: 0x141416))
    static let field = dynamic(black(0.045), white(0.04))
    static let line = dynamic(black(0.08), white(0.07))
    static let strongLine = dynamic(black(0.12), white(0.10))
    static let glyphLine = dynamic(black(0), white(0.14))
    static let hover = dynamic(black(0.05), white(0.05))
    static let selection = dynamic(black(0.06), white(0.06))
    static let text2 = dynamic(Tone(hex: 0x48484C), Tone(hex: 0xA1A1A8))
    static let text3 = dynamic(Tone(hex: 0x86868B), Tone(hex: 0x6C6C74))
    static let warn = dynamic(Tone(hex: 0xFF9F0A), Tone(hex: 0xD9A34A))
    static let good = dynamic(Tone(hex: 0x248A3D), Tone(hex: 0x5FB98A))
    static let bad = dynamic(Tone(hex: 0xD70015), Tone(hex: 0xE5686A))
    static let code = dynamic(black(0.045), white(0.06))
    /// The send button: system blue in light mode, near-white in dark mode.
    static let sendFill = dynamic(Tone(hex: 0x0A7AFF), Tone(hex: 0xE8E8EA))
    static let sendText = dynamic(Tone(hex: 0xFFFFFF), Tone(hex: 0x0B0B10))

    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

extension AgentKind {
    /// One letter, shown in a small square wherever an agent is named.
    var letter: String {
        switch self {
        case .claudeCode: return "C"
        case .codex: return "X"
        case .antigravity: return "A"
        }
    }
}

/// The agent's letter in a small square: filled gray in light mode, outlined in dark.
struct AgentGlyph: View {
    let agent: AgentKind
    var size: CGFloat = 16
    /// On a blue selected row in light mode.
    var onAccent = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(verbatim: agent.letter)
            .font(.system(size: size * 0.56, weight: .bold, design: .monospaced))
            .foregroundStyle(onAccent ? Color.white : Theme.text2)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size > 20 ? 5 : 4)
                    .fill(scheme == .dark ? Color.clear : (onAccent ? Color.white.opacity(0.25) : Theme.field))
            )
            .overlay(
                RoundedRectangle(cornerRadius: size > 20 ? 5 : 4)
                    .strokeBorder(onAccent ? Color.clear : Theme.glyphLine)
            )
            .help(Text(verbatim: agent.displayName))
            .accessibilityLabel(Text(verbatim: agent.displayName))
    }
}

/// A bot's initial: a circle in light mode, a small square in dark mode.
struct BotAvatar: View {
    let name: String
    var size: CGFloat = 18
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let initial = name.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "?"
        Text(verbatim: initial)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(Theme.text2)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: scheme == .dark ? max(4, size * 0.2) : size / 2)
                    .fill(Theme.field)
            )
            .overlay(
                RoundedRectangle(cornerRadius: scheme == .dark ? max(4, size * 0.2) : size / 2)
                    .strokeBorder(Theme.glyphLine)
            )
            .accessibilityHidden(true)
    }
}

/// A session's state as a small mark: spinner, amber dot, check, cross or ring.
struct StatusMark: View {
    let status: SessionStatus
    var onAccent = false

    var body: some View {
        Group {
            switch status {
            case .running:
                ProgressView().controlSize(.mini)
            case .waitingHuman:
                Circle().fill(Theme.warn).frame(width: 7, height: 7)
            case .done:
                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                    .foregroundStyle(onAccent ? Color.white : Theme.text3)
            case .failed:
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    .foregroundStyle(onAccent ? Color.white : Theme.bad)
            case .cancelled:
                Image(systemName: "minus").font(.system(size: 9, weight: .bold))
                    .foregroundStyle(onAccent ? Color.white : Theme.text3)
            case .pending:
                Circle().strokeBorder(onAccent ? Color.white : Theme.text3, lineWidth: 1.2).frame(width: 7, height: 7)
            }
        }
        .frame(width: 12, height: 12)
        .accessibilityLabel(Text(status.label))
    }
}

/// Small gray label above a field, as in the mock's sheets.
struct FieldLabel: View {
    let title: LocalizedStringKey
    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.text3)
    }
}

/// The round (light) or square (dark) send button. `filled` is false when it
/// still works but has nothing typed (an empty box opens a blank session).
struct SendButton: View {
    var enabled: Bool
    var filled: Bool? = nil
    var help: LocalizedStringKey = "Send"
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let isFilled = filled ?? enabled
        Button(action: action) {
            Image(systemName: "arrow.up")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(isFilled ? Theme.sendText : Theme.text3)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: scheme == .dark ? 5 : 13)
                        .fill(isFilled ? Theme.sendFill : Theme.field)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help)
        .accessibilityLabel(Text(help))
    }
}

/// The filled button of the mock: system blue in light mode, near-white in dark.
struct PrimaryButtonStyle: ButtonStyle {
    var small = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: small ? 12 : 13, weight: .medium))
            .labelStyle(.titleAndIcon)
            .foregroundStyle(Theme.sendText)
            .padding(.horizontal, small ? 10 : 13)
            .padding(.vertical, small ? 4 : 6)
            .background(RoundedRectangle(cornerRadius: scheme == .dark ? 5 : 6).fill(Theme.sendFill))
            .opacity(configuration.isPressed ? 0.8 : (enabled ? 1 : 0.4))
            .contentShape(Rectangle())
    }
}

/// The outlined button of the mock.
struct SecondaryButtonStyle: ButtonStyle {
    var small = false
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: small ? 12 : 13, weight: .medium))
            .padding(.horizontal, small ? 10 : 13)
            .padding(.vertical, small ? 4 : 6)
            .background(RoundedRectangle(cornerRadius: scheme == .dark ? 5 : 6).fill(configuration.isPressed ? Theme.hover : Theme.card))
            .overlay(RoundedRectangle(cornerRadius: scheme == .dark ? 5 : 6).strokeBorder(Theme.strongLine))
            .contentShape(Rectangle())
    }
}

/// Small gray heading over a group of rows ("Projects", "Sessions").
struct SectionLabel: View {
    let title: LocalizedStringKey
    init(_ title: LocalizedStringKey) { self.title = title }

    var body: some View {
        Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.text3)
    }
}

struct StopButton: View {
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Theme.background)
                .frame(width: 8, height: 8)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: scheme == .dark ? 5 : 13).fill(Color.primary))
        }
        .buttonStyle(.plain)
        .help("Stop")
        .accessibilityLabel(Text("Stop"))
    }
}

/// A compact chip used in message boxes: no border, gray on hover or when open.
struct ChipLabel<Content: View>: View {
    var active = false
    @ViewBuilder let content: () -> Content
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) { content() }
            .font(.system(size: 12))
            .lineLimit(1)
            .fixedSize()
            .padding(.leading, 5)
            .padding(.trailing, 8)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(active || hovering ? Theme.selection : Color.clear))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// Background of a list row in the mock's style. A strong selection is the
/// native solid accent row in light mode; in dark mode every selection is a faint
/// white fill, with a 2 pt accent bar on the left when `bar` is set.
struct RowFill: View {
    var selected: Bool
    var hovering = false
    var strong = true
    var bar = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: scheme == .dark ? 5 : 6)
        ZStack(alignment: .leading) {
            shape.fill(fill)
            if selected, bar, scheme == .dark {
                Rectangle().fill(Theme.accent).frame(width: 2)
            }
        }
        .clipShape(shape)
    }

    private var fill: Color {
        if selected { return strong && scheme == .light ? Theme.accent : Theme.selection }
        return hovering ? Theme.hover : .clear
    }
}

extension View {
    /// Tracks hover into a binding, for rows that draw their own hover state.
    func hoverState(_ hovering: Binding<Bool>) -> some View {
        onHover { hovering.wrappedValue = $0 }
    }
}

/// Reads a folder's git branch without running git.
enum GitInfo {
    static func branch(at path: String) -> String? {
        let head = URL(fileURLWithPath: path).appendingPathComponent(".git/HEAD")
        guard let text = try? String(contentsOf: head, encoding: .utf8) else { return nil }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "ref: refs/heads/"
        if line.hasPrefix(prefix) { return String(line.dropFirst(prefix.count)) }
        return line.isEmpty ? nil : String(line.prefix(7))
    }
}

/// "~/Workspace/okit" for a path inside the home folder.
func abbreviatedPath(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    if path == home { return "~" }
    if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
    return path
}

/// Folders worth offering on the welcome screen: git repositories in the usual places.
enum FolderSuggestions {
    static func find(limit: Int = 5) -> [URL] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let places = ["Workspace", "workspace", "code", "Code", "Developer", "Projects", "projects", "src",
                      "GitHub", "git", "dev", "repos"]
        var found: [(URL, Date)] = []
        var seen = Set<String>()
        for place in places {
            let dir = home.appendingPathComponent(place, isDirectory: true)
            guard let children = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey],
                                                             options: [.skipsHiddenFiles]) else { continue }
            for child in children {
                let resolved = child.resolvingSymlinksInPath().standardizedFileURL
                guard !seen.contains(resolved.path),
                      fm.fileExists(atPath: resolved.appendingPathComponent(".git").path) else { continue }
                seen.insert(resolved.path)
                let date = (try? child.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                found.append((resolved, date))
            }
        }
        return found.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }
}

extension SessionStatus {
    var label: LocalizedStringKey {
        switch self {
        case .pending: return "Not Started"
        case .running: return "Running"
        case .waitingHuman: return "Needs You"
        case .done: return "Done"
        case .failed: return "Failed"
        case .cancelled: return "Stopped"
        }
    }
}

extension Effort {
    var label: LocalizedStringKey {
        switch self {
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .xhigh: return "Extra High"
        case .max: return "Max"
        }
    }
}

extension PermissionLevel {
    var label: LocalizedStringKey {
        switch self {
        case .readOnly: return "Read Only"
        case .edit: return "Edit"
        case .full: return "Full Access"
        }
    }
}

extension Isolation {
    var label: LocalizedStringKey {
        switch self {
        case .folder: return "This Folder"
        case .worktree: return "New Worktree"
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
        case .suggest: return "Proposes next steps and asks before opening sessions."
        case .act: return "Opens sessions on its own within your rules, then reports back."
        }
    }
}

extension String {
    var isBlank: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// "3m 12s", "48s", "1h 4m".
func shortDuration(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds.rounded()))
    if total < 60 { return "\(total)s" }
    if total < 3600 { return "\(total / 60)m \(total % 60)s" }
    return "\(total / 3600)h \((total % 3600) / 60)m"
}
#endif
