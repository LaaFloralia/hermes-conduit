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
            let shown = phase == .idle ? 0 : min(1, Double(pull / 48))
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
        let body = Path(roundedRect: rect, cornerRadius: rect.height / 2, style: .continuous)
        guard lip > 0.1 else { return body }
        var path = Path()
        let half: CGFloat = 40, root = rect.maxY - 5
        path.move(to: CGPoint(x: rect.midX - half, y: root))
        path.addCurve(to: CGPoint(x: rect.midX, y: rect.maxY + lip), control1: CGPoint(x: rect.midX - half * 0.6, y: root),
                      control2: CGPoint(x: rect.midX - half * 0.5, y: rect.maxY + lip))
        path.addCurve(to: CGPoint(x: rect.midX + half, y: root), control1: CGPoint(x: rect.midX + half * 0.5, y: rect.maxY + lip),
                      control2: CGPoint(x: rect.midX + half * 0.6, y: root))
        path.closeSubpath()
        // Filled together: overlapping the other way round would cut a hole.
        return body.union(path)
    }
}

/// One moment of the scene, in screen coordinates from the top edge.
struct LAAStaffRefreshFrame: View {
    static let islandSize = CGSize(width: 126, height: 37)
    static let islandTop: CGFloat = 14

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
            if hasIsland {
                // laa-design:allow hard-colour The Dynamic Island is the hardware's black.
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
    private(set) var pull: CGFloat = 0
    private(set) var floor: CGFloat = 0
    private(set) var since = Date()
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private let landing = UIImpactFeedbackGenerator(style: .soft)
    @ObservationIgnored var island: CGFloat = 0

    func scrolled(pull next: CGFloat, floor nextFloor: CGFloat, touching: Bool) {
        if pull != next { pull = next }
        if floor != nextFloor { floor = nextFloor }
        switch phase {
        case .idle where next > 1 && touching:
            landing.prepare()
            enter(.pulling)
        case .pulling where refreshing && !touching:
            letGo()
        case .pulling where !refreshing && next <= 1:
            enter(.idle)
        default: break
        }
    }

    /// Runs the refresh and holds the list open until the figure has gone.
    func run(_ action: () async -> Void) async {
        let began = Date()
        refreshing = true
        if phase == .idle { enter(.pulling); letGo() } // Started without a finger, e.g. by VoiceOver.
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
                                   pull: pull, island: island, floor: floor, still: still)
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
        phase = next
        since = Date()
    }
}

private struct LAAStaffRefreshScene: View {
    let model: LAAStaffRefreshModel
    let staff: LAAStaff
    @Environment(\.laaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @State private var portrait: Image?

    var body: some View {
        GeometryReader { proxy in
            let top = proxy.frame(in: .global).minY
            // Phones with an island report 59 points or more above the content.
            let safeTop = LAAStaffRefreshProbe.windowSafeTop
            let hasIsland = safeTop >= 59
            let lower = hasIsland ? LAAStaffRefreshFrame.islandTop + LAAStaffRefreshFrame.islandSize.height : safeTop
            if model.phase != .idle {
                TimelineView(.animation) { context in
                    LAAStaffRefreshFrame(pose: model.pose(at: context.date, still: systemReduceMotion || forceReduceMotion),
                                         portrait: portrait, spark: palette.accent, hasIsland: hasIsland,
                                         opening: hasIsland ? lower - LAAStaffRefreshFrame.islandSize.height / 2 : lower)
                }
                .frame(width: proxy.size.width, height: 420, alignment: .top)
                .offset(y: -top)
            }
            Color.clear.onAppear { model.island = lower }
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
}

/// Finds the scroll view `refreshable` gave a control to, hides that control's spinner and reports
/// how far the list is pulled.
private struct LAAStaffRefreshProbe: UIViewRepresentable {
    let model: LAAStaffRefreshModel

    static var windowSafeTop: CGFloat {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.safeAreaInsets.top ?? 0
    }

    func makeUIView(context: Context) -> Probe { Probe(model: model) }
    func updateUIView(_ view: Probe, context: Context) { view.search() }
    static func dismantleUIView(_ view: Probe, coordinator: ()) { view.stop() }

    final class Probe: UIView {
        private let model: LAAStaffRefreshModel
        private weak var scroll: UIScrollView?
        private var observation: NSKeyValueObservation?
        private var searches = 0

        init(model: LAAStaffRefreshModel) {
            self.model = model
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { stop() } else { searches = 0; search() }
        }

        func stop() { observation = nil; scroll = nil }

        func search() {
            guard let window else { return }
            if let scroll, scroll.window != nil, scroll.refreshControl != nil { return }
            stop()
            let own = convert(bounds, to: window)
            var ancestor = superview
            while let view = ancestor, scroll == nil {
                scroll = Self.refreshable(in: view, over: own, window: window)
                ancestor = view.superview
            }
            guard let scroll else {
                // SwiftUI attaches the control on a later pass than this view.
                guard searches < 20 else { return }
                searches += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.search() }
                return
            }
            scroll.refreshControl?.tintColor = .clear
            observation = scroll.observe(\.contentOffset, options: [.new]) { [weak self] scroll, _ in
                MainActor.assumeIsolated { self?.report(scroll) }
            }
        }

        private func report(_ scroll: UIScrollView) {
            // The control's own height is part of the inset while it refreshes; the content's first
            // point is where the list really is.
            let refreshing = scroll.refreshControl?.isRefreshing == true
            let base = scroll.adjustedContentInset.top - (refreshing ? scroll.refreshControl?.bounds.height ?? 0 : 0)
            let pull = max(0, -(scroll.contentOffset.y + base))
            guard pull > 0 || model.phase != .idle else { return }
            if pull > 0, scroll.refreshControl?.tintColor != .clear { scroll.refreshControl?.tintColor = .clear }
            model.scrolled(pull: pull, floor: scroll.convert(CGPoint.zero, to: nil).y - 4, touching: scroll.isTracking)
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
        content
            .refreshable { await model.run(action) }
            .background { LAAStaffRefreshProbe(model: model) }
            .overlay { LAAStaffRefreshScene(model: model, staff: staff) }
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
