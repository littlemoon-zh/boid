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

    static let canvas = color(0xFFFFFF, 0x191A1C)
    static let sidebar = color(0xF6F6F7, 0x202123)
    static let paper = color(0xFFFFFF, 0x26272B)
    static let panel = color(0xFAFAFB, 0x1D1E20)
    static let bubble = color(0xF2F3F5, 0x2B2C30)
    static let ink = color(0x292A2E, 0xEAEAEC)
    static let muted = color(0x68686B, 0xB2B2B7)
    static let line = color(0xE8E8EB, 0x353639)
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
                    .fill(selected ? Theme.orange.opacity(0.085) :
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
            .font(.system(size: 13, weight: .medium))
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
                .font(.system(size: 14))
                .frame(width: 30, height: 30)
        }
        .buttonStyle(QuietButton(selected: selected))
        .help(title)
    }
}

// Draw the static artwork into a bitmap once per appearance. SwiftUI Canvas
// requires a working Metal pipeline even for simple paths on virtual displays.
private func artwork(width: Int, height: Int, draw: (CGContext) -> Void) -> Image {
    let scale = 3
    guard let context = CGContext(data: nil, width: width * scale, height: height * scale, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        return Image(systemName: "paperplane.fill")
    }
    context.translateBy(x: 0, y: CGFloat(height * scale))
    context.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
    draw(context)
    guard let image = context.makeImage() else { return Image(systemName: "paperplane.fill") }
    return Image(decorative: image, scale: CGFloat(scale))
}

/// The two folds of a paper swift. The same shape appears in the flock.
struct SwiftMark: View {
    @Environment(\.colorScheme) private var scheme
    private static let light = mark(.light)
    private static let dark = mark(.dark)

    var body: some View {
        (scheme == .dark ? Self.dark : Self.light)
            .resizable().scaledToFit().accessibilityHidden(true)
    }

    private static func mark(_ scheme: ColorScheme) -> Image {
        var env = EnvironmentValues()
        env.colorScheme = scheme
        return artwork(width: 40, height: 36) { draw($0, tint: Theme.orange.resolve(in: env).cgColor) }
    }

    static func draw(_ context: CGContext, tint: CGColor) {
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
        context.setFillColor(tint)
        context.addPath(triangle(tail, fold, beak).cgPath)
        context.fillPath()
        context.addPath(triangle(.zero, fold, beak).cgPath)
        context.fillPath()
        let underside = triangle(tail, beak, .init(x: 23, y: 24)).cgPath
        context.addPath(underside)
        context.fillPath()
        context.setFillColor(gray: 0, alpha: 0.22)
        context.addPath(underside)
        context.fillPath()
    }
}

struct FlightIllustration: View {
    @Environment(\.colorScheme) private var scheme
    private static let light = landscape(.light)
    private static let dark = landscape(.dark)

    private static func landscape(_ scheme: ColorScheme) -> Image {
        var env = EnvironmentValues()
        env.colorScheme = scheme
        let ink = Theme.ink.resolve(in: env).cgColor
        let orange = Theme.orange.resolve(in: env).cgColor
        let background = Theme.canvas.resolve(in: env).cgColor
        return artwork(width: 360, height: 128) { context in
            let sun = CGRect(x: 223, y: 24, width: 80, height: 80)
            if let faded = orange.copy(alpha: 0.58),
               let gradient = CGGradient(colorsSpace: nil, colors: [orange, faded] as CFArray, locations: nil) {
                context.saveGState()
                context.addEllipse(in: sun)
                context.clip()
                context.drawLinearGradient(gradient, start: .init(x: 263, y: 24), end: .init(x: 263, y: 104), options: [])
                context.restoreGState()
            }
            context.setFillColor(background)
            context.setLineWidth(0.65)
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
                        context.addPath(base.cgPath)
                        context.fillPath()
                    }
                    context.setStrokeColor(ink.copy(alpha: 0.18 + CGFloat(layer) * 0.08) ?? ink)
                    context.addPath(path.cgPath)
                    context.strokePath()
                }
            }
            let birds: [(CGFloat, CGFloat, CGFloat, Double)] = [
                (44, 70, 6, -10), (65, 58, 8, 8), (78, 69, 5, -15), (89, 48, 9, 23),
                (108, 56, 12, 9), (120, 36, 8, -12), (140, 46, 15, 14), (158, 23, 10, -8),
                (160, 59, 8, 20), (183, 34, 25, 8), (211, 14, 13, 5), (217, 52, 9, -9),
                (248, 44, 16, 15), (278, 17, 8, -4), (310, 34, 6, 15)
            ]
            for (x, y, width, angle) in birds {
                context.saveGState()
                context.translateBy(x: x, y: y)
                context.rotate(by: CGFloat(angle) * .pi / 180)
                context.scaleBy(x: width / 40, y: width / 40)
                SwiftMark.draw(context, tint: ink)
                context.restoreGState()
            }
        }
    }

    var body: some View {
        (scheme == .dark ? Self.dark : Self.light)
            .resizable().scaledToFit()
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
        .font(.system(size: 12))
        .foregroundStyle(status.color)
        .fixedSize()
    }
}
#endif
