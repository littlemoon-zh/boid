#if os(macOS)
import AppKit
import BoidCore
import SwiftUI

enum Theme {
    // Dynamic sRGB colors keep the same hierarchy in both appearances.
    static func color(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(value >> 16) / 255,
                           green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }

    static let canvas = color(0xFFFEFC, 0x191A1D)
    static let sidebar = color(0xF4F3F0, 0x212225)
    static let paper = color(0xFFFFFF, 0x26272B)
    static let panel = color(0xFAF9F7, 0x1E1F22)
    static let ink = color(0x242426, 0xF4F3F0)
    static let muted = color(0x68686B, 0xB2B2B7)
    static let line = color(0xE6E4DF, 0x37383D)
    static let accent = color(0xC9451C, 0xFF9068)
    static let orange = color(0xF6622B, 0xFF7948)
    static let blue = color(0x3267BE, 0x89B6FF)
    static let green = color(0x237B59, 0x75D7A9)
    static let red = color(0xBF4138, 0xFF8982)
    static let gold = color(0x9D650C, 0xF4BD5C)
}

struct Hairline: View {
    var vertical = false
    var body: some View {
        Theme.line.frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

struct QuietButton: ButtonStyle {
    var selected = false
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(selected ? Theme.accent : Theme.ink)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(selected ? Theme.orange.opacity(0.12) :
                            Theme.ink.opacity(configuration.isPressed ? 0.09 : hovering ? 0.05 : 0))
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

struct PrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.canvas)
            .padding(.horizontal, 13)
            .frame(height: 32)
            .background(Theme.ink, in: RoundedRectangle(cornerRadius: 9))
            .opacity(!enabled ? 0.32 : configuration.isPressed ? 0.65 : hovering ? 0.85 : 1)
            .onHover { hovering = $0 }
    }
}

struct IconButton: View {
    let title: LocalizedStringKey
    let icon: String
    var selected = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .labelStyle(.iconOnly)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 30, height: 30)
        }
        .buttonStyle(QuietButton(selected: selected))
        .help(title)
    }
}

/// The two folds of a paper swift. The same shape appears in the flock.
struct SwiftMark: View {
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 40, y: size.height / 36)
            Self.draw(&context, tint: Theme.orange)
        }
        .aspectRatio(40/36, contentMode: .fit)
        .accessibilityHidden(true)
    }

    static func draw(_ context: inout GraphicsContext, tint: Color) {
        func triangle(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Path {
            Path { path in
                path.move(to: a)
                path.addLine(to: b)
                path.addLine(to: c)
                path.closeSubpath()
            }
        }
        let tail = CGPoint(x: 1, y: 33)
        let fold = CGPoint(x: 19, y: 16)
        let beak = CGPoint(x: 40, y: 7)
        context.fill(triangle(tail, fold, beak), with: .color(tint))
        context.fill(triangle(.init(x: 0, y: 0), fold, beak), with: .color(tint))
        let underside = triangle(tail, beak, .init(x: 23, y: 24))
        context.fill(underside, with: .color(tint))
        context.fill(underside, with: .color(.black.opacity(0.22)))
    }
}

/// A small, resolution-independent landscape for workspace and empty views.
struct FlightIllustration: View {
    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 360, y: size.height / 128)
            let sun = CGRect(x: 223, y: 24, width: 80, height: 80)
            context.fill(Path(ellipseIn: sun), with: .linearGradient(
                Gradient(colors: [Theme.orange, Theme.orange.opacity(0.58)]),
                startPoint: .init(x: 263, y: 24), endPoint: .init(x: 263, y: 104)))
            // Offset each contour slightly so the ridgelines converge in the distance.
            for layer in 0..<3 {
                for line in 0...9 {
                    let t = CGFloat(line)
                    var path = Path()
                    for x in stride(from: 0, through: 360, by: 2) {
                        let u = CGFloat(x)
                        let y: CGFloat
                        switch layer {
                        case 0: y = 83 + 13 * cos(u / 38 + 0.4 + t / 44) + 6 * sin(u / 21) + t * 3
                        case 1: y = 98 + 11 * cos(u / 40 + 2 + t / 26) + 5 * sin(u / 23) + t * 3
                        default: y = 114 + 12 * cos(u / 57 - 1 + t / 31) + t * 3
                        }
                        let point = CGPoint(x: u, y: y)
                        if x == 0 { path.move(to: point) } else { path.addLine(to: point) }
                    }
                    if line == 0 {
                        var base = path
                        base.addLine(to: .init(x: 360, y: 150))
                        base.addLine(to: .init(x: 0, y: 150))
                        context.fill(base, with: .color(Theme.canvas))
                    }
                    context.stroke(path, with: .color(Theme.ink.opacity(0.18 + Double(layer) * 0.08)), lineWidth: 0.65)
                }
            }
            let birds: [(CGFloat, CGFloat, CGFloat, Double)] = [
                (44, 70, 6, -10), (65, 58, 8, 8), (78, 69, 5, -15), (89, 48, 9, 23),
                (108, 56, 12, 9), (120, 36, 8, -12), (140, 46, 15, 14), (158, 23, 10, -8),
                (160, 59, 8, 20), (183, 34, 25, 8), (211, 14, 13, 5), (217, 52, 9, -9),
                (248, 44, 16, 15), (278, 17, 8, -4), (310, 34, 6, 15)
            ]
            for (x, y, width, angle) in birds {
                var bird = context
                bird.translateBy(x: x, y: y)
                bird.rotate(by: .degrees(angle))
                bird.scaleBy(x: width / 40, y: width / 40)
                SwiftMark.draw(&bird, tint: Theme.ink)
            }
        }
        .aspectRatio(360/128, contentMode: .fit)
        .mask {
            LinearGradient(colors: [.clear, .black, .black, .black, .clear], startPoint: .leading, endPoint: .trailing)
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.8), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct AgentBadge: View {
    let agent: AgentKind
    var size: CGFloat = 22

    // Load the original full-color PNGs once. These are loose SwiftPM
    // resources, not template symbols or entries in an asset catalog.
    private static let logos = Dictionary(uniqueKeysWithValues: AgentKind.allCases.compactMap { agent -> (AgentKind, NSImage)? in
        let bundle = Bundle.main.url(forResource: "BoidApp_BoidApp", withExtension: "bundle")
            .flatMap(Bundle.init(url:)) ?? Bundle.module
        guard let url = bundle.url(forResource: agent.rawValue, withExtension: "png"),
              let image = NSImage(contentsOf: url) else { return nil }
        return (agent, image)
    })

    var body: some View {
        if let image = Self.logos[agent] {
            Image(nsImage: image)
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size, height: size)
                .accessibilityLabel(Text(verbatim: agent.displayName))
                .help(Text(verbatim: agent.displayName))
        }
    }
}

extension SessionStatus {
    var color: Color {
        switch self {
        case .pending, .cancelled: return Theme.muted
        case .running: return Theme.blue
        case .waitingHuman: return Theme.gold
        case .done: return Theme.green
        case .failed: return Theme.red
        }
    }

    var symbol: String {
        switch self {
        case .pending: return "clock"
        case .running: return "waveform"
        case .waitingHuman: return "hand.raised.fill"
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.circle.fill"
        case .cancelled: return "stop.circle"
        }
    }
}

struct StatusLabel: View {
    let status: SessionStatus

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: status.symbol)
            Text(status.label)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(status.color)
        .fixedSize()
    }
}
#endif
