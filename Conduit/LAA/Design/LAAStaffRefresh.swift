#if LAA_BUILD
import LAAKit
import ImageIO
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Pull to refresh with an employee
//
// Reference: 2135341473545785438, read frame by frame. Pulling draws a small figure out of the
// Dynamic Island, where it hangs by its top. Letting go drops it onto the list, which it lands on,
// squashed, and rides up as the list settles. It works there with three sparks turning over its
// head; when the list is ready it crouches, and leaps back into the island as the list closes.
//
// Monet does this in Chat and Veritas in Sessions. The gesture, its threshold, the inset and
// VoiceOver's own refresh action stay the system's (`refreshable`); only its spinner is replaced.

struct LAAStaffRefreshPose: Equatable {
    /// Bottom edge of the figure, in points from the top of the screen.
    var bottom: CGFloat
    var scale: CGFloat = 1
    /// Positive stretches the figure tall and thin, negative squashes it low and wide.
    var stretch: CGFloat = 0
    var degrees: Double = 0
    var opacity: Double = 1
    /// How far the three sparks are out, and their turn.
    var sparks: Double = 0
    var turn: Double = 0
    /// The island's lower lip giving way, in points.
    var lip: CGFloat = 0
}

enum LAAStaffRefreshPhase: Equatable {
    case idle
    /// Hanging from the island while the finger is down.
    case pulling
    /// Let go: seconds since are the fall, the landing and the wait.
    case working(from: CGFloat)
    /// Finished: crouch and leap.
    case leaving(from: CGFloat)
}

enum LAAStaffRefreshMotion {
    static let size: CGFloat = 50
    static let fall = 0.27
    static let crouch = 0.11
    static let leap = 0.24
    /// The shortest stay that still reads as a visit: fall, landing, one turn of the sparks.
    static let shortestStay = 1.15

    /// `island` is the lower edge of the Dynamic Island, `floor` the top of the list, both on screen.
    static func pose(_ phase: LAAStaffRefreshPhase, elapsed: Double, clock: Double, pull: CGFloat,
                     island: CGFloat, floor: CGFloat, still: Bool = false) -> LAAStaffRefreshPose {
        if still {
            // Reduce Motion: it is simply there while the list loads.
            let shown: Double = switch phase {
            case .idle: 0
            case .pulling: min(1, Double(pull / 48))
            case .working: 1
            case .leaving: max(0, 1 - elapsed / 0.15)
            }
            return LAAStaffRefreshPose(bottom: floor, opacity: shown)
        }
        switch phase {
        case .idle:
            return LAAStaffRefreshPose(bottom: island, opacity: 0)
        case .pulling:
            let out = 1 - exp(-pull / 44)
            return LAAStaffRefreshPose(bottom: island + size * 0.68 * out, stretch: 0.13 * out,
                                       degrees: 3.5 * Double(out) * sin(clock * 4.6), lip: 5 * out)
        case .working(let from):
            guard elapsed > fall else {
                let t = elapsed / fall
                return LAAStaffRefreshPose(bottom: from + (floor - from) * t * t, stretch: 0.13 + 0.05 * t,
                                           sparks: 0.5 * t, turn: clock, lip: 5 * exp(-14 * elapsed) * cos(38 * elapsed))
            }
            let t = elapsed - fall
            let landing = exp(-7.5 * t) * cos(17 * t)
            // A small hop out of the squash, then a steady, busy sway.
            let hop = t < 0.42 ? 9 * sin(.pi * max(0, t - 0.10) / 0.32) : 0
            let busy = min(1, max(0, (t - 0.42) / 0.3))
            return LAAStaffRefreshPose(bottom: floor - (t > 0.10 ? max(0, hop) : 0),
                                       stretch: -0.30 * landing + 0.035 * busy * sin(clock * 11),
                                       degrees: 4 * busy * sin(clock * 5.5),
                                       sparks: 0.5 + 0.5 * min(1, t / 0.3), turn: clock)
        case .leaving(let from):
            if elapsed < crouch {
                let t = sin(.pi / 2 * elapsed / crouch)
                return LAAStaffRefreshPose(bottom: from, stretch: -0.24 * t, sparks: 1, turn: clock)
            }
            let t = min(1, (elapsed - crouch) / leap)
            let up = 1 - (1 - t) * (1 - t)
            // Inside the island it must be no taller than the island is.
            let scale = 1 - 0.5 * max(0, (up - 0.45) / 0.55)
            let after = max(0, elapsed - crouch - leap * 0.8)
            return LAAStaffRefreshPose(bottom: from + (island - 6 - from) * up, scale: scale, stretch: 0.20 * sin(.pi * min(1, t * 1.1)),
                                       opacity: t < 1 ? 1 : 0, sparks: 1 - t, turn: clock,
                                       lip: after > 0 ? 4 * exp(-13 * after) * cos(34 * after) : 0)
        }
    }

