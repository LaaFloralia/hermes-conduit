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
        case .mythos, .carbon: .mythos // strongest violet material, not a provider alias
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

/// Send / Start bottom-right gradual crystalline permeation effect
/// (BUS-452; owner 2026-12-05: anchored strictly at the bottom-right Send button
/// side, keeping the crisp post-keyboard-dismiss staggered timing while replacing
/// the explosive burst with a gradual, organic seeping/permeating luminous blue
/// wave modeled on Higgsfield 25–26s).
///
/// Anchored cleanly at the bottom-right of the visible viewport (Send button
/// corner), permeating gradually leftward and upward across the composer and
/// lower-right canvas:
/// - Soft bottom-right luminous aura + circular glass rim breath at the Send
///   button (under Reduce Motion, only the stationary bottom-right halo fades
///   in place with zero motion or scale)
/// - Twin staggered translucent blue permeation veils whose interiors soften back
///   toward clean surface behind the advancing wavefront
/// - Curved lattice of multi-scale translucent blue crystalline squares (soft
///   frosted blocks, delicate hairline crystal frames, and diffused mist tiles)
///   that illuminate progressively by radial distance (`徐々に浸透`) rather than
///   all at once
/// - Fine leading-edge luminous seepage motes feathering the outer boundary
/// Single LAA primary-blue hue (#3487F8, ~214°), gone within `maxDuration` (<= 1.0 s).
struct LAASendEffectStyle {
    /// Bottom-right origin inset from trailing edge (Send button center).
    var originTrailingInset: CGFloat = 36
    /// Bottom-right origin lift above the bottom safe area (or viewport bottom edge).
    var originBottomLift: CGFloat = 24
    /// Base radius of the bottom-right luminous origin halo.
    var coreHaloRadius: CGFloat = 68
    /// Base radius of the circular luminous glass ring blooming around the Send button.
    var originRingRadius: CGFloat = 24
    /// Base radius of the expanding translucent permeation mist veil.
    var mistVeilRadius: CGFloat = 230
    /// Maximum radial permeation reach before viewport scaling.
    var maxReach: CGFloat = 290

    /// Staggered delay (seconds) AFTER `keyboardDidHide` on iPhone so the wave
    /// permeates cleanly from bottom-right once the keyboard has vanished and settled.
    var postKeyboardDismissDelay: CFTimeInterval = 0.14
    /// Safety fallback delay (seconds) if a software keyboard was open on trigger
    /// and `keyboardDidHide` does not arrive in time.
    var keyboardHideFallbackDelay: CFTimeInterval = 0.42

    /// Counts for layered permeation mist veils, crystalline mosaic tiles, and
    /// fine leading-edge seepage motes (normal / Low Power Mode).
    var mistVeilCount = 2
    var tileCount = 68
    var lowPowerTileCount = 22
    var moteCount = 22
    var lowPowerMoteCount = 8

    /// Opacity of the bottom-right origin halo (light / dark).
    var haloOpacity = 0.62
    var haloOpacityDark = 0.74
    /// Peak opacity of the circular Send-button luminous rim breath (light / dark).
    var ringOpacity = 0.82
    var ringOpacityDark = 0.90
    /// Peak opacity of the atmospheric permeation mist veil (light / dark).
    var mistOpacity = 0.42
    var mistOpacityDark = 0.48
    /// Opacity range for crystalline tiles near origin vs outer permeation edge (light / dark).
    var tileTint = (near: 0.88, far: 0.64)
    var tileTintDark = (near: 0.92, far: 0.68)

    /// Luminous highlight lift for bright glass rims & crystal highlights (same hue).
    var rimLift: CGFloat = 0.66
    /// Rich azure shade factor preserving saturated crystal clarity on ivory (same hue).
    var deepShade: CGFloat = 0.80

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

    /// Timing (seconds from permeation ignition — strictly <= `maxDuration` 1.0 s):
    /// Gradual ease-in around the Send button, then radial ring-by-ring seepage
    /// across `seepStart ... seepStart + seepSpread`.
    var ignitionPeak: CFTimeInterval = 0.16
    var seepStart: CFTimeInterval = 0.05
    var seepSpread: CFTimeInterval = 0.46
    var tileDuration: CFTimeInterval = 0.43
    var moteStart: CFTimeInterval = 0.08
    var moteSpread: CFTimeInterval = 0.46
    var moteDuration: CFTimeInterval = 0.40
    var duration: CFTimeInterval = 0.96
    /// Hard duration ceiling (Iris, 2026-12-05): never outlives 1.0 second.
    static let maxDuration: CFTimeInterval = 1.0
    var playedDuration: CFTimeInterval { min(duration, Self.maxDuration) }
    /// Smooth unhurried permeation curve (gentle acceleration, silky seepage, soft tail).
    var curve: [Float] = [0.22, 0.56, 0.30, 1.0]

    static let current = LAASendEffectStyle()

