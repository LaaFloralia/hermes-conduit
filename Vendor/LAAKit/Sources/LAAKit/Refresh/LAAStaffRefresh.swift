import ImageIO
import LAATokens
import SwiftUI
#if canImport(UIKit) && !os(watchOS)
import UIKit
#endif
#if DEBUG
import os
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
    /// Pull distance in points at which the native bridge commits a refresh while the finger is down.
    /// Triggers standard pull-to-refresh cleanly below 130 pt while avoiding accidental short peeks
    /// under ~70–85 pt (UIKit's `UIRefreshControl` on iOS 27.2 `HostingScrollView` does not fire
    /// `.valueChanged` until ~190 pt).
    public static let nativePullTriggerThreshold: CGFloat = 96
    /// Kept for source compatibility; equals `nativePullTriggerThreshold`.
    public static let nativePullBackstopThreshold: CGFloat = nativePullTriggerThreshold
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
    public static var events: [String] = []
    private static let logger = Logger(subsystem: "com.laa.kit", category: "StaffRefresh")

    public static func record(_ event: String) {
        events.append(event)
        logger.notice("\(event, privacy: .public)")
    }

    public static func reset() {
        trace.removeAll()
        lowest = 0
        events.removeAll()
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
    @ObservationIgnored private var runToken: UInt64 = 0
    @ObservationIgnored private var activeRunToken: UInt64?
    /// Pre-commit resting top inset, frozen while refreshing (or while a commit is pending before
    /// `run()` starts on the next MainActor turn) so UIKit's `+60 pt` refresh-control inset jump
    /// never subtracts from the pull distance in a single frame.
    @ObservationIgnored private var restingContentInsetTop: CGFloat?
    @ObservationIgnored private var commitInsetLocked = false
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
    public var isTouching: Bool { touching }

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

    /// Resumes the release waiter only when `token` still owns the active run, so a cancelled
    /// stale run can never wake a newer run's waiter.
    private func resumeReleaseWaiter(for token: UInt64) {
        guard activeRunToken == token else { return }
        resumeReleaseWaiter()
    }

    /// Cancels any in-flight run and resets the model to idle. Used when the hosting view goes
    /// away so a stale run can never mutate a later refresh.
    public func cancelActiveRun() {
        runToken &+= 1
        activeRunToken = nil
        refreshing = false
        touching = false
        pull = 0
        crossedThreshold = false
        workingBegan = nil
        restingContentInsetTop = nil
        commitInsetLocked = false
        resumeReleaseWaiter()
        if phase != .idle { enter(.idle) }
    }

    public func touched(_ now: Bool) {
        touching = now
        if !now {
            if refreshing, phase == .pulling { letGo(for: activeRunToken) }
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
        restingContentInsetTop = nil
        commitInsetLocked = false
        if phase != .idle { enter(.idle) }
    }

    /// Freezes `restingContentInsetTop` synchronously at commit time (before `control.beginRefreshing()`
    /// or `runner.trigger`'s unstructured `Task` begins) so an immediate `+60 pt` inset callback cannot
    /// overwrite the resting baseline.
    func lockRestingInsetForCommit() {
        commitInsetLocked = true
    }

    /// Releases the synchronous commit inset lock once the run ends or tears down.
    func unlockRestingInsetAfterCommit() {
        commitInsetLocked = false
    }

    /// Feeds a scroll-geometry sample into the model and returns the effective pull distance.
    /// While refreshing or commit-locked, the resting inset stays frozen at its pre-commit value
    /// so UIKit adding `+60 pt` to `contentInsets.top` when `UIRefreshControl` begins refreshing
    /// does not bounce the mascot upward by 3–5 pt in a single frame.
    @discardableResult
    public func pulled(contentOffsetY: CGFloat, contentInsetTop: CGFloat) -> CGFloat {
        let effectivePull: CGFloat
        if refreshing || commitInsetLocked {
            effectivePull = max(0, -(contentOffsetY + (restingContentInsetTop ?? contentInsetTop)))
        } else {
            restingContentInsetTop = contentInsetTop
            effectivePull = max(0, -(contentOffsetY + contentInsetTop))
        }
        pulled(effectivePull)
        return effectivePull
    }

    /// Light haptic cue when the native bridge commits a refresh from a pull.
    func fireNativeCommitHaptic() {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        thresholdCue.impactOccurred(intensity: 0.55)
        #endif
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
        runToken &+= 1
        let myToken = runToken
        activeRunToken = myToken
        workingBegan = nil
        refreshing = true
        crossedThreshold = false
        if phase != .pulling { enter(.pulling) } // Started without a finger, e.g. by VoiceOver.
        if !touching { letGo(for: myToken) }
        await action()
        guard activeRunToken == myToken else { return }
        if Task.isCancelled {
            cancelRunIfCurrent(myToken)
            return
        }
        // If the user is still holding the pull when `action()` finishes, wait until finger release
        // so the figure always completes its fall to the list floor and stays for the full visit.
        if touching, !Task.isCancelled {
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    if !touching || Task.isCancelled || activeRunToken != myToken {
                        continuation.resume()
                    } else {
                        resumeReleaseWaiter()
                        releaseWaiter = continuation
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.resumeReleaseWaiter(for: myToken)
                }
            }
        }
        guard activeRunToken == myToken else { return }
        if Task.isCancelled {
            cancelRunIfCurrent(myToken)
            return
        }
        if phase == .pulling { letGo(for: myToken) }
        // Dwell at least `shortestStay` after landing, even if the timer coalesces or fires early.
        let stayStart = workingBegan ?? Date()
        while activeRunToken == myToken, !Task.isCancelled {
            let remaining = LAAStaffRefreshMotion.shortestStay - Date().timeIntervalSince(stayStart)
            if remaining <= 0 { break }
            try? await Task.sleep(for: .seconds(remaining))
        }
        guard activeRunToken == myToken else { return }
        if Task.isCancelled {
            cancelRunIfCurrent(myToken)
            return
        }
        let from = pose(at: Date(), still: false).bottom
        refreshing = false
        workingBegan = nil
        activeRunToken = nil
        enter(.leaving(from: from))
        let entered = since
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(LAAStaffRefreshMotion.exit))
            if let self, self.since == entered, !self.refreshing {
                self.enter(.idle)
            }
        }
        // The list starts to close as the figure leaves the ground, not before.
        try? await Task.sleep(for: .seconds(LAAStaffRefreshMotion.crouch))
    }

    private func cancelRunIfCurrent(_ token: UInt64) {
        guard activeRunToken == token else { return }
        activeRunToken = nil
        refreshing = false
        workingBegan = nil
        enter(.idle)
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

    private func letGo(for token: UInt64? = nil) {
        workingBegan = Date()
        enter(.working(from: pose(at: Date(), still: false).bottom))
        let entered = since
        #if os(iOS) && !targetEnvironment(macCatalyst)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(LAAStaffRefreshMotion.fall))
            guard let self, self.since == entered else { return }
            if let token, self.activeRunToken != token { return }
            self.landing.impactOccurred(intensity: 0.7)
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

// MARK: - Refresh runner (unstructured task, immune to SwiftUI view re-evaluation)

/// Owns a refresh in an unstructured `Task` so SwiftUI view re-evaluation or parent structured
/// task cancellation cannot abort the mascot mid-pull. Also guards against double-firing.
@MainActor
public final class LAAStaffRefreshRunner {
    public let model: LAAStaffRefreshModel
    private var activeTask: Task<Void, Never>?
    private var runID = UUID()
    private var activeEndRefreshing: (@MainActor () -> Void)?
    /// Bridge-owned hooks: the bridge view installs and clears these; `teardown()` leaves them alone.
    var onInteractionBegan: (@MainActor () -> Void)?
    var onPullObserved: (@MainActor (CGFloat, Bool) -> Void)?

    public init(model: LAAStaffRefreshModel) {
        self.model = model
    }

    public convenience init() {
        self.init(model: LAAStaffRefreshModel())
    }

    public var isRunning: Bool { activeTask != nil }

    /// Starts a refresh. Returns `false` when a refresh is already active (zero double-firing).
    @discardableResult
    public func trigger(isTouching: Bool,
                        action: @escaping @MainActor @Sendable () async -> Void,
                        onFinished: @escaping @MainActor () -> Void = {}) -> Bool {
        guard !model.isRefreshing, activeTask == nil else { return false }
        model.lockRestingInsetForCommit()
        model.touched(isTouching)
        let id = UUID()
        runID = id
        activeEndRefreshing = onFinished
        // Unstructured on purpose: a structured `.refreshable` task is cancelled whenever SwiftUI
        // re-evaluates the owning view, which is exactly what aborts the mascot mid-pull.
        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.model.run(action)
            if self.runID == id {
                self.activeTask = nil
                self.model.unlockRestingInsetAfterCommit()
                let end = self.activeEndRefreshing
                self.activeEndRefreshing = nil
                end?()
            }
        }
        return true
    }

    /// Cancels the active run, resets the model, and ends any active refresh control.
    public func teardown(onEndRefreshing: (@MainActor () -> Void)? = nil) {
        runID = UUID()
        activeTask?.cancel()
        activeTask = nil
        let end = activeEndRefreshing
        activeEndRefreshing = nil
        model.cancelActiveRun()
        end?()
        onEndRefreshing?()
    }
}

// MARK: - Scroll control attachment & restoration

/// Minimal scroll-view surface needed to install and restore a refresh control. Kept internal so
/// the binder can be unit-tested on macOS and iOS without UIKit.
@MainActor
protocol LAAStaffRefreshScrollBinding<Control>: AnyObject {
    associatedtype Control: AnyObject
    var installedRefreshControl: Control? { get set }
    var alwaysBounceVertical: Bool { get set }
}

/// Installs a refresh control on a scroll view while remembering the previous control and bounce
/// state, and restores them on `detach()` without clobbering an externally replaced control.
@MainActor
final class LAAStaffRefreshControlBinder<Scroll: LAAStaffRefreshScrollBinding> {
    private weak var scroll: Scroll?
    private var installedControl: Scroll.Control?
    private var previousRefreshControl: Scroll.Control?
    private var previousAlwaysBounceVertical: Bool?

    init() {}

    func attach(_ control: Scroll.Control, to scroll: Scroll) {
        if self.scroll === scroll, installedControl === control { return }
        if self.scroll != nil { detach() }
        previousRefreshControl = scroll.installedRefreshControl
        previousAlwaysBounceVertical = scroll.alwaysBounceVertical
        scroll.installedRefreshControl = control
        scroll.alwaysBounceVertical = true
        self.scroll = scroll
        installedControl = control
    }

    func detach() {
        if let scroll {
            if scroll.installedRefreshControl === installedControl {
                scroll.installedRefreshControl = previousRefreshControl
            }
            if let previousAlwaysBounceVertical {
                scroll.alwaysBounceVertical = previousAlwaysBounceVertical
            }
        }
        scroll = nil
        installedControl = nil
        previousRefreshControl = nil
        previousAlwaysBounceVertical = nil
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
extension UIScrollView: LAAStaffRefreshScrollBinding {
    var installedRefreshControl: UIRefreshControl? {
        get { refreshControl }
        set { refreshControl = newValue }
    }
}

// MARK: - Live iOS Scene & Artwork Loader

private enum LAAStaffRefreshArtworkLoader {
    @MainActor
    static func load(_ artwork: LAAStaffRefreshArtwork, colorScheme: ColorScheme = .light) async -> Image? {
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
            let traits = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
            guard let uiImage = UIImage(named: name, in: bundle, compatibleWith: traits),
                  let rawCG = uiImage.cgImage else { return nil }
            let cg = await Task.detached(priority: .utility) { () -> CGImage? in
                LAAStaffRefreshFrame.trimmed(rawCG)
            }.value
            return cg.map { Image(decorative: $0, scale: 3) }
        }
    }
}

private struct ArtworkLoadKey: Equatable {
    let artwork: LAAStaffRefreshArtwork
    let isDark: Bool
}

private struct LAAStaffRefreshScene: View {
    let model: LAAStaffRefreshModel
    let artwork: LAAStaffRefreshArtwork
    @Environment(\.laaPalette) private var basePalette
    @Environment(\.colorScheme) private var scheme
    private var palette: LAAPalette { basePalette.matching(scheme) }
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
        .task(id: ArtworkLoadKey(artwork: artwork, isDark: scheme == .dark)) {
            portrait = await LAAStaffRefreshArtworkLoader.load(artwork, colorScheme: scheme)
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

/// Attaches a real `UIRefreshControl` to the host scroll view and feeds the runner. The control's
/// spinner is hidden; the mascot scene is the only visible indicator. Restores any pre-existing
/// control and `alwaysBounceVertical` state on detach.
struct LAAStaffRefreshBridge: UIViewRepresentable {
    let runner: LAAStaffRefreshRunner
    let action: @MainActor @Sendable () async -> Void

    func makeUIView(context: Context) -> BridgeView {
        BridgeView(runner: runner, action: action)
    }

    func updateUIView(_ view: BridgeView, context: Context) {
        view.update(action: action)
        view.search()
    }

    static func dismantleUIView(_ view: BridgeView, coordinator: ()) {
        view.detach()
    }

    final class BridgeView: UIView {
        private let runner: LAAStaffRefreshRunner
        private var action: @MainActor @Sendable () async -> Void
        private let controlFactory: @MainActor () -> UIRefreshControl
        private let binder = LAAStaffRefreshControlBinder<UIScrollView>()
        private weak var attachedScroll: UIScrollView?
        private weak var control: UIRefreshControl?
        private var searches = 0
        private var retryWorkItem: DispatchWorkItem?
        private var refreshControlObservation: NSKeyValueObservation?
        private var isReattachingControl = false

        init(runner: LAAStaffRefreshRunner, action: @escaping @MainActor @Sendable () async -> Void,
             controlFactory: @escaping @MainActor () -> UIRefreshControl = UIRefreshControl.init) {
            self.runner = runner
            self.action = action
            self.controlFactory = controlFactory
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            installRunnerCallbacks()
        }

        required init?(coder: NSCoder) { nil }

        private func installRunnerCallbacks() {
            runner.onInteractionBegan = { [weak self] in self?.ensureAttached() }
            runner.onPullObserved = { [weak self] pull, touching in self?.handlePullObserved(pull, touching: touching) }
        }

        func update(action: @escaping @MainActor @Sendable () async -> Void) {
            self.action = action
        }

        private var isValidlyAttached: Bool {
            guard let scroll = attachedScroll, let window, scroll.window === window,
                  let control, scroll.refreshControl === control else { return false }
            return true
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            runner.model.window = window
            if window == nil {
                detach()
                return
            }
            installRunnerCallbacks()
            searches = 0
            ensureAttached()
        }

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            if window != nil, !isValidlyAttached { ensureAttached() }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if window != nil, !isValidlyAttached { ensureAttached() }
        }

        func search() {
            ensureAttached()
        }

        func ensureAttached() {
            runner.model.window = window
            guard let window else {
                cancelRetry()
                return
            }
            if isValidlyAttached {
                cancelRetry()
                searches = 0
                return
            }
            let own = convert(bounds, to: window)
            guard own.width > 0, own.height > 0 else {
                retry()
                return
            }
            var ancestor = superview
            var found: UIScrollView?
            while let container = ancestor, found == nil {
                found = Self.hostScroll(in: container, over: own, window: window)
                ancestor = container.superview
            }
            guard let found else {
                retry()
                return
            }
            attach(to: found)
        }

        private func cancelRetry() {
            retryWorkItem?.cancel()
            retryWorkItem = nil
        }

        /// Never permanently stops while the bridge still has a window: fast retries for the first
        /// 20 attempts, then a steady 0.5 s poll until the host scroll view appears.
        private func retry() {
            cancelRetry()
            searches += 1
            let delay = searches <= 20 ? 0.1 : 0.5
            let item = DispatchWorkItem { [weak self] in self?.search() }
            retryWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        }

        /// Picks the scroll view (including `UICollectionView` behind `List`) inside the nearest
        /// enclosing container that best covers this bridge's own frame. Walking upward from
        /// `superview` prevents attaching to another tab's scroll view, and `UITextView` and
        /// `WKScrollView` are excluded so editors and web views never receive a refresh control.
        private static func hostScroll(in root: UIView, over own: CGRect, window: UIWindow) -> UIScrollView? {
            var best: (scroll: UIScrollView, score: CGFloat)?
            func visit(_ view: UIView) {
                guard !view.isHidden, view.alpha > 0.01 else { return }
                if let scroll = view as? UIScrollView, !(scroll is UITextView),
                   !isWebKitScroll(scroll), scroll.isScrollEnabled, scroll.window === window {
                    let frame = scroll.convert(scroll.bounds, to: window)
                    let overlap = frame.intersection(own)
                    if !overlap.isNull, overlap.width > 0, overlap.height > 0 {
                        let area = overlap.width * overlap.height
                        let heightDelta = abs(frame.height - own.height)
                        let score = area - heightDelta * 0.5
                        if best == nil || score > best!.score { best = (scroll, score) }
                    }
                }
                for child in view.subviews { visit(child) }
            }
            visit(root)
            return best?.scroll
        }

        private static func isWebKitScroll(_ scroll: UIScrollView) -> Bool {
            var view: UIView? = scroll
            while let current = view {
                let name = String(describing: type(of: current))
                if name == "WKScrollView" || name == "WKWebView" { return true }
                view = current.superview
            }
            return false
        }

        func attach(to scroll: UIScrollView) {
            if attachedScroll === scroll, let control, scroll.refreshControl === control { return }
            cancelRetry()
            searches = 0
            detachControl()
            let control = controlFactory()
            control.tintColor = .clear
            control.accessibilityElementsHidden = true
            control.addTarget(self, action: #selector(handleRefresh(_:)), for: .valueChanged)
            binder.attach(control, to: scroll)
            scroll.panGestureRecognizer.addTarget(self, action: #selector(handlePan(_:)))
            attachedScroll = scroll
            self.control = control
            runner.model.scroll = scroll
            runner.model.window = window
            refreshControlObservation = scroll.observe(\.refreshControl, options: [.new]) { [weak self, weak scroll] _, _ in
                guard let self, let scroll else { return }
                if Thread.isMainThread {
                    MainActor.assumeIsolated { self.handleRefreshControlChange(on: scroll) }
                } else {
                    Task { @MainActor in self.handleRefreshControlChange(on: scroll) }
                }
            }
            #if DEBUG
            LAAStaffRefreshDebug.record("attach(scroll=\(String(describing: type(of: scroll))))")
            #endif
        }

        /// SwiftUI/UIKit can clear `refreshControl` behind our back; put ours back. An external
        /// control that replaced ours is left alone.
        private func handleRefreshControlChange(on scroll: UIScrollView) {
            guard !isReattachingControl, attachedScroll === scroll, let control else { return }
            if scroll.refreshControl == nil {
                isReattachingControl = true
                defer { isReattachingControl = false }
                scroll.refreshControl = control
                #if DEBUG
                LAAStaffRefreshDebug.record("controlCleared->reattached")
                #endif
            } else if scroll.refreshControl !== control {
                #if DEBUG
                LAAStaffRefreshDebug.record("externalControlObserved")
                #endif
            }
        }

        private func detachControl() {
            cancelRetry()
            refreshControlObservation?.invalidate()
            refreshControlObservation = nil
            if let scroll = attachedScroll {
                scroll.panGestureRecognizer.removeTarget(self, action: #selector(handlePan(_:)))
            }
            control?.removeTarget(self, action: #selector(handleRefresh(_:)), for: .valueChanged)
            binder.detach()
            attachedScroll = nil
            control = nil
            runner.model.scroll = nil
        }

        func detach() {
            let control = self.control
            let hadAttachment = attachedScroll != nil || control != nil || runner.isRunning
            detachControl()
            runner.onInteractionBegan = nil
            runner.onPullObserved = nil
            guard hadAttachment else { return }
            runner.teardown { control?.endRefreshing() }
        }

        @objc func handleRefresh(_ sender: UIRefreshControl) {
            let scroll = attachedScroll
            let touching = (scroll?.isTracking ?? false) || (scroll?.isDragging ?? false)
            #if DEBUG
            LAAStaffRefreshDebug.record("valueChanged(touching=\(touching),running=\(runner.isRunning))")
            #endif
            if runner.isRunning {
                // A redundant valueChanged while a refresh is already active must not end the
                // control early; the active run ends it when the mascot leaps back.
                return
            }
            if runner.model.isRefreshing {
                sender.endRefreshing()
                return
            }
            runner.trigger(isTouching: touching, action: action) { [weak sender] in
                sender?.endRefreshing()
            }
        }

        /// Commits a native pull once it passes `nativePullTriggerThreshold` while the finger is down,
        /// even when UIKit never delivered `.valueChanged` (iOS 27.2 `HostingScrollView` waits ~190 pt).
        func handlePullObserved(_ pull: CGFloat, touching: Bool) {
            guard touching, !runner.isRunning, !runner.model.isRefreshing,
                  pull >= LAAStaffRefreshMotion.nativePullTriggerThreshold else { return }
            ensureAttached()
            guard !runner.isRunning, !runner.model.isRefreshing else { return }
            #if DEBUG
            LAAStaffRefreshDebug.record("pullCommit(pull=\(Int(pull)),hasControl=\(control != nil))")
            #endif
            runner.model.lockRestingInsetForCommit()
            runner.model.fireNativeCommitHaptic()
            if let control, !control.isRefreshing {
                control.beginRefreshing()
            }
            let active = control
            _ = runner.trigger(isTouching: true, action: action) { [weak active] in
                active?.endRefreshing()
            }
        }

        @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
            switch pan.state {
            case .ended, .cancelled, .failed:
                runner.model.touched(false)
            default:
                break
            }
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
    private struct ScrollGeometrySample: Equatable {
        let offsetY: CGFloat
        let insetTop: CGFloat
    }

    let artwork: LAAStaffRefreshArtwork
    let visiting: Binding<Bool>?
    let action: @MainActor @Sendable () async -> Void
    @State private var runner = LAAStaffRefreshRunner()

    private var isVisiting: Bool { runner.model.phase != .idle }

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollGeometryChange(for: ScrollGeometrySample.self) {
                    ScrollGeometrySample(offsetY: $0.contentOffset.y, insetTop: $0.contentInsets.top)
                } action: { _, sample in
                    let pull = runner.model.pulled(contentOffsetY: sample.offsetY, contentInsetTop: sample.insetTop)
                    runner.onPullObserved?(pull, runner.model.isTouching)
                }
                .onScrollPhaseChange { _, phase in
                    let touching = (phase == .tracking || phase == .interacting)
                    if touching { runner.onInteractionBegan?() }
                    runner.model.touched(touching)
                }
                .background { LAAStaffRefreshBridge(runner: runner, action: action) }
                .overlay { LAAStaffRefreshScene(model: runner.model, artwork: artwork) }
                .accessibilityAction(named: Text("Refresh")) {
                    _ = runner.trigger(isTouching: false, action: action)
                }
                .onChange(of: isVisiting, initial: true) { _, active in
                    visiting?.wrappedValue = active
                }
                .onDisappear {
                    runner.teardown()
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
