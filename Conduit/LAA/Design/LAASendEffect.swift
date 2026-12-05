#if LAA_BUILD
import SwiftUI
import UIKit

/// Send / Start one-shot bottom-up primary-blue luminous wave (BUS-452; Wave-2
/// 2026-12-05).
///
/// Hosted directly on the active key `UIWindow.layer` via
/// `LAASendEffectCoordinator` so the wave:
/// 1. NEVER disappears when SwiftUI swaps `Button` <-> `Menu` or dismisses a
///    sheet (`LAAWorkSessionLauncher`, `ComposerFullEditor`),
/// 2. Tracks the live iPhone software keyboard top edge and launches upward
///    from right above the keyboard (or from the bottom viewport edge when
///    closed) so Return/Enter and Send taps are always clearly visible,
/// 3. Plays strictly once per send within `LAASendEffectStyle.maxDuration`
///    (<= 1.0 s), using pure Core Animation layers and single LAA primary blue
///    (#3487F8), falling back to an in-place color-only flash under Reduce Motion.
struct LAASendEffect: UIViewRepresentable {
    /// One send's request to play. A send plays strictly once across all inputs.
    struct Request: Equatable {
        let id: UUID
        let at: CFTimeInterval
        init(id: UUID = UUID(), at: CFTimeInterval = CACurrentMediaTime()) { self.id = id; self.at = at }
    }

    var request: Request?
    var color: Color
    /// Kept for source compatibility with older call sites; wave uses single blue.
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

/// Window-level coordinator owning the active bottom-up blue send wave and
/// live keyboard frame tracking so the wave starts right above the software
/// keyboard on iPhone and survives view/sheet teardown.
@MainActor
final class LAASendEffectCoordinator: NSObject, CAAnimationDelegate {
    static let shared = LAASendEffectCoordinator()

    private(set) var activeWave: CALayer?
    private(set) var startedAt: CFTimeInterval = 0
    private(set) var lastBaselineY: CGFloat = 0
    private var activeWaveToken: UInt64 = 0

    /// Latest keyboard end frame in screen coordinates while visible.
    private var keyboardScreenFrame: CGRect?
    /// Short handoff window after `keyboardWillHide` so a submit that also
    /// dismisses the keyboard still ignites cleanly above the retreating keyboard.
    private var retreatingKeyboardFrame: (frame: CGRect, until: CFTimeInterval)?
    private var observersInstalled = false
    private var observers: [NSObjectProtocol] = []

    /// Test seam: explicit keyboard occlusion height in points; nil uses live notifications.
    var keyboardOcclusionOverride: CGFloat?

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
                self.retreatingKeyboardFrame = nil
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
            let beginFrame = (note.userInfo?[UIResponder.keyboardFrameBeginUserInfoKey] as? NSValue)?.cgRectValue
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let current = beginFrame ?? self.keyboardScreenFrame, current.height > 1 {
                    self.retreatingKeyboardFrame = (current, CACurrentMediaTime() + 0.25)
                }
                self.keyboardScreenFrame = nil
            }
        })
        observers.append(center.addObserver(forName: UIResponder.keyboardDidHideNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.keyboardScreenFrame = nil
            }
        })
    }

    /// Computes the visible bottom edge Y in `window`'s coordinate space:
    /// right at the top of the software keyboard when visible, or at
    /// `window.bounds.maxY` when hidden.
    func baselineY(in window: UIWindow, now: CFTimeInterval = CACurrentMediaTime()) -> CGFloat {
        let maxY = window.bounds.maxY
        if let override = keyboardOcclusionOverride {
            let clamped = max(0, min(maxY * 0.68, override))
            return maxY - clamped
        }
        let activeScreenFrame: CGRect?
        if let visible = keyboardScreenFrame {
            activeScreenFrame = visible
        } else if let retreating = retreatingKeyboardFrame, now < retreating.until {
            activeScreenFrame = retreating.frame
        } else {
            activeScreenFrame = nil
        }
        guard let screenFrame = activeScreenFrame, screenFrame.height > 1 else { return maxY }
        let local = window.convert(screenFrame, from: nil)
        let overlap = maxY - local.minY
        guard overlap > 24 else { return maxY }
        let minAllowedY = max(window.safeAreaInsets.top + 120, maxY * 0.32)
        return max(minAllowedY, min(maxY, local.minY))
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
        play(
            on: targetWindow.layer,
            viewportSize: targetWindow.bounds.size,
            baselineY: baselineY(in: targetWindow, now: now),
            topInset: targetWindow.safeAreaInsets.top,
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
        baselineY: CGFloat,
        topInset: CGFloat,
        traits: UITraitCollection,
        color: UIColor,
        reduceMotion: Bool,
        style: LAASendEffectStyle = .current,
        lowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    ) {
        clearWave()
        activeWaveToken &+= 1
        let token = activeWaveToken
        let built = LAASendEffectView.buildWaveRoot(
            viewportSize: viewportSize,
            baselineY: baselineY,
            topInset: topInset,
            traits: traits,
            color: color,
            reduceMotion: reduceMotion,
            style: style,
            lowPower: lowPower,
            delegate: self,
            token: token
        )
        host.addSublayer(built.root)
        activeWave = built.root
        startedAt = built.startedAt
        lastBaselineY = baselineY
    }

    func clearWave() {
        let previous = activeWave
        activeWave = nil
        previous?.removeAllAnimations()
        previous?.removeFromSuperlayer()
    }

    nonisolated func animationDidStop(_ anim: CAAnimation, finished flag: Bool) {
        guard flag else { return }
        let finishedToken = anim.value(forKey: LAASendEffectView.tokenKey) as? UInt64
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                guard finishedToken == nil || finishedToken == self.activeWaveToken else { return }
                self.clearWave()
            }
        } else {
            Task { @MainActor [weak self] in
                guard let self, finishedToken == nil || finishedToken == self.activeWaveToken else { return }
                self.clearWave()
            }
        }
    }
}

