#if LAA_BUILD
import SwiftUI
import UIKit

/// Send / Start one-shot bottom-left Thinking-orb-style luminous particle burst
/// (BUS-452; owner 2026-12-05).
///
/// Hosted directly on the active key `UIWindow.layer` via
/// `LAASendEffectCoordinator` so the burst:
/// 1. NEVER disappears when SwiftUI swaps `Button` <-> `Menu` or dismisses a
///    sheet (`LAAWorkSessionLauncher`, `ComposerFullEditor`),
/// 2. On iPhone when sending with the software keyboard open, dismisses the
///    keyboard cleanly and waits until AFTER `keyboardDidHide` plus a crisp
///    staggered delay (`postKeyboardDismissDelay`) before blooming from the
///    bottom-left so it is never hidden behind the retracting keyboard,
/// 3. When no software keyboard is open (Mac, hardware keyboard, voice, or
///    already-hidden keyboard), ignites immediately from bottom-left,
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
        lowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    ) -> Bool {
        let request = Request(id: id)
        return LAASendEffectCoordinator.shared.trigger(
            request,
            reduceMotion: reduceMotion,
            style: style,
            window: window,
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

/// Window-level coordinator owning the active bottom-left particle burst and
/// iPhone software keyboard dismissal timing so the burst blooms cleanly from
/// bottom-left with a staggered beat after the keyboard finishes hiding.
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
    /// before blooming from bottom-left.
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
    /// Bottom-left origin where the last burst ignited.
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

    /// Draws the bottom-left Thinking-orb-style particle burst on the window's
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

    /// Builds the complete Core Animation bottom-left Thinking-orb-style
    /// luminous particle burst hierarchy.
    static func buildBurstRoot(
        viewportSize: CGSize,
        safeAreaInsets: UIEdgeInsets,
        traits: UITraitCollection,
        color: UIColor,
        reduceMotion: Bool,
        style: LAASendEffectStyle,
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
        let origin = style.origin(in: size, safeAreaInsets: safeAreaInsets)
        let reach = style.effectiveReach(in: size)

        let root = CALayer()
        root.name = Self.burstName
        root.frame = CGRect(origin: .zero, size: size)
        root.masksToBounds = true
        root.zPosition = 1000

        // 1. Bottom-left radial luminous core halo (kept in place under Reduce Motion:
        //    pure opacity color pulse, zero motion/scale).
        let haloD = style.coreHaloRadius * 2
        let halo = CAGradientLayer()
        halo.type = .radial
        halo.colors = dark
            ? [
                highlight.withAlphaComponent(0.92).cgColor,
                accent.withAlphaComponent(0.66).cgColor,
                accent.withAlphaComponent(0.22).cgColor,
                accent.withAlphaComponent(0).cgColor,
            ]
            : [
                deepBlue.withAlphaComponent(0.84).cgColor,
                accent.withAlphaComponent(0.56).cgColor,
                accent.withAlphaComponent(0.18).cgColor,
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
        lit.values = [0, haloPeak, haloPeak * 0.55, 0]
        lit.keyTimes = [0, at(style.ignitionPeak), at(min(total * 0.56, style.ignitionPeak + 0.28)), 1]
        lit.duration = total
        lit.beginTime = now
        halo.add(lit, forKey: "lit")

        if !reduceMotion {
            let haloBreath = CAKeyframeAnimation(keyPath: "transform.scale")
            haloBreath.values = [0.45, 1.14, 1.42]
            haloBreath.keyTimes = [0, 0.34, 1.0]
            haloBreath.duration = total
            haloBreath.timingFunction = curve
            haloBreath.beginTime = now
            halo.add(haloBreath, forKey: "haloBreath")

            // 2. Incandescent Thinking-orb core nucleus + 2 offset boiling lobes
            let coreD = style.coreNucleusRadius * 2
            let nucleus = CAGradientLayer()
            nucleus.type = .radial
            nucleus.colors = dark
                ? [
                    highlight.withAlphaComponent(1.0).cgColor,
                    highlight.withAlphaComponent(0.82).cgColor,
                    accent.withAlphaComponent(0.35).cgColor,
                    accent.withAlphaComponent(0).cgColor,
                ]
                : [
                    highlight.withAlphaComponent(0.95).cgColor,
                    accent.withAlphaComponent(0.88).cgColor,
                    deepBlue.withAlphaComponent(0.42).cgColor,
                    accent.withAlphaComponent(0).cgColor,
                ]
            nucleus.locations = [0.0, 0.35, 0.72, 1.0]
            nucleus.startPoint = CGPoint(x: 0.5, y: 0.5)
            nucleus.endPoint = CGPoint(x: 1.0, y: 1.0)
            nucleus.bounds = CGRect(x: 0, y: 0, width: coreD, height: coreD)
            nucleus.position = origin
            nucleus.opacity = 0
            root.addSublayer(nucleus)

            let coreDur = min(0.56, total)
            let corePeak = Float(style.core(dark: dark))
            let coreFade = CAKeyframeAnimation(keyPath: "opacity")
            coreFade.values = [0, corePeak, corePeak * 0.62, 0]
            coreFade.keyTimes = [0, 0.16, 0.52, 1.0]
            coreFade.duration = coreDur

            let coreScale = CAKeyframeAnimation(keyPath: "transform.scale")
            coreScale.values = [0.30, 1.24, 0.76]
            coreScale.keyTimes = [0, 0.28, 1.0]
            coreScale.duration = coreDur
            coreScale.timingFunction = curve

            let coreGroup = CAAnimationGroup()
            coreGroup.animations = [coreFade, coreScale]
            coreGroup.duration = coreDur
            coreGroup.beginTime = now
            nucleus.add(coreGroup, forKey: "orbCore")

            // Boiling sub-lobes drifting softly up-and-right out of the bottom-left heart
            let lobeVectors: [(dx: CGFloat, dy: CGFloat, delay: CFTimeInterval, scale: CGFloat)] = [
                (18, -28, 0.02, 0.78),
                (30, -14, 0.05, 0.66),
            ]
            for index in 0..<min(style.coreLobeCount, lobeVectors.count) {
                let spec = lobeVectors[index]
                let lobeD = coreD * spec.scale
                let lobe = CAGradientLayer()
                lobe.type = .radial
                lobe.colors = [
                    (dark ? highlight : accent).withAlphaComponent(0.86).cgColor,
                    accent.withAlphaComponent(0.40).cgColor,
                    accent.withAlphaComponent(0).cgColor,
                ]
                lobe.locations = [0.0, 0.55, 1.0]
                lobe.startPoint = CGPoint(x: 0.5, y: 0.5)
                lobe.endPoint = CGPoint(x: 1.0, y: 1.0)
                lobe.bounds = CGRect(x: 0, y: 0, width: lobeD, height: lobeD)
                lobe.position = origin
                lobe.opacity = 0
                root.addSublayer(lobe)

                let lobeDur = min(0.54, max(0.08, total - spec.delay))
                let move = CABasicAnimation(keyPath: "position")
                move.fromValue = NSValue(cgPoint: origin)
                move.toValue = NSValue(cgPoint: CGPoint(x: origin.x + spec.dx, y: origin.y + spec.dy))
                move.duration = lobeDur
                move.timingFunction = curve

                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [0, corePeak * 0.72, 0]
                fade.keyTimes = [0, 0.24, 1.0]
                fade.duration = lobeDur

                let group = CAAnimationGroup()
                group.animations = [move, fade]
                group.duration = lobeDur
                group.beginTime = now + spec.delay
                group.fillMode = .backwards
                lobe.add(group, forKey: "orbLobe")
            }

            // 3. Organic clumped Thinking-orb outer contour pearls (zero mechanical dashed lines)
            let pearlSpriteBright = makePearlSprite(core: highlight, mid: accent, dark: dark)
            let pearlSpriteDeep = makePearlSprite(core: dark ? highlight : accent, mid: deepBlue, dark: dark)
            let cometSpriteBright = makeCometSprite(head: highlight, body: accent, dark: dark)
            let cometSpriteRich = makeCometSprite(head: dark ? highlight : accent, body: deepBlue, dark: dark)

            let allContour = style.contourPearls(reach: reach)
            let contourPearls = lowPower ? Array(allContour.prefix(style.lowPowerContourPearlCount)) : allContour
            let tint = style.tint(dark: dark)
            for (index, spec) in contourPearls.enumerated() {
                let pearl = CALayer()
                let d = spec.diameter
                pearl.bounds = CGRect(x: 0, y: 0, width: d, height: d)
                pearl.contents = (dark || index % 3 == 0) ? pearlSpriteBright : pearlSpriteDeep
                pearl.contentsScale = 2
                let startPoint = CGPoint(
                    x: origin.x + CGFloat(cos(spec.angle)) * spec.startRadius,
                    y: origin.y + CGFloat(sin(spec.angle)) * spec.startRadius
                )
                let endPoint = CGPoint(
                    x: origin.x + CGFloat(cos(spec.angle)) * spec.endRadius,
                    y: origin.y + CGFloat(sin(spec.angle)) * spec.endRadius
                )
                pearl.position = startPoint
                pearl.opacity = 0
                root.addSublayer(pearl)

                let delay = 0.01 + spec.delayFraction * 0.14
                let life = max(0.06, total - delay)
                let travelDur = min(0.62, life)

                let move = CABasicAnimation(keyPath: "position")
                move.fromValue = NSValue(cgPoint: startPoint)
                move.toValue = NSValue(cgPoint: endPoint)
                move.duration = travelDur
                move.timingFunction = curve

                let scale = CAKeyframeAnimation(keyPath: "transform.scale")
                scale.values = [0.35, 1.15, 0.78, 0.22]
                scale.keyTimes = [0, 0.22, 0.68, 1.0]
                scale.duration = life

                let peak = Float(min(1.0, spec.clumpWeight * tint.near))
                let dip = peak * Float(0.45 + 0.30 * spec.twinklePhase)
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [0, peak, dip, peak * 0.88, 0]
                fade.keyTimes = [0, 0.16, 0.45, 0.72, 1.0]
                fade.duration = life

                let group = CAAnimationGroup()
                group.animations = [move, scale, fade]
                group.duration = life
                group.beginTime = now + delay
                group.fillMode = .backwards
                pearl.add(group, forKey: "orbContourPearl")
            }

            // 4. Blazing radial tapered comet / teardrop sprites rising up-and-right from bottom-left
            let allComets = style.comets(reach: reach)
            let comets = lowPower ? Array(allComets.prefix(style.lowPowerCometCount)) : allComets
            for (index, spec) in comets.enumerated() {
                let comet = CALayer()
                let spriteW = spec.length * 1.45
                let spriteH = max(8.0, spec.thickness * 3.4)
                comet.bounds = CGRect(x: 0, y: 0, width: spriteW, height: spriteH)
                comet.contents = (dark || index % 2 == 0) ? cometSpriteBright : cometSpriteRich
                comet.contentsScale = 2
                comet.position = origin
                comet.opacity = 0
                root.addSublayer(comet)

                let delay = style.cometStart + spec.progress * style.cometStagger
                let life = max(0.06, total - delay)
                let travelDur = min(style.cometTravel, life)

                let dx = CGFloat(cos(spec.angle)) * spec.distance
                let dy = CGFloat(sin(spec.angle)) * spec.distance
                let endPoint = CGPoint(x: origin.x + dx, y: origin.y + dy)
                let perpX = -CGFloat(sin(spec.angle)) * spec.curveLift
                let perpY = CGFloat(cos(spec.angle)) * spec.curveLift
                let controlPoint = CGPoint(x: origin.x + dx * 0.52 + perpX, y: origin.y + dy * 0.52 + perpY)
                let trajectory = UIBezierPath()
                trajectory.move(to: origin)
                trajectory.addQuadCurve(to: endPoint, controlPoint: controlPoint)

                let flight = CAKeyframeAnimation(keyPath: "position")
                flight.path = trajectory.cgPath
                flight.rotationMode = .rotateAuto
                flight.duration = travelDur
                flight.timingFunction = curve

                let stretch = CAKeyframeAnimation(keyPath: "transform.scale.x")
                stretch.values = [0.40, 1.26, 0.62]
                stretch.keyTimes = [0, 0.28, 1.0]
                stretch.duration = life

                let peak = Float(tint.near + (tint.far - tint.near) * spec.progress)
                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [0, peak, peak * 0.78, 0]
                fade.keyTimes = [0, 0.14, NSNumber(value: min(0.92, travelDur / life)), 1.0]
                fade.duration = life

                let group = CAAnimationGroup()
                group.animations = [flight, stretch, fade]
                group.duration = life
                group.beginTime = now + delay
                group.fillMode = .backwards
                comet.add(group, forKey: "orbComet")
            }

            // 5. Glittering self-luminous stardust pearls (dense inner core + outer constellation)
            let allPearls = style.pearls(reach: reach)
            let pearls = lowPower ? Array(allPearls.prefix(style.lowPowerPearlCount)) : allPearls
            for (index, spec) in pearls.enumerated() {
                let pearl = CALayer()
                let d = spec.diameter
                pearl.bounds = CGRect(x: 0, y: 0, width: d, height: d)
                if spec.isInnerCore {
                    pearl.contents = (dark ? (index % 2 == 0) : (index % 3 == 0)) ? pearlSpriteBright : pearlSpriteDeep
                } else {
                    pearl.contents = (index % 2 == 0) ? pearlSpriteBright : pearlSpriteDeep
                }
                pearl.contentsScale = 2
                pearl.position = origin
                pearl.opacity = 0
                root.addSublayer(pearl)

                let delay = style.pearlStart + spec.progress * style.pearlStagger
                let life = max(0.06, total - delay)
                let travelDur = min(style.pearlTravel, life)

                let dx = CGFloat(cos(spec.angle)) * spec.distance
                let dy = CGFloat(sin(spec.angle)) * spec.distance
                let endPoint = CGPoint(x: origin.x + dx, y: origin.y + dy)
                let perpX = -CGFloat(sin(spec.angle)) * spec.curveLift
                let perpY = CGFloat(cos(spec.angle)) * spec.curveLift
                let controlPoint = CGPoint(x: origin.x + dx * 0.48 + perpX, y: origin.y + dy * 0.48 + perpY)
                let path = UIBezierPath()
                path.move(to: origin)
                path.addQuadCurve(to: endPoint, controlPoint: controlPoint)

                let move = CAKeyframeAnimation(keyPath: "position")
                move.path = path.cgPath
                move.duration = travelDur
                move.timingFunction = curve

                let scale = CAKeyframeAnimation(keyPath: "transform.scale")
                scale.values = [0.34, 1.18, 0.84, 0.18]
                scale.keyTimes = [0, 0.22, 0.66, 1.0]
                scale.duration = life

                let peak = Float(tint.near + (tint.far - tint.near) * spec.progress)
                let dip = peak * Float(0.42 + 0.30 * spec.twinklePhase)
                let twinkle = CAKeyframeAnimation(keyPath: "opacity")
                twinkle.values = [0, peak, dip, peak * 0.92, 0]
                twinkle.keyTimes = [0, 0.14, 0.44, 0.70, 1.0]
                twinkle.duration = life

                let group = CAAnimationGroup()
                group.animations = [move, scale, twinkle]
                group.duration = life
                group.beginTime = now + delay
                group.fillMode = .backwards
                pearl.add(group, forKey: "orbPearl")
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

    /// Renders a soft radial self-luminous stardust pearl sprite (hot core + feathered
    /// azure halo, zero hard outline) in a single LAA blue hue.
    private static func makePearlSprite(core: UIColor, mid: UIColor, dark: Bool) -> CGImage? {
        let size = CGSize(width: 24, height: 24)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let colors: [CGColor] = dark
                ? [
                    core.withAlphaComponent(1.0).cgColor,
                    core.withAlphaComponent(0.88).cgColor,
                    mid.withAlphaComponent(0.42).cgColor,
                    mid.withAlphaComponent(0.0).cgColor,
                ]
                : [
                    core.withAlphaComponent(1.0).cgColor,
                    mid.withAlphaComponent(0.92).cgColor,
                    mid.withAlphaComponent(0.32).cgColor,
                    mid.withAlphaComponent(0.0).cgColor,
                ]
            let locations: [CGFloat] = [0.0, 0.28, 0.62, 1.0]
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: locations) {
                cg.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: size.width * 0.5, options: [])
            }
        }.cgImage
    }

    /// Renders a sleek tapered luminous comet droplet sprite (bright rounded head at
    /// trailing X fading into a feathered needle-tapered tail toward X=0) matching the
    /// Thinking orb's radial teardrops without blunt rectangular edges.
    private static func makeCometSprite(head: UIColor, body: UIColor, dark: Bool) -> CGImage? {
        let size = CGSize(width: 64, height: 18)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let cg = ctx.cgContext
            let cy = size.height * 0.5
            let headCenter = CGPoint(x: size.width - 7, y: cy)

            // 1. Soft tapered luminous teardrop body clipped smoothly from needle tail to rounded head
            cg.saveGState()
            let teardrop = UIBezierPath()
            teardrop.move(to: CGPoint(x: 2, y: cy))
            teardrop.addQuadCurve(to: CGPoint(x: headCenter.x, y: cy - 2.2), controlPoint: CGPoint(x: size.width * 0.62, y: cy - 1.6))
            teardrop.addArc(withCenter: headCenter, radius: 2.2, startAngle: -.pi * 0.5, endAngle: .pi * 0.5, clockwise: true)
            teardrop.addQuadCurve(to: CGPoint(x: 2, y: cy), controlPoint: CGPoint(x: size.width * 0.62, y: cy + 1.6))
            teardrop.close()
            cg.addPath(teardrop.cgPath)
            cg.clip()

            let tailColors: [CGColor] = [
                body.withAlphaComponent(0.0).cgColor,
                body.withAlphaComponent(dark ? 0.50 : 0.64).cgColor,
                head.withAlphaComponent(0.96).cgColor,
            ]
            if let linear = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: tailColors as CFArray, locations: [0.0, 0.55, 1.0]) {
                cg.drawLinearGradient(linear, start: CGPoint(x: 2, y: cy), end: CGPoint(x: size.width - 4, y: cy), options: [])
            }
            cg.restoreGState()

            // 2. Radiant luminous glow halo blooming around the leading comet head
            let haloColors: [CGColor] = [
                head.withAlphaComponent(1.0).cgColor,
                body.withAlphaComponent(dark ? 0.55 : 0.45).cgColor,
                body.withAlphaComponent(0.0).cgColor,
            ]
            if let radial = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: haloColors as CFArray, locations: [0.0, 0.45, 1.0]) {
                cg.drawRadialGradient(radial, startCenter: headCenter, startRadius: 0, endCenter: headCenter, endRadius: 7.5, options: [])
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
