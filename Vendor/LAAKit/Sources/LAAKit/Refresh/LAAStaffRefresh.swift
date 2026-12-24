import ImageIO
import LAATokens
import SwiftUI
#if canImport(UIKit) && !os(watchOS)
import UIKit
#endif

// MARK: - Pull to refresh with an assigned employee mascot
//
// Extracted from Hortensia (reference 2135341473545785438, read frame by frame). Pulling draws the
// app's assigned mascot out of the Dynamic Island, where it hangs by its top as the island's lower
// lip bulges. Letting go drops it onto the list/page, where it lands squashed, hops gently, and
// works with three accent sparks turning over its head; once the refresh finishes it crouches and
// leaps back into the island.
//
// Two entry points share one physics engine and visual frame:
// 1. `laaStaffRefreshable(_:action:)` wraps SwiftUI's native `.refreshable` for ScrollView/List,
//    keeping the system gesture, threshold, inset, and VoiceOver action intact while replacing
//    only the spinner.
// 2. `laaStaffPullDownRefreshable(_:enabled:topZoneHeight:visiting:scrollViewProvider:action:)`
//    drives the exact same scene for WKWebView and custom-canvas shells via passive scroll
//    observation or top-band pan recognition without attaching UIRefreshControl to WKScrollView.
//
// Extension-safe: never touches `UIApplication.shared` (safe for keyboard/widget targets).

/// Artwork source for the employee mascot shown in the Dynamic Island refresh scene.
public enum LAAStaffRefreshArtwork: Hashable, Sendable {
    /// Named image asset in `Bundle.main` (or the bundle matching `bundleIdentifier`).
    case asset(String, bundleIdentifier: String? = nil)
    /// Bundled PNG/HEIC file URL on disk (e.g. `staff/<id>/<id>-avatar-512.png`).
    case fileURL(URL)
}

public struct LAAStaffRefreshPose: Equatable, Sendable {
    /// Bottom edge of the figure, in points from the top of the screen.
    public var bottom: CGFloat
    public var scale: CGFloat = 1
    /// Positive stretches the figure tall and thin, negative squashes it low and wide.
    public var stretch: CGFloat = 0
    public var degrees: Double = 0
    public var opacity: Double = 1
    /// How far the three sparks are out, and their turn.
    public var sparks: Double = 0
    public var turn: Double = 0
    /// The island's lower lip giving way, in points.
    public var lip: CGFloat = 0

    public init(bottom: CGFloat, scale: CGFloat = 1, stretch: CGFloat = 0, degrees: Double = 0,
                opacity: Double = 1, sparks: Double = 0, turn: Double = 0, lip: CGFloat = 0) {
        self.bottom = bottom
        self.scale = scale
        self.stretch = stretch
        self.degrees = degrees
        self.opacity = opacity
        self.sparks = sparks
        self.turn = turn
        self.lip = lip
    }
}

public enum LAAStaffRefreshPhase: Equatable, Sendable {
    case idle
    /// Hanging from the island while the finger is down.
    case pulling
    /// Let go: seconds since are the fall, the landing and the wait.
    case working(from: CGFloat)
    /// Finished: crouch and leap.
    case leaving(from: CGFloat)
}

public enum LAAStaffRefreshMotion {
    public static let size: CGFloat = 50
    public static let fall = 0.27
    public static let crouch = 0.11
    public static let leap = 0.24
    /// The shortest stay that still reads as a visit: fall, landing, one turn of the sparks.
    public static let shortestStay = 1.15
    /// Pull distance in points required to commit a manual pull-down refresh (WKWebView / custom shells).
    public static let pullThreshold: CGFloat = 68
    /// Constant resting floor below `safeTop` for web / custom shells (matches native 60 pt refresh opening - 4 pt).
    public static let webFloorOffset: CGFloat = 56

