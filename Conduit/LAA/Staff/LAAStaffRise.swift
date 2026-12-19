#if LAA_BUILD
import LAAKit
import SwiftUI
import UIKit

/// Pure deterministic choreography for Hortensia's iPhone cold-launch spectacle
/// aligned with the owner's reference (`x.com/jaimintf/status/2131503341771645090`):
/// 1) Giant Liquid Glass dome rises from the bottom edge and compresses into a
///    central luminous glass orb as the wordmark blur-dissolves.
/// 2) An abundant, overlapping fountain of all 3D Hortensia staff mascots,
///    Liquid Glass droplets, and micro-chips erupts upward from the central orb.
/// 3) The veil and orb dissolve smoothly into the live Hortensia shell.
enum LAAStaffRiseModel {
    static let duration: Double = 2.65
    static let orbCenterX: Double = 0.50
    static let orbCenterY: Double = 0.49
    static let domeStartY: Double = 0.96
    static let domeStartWidthFraction: Double = 1.14
    static let orbRestDiameter: Double = 70

    enum Payload: Sendable, Equatable {
        case staff(LAAStaff)
        case glassDrop
        case chip(String)
    }

    struct EmitterItem: Identifiable, Sendable {
        let id: Int
        let payload: Payload
        /// Start time within normalized `[0, 1]`.
        let spawn: Double
        /// Flight duration within normalized `[0, 1]`.
        let flight: Double
        /// Horizontal fan target offset from center (`-0.42 ... +0.42`).
        let spreadX: Double
        /// Vertical rise distance in viewport heights (`0.60 ... 0.78`).
        let riseY: Double
        /// Organic lateral sway amplitude.
        let sway: Double
        /// Sway phase in radians.
        let phase: Double
        /// Visual size as fraction of `min(width, height * 0.54)`.
        let sizeFactor: Double
        /// Initial tilt in degrees.
        let baseTilt: Double
        /// Total tumble delta in degrees across flight.
        let spin: Double
        /// Negative values emerge behind the central glass orb; positive in front.
        let depth: Double
    }

    struct DomeState: Equatable, Sendable {
        let centerYFraction: Double
        let diameter: Double
        let chromaticIntensity: Double
        let plusOpacity: Double
        let orbPulseScale: Double
        let shockwaveProgress: Double
        let overallOpacity: Double
    }

    struct ParticleState: Equatable, Sendable {
        let xFraction: Double
        let yFraction: Double
        let scale: Double
        let rotationDegrees: Double
        let opacity: Double
        let visible: Bool
    }

    static func clamp01(_ value: Double) -> Double {
        min(1, max(0, value))
    }

