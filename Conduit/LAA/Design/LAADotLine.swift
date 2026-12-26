#if LAA_BUILD
import LAAKit
import SwiftUI

// Shared dot-line grammar of `component.roleFlow` (Work, Usage, Today): a 1.5pt line whose
// direction is told by one 6pt dot travelling along it. There are no arrowheads.

/// What a line means. Hortensia draws `forward`; the other two keep the grammar identical to Console.
enum LAADotLineRole: Equatable, Sendable {
    case forward
    case returning
    case canon

    var color: Color {
        switch self {
        case .forward: LAAColor.link
        case .returning: LAAColor.attention
        case .canon: LAAColor.decorativeTan
        }
    }

    var dash: [CGFloat] {
        self == .forward ? [] : [4, 4]
    }
}

/// One line of a flow. Routes that share a `step` move together, so parallel branches
/// overlap on their common stem, split at the fork and rejoin at the merge.
struct LAADotLineRoute {
    let path: Path
    let step: Int
    var role: LAADotLineRole = .forward

    /// A polyline of horizontal and vertical segments with every corner rounded.
    static func orthogonal(_ points: [CGPoint], radius: CGFloat = LAARadius.medium) -> Path {
        var path = Path()
        guard let first = points.first, let last = points.last, points.count > 1 else { return path }
        path.move(to: first)
        for index in points.indices.dropFirst().dropLast() {
            let corner = points[index]
            let next = points[index + 1]
            let before = distance(points[index - 1], corner) / 2
            let after = distance(corner, next) / 2
            path.addArc(tangent1End: corner, tangent2End: next, radius: min(radius, before, after))
        }
        path.addLine(to: last)
        return path
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        abs(a.x - b.x) + abs(a.y - b.y)
    }
}

/// Pure timing and gating of the dot, shared by every flow and by the tests.
enum LAADotLineMotion {
    struct Dot: Equatable, Sendable {
        /// Position along the path, 0...1.
        let progress: Double
        let opacity: Double
    }

    /// 2.1s of travel, then 0.42s hidden under the receiving tile.
    static let cycle: TimeInterval = 2.52
    static let travelShare = 5.0 / 6.0
    static let stagger: TimeInterval = 0.42
    static let fadeShare = 0.04
    static let frameInterval: TimeInterval = 1.0 / 30.0
    /// Where the dot rests when it does not move: past the middle, so it still points forward.
    static let resting = Dot(progress: 0.68, opacity: 1)

    /// The dot at a moment on the shared clock, or nil during the hidden rest.
    static func dot(at time: TimeInterval, step: Int) -> Dot? {
        let raw = ((time - stagger * Double(step)) / cycle).truncatingRemainder(dividingBy: 1)
        let phase = raw < 0 ? raw + 1 : raw
        guard phase < travelShare else { return nil }
        let opacity = min(1, phase / fadeShare, (travelShare - phase) / fadeShare)
        return Dot(progress: phase / travelShare, opacity: max(0, opacity))
    }

    static func shouldAnimate(
        isOnScreen: Bool,
        reduceMotion: Bool,
        lowPower: Bool,
        scenePhase: ScenePhase,
        visibleActive: Bool,
        tabActive: Bool
    ) -> Bool {
        isOnScreen && !reduceMotion && !lowPower && scenePhase == .active && visibleActive && tabActive
    }
}

/// Draws a flow's lines once and all of its dots on one paused-when-unseen timeline.
/// Place it behind the tiles: lines run a little way under them, so dots appear and vanish there.
struct LAADotLineLayer: View {
    nonisolated static let lineWidth: CGFloat = LAAStroke.icon
    nonisolated static let dotDiameter: CGFloat = 6
    /// How far a line runs under the tile at each end.
    nonisolated static let overlap: CGFloat = 4

    let routes: [LAADotLineRoute]
    /// Replaces the role colour for single-colour connectors.
    var color: Color? = nil

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaTabActive) private var tabActive
    @ObservedObject private var appActivity = LAAAppActivity.shared
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var isOnScreen = false

    private var animates: Bool {
        LAADotLineMotion.shouldAnimate(
            isOnScreen: isOnScreen,
            reduceMotion: systemReduceMotion || forceReduceMotion,
            lowPower: lowPower,
            scenePhase: scenePhase,
            visibleActive: appActivity.isVisibleActive,
            tabActive: tabActive
        )
    }

    var body: some View {
        let animates = animates
        let scale = LAAType.platformScale
        ZStack {
            Canvas { context, _ in
                for route in routes {
                    context.stroke(
                        route.path,
                        with: .color(color ?? route.role.color),
                        style: StrokeStyle(
                            lineWidth: Self.lineWidth * scale,
                            lineJoin: .round,
                            dash: route.role.dash.map { $0 * scale }
                        )
                    )
                }
            }
            TimelineView(.animation(minimumInterval: LAADotLineMotion.frameInterval, paused: !animates)) { timeline in
                let time = timeline.date.timeIntervalSinceReferenceDate
                Canvas { context, _ in
                    let radius = Self.dotDiameter * scale / 2
                    for route in routes {
                        let current = animates
                            ? LAADotLineMotion.dot(at: time, step: route.step)
                            : LAADotLineMotion.resting
                        guard let dot = current,
                              let point = route.path
                                .trimmedPath(from: 0, to: max(dot.progress, 0.001)).currentPoint else { continue }
                        var layer = context
                        layer.opacity = dot.opacity
                        layer.fill(
                            Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius,
                                                   width: radius * 2, height: radius * 2)),
                            with: .color(color ?? route.role.color)
                        )
                    }
                }
            }
        }
        .modifier(LAADotLineVisibility(isOnScreen: $isOnScreen))
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
            .receive(on: RunLoop.main)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Appearance is the baseline (flows outside a scroll view, and iOS 17); iOS 18 also reports
/// a flow that was scrolled away while its screen stayed open.
private struct LAADotLineVisibility: ViewModifier {
    @Binding var isOnScreen: Bool

    func body(content: Content) -> some View {
        let tracked = content
            .onAppear { isOnScreen = true }
            .onDisappear { isOnScreen = false }
        if #available(iOS 18.0, macOS 15.0, *) {
            tracked.onScrollVisibilityChange(threshold: 0.1) { visible in
                isOnScreen = visible
            }
        } else {
            tracked
        }
    }
}

/// A single straight line between two neighbours in a stack with zero spacing.
/// `length` is the visible gap in design points; the ends continue under both neighbours.
struct LAADotLineConnector: View {
    let axis: Axis
    let length: CGFloat
    var step: Int = 0
    var color: Color = LAAColor.link

    /// Cross-axis size, wide enough for the dot.
    nonisolated static let thickness: CGFloat = 8

    var body: some View {
        let scale = LAAType.platformScale
        let overlap = LAADotLineLayer.overlap * scale
        let span = length * scale + overlap * 2
        let thickness = Self.thickness * scale
        let horizontal = axis == .horizontal
        let end = horizontal ? CGPoint(x: span, y: thickness / 2) : CGPoint(x: thickness / 2, y: span)
        let start = horizontal ? CGPoint(x: 0, y: thickness / 2) : CGPoint(x: thickness / 2, y: 0)
        LAADotLineLayer(
            routes: [LAADotLineRoute(path: LAADotLineRoute.orthogonal([start, end]), step: step)],
            color: color
        )
        .frame(width: horizontal ? span : thickness, height: horizontal ? thickness : span)
        .padding(horizontal ? .horizontal : .vertical, -overlap)
        .zIndex(-1)
    }
}
#endif
