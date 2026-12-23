#if LAA_BUILD
import LAAKit
import SwiftUI

// MARK: - Connecting, drawn by hand
//
// Reference: 2133924690595135842, read frame by frame. A figure on a crayon patch looks around for
// others: four dashed outlines stand about it, a dotted line lights up towards one of them, a pen
// goes round it once, it stays a moment and is rubbed out from where it began. The line itself is
// redrawn eight times a second, so it never stands quite still.
//
// Here the figure is the employee being called and the outlines are what the call opens: the line,
// the microphone, the speaker and the chat. The scene lasts only as long as the connection takes.

enum LAACallSketchModel {
    /// Seconds. The reference takes 1.75 s per outline; a call usually connects in two or three, so
    /// the next one starts while the last is still standing.
    static let interval = 0.9
    static let draw = 0.45
    static let hold = 0.75
    static let erase = 0.35
    static let redrawsPerSecond = 8.0

    struct Pen: Equatable {
        /// The part of the outline that is inked, as fractions of its length.
        var from: Double
        var to: Double
        /// `0…1`: small strokes inside, set down after the outline closes.
        var detail: Double
        /// `0…1`: how far the dotted line has lit up.
        var reach: Double
        var isInked: Bool { to > from }
    }

    static let order = [0, 1, 3, 2]

    static func pen(for item: Int, at time: Double) -> Pen {
        guard let turn = order.firstIndex(of: item), time >= 0 else { return Pen(from: 0, to: 0, detail: 0, reach: 0) }
        let cycle = interval * Double(order.count)
        let t = (time - interval * Double(turn)).truncatingRemainder(dividingBy: cycle)
        guard time >= interval * Double(turn), t >= 0 else { return Pen(from: 0, to: 0, detail: 0, reach: 0) }
        let out = draw + hold
        return Pen(from: ease((t - out) / erase),
                   to: ease((t - 0.1) / draw),
                   detail: clamp((t - 0.1 - draw) / 0.14) * (1 - clamp((t - out) / 0.12)),
                   reach: clamp(t / 0.22) * (1 - clamp((t - out) / erase)))
    }

    /// Where the figure leans: towards the outline being drawn.
    static func lean(at time: Double) -> CGSize {
        guard time > 0 else { return .zero }
        var sum = CGSize.zero
        for (index, slot) in slots.enumerated() {
            let pen = pen(for: index, at: time)
            let weight = pen.reach * (1 - pen.detail * 0.5)
            sum.width += slot.centre.x * weight
            sum.height += slot.centre.y * weight
        }
        return sum
    }

    struct Slot { let centre: CGPoint; let degrees: Double }
    /// Relative to the figure's centre, as shares of the scene's half width and half height.
    static let slots = [
        Slot(centre: CGPoint(x: -0.72, y: -0.66), degrees: -7),
        Slot(centre: CGPoint(x: 0.72, y: -0.70), degrees: 8),
        Slot(centre: CGPoint(x: -0.80, y: 0.36), degrees: -11),
        Slot(centre: CGPoint(x: 0.80, y: 0.38), degrees: 10),
    ]

    private static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
    private static func ease(_ x: Double) -> Double { let t = clamp(x); return t * t * (3 - 2 * t) }

    /// A small, repeatable displacement along a line: two slow waves whose phase jumps with `redraw`.
    static func wobble(_ s: Double, line: Int, redraw: Int) -> CGVector {
        let seed = Double((line &* 73 &+ (redraw % 4) &* 31) % 97)
        return CGVector(dx: 0.8 * sin(s * 2.3 + seed * 1.7) + 0.2 * sin(s * 6.1 + seed * 2.9),
                        dy: 0.8 * sin(s * 2.0 + seed * 2.3) + 0.2 * sin(s * 5.3 + seed * 0.7))
    }
}

/// Outlines in a 100-point square, sampled once by arc length so a pen can follow them.
private struct LAACallSketchOutline {
    let outline: [CGPoint]
    let details: [[CGPoint]]

    init(_ outline: (inout Path) -> Void, details: [(inout Path) -> Void]) {
        self.outline = Self.sample(outline, 72)
        self.details = details.map { Self.sample($0, 18) }
    }