    static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        guard edge1 > edge0 else { return x < edge0 ? 0 : 1 }
        let t = clamp01((x - edge0) / (edge1 - edge0))
        return t * t * (3 - 2 * t)
    }

    static func backdropOpacity(at t: Double) -> Double {
        1 - smoothstep(0.82, 1.0, t)
    }

    static func titleState(at t: Double) -> (opacity: Double, blur: Double, scale: Double) {
        let dissolve = smoothstep(0.06, 0.25, t)
        let opacity = 1 - dissolve
        return (opacity: opacity, blur: dissolve * 16, scale: 1.0 - 0.12 * dissolve)
    }

    static func captionState(at t: Double) -> (opacity: Double, blur: Double, offsetY: Double) {
        let appear = smoothstep(0.30, 0.42, t)
        let exit = 1 - smoothstep(0.76, 0.90, t)
        let opacity = appear * exit
        return (opacity: opacity, blur: (1 - appear) * 10 + (1 - exit) * 6, offsetY: (1 - appear) * 12)
    }

    static func globeOpacity(at t: Double) -> Double {
        smoothstep(0.22, 0.34, t) * (1 - smoothstep(0.78, 0.94, t))
    }

    static func domeState(at t: Double, size: CGSize) -> DomeState {
        let sweep = smoothstep(0.03, 0.31, t)
        // Slight springy compression settle right as the dome becomes the central orb.
        let settleBounce = t > 0.25 && t < 0.40
            ? sin((t - 0.25) / 0.15 * .pi) * 0.05
            : 0
        let centerY = domeStartY + (orbCenterY - domeStartY) * sweep
        let startDiameter = max(orbRestDiameter, Double(size.width) * domeStartWidthFraction)
        // Accelerate diameter contraction smoothly so it feels like liquid surface tension.
        let radiusCurve = pow(sweep, 0.78)
        let baseDiameter = startDiameter + (orbRestDiameter - startDiameter) * radiusCurve

        // Vivid chromatic caustic ring shines during the giant dome sweep into the orb.
        let chromatic = smoothstep(0.02, 0.11, t) * (1 - smoothstep(0.22, 0.34, t))
        let plusOpacity = smoothstep(0.26, 0.34, t) * (1 - smoothstep(0.78, 0.90, t))

        // Responsive breathing pulse while waves erupt from the central orb.
        let eruptActive = smoothstep(0.29, 0.34, t) * (1 - smoothstep(0.72, 0.82, t))
        let eruptPulse = eruptActive * 0.065 * abs(sin((t - 0.29) * .pi * 7.5))
        let exitContract = smoothstep(0.80, 0.96, t)
        let pulseScale = (1 + settleBounce + eruptPulse) * (1 - 0.36 * exitContract)

        let shockwave = clamp01((t - 0.27) / 0.17)
        let overallOpacity = 1 - smoothstep(0.80, 0.96, t)
        return DomeState(
            centerYFraction: centerY,
            diameter: baseDiameter,
            chromaticIntensity: chromatic,
            plusOpacity: plusOpacity,
            orbPulseScale: pulseScale,
            shockwaveProgress: shockwave,
            overallOpacity: overallOpacity
        )
    }

    static func particleState(for item: EmitterItem, at t: Double) -> ParticleState {
        let u = (t - item.spawn) / item.flight
        guard u > 0, u < 1.04 else {
            return ParticleState(xFraction: orbCenterX, yFraction: orbCenterY, scale: 0.1, rotationDegrees: item.baseTilt, opacity: 0, visible: false)
        }
        let p = clamp01(u)
        let easeOut = 1 - pow(1 - p, 3)
        // Buoyant upward fountain from the central orb to past the top edge.
        let riseProgress = 0.44 * easeOut + 0.56 * pow(p, 1.32)
        let y = orbCenterY - item.riseY * riseProgress
        // Fan out smoothly from tight inside the orb into a wide, lively bouquet plume.
        let fan = pow(p, 0.58)
        let x = orbCenterX + item.spreadX * 1.16 * fan + item.sway * sin(p * .pi * 2.1 + item.phase)

        // Pop out from behind/inside the glass orb with bouncy bloom.
        let pop = smoothstep(0.0, 0.15, p)
        let overshoot = p < 0.30 ? 0.12 * sin((p / 0.30) * .pi) : 0
        let scale = 0.16 + 0.84 * pop + overshoot

        let rotation = item.baseTilt + item.spin * (p - 0.30)
        let fadeIn = smoothstep(0.0, 0.09, p)
        let globalExit = 1 - smoothstep(0.84, 0.99, t)
        let topClearFade = 1 - smoothstep(0.92, 1.0, p)
        let opacity = fadeIn * globalExit * topClearFade

        return ParticleState(
            xFraction: x,
            yFraction: y,
            scale: scale,
            rotationDegrees: rotation,
            opacity: opacity,
            visible: opacity > 0.005
        )
    }

    /// 34 dense fountain items erupting from the central Liquid Glass orb across
    /// overlapping back and front waves: all 13 bundled 3D staff mascots (with a
    /// lush second wave for abundance), translucent Liquid Glass droplets, and
    /// crisp tilted Hortensia micro-badges.
    static let items: [EmitterItem] = [
        // Wave 1 — Opening burst right out of the central glass orb (t: 0.28..0.41)
        .init(id: 0,  payload: .staff(.monet),           spawn: 0.285, flight: 0.54, spreadX: -0.02, riseY: 0.68, sway:  0.018, phase: 0.2, sizeFactor: 0.235, baseTilt:  -6, spin:  10, depth:  3.0),
        .init(id: 1,  payload: .staff(.design),          spawn: 0.295, flight: 0.50, spreadX: -0.24, riseY: 0.64, sway: -0.025, phase: 1.1, sizeFactor: 0.185, baseTilt: -16, spin: -12, depth:  1.4),
        .init(id: 2,  payload: .staff(.cto),             spawn: 0.305, flight: 0.51, spreadX:  0.25, riseY: 0.66, sway:  0.022, phase: 2.3, sizeFactor: 0.190, baseTilt:  14, spin:  14, depth:  1.6),
        .init(id: 3,  payload: .glassDrop,               spawn: 0.300, flight: 0.46, spreadX: -0.11, riseY: 0.72, sway:  0.030, phase: 0.6, sizeFactor: 0.088, baseTilt:   0, spin:   0, depth: -0.4),
        .init(id: 4,  payload: .chip("Monet"),           spawn: 0.315, flight: 0.49, spreadX:  0.14, riseY: 0.63, sway: -0.018, phase: 1.7, sizeFactor: 0.165, baseTilt:  -9, spin:  12, depth:  2.2),
        .init(id: 5,  payload: .staff(.argus),           spawn: 0.320, flight: 0.52, spreadX:  0.34, riseY: 0.69, sway: -0.020, phase: 2.9, sizeFactor: 0.195, baseTilt:  18, spin: -14, depth: -1.1),
        .init(id: 6,  payload: .staff(.cmo),             spawn: 0.328, flight: 0.50, spreadX: -0.33, riseY: 0.67, sway:  0.024, phase: 0.9, sizeFactor: 0.180, baseTilt: -14, spin:  16, depth: -0.9),
        .init(id: 7,  payload: .staff(.cfo),             spawn: 0.338, flight: 0.48, spreadX: -0.15, riseY: 0.70, sway: -0.016, phase: 3.4, sizeFactor: 0.172, baseTilt:  11, spin: -15, depth:  0.9),
        .init(id: 8,  payload: .glassDrop,               spawn: 0.342, flight: 0.44, spreadX:  0.29, riseY: 0.73, sway: -0.024, phase: 2.1, sizeFactor: 0.072, baseTilt:   0, spin:   0, depth:  2.5),
        .init(id: 9,  payload: .staff(.cpo),             spawn: 0.350, flight: 0.51, spreadX:  0.08, riseY: 0.71, sway:  0.026, phase: 4.1, sizeFactor: 0.176, baseTilt: -12, spin:  13, depth: -1.3),
        .init(id: 10, payload: .staff(.reviewer),        spawn: 0.360, flight: 0.50, spreadX: -0.28, riseY: 0.65, sway:  0.019, phase: 1.5, sizeFactor: 0.184, baseTilt:  15, spin: -11, depth:  1.8),
        .init(id: 11, payload: .chip("LAA"),             spawn: 0.368, flight: 0.48, spreadX: -0.19, riseY: 0.64, sway: -0.020, phase: 2.6, sizeFactor: 0.145, baseTilt:  12, spin: -10, depth:  2.4),

        // Wave 2 — Full dense centerpiece plume (t: 0.37..0.51)
        .init(id: 12, payload: .staff(.researcher),      spawn: 0.376, flight: 0.51, spreadX:  0.22, riseY: 0.69, sway: -0.025, phase: 0.4, sizeFactor: 0.175, baseTilt: -17, spin:  15, depth:  1.1),
        .init(id: 13, payload: .staff(.cro),             spawn: 0.386, flight: 0.49, spreadX: -0.06, riseY: 0.72, sway:  0.028, phase: 3.1, sizeFactor: 0.168, baseTilt:   9, spin: -14, depth: -0.7),
        .init(id: 14, payload: .staff(.clo),             spawn: 0.394, flight: 0.50, spreadX:  0.36, riseY: 0.66, sway: -0.018, phase: 1.9, sizeFactor: 0.174, baseTilt: -13, spin:  11, depth:  0.6),
        .init(id: 15, payload: .glassDrop,               spawn: 0.400, flight: 0.43, spreadX: -0.36, riseY: 0.74, sway:  0.022, phase: 4.7, sizeFactor: 0.095, baseTilt:   0, spin:   0, depth:  2.1),
        .init(id: 16, payload: .staff(.cso),             spawn: 0.408, flight: 0.49, spreadX: -0.21, riseY: 0.68, sway:  0.021, phase: 2.2, sizeFactor: 0.178, baseTilt:  16, spin: -12, depth: -1.2),
        .init(id: 17, payload: .staff(.monetUncensored), spawn: 0.418, flight: 0.51, spreadX:  0.12, riseY: 0.69, sway: -0.022, phase: 0.8, sizeFactor: 0.195, baseTilt:  -8, spin:  12, depth:  2.0),
        .init(id: 18, payload: .chip("Work"),            spawn: 0.425, flight: 0.47, spreadX:  0.28, riseY: 0.65, sway:  0.015, phase: 3.8, sizeFactor: 0.155, baseTilt: -11, spin:  14, depth:  2.3),
        .init(id: 19, payload: .staff(.monet),           spawn: 0.435, flight: 0.52, spreadX: -0.09, riseY: 0.67, sway:  0.020, phase: 1.3, sizeFactor: 0.225, baseTilt:   7, spin: -10, depth:  2.9),
        .init(id: 20, payload: .glassDrop,               spawn: 0.442, flight: 0.44, spreadX:  0.04, riseY: 0.75, sway: -0.028, phase: 2.5, sizeFactor: 0.078, baseTilt:   0, spin:   0, depth: -0.5),
        .init(id: 21, payload: .staff(.design),          spawn: 0.452, flight: 0.49, spreadX: -0.34, riseY: 0.68, sway:  0.024, phase: 4.3, sizeFactor: 0.180, baseTilt: -18, spin:  16, depth:  1.2),
        .init(id: 22, payload: .staff(.argus),           spawn: 0.462, flight: 0.50, spreadX:  0.19, riseY: 0.70, sway: -0.021, phase: 0.7, sizeFactor: 0.188, baseTilt:  13, spin: -15, depth: -1.0),
        .init(id: 23, payload: .staff(.cto),             spawn: 0.472, flight: 0.48, spreadX: -0.17, riseY: 0.67, sway: -0.017, phase: 2.8, sizeFactor: 0.182, baseTilt: -10, spin:  13, depth:  1.5),

        // Wave 3 — Sustaining upper cascade & glass sparkle tail (t: 0.48..0.60)
        .init(id: 24, payload: .chip("Voice"),           spawn: 0.482, flight: 0.46, spreadX: -0.26, riseY: 0.65, sway:  0.016, phase: 1.4, sizeFactor: 0.155, baseTilt:  10, spin: -12, depth:  2.1),
        .init(id: 25, payload: .staff(.cmo),             spawn: 0.492, flight: 0.48, spreadX:  0.31, riseY: 0.68, sway: -0.022, phase: 3.5, sizeFactor: 0.175, baseTilt:  15, spin: -14, depth:  0.8),
        .init(id: 26, payload: .glassDrop,               spawn: 0.498, flight: 0.43, spreadX: -0.03, riseY: 0.72, sway:  0.026, phase: 0.3, sizeFactor: 0.086, baseTilt:   0, spin:   0, depth:  2.4),
        .init(id: 27, payload: .staff(.reviewer),        spawn: 0.508, flight: 0.47, spreadX:  0.09, riseY: 0.69, sway: -0.020, phase: 4.0, sizeFactor: 0.182, baseTilt: -14, spin:  12, depth: -0.8),
        .init(id: 28, payload: .staff(.cfo),             spawn: 0.520, flight: 0.46, spreadX: -0.29, riseY: 0.67, sway:  0.020, phase: 1.8, sizeFactor: 0.168, baseTilt:  12, spin: -11, depth:  1.0),
        .init(id: 29, payload: .staff(.researcher),      spawn: 0.532, flight: 0.45, spreadX:  0.24, riseY: 0.68, sway: -0.018, phase: 2.7, sizeFactor: 0.170, baseTilt: -15, spin:  14, depth: -0.6),
        .init(id: 30, payload: .staff(.cpo),             spawn: 0.544, flight: 0.45, spreadX: -0.12, riseY: 0.67, sway:  0.022, phase: 0.5, sizeFactor: 0.172, baseTilt:   8, spin: -13, depth:  1.3),
        .init(id: 31, payload: .glassDrop,               spawn: 0.554, flight: 0.42, spreadX:  0.17, riseY: 0.71, sway: -0.024, phase: 3.2, sizeFactor: 0.074, baseTilt:   0, spin:   0, depth:  1.9),
        .init(id: 32, payload: .staff(.monet),           spawn: 0.566, flight: 0.43, spreadX:  0.01, riseY: 0.66, sway: -0.014, phase: 1.1, sizeFactor: 0.215, baseTilt:  -5, spin:   9, depth:  2.8),
        .init(id: 33, payload: .staff(.clo),             spawn: 0.580, flight: 0.42, spreadX: -0.22, riseY: 0.65, sway:  0.018, phase: 4.5, sizeFactor: 0.165, baseTilt:  11, spin: -10, depth: -0.9),
    ]
}

