#if LAA_BUILD
import SwiftUI
import UIKit

/// Send / Start one-shot bottom-right gradual crystalline permeation effect
/// (BUS-452; owner 2026-12-05, modeled on Higgsfield 25–26s).
///
/// Hosted directly on the active key `UIWindow.layer` via
/// `LAASendEffectCoordinator` so the effect:
/// 1. NEVER disappears when SwiftUI swaps `Button` <-> `Menu` or dismisses a
///    sheet (`LAAWorkSessionLauncher`, `ComposerFullEditor`),
/// 2. On iPhone when sending with the software keyboard open, dismisses the
///    keyboard cleanly and waits until AFTER `keyboardDidHide` plus a crisp
///    staggered delay (`postKeyboardDismissDelay`) before permeating outward
///    from the bottom-right Send button corner,
/// 3. When no software keyboard is open (Mac, hardware keyboard, voice, or
///    already-hidden keyboard), ignites immediately from bottom-right,
/// 4. Plays strictly once per send within `LAASendEffectStyle.maxDuration`
///    (<= 1.0 s from ignition), using pure Core Animation layers and a single
///    LAA luminous blue hue (#3487F8), falling back to an in-place color-only
///    pulse under Reduce Motion.
struct LAASendEffect: UIViewRepresentable {
    /// One send's request to play. A send plays strictly once across all inputs.
    struct Request: Equatable {
        let id: UUID
        let at: CFTimeInterval
        init(id: UUID = UUID(), at: CFTimeInterval = CACurrentMediaTime()) { self.id = id; self.at = at }
    }

    var request: Request?
    var color: Color
    /// Kept for source compatibility with older call sites; burst uses single blue.
    var rim: Color
    var reduceMotion: Bool
    var style: LAASendEffectStyle = .current

    /// Direct window-hosted trigger used by every Chat and Session send/start
    /// path (button tap and keyboard Return/Enter).
    @MainActor
    @discardableResult
    static func trigger(
        id: UUID = UUID(),
        reduceMotion: Bool = UIAccessibility.isReduceMotionEnabled,
        style: LAASendEffectStyle = .current,
        window: UIWindow? = nil,
        origin: CGPoint? = nil,
        lowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    ) -> Bool {
        let request = Request(id: id)
        return LAASendEffectCoordinator.shared.trigger(
            request,
            reduceMotion: reduceMotion,
            style: style,
            window: window,
            origin: origin,
            lowPower: lowPower
        )
    }

    func makeUIView(context: Context) -> LAASendEffectView {
        let view = LAASendEffectView()
        view.seenRequest = request?.id
        return view
    }

    func updateUIView(_ view: LAASendEffectView, context: Context) {
        view.receive(request, color: UIColor(color), reduceMotion: reduceMotion, style: style)
    }
}

/// Window-level coordinator owning the active bottom-right crystalline permeation
/// effect and iPhone software keyboard dismissal timing so the wave permeates cleanly
/// from bottom-right with a staggered beat after the keyboard finishes hiding.
@MainActor
final class LAASendEffectCoordinator: NSObject, CAAnimationDelegate {
    static let shared = LAASendEffectCoordinator()

    private struct PendingBurst {
        let token: UInt64
        weak var window: UIWindow?
        let color: UIColor
        let reduceMotion: Bool
        let style: LAASendEffectStyle
        let lowPower: Bool
        var awaitingKeyboardHide: Bool
    }

    private(set) var activeBurst: CALayer?
    private(set) var startedAt: CFTimeInterval = 0
    private(set) var lastOrigin: CGPoint = .zero
    private var activeBurstToken: UInt64 = 0

    /// Pending burst waiting for iPhone software keyboard dismissal + staggered beat.
    private var pendingBurst: PendingBurst?
    private var pendingToken: UInt64 = 0
    private var pendingWorkItem: DispatchWorkItem?
    var hasPendingBurst: Bool { pendingBurst != nil }

    /// Latest software keyboard end frame in screen coordinates while visible.
    private var keyboardScreenFrame: CGRect?
    /// True between `keyboardWillHide` and `keyboardDidHide` (bounded so a missed
    /// UIKit notification can never leave future triggers stuck waiting).
    private var isKeyboardDismissing = false
    private var keyboardDismissingUntil: CFTimeInterval = 0
    /// Estimated completion time of the current keyboard hide animation.
    private var keyboardHideDuration: CFTimeInterval = 0.25
    private var observersInstalled = false
    private var observers: [NSObjectProtocol] = []

