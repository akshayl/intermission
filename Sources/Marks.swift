import Foundation
import SwiftUI

// The agent's own state, left of a row's icon. A flat disc of dots on a 28-point grid:
// while Claude works its dots twinkle gently in blue; when it's ready the disc is still
// and grey; when it needs the user only the outer ring stays, orange, blinking once
// every two seconds.
enum Halftone {
    struct Point: Equatable { let x, y, d, n: Double }
    struct Dot: Equatable { let x, y, r, alpha: Double }

    // Hexagonally packed dots inside a 10.6-point radius, centred in 28.
    static let points: [Point] = {
        var points: [Point] = []
        let spacing = 2.75, radius = 10.6
        for j in -5...5 {
            for i in -6...6 {
                let x = Double(i) * spacing + (j & 1 != 0 ? spacing / 2 : 0)
                let y = Double(j) * spacing * 0.866
                let d = (x * x + y * y).squareRoot()
                if d <= radius { points.append(Point(x: 14 + x, y: 14 + y, d: d, n: d / radius)) }
            }
        }
        return points
    }()

    static func frac(_ x: Double) -> Double { x - floor(x) }
    // One calm breath every p seconds: 0 at t = 0, 1 at t = p/2.
    static func breathe(_ t: Double, _ p: Double) -> Double { 0.5 - 0.5 * cos(2 * Double.pi * t / p) }
    static func hash(_ i: Double) -> Double { frac(sin(i * 91.17 + 7.3) * 43758.5453) }
    // Every dot 25% bigger than its base radius.
    static let dotScale = 1.25
    static func baseRadius(_ p: Point) -> Double { dotScale * (0.5 + 0.62 * (1 - p.n * p.n)) }

    // Thinking: each dot brightens on its own slow breath (2.2–3.8 s).
    static func thinking(_ t: Double) -> [Dot] {
        points.enumerated().map { index, p in
            let i = Double(index)
            let period = 2.2 + 1.6 * hash(i)
            let v = pow(breathe(t + hash(i + 50) * period, period), 6)
            return Dot(x: p.x, y: p.y, r: baseRadius(p) * 0.72 + dotScale * 0.72 * v, alpha: 0.3 + 0.7 * v)
        }
    }

    // Ready: the whole disc, still, a little lighter towards the edge.
    static let ready: [Dot] = points.map { p in
        Dot(x: p.x, y: p.y, r: baseRadius(p) * 0.95, alpha: 0.5 + 0.45 * (1 - p.n))
    }

    // Needs you: the outer ring only, centre empty; one blink every 2 s,
    // then it holds steady.
    static func needsYou(_ t: Double) -> [Dot] {
        let f = frac(t / 2)
        let dip = f < 0.4 ? sin(Double.pi * f / 0.4) : 0
        return points.filter { $0.n > 0.72 }.map { Dot(x: $0.x, y: $0.y, r: dotScale * 1.05, alpha: 1 - 0.8 * dip) }
    }
}

// The mark styles, chosen in Settings → Status: the halftone disc above, a shape morph
// after Material 3 Expressive's, and a waveform. Same colours and 28-point column.
enum MarkStyle: String, CaseIterable {
    case halftone, m3, waveform

    // The dots, unless the app's defaults name another (Settings → Status).
    static var current: MarkStyle {
        get { MarkStyleStore.shared.style }
        set { MarkStyleStore.shared.style = newValue }
    }

    static func stored(in defaults: UserDefaults) -> MarkStyle {
        defaults.string(forKey: MarkStyleStore.key).flatMap(MarkStyle.init(rawValue:)) ?? .halftone  // Dots by default
    }
}

// The chosen mark style, kept in the app's defaults and watched by every mark, so a
// change in Settings → Status shows at once.
final class MarkStyleStore: ObservableObject, @unchecked Sendable {
    static let key = "MarkStyle"
    static let shared = MarkStyleStore()
    private let defaults: UserDefaults
    @Published var style: MarkStyle {
        didSet { defaults.set(style.rawValue, forKey: MarkStyleStore.key) }
    }
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        style = MarkStyle.stored(in: defaults)
    }
}