    /// `island` is the lower edge of the Dynamic Island, `floor` the landing line below it, both on screen.
    public static func pose(_ phase: LAAStaffRefreshPhase, elapsed: Double, clock: Double, pull: CGFloat,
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
            return LAAStaffRefreshPose(bottom: from + (island - 6 - from) * up, scale: scale,
                                       stretch: 0.20 * sin(.pi * min(1, t * 1.1)),
                                       opacity: t < 1 ? 1 : 0, sparks: 1 - t, turn: clock,
                                       lip: after > 0 ? 4 * exp(-13 * after) * cos(34 * after) : 0)
        }
    }

    public static var exit: Double { crouch + leap + 0.3 }
}

/// The island as this phone draws it, with its lower lip free to bulge. Hidden by the hardware
/// wherever the two coincide.
public struct LAAIslandShape: Shape {
    public var lip: CGFloat

    public init(lip: CGFloat) {
        self.lip = lip
    }

    public func path(in rect: CGRect) -> Path {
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
public struct LAAStaffRefreshFrame: View {
    public nonisolated static let islandSize = CGSize(width: 126, height: 37)
    public nonisolated static let islandTop: CGFloat = 14

    /// Phones with an island report 59 points or more above the content.
    public nonisolated static func hasIsland(safeTop: CGFloat) -> Bool { safeTop >= 59 }
    public nonisolated static func islandEdge(safeTop: CGFloat) -> CGFloat {
        hasIsland(safeTop: safeTop) ? islandTop + islandSize.height : safeTop
    }

    public let pose: LAAStaffRefreshPose
    public let portrait: Image?
    public let spark: Color
    public let hasIsland: Bool
    /// Where the figure comes out: the island's middle, or the edge of the status bar.
    public let opening: CGFloat

    public init(pose: LAAStaffRefreshPose, portrait: Image?, spark: Color, hasIsland: Bool, opening: CGFloat) {
        self.pose = pose
        self.portrait = portrait
        self.spark = spark
        self.hasIsland = hasIsland
        self.opening = opening
    }

    public var body: some View {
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
    public nonisolated static func trimmed(_ image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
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
                portrait.resizable().interpolation(.high).scaledToFit()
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

#if DEBUG
/// Debug-only telemetry mirroring Hortensia's `LAAReferenceMotionFixture` assertions.
@MainActor
public enum LAAStaffRefreshDebug {
    public static var trace: [String] = []
    public static var lowest: CGFloat = 0

    public static func reset() {
        trace.removeAll()
        lowest = 0
    }
}
#endif

// MARK: - State model (platform-independent physics + iOS live wiring)

@MainActor
@Observable
public final class LAAStaffRefreshModel {
    public private(set) var phase = LAAStaffRefreshPhase.idle
    @ObservationIgnored private var pull: CGFloat = 0
    @ObservationIgnored private var touching = false
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var crossedThreshold = false
    @ObservationIgnored private var workingBegan: Date?
    @ObservationIgnored private var releaseWaiter: CheckedContinuation<Void, Never>?
    @ObservationIgnored public private(set) var since = Date()
    /// Explicit safe-area top override for headless/macOS unit tests. Live iOS reads `window?.safeAreaInsets.top`.
    @ObservationIgnored public var windowSafeTopOverride: CGFloat?
    #if os(iOS) && !targetEnvironment(macCatalyst)
    @ObservationIgnored private let landing = UIImpactFeedbackGenerator(style: .soft)
    @ObservationIgnored private let thresholdCue = UIImpactFeedbackGenerator(style: .light)
    /// Live window reference; reading `safeAreaInsets.top` directly ensures landscape immediately reports 0.
    @ObservationIgnored public weak var window: UIWindow?
    /// Native SwiftUI `.refreshable` scroll view; the figure stands directly on it and leaves with it on scroll-up.
    @ObservationIgnored public weak var scroll: UIScrollView?
    #endif

    public init() {}

    public var isRefreshing: Bool { refreshing }
    public var currentPull: CGFloat { pull }

    /// Live top safe-area inset of the hosting window (0 in landscape, >=59 on Dynamic Island portrait phones).
    public var currentSafeTop: CGFloat {
        if let windowSafeTopOverride { return windowSafeTopOverride }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        return window?.safeAreaInsets.top ?? 0
        #else
        return 0
        #endif
    }

    private var floor: CGFloat {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        // Native `.refreshable` list: match Hortensia verbatim so scrolling up lets the figure ride out naturally.
        if let scroll {
            return scroll.convert(CGPoint.zero, to: nil).y - 4
        }
        #endif
        // Web / custom-canvas shells: constant resting line matching native list (62 + 56 = 118 pt),
        // preventing mid-content landing and preventing Reduce Motion jumps.
        return currentSafeTop + LAAStaffRefreshMotion.webFloorOffset
    }

    private func resumeReleaseWaiter() {
        let waiter = releaseWaiter
        releaseWaiter = nil
        waiter?.resume()
    }

    public func touched(_ now: Bool) {
        touching = now
        if !now {
            if refreshing, phase == .pulling { letGo() }
            resumeReleaseWaiter()
        }
    }

    /// Cancels an uncommitted manual pull (e.g. finger lifted before threshold or gesture cancelled).
    public func cancelPull() {
        touching = false
        pull = 0
        crossedThreshold = false
        resumeReleaseWaiter()
        guard !refreshing else { return }
        if phase == .pulling { enter(.idle) }
    }

    /// The list went away: a pull that never became a refresh must not stay hanging.
    public func disappeared() {
        touching = false
        resumeReleaseWaiter()
        guard !refreshing else { return }
        pull = 0
        crossedThreshold = false
        if phase != .idle { enter(.idle) }
    }

    /// `next` is how far the list is pulled down past its resting top.
    public func pulled(_ next: CGFloat, manualThresholdCue: Bool = false) {
        pull = max(0, next)
        if phase == .idle, next > 1, touching, !refreshing {
            #if os(iOS) && !targetEnvironment(macCatalyst)
            landing.prepare()
            if manualThresholdCue { thresholdCue.prepare() }
            #endif
            crossedThreshold = false
            enter(.pulling)
        } else if phase == .pulling, !refreshing, next <= 1 {
            crossedThreshold = false
            enter(.idle)
        }
        if manualThresholdCue, phase == .pulling, !refreshing {
            if !crossedThreshold, pull >= LAAStaffRefreshMotion.pullThreshold {
                crossedThreshold = true
                #if os(iOS) && !targetEnvironment(macCatalyst)
                thresholdCue.impactOccurred(intensity: 0.55)
                #endif
            } else if crossedThreshold, pull < LAAStaffRefreshMotion.pullThreshold * 0.75 {
                crossedThreshold = false
            }
        }
    }

    /// Runs the refresh and holds the list/scene open until the figure leaps back into the island.
    public func run(_ action: () async -> Void) async {
        guard !refreshing else { return }
        workingBegan = nil
        refreshing = true
        crossedThreshold = false
        if phase != .pulling { enter(.pulling) } // Started without a finger, e.g. by VoiceOver.
        if !touching { letGo() }
        await action()
        // If the user is still holding the pull when `action()` finishes, wait until finger release
        // so the figure always completes its fall to the list floor and stays for the full visit.
        if touching, !Task.isCancelled {
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    if !touching || Task.isCancelled {
                        continuation.resume()
                    } else {
                        resumeReleaseWaiter()
                        releaseWaiter = continuation
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.resumeReleaseWaiter()
                }
            }
        }
        if phase == .pulling { letGo() }
        let stayStart = workingBegan ?? Date()
        let rest = LAAStaffRefreshMotion.shortestStay - Date().timeIntervalSince(stayStart)
        if rest > 0 { try? await Task.sleep(for: .seconds(rest)) }
        let from = pose(at: Date(), still: false).bottom
        refreshing = false
        workingBegan = nil
        enter(.leaving(from: from))
        let entered = since
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(LAAStaffRefreshMotion.exit))
            if let self, self.since == entered {
                self.enter(.idle)
            }
        }
        // The list starts to close as the figure leaves the ground, not before.
        try? await Task.sleep(for: .seconds(LAAStaffRefreshMotion.crouch))
    }

    /// Commits a manual pull-down gesture (used by WKWebView / custom-canvas shells without UIRefreshControl).
    /// Returns `true` when `currentPull >= threshold` and a refresh run is launched.
    @discardableResult
    public func commitManualPullIfReady(threshold: CGFloat = LAAStaffRefreshMotion.pullThreshold,
                                        action: @escaping @MainActor @Sendable () async -> Void) -> Bool {
        let distance = pull
        touching = false
        crossedThreshold = false
        guard !refreshing, phase == .pulling, distance >= threshold else {
            if !refreshing, phase == .pulling {
                pull = 0
                enter(.idle)
            }
            return false
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.run(action)
        }
        return true
    }

    public func pose(at date: Date, still: Bool) -> LAAStaffRefreshPose {
        LAAStaffRefreshMotion.pose(
            phase,
            elapsed: max(0, date.timeIntervalSince(since)),
            clock: date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 600),
            pull: pull,
            island: LAAStaffRefreshFrame.islandEdge(safeTop: currentSafeTop),
            floor: floor,
            still: still
        )
    }

    private func letGo() {
        workingBegan = Date()
        enter(.working(from: pose(at: Date(), still: false).bottom))
        let entered = since
        #if os(iOS) && !targetEnvironment(macCatalyst)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(LAAStaffRefreshMotion.fall))
            if let self, self.since == entered { self.landing.impactOccurred(intensity: 0.7) }
        }
        #endif
    }

