#if LAA_BUILD
import UIKit

// The looks Studio hands over, each held in one place so new materials and
// values change only these definitions (owner, 2026-11-15): the strong
// selection's glass reads hq/design/tokens.json `appSelection` (generated
// into LAAAppSelectionTokens.swift), and Send's burst its style below.
// LAA_DESIGN.md and FEATURE_MAP's rulings describe the current values.

/// Whose look a strong selection wears: the stone (a strong effort under any
/// other model), or one model's own colour.
enum LAAVeinTone: Equatable, CaseIterable {
    case stone, mythos, astra, neon

    var tokens: LAAAppSelectionTokens.Model {
        switch self {
        case .stone: LAAAppSelectionTokens.stone
        case .mythos: LAAAppSelectionTokens.mythos
        case .astra: LAAAppSelectionTokens.astra
        case .neon: LAAAppSelectionTokens.neon
        }
    }
}

extension LAAModelRank {
    var tone: LAAVeinTone {
        switch self {
        case .mythos: .mythos
        case .astra: .astra
        case .neon: .neon
        case .none: .stone
        }
    }
}

extension LAAAppSelectionTokens.RGB {
    var ui: UIColor { UIColor(red: r, green: g, blue: b, alpha: 1) }
}

/// The look of one capsule, worked out from `appSelection.formula`:
/// I = models[tone].strength × steps[step].intensity, every layer's strength
/// following I and capped at 1. Mythos is the strongest, Astra and Neon
/// next; XHigh < Max < Ultra Code; High and below (and other models) plain.
struct LAASelectionStyle: Equatable {
    struct RGB: Equatable {
        var r: Double, g: Double, b: Double
        var color: UIColor { UIColor(red: r, green: g, blue: b, alpha: 1) }
    }
    struct Pair: Equatable {
        var dark: RGB, light: RGB
        func ui(dark isDark: Bool) -> UIColor { (isDark ? dark : light).color }
    }

    let tone: LAAVeinTone
    let step: LAASelectionStep

    var model: LAAAppSelectionTokens.Model { tone.tokens }
    var intensity: Double { model.strength * step.tokens.intensity }
    var isPlain: Bool { intensity <= 0 }
    private var capped: Double { min(1, max(0, intensity)) }

    /// glass.bodyOpacity × (0.55 + 0.45 × min(I, 1)) (formula.bodyOpacity).
    func bodyOpacity(dark: Bool) -> Double {
        isPlain ? 0 : LAAAppSelectionTokens.bodyOpacity.value(dark: dark) * (0.55 + 0.45 * capped)
    }
    /// pattern.opacity[layer] × I, capped at 1.
    func veinOpacity(_ layer: LAAAppSelectionTokens.Pair, dark: Bool) -> Double {
        min(1, layer.value(dark: dark) * max(0, intensity))
    }
    /// The hairline layer, further scaled by the step's `hair`.
    func hairOpacity(dark: Bool) -> Double {
        min(1, LAAAppSelectionTokens.hairOpacity.value(dark: dark) * max(0, intensity) * step.tokens.hair)
    }
    /// light.peak × I.
    func lightOpacity(dark: Bool) -> Double { min(1, LAAAppSelectionTokens.lightPeak.value(dark: dark) * max(0, intensity)) }
    /// glass.glowOpacity × I.
    func glowOpacity(dark: Bool) -> Double { min(1, LAAAppSelectionTokens.glowOpacity.value(dark: dark) * max(0, intensity)) }
    /// pattern.tilePt × models.tileScale × steps.tileScale (smaller is denser).
    var tileSize: CGSize {
        let scale = model.tileScale * step.tokens.tileScale
        return CGSize(width: LAAAppSelectionTokens.tilePt.width * scale, height: LAAAppSelectionTokens.tilePt.height * scale)
    }
    /// One crossing of the light: light.secondsPerCrossing × models.speed × steps.speed.
    var crossingSeconds: Double { LAAAppSelectionTokens.secondsPerCrossing * model.speed * step.tokens.speed }
}