    static var exit: Double { crouch + leap + 0.3 }
}

/// The island as this phone draws it, with its lower lip free to bulge. Hidden by the hardware
/// wherever the two coincide.
struct LAAIslandShape: Shape {
    var lip: CGFloat

    func path(in rect: CGRect) -> Path {
        // Keep the system Dynamic Island hardware silhouette untouched: draw only the central
        // lower-lip extension with a short vertical overlap into the black hardware pill.
        // Total lip width (max 64 pt) stays strictly inside both 95 pt (iPhone 18 Pro) and
        // 126 pt Islands so neither side widens or snaps; zero lip draws nothing.
        guard lip > 0.1 else { return Path() }
        var path = Path()
        let half = min(CGFloat(32), rect.width * 0.34)
        let root = rect.maxY - 6
        path.move(to: CGPoint(x: rect.midX - half, y: root))
        path.addCurve(to: CGPoint(x: rect.midX, y: rect.maxY + lip),
                      control1: CGPoint(x: rect.midX - half * 0.6, y: root),
                      control2: CGPoint(x: rect.midX - half * 0.5, y: rect.maxY + lip))
        path.addCurve(to: CGPoint(x: rect.midX + half, y: root),
                      control1: CGPoint(x: rect.midX + half * 0.5, y: rect.maxY + lip),
                      control2: CGPoint(x: rect.midX + half * 0.6, y: root))
        path.closeSubpath()
        return path
    }
}

/// One moment of the scene, in screen coordinates from the top edge.
struct LAAStaffRefreshFrame: View {
    static let islandSize = CGSize(width: 126, height: 37)
    static let islandTop: CGFloat = 14

    /// Phones with an island report 59 points or more above the content.
    static func hasIsland(safeTop: CGFloat) -> Bool { safeTop >= 59 }
    static func islandEdge(safeTop: CGFloat) -> CGFloat { hasIsland(safeTop: safeTop) ? islandTop + islandSize.height : safeTop }

    let pose: LAAStaffRefreshPose
    let portrait: Image?
    let spark: Color
    let hasIsland: Bool
    /// Where the figure comes out: the island's middle, or the edge of the status bar.
    let opening: CGFloat

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            if pose.opacity > 0 {
                figure
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    // Whatever is above the opening is still inside.
                    .mask(alignment: .top) { Rectangle().padding(.top, opening) }
            }
            if hasIsland, pose.lip > 0.1 {
                // laa-design:allow hard-colour The Dynamic Island lip extension matches the hardware's black.
                LAAIslandShape(lip: pose.lip).fill(.black)
                    .frame(width: Self.islandSize.width, height: Self.islandSize.height)
                    .offset(y: Self.islandTop)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The still without its empty margin and floor shadow, so that it stands on its own feet.
    nonisolated static func trimmed(_ image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                     space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = canvas.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var left = width, right = -1, top = height, bottom = -1
        for y in 0..<height {
            for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 150 {
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            }
        }
        guard right > left, bottom > top else { return image }
        return image.cropping(to: CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1))
    }

    private var figure: some View {
        let side = LAAStaffRefreshMotion.size
        return ZStack {
            if let portrait {
                portrait.resizable().scaledToFit()
                    .frame(width: side, height: side, alignment: .bottom)
                    .scaleEffect(x: 1 - 0.8 * pose.stretch, y: 1 + pose.stretch, anchor: .bottom)
            }
        }
        .frame(width: side, height: side, alignment: .bottom)
        .overlay(alignment: .top) { sparks.offset(y: -side * pose.stretch) }
        .rotationEffect(.degrees(pose.degrees), anchor: .bottom)
        .scaleEffect(pose.scale, anchor: .bottom)
        .offset(y: pose.bottom - side)
        .opacity(pose.opacity)
    }