    private func enter(_ next: LAAStaffRefreshPhase) {
        since = Date()
        phase = next
        #if DEBUG
        LAAStaffRefreshDebug.trace.append(String(describing: next).prefix { $0 != "(" }.description)
        #endif
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
// MARK: - Live iOS Scene & Artwork Loader

private enum LAAStaffRefreshArtworkLoader {
    @MainActor
    static func load(_ artwork: LAAStaffRefreshArtwork) async -> Image? {
        switch artwork {
        case .fileURL(let url):
            let cg = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: LAAStaffRefreshMotion.size * 4.5,
                ] as CFDictionary).flatMap(LAAStaffRefreshFrame.trimmed)
            }.value
            return cg.map { Image(decorative: $0, scale: 3) }

        case .asset(let name, let bundleID):
            let bundle = bundleID.flatMap(Bundle.init(identifier:)) ?? .main
            guard let uiImage = UIImage(named: name, in: bundle, compatibleWith: nil),
                  let rawCG = uiImage.cgImage else { return nil }
            let cg = await Task.detached(priority: .utility) { () -> CGImage? in
                LAAStaffRefreshFrame.trimmed(rawCG)
            }.value
            return cg.map { Image(decorative: $0, scale: 3) }
        }
    }
}

private struct LAAStaffRefreshScene: View {
    let model: LAAStaffRefreshModel
    let artwork: LAAStaffRefreshArtwork
    @Environment(\.laaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @State private var portrait: Image?

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    var body: some View {
        let shown = model.phase != .idle
        GeometryReader { proxy in
            if shown {
                // Keep TimelineView running while active (even under Reduce Motion) so a settling
                // native list's floor is tracked smoothly; pose(still: true) itself stays completely still.
                TimelineView(.animation) { context in
                    let safeTop = model.currentSafeTop
                    let hasIsland = LAAStaffRefreshFrame.hasIsland(safeTop: safeTop)
                    let edge = LAAStaffRefreshFrame.islandEdge(safeTop: safeTop)
                    LAAStaffRefreshFrame(
                        pose: pose(at: context.date),
                        portrait: portrait,
                        spark: palette.accent,
                        hasIsland: hasIsland,
                        opening: hasIsland ? edge - LAAStaffRefreshFrame.islandSize.height / 2 : edge
                    )
                }
                .frame(width: proxy.size.width, height: 420, alignment: .top)
                .offset(y: -proxy.frame(in: .global).minY)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: artwork) {
            portrait = await LAAStaffRefreshArtworkLoader.load(artwork)
        }
    }

    private func pose(at date: Date) -> LAAStaffRefreshPose {
        let pose = model.pose(at: date, still: reduceMotion)
        #if DEBUG
        if portrait != nil, pose.opacity > 0.9 {
            LAAStaffRefreshDebug.lowest = max(LAAStaffRefreshDebug.lowest, pose.bottom)
        }
        #endif
        return pose
    }
}

/// Finds the scroll view `.refreshable` attached a control to, hides that control's spinner,
/// and binds the live `UIWindow` without touching `UIApplication.shared`.
private struct LAAStaffRefreshProbe: UIViewRepresentable {
    let model: LAAStaffRefreshModel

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
            model.window = window
            searches = 0
            search()
        }

        func search() {
            model.window = window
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

/// Passive pull-down observer for WKWebView / custom-canvas shells (zero `UIRefreshControl` on `WKScrollView`).
private struct LAAStaffPullDownObserver: UIViewRepresentable {
    let model: LAAStaffRefreshModel
    let enabled: Bool
    let topZoneHeight: CGFloat
    let scrollViewProvider: (@MainActor () -> UIScrollView?)?
    let action: @MainActor @Sendable () async -> Void

    func makeUIView(context: Context) -> ObserverView {
        ObserverView(model: model, enabled: enabled, topZoneHeight: topZoneHeight,
                     scrollViewProvider: scrollViewProvider, action: action)
    }

    func updateUIView(_ view: ObserverView, context: Context) {
        view.configure(enabled: enabled, topZoneHeight: topZoneHeight,
                       scrollViewProvider: scrollViewProvider, action: action)
    }

    static func dismantleUIView(_ view: ObserverView, coordinator: ()) {
        view.teardown()
    }

    final class ObserverView: UIView, UIGestureRecognizerDelegate {
        private let model: LAAStaffRefreshModel
        private var enabled: Bool
        private var topZoneHeight: CGFloat
        private var scrollViewProvider: (@MainActor () -> UIScrollView?)?
        private var action: @MainActor @Sendable () async -> Void
        private weak var attachedHost: UIView?
        private var panGesture: UIPanGestureRecognizer?
        private weak var observedScroll: UIScrollView?
        private var offsetObservation: NSKeyValueObservation?
        private var scrollAttachRetries = 0
        private var kvoPullActive = false

        init(model: LAAStaffRefreshModel, enabled: Bool, topZoneHeight: CGFloat,
             scrollViewProvider: (@MainActor () -> UIScrollView?)?,
             action: @escaping @MainActor @Sendable () async -> Void) {
            self.model = model
            self.enabled = enabled
            self.topZoneHeight = topZoneHeight
            self.scrollViewProvider = scrollViewProvider
            self.action = action
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) { nil }

        func configure(enabled: Bool, topZoneHeight: CGFloat,
                       scrollViewProvider: (@MainActor () -> UIScrollView?)?,
                       action: @escaping @MainActor @Sendable () async -> Void) {
            self.enabled = enabled
            self.topZoneHeight = topZoneHeight
            self.scrollViewProvider = scrollViewProvider
            self.action = action
            model.window = window
            if !enabled {
                kvoPullActive = false
                model.cancelPull()
            }
            attachPanIfNeeded()
            attachScrollObserverIfNeeded()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            model.window = window
            if window == nil {
                detachPan()
                detachScrollObserver()
                model.disappeared()
            } else {
                scrollAttachRetries = 0
                attachPanIfNeeded()
                attachScrollObserverIfNeeded()
            }
        }

        func teardown() {
            detachPan()
            detachScrollObserver()
            model.disappeared()
        }

        /// Attach to `superview?.superview` because a `UIViewRepresentable`'s direct `superview` is
        /// SwiftUI's private `UIKitPlatformViewHost` sibling wrapper, which receives no sibling touches.
        private func attachPanIfNeeded() {
            guard scrollViewProvider == nil else {
                detachPan()
                return
            }
            guard let host = superview?.superview else { return }
            if attachedHost === host, panGesture != nil { return }
            detachPan()
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.cancelsTouchesInView = false
            pan.delaysTouchesBegan = false
            pan.delaysTouchesEnded = false
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            host.addGestureRecognizer(pan)
            attachedHost = host
            panGesture = pan
        }

        private func detachPan() {
            if let host = attachedHost, let pan = panGesture {
                host.removeGestureRecognizer(pan)
            }
            attachedHost = nil
            panGesture = nil
        }

        private func attachScrollObserverIfNeeded() {
            guard let provider = scrollViewProvider else {
                detachScrollObserver()
                return
            }
            guard let scroll = provider() else {
                guard scrollAttachRetries < 20 else { return }
                scrollAttachRetries += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                    self?.attachScrollObserverIfNeeded()
                }
                return
            }
            if observedScroll === scroll, offsetObservation != nil { return }
            detachScrollObserver()
            observedScroll = scroll
            // Read-only KVO + passive panGestureRecognizer target on WKScrollView (zero UIRefreshControl,
            // zero delegate mutation, and never setting model.scroll so web floor stays constant).
            scroll.panGestureRecognizer.addTarget(self, action: #selector(handleScrollPan(_:)))
            offsetObservation = scroll.observe(\.contentOffset, options: [.new]) { [weak self] scrollView, _ in
                Task { @MainActor [weak self, weak scrollView] in
                    guard let self, let scrollView else { return }
                    self.handleScrollOffset(scrollView)
                }
            }
        }

        private func detachScrollObserver() {
            observedScroll?.panGestureRecognizer.removeTarget(self, action: #selector(handleScrollPan(_:)))
            offsetObservation?.invalidate()
            offsetObservation = nil
            observedScroll = nil
            kvoPullActive = false
        }

        @objc private func handleScrollPan(_ pan: UIPanGestureRecognizer) {
            guard let scroll = observedScroll else { return }
            if pan.state == .cancelled || pan.state == .failed {
                kvoPullActive = false
                model.cancelPull()
                return
            }
            handleScrollOffset(scroll, ended: pan.state == .ended)
        }

        private func handleScrollOffset(_ scrollView: UIScrollView, ended: Bool = false) {
            guard enabled, scrollView.bounces, !model.isRefreshing else { return }
            model.window = window
            let pull = -(scrollView.contentOffset.y + scrollView.adjustedContentInset.top)
            let dragging = !ended && (scrollView.isTracking || scrollView.isDragging)
            if dragging, pull > 2 {
                kvoPullActive = true
                model.touched(true)
                model.pulled(pull, manualThresholdCue: true)
            } else if kvoPullActive {
                if !dragging {
                    kvoPullActive = false
                    model.commitManualPullIfReady(action: action)
                } else if pull <= 1 {
                    kvoPullActive = false
                    model.cancelPull()
                }
            }
        }

        /// Rejects touches outside the top band and touches inside any scrolled `UIScrollView`
        /// (including nested DOM scroll views) so scrolling back up never triggers a false refresh.
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard gestureRecognizer === panGesture,
                  enabled, scrollViewProvider == nil, !model.isRefreshing,
                  let window,
                  touch.location(in: window).y <= window.safeAreaInsets.top + topZoneHeight else { return false }
            var current = touch.view
            while let view = current, view !== attachedHost {
                if let scroll = view as? UIScrollView,
                   scroll.contentOffset.y + scroll.adjustedContentInset.top > 1 {
                    return false
                }
                current = view.superview
            }
            return true
        }

        override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard gestureRecognizer === panGesture,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  enabled, scrollViewProvider == nil, !model.isRefreshing,
                  let window else { return false }
            model.window = window
            let velocity = pan.velocity(in: window)
            return velocity.y > 20 && velocity.y > abs(velocity.x) * 1.4
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
            guard enabled, scrollViewProvider == nil else { return }
            model.window = window
            let dy = max(0, pan.translation(in: window ?? pan.view).y)
            switch pan.state {
            case .began, .changed:
                if dy > 1 {
                    model.touched(true)
                    model.pulled(dy, manualThresholdCue: true)
                } else if model.phase == .pulling {
                    model.cancelPull()
                }
            case .ended:
                if dy <= 1 {
                    model.cancelPull()
                } else {
                    model.pulled(dy, manualThresholdCue: true)
                    model.commitManualPullIfReady(action: action)
                }
            case .cancelled, .failed:
                model.cancelPull()
            default:
                break
            }
        }
    }
}

private struct LAAStaffRefreshModifier: ViewModifier {
    let artwork: LAAStaffRefreshArtwork
    let visiting: Binding<Bool>?
    let action: @MainActor @Sendable () async -> Void
    @State private var model = LAAStaffRefreshModel()

    private var isVisiting: Bool { model.phase != .idle }

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .refreshable { await model.run(action) }
                .onScrollGeometryChange(for: CGFloat.self) { -($0.contentOffset.y + $0.contentInsets.top) } action: { _, pull in
                    model.pulled(pull)
                }
                .onScrollPhaseChange { _, phase in model.touched(phase == .tracking || phase == .interacting) }
                .background { LAAStaffRefreshProbe(model: model) }
                .overlay { LAAStaffRefreshScene(model: model, artwork: artwork) }
                .onChange(of: isVisiting, initial: true) { _, active in
                    visiting?.wrappedValue = active
                }
                .onDisappear {
                    model.disappeared()
                    visiting?.wrappedValue = false
                }
        } else {
            // iOS 17 has no scroll-geometry pull hook; keep the system's own refresh spinner.
            content.refreshable { await action() }
        }
    }
}