// One mark as plain drawing instructions, in the 28-point square.
enum MarkPrimitive: Equatable {
    case disc(x: Double, y: Double, r: Double, alpha: Double)
    case fill([CGPoint], alpha: Double)
    case stroke([CGPoint], width: Double, alpha: Double)

    var numbers: [Double] {
        switch self {
        case .disc(let x, let y, let r, let a): return [x, y, r, a]
        case .fill(let points, let a): return points.flatMap { [Double($0.x), Double($0.y)] } + [a]
        case .stroke(let points, let w, let a): return points.flatMap { [Double($0.x), Double($0.y)] } + [w, a]
        }
    }
}

enum MorphMark {
    static let shapes: [(Double, Double)] = [(8, 0.09), (4, 0.2), (12, 0.065), (5, 0.14), (2, 0.13), (6, 0.11), (9, 0.08)]
    // Every state's lobes 1.5× the base shape's depth; same motion and timing.
    static let thinkingDepth = 1.5
    static func ease(_ x: Double) -> Double { x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2 }
    static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }

    static func shape(_ n1: Double, _ a1: Double, _ n2: Double, _ a2: Double, _ e: Double, _ rot: Double, _ radius: Double) -> [CGPoint] {
        (0...96).map { i in
            let th = Double(i) / 96 * 2 * Double.pi
            let r1 = radius * (1 + a1 * cos(n1 * th)) / (1 + a1), r2 = radius * (1 + a2 * cos(n2 * th)) / (1 + a2)
            let r = r1 + (r2 - r1) * e
            return CGPoint(x: 14 + r * cos(th + rot), y: 14 + r * sin(th + rot))
        }
    }

    static func marks(_ kind: AgentSpinner.Kind, t: Double) -> [MarkPrimitive] {
        var out: [MarkPrimitive] = [.disc(x: 14, y: 14, r: 11.2, alpha: 0.13)]
        switch kind {
        case .thinking:
            let period = 1.15, k = Int(floor(t / period)), f = Halftone.frac(t / period), e = ease(clamp((f - 0.12) / 0.72))
            let n = shapes.count, a = shapes[((k % n) + n) % n], b = shapes[(((k + 1) % n) + n) % n]
            let (aDepth, bDepth) = (a.1 * thinkingDepth, b.1 * thinkingDepth)
            out.append(.fill(shape(a.0, aDepth, b.0, bDepth, e, t * 0.55 + (Double(k) + e) * 0.9, 8.2), alpha: 1))
        case .ready:
            out.append(.fill(shape(8, 0.09 * thinkingDepth, 8, 0.09 * thinkingDepth, 0, -Double.pi / 2, 8), alpha: 0.9))
        case .needsYou:
            out.append(.fill(shape(12, 0.07 * thinkingDepth, 12, 0.07 * thinkingDepth, 0, t * 0.45, 7.2 + 1.3 * Halftone.breathe(t, 1.6)), alpha: 1))
        }
        return out
    }
}

enum WaveMark {
    // The thinking wave's amplitude, the needs-you blip's height, and one line width
    // for every state.
    static let waveAmplitude = 4.0
    static let blipHeight = 6.0
    static let lineWidth = 2.2

    static func marks(_ kind: AgentSpinner.Kind, t: Double) -> [MarkPrimitive] {
        let points: [CGPoint] = (0...40).map { i in
            let x = 4.5 + 19 * Double(i) / 40, u = (x - 4.5) / 19
            var y = 14.0
            if kind == .thinking {
                y += pow(sin(Double.pi * u), 1.5) * waveAmplitude * (0.8 + 0.2 * sin(t * 1.3)) * sin(x * 0.62 - t * 2 * Double.pi / 1.4)
            }
            if kind == .needsYou {
                let f = Halftone.frac(t / 1.6), h = f < 0.38 ? sin(Double.pi * f / 0.38) : 0
                y -= blipHeight * h * exp(-((x - 14) * (x - 14)) / 5)
            }
            return CGPoint(x: x, y: y)
        }
        return [.stroke(points, width: lineWidth, alpha: kind == .ready ? 0.82 : 1)]
    }
}

