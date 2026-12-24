#if LAA_BUILD
import LAAKit
import SwiftUI

/// The 14 action glyphs that carry a single surgical micro-motion impulse.
enum LAAMotionActionKind: String, CaseIterable, Identifiable, Sendable {
    case call
    case search
    case new
    case refresh
    case close
    case filter
    case settings
    case fast
    case favorite
    case lock
    case share
    case back
    case next
    case send

    var id: String { rawValue }

    /// One-shot settle duration (`160–240ms`).
    var duration: TimeInterval {
        switch self {
        case .call: 0.22
        case .search: 0.18
        case .new: 0.18
        case .refresh: 0.24
        case .close: 0.16
        case .filter: 0.18
        case .settings: 0.22
        case .fast: 0.18
        case .favorite: 0.20
        case .lock: 0.20
        case .share: 0.20
        case .back: 0.16
        case .next: 0.16
        case .send: 0.20
        }
    }

    /// Stateful glyphs animate on committed state edges, never on tap.
    var isToggle: Bool {
        switch self {
        case .fast, .favorite, .lock: true
        default: false
        }
    }

    /// Only semantic navigation mirrors in RTL.
    var mirrorsInRTL: Bool {
        self == .back || self == .next
    }
}

enum LAAMotionActionDirection: Sendable {
    case engage
    case disengage
}

/// Resolved value `(kind, selected, open)`.
struct LAAMotionActionGlyph: Equatable, Hashable, Sendable {
    let kind: LAAMotionActionKind
    var selected: Bool = false
    var open: Bool = false
}

/// Resolver result: the resolved glyph plus its one-shot duration.
struct LAAMotionActionSpec: Equatable, Sendable {
    let kind: LAAMotionActionKind
    let selected: Bool
    let open: Bool

    var duration: TimeInterval { kind.duration }

    /// The Floralia glyph of this action. Signs (close, back, next, send, share, fast) have none and stay one colour.
    var flora: String? {
        switch kind {
        case .call, .search, .new, .refresh, .filter, .settings: kind.rawValue
        case .favorite: selected ? "favorite" : "favorite-off"
        case .lock: open ? "lock-open" : "lock"
        case .close, .fast, .share, .back, .next, .send: nil
        }
    }

    var glyph: LAAMotionActionGlyph { LAAMotionActionGlyph(kind: kind, selected: selected, open: open) }

    init(kind: LAAMotionActionKind, selected: Bool = false, open: Bool = false) {
        self.kind = kind
        self.selected = selected
        self.open = open
    }

