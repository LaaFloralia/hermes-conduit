#if LAA_BUILD
import XCTest
import UIKit
@testable import Conduit

@MainActor
final class SendEffectTests: XCTestCase {
    override func tearDown() {
        LAASendEffectCoordinator.shared.keyboardOcclusionOverride = nil
        LAASendEffectCoordinator.shared.clearWave()
        super.tearDown()
    }

    func testWaveIsBoundedAndMotionReductionUsesOnlyColor() {
        let style = LAASendEffectStyle.current
        let view = LAASendEffectView()
        view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        for _ in 0..<30 { view.play(color: .systemTeal, rim: .white, reduceMotion: false, lowPower: false) }
        XCTAssertEqual(view.layer.sublayers?.count, 1, "A second press replaces the wave")
        // Bottom ignition band, rising blue wash, a soft glow + crisp line per crest,
        // and one layer per rising streamer.
        let decor = 2 + 2 * style.crests.count
        XCTAssertEqual(view.burst?.sublayers?.count ?? 0, decor + style.streamerCount)
        XCTAssertGreaterThan(view.burst?.sublayers?.count ?? 0, decor + style.lowPowerStreamerCount)
        view.play(color: .systemTeal, rim: .white, reduceMotion: false, lowPower: true)
        XCTAssertEqual(view.burst?.sublayers?.count ?? 0, decor + style.lowPowerStreamerCount)
        view.play(color: .systemTeal, rim: .white, reduceMotion: true)
        XCTAssertEqual(view.layer.sublayers?.count, 1)
        XCTAssertEqual(view.burst?.sublayers?.count, 1, "Reduce Motion keeps only the static bottom-edge tint")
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

    /// One send plays one wave across both button tap and keyboard Enter.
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

    /// The bottom-up wave ignites above the software keyboard when visible on
    /// iPhone (so Enter/Send remains unmistakably visible) and from the bottom
    /// viewport edge when closed, and survives source button/sheet teardown.
    func testCoordinatorIgnitesAboveKeyboardAndSurvivesViewTeardown() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 440, height: 956))
        window.isHidden = false
        let coordinator = LAASendEffectCoordinator.shared

        // 1. Keyboard up (336 pt software keyboard): baseline is y = 620 above keyboard.
        coordinator.keyboardOcclusionOverride = 336
        let idKeyboardUp = UUID()
        XCTAssertTrue(LAASendEffect.trigger(id: idKeyboardUp, reduceMotion: false, window: window, lowPower: false))
        XCTAssertFalse(LAASendEffect.trigger(id: idKeyboardUp, reduceMotion: false, window: window, lowPower: false),
                       "Same send ID must never double-trigger")
        let wavesUp = window.layer.sublayers?.filter { $0.name == LAASendEffectView.burstName } ?? []
        XCTAssertEqual(wavesUp.count, 1)
        XCTAssertEqual(coordinator.lastBaselineY, 620, accuracy: 0.5)
        XCTAssertEqual(wavesUp.first?.frame.width ?? 0, 440, accuracy: 0.5)
        XCTAssertEqual(wavesUp.first?.frame.maxY ?? 0, 620, accuracy: 0.5, "Clipped cleanly at keyboard top edge")
        XCTAssertEqual(wavesUp.first?.zPosition ?? 0, 1000)

        // 2. Source view unmounting (Menu <-> Button swap or New Session sheet dismiss)
        //    must NOT cancel the active window-hosted wave.
        let transientButton = LAASendEffectView()
        transientButton.frame = CGRect(x: 380, y: 560, width: 36, height: 36)
        window.addSubview(transientButton)
        transientButton.removeFromSuperview()
        XCTAssertNotNil(coordinator.activeWave, "Window-hosted wave survives composer/sheet teardown")
        XCTAssertEqual(window.layer.sublayers?.filter { $0.name == LAASendEffectView.burstName }.count, 1)

        // 3. Keyboard down: baseline is viewport bottom edge y = 956.
        coordinator.keyboardOcclusionOverride = 0
        XCTAssertTrue(LAASendEffect.trigger(id: UUID(), reduceMotion: false, window: window, lowPower: false))
        let wavesDown = window.layer.sublayers?.filter { $0.name == LAASendEffectView.burstName } ?? []
        XCTAssertEqual(wavesDown.count, 1, "New wave cleanly replaces previous wave")
        XCTAssertEqual(coordinator.lastBaselineY, 956, accuracy: 0.5)
        XCTAssertEqual(wavesDown.first?.frame.maxY ?? 0, 956, accuracy: 0.5)

        coordinator.clearWave()
        XCTAssertNil(coordinator.activeWave)
        XCTAssertFalse(window.layer.sublayers?.contains { $0.name == LAASendEffectView.burstName } ?? false)
    }

    /// Style values define the bottom-up geometry deterministically and respect
    /// the <= 1.0 s duration ceiling and single LAA primary blue (#3487F8).
    func testStyleDefinesBottomUpWaveGeometryAndSingleBlue() {
        let style = LAASendEffectStyle.current
        XCTAssertLessThanOrEqual(style.duration, LAASendEffectStyle.maxDuration, "Over within one second")
        XCTAssertLessThanOrEqual(style.playedDuration, 1.0)
        XCTAssertLessThanOrEqual(style.waveTravel, style.duration)
        XCTAssertLessThanOrEqual(style.streamerStart + style.streamerStagger + style.streamerTravel, style.duration)
        for crest in style.crests {
            XCTAssertLessThanOrEqual(crest.delay + crest.travel, style.duration)
            XCTAssertGreaterThan(crest.travelFraction, 0.5)
            XCTAssertGreaterThan(crest.band, crest.line)
        }
        XCTAssertGreaterThanOrEqual(style.crests.count, 2, "Twin layered wave crests")
        XCTAssertGreaterThanOrEqual(style.sweepHeight, 240)
        XCTAssertGreaterThan(style.bandHeight, 100)
        XCTAssertGreaterThan(style.ignitionHeight, 32)
        XCTAssertGreaterThan(style.lowPowerStreamerCount, 0)
        XCTAssertLessThan(style.lowPowerStreamerCount, style.streamerCount)

        let sweepKeyboardUp = style.effectiveSweep(baselineY: 620, topInset: 59)
        let sweepKeyboardDown = style.effectiveSweep(baselineY: 956, topInset: 59)
        XCTAssertGreaterThanOrEqual(sweepKeyboardUp, 240, "Clearly visible upward sweep above iPhone keyboard")
        XCTAssertLessThanOrEqual(sweepKeyboardUp, 620 - 59)
        XCTAssertGreaterThanOrEqual(sweepKeyboardDown, 280)

        let streamers = style.streamers(width: 440, sweep: sweepKeyboardUp)
        XCTAssertEqual(streamers, style.streamers(width: 440, sweep: sweepKeyboardUp), "Deterministic layout")
        XCTAssertEqual(streamers.count, style.streamerCount)
        var progress = 0.0
        for s in streamers {
            XCTAssertGreaterThanOrEqual(s.x, 8)
            XCTAssertLessThanOrEqual(s.x, 432)
            XCTAssertGreaterThan(s.rise, 40)
            XCTAssertGreaterThan(s.width, 0)
            XCTAssertGreaterThan(s.height, 0)
            XCTAssertGreaterThanOrEqual(s.progress, progress)
            progress = s.progress
        }
        let blue = style.color?.ui(dark: false)
        var hue: CGFloat = 0
        blue?.getHue(&hue, saturation: nil, brightness: nil, alpha: nil)
        XCTAssertEqual(hue * 360, 214, accuracy: 3, "LAA primary blue #3487F8")

        var fewer = style
        fewer.streamerCount = 8
        XCTAssertEqual(fewer.streamers(width: 440, sweep: 300).count, 8)
    }

    /// Captures the bottom-up primary-blue wave on a 440 × 956 phone screen in
    /// light and dark appearances with the keyboard visible, and verifies clean
    /// one-shot release of all layers upon completion.
    func testWaveFinishesAndCaptureSequence() throws {
        let style = LAASendEffectStyle.current
        let coordinator = LAASendEffectCoordinator.shared
        coordinator.keyboardOcclusionOverride = 336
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
            let keyboardMock = UIView(frame: CGRect(x: 0, y: 620, width: 440, height: 336))
            keyboardMock.backgroundColor = dark ? UIColor(white: 0.14, alpha: 1) : UIColor(white: 0.86, alpha: 1)
            host.view.addSubview(keyboardMock)
            host.view.layoutIfNeeded()

            XCTAssertTrue(LAASendEffect.trigger(id: UUID(), reduceMotion: false, style: style, window: window, lowPower: false))
            XCTAssertTrue(coordinator.activeWave?.superlayer === window.layer, "Drawn on the window above content")
            for moment in [0.06, 0.14, 0.24, 0.36, 0.50] {
                window.layer.speed = 0
                window.layer.timeOffset = coordinator.startedAt + moment
                CATransaction.flush()
                let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                    window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
                }
                let attachment = XCTAttachment(image: image)
                attachment.name = "send-wave-\(dark ? "dark" : "light")-\(Int(moment * 1000))"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            window.layer.speed = 1
            window.layer.timeOffset = 0
            CATransaction.flush()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: style.playedDuration + 0.15))
            XCTAssertNil(coordinator.activeWave, "One-shot must release all layers")
            XCTAssertFalse(window.layer.sublayers?.contains { $0.zPosition == 1000 } ?? false)
        }
    }

    /// Every animation of a wave ends within one second of the trigger.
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

    /// One blue: every drawn colour in the wave is the primary blue #3487F8
    /// (or that blue lifted toward white), never a second hue.
    func testEveryColourIsTheOneBlue() {
        let style = LAASendEffectStyle.current
        for dark in [false, true] {
            let view = LAASendEffectView()
            view.overrideUserInterfaceStyle = dark ? .dark : .light
            view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            view.play(color: .systemGreen, rim: .brown, reduceMotion: false, style: style, lowPower: false)
            var colours: [CGColor] = []
            for layer in view.burst?.sublayers ?? [] {
                colours += [layer.backgroundColor, layer.borderColor].compactMap { $0 }
                if let shape = layer as? CAShapeLayer { colours += [shape.fillColor, shape.strokeColor].compactMap { $0 } }
                if let gradient = layer as? CAGradientLayer { colours += (gradient.colors as? [CGColor]) ?? [] }
            }
            XCTAssertGreaterThan(colours.count, style.streamerCount)
            for colour in colours {
                var hue: CGFloat = 0, saturation: CGFloat = 0, alpha: CGFloat = 0
                UIColor(cgColor: colour).getHue(&hue, saturation: &saturation, brightness: nil, alpha: &alpha)
                guard alpha > 0.01, saturation > 0.05 else { continue }
                XCTAssertEqual(hue * 360, 214, accuracy: 4, "dark \(dark): a second hue in the wave")
            }
        }
    }
}
#endif