struct AgentSpinner: View {
    enum Kind: Equatable { case thinking, ready, needsYou }
    let kind: Kind
    // Moves only while the menu is on screen; a still frame otherwise.
    var animating: Bool
    // A particular style (the Settings previews); otherwise the chosen one.
    var style: MarkStyle? = nil

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Redraw when Settings changes the style.
    @ObservedObject private var styles = MarkStyleStore.shared

    static let side: CGFloat = 28
    // One clock for every row, so they stay in step.
    static let epoch = Date()
    // Offscreen renders only: draw the instant this many seconds in.
    nonisolated(unsafe) static var renderSeconds: Double? = nil
    // The still frames, for Reduce Motion and a closed menu.
    static func stillSeconds(_ kind: Kind, style: MarkStyle = MarkStyle.current) -> Double {
        switch (kind, style) {
        case (.ready, _): return 0
        case (.thinking, .halftone): return 1.3
        case (.needsYou, .halftone): return 1.2
        case (.thinking, .m3): return 0.5
        case (.needsYou, .m3): return 0.8
        case (.thinking, .waveform): return 0.4
        case (.needsYou, .waveform): return 0.28
        }
    }

    static func dots(_ kind: Kind, t: Double) -> [Halftone.Dot] {
        switch kind {
        case .thinking: return Halftone.thinking(t)
        case .ready: return Halftone.ready
        case .needsYou: return Halftone.needsYou(t)
        }
    }

    static func marks(_ kind: Kind, t: Double, style: MarkStyle = MarkStyle.current) -> [MarkPrimitive] {
        switch style {
        case .halftone: return dots(kind, t: t).map { .disc(x: $0.x, y: $0.y, r: $0.r, alpha: $0.alpha) }
        case .m3: return MorphMark.marks(kind, t: t)
        case .waveform: return WaveMark.marks(kind, t: t)
        }
    }

    // The colours: light, then dark.
    static func colour(_ kind: Kind, dark: Bool) -> (red: Double, green: Double, blue: Double) {
        let hex: UInt32
        switch kind {
        case .thinking: hex = dark ? 0x7AB0E0 : 0x2F6DA0
        case .ready: hex = dark ? 0xA3A3AB : 0x4A4A50
        case .needsYou: hex = dark ? 0xEE8A3E : 0xC25A0A
        }
        return (Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
    }

    var body: some View {
        let moving = animating && !reduceMotion && kind != .ready
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !moving)) { context in
            let t = AgentSpinner.renderSeconds
                ?? (moving ? context.date.timeIntervalSince(AgentSpinner.epoch) : AgentSpinner.stillSeconds(kind, style: style ?? MarkStyle.current))
            Canvas { graphics, _ in draw(graphics, t: kind == .ready ? 0 : t) }
        }
        .frame(width: AgentSpinner.side, height: AgentSpinner.side)
    }

    private func draw(_ graphics: GraphicsContext, t: Double) {
        let c = AgentSpinner.colour(kind, dark: scheme == .dark)
        let ink = Color(red: c.red, green: c.green, blue: c.blue)
        let scale = Double(AgentSpinner.side) / 28
        func shade(_ alpha: Double) -> GraphicsContext.Shading { .color(ink.opacity(min(1, max(0, alpha)))) }
        func path(_ points: [CGPoint], closed: Bool) -> Path {
            var path = Path()
            path.addLines(points.map { CGPoint(x: $0.x * scale, y: $0.y * scale) })
            if closed { path.closeSubpath() }
            return path
        }
        for mark in AgentSpinner.marks(kind, t: t, style: style ?? MarkStyle.current) {
            switch mark {
            case .disc(let x, let y, let r, let alpha):
                guard r > 0 else { continue }
                let rr = r * scale
                graphics.fill(Path(ellipseIn: CGRect(x: x * scale - rr, y: y * scale - rr, width: rr * 2, height: rr * 2)), with: shade(alpha))
            case .fill(let points, let alpha):
                graphics.fill(path(points, closed: true), with: shade(alpha))
            case .stroke(let points, let width, let alpha):
                graphics.stroke(path(points, closed: false), with: shade(alpha),
                                style: StrokeStyle(lineWidth: width * scale, lineCap: .round, lineJoin: .round))
            }
        }
    }
}
