#if LAA_BUILD
import XCTest
import UIKit
@testable import Conduit

@MainActor
final class SendEffectTests: XCTestCase {
    override func tearDown() {
        LAASendEffectCoordinator.shared.resetForTesting()
        super.tearDown()
    }

    func testPermeationWaveIsBoundedBottomRightAndMotionReductionUsesOnlyColor() {
        let style = LAASendEffectStyle.current
        let view = LAASendEffectView()
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        for _ in 0..<30 { view.play(color: .systemTeal, rim: .white, reduceMotion: false, lowPower: false) }
        XCTAssertEqual(view.layer.sublayers?.count, 1, "A second press replaces the active permeation wave")
        // Origin halo + circular Send-button ring + staggered permeation mist veils + crystalline tiles + leading-edge motes.
        let baseLayers = 2 + style.mistVeilCount
        let fullTotal = baseLayers + style.tileCount + style.moteCount
        let lowPowerTotal = baseLayers + style.lowPowerTileCount + style.lowPowerMoteCount
        XCTAssertEqual(view.burst?.sublayers?.count ?? 0, fullTotal)
        XCTAssertGreaterThan(fullTotal, lowPowerTotal)
        // Origin is strictly anchored in the bottom-right (Send button corner).
        XCTAssertGreaterThan(view.lastOrigin.x, view.bounds.width * 0.80)
        XCTAssertGreaterThan(view.lastOrigin.y, view.bounds.height * 0.85)

        view.play(color: .systemTeal, rim: .white, reduceMotion: false, lowPower: true)
        XCTAssertEqual(view.burst?.sublayers?.count ?? 0, lowPowerTotal)

        view.play(color: .systemTeal, rim: .white, reduceMotion: true)
        XCTAssertEqual(view.layer.sublayers?.count, 1)
        XCTAssertEqual(view.burst?.sublayers?.count, 1, "Reduce Motion keeps only the stationary bottom-right halo tint")
        // Reduce Motion: a colour opacity change in place, nothing moves or scales.
        let tint = try? XCTUnwrap(view.burst?.sublayers?.first)
        XCTAssertEqual(tint?.animationKeys() ?? [], ["lit"])
        XCTAssertEqual((tint?.animation(forKey: "lit") as? CAKeyframeAnimation)?.keyPath, "opacity")
        XCTAssertEqual(view.burst?.animationKeys() ?? [], ["lifetime"])
        XCTAssertEqual((view.burst?.animation(forKey: "lifetime") as? CABasicAnimation)?.keyPath, "opacity")
        XCTAssertFalse(view.isUserInteractionEnabled)
        XCTAssertFalse(view.isAccessibilityElement)
        view.didMoveToWindow()
        XCTAssertEqual(view.layer.sublayers?.count ?? 0, 0)
        XCTAssertNil(view.burst)
    }

    /// One send plays one permeation wave across both button tap and keyboard Enter.
    /// Every real send action (.send, .interrupt, .steer, .queue) triggers it;
    /// stop and unavailable never do.
    func testOneSendPlaysOnceAndCoversAllSendActions() {
        let request = LAASendEffect.Request(id: UUID(), at: 100)
        XCTAssertTrue(LAASendEffectView.claim(request, now: 100.05))
        XCTAssertFalse(LAASendEffectView.claim(request, now: 100.06), "A second caller never replays the same send")
        let late = LAASendEffect.Request(id: UUID(), at: 100)
        XCTAssertFalse(LAASendEffectView.claim(late, now: 100 + LAASendEffectView.freshness + 0.01),
                       "A stale request does not play after layout settles")
        let next = LAASendEffect.Request(id: UUID(), at: 200)
        XCTAssertTrue(LAASendEffectView.claim(next, now: 200), "The next send plays again")
        XCTAssertTrue(ComposerBar.sendEffectPlays(for: .send))
        XCTAssertTrue(ComposerBar.sendEffectPlays(for: .interrupt), "Sending now into a running reply is a send")
        XCTAssertTrue(ComposerBar.sendEffectPlays(for: .steer), "Steering a running reply is a send")
        XCTAssertTrue(ComposerBar.sendEffectPlays(for: .queue), "Queuing the next message is a send")
        XCTAssertFalse(ComposerBar.sendEffectPlays(for: .stop))
        XCTAssertFalse(ComposerBar.sendEffectPlays(for: .unavailable))
    }