    /// Pure resolver. Explicit enum wins (no string reinterpretation when an
    /// unrelated enum is supplied); otherwise the literal SF name is matched
    /// exactly. No substring matching.
    static func resolve(icon: LAAIcon?, systemName: String, sendContext: Bool = false) -> LAAMotionActionSpec? {
        if let icon {
            switch icon {
            case .call: return LAAMotionActionSpec(kind: .call)
            case .search: return LAAMotionActionSpec(kind: .search)
            case .new: return LAAMotionActionSpec(kind: .new)
            case .refresh: return LAAMotionActionSpec(kind: .refresh)
            case .close: return LAAMotionActionSpec(kind: .close)
            case .filter: return LAAMotionActionSpec(kind: .filter)
            case .settings: return LAAMotionActionSpec(kind: .settings)
            case .favorite: return LAAMotionActionSpec(kind: .favorite, selected: false)
            case .lock: return LAAMotionActionSpec(kind: .lock, open: false)
            case .share: return LAAMotionActionSpec(kind: .share)
            case .back: return LAAMotionActionSpec(kind: .back)
            case .send: return LAAMotionActionSpec(kind: .send)
            default: return nil
            }
        }
        switch systemName {
        case "phone", "phone.fill":
            return LAAMotionActionSpec(kind: .call)
        case "magnifyingglass":
            return LAAMotionActionSpec(kind: .search)
        case "plus":
            return LAAMotionActionSpec(kind: .new)
        case "arrow.clockwise":
            return LAAMotionActionSpec(kind: .refresh)
        case "xmark", "xmark.circle", "xmark.circle.fill":
            return LAAMotionActionSpec(kind: .close)
        case "slider.horizontal.3", "line.3.horizontal.decrease",
             "line.3.horizontal.decrease.circle", "line.3.horizontal.decrease.circle.fill":
            return LAAMotionActionSpec(kind: .filter)
        case "gear", "gearshape", "gearshape.fill":
            return LAAMotionActionSpec(kind: .settings)
        case "bolt":
            return LAAMotionActionSpec(kind: .fast, selected: false)
        case "bolt.fill":
            return LAAMotionActionSpec(kind: .fast, selected: true)
        case "star":
            return LAAMotionActionSpec(kind: .favorite, selected: false)
        case "star.fill":
            return LAAMotionActionSpec(kind: .favorite, selected: true)
        case "lock", "lock.fill":
            return LAAMotionActionSpec(kind: .lock, open: false)
        case "lock.open", "lock.open.fill":
            return LAAMotionActionSpec(kind: .lock, open: true)
        case "square.and.arrow.up", "square.and.arrow.up.fill":
            return LAAMotionActionSpec(kind: .share)
        case "chevron.left", "chevron.backward":
            return LAAMotionActionSpec(kind: .back)
        case "chevron.right", "chevron.forward":
            return LAAMotionActionSpec(kind: .next)
        case "paperplane", "paperplane.fill":
            return LAAMotionActionSpec(kind: .send)
        case "arrow.up":
            return sendContext ? LAAMotionActionSpec(kind: .send) : nil
        default:
            return nil
        }
    }
}

/// One-shot event captured by the icon. `serial` keys the detail view so a
/// fresh `@State p = 0` is created per impulse (no reset+animate coalescing).
struct LAAMotionActionEvent: Equatable, Sendable {
    let serial: Int
    let kind: LAAMotionActionKind
    let selected: Bool
    let open: Bool
    let direction: LAAMotionActionDirection
    let duration: TimeInterval
}

/// Solved cubic-bezier easing `(0.25, 0.9, 0.3, 1)` shared by the action
/// icons and the pre-rendered tab strips.
enum LAAMotionActionEasing {
    static let x1 = 0.25
    static let y1 = 0.9
    static let x2 = 0.3
    static let y2 = 1.0

    static func value(_ t: Double) -> Double {
        let x = min(max(t, 0), 1)
        if x <= 0 { return 0 }
        if x >= 1 { return 1 }
        var lo = 0.0
        var hi = 1.0
        for _ in 0..<16 {
            let mid = (lo + hi) / 2
            if sampleX(mid) < x { lo = mid } else { hi = mid }
        }
        return sampleY((lo + hi) / 2)
    }

    private static func sampleX(_ u: Double) -> Double {
        let v = 1 - u
        return 3 * v * v * u * x1 + 3 * v * u * u * x2 + u * u * u
    }

    private static func sampleY(_ u: Double) -> Double {
        let v = 1 - u
        return 3 * v * v * u * y1 + 3 * v * u * u * y2 + u * u * u
    }
}

/// Normalized 24×24 vector paths. `base` is invariant except for `fast`
/// (one joined bolt path whose lower tip interpolates); `detail` carries the
/// single animated sub-part. `animatableData` interpolates the moving vertex
/// for `fast` and `lock`; other details use built-in trim/offset/rotation/opacity.
struct LAAMotionActionShape: Shape {
    enum Part {
        case base
        case detail
    }