/// Send / Start bottom-left Thinking-orb-style luminous particle burst
/// (BUS-452; owner 2026-12-05: revert bottom full-width band, restore bottom-left
/// origin with Thinking-orb-like fine luminous particles, and fire with a crisp
/// staggered delay AFTER iPhone software keyboard dismissal).
///
/// Anchored cleanly at the bottom-left of the visible viewport, fanning upward
/// and rightward into the screen with multi-layered luminous blue particle craft:
/// - Boiling luminous blue core halo + incandescent core lobes at bottom-left
///   (kept in place as a color-only opacity pulse under Reduce Motion)
/// - Twin delicate beaded orb-contour quarter-arcs expanding outward
/// - Blazing radial comet / teardrop light streaks curving up-and-right
/// - Dense inner cobalt-azure core particles + outer twinkling stardust pearls
/// Single LAA primary-blue hue (#3487F8, ~214°), gone within `maxDuration` (<= 1.0 s).
struct LAASendEffectStyle {
    /// Bottom-left origin inset from leading edge (clamped to viewport width).
    var originLeadingInset: CGFloat = 34
    /// Bottom-left origin lift above the bottom safe area (or viewport bottom edge).
    var originBottomLift: CGFloat = 24
    /// Base radius of the bottom-left luminous core halo.
    var coreHaloRadius: CGFloat = 78
    /// Base radius of the bright boiling core nucleus.
    var coreNucleusRadius: CGFloat = 24
    /// Maximum radial reach of outer particles / comets before viewport scaling.
    var maxReach: CGFloat = 268

    /// Staggered delay (seconds) AFTER `keyboardDidHide` on iPhone so the burst
    /// blooms cleanly from bottom-left once the keyboard has vanished and settled.
    var postKeyboardDismissDelay: CFTimeInterval = 0.14
    /// Safety fallback delay (seconds) if a software keyboard was open on trigger
    /// and `keyboardDidHide` does not arrive in time.
    var keyboardHideFallbackDelay: CFTimeInterval = 0.42

    /// Counts for radial comet droplets, core/stardust pearls, and organic
    /// outer contour pearls (normal / Low Power Mode).
    var cometCount = 20
    var lowPowerCometCount = 7
    var pearlCount = 34
    var lowPowerPearlCount = 12
    var contourPearlCount = 26
    var lowPowerContourPearlCount = 9
    /// Number of inner boiling core lobes flanking the bottom-left nucleus.
    var coreLobeCount = 2

    /// Opacity of the bottom-left core ignition halo (light / dark).
    var haloOpacity = 0.60
    var haloOpacityDark = 0.74
    /// Peak opacity of the incandescent core nucleus (light / dark).
    var coreOpacity = 0.90
    var coreOpacityDark = 0.98
    /// Opacity range for particles near core vs outer drift (light / dark).
    var particleTint = (near: 0.96, far: 0.62)
    var particleTintDark = (near: 0.98, far: 0.68)

    /// Luminous highlight lift for bright comet heads & pearl cores (same hue).
    var rimLift: CGFloat = 0.72
    /// Deeper cobalt shade factor for crisp Light Mode particle contrast on ivory (same hue).
    var deepShade: CGFloat = 0.60

    /// The single primary blue (#3487F8); nil falls back to the app's accent.
    var color: LAASelectionStyle.Pair? = .init(dark: Self.clipBlue, light: Self.clipBlue)
    /// The reference's primary blue, #3487F8 (hue ~214°).
    static let clipBlue = LAASelectionStyle.RGB(r: 52.0 / 255, g: 135.0 / 255, b: 248.0 / 255)

    /// Bright ice-blue highlight colour: `color` lifted `rimLift` toward white (exact same hue).
    var rimColor: LAASelectionStyle.Pair? {
        guard let color else { return nil }
        func lift(_ c: LAASelectionStyle.RGB) -> LAASelectionStyle.RGB {
            let k = Double(rimLift)
            return .init(r: c.r + (1 - c.r) * k, g: c.g + (1 - c.g) * k, b: c.b + (1 - c.b) * k)
        }
        return .init(dark: lift(color.dark), light: lift(color.light))
    }