    private static func sample(_ build: (inout Path) -> Void, _ count: Int) -> [CGPoint] {
        var path = Path()
        build(&path)
        let first = path.trimmedPath(from: 0, to: 0.0001).currentPoint ?? .zero
        return [first] + (1...count).compactMap { path.trimmedPath(from: 0, to: Double($0) / Double(count)).currentPoint }
    }

    static let all: [LAACallSketchOutline] = [
        // The line: a receiver.
        .init({ p in
            p.move(to: .init(x: 22, y: 12))
            p.addCurve(to: .init(x: 41, y: 24), control1: .init(x: 31, y: 8), control2: .init(x: 37, y: 14))
            p.addCurve(to: .init(x: 34, y: 43), control1: .init(x: 45, y: 34), control2: .init(x: 38, y: 38))
            p.addCurve(to: .init(x: 58, y: 67), control1: .init(x: 39, y: 54), control2: .init(x: 47, y: 62))
            p.addCurve(to: .init(x: 79, y: 62), control1: .init(x: 63, y: 60), control2: .init(x: 70, y: 57))
            p.addCurve(to: .init(x: 88, y: 83), control1: .init(x: 90, y: 68), control2: .init(x: 95, y: 74))
            p.addCurve(to: .init(x: 43, y: 80), control1: .init(x: 78, y: 95), control2: .init(x: 60, y: 92))
            p.addCurve(to: .init(x: 12, y: 27), control1: .init(x: 24, y: 65), control2: .init(x: 11, y: 45))
            p.addCurve(to: .init(x: 22, y: 12), control1: .init(x: 13, y: 19), control2: .init(x: 17, y: 14))
        }, details: [
            { $0.move(to: .init(x: 58, y: 34)); $0.addQuadCurve(to: .init(x: 68, y: 45), control: .init(x: 66, y: 37)) },
            { $0.move(to: .init(x: 62, y: 18)); $0.addQuadCurve(to: .init(x: 84, y: 42), control: .init(x: 81, y: 23)) },
        ]),
        // The microphone.
        .init({ p in
            p.move(to: .init(x: 50, y: 8))
            p.addCurve(to: .init(x: 68, y: 30), control1: .init(x: 63, y: 8), control2: .init(x: 68, y: 17))
            p.addLine(to: .init(x: 68, y: 44))
            p.addCurve(to: .init(x: 50, y: 64), control1: .init(x: 68, y: 57), control2: .init(x: 61, y: 64))
            p.addCurve(to: .init(x: 32, y: 44), control1: .init(x: 39, y: 64), control2: .init(x: 32, y: 57))
            p.addLine(to: .init(x: 32, y: 30))
            p.addCurve(to: .init(x: 50, y: 8), control1: .init(x: 32, y: 17), control2: .init(x: 37, y: 8))
        }, details: [
            { $0.move(to: .init(x: 19, y: 46)); $0.addCurve(to: .init(x: 81, y: 46), control1: .init(x: 23, y: 90), control2: .init(x: 77, y: 90)) },
            { $0.move(to: .init(x: 50, y: 80)); $0.addLine(to: .init(x: 50, y: 95)) },
        ]),
        // The chat.
        .init({ p in
            p.move(to: .init(x: 24, y: 16))
            p.addLine(to: .init(x: 76, y: 16))
            p.addCurve(to: .init(x: 92, y: 34), control1: .init(x: 88, y: 16), control2: .init(x: 92, y: 22))
            p.addLine(to: .init(x: 92, y: 54))
            p.addCurve(to: .init(x: 76, y: 72), control1: .init(x: 92, y: 66), control2: .init(x: 86, y: 72))
            p.addLine(to: .init(x: 48, y: 72))
            p.addLine(to: .init(x: 29, y: 90))
            p.addLine(to: .init(x: 30, y: 72))
            p.addCurve(to: .init(x: 8, y: 54), control1: .init(x: 13, y: 72), control2: .init(x: 8, y: 66))
            p.addLine(to: .init(x: 8, y: 34))
            p.addCurve(to: .init(x: 24, y: 16), control1: .init(x: 8, y: 22), control2: .init(x: 13, y: 16))
        }, details: [
            { $0.move(to: .init(x: 28, y: 37)); $0.addLine(to: .init(x: 72, y: 37)) },
            { $0.move(to: .init(x: 28, y: 52)); $0.addLine(to: .init(x: 56, y: 52)) },
        ]),
        // The speaker.
        .init({ p in
            p.move(to: .init(x: 14, y: 38))
            p.addLine(to: .init(x: 32, y: 38))
            p.addLine(to: .init(x: 55, y: 17))
            p.addLine(to: .init(x: 55, y: 83))
            p.addLine(to: .init(x: 32, y: 62))
            p.addLine(to: .init(x: 14, y: 62))
            p.addLine(to: .init(x: 14, y: 38))
        }, details: [
            { $0.move(to: .init(x: 67, y: 36)); $0.addQuadCurve(to: .init(x: 67, y: 64), control: .init(x: 78, y: 50)) },
            { $0.move(to: .init(x: 78, y: 23)); $0.addQuadCurve(to: .init(x: 78, y: 77), control: .init(x: 98, y: 50)) },
        ]),
    ]
}