    let kind: LAAMotionActionKind
    let part: Part
    var progress: CGFloat = 1
    var open: Bool = false
    var direction: LAAMotionActionDirection = .engage

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let d = min(rect.width, rect.height)
        let s = d / 24
        func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.midX + (x - 12) * s, y: rect.midY + (y - 12) * s)
        }
        func O(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, in path: inout Path) {
            let origin = P(x - r, y - r)
            path.addEllipse(in: CGRect(x: origin.x, y: origin.y, width: 2 * r * s, height: 2 * r * s))
        }

        var p = Path()
        switch (kind, part) {
        case (.call, .base):
            p.move(to: P(5.5, 3.5))
            p.addLine(to: P(8, 3.5))
            p.addQuadCurve(to: P(9.1, 4.4), control: P(8.8, 3.5))
            p.addLine(to: P(10.4, 8))
            p.addQuadCurve(to: P(10.05, 9.3), control: P(10.65, 8.7))
            p.addLine(to: P(8.25, 11.1))
            p.addCurve(to: P(12.9, 15.75), control1: P(9.35, 13.15), control2: P(10.85, 14.65))
            p.addLine(to: P(14.7, 13.95))
            p.addQuadCurve(to: P(16, 13.6), control: P(15.3, 13.35))
            p.addLine(to: P(19.6, 14.9))
            p.addQuadCurve(to: P(20.5, 16), control: P(20.5, 15.2))
            p.addLine(to: P(20.5, 18.5))
            p.addQuadCurve(to: P(18.5, 20.5), control: P(20.5, 20.5))
            p.addCurve(to: P(3.5, 5.5), control1: P(11, 20.5), control2: P(3.5, 13))
            p.addQuadCurve(to: P(5.5, 3.5), control: P(3.5, 3.5))
            p.closeSubpath()
        case (.call, .detail):
            p.move(to: P(14, 4))
            p.addCurve(to: P(20, 10), control1: P(17.15, 4.4), control2: P(19.6, 6.85))

        case (.search, .base):
            O(10.5, 10.5, 7, in: &p)
        case (.search, .detail):
            p.move(to: P(15.449747, 15.449747))
            p.addLine(to: P(20.5, 20.5))

        case (.new, .base):
            p.move(to: P(4, 12))
            p.addLine(to: P(20, 12))
        case (.new, .detail):
            p.move(to: P(12, 4))
            p.addLine(to: P(12, 20))

        case (.refresh, .base):
            p.move(to: P(14, 8))
            p.addLine(to: P(19.5, 8))
            p.addLine(to: P(19.5, 3.5))
        case (.refresh, .detail):
            p.move(to: P(19.5, 8))
            p.addCurve(to: P(12, 3.5), control1: P(18.1, 5.3), control2: P(15.3, 3.5))
            p.addCurve(to: P(3.5, 12), control1: P(7.3056, 3.5), control2: P(3.5, 7.3056))
            p.addCurve(to: P(12, 20.5), control1: P(3.5, 16.6944), control2: P(7.3056, 20.5))
            p.addCurve(to: P(20.5, 12), control1: P(16.6944, 20.5), control2: P(20.5, 16.6944))

        case (.close, .base):
            p.move(to: P(5, 5))
            p.addLine(to: P(19, 19))
        case (.close, .detail):
            p.move(to: P(19, 5))
            p.addLine(to: P(5, 19))

        case (.filter, .base):
            p.move(to: P(3.5, 5.5))
            p.addLine(to: P(20.5, 5.5))
            p.move(to: P(9, 18.5))
            p.addLine(to: P(15, 18.5))
        case (.filter, .detail):
            p.move(to: P(6.25, 12))
            p.addLine(to: P(17.75, 12))

        case (.settings, .base):
            O(12, 12, 6.5, in: &p)
            O(12, 12, 2.25, in: &p)
        case (.settings, .detail):
            p.move(to: P(12, 3))
            p.addLine(to: P(12, 5.5))
            p.move(to: P(19.794229, 7.5))
            p.addLine(to: P(17.629165, 8.75))
            p.move(to: P(19.794229, 16.5))
            p.addLine(to: P(17.629165, 15.25))
            p.move(to: P(12, 21))
            p.addLine(to: P(12, 18.5))
            p.move(to: P(4.205771, 16.5))
            p.addLine(to: P(6.370835, 15.25))
            p.move(to: P(4.205771, 7.5))
            p.addLine(to: P(6.370835, 8.75))

        case (.fast, .base):
            let q = 1 - progress
            let tipX: CGFloat
            let tipY: CGFloat
            switch direction {
            case .engage:
                tipX = 10.25 + 0.75 * q
                tipY = 21 - 1.5 * q
            case .disengage:
                tipX = 10.25 - 0.5 * q
                tipY = 21 + 0.75 * q
            }
            p.move(to: P(13.75, 3))
            p.addLine(to: P(4.5, 13.25))
            p.addLine(to: P(10.75, 13.25))
            p.addLine(to: P(tipX, tipY))
            p.addLine(to: P(19.5, 10.75))
            p.addLine(to: P(13.25, 10.75))
            p.closeSubpath()
        case (.fast, .detail):
            break

        case (.favorite, .base), (.favorite, .detail):
            p.move(to: P(12, 3))
            p.addLine(to: P(14.8, 8.65))
            p.addLine(to: P(21, 9.55))
            p.addLine(to: P(16.5, 13.95))
            p.addLine(to: P(17.55, 20))
            p.addLine(to: P(12, 17.1))
            p.addLine(to: P(6.45, 20))
            p.addLine(to: P(7.5, 13.95))
            p.addLine(to: P(3, 9.55))
            p.addLine(to: P(9.2, 8.65))
            p.closeSubpath()

        case (.lock, .base):
            p.move(to: P(6.5, 10.5))
            p.addLine(to: P(17.5, 10.5))
            p.addQuadCurve(to: P(19.5, 12.5), control: P(19.5, 10.5))
            p.addLine(to: P(19.5, 18.5))
            p.addQuadCurve(to: P(17.5, 20.5), control: P(19.5, 20.5))
            p.addLine(to: P(6.5, 20.5))
            p.addQuadCurve(to: P(4.5, 18.5), control: P(4.5, 20.5))
            p.addLine(to: P(4.5, 12.5))
            p.addQuadCurve(to: P(6.5, 10.5), control: P(4.5, 10.5))
            p.closeSubpath()
            p.move(to: P(12, 14.5))
            p.addLine(to: P(12, 16.5))
        case (.lock, .detail):
            let legY = open ? 10.5 - 2.5 * progress : 8 + 2.5 * progress
            p.move(to: P(7.5, 10.5))
            p.addLine(to: P(7.5, 8))
            p.addCurve(to: P(12, 3.5), control1: P(7.5, 5.5147), control2: P(9.5147, 3.5))
            p.addCurve(to: P(16.5, 8), control1: P(14.4853, 3.5), control2: P(16.5, 5.5147))
            p.addLine(to: P(16.5, legY))

        case (.share, .base):
            p.move(to: P(4, 10.5))
            p.addLine(to: P(4, 18.5))
            p.addQuadCurve(to: P(6, 20.5), control: P(4, 20.5))
            p.addLine(to: P(18, 20.5))
            p.addQuadCurve(to: P(20, 18.5), control: P(20, 20.5))
            p.addLine(to: P(20, 10.5))
        case (.share, .detail):
            p.move(to: P(12, 15))
            p.addLine(to: P(12, 3.5))
            p.move(to: P(7.5, 8))
            p.addLine(to: P(12, 3.5))
            p.addLine(to: P(16.5, 8))

        case (.back, .base):
            p.move(to: P(16, 4))
            p.addLine(to: P(7.75, 12))
        case (.back, .detail):
            p.move(to: P(7.75, 12))
            p.addLine(to: P(16, 20))

        case (.next, .base):
            p.move(to: P(8, 4))
            p.addLine(to: P(16.25, 12))
        case (.next, .detail):
            p.move(to: P(16.25, 12))
            p.addLine(to: P(8, 20))

        case (.send, .base):
            p.move(to: P(12, 20))
            p.addLine(to: P(12, 4))
        case (.send, .detail):
            p.move(to: P(5, 11))
            p.addLine(to: P(12, 4))
            p.addLine(to: P(19, 11))
        }
        return p
    }
}