    /// Deeper cobalt-blue colour: `color` scaled by `deepShade` (exact same hue, richer on ivory).
    var deepColor: LAASelectionStyle.Pair? {
        guard let color else { return nil }
        func shade(_ c: LAASelectionStyle.RGB) -> LAASelectionStyle.RGB {
            let k = Double(deepShade)
            return .init(r: c.r * k, g: c.g * k, b: c.b * k)
        }
        return .init(dark: shade(color.dark), light: shade(color.light))
    }

    /// Timing (seconds from burst ignition — strictly <= `maxDuration` 1.0 s):
    var ignitionPeak: CFTimeInterval = 0.09
    var cometStart: CFTimeInterval = 0.00
    var cometStagger: CFTimeInterval = 0.11
    var cometTravel: CFTimeInterval = 0.56
    var pearlStart: CFTimeInterval = 0.01
    var pearlStagger: CFTimeInterval = 0.16
    var pearlTravel: CFTimeInterval = 0.66
    var duration: CFTimeInterval = 0.86
    /// Hard duration ceiling (Iris, 2026-12-05): never outlives 1.0 second.
    static let maxDuration: CFTimeInterval = 1.0
    var playedDuration: CFTimeInterval { min(duration, Self.maxDuration) }
    /// LAA's state curve, cubic-bezier(.25,.9,.3,1).
    var curve: [Float] = [0.25, 0.9, 0.3, 1]

    static let current = LAASendEffectStyle()

    func halo(dark: Bool) -> Double { dark ? haloOpacityDark : haloOpacity }
    func core(dark: Bool) -> Double { dark ? coreOpacityDark : coreOpacity }
    func tint(dark: Bool) -> (near: Double, far: Double) { dark ? particleTintDark : particleTint }

    /// Bottom-left ignition anchor in `viewportSize` coordinates, respecting safe area insets.
    func origin(in viewportSize: CGSize, safeAreaInsets: UIEdgeInsets = .zero) -> CGPoint {
        let x = max(safeAreaInsets.left + 22, min(viewportSize.width * 0.12, safeAreaInsets.left + originLeadingInset))
        let bottomMargin = max(safeAreaInsets.bottom, 16) + originBottomLift
        let y = max(safeAreaInsets.top + 80, viewportSize.height - bottomMargin)
        return CGPoint(x: x, y: y)
    }

    /// Effective outward reach scaled cleanly to viewport dimensions.
    func effectiveReach(in viewportSize: CGSize) -> CGFloat {
        let span = min(viewportSize.width, viewportSize.height)
        return min(maxReach, max(165, span * 0.64))
    }

    /// One blazing radial comet / teardrop streak erupting from bottom-left up-and-right.
    struct Comet: Equatable {
        /// Launch angle in radians (UIKit coords: -pi/2 = straight up, 0 = straight right).
        var angle: Double
        var distance: CGFloat
        var length: CGFloat
        var thickness: CGFloat
        /// Subtle upward/counter-clockwise curve deflection in points at mid-flight.
        var curveLift: CGFloat
        var progress: Double
    }

    /// One glittering circular luminous pearl (inner core cluster or outer stardust).
    struct Pearl: Equatable {
        var angle: Double
        var distance: CGFloat
        var diameter: CGFloat
        var curveLift: CGFloat
        var isInnerCore: Bool
        var twinklePhase: Double
        var progress: Double
    }