    func halo(dark: Bool) -> Double { dark ? haloOpacityDark : haloOpacity }
    func ring(dark: Bool) -> Double { dark ? ringOpacityDark : ringOpacity }
    func mist(dark: Bool) -> Double { dark ? mistOpacityDark : mistOpacity }
    func tint(dark: Bool) -> (near: Double, far: Double) { dark ? tileTintDark : tileTint }

    /// Bottom-right Send-button ignition anchor in `viewportSize` coordinates,
    /// respecting safe area insets on both iPhone and Mac Catalyst windows.
    func origin(in viewportSize: CGSize, safeAreaInsets: UIEdgeInsets = .zero) -> CGPoint {
        let trailingOffset = max(24, safeAreaInsets.right + originTrailingInset)
        let x = max(
            viewportSize.width * 0.80,
            min(viewportSize.width - safeAreaInsets.right - 22, viewportSize.width - trailingOffset)
        )
        let bottomMargin = max(safeAreaInsets.bottom, 16) + originBottomLift
        let y = max(safeAreaInsets.top + 80, viewportSize.height - bottomMargin)
        return CGPoint(x: x, y: y)
    }

    /// Resolves the ignition anchor: uses an explicit window-space Send button
    /// center (for Mac Catalyst centered columns or split panes) when valid and
    /// inside the viewport, otherwise falls back to the settled bottom-right
    /// `origin(in:safeAreaInsets:)` anchor.
    func resolvedOrigin(
        explicit: CGPoint?,
        in viewportSize: CGSize,
        safeAreaInsets: UIEdgeInsets = .zero
    ) -> CGPoint {
        guard let explicit,
              explicit.x.isFinite, explicit.y.isFinite,
              explicit.x > 0, explicit.y > 0,
              explicit.x < viewportSize.width, explicit.y < viewportSize.height else {
            return origin(in: viewportSize, safeAreaInsets: safeAreaInsets)
        }
        let minX = min(viewportSize.width * 0.5, max(48, safeAreaInsets.left + 48))
        let maxX = max(minX, viewportSize.width - safeAreaInsets.right - 20)
        let minY = min(viewportSize.height * 0.5, safeAreaInsets.top + 60)
        let maxY = max(minY, viewportSize.height - max(safeAreaInsets.bottom, 12) - 12)
        return CGPoint(
            x: min(maxX, max(minX, explicit.x)),
            y: min(maxY, max(minY, explicit.y))
        )
    }

    /// Effective outward permeation reach scaled cleanly to viewport dimensions.
    func effectiveReach(in viewportSize: CGSize) -> CGFloat {
        let span = min(viewportSize.width, viewportSize.height)
        return min(maxReach, max(190, span * 0.68))
    }

    /// Ignition delay for a given normalized radial progress `0...1`: strictly
    /// monotonically increasing so nearby cells illuminate before outer ones.
    func tileDelay(for progress: Double) -> CFTimeInterval {
        let clamped = min(1, max(0, progress))
        return seepStart + pow(clamped, 1.12) * seepSpread
    }

    /// Ignition delay for a leading-edge seepage mote at normalized radial progress `0...1`.
    func moteDelay(for progress: Double) -> CFTimeInterval {
        let clamped = min(1, max(0, progress))
        return moteStart + pow(clamped, 1.10) * moteSpread
    }

    /// One translucent crystalline tile in the Higgsfield-inspired bottom-right
    /// permeating mosaic wavefront.
    struct Tile: Equatable {
        enum Kind: Equatable {
            case soft
            case framed
            case mist
        }

        /// Seepage angle in UIKit radians (`-pi` = straight left, `-pi/2` = straight up).
        var angle: Double
        /// Relative position from bottom-right origin where the tile begins permeating.
        var startOffset: CGPoint
        /// Subtle outward seepage travel while illuminated (always <= 0 in X and Y).
        var driftOffset: CGPoint
        /// Square side length in points.
        var size: CGFloat
        /// Normalized radial distance (`0...1`) governing progressive arrival delay.
        var progress: Double
        /// Organic cluster brightness weight (`0.45...1.0`).
        var weight: Double
        var kind: Kind
    }

    /// One delicate luminous micro-mote feathering the curved permeation front.
    struct Mote: Equatable {
        var angle: Double
        var startOffset: CGPoint
        var driftOffset: CGPoint
        var size: CGFloat
        var progress: Double
        var shimmerPhase: Double
    }