/// The drawing at one moment. Everything around and behind the figure, never over it.
struct LAACallSketchFrame: View {
    /// Seconds since connecting began; `nil` is the finished, motionless drawing for Reduce Motion.
    let time: Double?
    let line: Color
    let mark: Color
    let crayon: Color
    let paper: Color

    private typealias Model = LAACallSketchModel

    var body: some View {
        Canvas { context, size in
            let centre = CGPoint(x: size.width / 2, y: size.height / 2)
            let redraw = time.map { Int(max(0, $0) * Model.redrawsPerSecond) } ?? 0
            patch(in: &context, centre: centre, radius: min(size.width, size.height) * 0.335, redraw: redraw)
            for index in Model.slots.indices {
                let slot = Model.slots[index]
                let place = CGPoint(x: centre.x + slot.centre.x * size.width / 2, y: centre.y + slot.centre.y * size.height / 2)
                let pen = time.map { Model.pen(for: index, at: $0) } ?? Model.Pen(from: 0, to: 1, detail: 1, reach: 1)
                dots(in: &context, from: centre, to: place, clear: min(size.width, size.height) * 0.40, reach: pen.reach)
                outline(index, in: &context, at: place, degrees: slot.degrees, pen: pen, redraw: redraw)
            }
        }
        .accessibilityHidden(true)
    }