final class LAASendEffectView: UIView, CAAnimationDelegate {
    /// The last send this view has heard of, played or not.
    var seenRequest: UUID?
    /// The sends already played, newest last, across every input on screen.
    private static var played: [UUID] = []
    /// How long a request may wait for its host: a layout pass, not a whole
    /// keyboard closing animation.
    static let freshness: CFTimeInterval = 0.25

    /// Enforces strictly one wave per send across every composer & button.
    static func claim(_ request: LAASendEffect.Request, now: CFTimeInterval = CACurrentMediaTime()) -> Bool {
        guard now - request.at <= freshness, !played.contains(request.id) else { return false }
        played.append(request.id)
        if played.count > 24 { played.removeFirst(played.count - 24) }
        return true
    }

    /// The wave playing now on this view (or its window), if any.
    private(set) var burst: CALayer?
    /// When the wave playing now started, in media time.
    private(set) var startedAt: CFTimeInterval = 0
    /// Baseline Y where the last wave ignited.
    private(set) var lastBaselineY: CGFloat = 0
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

    /// Draws the bottom-up primary-blue luminous wave on the window's layer
    /// (above transcript, composer, and sheets — starting right above any
    /// visible software keyboard), or on this view's own layer when detached.
    func play(color: UIColor, rim: UIColor, reduceMotion: Bool, style: LAASendEffectStyle = .current,
              lowPower: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled) {
        clearBurst()
        let host: CALayer
        let viewportSize: CGSize
        let baselineY: CGFloat
        let topInset: CGFloat
        if let window {
            host = window.layer
            viewportSize = window.bounds.size
            baselineY = LAASendEffectCoordinator.shared.baselineY(in: window)
            topInset = window.safeAreaInsets.top
        } else {
            host = layer
            viewportSize = CGSize(width: max(bounds.width, 390), height: max(bounds.height, 420))
            baselineY = viewportSize.height
            topInset = 0
        }
        burstToken &+= 1
        let built = Self.buildWaveRoot(
            viewportSize: viewportSize,
            baselineY: baselineY,
            topInset: topInset,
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
        lastBaselineY = baselineY
    }

    /// Builds the complete Core Animation bottom-up primary-blue wave hierarchy.
    /// Shared by `LAASendEffectCoordinator` and `LAASendEffectView`.
    static func buildWaveRoot(
        viewportSize: CGSize,
        baselineY: CGFloat,
        topInset: CGFloat,
        traits: UITraitCollection,
        color: UIColor,
        reduceMotion: Bool,
        style: LAASendEffectStyle,
        lowPower: Bool,
        delegate: CAAnimationDelegate,
        token: UInt64 = 0
    ) -> (root: CALayer, startedAt: CFTimeInterval) {
        let dark = traits.userInterfaceStyle == .dark
        let accent = style.color?.ui(dark: dark) ?? color.resolvedColor(with: traits)
        let crestLight = style.rimColor?.ui(dark: dark) ?? accent
        let curve = CAMediaTimingFunction(controlPoints: style.curve[0], style.curve[1], style.curve[2], style.curve[3])
        let now = CACurrentMediaTime()
        let total = style.playedDuration
        func at(_ time: CFTimeInterval) -> NSNumber { NSNumber(value: min(1, max(0, time / total))) }

        let width = max(120, viewportSize.width)
        let sweep = style.effectiveSweep(baselineY: baselineY, topInset: topInset)

        // Root is clipped to [0, baselineY] vertically so nothing bleeds beneath the
        // keyboard top edge while the full upward sweep above it is unclipped.
        let root = CALayer()
        root.name = Self.burstName
        root.frame = CGRect(x: 0, y: 0, width: width, height: max(1, baselineY))
        root.masksToBounds = true
        root.zPosition = 1000

        // 1. Bottom-edge luminous ignition band (kept in place under Reduce Motion:
        //    pure opacity color pulse, zero motion/scale).
        let ignitionH = style.ignitionHeight
        let ignition = CAGradientLayer()
        ignition.type = .axial
        ignition.colors = [
            accent.withAlphaComponent(0).cgColor,
            accent.withAlphaComponent(0.45).cgColor,
            accent.withAlphaComponent(0.95).cgColor,
        ]
        ignition.locations = [0.0, 0.55, 1.0]
        ignition.startPoint = CGPoint(x: 0.5, y: 0.0)
        ignition.endPoint = CGPoint(x: 0.5, y: 1.0)
        ignition.frame = CGRect(x: 0, y: baselineY - ignitionH, width: width, height: ignitionH)
        ignition.opacity = 0
        root.addSublayer(ignition)

        let ignitionPeakOpacity = Float(style.ignition(dark: dark))
        let lit = CAKeyframeAnimation(keyPath: "opacity")
        lit.values = [0, ignitionPeakOpacity, ignitionPeakOpacity * 0.65, 0]
        lit.keyTimes = [0, at(style.ignitionPeak), at(min(total * 0.55, style.ignitionPeak + 0.28)), 1]
        lit.duration = total
        lit.beginTime = now
        ignition.add(lit, forKey: "lit")

        if !reduceMotion {
            // 2. Full-width feathered primary-blue luminous wash sweeping upward
            //    from the visible bottom edge / keyboard top edge.
            let bandH = style.bandHeight
            let wash = CAGradientLayer()
            wash.type = .axial
            wash.colors = [
                accent.withAlphaComponent(0).cgColor,
                crestLight.withAlphaComponent(0.75).cgColor,
                accent.withAlphaComponent(0.92).cgColor,
                accent.withAlphaComponent(0.32).cgColor,
                accent.withAlphaComponent(0).cgColor,
            ]
            wash.locations = [0.0, 0.16, 0.34, 0.72, 1.0]
            wash.startPoint = CGPoint(x: 0.5, y: 0.0)
            wash.endPoint = CGPoint(x: 0.5, y: 1.0)
            wash.bounds = CGRect(x: 0, y: 0, width: width, height: bandH)
            wash.position = CGPoint(x: width * 0.5, y: baselineY + bandH * 0.22)
            wash.opacity = 0
            root.addSublayer(wash)

            let washDuration = min(style.waveTravel, total)
            let washStartY = baselineY + bandH * 0.22
            let washEndY = baselineY - sweep
            let washRise = CABasicAnimation(keyPath: "position.y")
            washRise.fromValue = washStartY
            washRise.toValue = washEndY
            washRise.duration = washDuration
            washRise.timingFunction = curve

            let washStrength = Float(style.wash(dark: dark))
            let washFade = CAKeyframeAnimation(keyPath: "opacity")
            washFade.values = [0, washStrength, washStrength * 0.78, 0]
            washFade.keyTimes = [0, 0.14, 0.58, 1.0]
            washFade.duration = total

            let washGroup = CAAnimationGroup()
            washGroup.animations = [washRise, washFade]
            washGroup.duration = total
            washGroup.beginTime = now
            wash.add(washGroup, forKey: "waveWash")

            // 3. Twin luminous arched wave-crest ribbons (wide soft glow under a
            //    crisp bright blue-white crest line) rising seamlessly from below.
            let crestPath = UIBezierPath()
            crestPath.move(to: CGPoint(x: -12, y: style.crestArch * 0.35))
            crestPath.addQuadCurve(
                to: CGPoint(x: width + 12, y: style.crestArch * 0.35),
                controlPoint: CGPoint(x: width * 0.5, y: -style.crestArch)
            )
            for spec in style.crests {
                let travel = min(spec.travel, max(0.05, total - spec.delay))
                let riseDistance = sweep * spec.travelFraction
                for crisp in [false, true] {
                    let ribbon = CAShapeLayer()
                    ribbon.path = crestPath.cgPath
                    ribbon.fillColor = nil
                    ribbon.strokeColor = (crisp ? crestLight : accent).cgColor
                    ribbon.lineWidth = crisp ? spec.line : spec.band
                    ribbon.lineCap = .round
                    ribbon.position = CGPoint(x: 0, y: baselineY)
                    ribbon.opacity = 0
                    root.addSublayer(ribbon)

                    let rise = CABasicAnimation(keyPath: "position.y")
                    rise.fromValue = baselineY + 4
                    rise.toValue = baselineY - riseDistance
                    rise.duration = travel
                    rise.timingFunction = curve

                    let peak: Float = crisp ? 0.94 : spec.bandOpacity
                    let fade = CAKeyframeAnimation(keyPath: "opacity")
                    fade.values = [0, peak, peak * 0.65, 0]
                    fade.keyTimes = [0, 0.16, 0.58, 1.0]
                    fade.duration = travel

                    let group = CAAnimationGroup()
                    group.animations = [rise, fade]
                    group.duration = travel
                    group.beginTime = now + spec.delay
                    group.fillMode = .backwards
                    ribbon.add(group, forKey: "waveCrest")
                }
            }

            // 4. Rising primary-blue light streamers across the viewport width.
            let all = style.streamers(width: width, sweep: sweep)
            let streamers = lowPower ? Array(all.prefix(style.lowPowerStreamerCount)) : all
            let tint = style.tint(dark: dark)
            for (index, spec) in streamers.enumerated() {
                let streak = CALayer()
                streak.bounds = CGRect(x: 0, y: 0, width: spec.width, height: spec.height)
                streak.cornerRadius = min(style.streamerCorner, spec.width * 0.5)
                streak.cornerCurve = .continuous
                let alpha = tint.near + (tint.far - tint.near) * spec.progress
                streak.backgroundColor = accent.withAlphaComponent(CGFloat(alpha)).cgColor
                if index % 2 == 0 {
                    streak.borderColor = crestLight.withAlphaComponent(CGFloat(0.45 + 0.55 * (1 - spec.progress))).cgColor
                    streak.borderWidth = style.streamerRim
                }
                let startY = baselineY + spec.height * 0.4
                let endY = baselineY - spec.rise
                streak.position = CGPoint(x: spec.x, y: endY)
                streak.opacity = 0
                root.addSublayer(streak)

                let delay = style.streamerStart + spec.progress * style.streamerStagger
                let life = max(0.05, total - delay)
                let travelDur = min(style.streamerTravel, life)

                let rise = CABasicAnimation(keyPath: "position.y")
                rise.fromValue = startY
                rise.toValue = endY
                rise.duration = travelDur
                rise.timingFunction = curve

                let stretch = CAKeyframeAnimation(keyPath: "transform.scale.y")
                stretch.values = [0.55, 1.15, 0.85]
                stretch.keyTimes = [0, NSNumber(value: min(0.95, travelDur / life)), 1]
                stretch.duration = life

                let fade = CAKeyframeAnimation(keyPath: "opacity")
                fade.values = [0, 1, 0.72, 0]
                fade.keyTimes = [0, 0.16, NSNumber(value: min(0.95, travelDur / life)), 1]
                fade.duration = life

                let group = CAAnimationGroup()
                group.animations = [rise, stretch, fade]
                group.duration = life
                group.beginTime = now + delay
                group.fillMode = .backwards
                streak.add(group, forKey: "streamer")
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
        return (root, now)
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
        // Only clear bursts hosted directly on this view's own layer; waves
        // mounted on a window survive button/menu swaps or sheet dismissal.
        if window == nil, burst?.superlayer === layer {
            clearBurst()
        }
    }
}
#endif