    /// Test seams for deterministic keyboard timing verification.
    var keyboardOcclusionOverride: CGFloat?
    var keyboardDismissingOverride: Bool?
    var postKeyboardDismissDelayOverride: CFTimeInterval?
    var keyboardHideFallbackDelayOverride: CFTimeInterval?

    override init() {
        super.init()
        installKeyboardObserversIfNeeded()
    }

    func installKeyboardObserversIfNeeded() {
        guard !observersInstalled else { return }
        observersInstalled = true
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { [weak self] note in
            let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
            Task { @MainActor [weak self] in
                guard let self, let frame, frame.height > 1 else { return }
                self.keyboardScreenFrame = frame
                self.isKeyboardDismissing = false
                self.keyboardDismissingUntil = 0
            }
        })
        observers.append(center.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { [weak self] note in
            let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
            Task { @MainActor [weak self] in
                guard let self, let frame else { return }
                if frame.height > 1 {
                    self.keyboardScreenFrame = frame
                }
            }
        })
        observers.append(center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] note in
            let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isKeyboardDismissing = true
                let effective = (duration != nil && duration! > 0 && duration! < 1.0) ? duration! : 0.25
                self.keyboardHideDuration = effective
                self.keyboardDismissingUntil = CACurrentMediaTime() + max(0.45, effective + 0.30)
                self.keyboardScreenFrame = nil
            }
        })
        observers.append(center.addObserver(forName: UIResponder.keyboardDidHideNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleKeyboardDidHide()
            }
        })
    }

    /// Computes live software keyboard overlap (in points) over `window`.
    func keyboardOcclusionHeight(in window: UIWindow) -> CGFloat {
        if let override = keyboardOcclusionOverride {
            return max(0, override)
        }
        guard let screenFrame = keyboardScreenFrame, screenFrame.height > 1 else { return 0 }
        let local = window.convert(screenFrame, from: nil)
        return max(0, window.bounds.maxY - local.minY)
    }

    /// Whether the trigger should wait for iPhone software keyboard dismissal
    /// before permeating outward from bottom-right.
    func needsPostKeyboardDismissDelay(in window: UIWindow, now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
        if let dismissing = keyboardDismissingOverride, dismissing { return true }
        if isKeyboardDismissing {
            if now < keyboardDismissingUntil { return true }
            isKeyboardDismissing = false
            keyboardDismissingUntil = 0
        }
        return keyboardOcclusionHeight(in: window) > 24
    }

    /// Called automatically on `UIResponder.keyboardDidHideNotification` (and
    /// directly by unit tests) to schedule the crisp staggered post-dismiss beat.
    func handleKeyboardDidHide() {
        isKeyboardDismissing = false
        keyboardDismissingUntil = 0
        keyboardScreenFrame = nil
        guard var pending = pendingBurst, pending.awaitingKeyboardHide else { return }
        pending.awaitingKeyboardHide = false
        pendingBurst = pending
        let delay = max(0, postKeyboardDismissDelayOverride ?? pending.style.postKeyboardDismissDelay)
        schedulePendingDelivery(token: pending.token, delay: delay)
    }

    private func schedulePendingDelivery(token: UInt64, delay: CFTimeInterval) {
        pendingWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.deliverPendingBurst(token: token)
            }
        }
        pendingWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func deliverPendingBurst(token: UInt64) {
        guard let pending = pendingBurst, pending.token == token else { return }
        pendingBurst = nil
        pendingWorkItem = nil
        guard let window = pending.window ?? resolveKeyWindow() else { return }
        play(
            on: window.layer,
            viewportSize: window.bounds.size,
            safeAreaInsets: window.safeAreaInsets,
            traits: window.traitCollection,
            color: pending.color,
            reduceMotion: pending.reduceMotion,
            style: pending.style,
            lowPower: pending.lowPower
        )
    }

    private func resolveKeyWindow() -> UIWindow? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .sorted { a, b in
                (a.activationState == .foregroundActive ? 0 : 1) < (b.activationState == .foregroundActive ? 0 : 1)
            }
        for scene in scenes {
            if let key = scene.windows.first(where: { $0.isKeyWindow && !$0.isHidden && $0.windowLevel == .normal }) {
                return key
            }
            if let normal = scene.windows.first(where: { !$0.isHidden && $0.windowLevel == .normal }) {
                return normal
            }
        }
        return nil
    }

    @discardableResult
    func trigger(
        _ request: LAASendEffect.Request,
        reduceMotion: Bool,
        style: LAASendEffectStyle = .current,
        window explicitWindow: UIWindow? = nil,
        origin explicitOrigin: CGPoint? = nil,
        color: UIColor = UIColor(LAAColor.link),
        now: CFTimeInterval = CACurrentMediaTime(),
        lowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    ) -> Bool {
        guard LAASendEffectView.claim(request, now: now) else { return false }
        guard let targetWindow = explicitWindow ?? resolveKeyWindow() else { return false }

        if needsPostKeyboardDismissDelay(in: targetWindow) {
            cancelPendingBurst()
            clearBurst()
            pendingToken &+= 1
            let token = pendingToken
            // While the software keyboard is open, the Send button sits above
            // the keyboard and will settle to the bottom-right corner after
            // dismissal, so never lock onto the pre-dismiss Y coordinate.
            pendingBurst = PendingBurst(
                token: token,
                window: targetWindow,
                color: color,
                reduceMotion: reduceMotion,
                style: style,
                lowPower: lowPower,
                awaitingKeyboardHide: true
            )
            #if !targetEnvironment(macCatalyst)
            // Ensure the iPhone software keyboard cleanly retracts even from call
            // sites that did not synchronously clear a focus binding first.
            if keyboardOcclusionOverride == nil && keyboardDismissingOverride == nil && !isKeyboardDismissing {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
            #endif
            let postDelay = max(0, postKeyboardDismissDelayOverride ?? style.postKeyboardDismissDelay)
            let fallback = keyboardHideFallbackDelayOverride
                ?? max(style.keyboardHideFallbackDelay, keyboardHideDuration + postDelay + 0.04)
            schedulePendingDelivery(token: token, delay: max(postDelay, fallback))
            return true
        }

        cancelPendingBurst()
        play(
            on: targetWindow.layer,
            viewportSize: targetWindow.bounds.size,
            safeAreaInsets: targetWindow.safeAreaInsets,
            traits: targetWindow.traitCollection,
            color: color,
            reduceMotion: reduceMotion,
            style: style,
            origin: explicitOrigin,
            lowPower: lowPower
        )
        return true
    }

    func play(
        on host: CALayer,
        viewportSize: CGSize,
        safeAreaInsets: UIEdgeInsets,
        traits: UITraitCollection,
        color: UIColor,
        reduceMotion: Bool,
        style: LAASendEffectStyle = .current,
        origin explicitOrigin: CGPoint? = nil,
        lowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    ) {
        clearBurst()
        activeBurstToken &+= 1
        let token = activeBurstToken
        let built = LAASendEffectView.buildBurstRoot(
            viewportSize: viewportSize,
            safeAreaInsets: safeAreaInsets,
            traits: traits,
            color: color,
            reduceMotion: reduceMotion,
            style: style,
            origin: explicitOrigin,
            lowPower: lowPower,
            delegate: self,
            token: token
        )
        host.addSublayer(built.root)
        activeBurst = built.root
        startedAt = built.startedAt
        lastOrigin = built.origin
    }

    func cancelPendingBurst() {
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        pendingBurst = nil
    }

    func clearBurst() {
        let previous = activeBurst
        activeBurst = nil
        previous?.removeAllAnimations()
        previous?.removeFromSuperlayer()
    }

    func resetForTesting() {
        cancelPendingBurst()
        clearBurst()
        keyboardScreenFrame = nil
        isKeyboardDismissing = false
        keyboardDismissingUntil = 0
        keyboardOcclusionOverride = nil
        keyboardDismissingOverride = nil
        postKeyboardDismissDelayOverride = nil
        keyboardHideFallbackDelayOverride = nil
    }

    nonisolated func animationDidStop(_ anim: CAAnimation, finished flag: Bool) {
        guard flag else { return }
        let finishedToken = anim.value(forKey: LAASendEffectView.tokenKey) as? UInt64
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                guard finishedToken == nil || finishedToken == self.activeBurstToken else { return }
                self.clearBurst()
            }
        } else {
            Task { @MainActor [weak self] in
                guard let self, finishedToken == nil || finishedToken == self.activeBurstToken else { return }
                self.clearBurst()
            }
        }
    }
}