/// A single, non-modal Liquid Glass + 3D staff fountain pass over the live iPhone shell.
/// No movie players or network requests; skips automatically under Reduce Motion,
/// VoiceOver, or when launched directly into a call or deep link.
struct LAAStaffRise: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    let interrupted: Bool
    @State private var portraits: [LAAStaff: UIImage] = [:]
    @State private var start: Date?
    @State private var finished = false
    @MainActor private static var presented = false

    private var enabled: Bool {
        !finished && !interrupted && !reduceMotion && !UIAccessibility.isVoiceOverRunning
            && UIDevice.current.userInterfaceIdiom == .phone && phase == .active
    }

    var body: some View {
        ZStack {
            if enabled, let start {
                TimelineView(.animation(minimumInterval: 1.0 / 60)) { clock in
                    let t = LAAStaffRiseModel.clamp01(
                        clock.date.timeIntervalSince(start) / LAAStaffRiseModel.duration
                    )
                    LAAStaffRiseCanvas(
                        progress: t,
                        portraits: portraits,
                        isDark: colorScheme == .dark,
                        reduceTransparency: reduceTransparency
                    )
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: enabled) {
            guard enabled, !Self.presented else { return }
            Self.presented = true
            let loader = Task.detached(priority: .userInitiated) {
                var frames: [LAAStaff: UIImage] = [:]
                for staff in LAAStaff.allCases {
                    if Task.isCancelled { break }
                    let image = LAAStaffBadgeImageCache.shared.image(for: "laa-" + staff.rawValue, staff: staff)
                    frames[staff] = image?.preparingThumbnail(of: CGSize(width: 256, height: 256)) ?? image
                }
                return frames
            }
            defer {
                finished = true
                start = nil
                portraits.removeAll()
            }
            let frames = await withTaskCancellationHandler { await loader.value } onCancel: { loader.cancel() }
            guard !Task.isCancelled, frames[.monet] != nil else { return }
            portraits = frames
            start = Date()
            try? await Task.sleep(for: .seconds(LAAStaffRiseModel.duration))
        }
    }
}

/// Stateless frame renderer for `LAAStaffRise`, shared between live 60 fps launch
/// playback and deterministic verification renders.
struct LAAStaffRiseCanvas: View {
    let progress: Double
    let portraits: [LAAStaff: UIImage]
    let isDark: Bool
    let reduceTransparency: Bool

    private var darkCanvas: Color { LAAColorValues.color(LAAColorValues.burstDiscHex) }
    private var iceRim: Color { LAAColorValues.color(LAAColorValues.burstRimDarkHex) }
    private var deepRim: Color { LAAColorValues.color(LAAColorValues.burstRimLightHex) }
    private var coreHighlight: Color { LAAColorValues.color(LAAColorValues.burstCoreWhiteHex) }
    private var iceTint: Color { LAAColorValues.color(LAAColorValues.burstIceTintHex) }
    private var astraBlue: Color { LAAColorValues.modelAstra }
    private var deepBlue: Color { LAAColorValues.deepSeekBrand }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let dome = LAAStaffRiseModel.domeState(at: progress, size: size)
            let title = LAAStaffRiseModel.titleState(at: progress)
            let caption = LAAStaffRiseModel.captionState(at: progress)
            let globeAlpha = LAAStaffRiseModel.globeOpacity(at: progress)
            let backdropAlpha = LAAStaffRiseModel.backdropOpacity(at: progress)

            ZStack {
                atmosphericBackdrop(size: size)
                    .opacity(backdropAlpha)

                if globeAlpha > 0.005 {
                    wireframeGlobe(size: size, shockwave: dome.shockwaveProgress)
                        .opacity(globeAlpha)
                }

                if title.opacity > 0.005 {
                    heroWordmark(size: size)
                        .scaleEffect(title.scale)
                        .blur(radius: title.blur)
                        .opacity(title.opacity)
                        .position(x: size.width * 0.50, y: size.height * 0.34)
                }

                // Back-depth erupting stream (emerges behind the translucent central glass orb).
                fountainLayer(size: size, foreground: false)

                // Central rising Liquid Glass dome -> luminous focal orb.
                if dome.overallOpacity > 0.005 {
                    liquidGlassDome(dome: dome, size: size)
                        .position(x: size.width * LAAStaffRiseModel.orbCenterX,
                                  y: size.height * dome.centerYFraction)
                        .opacity(dome.overallOpacity)
                }

                // Front-depth hero 3D staff mascots, droplets & chips bursting ahead of the orb.
                fountainLayer(size: size, foreground: true)

                if caption.opacity > 0.005 {
                    editorialCaption
                        .blur(radius: caption.blur)
                        .opacity(caption.opacity)
                        .offset(y: caption.offsetY)
                        .position(x: size.width * 0.50, y: size.height * 0.68)
                }
            }
            .frame(width: size.width, height: size.height)
        }
    }

    @ViewBuilder
    private func atmosphericBackdrop(size: CGSize) -> some View {
        ZStack {
            if isDark {
                darkCanvas
                // laa-design:allow gradient Owner-specified launch spectacle atmospheric glow matching ref video.
                RadialGradient(
                    colors: [
                        astraBlue.opacity(0.16),
                        LAAColor.link.opacity(0.08),
                        darkCanvas.opacity(0)
                    ],
                    center: UnitPoint(x: 0.5, y: 0.49),
                    startRadius: 12,
                    endRadius: size.width * 0.85
                )
                starfieldCanvas
            } else {
                LAAColor.background
                // laa-design:allow gradient Owner-specified airy sky-paper launch backdrop matching ref light variant.
                LinearGradient(
                    colors: [
                        LAAColor.link.opacity(0.24),
                        iceTint.opacity(0.36),
                        LAAColor.background.opacity(0.96)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                lightCloudMistCanvas
            }
        }
    }

    private var starfieldCanvas: some View {
        Canvas { context, size in
            for i in 0..<44 {
                let fx = Double((i * 73 + 19) % 100) / 100.0
                let fy = Double((i * 41 + 7) % 100) / 100.0
                let radius = (i % 4 == 0) ? 1.35 : 0.85
                let twinkle = 0.25 + 0.55 * abs(sin(progress * .pi * 3.0 + Double(i) * 0.7))
                let rect = CGRect(
                    x: fx * size.width - radius,
                    y: fy * size.height - radius,
                    width: radius * 2,
                    height: radius * 2
                )
                context.fill(Path(ellipseIn: rect), with: .color(iceRim.opacity(twinkle * 0.55)))
            }
        }
    }

    private var lightCloudMistCanvas: some View {
        Canvas { context, size in
            let puffs: [(Double, Double, Double, Double, Double)] = [
                (0.14, 0.90, 0.74, 0.26, 0.58),
                (0.54, 0.88, 0.84, 0.28, 0.66),
                (0.88, 0.92, 0.70, 0.24, 0.55),
                (0.32, 0.96, 0.92, 0.26, 0.76),
                (0.72, 0.98, 0.88, 0.25, 0.74),
            ]
            for (cx, cy, rw, rh, alpha) in puffs {
                let drift = sin(progress * .pi) * 10
                let rect = CGRect(
                    x: (cx - rw * 0.5) * size.width + drift,
                    y: (cy - rh * 0.5) * size.height,
                    width: rw * size.width,
                    height: rh * size.height
                )
                context.fill(Path(ellipseIn: rect), with: .color(coreHighlight.opacity(alpha)))
            }
        }
        .blur(radius: 24)
    }

    private func wireframeGlobe(size: CGSize, shockwave: Double) -> some View {
        Canvas { context, canvasSize in
            let center = CGPoint(x: canvasSize.width * LAAStaffRiseModel.orbCenterX,
                                 y: canvasSize.height * LAAStaffRiseModel.orbCenterY)
            let radius = min(canvasSize.width * 0.38, canvasSize.height * 0.20)
            let strokeBase = isDark ? iceRim : deepRim
            let lineAlpha = isDark ? 0.17 : 0.075
            let spin = progress * 1.15

            // Outer sphere rim
            let outerRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
            context.stroke(Path(ellipseIn: outerRect), with: .color(strokeBase.opacity(lineAlpha * 1.15)), lineWidth: 0.75)

            // Rotating longitude meridians
            for i in 0..<5 {
                let angle = spin + Double(i) * (.pi / 5.0)
                let rx = max(6, abs(cos(angle)) * radius)
                let rect = CGRect(x: center.x - rx, y: center.y - radius, width: rx * 2, height: radius * 2)
                context.stroke(Path(ellipseIn: rect), with: .color(strokeBase.opacity(lineAlpha * 0.85)), lineWidth: 0.65)
            }

            // Latitude parallels
            for fraction in [-0.52, -0.18, 0.18, 0.52] {
                let y = center.y + radius * fraction
                let halfW = radius * sqrt(max(0.01, 1 - fraction * fraction))
                let halfH = halfW * 0.24
                let rect = CGRect(x: center.x - halfW, y: y - halfH, width: halfW * 2, height: halfH * 2)
                context.stroke(Path(ellipseIn: rect), with: .color(strokeBase.opacity(lineAlpha * 0.9)), lineWidth: 0.65)
            }

            // Activation shockwave sweep right as the orb ignites the fountain
            if shockwave > 0.01 && shockwave < 0.99 {
                let waveR = (LAAStaffRiseModel.orbRestDiameter * 0.5) + (radius * 1.18) * shockwave
                let waveAlpha = (1 - shockwave) * (isDark ? 0.62 : 0.48)
                let waveRect = CGRect(x: center.x - waveR, y: center.y - waveR, width: waveR * 2, height: waveR * 2)
                context.stroke(
                    Path(ellipseIn: waveRect),
                    with: .color((isDark ? iceTint : LAAColor.link).opacity(waveAlpha)),
                    lineWidth: 2.0 * (1 - shockwave * 0.6)
                )
            }
        }
    }

    private func heroWordmark(size: CGSize) -> some View {
        let baseSize = min(72, max(54, size.width * 0.162))
        return VStack(spacing: LAASpace.s4) {
            ZStack {
                // Sculptural liquid-chrome offset rim matching ref UN REEL / AS TRA lettering
                Text(verbatim: "LAA")
                    .font(.system(size: baseSize, weight: .black, design: .rounded))
                    .tracking(baseSize * 0.09)
                    .foregroundStyle(isDark ? astraBlue.opacity(0.45) : deepRim.opacity(0.26))
                    .offset(x: 0, y: 2.5)
                Text(verbatim: "LAA")
                    .font(.system(size: baseSize, weight: .black, design: .rounded))
                    .tracking(baseSize * 0.09)
                    .foregroundStyle(
                        // laa-design:allow gradient Owner-specified metallic liquid-glass wordmark matching ref video.
                        LinearGradient(
                            colors: isDark
                                ? [coreHighlight, iceRim, astraBlue.opacity(0.88), coreHighlight.opacity(0.92)]
                                : [coreHighlight, iceTint, deepRim.opacity(0.72), coreHighlight],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    // laa-design:allow shadow Owner-specified specular elevation on launch wordmark.
                    .shadow(color: (isDark ? astraBlue : deepRim).opacity(0.32), radius: 10, x: 0, y: 4)
            }
            Text(verbatim: "HORTENSIA")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .tracking(3.8)
                .foregroundStyle(isDark ? iceRim.opacity(0.76) : deepRim.opacity(0.70))
        }
    }

    @ViewBuilder
    private func liquidGlassDome(dome: LAAStaffRiseModel.DomeState, size: CGSize) -> some View {
        let d = dome.diameter
        let chromatic = dome.chromaticIntensity

        ZStack {
            // Core Liquid Glass sphere body
            if #available(iOS 26.0, *), !reduceTransparency {
                Circle()
                    .fill(isDark ? darkCanvas.opacity(0.22) : coreHighlight.opacity(0.24))
                    .glassEffect(.regular, in: Circle())
            } else {
                Circle()
                    .fill(
                        // laa-design:allow gradient Owner-specified translucent glass sphere fallback for pre-iOS 26 / Reduce Transparency.
                        RadialGradient(
                            colors: isDark
                                ? [astraBlue.opacity(0.28), darkCanvas.opacity(0.82)]
                                : [coreHighlight.opacity(0.88), iceTint.opacity(0.45)],
                            center: .top,
                            startRadius: 4,
                            endRadius: d * 0.55
                        )
                    )
            }

            // Internal depth sheen (refractive dome volume)
            Circle()
                .fill(
                    // laa-design:allow gradient Owner-specified Liquid Glass refractive dome shading matching ref video.
                    RadialGradient(
                        colors: isDark
                            ? [coreHighlight.opacity(0.22), astraBlue.opacity(0.14), darkCanvas.opacity(0.35)]
                            : [coreHighlight.opacity(0.42), iceTint.opacity(0.18), LAAColor.link.opacity(0.08)],
                        center: UnitPoint(x: 0.5, y: 0.24),
                        startRadius: d * 0.04,
                        endRadius: d * 0.52
                    )
                )

            // Vivid chromatic refraction ring near the dome crown during bottom-to-center sweep
            if chromatic > 0.01 {
                Circle()
                    .strokeBorder(
                        // laa-design:allow gradient Owner-specified chromatic caustic ring on rising glass dome matching ref video.
                        AngularGradient(
                            colors: [
                                deepBlue.opacity(0.92),
                                astraBlue.opacity(0.92),
                                iceTint.opacity(0.95),
                                LAAColor.link.opacity(0.85),
                                deepBlue.opacity(0.92),
                            ],
                            center: .center
                        ),
                        lineWidth: max(2.5, d * 0.042)
                    )
                    .frame(width: d * 0.42, height: d * 0.34)
                    .offset(y: -d * 0.22)
                    .blur(radius: max(1.5, d * 0.016))
                    .opacity(chromatic * (isDark ? 0.78 : 0.90))

                Circle()
                    .fill(coreHighlight.opacity(chromatic * (isDark ? 0.24 : 0.56)))
                    .frame(width: d * 0.28, height: d * 0.22)
                    .offset(y: -d * 0.22)
                    .blur(radius: max(2.5, d * 0.02))
            }

            // Specular upper glass rim highlight
            Circle()
                .strokeBorder(
                    // laa-design:allow gradient Owner-specified Liquid Glass edge specular rim highlight.
                    LinearGradient(
                        colors: [
                            coreHighlight.opacity(isDark ? 0.88 : 0.96),
                            iceRim.opacity(isDark ? 0.54 : 0.68),
                            (isDark ? astraBlue : LAAColor.link).opacity(0.24),
                            coreHighlight.opacity(isDark ? 0.36 : 0.56),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: max(1.25, min(3.0, d * 0.018))
                )

            // Curved optical specular crescent along the upper dome/orb arc
            Circle()
                .trim(from: 0.63, to: 0.87)
                .stroke(
                    coreHighlight.opacity(isDark ? 0.52 : 0.78),
                    style: StrokeStyle(lineWidth: max(1.5, min(4.0, d * 0.022)), lineCap: .round)
                )
                .padding(max(2.5, d * 0.045))
                .blur(radius: max(0.8, d * 0.008))

            // Centered '+' emitter focal glyph matching both light and dark ref phones
            if dome.plusOpacity > 0.01 {
                Image(systemName: "plus")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(isDark ? coreHighlight.opacity(0.92) : deepRim.opacity(0.86))
                    .opacity(dome.plusOpacity)
            }
        }
        .frame(width: d, height: d)
        .scaleEffect(dome.orbPulseScale)
        // laa-design:allow shadow Owner-specified luminous Liquid Glass orb halo.
        .shadow(color: (isDark ? astraBlue : deepRim).opacity(isDark ? 0.32 : 0.16), radius: 18, x: 0, y: 6)
    }

    private func fountainLayer(size: CGSize, foreground: Bool) -> some View {
        let baseUnit = min(size.width, size.height * 0.54)
        let filtered = LAAStaffRiseModel.items
            .filter { foreground ? $0.depth >= 0 : $0.depth < 0 }
            .sorted { $0.depth < $1.depth }
        return ZStack {
            ForEach(filtered) { item in
                let state = LAAStaffRiseModel.particleState(for: item, at: progress)
                if state.visible {
                    let side = baseUnit * item.sizeFactor
                    particleView(item.payload, side: side)
                        .rotationEffect(.degrees(state.rotationDegrees))
                        .scaleEffect(state.scale)
                        .opacity(state.opacity)
                        .position(x: state.xFraction * size.width, y: state.yFraction * size.height)
                }
            }
        }
    }

    @ViewBuilder
    private func particleView(_ payload: LAAStaffRiseModel.Payload, side: CGFloat) -> some View {
        switch payload {
        case .staff(let staff):
            if let image = portraits[staff] {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: side, height: side)
                    // laa-design:allow shadow Owner-specified 3D sticker depth lift on launch fountain mascots.
                    .shadow(color: (isDark ? coreHighlight : deepRim).opacity(isDark ? 0.18 : 0.20), radius: 6, x: 0, y: 3)
            }
        case .glassDrop:
            glassDroplet(diameter: side)
        case .chip(let label):
            stickerChip(label: label, width: side)
        }
    }

    @ViewBuilder
    private func glassDroplet(diameter: CGFloat) -> some View {
        ZStack {
            if #available(iOS 26.0, *), !reduceTransparency {
                Circle()
                    .fill((isDark ? astraBlue : coreHighlight).opacity(0.20))
                    .glassEffect(.regular, in: Circle())
            } else {
                Circle()
                    .fill(
                        // laa-design:allow gradient Owner-specified Liquid Glass droplet fallback shading.
                        RadialGradient(
                            colors: [coreHighlight.opacity(0.75), iceTint.opacity(0.32), LAAColor.link.opacity(0.18)],
                            center: UnitPoint(x: 0.35, y: 0.28),
                            startRadius: 1,
                            endRadius: diameter * 0.55
                        )
                    )
            }
            Circle()
                .strokeBorder(coreHighlight.opacity(isDark ? 0.65 : 0.85), lineWidth: 1)
            Circle()
                .fill(coreHighlight.opacity(0.85))
                .frame(width: diameter * 0.26, height: diameter * 0.26)
                .offset(x: -diameter * 0.18, y: -diameter * 0.18)
                .blur(radius: 1)
        }
        .frame(width: diameter, height: diameter)
    }

    private func stickerChip(label: String, width: CGFloat) -> some View {
        // laa-design:allow pill Owner-specified die-cut floating badge chip matching ref video stickers.
        Text(verbatim: label)
            .font(.system(size: 13, weight: .bold, design: .rounded))
            .foregroundStyle(isDark ? deepRim : deepRim)
            .padding(.horizontal, LAASpace.s12)
            .padding(.vertical, LAASpace.s4)
            .background(
                // laa-design:allow pill Die-cut sticker pill matching ref video badges.
                Capsule()
                    .fill(coreHighlight.opacity(0.95))
                    .overlay(
                        // laa-design:allow pill Crisp hairline border on floating sticker chip.
                        Capsule().strokeBorder(isDark ? iceRim : deepRim.opacity(0.24), lineWidth: 1.5)
                    )
            )
            // laa-design:allow shadow Owner-specified 3D die-cut sticker elevation on launch fountain badges.
            .shadow(color: deepRim.opacity(0.22), radius: 4, x: 0, y: 2)
            .fixedSize()
    }

    private var editorialCaption: some View {
        VStack(spacing: LAASpace.s4) {
            Text(verbatim: "Hortensia")
                .font(.system(size: 19, weight: .semibold, design: .rounded))
                .foregroundStyle(isDark ? coreHighlight : deepRim)
            Text(verbatim: "LaaFloralia · AI Team")
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(isDark ? iceRim.opacity(0.72) : deepRim.opacity(0.66))
        }
        .multilineTextAlignment(.center)
    }
}
#endif
