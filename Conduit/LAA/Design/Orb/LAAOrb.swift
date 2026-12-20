#if LAA_BUILD
import LAAKit
import SwiftUI

typealias LAAOrbState = LAAParticleOrb.State

/// Keeps existing transcript, working-strip, and loading callers on the unified glowing burst orb.
/// Defaults to the borderless Metal glowing particle burst (`LAAGlowingParticleBurstOrbView`)
/// while preserving the classic starburst disc (`LAABurstOrbView`) via Appearance Settings.
struct LAAOrbView: View {
    var state: LAAOrbState
    var level: Double = 0
    var diameter: CGFloat = LAASpace.s32
    var isOnScreen = true
    var styleOverride: LAAOrbStyle? = nil
    @Environment(\.laaForceReduceMotion) private var forceStill

    private var activeStyle: LAAOrbStyle {
        styleOverride ?? LAAOrbStyleStore.shared.style
    }

    var body: some View {
        switch activeStyle {
        case .glowingBurst:
            let canvasExtent = diameter * LAAGlowingParticleBurstMetrics.canvasScale
            Color.clear
                .frame(width: diameter, height: diameter)
                .overlay {
                    LAAGlowingParticleBurstOrbView(
                        state: state,
                        level: level,
                        diameter: diameter,
                        isOnScreen: isOnScreen && !forceStill
                    )
                    .frame(width: canvasExtent, height: canvasExtent)
                    .allowsHitTesting(false)
                }
                .accessibilityHidden(true)
        case .floralia:
            LAAFloraliaOrbView(
                state: state,
                level: level,
                diameter: diameter,
                isOnScreen: isOnScreen && !forceStill
            )
            .frame(width: diameter, height: diameter)
        case .classic:
            let hero = diameter >= LAAIconSize.tab
            let renderSize = hero ? diameter + LAASpace.s4 : diameter
            LAABurstOrbView(
                state: state,
                level: level,
                size: renderSize,
                isOnScreen: isOnScreen && !forceStill
            )
            .frame(width: diameter, height: diameter)
        }
    }
}

