#if LAA_BUILD
import LAAKit
import SwiftUI

/// 3rd selectable `LAAOrbStyle.floralia` inspired by `@Ahtasham_Design`'s luxury flower orb,
/// bridging LAA (deep obsidian-teal crystal cavity) and LaaFloralia (sculptural plum/ivory petals).
///
/// Architectural guarantees (`laa-design show app`):
/// - Pure SwiftUI `Canvas` + `TimelineView` inside a crisp circular clip with `1pt` specular rim
///   and ZERO outer drop shadows.
/// - Text-free at every diameter (`16pt` working strip through `96pt` hero voice call).
/// - Smooth 5-state choreography (`.idle`, `.thinking`, `.tool`, `.listening`, `.speaking`),
///   including a calm silver-teal pearl luminescence in `.thinking`.
/// - Dynamic thermal & Low Power FPS throttling (`60 / 30 / 20 fps`).
/// - Deterministic sculpted still frame under `accessibilityReduceMotion` or `laaForceReduceMotion`.
struct LAAFloraliaOrbView: View {
    var state: LAAOrbState
    var level: Double = 0
    var diameter: CGFloat = LAASpace.s32
    var isOnScreen = true

    @Environment(\.laaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaTabActive) private var tabActive
    @ObservedObject private var appActivity = LAAAppActivity.shared

    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var thermalState = ProcessInfo.processInfo.thermalState
    @State private var anchor = Date()

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    static func shouldAnimate(
        isOnScreen: Bool,
        reduceMotion: Bool,
        scenePhase: ScenePhase,
        visibleActive: Bool,
        tabActive: Bool = true
    ) -> Bool {
        isOnScreen && !reduceMotion && scenePhase == .active && visibleActive && tabActive
    }

    static func targetFPS(
        lowPower: Bool,
        thermalState: ProcessInfo.ThermalState
    ) -> Double {
        if lowPower { return 20.0 }
        switch thermalState {
        case .critical, .serious:
            return 20.0
        case .fair:
            return 30.0
        case .nominal:
            return 60.0
        @unknown default:
            return 30.0
        }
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
        1.0 / Self.targetFPS(lowPower: lowPower, thermalState: thermalState)
    }

    var body: some View {
        let darkBrand = LAAThemeSets.laa.dark
        let lightBrand = LAAThemeSets.laa.light

        TimelineView(.animation(minimumInterval: frameInterval, paused: !shouldAnimate)) { context in
            let elapsed: Double = shouldAnimate ? max(0, context.date.timeIntervalSince(anchor)) : 0.42
            ZStack {
                Canvas { canvas, canvasSize in
                    drawFloraliaSphere(
                        in: &canvas,
                        size: canvasSize,
                        time: elapsed,
                        darkBrand: darkBrand,
                        lightBrand: lightBrand
                    )
                }
                .clipShape(Circle())

                // Crisp 1pt specular glass rim (zero outer drop shadow)
                Circle()
                    .strokeBorder(
                        Color(laa: darkBrand.accent).opacity(state == .thinking ? 0.55 : 0.42),
                        lineWidth: LAAStroke.rule
                    )
                    .allowsHitTesting(false)
            }
            .frame(width: diameter, height: diameter)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            thermalState = ProcessInfo.processInfo.thermalState
        }
        .accessibilityHidden(true)
    }

    // MARK: - 5-State Choreography Parameters

    private struct Choreography {
        let rotationSpeed: Double
        let breathFreq: Double
        let openness: Double
        let pearlMix: Double
        let plumWarmth: Double
        let coreGlow: Double
    }