    /// Deterministic up-and-right fan of Thinking-orb-style radial comet streaks.
    func comets(reach: CGFloat) -> [Comet] {
        var seed: UInt64 = 0x0B1B_C03E
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
        let count = max(1, cometCount)
        let minDeg = -86.0 // nearly straight up
        let maxDeg = -4.0  // nearly straight right
        var result: [Comet] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            let t = count == 1 ? 0.5 : Double(index) / Double(count - 1)
            let jitterDeg = (next() - 0.5) * (82.0 / Double(count)) * 0.72
            let deg = min(maxDeg, max(minDeg, minDeg + t * (maxDeg - minDeg) + jitterDeg))
            let depth = 0.24 + 0.76 * pow(next(), 0.78)
            let distance = max(72, reach * CGFloat(0.40 + 0.60 * depth))
            let length = CGFloat(18 + 26 * (0.35 + 0.65 * next()))
            let thickness = CGFloat(2.0 + 2.2 * next())
            let curveLift = CGFloat((next() - 0.35) * 26.0)
            result.append(Comet(
                angle: deg * .pi / 180.0,
                distance: distance,
                length: length,
                thickness: thickness,
                curveLift: curveLift,
                progress: depth
            ))
        }
        return result.sorted { $0.progress < $1.progress }
    }

    /// One organic clumped outer-contour spark echoing `sphericalParticleContour`.
    struct ContourPearl: Equatable {
        var angle: Double
        var startRadius: CGFloat
        var endRadius: CGFloat
        var diameter: CGFloat
        var clumpWeight: Double
        var twinklePhase: Double
        var delayFraction: Double
    }

    /// Deterministic Thinking-orb-style organic clumped outer particle contour
    /// fanning up-and-right from bottom-left (zero uniform dashed lines).
    func contourPearls(reach: CGFloat) -> [ContourPearl] {
        var seed: UInt64 = 0xC047_00B5
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
        let count = max(1, contourPearlCount)
        let minDeg = -90.0
        let maxDeg = 2.0
        var result: [ContourPearl] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            let t = count == 1 ? 0.5 : Double(index) / Double(count - 1)
            // Organic clumping wave (3 luminous clusters with delicate breathing gaps)
            let wave = 0.5 + 0.5 * sin(t * .pi * 5.2 + 0.4)
            let jitterDeg = (next() - 0.5) * (92.0 / Double(count)) * 1.45
            let deg = min(maxDeg, max(minDeg, minDeg + t * (maxDeg - minDeg) + jitterDeg))
            let radialJitter = 0.86 + 0.24 * next()
            let startR = CGFloat(14.0 + 18.0 * next())
            let endR = reach * CGFloat(0.76 * radialJitter)
            let diameter = CGFloat(5.5 + 6.5 * pow(next(), 1.2) * (0.65 + 0.55 * wave))
            result.append(ContourPearl(
                angle: deg * .pi / 180.0,
                startRadius: startR,
                endRadius: endR,
                diameter: diameter,
                clumpWeight: 0.48 + 0.52 * wave,
                twinklePhase: next(),
                delayFraction: 0.15 + 0.85 * next()
            ))
        }
        return result.sorted { $0.delayFraction < $1.delayFraction }
    }

    /// Deterministic Thinking-orb-style luminous pearls: ~45% dense inner core
    /// particles clustered near bottom-left + ~55% outer sparkling stardust.
    func pearls(reach: CGFloat) -> [Pearl] {
        var seed: UInt64 = 0x57A8_D057
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
        let count = max(1, pearlCount)
        let innerCount = max(1, Int(Double(count) * 0.46))
        var result: [Pearl] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            let isInner = index < innerCount
            let minDeg = isInner ? -94.0 : -88.0
            let maxDeg = isInner ? 6.0 : -2.0
            let deg = minDeg + next() * (maxDeg - minDeg)
            let depth = isInner
                ? (0.06 + 0.36 * pow(next(), 0.90))
                : (0.40 + 0.60 * pow(next(), 0.80))
            let distance = max(20, reach * CGFloat(isInner ? (0.12 + 0.34 * next()) : (0.42 + 0.62 * next())))
            let diameter = CGFloat(isInner ? (6.0 + 7.5 * next()) : (5.0 + 8.0 * pow(next(), 1.25)))
            let curveLift = CGFloat((next() - 0.32) * (isInner ? 12.0 : 32.0))
            result.append(Pearl(
                angle: deg * .pi / 180.0,
                distance: distance,
                diameter: diameter,
                curveLift: curveLift,
                isInnerCore: isInner,
                twinklePhase: next(),
                progress: depth
            ))
        }
        return result.sorted { $0.progress < $1.progress }
    }
}

#endif