final class LAASendEffectView: UIView, CAAnimationDelegate {
    /// The last send this view has heard of, played or not.
    var seenRequest: UUID?
    /// The sends already played, newest last, across every input on screen.
    private static var played: [UUID] = []
    /// How long a request may wait for its host.
    static let freshness: CFTimeInterval = 0.25

    /// Enforces strictly one burst per send across every composer & button.
    static func claim(_ request: LAASendEffect.Request, now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
        guard now - request.at <= freshness, !played.contains(request.id) else { return false }
        played.append(request.id)
        if played.count > 24 { played.removeFirst(played.count - 24) }
        return true
    }

    /// The burst playing now on this view (or its window), if any.
    private(set) var burst: CALayer?
    /// When the burst playing now started, in media time.
    private(set) var startedAt: CFTimeInterval = 0
    /// Bottom-right origin where the last permeation wave ignited.
    private(set) var lastOrigin: CGPoint = .zero
    private var burstToken: UInt64 = 0

    static let burstName = "laa.sendBurst"
    static let tokenKey = "laa.sendBurstToken"

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        backgroundColor = .clear
        clipsToBounds = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @discardableResult
    func receive(_ request: LAASendEffect.Request?, color: UIColor, reduceMotion: Bool,
                 style: LAASendEffectStyle = .current, now: CFTimeInterval = CACurrentMediaTime(),
                 lowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled) -> Bool {
        guard let request, seenRequest != request.id else { return false }
        seenRequest = request.id
        guard Self.claim(request, now: now) else { return false }
        play(color: color, rim: color, reduceMotion: reduceMotion, style: style, lowPower: lowPower)
        return true
    }