    private var sparks: some View {
        ForEach(0..<3, id: \.self) { index in
            let angle = pose.turn * 4.2 + Double(index) * 2 * .pi / 3
            let depth = 0.5 + 0.5 * sin(angle)
            Rectangle().fill(spark)
                .frame(width: 5, height: 5)
                .rotationEffect(.degrees(45))
                .scaleEffect((0.65 + 0.45 * depth) * pose.sparks)
                .opacity(pose.sparks * (0.5 + 0.5 * depth))
                .offset(x: 23 * cos(angle) * pose.sparks, y: -7 + 5 * sin(angle) - 3 * CGFloat(index % 2))
        }
    }
}

#if canImport(UIKit)
// MARK: - Live scene

@MainActor
@Observable
final class LAAStaffRefreshModel {
    private(set) var phase = LAAStaffRefreshPhase.idle
    @ObservationIgnored private var pull: CGFloat = 0
    @ObservationIgnored private var touching = false
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private(set) var since = Date()
    @ObservationIgnored private let landing = UIImpactFeedbackGenerator(style: .soft)
    /// The scroll view being pulled; the figure stands on it, wherever it is in this frame.
    @ObservationIgnored weak var scroll: UIScrollView?
    #if DEBUG
    /// What was really shown, for `LAAReferenceMotionFixture`: phases, and how far down the figure got.
    static var trace: [String] = []
    static var lowest: CGFloat = 0
    #endif

    private var floor: CGFloat { (scroll?.convert(CGPoint.zero, to: nil).y ?? 0) - 4 }

    func touched(_ now: Bool) {
        touching = now
        if !now, refreshing, phase == .pulling { letGo() }
    }

    /// The list went away: a pull that never became a refresh must not stay hanging.
    func disappeared() {
        guard !refreshing else { return }
        touching = false
        pull = 0
        if phase != .idle { enter(.idle) }
    }

    /// `next` is how far the list is below its resting place.
    func pulled(_ next: CGFloat) {
        pull = max(0, next)
        if phase == .idle, next > 1, touching, !refreshing {
            landing.prepare()
            enter(.pulling)
        } else if phase == .pulling, !refreshing, next <= 1 {
            enter(.idle)
        }
    }

    /// Runs the refresh and holds the list open until the figure has gone.
    func run(_ action: () async -> Void) async {
        let began = Date()
        refreshing = true
        if phase != .pulling { enter(.pulling) } // Started without a finger, e.g. by VoiceOver.
        if !touching { letGo() }
        await action()
        let rest = LAAStaffRefreshMotion.shortestStay - Date().timeIntervalSince(began)
        if rest > 0 { try? await Task.sleep(for: .seconds(rest)) }
        let from = pose(at: Date(), still: false).bottom
        refreshing = false
        enter(.leaving(from: from))
        let entered = since
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(LAAStaffRefreshMotion.exit))
            if let self, self.since == entered { self.enter(.idle) }
        }
        // The list starts to close as the figure leaves the ground, not before.
        try? await Task.sleep(for: .seconds(LAAStaffRefreshMotion.crouch))
    }

    func pose(at date: Date, still: Bool) -> LAAStaffRefreshPose {
        LAAStaffRefreshMotion.pose(phase, elapsed: max(0, date.timeIntervalSince(since)),
                                   clock: date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 600),
                                   pull: pull, island: LAAStaffRefreshFrame.islandEdge(safeTop: LAAStaffRefreshProbe.windowSafeTop),
                                   floor: floor, still: still)
    }

    private func letGo() {
        enter(.working(from: pose(at: Date(), still: false).bottom))
        let entered = since
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(LAAStaffRefreshMotion.fall))
            if let self, self.since == entered { self.landing.impactOccurred(intensity: 0.7) }
        }
    }

    private func enter(_ next: LAAStaffRefreshPhase) {
        since = Date()
        phase = next
        #if DEBUG
        Self.trace.append(String(describing: next).prefix { $0 != "(" }.description)
        #endif
    }
}