/// Luminous circular starburst of radial white/ice-silver light-streaks and sparkling outer dust
/// streaming continuously from a hot-white radial core to a crisp circular perimeter.
struct LAABurstOrbView: View {
    var state: LAAOrbState
    var level: Double = 0
    var size: CGFloat
    var isOnScreen = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaTabActive) private var tabActive
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var anchor = Date()

    private struct BurstParticle {
        let angle: Double
        let cosAngle: Double
        let sinAngle: Double
        let phaseOffset: Double
        let speed: Double
        let lengthFactor: Double
        let widthFactor: Double
        let isSparkle: Bool
        let iceMix: Double
        let twinkleFreq: Double
    }

    private static let particles: [BurstParticle] = {
        let count = 132
        let goldenAngle = Double.pi * (3.0 - sqrt(5.0))
        func hash(_ n: UInt64) -> Double {
            var x = n &+ 0x9E3779B97F4A7C15
            x = (x ^ (x >> 30)) &* 0xBF58476D1CE4E5B9
            x = (x ^ (x >> 27)) &* 0x94D049BB133111EB
            x = x ^ (x >> 31)
            return Double(x & 0xFFFFFFFF) / Double(0x1_0000_0000)
        }
        return (0..<count).map { index in
            let i = UInt64(index)
            let h0 = hash(i &* 5 &+ 1)
            let h1 = hash(i &* 5 &+ 2)
            let h2 = hash(i &* 5 &+ 3)
            let h3 = hash(i &* 5 &+ 4)
            let h4 = hash(i &* 5 &+ 5)
            let angle = (Double(index) * goldenAngle + (h0 - 0.5) * 0.24).truncatingRemainder(dividingBy: .pi * 2.0)
            return BurstParticle(
                angle: angle,
                cosAngle: cos(angle),
                sinAngle: sin(angle),
                phaseOffset: h1,
                speed: 0.68 + h2 * 0.64,
                lengthFactor: 0.09 + h3 * 0.16,
                widthFactor: 0.65 + h4 * 0.70,
                isSparkle: (index % 5 == 0) || (index % 7 == 0),
                iceMix: h2,
                twinkleFreq: 2.2 + h3 * 3.4
            )
        }
    }()

    @ObservedObject private var appActivity = LAAAppActivity.shared

    static func shouldAnimate(
        isOnScreen: Bool,
        reduceMotion: Bool,
        scenePhase: ScenePhase,
        visibleActive: Bool,
        tabActive: Bool = true
    ) -> Bool {
        isOnScreen && !reduceMotion && scenePhase == .active && visibleActive && tabActive
    }

    private var shouldAnimate: Bool {
        Self.shouldAnimate(
            isOnScreen: isOnScreen,
            reduceMotion: reduceMotion,
            scenePhase: scenePhase,
            visibleActive: appActivity.isVisibleActive,
            tabActive: tabActive
        )
    }

    private var frameInterval: TimeInterval {
        lowPower ? (1.0 / 20.0) : (1.0 / 60.0)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: frameInterval, paused: !shouldAnimate)) { context in
            let elapsed: Double = shouldAnimate ? max(0, context.date.timeIntervalSince(anchor)) : 0.35
            ZStack {
                Circle()
                    .fill(LAAModelInk.burstDisc)
                    .overlay {
                        if colorScheme == .light {
                            Circle().strokeBorder(LAAModelInk.burstRim, lineWidth: max(0.75, size * 0.025))
                        }
                    }

                Canvas { canvas, canvasSize in
                    drawBurst(in: &canvas, size: canvasSize, time: elapsed)
                }
                .clipShape(Circle())
            }
            .frame(width: size, height: size)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .accessibilityHidden(true)
    }

    private func drawBurst(in context: inout GraphicsContext, size: CGSize, time: Double) {
        let w = size.width
        let h = size.height
        let radius = min(w, h) * 0.5
        guard radius > 0.5 else { return }
        let center = CGPoint(x: w * 0.5, y: h * 0.5)

        let clampedLevel = min(1.0, max(0.0, level))
        let stateSpeed: Double
        let radiusScale: Double
        let baseAlpha: Double
        let corePulseFreq: Double

        switch state {
        case .idle:
            stateSpeed = 0.36
            radiusScale = 0.70
            baseAlpha = 0.72
            corePulseFreq = 1.4
        case .thinking:
            stateSpeed = 1.05
            radiusScale = 1.0
            baseAlpha = 1.0
            corePulseFreq = 2.8
        case .tool:
            stateSpeed = 1.28
            radiusScale = 1.0
            baseAlpha = 1.0
            corePulseFreq = 3.4
        case .listening, .speaking:
            stateSpeed = 0.92 + 0.68 * clampedLevel
            radiusScale = 0.84 + 0.16 * clampedLevel
            baseAlpha = 0.88 + 0.12 * clampedLevel
            corePulseFreq = 2.6 + 1.8 * clampedLevel
        }

        let pulse = 0.5 + 0.5 * sin(time * corePulseFreq)
        let circleRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.clip(to: Path(ellipseIn: circleRect))

        // 1. Soft icy outer radial bloom
        let haloRadius = radius * (0.48 + pulse * 0.06) * radiusScale
        let haloGradient = Gradient(stops: [
            .init(color: LAAModelInk.burstCoreWhite.opacity(0.42 * baseAlpha), location: 0.0),
            .init(color: LAAModelInk.burstIceTint.opacity(0.18 * baseAlpha), location: 0.45),
            .init(color: LAAModelInk.burstIceTint.opacity(0.0), location: 1.0),
        ])
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - haloRadius, y: center.y - haloRadius,
                                   width: haloRadius * 2, height: haloRadius * 2)),
            with: .radialGradient(haloGradient, center: center, startRadius: 0, endRadius: haloRadius)
        )

        // 2. Crisp radial light-streaks and outer sparkling dust
        let baseStroke = max(0.6, radius * 0.055)
        for particle in Self.particles {
            let progress = (time * particle.speed * stateSpeed + particle.phaseOffset).truncatingRemainder(dividingBy: 1.0)
            let fadeIn = smoothstep(0.0, 0.14, progress)
            let fadeOut = 1.0 - smoothstep(0.62, 1.0, progress)
            let envelope = fadeIn * fadeOut * baseAlpha
            guard envelope > 0.01 else { continue }

            if particle.isSparkle {
                let rNorm = (0.28 + progress * 0.68) * radiusScale
                let rPt = rNorm * radius
                let twinkle = 0.52 + 0.48 * sin(time * particle.twinkleFreq + particle.phaseOffset * .pi * 2.0)
                let alpha = min(1.0, envelope * twinkle * 0.95)
                let dotR = max(0.55, radius * 0.042 * particle.widthFactor * (1.0 - progress * 0.35))
                let px = center.x + particle.cosAngle * rPt
                let py = center.y + particle.sinAngle * rPt
                let dotRect = CGRect(x: px - dotR, y: py - dotR, width: dotR * 2, height: dotR * 2)
                let dotColor = particle.iceMix > 0.45 ? LAAModelInk.burstIceTint : LAAModelInk.burstCoreWhite
                context.fill(Path(ellipseIn: dotRect), with: .color(dotColor.opacity(alpha)))
            } else {
                let headNorm = (0.08 + progress * 0.88) * radiusScale
                let streakLenNorm = particle.lengthFactor * radiusScale * (0.65 + 0.35 * sin(progress * .pi))
                let tailNorm = max(0.04, headNorm - streakLenNorm)
                let headPt = headNorm * radius
                let tailPt = tailNorm * radius

                var path = Path()
                path.move(to: CGPoint(x: center.x + particle.cosAngle * tailPt,
                                      y: center.y + particle.sinAngle * tailPt))
                path.addLine(to: CGPoint(x: center.x + particle.cosAngle * headPt,
                                         y: center.y + particle.sinAngle * headPt))

                let lineW = max(0.55, baseStroke * particle.widthFactor * (1.0 - progress * 0.35))
                let color = progress < 0.32
                    ? LAAModelInk.burstCoreWhite.opacity(min(1.0, envelope * 0.98))
                    : LAAModelInk.burstIceTint.opacity(min(1.0, envelope * (0.90 - 0.15 * particle.iceMix)))
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineW, lineCap: .round))
            }
        }

        // 3. Hot-white luminous core
        let coreRadius = radius * (0.24 + pulse * 0.04) * (state == .idle ? 0.82 : 1.0)
        let coreGradient = Gradient(stops: [
            .init(color: LAAModelInk.burstCoreWhite.opacity(min(1.0, 1.0 * baseAlpha)), location: 0.0),
            .init(color: LAAModelInk.burstCoreWhite.opacity(0.76 * baseAlpha), location: 0.42),
            .init(color: LAAModelInk.burstIceTint.opacity(0.0), location: 1.0),
        ])
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - coreRadius, y: center.y - coreRadius,
                                   width: coreRadius * 2, height: coreRadius * 2)),
            with: .radialGradient(coreGradient, center: center, startRadius: 0, endRadius: coreRadius)
        )
    }

    private func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(1.0, max(0.0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3.0 - 2.0 * t)
    }
}
#endif