    /// Draws the bottom-right gradual crystalline permeation wave on the window's
    /// layer, or on this view's own layer when detached (unit tests).
    func play(color: UIColor, rim: UIColor, reduceMotion: Bool, style: LAASendEffectStyle = .current,
              lowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled) {
        clearBurst()
        let host: CALayer
        let viewportSize: CGSize
        let safeInsets: UIEdgeInsets
        if let window {
            host = window.layer
            viewportSize = window.bounds.size
            safeInsets = window.safeAreaInsets
        } else {
            host = layer
            viewportSize = CGSize(width: max(bounds.width, 390), height: max(bounds.height, 420))
            safeInsets = .zero
        }
        burstToken &+= 1
        let built = Self.buildBurstRoot(
            viewportSize: viewportSize,
            safeAreaInsets: safeInsets,
            traits: traitCollection,
            color: color,
            reduceMotion: reduceMotion,
            style: style,
            lowPower: lowPower,
            delegate: self,
            token: burstToken
        )
        host.addSublayer(built.root)
        burst = built.root
        startedAt = built.startedAt
        lastOrigin = built.origin
    }

    /// Builds the complete Core Animation bottom-right gradual crystalline
    /// permeation hierarchy (modeled on Higgsfield 25–26s).
    static func buildBurstRoot(
        viewportSize: CGSize,
        safeAreaInsets: UIEdgeInsets,
        traits: UITraitCollection,
        color: UIColor,
        reduceMotion: Bool,
        style: LAASendEffectStyle,
        origin explicitOrigin: CGPoint? = nil,
        lowPower: Bool,
        delegate: CAAnimationDelegate,
        token: UInt64 = 0
    ) -> (root: CALayer, startedAt: CFTimeInterval, origin: CGPoint) {
        let dark = traits.userInterfaceStyle == .dark
        let accent = style.color?.ui(dark: dark) ?? color.resolvedColor(with: traits)
        let highlight = style.rimColor?.ui(dark: dark) ?? accent
        let deepBlue = style.deepColor?.ui(dark: dark) ?? accent
        let curve = CAMediaTimingFunction(controlPoints: style.curve[0], style.curve[1], style.curve[2], style.curve[3])
        let now = CACurrentMediaTime()
        let total = style.playedDuration
        func at(_ time: CFTimeInterval) -> NSNumber { NSNumber(value: min(1, max(0, time / total))) }

        let size = CGSize(width: max(120, viewportSize.width), height: max(120, viewportSize.height))
        let origin = style.resolvedOrigin(explicit: explicitOrigin, in: size, safeAreaInsets: safeAreaInsets)
        let reach = style.effectiveReach(in: size)

        let root = CALayer()
        root.name = Self.burstName
        root.frame = CGRect(origin: .zero, size: size)
        root.masksToBounds = true
        root.zPosition = 1000

        // 1. Bottom-right luminous Send-button origin aura (kept strictly stationary
        //    under Reduce Motion: color-only opacity fade, zero scale or motion).
        let haloD = style.coreHaloRadius * 2
        let halo = CAGradientLayer()
        halo.type = .radial
        halo.colors = dark
            ? [
                highlight.withAlphaComponent(0.76).cgColor,
                accent.withAlphaComponent(0.56).cgColor,
                accent.withAlphaComponent(0.18).cgColor,
                accent.withAlphaComponent(0).cgColor,
            ]
            : [
                accent.withAlphaComponent(0.68).cgColor,
                accent.withAlphaComponent(0.42).cgColor,
                deepBlue.withAlphaComponent(0.14).cgColor,
                accent.withAlphaComponent(0).cgColor,
            ]
        halo.locations = [0.0, 0.34, 0.68, 1.0]
        halo.startPoint = CGPoint(x: 0.5, y: 0.5)
        halo.endPoint = CGPoint(x: 1.0, y: 1.0)
        halo.bounds = CGRect(x: 0, y: 0, width: haloD, height: haloD)
        halo.position = origin
        halo.opacity = 0
        root.addSublayer(halo)

        let haloPeak = Float(style.halo(dark: dark))
        let lit = CAKeyframeAnimation(keyPath: "opacity")
        lit.values = [0, haloPeak * 0.68, haloPeak, haloPeak * 0.38, 0]
        lit.keyTimes = [0, at(style.ignitionPeak * 0.55), at(style.ignitionPeak), at(min(total * 0.60, style.ignitionPeak + 0.34)), 1]
        lit.duration = total
        lit.beginTime = now
        halo.add(lit, forKey: "lit")

        if !reduceMotion {
            let haloBreath = CAKeyframeAnimation(keyPath: "transform.scale")
            haloBreath.values = [0.46, 1.04, 1.38]
            haloBreath.keyTimes = [0, 0.36, 1.0]
            haloBreath.duration = total
            haloBreath.timingFunction = curve
            haloBreath.beginTime = now
            halo.add(haloBreath, forKey: "haloBreath")

            // 2. Soft luminous circular rim glow around the bottom-right Send button
            //    (matching Higgsfield 25.1s glass ring wake before mosaic seepage).
            let ringSprite = makeOriginRingSprite(highlight: highlight, accent: accent, dark: dark)
            let ringD = style.originRingRadius * 2.8
            let ring = CALayer()
            ring.bounds = CGRect(x: 0, y: 0, width: ringD, height: ringD)
            ring.contents = ringSprite
            ring.contentsScale = 2
            ring.position = origin
            ring.opacity = 0
            root.addSublayer(ring)

            let ringDur = min(0.46, max(0.12, total - 0.02))
            let ringPeak = Float(style.ring(dark: dark))
            let ringFade = CAKeyframeAnimation(keyPath: "opacity")
            ringFade.values = [0, ringPeak, ringPeak * 0.55, 0]
            ringFade.keyTimes = [0, 0.24, 0.62, 1.0]
            ringFade.duration = ringDur

            let ringScale = CAKeyframeAnimation(keyPath: "transform.scale")
            ringScale.values = [0.74, 1.12, 1.48]
            ringScale.keyTimes = [0, 0.42, 1.0]
            ringScale.duration = ringDur
            ringScale.timingFunction = curve

            let ringGroup = CAAnimationGroup()
            ringGroup.animations = [ringFade, ringScale]
            ringGroup.duration = ringDur
            ringGroup.beginTime = now + 0.02
            ringGroup.fillMode = .backwards
            ring.add(ringGroup, forKey: "originRing")

            // 3. Twin staggered translucent permeation mist veils seeping gradually
            //    outward from bottom-right while softening behind the wavefront.
            let mistPeak = Float(style.mist(dark: dark))
            let veilSpecs: [(delay: CFTimeInterval, radiusScale: CGFloat, startScale: CGFloat, endScale: CGFloat, hollowCenter: Bool, weight: Float)] = [
                (0.04, 0.92, 0.22, 1.24, false, 1.00),
                (0.13, 1.22, 0.26, 1.56, true, 0.88),
            ]
            for index in 0..<min(style.mistVeilCount, veilSpecs.count) {
                let spec = veilSpecs[index]
                let veilD = min(reach * 2.15, style.mistVeilRadius * 2 * spec.radiusScale)
                let veil = CAGradientLayer()
                veil.type = .radial
                if spec.hollowCenter {
                    // Outer permeating front: saturated azure crest ahead, gently clearing center behind.
                    veil.colors = dark
                        ? [
                            accent.withAlphaComponent(0.02).cgColor,
                            accent.withAlphaComponent(0.28).cgColor,
                            accent.withAlphaComponent(0.42).cgColor,
                            accent.withAlphaComponent(0.16).cgColor,
                            accent.withAlphaComponent(0.0).cgColor,
                        ]
                        : [
                            accent.withAlphaComponent(0.02).cgColor,
                            accent.withAlphaComponent(0.30).cgColor,
                            accent.withAlphaComponent(0.38).cgColor,
                            accent.withAlphaComponent(0.14).cgColor,
                            accent.withAlphaComponent(0.0).cgColor,
                        ]
                    veil.locations = [0.0, 0.36, 0.62, 0.84, 1.0]
                } else {
                    veil.colors = dark
                        ? [
                            accent.withAlphaComponent(0.46).cgColor,
                            accent.withAlphaComponent(0.28).cgColor,
                            accent.withAlphaComponent(0.08).cgColor,
                            accent.withAlphaComponent(0.0).cgColor,
                        ]
                        : [
                            accent.withAlphaComponent(0.42).cgColor,
                            accent.withAlphaComponent(0.26).cgColor,
                            accent.withAlphaComponent(0.08).cgColor,
                            accent.withAlphaComponent(0.0).cgColor,
                        ]
                    veil.locations = [0.0, 0.42, 0.74, 1.0]
                }
                veil.startPoint = CGPoint(x: 0.5, y: 0.5)
                veil.endPoint = CGPoint(x: 1.0, y: 1.0)
                veil.bounds = CGRect(x: 0, y: 0, width: veilD, height: veilD)
                veil.position = origin
                veil.opacity = 0
                root.addSublayer(veil)

                let veilDur = max(0.16, total - spec.delay)
                let scale = CAKeyframeAnimation(keyPath: "transform.scale")
                scale.values = [spec.startScale, (spec.startScale + spec.endScale) * 0.56, spec.endScale]
                scale.keyTimes = [0, 0.52, 1.0]
                scale.duration = veilDur
                scale.timingFunction = curve

                let peak = mistPeak * spec.weight
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [0, peak * 0.75, peak, peak * 0.36, 0]
                fade.keyTimes = [0, 0.22, 0.46, 0.76, 1.0]
                fade.duration = veilDur

                let group = CAAnimationGroup()
                group.animations = [scale, fade]
                group.duration = veilDur
                group.beginTime = now + spec.delay
                group.fillMode = .backwards
                veil.add(group, forKey: "permeationMist")
            }

            // 4. Crystalline translucent blue mosaic tiles illuminating progressively
            //    from bottom-right leftward and upward (Higgsfield 25–26s signature).
            let softSpriteBright = makeSoftTileSprite(highlight: highlight, body: accent, dark: dark)
            let softSpriteDeep = makeSoftTileSprite(highlight: accent, body: deepBlue, dark: dark)
            let framedSprite = makeFramedCrystalTileSprite(highlight: highlight, edge: dark ? highlight : accent, fill: accent, dark: dark)
            let mistSprite = makeMistTileSprite(highlight: highlight, body: accent, dark: dark)

            let allTiles = style.tiles(reach: reach)
            let tiles = lowPower ? Array(allTiles.prefix(style.lowPowerTileCount)) : allTiles
            let tint = style.tint(dark: dark)

            for (index, spec) in tiles.enumerated() {
                let tile = CALayer()
                let side = spec.size
                tile.bounds = CGRect(x: 0, y: 0, width: side, height: side)
                switch spec.kind {
                case .soft:
                    tile.contents = (dark || index % 3 != 0) ? softSpriteBright : softSpriteDeep
                case .framed:
                    tile.contents = framedSprite
                case .mist:
                    tile.contents = mistSprite
                }
                tile.contentsScale = 2
                let startPoint = CGPoint(x: origin.x + spec.startOffset.x, y: origin.y + spec.startOffset.y)
                let endPoint = CGPoint(x: startPoint.x + spec.driftOffset.x, y: startPoint.y + spec.driftOffset.y)
                tile.position = startPoint
                tile.opacity = 0
                root.addSublayer(tile)

                let delay = style.tileDelay(for: spec.progress)
                let life = max(0.08, min(style.tileDuration, total - delay))

                let drift = CABasicAnimation(keyPath: "position")
                drift.fromValue = NSValue(cgPoint: startPoint)
                drift.toValue = NSValue(cgPoint: endPoint)
                drift.duration = life
                drift.timingFunction = curve

                let breath = CAKeyframeAnimation(keyPath: "transform.scale")
                breath.values = [0.74, 1.04, 1.00, 0.88]
                breath.keyTimes = [0, 0.30, 0.66, 1.0]
                breath.duration = life
                breath.timingFunction = curve

                let baseTint = tint.near + (tint.far - tint.near) * spec.progress
                let peak = Float(min(1.0, baseTint * spec.weight))
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [0, peak * 0.62, peak, peak * 0.46, 0]
                fade.keyTimes = [0, 0.22, 0.44, 0.74, 1.0]
                fade.duration = life

                let group = CAAnimationGroup()
                group.animations = [drift, breath, fade]
                group.duration = life
                group.beginTime = now + delay
                group.fillMode = .backwards
                tile.add(group, forKey: "permeationTile")
            }

            // 5. Fine luminous micro-square motes feathering the advancing outer curve.
            let allMotes = style.motes(reach: reach)
            let motes = lowPower ? Array(allMotes.prefix(style.lowPowerMoteCount)) : allMotes
            for (index, spec) in motes.enumerated() {
                let mote = CALayer()
                let side = spec.size
                mote.bounds = CGRect(x: 0, y: 0, width: side, height: side)
                mote.contents = (index % 2 == 0) ? softSpriteBright : framedSprite
                mote.contentsScale = 2
                let startPoint = CGPoint(x: origin.x + spec.startOffset.x, y: origin.y + spec.startOffset.y)
                let endPoint = CGPoint(x: startPoint.x + spec.driftOffset.x, y: startPoint.y + spec.driftOffset.y)
                mote.position = startPoint
                mote.opacity = 0
                root.addSublayer(mote)

                let delay = style.moteDelay(for: spec.progress)
                let life = max(0.08, min(style.moteDuration, total - delay))

                let drift = CABasicAnimation(keyPath: "position")
                drift.fromValue = NSValue(cgPoint: startPoint)
                drift.toValue = NSValue(cgPoint: endPoint)
                drift.duration = life
                drift.timingFunction = curve

                let scale = CAKeyframeAnimation(keyPath: "transform.scale")
                scale.values = [0.60, 1.12, 0.76]
                scale.keyTimes = [0, 0.38, 1.0]
                scale.duration = life

                let baseTint = tint.near + (tint.far - tint.near) * spec.progress
                let peak = Float(min(0.95, baseTint * (0.72 + 0.28 * spec.shimmerPhase)))
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [0, peak * 0.75, peak, 0]
                fade.keyTimes = [0, 0.24, 0.56, 1.0]
                fade.duration = life

                let group = CAAnimationGroup()
                group.animations = [drift, scale, fade]
                group.duration = life
                group.beginTime = now + delay
                group.fillMode = .backwards
                mote.add(group, forKey: "permeationMote")
            }
        }

        let lifetime = CABasicAnimation(keyPath: "opacity")
        lifetime.fromValue = 1
        lifetime.toValue = 1
        lifetime.duration = total
        lifetime.beginTime = now
        lifetime.setValue(token, forKey: Self.tokenKey)
        lifetime.delegate = delegate
        root.add(lifetime, forKey: "lifetime")
        return (root, now, origin)
    }