    /// Deterministic curved mosaic of translucent blue squares permeating
    /// leftward and upward from bottom-right (quantized softly to an 8 pt lattice
    /// so neighboring crystal squares interlock naturally like Higgsfield 25–26s).
    func tiles(reach: CGFloat) -> [Tile] {
        var seed: UInt64 = 0x5EE9_2526
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
        let count = max(1, tileCount)
        let minDeg = -176.0 // leftward along composer bar
        let maxDeg = -94.0  // upward along right edge of transcript
        let gridStep: CGFloat = 10.0
        var result: [Tile] = []
        result.reserveCapacity(count)

        // Cohesive interlocking wave rings (6 progressive radial shells) so adjacent
        // translucent blue crystal squares form a unified Higgsfield-like curved ribbon
        // as the wavefront permeates outward rather than floating apart.
        let shellCount = 6
        for index in 0..<count {
            let shellIndex = index * shellCount / count
            let shellFrac = Double(shellIndex) / Double(max(1, shellCount - 1))
            let progress = min(1.0, max(0.08, 0.11 + shellFrac * 0.84 + (next() - 0.5) * 0.08))

            // Even angular sweep inside each shell with organic clustering jitter,
            // biased slightly toward the horizontal composer bar like Higgsfield 25–26s.
            let inShellCount = max(1, count / shellCount)
            let localIdx = index % inShellCount
            let uAngle = (Double(localIdx) + 0.15 + 0.70 * next()) / Double(inShellCount)
            let biasedU = pow(min(1.0, max(0.0, uAngle)), 1.12)
            let deg = minDeg + biasedU * (maxDeg - minDeg)
            let angle = deg * .pi / 180.0

            // Elliptical permeation envelope: wider along the composer bar, curving smoothly upward.
            let radialX = reach * 1.04 * CGFloat(progress)
            let radialY = reach * 0.74 * CGFloat(progress)
            let rawX = CGFloat(cos(angle)) * radialX
            let rawY = CGFloat(sin(angle)) * radialY
            let snappedX = min(-4, (rawX / gridStep).rounded() * gridStep)
            let snappedY = min(-2, (rawY / gridStep).rounded() * gridStep)

            let driftDist = CGFloat(8.0 + 12.0 * (0.35 + 0.65 * progress) * (0.7 + 0.6 * next()))
            let driftX = min(0, CGFloat(cos(angle)) * driftDist)
            let driftY = min(0, CGFloat(sin(angle)) * driftDist)

            // Cohesive multi-scale crystal squares: larger interlocking luminous blocks
            // through the wave ribbon paired with crisp fine crystal frames.
            let midBelly = sin(progress * .pi)
            let sizeRoll = next()
            let baseSize: CGFloat
            if sizeRoll < 0.24 {
                baseSize = CGFloat(11.0 + 6.0 * next())
            } else if sizeRoll < 0.70 {
                baseSize = CGFloat(17.0 + 10.0 * (0.45 + 0.55 * midBelly) * (0.7 + 0.3 * next()))
            } else {
                baseSize = CGFloat(25.0 + 11.0 * (0.45 + 0.55 * midBelly) * (0.7 + 0.3 * next()))
            }

            let kindRoll = next()
            let kind: Tile.Kind
            if kindRoll < 0.52 {
                kind = .soft
            } else if kindRoll < 0.84 {
                kind = .framed
            } else {
                kind = .mist
            }

            // Organic angular clustering wave so the wavefront breathes naturally.
            let cluster = 0.5 + 0.5 * sin((deg - minDeg) * 0.13 + progress * 3.8)
            let weight = 0.58 + 0.42 * (0.55 * cluster + 0.45 * next())

            result.append(Tile(
                angle: angle,
                startOffset: CGPoint(x: snappedX, y: snappedY),
                driftOffset: CGPoint(x: driftX, y: driftY),
                size: baseSize,
                progress: progress,
                weight: weight,
                kind: kind
            ))
        }
        return result.sorted { $0.progress < $1.progress }
    }

    /// Deterministic fine luminous motes feathering the advancing permeation edge.
    func motes(reach: CGFloat) -> [Mote] {
        var seed: UInt64 = 0xB10E_F207
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
        let count = max(1, moteCount)
        let minDeg = -176.0
        let maxDeg = -94.0
        var result: [Mote] = []
        result.reserveCapacity(count)

        for index in 0..<count {
            let bandT = count == 1 ? 0.5 : Double(index) / Double(count - 1)
            let progress = min(1.0, max(0.14, 0.16 + bandT * 0.84 + (next() - 0.5) * 0.06))
            let deg = minDeg + next() * (maxDeg - minDeg)
            let angle = deg * .pi / 180.0
            let radialX = reach * 1.10 * CGFloat(progress)
            let radialY = reach * 0.82 * CGFloat(progress)
            let startX = min(-6, CGFloat(cos(angle)) * radialX)
            let startY = min(-4, CGFloat(sin(angle)) * radialY)
            let driftDist = CGFloat(8.0 + 10.0 * next())
            let driftX = min(0, CGFloat(cos(angle)) * driftDist)
            let driftY = min(0, CGFloat(sin(angle)) * driftDist)
            let size = CGFloat(4.5 + 4.0 * next())

            result.append(Mote(
                angle: angle,
                startOffset: CGPoint(x: startX, y: startY),
                driftOffset: CGPoint(x: driftX, y: driftY),
                size: size,
                progress: progress,
                shimmerPhase: next()
            ))
        }
        return result.sorted { $0.progress < $1.progress }
    }
}

#endif