    /// A patch rubbed in with the side of a crayon: one stroke to and fro, its turns left ragged.
    private func patch(in context: inout GraphicsContext, centre: CGPoint, radius: CGFloat, redraw: Int) {
        var path = Path()
        let rows = 25
        for row in 0...rows {
            let v = 2 * CGFloat(row) / CGFloat(rows) - 1
            let half = radius * (1 - v * v).squareRoot() * (1 + 0.05 * sin(5 * v + 0.6))
            let jitter = Model.wobble(Double(row) * 0.9, line: 11, redraw: redraw / 2)
            let side: CGFloat = row.isMultiple(of: 2) ? 1 : -1
            let point = CGPoint(x: side * (half + 3.4 * jitter.dx), y: v * radius * 1.02 + 0.8 * jitter.dy)
            if row == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        let placed = path.applying(CGAffineTransform(translationX: centre.x + radius * 0.12, y: centre.y + radius * 0.10).rotated(by: -0.42))
        context.stroke(placed, with: .color(crayon), style: StrokeStyle(lineWidth: radius * 0.13, lineCap: .round, lineJoin: .round))
    }

    private func dots(in context: inout GraphicsContext, from: CGPoint, to: CGPoint, clear: CGFloat, reach: Double) {
        let dx = to.x - from.x, dy = to.y - from.y
        let length = (dx * dx + dy * dy).squareRoot()
        let start = clear, end = length - 40
        let count = 4
        guard end > start, length > 0 else { return }
        for index in 0..<count {
            let share = Double(index) / Double(count - 1)
            let distance = start + (end - start) * share
            let lit = min(1, max(0, reach * Double(count) - Double(index)))
            let radius = 1.6 + 0.6 * lit
            let point = CGPoint(x: from.x + dx / length * distance, y: from.y + dy / length * distance)
            context.fill(Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius)),
                         with: .color(line.opacity(0.3 + 0.7 * lit)))
        }
    }

    private func outline(_ index: Int, in context: inout GraphicsContext, at place: CGPoint, degrees: Double, pen: Model.Pen, redraw: Int) {
        let sketch = LAACallSketchOutline.all[index]
        let scale: CGFloat = 0.70
        let transform = CGAffineTransform(translationX: place.x, y: place.y).rotated(by: degrees * .pi / 180)
            .scaledBy(x: scale, y: scale).translatedBy(x: -50, y: -50)
        func stroke(_ points: [CGPoint], id: Int, redraw: Int, from: Double = 0, to: Double = 1, span: Double = 6) -> Path {
            let last = Double(points.count - 1)
            let range = points.indices.filter { Double($0) / last >= from && Double($0) / last <= to }
            return Path { path in
                for i in range {
                    // Fading the wobble out at both ends keeps a closed outline closed.
                    let share = Double(i) / last
                    let loose = min(1, min(share, 1 - share) * 12)
                    let push = Model.wobble(share * span, line: id, redraw: redraw)
                    let point = CGPoint(x: points[i].x + 1.4 * loose * push.dx, y: points[i].y + 1.4 * loose * push.dy)
                    if i == range.first { path.move(to: point) } else { path.addLine(to: point) }
                }
            }.applying(transform)
        }
        if pen.isInked {
            context.fill(stroke(sketch.outline, id: index, redraw: redraw), with: .color(paper.opacity(min(1, 3 * pen.to) * (1 - pen.from))))
        }
        // The dashed place holder stands still; only ink is alive.
        context.stroke(stroke(sketch.outline, id: index, redraw: 0), with: .color(line.opacity(0.42)),
                       style: StrokeStyle(lineWidth: LAAStroke.icon, lineCap: .round, lineJoin: .round, dash: [5, 5]))
        guard pen.isInked else { return }
        let ink = StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round)
        context.stroke(stroke(sketch.outline, id: index, redraw: redraw, from: pen.from, to: pen.to), with: .color(line), style: ink)
        for (offset, detail) in sketch.details.enumerated() {
            let share = min(1, max(0, pen.detail * Double(sketch.details.count) - Double(offset)))
            guard share > 0 else { continue }
            context.stroke(stroke(detail, id: 20 + index * 4 + offset, redraw: redraw, to: share, span: 1.4), with: .color(offset == 0 ? line : mark), style: ink)
        }
    }
}

/// The employee inside the drawing while the call connects. The figure is the same view throughout,
/// so it grows out of the picture into the call when the line opens.
struct LAACallSketchScene<Figure: View>: View {
    let connecting: Bool
    let height: CGFloat
    @ViewBuilder let figure: Figure

    @Environment(\.laaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var appActivity = LAAAppActivity.shared
    @State private var began = Date()

    static var figureScale: CGFloat { 0.60 }
    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    static func shouldAnimate(
        connecting: Bool,
        reduceMotion: Bool,
        scenePhase: ScenePhase,
        visibleActive: Bool
    ) -> Bool {
        connecting && !reduceMotion && scenePhase == .active && visibleActive
    }

    var body: some View {
        let animating = Self.shouldAnimate(
            connecting: connecting,
            reduceMotion: reduceMotion,
            scenePhase: scenePhase,
            visibleActive: appActivity.isVisibleActive
        )
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animating)) { context in
            let time = max(0, context.date.timeIntervalSince(began))
            let lean = connecting && !reduceMotion ? LAACallSketchModel.lean(at: time) : .zero
            figure
                .scaleEffect(connecting ? Self.figureScale : 1)
                .rotationEffect(.degrees(3.2 * lean.width))
                .offset(x: 5 * lean.width, y: 4 * lean.height)
                .transaction(value: connecting) { if reduceMotion { $0.animation = nil } }
                .frame(maxWidth: .infinity)
                .background {
                    if connecting {
                        LAACallSketchFrame(time: reduceMotion ? nil : time, line: palette.accent, mark: palette.second, crayon: palette.accentFill, paper: palette.bg)
                            .transition(.opacity)
                    }
                }
        }
        .frame(height: height)
        .animation(LAAGlassMotion.crossFade(.soft, reduceMotion: reduceMotion), value: connecting)
        .onChange(of: connecting) { _, now in if now { began = Date() } }
    }
}
#endif