/// Stateless drawing of one resolved glyph at a given progress. Used by both
/// the static rest state and the animated detail view.
struct LAAMotionActionArtwork: View {
    let kind: LAAMotionActionKind
    let selected: Bool
    let open: Bool
    let progress: CGFloat
    let size: CGFloat
    let direction: LAAMotionActionDirection
    let strokeWidth: CGFloat

    private var strokeStyle: StrokeStyle {
        StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round)
    }

    var body: some View {
        let s = size / 24
        let p = progress
        let q = 1 - p
        ZStack {
            switch kind {
            case .favorite:
                LAAMotionActionShape(kind: .favorite, part: .detail, progress: p, open: open, direction: direction)
                    .fill(style: FillStyle(eoFill: false, antialiased: true))
                    .opacity(selected ? p : q)
                baseStroke
            case .fast:
                if selected {
                    LAAMotionActionShape(kind: .fast, part: .base, progress: p, open: open, direction: direction)
                        .fill(style: FillStyle(eoFill: false, antialiased: true))
                }
                baseStroke
            default:
                baseStroke
                detail(s: s, p: p, q: q)
            }
        }
        .frame(width: size, height: size)
    }

    private var baseStroke: some View {
        LAAMotionActionShape(kind: kind, part: .base, progress: progress, open: open, direction: direction)
            .stroke(style: strokeStyle)
    }

    @ViewBuilder
    private func detail(s: CGFloat, p: CGFloat, q: CGFloat) -> some View {
        let shape = LAAMotionActionShape(kind: kind, part: .detail, progress: p, open: open, direction: direction)
        switch kind {
        case .call:
            shape.trim(from: 0, to: 0.28 + 0.72 * p).stroke(style: strokeStyle)
        case .search:
            shape.trim(from: 0, to: 0.66 + 0.34 * p).stroke(style: strokeStyle)
        case .new:
            shape.trim(from: 0.14 * q, to: 1 - 0.14 * q).stroke(style: strokeStyle)
        case .refresh:
            shape.trim(from: 0, to: 0.56 + 0.44 * p).stroke(style: strokeStyle)
        case .close:
            shape.trim(from: 0.105 * q, to: 1 - 0.105 * q).stroke(style: strokeStyle)
        case .filter:
            shape.stroke(style: strokeStyle).offset(x: -1.5 * q * s)
        case .settings:
            shape.stroke(style: strokeStyle).rotationEffect(.degrees(Double(-15 * q)), anchor: UnitPoint(x: 0.5, y: 0.5))
        case .fast, .favorite:
            EmptyView()
        case .lock:
            shape.stroke(style: strokeStyle)
        case .share:
            shape.stroke(style: strokeStyle).offset(y: 1.75 * q * s)
        case .back, .next:
            shape.trim(from: 0, to: 0.80 + 0.20 * p).stroke(style: strokeStyle)
        case .send:
            shape.trim(from: 0.12 * q, to: 1 - 0.12 * q).stroke(style: strokeStyle)
        }
    }
}