    /// When sending without a software keyboard (Mac, hardware keyboard, voice,
    /// or already-hidden keyboard), the bottom-right permeation plays immediately
    /// and survives source view/sheet teardown.
    func testCoordinatorIgnitesImmediatelyFromBottomRightWhenKeyboardHiddenAndSurvivesTeardown() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 956))
        window.isHidden = false
        let coordinator = LAASendEffectCoordinator.shared
        coordinator.keyboardOcclusionOverride = 0

        let sendID = UUID()
        XCTAssertTrue(LAASendEffect.trigger(id: sendID, reduceMotion: false, window: window, lowPower: false))
        XCTAssertFalse(LAASendEffect.trigger(id: sendID, reduceMotion: false, window: window, lowPower: false),
                       "Same send ID must never double-trigger")
        XCTAssertFalse(coordinator.hasPendingBurst, "Immediate launch when software keyboard is hidden")
        XCTAssertNotNil(coordinator.activeBurst)

        let bursts = window.layer.sublayers?.filter { $0.name == LAASendEffectView.burstName } ?? []
        XCTAssertEqual(bursts.count, 1)
        XCTAssertEqual(bursts.first?.zPosition ?? 0, 1000)
        XCTAssertGreaterThan(coordinator.lastOrigin.x, 380, "Anchored cleanly in bottom-right (Send button side)")
        XCTAssertGreaterThan(coordinator.lastOrigin.y, 880, "Anchored near bottom edge")

        // Source view unmounting (Menu <-> Button swap or New Session sheet dismiss)
        // must NOT cancel the active window-hosted permeation wave.
        let transientButton = LAASendEffectView()
        transientButton.frame = CGRect(x: 380, y: 560, width: 36, height: 36)
        window.addSubview(transientButton)
        transientButton.removeFromSuperview()
        XCTAssertNotNil(coordinator.activeBurst, "Window-hosted permeation survives composer/sheet teardown")
        XCTAssertEqual(window.layer.sublayers?.filter { $0.name == LAASendEffectView.burstName }.count, 1)

        coordinator.clearBurst()
        XCTAssertNil(coordinator.activeBurst)
        XCTAssertFalse(window.layer.sublayers?.contains { $0.name == LAASendEffectView.burstName } ?? false)
    }

    /// On iPhone while the software keyboard is open (or already mid-retraction),
    /// the permeation waits until AFTER `keyboardDidHide` plus a crisp staggered
    /// beat before seeping outward from bottom-right so it is never hidden.
    func testCoordinatorDelaysPermeationUntilAfterKeyboardDismissalWithStaggeredBeat() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 956))
        window.isHidden = false
        let coordinator = LAASendEffectCoordinator.shared
        coordinator.keyboardOcclusionOverride = 336
        coordinator.postKeyboardDismissDelayOverride = 0.10
        coordinator.keyboardHideFallbackDelayOverride = 1.0

        // 1. Trigger while keyboard is up: queued, NOT yet drawn on screen.
        XCTAssertTrue(LAASendEffect.trigger(id: UUID(), reduceMotion: false, window: window, lowPower: false))
        XCTAssertTrue(coordinator.hasPendingBurst)
        XCTAssertNil(coordinator.activeBurst, "Must wait until keyboard finishes hiding")

        // 2. Simulate keyboard finishing its hide animation.
        coordinator.keyboardOcclusionOverride = 0
        coordinator.handleKeyboardDidHide()
        // Immediately after keyboardDidHide, still waiting the staggered beat.
        XCTAssertTrue(coordinator.hasPendingBurst)
        XCTAssertNil(coordinator.activeBurst, "Staggered delay keeps a crisp beat after keyboardDidHide")

        // 3. After the staggered delay elapses, permeation seeps cleanly from bottom-right.
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.18))
        XCTAssertFalse(coordinator.hasPendingBurst)
        XCTAssertNotNil(coordinator.activeBurst, "Permeation fires cleanly from bottom-right after staggered beat")
        XCTAssertGreaterThan(coordinator.lastOrigin.x, 380)
        XCTAssertGreaterThan(coordinator.lastOrigin.y, 880)

        // 4. Mid-retraction trigger (when caller resigned focus right before trigger):
        //    also waits for keyboardDidHide + fallback safety if notification never arrives.
        coordinator.clearBurst()
        coordinator.keyboardDismissingOverride = true
        coordinator.postKeyboardDismissDelayOverride = 0.05
        coordinator.keyboardHideFallbackDelayOverride = 0.10
        XCTAssertTrue(LAASendEffect.trigger(id: UUID(), reduceMotion: false, window: window, lowPower: false))
        XCTAssertTrue(coordinator.hasPendingBurst)
        XCTAssertNil(coordinator.activeBurst)

        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.18))
        XCTAssertFalse(coordinator.hasPendingBurst)
        XCTAssertNotNil(coordinator.activeBurst, "Safety fallback guarantees permeation never drops if keyboardDidHide is missed")
    }

    /// Style values define the bottom-right gradual permeating crystal geometry
    /// deterministically, enforce radial progressive arrival (never all-at-once),
    /// and respect the <= 1.0 s duration ceiling and single blue hue.
    func testStyleDefinesBottomRightGradualPermeationGeometryAndSingleBlue() {
        let style = LAASendEffectStyle.current
        XCTAssertLessThanOrEqual(style.duration, LAASendEffectStyle.maxDuration, "Over within one second")
        XCTAssertLessThanOrEqual(style.playedDuration, 1.0)
        XCTAssertGreaterThan(style.postKeyboardDismissDelay, 0.05)
        XCTAssertLessThanOrEqual(style.postKeyboardDismissDelay, 0.30)
        XCTAssertGreaterThan(style.keyboardHideFallbackDelay, style.postKeyboardDismissDelay)
        XCTAssertGreaterThan(style.seepSpread, 0.30, "Gradual seepage spreads arrival over >= 300 ms rather than firing all at once")
        XCTAssertLessThanOrEqual(style.seepStart + style.seepSpread + style.tileDuration, style.duration + 0.001)
        XCTAssertLessThanOrEqual(style.moteStart + style.moteSpread + style.moteDuration, style.duration + 0.001)
        XCTAssertGreaterThan(style.lowPowerTileCount, 0)
        XCTAssertLessThan(style.lowPowerTileCount, style.tileCount)
        XCTAssertGreaterThan(style.lowPowerMoteCount, 0)
        XCTAssertLessThan(style.lowPowerMoteCount, style.moteCount)

        let phone = CGSize(width: 440, height: 956)
        let origin = style.origin(in: phone, safeAreaInsets: UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0))
        XCTAssertGreaterThan(origin.x, phone.width - 60, "Bottom-right trailing anchor")
        XCTAssertLessThan(origin.x, phone.width, "Bottom-right anchor stays inside viewport")
        XCTAssertGreaterThan(origin.y, phone.height - 90, "Bottom-right vertical anchor")

        let mac = CGSize(width: 1280, height: 800)
        let macOrigin = style.origin(in: mac, safeAreaInsets: .zero)
        XCTAssertGreaterThan(macOrigin.x, mac.width - 60, "Mac Catalyst bottom-right anchor tracks trailing Send button")
        XCTAssertGreaterThan(macOrigin.y, mac.height - 60)

        let reach = style.effectiveReach(in: phone)
        XCTAssertGreaterThanOrEqual(reach, 240)

        let tiles = style.tiles(reach: reach)
        XCTAssertEqual(tiles, style.tiles(reach: reach), "Deterministic crystalline lattice layout")
        XCTAssertEqual(tiles.count, style.tileCount)
        XCTAssertTrue(tiles.contains { $0.kind == .soft })
        XCTAssertTrue(tiles.contains { $0.kind == .framed })
        XCTAssertTrue(tiles.contains { $0.kind == .mist })

        // Verify strictly leftward & upward permeation from bottom-right + progressive radial delay.
        var previousProgress = -1.0
        for t in tiles {
            XCTAssertGreaterThanOrEqual(t.angle, -.pi)
            XCTAssertLessThanOrEqual(t.angle, -.pi / 2, "Tiles permeate strictly leftward and upward from bottom-right")
            XCTAssertLessThan(t.startOffset.x, 0, "Tiles lie leftward of bottom-right origin")
            XCTAssertLessThan(t.startOffset.y, 0, "Tiles lie upward of bottom-right origin")
            XCTAssertLessThanOrEqual(t.driftOffset.x, 0)
            XCTAssertLessThanOrEqual(t.driftOffset.y, 0)
            XCTAssertGreaterThanOrEqual(t.progress, previousProgress)
            previousProgress = t.progress
        }
        let nearDelay = style.tileDelay(for: tiles.first!.progress)
        let farDelay = style.tileDelay(for: tiles.last!.progress)
        XCTAssertGreaterThan(farDelay - nearDelay, 0.30, "Outer tiles ignite significantly later than inner tiles (gradual permeation)")

        let motes = style.motes(reach: reach)
        XCTAssertEqual(motes, style.motes(reach: reach), "Deterministic leading-edge mote layout")
        XCTAssertEqual(motes.count, style.moteCount)
        for m in motes {
            XCTAssertLessThan(m.startOffset.x, 0)
            XCTAssertLessThan(m.startOffset.y, 0)
        }

        let blue = style.color?.ui(dark: false)
        var hue: CGFloat = 0
        blue?.getHue(&hue, saturation: nil, brightness: nil, alpha: nil)
        XCTAssertEqual(hue * 360, 214, accuracy: 3, "LAA primary blue #3487F8")
    }

    /// Captures the bottom-right gradual crystalline permeation on a 440 × 956
    /// phone screen in light and dark appearances after keyboard dismissal, and
    /// verifies clean one-shot release of all layers upon completion.
    func testBurstFinishesAndCaptureSequence() throws {
        let style = LAASendEffectStyle.current
        let coordinator = LAASendEffectCoordinator.shared
        coordinator.keyboardOcclusionOverride = 0
        for dark in [false, true] {
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let previousWindow = scene.windows.first(where: \.isKeyWindow)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
            defer { window.isHidden = true; previousWindow?.makeKeyAndVisible() }
            let host = UIViewController()
            window.rootViewController = host
            window.overrideUserInterfaceStyle = dark ? .dark : .light
            window.makeKeyAndVisible()
            host.view.backgroundColor = UIColor(red: dark ? 0.059 : 0.965, green: dark ? 0.106 : 0.949, blue: dark ? 0.110 : 0.914, alpha: 1)
            let bubble = UILabel(frame: CGRect(x: 24, y: 420, width: 300, height: 64))
            bubble.text = "  前の返信"
            bubble.backgroundColor = dark ? UIColor(white: 1, alpha: 0.08) : UIColor(white: 0, alpha: 0.05)
            bubble.layer.cornerRadius = 18
            bubble.clipsToBounds = true
            host.view.addSubview(bubble)
            host.view.layoutIfNeeded()

            XCTAssertTrue(LAASendEffect.trigger(id: UUID(), reduceMotion: false, style: style, window: window, lowPower: false))
            XCTAssertTrue(coordinator.activeBurst?.superlayer === window.layer, "Drawn on the window above content")
            for moment in [0.08, 0.22, 0.38, 0.56, 0.74] {
                window.layer.speed = 0
                window.layer.timeOffset = coordinator.startedAt + moment
                CATransaction.flush()
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "send-permeate-\(dark ? "dark" : "light")-\(Int(moment * 1000))"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            window.layer.speed = 1
            window.layer.timeOffset = 0
            CATransaction.flush()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: style.playedDuration + 0.15))
            XCTAssertNil(coordinator.activeBurst, "One-shot must release all layers")
            XCTAssertFalse(window.layer.sublayers?.contains { $0.zPosition == 1000 } ?? false)
        }
    }

    /// Every animation of a permeation wave ends within one second of ignition.
    func testEveryLayerEndsWithinOneSecond() {
        var long = LAASendEffectStyle.current
        long.duration = 3
        XCTAssertEqual(long.playedDuration, LAASendEffectStyle.maxDuration, "The ceiling holds whatever the value")
        for style in [LAASendEffectStyle.current, long] {
            let view = LAASendEffectView()
            view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            view.play(color: .systemBlue, rim: .white, reduceMotion: false, style: style, lowPower: false)
            let root = try? XCTUnwrap(view.burst)
            var ends: [CFTimeInterval] = []
            for layer in [root].compactMap({ $0 }) + (root?.sublayers ?? []) {
                for key in layer.animationKeys() ?? [] {
                    guard let animation = layer.animation(forKey: key) else { continue }
                    let begin = animation.beginTime == 0 ? 0 : animation.beginTime - view.startedAt
                    XCTAssertGreaterThanOrEqual(begin, -0.001)
                    ends.append(begin + animation.duration)
                    if let group = animation as? CAAnimationGroup {
                        for child in group.animations ?? [] {
                            XCTAssertLessThanOrEqual(child.beginTime + child.duration, group.duration + 0.001)
                        }
                    }
                }
            }
            XCTAssertFalse(ends.isEmpty)
            XCTAssertLessThanOrEqual(ends.max() ?? 0, LAASendEffectStyle.maxDuration + 0.001)
        }
    }

    /// SwiftUI updates the representable on every state change; a send plays
    /// once however many updates carry it, and the next send plays again.
    func testRepeatedUpdatesPlayOncePerSend() {
        let view = LAASendEffectView()
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let request = LAASendEffect.Request(id: UUID(), at: 500)
        var plays = 0
        for step in 0..<20 {
            if view.receive(request, color: .systemBlue, reduceMotion: false, now: 500 + Double(step) * 0.01, lowPower: false) { plays += 1 }
        }
        XCTAssertEqual(plays, 1, "Rapid updates with the same send")
        let other = LAASendEffectView()
        XCTAssertFalse(other.receive(request, color: .systemBlue, reduceMotion: false, now: 500.02, lowPower: false),
                       "A second view hearing the same send")
        XCTAssertFalse(view.receive(nil, color: .systemBlue, reduceMotion: false, now: 501, lowPower: false))
        let next = LAASendEffect.Request(id: UUID(), at: 600)
        XCTAssertTrue(view.receive(next, color: .systemBlue, reduceMotion: true, now: 600, lowPower: false))
        XCTAssertFalse(view.receive(next, color: .systemBlue, reduceMotion: true, now: 600.01, lowPower: false))
    }

    /// One blue: every drawn colour in the permeation wave is the primary blue #3487F8
    /// (lifted or shaded strictly along the same hue), never a second hue.
    func testEveryColourIsTheOneBlue() {
        let style = LAASendEffectStyle.current
        for dark in [false, true] {
            let view = LAASendEffectView()
            view.overrideUserInterfaceStyle = dark ? .dark : .light
            view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            view.play(color: .systemGreen, rim: .brown, reduceMotion: false, style: style, lowPower: false)
            var colours: [CGColor] = []
            var spriteLayerCount = 0
            for layer in view.burst?.sublayers ?? [] {
                colours += [layer.backgroundColor, layer.borderColor].compactMap { $0 }
                if let shape = layer as? CAShapeLayer { colours += [shape.fillColor, shape.strokeColor].compactMap { $0 } }
                if let gradient = layer as? CAGradientLayer { colours += (gradient.colors as? [CGColor]) ?? [] }
                if layer.contents != nil { spriteLayerCount += 1 }
            }
            XCTAssertGreaterThan(colours.count, 8, "Origin halo and permeation mist veils carry gradient colours")
            // Circular origin ring + crystalline tiles + leading-edge motes.
            XCTAssertEqual(spriteLayerCount, 1 + style.tileCount + style.moteCount,
                           "Origin ring, crystalline tiles, and seepage motes use pre-rendered luminous sprites")
            for colour in colours {
                var hue: CGFloat = 0, saturation: CGFloat = 0, alpha: CGFloat = 0
                UIColor(cgColor: colour).getHue(&hue, saturation: &saturation, brightness: nil, alpha: &alpha)
                guard alpha > 0.01, saturation > 0.05 else { continue }
                XCTAssertEqual(hue * 360, 214, accuracy: 4, "dark \(dark): a second hue in the permeation wave")
            }
        }
    }

    /// Work Session send buttons on Mac Catalyst (centered column or split panes)
    /// pass their live window-space center; `resolvedOrigin` anchors directly there
    /// while falling back to the settled bottom-right corner for nil/invalid inputs.
    func testResolvedOriginAnchorsToExplicitMacButtonAndFallsBackWhenInvalid() {
        let style = LAASendEffectStyle.current
        let mac = CGSize(width: 1280, height: 851)
        let defaultOrigin = style.origin(in: mac, safeAreaInsets: .zero)

        let splitPaneButton = CGPoint(x: 612, y: 792)
        XCTAssertEqual(
            style.resolvedOrigin(explicit: splitPaneButton, in: mac, safeAreaInsets: .zero),
            splitPaneButton,
            "Valid Mac split-pane Send button center is preserved"
        )

        XCTAssertEqual(
            style.resolvedOrigin(explicit: nil, in: mac, safeAreaInsets: .zero),
            defaultOrigin
        )
        XCTAssertEqual(
            style.resolvedOrigin(explicit: CGPoint(x: -10, y: 500), in: mac, safeAreaInsets: .zero),
            defaultOrigin,
            "Out-of-bounds negative X falls back to bottom-right"
        )
        XCTAssertEqual(
            style.resolvedOrigin(explicit: CGPoint(x: 1500, y: 500), in: mac, safeAreaInsets: .zero),
            defaultOrigin,
            "Out-of-bounds trailing X falls back to bottom-right"
        )
        XCTAssertEqual(
            style.resolvedOrigin(explicit: CGPoint(x: CGFloat.nan, y: 500), in: mac, safeAreaInsets: .zero),
            defaultOrigin,
            "Non-finite coordinates fall back cleanly"
        )
    }

    /// Explicit origin anchors immediately when no software keyboard is open
    /// (Mac Catalyst), while an open iPhone software keyboard still delays until
    /// after `keyboardDidHide` and settles at the bottom-right Send button corner.
    func testCoordinatorUsesExplicitOriginWithoutKeyboardAndSettledBottomRightAfterKeyboardDismiss() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1280, height: 851))
        window.isHidden = false
        let coordinator = LAASendEffectCoordinator.shared
        coordinator.keyboardOcclusionOverride = 0

        let paneSendCenter = CGPoint(x: 640, y: 790)
        XCTAssertTrue(LAASendEffect.trigger(
            id: UUID(),
            reduceMotion: false,
            window: window,
            origin: paneSendCenter,
            lowPower: false
        ))
        XCTAssertEqual(coordinator.lastOrigin, paneSendCenter, "Mac pane Send ignites from its actual Send button")

        coordinator.clearBurst()
        let phoneWindow = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 956))
        phoneWindow.isHidden = false
        coordinator.keyboardOcclusionOverride = 336
        coordinator.postKeyboardDismissDelayOverride = 0.05
        coordinator.keyboardHideFallbackDelayOverride = 1.0

        // Passing a pre-dismiss above-keyboard point must NOT leave the burst mid-screen.
        let preDismissCenter = CGPoint(x: 400, y: 540)
        XCTAssertTrue(LAASendEffect.trigger(
            id: UUID(),
            reduceMotion: false,
            window: phoneWindow,
            origin: preDismissCenter,
            lowPower: false
        ))
        XCTAssertTrue(coordinator.hasPendingBurst)
        coordinator.keyboardOcclusionOverride = 0
        coordinator.handleKeyboardDidHide()
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.12))
        XCTAssertFalse(coordinator.hasPendingBurst)
        XCTAssertNotNil(coordinator.activeBurst)
        XCTAssertGreaterThan(coordinator.lastOrigin.y, 880, "Post-keyboard-dismiss burst anchors at settled bottom-right Send button")
    }
}
#endif