    private func choreography(for state: LAAOrbState, level: Double) -> Choreography {
        let v = min(1.0, max(0.0, level))
        switch state {
        case .idle:
            return Choreography(
                rotationSpeed: 0.14,
                breathFreq: 0.9,
                openness: 0.58,
                pearlMix: 0.12,
                plumWarmth: 0.52,
                coreGlow: 0.65
            )
        case .thinking:
            // Calm silver-teal pearl luminescence
            return Choreography(
                rotationSpeed: 0.32,
                breathFreq: 1.5,
                openness: 0.46,
                pearlMix: 0.78,
                plumWarmth: 0.24,
                coreGlow: 0.92
            )
        case .tool:
            return Choreography(
                rotationSpeed: 0.52,
                breathFreq: 2.2,
                openness: 0.74,
                pearlMix: 0.38,
                plumWarmth: 0.64,
                coreGlow: 0.88
            )
        case .listening:
            return Choreography(
                rotationSpeed: 0.28 + 0.35 * v,
                breathFreq: 1.8 + 1.4 * v,
                openness: 0.62 + 0.28 * v,
                pearlMix: 0.28,
                plumWarmth: 0.48 + 0.20 * v,
                coreGlow: 0.78 + 0.22 * v
            )
        case .speaking:
            return Choreography(
                rotationSpeed: 0.36 + 0.48 * v,
                breathFreq: 2.1 + 2.0 * v,
                openness: 0.68 + 0.30 * v,
                pearlMix: 0.18,
                plumWarmth: 0.72 + 0.24 * v,
                coreGlow: 0.85 + 0.15 * v
            )
        }
    }

    // MARK: - Procedural Botanical Sphere Renderer