/// Stateless animation runner keyed by `.id(serial)`: a fresh `@State p = 0`
/// animates to 1 once with the exact timing curve, then reports completion.
struct LAAMotionActionDetailView: View {
    let event: LAAMotionActionEvent
    let size: CGFloat
    let strokeWidth: CGFloat
    let reduceMotion: Bool
    let onComplete: (Int) -> Void

    @State private var p: CGFloat = 0

    var body: some View {
        LAAMotionActionArtwork(kind: event.kind, selected: event.selected, open: event.open,
                               progress: p, size: size, direction: event.direction, strokeWidth: strokeWidth)
            .onAppear {
                guard !reduceMotion else {
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { p = 1 }
                    return
                }
                withAnimation(.timingCurve(0.25, 0.9, 0.3, 1, duration: event.duration),
                              completionCriteria: .logicallyComplete) {
                    p = 1
                } completion: {
                    onComplete(event.serial)
                }
            }
    }
}

/// Presentation of one resolved action glyph. Owns the one-shot event locally
/// via `onChange` (never inferred from a nonzero input on mount), so there is
/// zero idle work after settling and no replay on identity reuse.
struct LAAMotionActionIcon: View {
    let spec: LAAMotionActionSpec
    let size: CGFloat
    var impulse: Int = 0
    var pressFeedback: Bool = false

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaVisibleActive) private var visibleActive
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.laaChromePressActive) private var pressActive

    @Environment(\.laaIconMono) private var mono

    @State private var activeEvent: LAAMotionActionEvent?
    @State private var generation: Int = 0
    @State private var floraPlays = 0
    @State private var sawImpulse = false

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    private var strokeWidth: CGFloat { LAAStroke.icon * LAAType.platformScale }
    private var isRTL: Bool { layoutDirection == .rightToLeft }

    var body: some View {
        let mirrored = spec.kind.mirrorsInRTL && isRTL
        ZStack {
            if !mono, let flora = spec.flora {
                LAAFloraIcon(flora, size: size, trigger: floraPlays)
            } else if let event = activeEvent, event.kind == spec.kind {
                LAAMotionActionDetailView(event: event, size: size, strokeWidth: strokeWidth,
                                          reduceMotion: reduceMotion, onComplete: complete)
                    .id(event.serial)
            } else {
                LAAMotionActionArtwork(kind: spec.kind, selected: spec.selected, open: spec.open,
                                       progress: 1, size: size, direction: .engage, strokeWidth: strokeWidth)
            }
        }
        .scaleEffect(x: mirrored ? -1 : 1, y: 1)
        .frame(width: size, height: size)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: impulse) { _, next in
            guard next != 0 else { return }
            sawImpulse = true
            guard !spec.kind.isToggle else { return }
            trigger(kind: spec.kind, selected: spec.selected, open: spec.open,
                    direction: .engage, duration: spec.duration)
        }
        .onChange(of: pressActive) { _, pressed in
            guard pressed, pressFeedback, !sawImpulse, impulse == 0 else { return }
            guard !spec.kind.isToggle else { return }
            trigger(kind: spec.kind, selected: spec.selected, open: spec.open,
                    direction: .engage, duration: spec.duration)
        }
        .onChange(of: spec.selected) { _, selected in
            guard spec.kind == .fast || spec.kind == .favorite else { return }
            let direction: LAAMotionActionDirection = selected ? .engage : .disengage
            trigger(kind: spec.kind, selected: selected, open: spec.open,
                    direction: direction, duration: spec.duration)
        }
        .onChange(of: spec.open) { _, open in
            guard spec.kind == .lock else { return }
            trigger(kind: spec.kind, selected: spec.selected, open: open,
                    direction: .engage, duration: spec.duration)
        }
        .onChange(of: spec.kind) { _, _ in cancel() }
        .onChange(of: reduceMotion) { _, reduce in if reduce { cancel() } }
        .onChange(of: scenePhase) { _, phase in if phase != .active { cancel() } }
        .onChange(of: visibleActive) { _, active in if !active { cancel() } }
        .onDisappear { cancel() }
    }

    private func trigger(kind: LAAMotionActionKind, selected: Bool, open: Bool,
                         direction: LAAMotionActionDirection, duration: TimeInterval) {
        guard !reduceMotion, scenePhase == .active, visibleActive else { return }
        if !mono, spec.flora != nil {
            floraPlays += 1
            return
        }
        generation &+= 1
        let event = LAAMotionActionEvent(serial: generation, kind: kind, selected: selected,
                                         open: open, direction: direction, duration: duration)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            activeEvent = event
        }
    }

    private func complete(_ serial: Int) {
        guard activeEvent?.serial == serial else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            activeEvent = nil
        }
    }

    private func cancel() {
        generation &+= 1
        guard activeEvent != nil else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            activeEvent = nil
        }
    }
}

extension EnvironmentValues {
    /// Rising edge of the owning tactile button style's pressed state, used
    /// only by bare compound faces / Menus that have no action callback.
    @Entry var laaChromePressActive = false
}
#endif