private struct LAAStaffRefreshScene: View {
    let model: LAAStaffRefreshModel
    let staff: LAAStaff
    @Environment(\.laaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @State private var portrait: Image?

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    /// Under Reduce Motion the working figure is a still picture; only pulling and leaving need the clock.
    private var holdsStill: Bool {
        guard reduceMotion, case .working = model.phase else { return false }
        return true
    }

    var body: some View {
        let shown = model.phase != .idle
        GeometryReader { proxy in
            if shown {
                let safeTop = LAAStaffRefreshProbe.windowSafeTop
                let hasIsland = LAAStaffRefreshFrame.hasIsland(safeTop: safeTop)
                let edge = LAAStaffRefreshFrame.islandEdge(safeTop: safeTop)
                TimelineView(.animation(paused: holdsStill)) { context in
                    LAAStaffRefreshFrame(pose: pose(at: context.date), portrait: portrait, spark: palette.accent, hasIsland: hasIsland,
                                         opening: hasIsland ? edge - LAAStaffRefreshFrame.islandSize.height / 2 : edge)
                }
                .frame(width: proxy.size.width, height: 420, alignment: .top)
                .offset(y: -proxy.frame(in: .global).minY)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: staff) {
            let profile = "laa-" + staff.rawValue
            let image = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let url = StaffAssetResolver.bundled.resolve(profile: profile).avatar,
                      let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: LAAStaffRefreshMotion.size * 4.5,
                ] as CFDictionary).flatMap(LAAStaffRefreshFrame.trimmed)
            }.value
            portrait = image.map { Image(decorative: $0, scale: 3) }
        }
    }

    private func pose(at date: Date) -> LAAStaffRefreshPose {
        let pose = model.pose(at: date, still: reduceMotion)
        #if DEBUG
        if portrait != nil, pose.opacity > 0.9 { LAAStaffRefreshModel.lowest = max(LAAStaffRefreshModel.lowest, pose.bottom) }
        #endif
        return pose
    }
}

/// Finds the scroll view `refreshable` gave a control to and hides that control's spinner. How far it is
/// pulled comes from SwiftUI (`LAAStaffRefreshModifier`): observing `contentOffset` of its scroll view
/// reports nothing.
private struct LAAStaffRefreshProbe: UIViewRepresentable {
    let model: LAAStaffRefreshModel

    static var windowSafeTop: CGFloat {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.safeAreaInsets.top ?? 0
    }

    func makeUIView(context: Context) -> Probe { Probe(model: model) }
    func updateUIView(_ view: Probe, context: Context) { view.search() }

    final class Probe: UIView {
        private let model: LAAStaffRefreshModel
        private var searches = 0

        init(model: LAAStaffRefreshModel) {
            self.model = model
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            searches = 0
            search()
        }

        func search() {
            guard let window else { return }
            if let scroll = model.scroll, scroll.window != nil, let control = scroll.refreshControl {
                control.tintColor = .clear
                return
            }
            let own = convert(bounds, to: window)
            var ancestor = superview, found: UIScrollView?
            while let view = ancestor, found == nil {
                found = Self.refreshable(in: view, over: own, window: window)
                ancestor = view.superview
            }
            guard let found else {
                // SwiftUI attaches the control on a later pass than this view.
                guard searches < 20 else { return }
                searches += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.search() }
                return
            }
            found.refreshControl?.tintColor = .clear
            model.scroll = found
        }

        private static func refreshable(in view: UIView, over frame: CGRect, window: UIWindow) -> UIScrollView? {
            if let scroll = view as? UIScrollView, scroll.refreshControl != nil,
               scroll.convert(scroll.bounds, to: window).intersects(frame) { return scroll }
            for child in view.subviews {
                if let found = refreshable(in: child, over: frame, window: window) { return found }
            }
            return nil
        }
    }
}

private struct LAAStaffRefreshModifier: ViewModifier {
    let staff: LAAStaff
    let action: () async -> Void
    @State private var model = LAAStaffRefreshModel()

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .refreshable { await model.run(action) }
                .onScrollGeometryChange(for: CGFloat.self) { -($0.contentOffset.y + $0.contentInsets.top) } action: { _, pull in
                    model.pulled(pull)
                }
                .onScrollPhaseChange { _, phase in model.touched(phase == .tracking || phase == .interacting) }
                .background { LAAStaffRefreshProbe(model: model) }
                .overlay { LAAStaffRefreshScene(model: model, staff: staff) }
                .onDisappear { model.disappeared() }
        } else {
            // Nothing reports the pull here, so the system's own spinner stays.
            content.refreshable { await action() }
        }
    }
}
#endif

extension View {
    /// `refreshable`, shown on iPhone as `staff` dropping out of the Dynamic Island.
    @ViewBuilder func laaStaffRefreshable(_ staff: LAAStaff, action: @escaping () async -> Void) -> some View {
        #if canImport(UIKit) && !targetEnvironment(macCatalyst)
        modifier(LAAStaffRefreshModifier(staff: staff, action: action))
        #else
        refreshable { await action() }
        #endif
    }
}
#endif