    private func drawFloraliaSphere(
        in context: inout GraphicsContext,
        size: CGSize,
        time: Double,
        darkBrand: LAAThemeColors,
        lightBrand: LAAThemeColors
    ) {
        let w = size.width
        let h = size.height
        let radius = min(w, h) * 0.5
        guard radius > 1.0 else { return }
        let center = CGPoint(x: w * 0.5, y: h * 0.5)
        let sphereRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.clip(to: Path(ellipseIn: sphereRect))

        let motion = choreography(for: state, level: level)
        let breath = 0.5 + 0.5 * sin(time * motion.breathFreq)
        let bloomScale = motion.openness + 0.08 * breath

        let obsidian = Color(laa: darkBrand.bg)
        let deepTeal = Color(laa: lightBrand.accent)
        let silverTeal = Color(laa: darkBrand.accent)
        let deepPlum = Color(laa: lightBrand.second)
        let rosePlum = Color(laa: darkBrand.second)
        let ivory = Color(laa: lightBrand.bg)
        let rimRule = Color(laa: darkBrand.rule)

        // 1. Deep obsidian-teal crystal cavity
        let cavityGradient = Gradient(stops: [
            .init(color: deepTeal.opacity(0.95), location: 0.0),
            .init(color: obsidian, location: 0.72),
            .init(color: obsidian, location: 1.0),
        ])
        let cavityCenter = CGPoint(x: center.x - radius * 0.16, y: center.y - radius * 0.18)
        context.fill(
            Path(ellipseIn: sphereRect),
            with: .radialGradient(cavityGradient, center: cavityCenter, startRadius: 0, endRadius: radius * 1.15)
        )

        // 2. Soft internal silver-teal pearl haze (heightened during .thinking)
        let pearlRadius = radius * (0.58 + 0.14 * motion.pearlMix)
        let pearlGradient = Gradient(stops: [
            .init(color: silverTeal.opacity(0.38 * motion.pearlMix + 0.14), location: 0.0),
            .init(color: deepTeal.opacity(0.18), location: 0.55),
            .init(color: obsidian.opacity(0.0), location: 1.0),
        ])
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - pearlRadius, y: center.y - pearlRadius,
                                   width: pearlRadius * 2, height: pearlRadius * 2)),
            with: .radialGradient(pearlGradient, center: center, startRadius: 0, endRadius: pearlRadius)
        )

        // 3. Outer sepal tier (8 sculptural deep teal petals)
        drawPetalTier(
            in: &context,
            center: center,
            radius: radius,
            count: 8,
            lengthRatio: 0.78 * bloomScale,
            widthRatio: 0.25,
            baseRotation: time * motion.rotationSpeed,
            fillColor: deepTeal.opacity(0.72),
            edgeColor: silverTeal.opacity(0.45),
            veinColor: rimRule.opacity(0.35),
            showVeins: radius >= 18
        )

        // 4. Mid LaaFloralia tier (6 plum-rose sculptural petals)
        drawPetalTier(
            in: &context,
            center: center,
            radius: radius,
            count: 6,
            lengthRatio: 0.62 * bloomScale,
            widthRatio: 0.22,
            baseRotation: -time * motion.rotationSpeed * 0.75 + (.pi / 6.0),
            fillColor: state == .thinking
                ? silverTeal.opacity(0.48)
                : deepPlum.opacity(0.68 + 0.18 * motion.plumWarmth),
            edgeColor: state == .thinking
                ? ivory.opacity(0.55)
                : rosePlum.opacity(0.72),
            veinColor: rosePlum.opacity(0.32),
            showVeins: radius >= 20
        )

        // 5. Inner crown tier (5 luminous ivory-rose petals)
        drawPetalTier(
            in: &context,
            center: center,
            radius: radius,
            count: 5,
            lengthRatio: 0.42 * (0.85 + 0.15 * bloomScale),
            widthRatio: 0.16,
            baseRotation: time * motion.rotationSpeed * 1.15 + (.pi / 5.0),
            fillColor: ivory.opacity(0.76 + 0.16 * motion.pearlMix),
            edgeColor: silverTeal.opacity(0.55),
            veinColor: ivory.opacity(0.4),
            showVeins: false
        )

        // 6. Luminous floral core / pearl nucleus
        let coreRadius = radius * (0.16 + 0.04 * breath)
        let coreGradient = Gradient(stops: [
            .init(color: ivory.opacity(min(1.0, motion.coreGlow)), location: 0.0),
            .init(color: silverTeal.opacity(0.68 * motion.coreGlow), location: 0.55),
            .init(color: silverTeal.opacity(0.0), location: 1.0),
        ])
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - coreRadius, y: center.y - coreRadius,
                                   width: coreRadius * 2, height: coreRadius * 2)),
            with: .radialGradient(coreGradient, center: center, startRadius: 0, endRadius: coreRadius)
        )

        // 7. Internal top-left crystal specular crescent
        var specularArc = Path()
        specularArc.addArc(
            center: center,
            radius: radius * 0.86,
            startAngle: .degrees(202),
            endAngle: .degrees(262),
            clockwise: false
        )
        context.stroke(
            specularArc,
            with: .color(ivory.opacity(0.52)),
            style: StrokeStyle(lineWidth: max(0.9, radius * 0.055), lineCap: .round)
        )
    }

    private func drawPetalTier(
        in context: inout GraphicsContext,
        center: CGPoint,
        radius: CGFloat,
        count: Int,
        lengthRatio: Double,
        widthRatio: Double,
        baseRotation: Double,
        fillColor: Color,
        edgeColor: Color,
        veinColor: Color,
        showVeins: Bool
    ) {
        let len = radius * lengthRatio
        let width = radius * widthRatio
        let strokeW = max(0.6, min(LAAStroke.rule, radius * 0.04))

        for index in 0..<count {
            let theta = baseRotation + (Double(index) / Double(count)) * .pi * 2.0
            let cosT = cos(theta)
            let sinT = sin(theta)
            let nx = -sinT
            let ny = cosT

            let tip = CGPoint(x: center.x + cosT * len, y: center.y + sinT * len)
            let shoulder = CGPoint(x: center.x + cosT * (len * 0.58), y: center.y + sinT * (len * 0.58))
            let cpLeft = CGPoint(x: shoulder.x + nx * width, y: shoulder.y + ny * width)
            let cpRight = CGPoint(x: shoulder.x - nx * width, y: shoulder.y - ny * width)

            var petal = Path()
            petal.move(to: center)
            petal.addQuadCurve(to: tip, control: cpLeft)
            petal.addQuadCurve(to: center, control: cpRight)
            petal.closeSubpath()

            context.fill(petal, with: .color(fillColor))
            context.stroke(
                petal,
                with: .color(edgeColor),
                style: StrokeStyle(lineWidth: strokeW, lineCap: .round, lineJoin: .round)
            )

            if showVeins {
                var vein = Path()
                vein.move(to: CGPoint(x: center.x + cosT * (len * 0.18), y: center.y + sinT * (len * 0.18)))
                vein.addLine(to: CGPoint(x: center.x + cosT * (len * 0.78), y: center.y + sinT * (len * 0.78)))
                context.stroke(
                    vein,
                    with: .color(veinColor),
                    style: StrokeStyle(lineWidth: strokeW * 0.75, lineCap: .round)
                )
            }
        }
    }
}
#endif