    /// Renders the luminous circular Send-button ring halo (Higgsfield 25.1s wake).
    private static func makeOriginRingSprite(highlight: UIColor, accent: UIColor, dark: Bool) -> CGImage? {
        let size = CGSize(width: 72, height: 72)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let colors: [CGColor] = [
                accent.withAlphaComponent(0.0).cgColor,
                accent.withAlphaComponent(dark ? 0.24 : 0.20).cgColor,
                highlight.withAlphaComponent(dark ? 0.92 : 0.88).cgColor,
                accent.withAlphaComponent(dark ? 0.54 : 0.48).cgColor,
                accent.withAlphaComponent(0.0).cgColor,
            ]
            let locations: [CGFloat] = [0.22, 0.44, 0.58, 0.74, 1.0]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: locations) {
                cg.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: size.width * 0.5, options: [])
            }
        }.cgImage
    }

    /// Renders a soft frosted luminous blue crystalline square tile (inner diagonal
    /// glow + gentle outer bloom, strictly single-hue #3487F8).
    private static func makeSoftTileSprite(highlight: UIColor, body: UIColor, dark: Bool) -> CGImage? {
        let size = CGSize(width: 32, height: 32)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)

            // Soft feathered outer blue glow behind the crystal square
            let glowColors: [CGColor] = [
                body.withAlphaComponent(dark ? 0.42 : 0.34).cgColor,
                body.withAlphaComponent(0.0).cgColor,
            ]
            if let radial = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: glowColors as CFArray, locations: [0.25, 1.0]) {
                cg.drawRadialGradient(radial, startCenter: center, startRadius: 0, endCenter: center, endRadius: size.width * 0.5, options: [])
            }

            // Crisp translucent frosted crystal square core (square corners per DESIGN.md & Higgsfield 25-26s)
            let rect = CGRect(x: 5, y: 5, width: 22, height: 22)
            let path = UIBezierPath(rect: rect)
            cg.saveGState()
            cg.addPath(path.cgPath)
            cg.clip()
            let fillColors: [CGColor] = [
                highlight.withAlphaComponent(dark ? 0.82 : 0.72).cgColor,
                body.withAlphaComponent(dark ? 0.74 : 0.78).cgColor,
                body.withAlphaComponent(dark ? 0.38 : 0.46).cgColor,
            ]
            if let linear = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: fillColors as CFArray, locations: [0.0, 0.52, 1.0]) {
                cg.drawLinearGradient(linear, start: CGPoint(x: rect.maxX, y: rect.maxY), end: CGPoint(x: rect.minX, y: rect.minY), options: [])
            }
            cg.restoreGState()
        }.cgImage
    }

    /// Renders a translucent glass crystal square with a fine luminous hairline
    /// border (matching the delicate square-outlined glass tiles in Higgsfield 25.3s).
    private static func makeFramedCrystalTileSprite(highlight: UIColor, edge: UIColor, fill: UIColor, dark: Bool) -> CGImage? {
        let size = CGSize(width: 32, height: 32)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            let rect = CGRect(x: 4.5, y: 4.5, width: 23, height: 23)
            let path = UIBezierPath(rect: rect)

            // Whisper-translucent interior glass wash
            cg.saveGState()
            cg.addPath(path.cgPath)
            cg.clip()
            let washColors: [CGColor] = [
                highlight.withAlphaComponent(dark ? 0.28 : 0.24).cgColor,
                fill.withAlphaComponent(dark ? 0.14 : 0.16).cgColor,
                fill.withAlphaComponent(0.03).cgColor,
            ]
            if let linear = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: washColors as CFArray, locations: [0.0, 0.55, 1.0]) {
                cg.drawLinearGradient(linear, start: CGPoint(x: rect.maxX, y: rect.maxY), end: CGPoint(x: rect.minX, y: rect.minY), options: [])
            }
            cg.restoreGState()

            // Crisp delicate 1pt luminous blue perimeter
            cg.setStrokeColor(edge.withAlphaComponent(dark ? 0.82 : 0.72).cgColor)
            cg.setLineWidth(1.0)
            cg.addPath(path.cgPath)
            cg.strokePath()
        }.cgImage
    }

    /// Renders a soft diffused luminous square haze for the permeating leading/trailing edge.
    private static func makeMistTileSprite(highlight: UIColor, body: UIColor, dark: Bool) -> CGImage? {
        let size = CGSize(width: 36, height: 36)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let colors: [CGColor] = [
                highlight.withAlphaComponent(dark ? 0.56 : 0.44).cgColor,
                body.withAlphaComponent(dark ? 0.44 : 0.48).cgColor,
                body.withAlphaComponent(dark ? 0.16 : 0.18).cgColor,
                body.withAlphaComponent(0.0).cgColor,
            ]
            let locations: [CGFloat] = [0.0, 0.36, 0.72, 1.0]
            if let radial = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: locations) {
                cg.drawRadialGradient(radial, startCenter: center, startRadius: 0, endCenter: center, endRadius: size.width * 0.5, options: [])
            }
        }.cgImage
    }

    func animationDidStop(_ anim: CAAnimation, finished flag: Bool) {
        guard flag else { return }
        if let finishedToken = anim.value(forKey: Self.tokenKey) as? UInt64, finishedToken != burstToken {
            return
        }
        clearBurst()
    }

    func clearBurst() {
        let previous = burst
        burst = nil
        previous?.removeAllAnimations()
        previous?.removeFromSuperlayer()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // Only clear bursts hosted directly on this view's own layer; bursts
        // mounted on a window survive button/menu swaps or sheet dismissal.
        if window == nil, burst?.superlayer === layer {
            clearBurst()
        }
    }
}
#endif