private struct LAAStaffPullDownModifier: ViewModifier {
    let artwork: LAAStaffRefreshArtwork
    let enabled: Bool
    let topZoneHeight: CGFloat
    let visiting: Binding<Bool>?
    let scrollViewProvider: (@MainActor () -> UIScrollView?)?
    let action: @MainActor @Sendable () async -> Void
    @State private var model = LAAStaffRefreshModel()

    private var isVisiting: Bool { model.phase != .idle }

    func body(content: Content) -> some View {
        content
            .background {
                LAAStaffPullDownObserver(
                    model: model,
                    enabled: enabled,
                    topZoneHeight: topZoneHeight,
                    scrollViewProvider: scrollViewProvider,
                    action: action
                )
            }
            .overlay {
                LAAStaffRefreshScene(model: model, artwork: artwork)
            }
            .accessibilityAction(named: Text("Refresh")) {
                guard enabled, !model.isRefreshing else { return }
                Task { @MainActor in
                    await model.run(action)
                }
            }
            .onChange(of: isVisiting, initial: true) { _, active in
                visiting?.wrappedValue = active
            }
            .onDisappear {
                model.disappeared()
                visiting?.wrappedValue = false
            }
    }
}
#endif

public extension View {
    /// Native SwiftUI `.refreshable`, shown on iPhone as the assigned staff mascot dropping out of
    /// the Dynamic Island. Falls back to standard `.refreshable` on Mac Catalyst, macOS, watchOS, and iOS 17.
    @ViewBuilder
    func laaStaffRefreshable(
        _ artwork: LAAStaffRefreshArtwork,
        visiting: Binding<Bool>? = nil,
        action: @escaping @MainActor @Sendable () async -> Void
    ) -> some View {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        modifier(LAAStaffRefreshModifier(artwork: artwork, visiting: visiting, action: action))
        #else
        refreshable { await action() }
        #endif
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    /// Pull-down Dynamic Island mascot refresh for WKWebView / custom-canvas shells that cannot use
    /// `UIRefreshControl` on `WKScrollView` (avoiding iOS 27 `_delayTouch:forEvent:` collisions).
    @ViewBuilder
    func laaStaffPullDownRefreshable(
        _ artwork: LAAStaffRefreshArtwork,
        enabled: Bool = true,
        topZoneHeight: CGFloat = 140,
        visiting: Binding<Bool>? = nil,
        scrollViewProvider: (@MainActor () -> UIScrollView?)? = nil,
        action: @escaping @MainActor @Sendable () async -> Void
    ) -> some View {
        modifier(LAAStaffPullDownModifier(
            artwork: artwork,
            enabled: enabled,
            topZoneHeight: topZoneHeight,
            visiting: visiting,
            scrollViewProvider: scrollViewProvider,
            action: action
        ))
    }
    #else
    /// No-op passthrough on macOS, Mac Catalyst, and watchOS where Dynamic Island pull-down does not apply.
    func laaStaffPullDownRefreshable(
        _ artwork: LAAStaffRefreshArtwork,
        enabled: Bool = true,
        topZoneHeight: CGFloat = 140,
        visiting: Binding<Bool>? = nil,
        action: @escaping @MainActor @Sendable () async -> Void
    ) -> some View {
        self
    }
    #endif
}
