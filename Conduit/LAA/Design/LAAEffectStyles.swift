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

/// Send's bottom-up primary-blue luminous wave (BUS-452; owner Wave-2
/// 2026-12-05 「chatやSessionで開始ボタン押した時のモーション見直しと、それがたまに
/// 出ない時があるので直してほしい。iPhoneではキーボード入力なので、キーボードで
/// エンターおしたあとでも視認がちゃんとできるエフェクト → 下から青のやつが流れる
/// 感じのエフェクト」).
///
/// A single LAA primary-blue (#3487F8) luminous wave sweeps upward from the
/// visible bottom edge (the top edge of the software keyboard when visible on
/// iPhone, or the bottom edge of the viewport when closed):
/// - Bottom-edge luminous ignition band (kept in place under Reduce Motion)
/// - Full-width feathered blue wave wash rising cleanly upward
/// - Twin luminous arched wave-crest filaments (soft wide band + crisp crest)
/// - Rising blue light streamers across the viewport width
/// One trigger per send across every Chat & Session path (button tap and
/// Return/Enter), gone within `maxDuration` (<= 1.0 s), zero second hue.
struct LAASendEffectStyle {
    /// Upward sweep travel in points before viewport capping.
    var sweepHeight: CGFloat = 320
    /// Height of the bottom-edge ignition band (also the Reduce Motion static tint).
    var ignitionHeight: CGFloat = 56
    /// Height of the rising feathered primary-blue wave wash.
    var bandHeight: CGFloat = 172
    /// Subtle upward center arch of the luminous wave crests in points.
    var crestArch: CGFloat = 18
    /// Rising blue light streamers across the viewport width, and in Low Power Mode.
    var streamerCount = 28
    var lowPowerStreamerCount = 10
    /// Streamer base widths and heights (thin luminous vertical streaks & micro-panes).
    var streamerWidths: [CGFloat] = [2.5, 3.0, 4.0, 5.0]
    var streamerHeights: [CGFloat] = [14, 22, 30, 40]
    var streamerCorner: CGFloat = 2
    /// Grid snap for deterministic streamer X placement.
    var grid: CGFloat = 4
    /// Opacity of the bottom ignition band (light / dark).
    var ignitionOpacity = 0.54
    var ignitionOpacityDark = 0.68
    /// Peak opacity of the rising feathered wave wash (light / dark).
    var washOpacity = 0.44
    var washOpacityDark = 0.56
    /// Opacity of the rising streamers at bottom launch vs top fade (light / dark).
    var streamerTint = (near: 0.90, far: 0.42)
    var streamerTintDark = (near: 0.94, far: 0.48)
    /// 1 pt bright blue-white rim light on alternating streamers (same hue, brighter).
    var streamerRim: CGFloat = 1
    var rimLift: CGFloat = 0.60

    /// Layered wave crests riding the upward wave front.
    struct Crest: Equatable {
        var delay: CFTimeInterval
        var travelFraction: CGFloat
        var line: CGFloat
        var band: CGFloat
        var bandOpacity: Float
        var travel: CFTimeInterval
    }
    var crests: [Crest] = [
        Crest(delay: 0.00, travelFraction: 1.00, line: 2.0, band: 12, bandOpacity: 0.34, travel: 0.58),
        Crest(delay: 0.09, travelFraction: 0.78, line: 1.25, band: 7, bandOpacity: 0.24, travel: 0.52),
    ]

    /// The single primary blue (#3487F8); nil falls back to the app's accent.
    var color: LAASelectionStyle.Pair? = .init(dark: Self.clipBlue, light: Self.clipBlue)
    /// The reference's primary blue, #3487F8 (hue ~214°).
    static let clipBlue = LAASelectionStyle.RGB(r: 52.0 / 255, g: 135.0 / 255, b: 248.0 / 255)

    /// Crest & streamer highlight colour: `color` lifted `rimLift` toward white
    /// (same blue hue, brighter).
    var rimColor: LAASelectionStyle.Pair? {
        guard let color else { return nil }
        func lift(_ c: LAASelectionStyle.RGB) -> LAASelectionStyle.RGB {
            let k = Double(rimLift)
            return .init(r: c.r + (1 - c.r) * k, g: c.g + (1 - c.g) * k, b: c.b + (1 - c.b) * k)
        }
        return .init(dark: lift(color.dark), light: lift(color.light))
    }

    /// Timing (seconds from trigger):
    /// - ignition peaks immediately (`ignitionPeak`)
    /// - wave wash rises smoothly over `waveTravel`
    /// - streamers launch with small stagger (`streamerStagger`) over `streamerTravel`
    /// - everything completes cleanly by `playedDuration` <= `maxDuration` (1.0 s).
    var ignitionPeak: CFTimeInterval = 0.08
    var waveTravel: CFTimeInterval = 0.62
    var streamerStart: CFTimeInterval = 0.02
    var streamerTravel: CFTimeInterval = 0.54
    var streamerStagger: CFTimeInterval = 0.14
    var duration: CFTimeInterval = 0.78
    /// Hard duration ceiling (Iris, 2026-12-05): never outlives 1.0 second.
    static let maxDuration: CFTimeInterval = 1.0
    var playedDuration: CFTimeInterval { min(duration, Self.maxDuration) }
    /// LAA's state curve, cubic-bezier(.25,.9,.3,1).
    var curve: [Float] = [0.25, 0.9, 0.3, 1]

    static let current = LAASendEffectStyle()

    func ignition(dark: Bool) -> Double { dark ? ignitionOpacityDark : ignitionOpacity }
    func wash(dark: Bool) -> Double { dark ? washOpacityDark : washOpacity }
    func tint(dark: Bool) -> (near: Double, far: Double) { dark ? streamerTintDark : streamerTint }

    /// Effective upward sweep distance for a given baseline Y inside a window.
    func effectiveSweep(baselineY: CGFloat, topInset: CGFloat = 0) -> CGFloat {
        let available = max(120, baselineY - topInset)
        return min(sweepHeight, max(160, available * 0.58))
    }

    struct Streamer: Equatable {
        var x: CGFloat
        var rise: CGFloat
        var width: CGFloat
        var height: CGFloat
        var progress: Double
    }

    /// Deterministic horizontal distribution of rising blue light streamers
    /// across `width`, snapped to `grid`. Pure function of style and bounds.
    func streamers(width: CGFloat, sweep: CGFloat) -> [Streamer] {
        let usableWidth = max(48, width - 24)
        var seed: UInt64 = 0x5EED_1A55
        func next() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
        var found: [Streamer] = []
        found.reserveCapacity(streamerCount)
        let count = max(1, streamerCount)
        let step = usableWidth / CGFloat(count)
        for index in 0..<count {
            let jitter = (next() - 0.5) * Double(step) * 0.72
            let rawX = 12 + (CGFloat(index) + 0.5) * step + CGFloat(jitter)
            let x = max(8, min(width - 8, (rawX / grid).rounded() * grid))
            let depth = 0.25 + 0.75 * pow(next(), 0.75)
            let rise = max(48, sweep * CGFloat(0.45 + 0.62 * depth))
            let wIndex = min(streamerWidths.count - 1, Int(next() * Double(streamerWidths.count)))
            let hIndex = min(streamerHeights.count - 1, Int(depth * Double(streamerHeights.count)))
            found.append(Streamer(
                x: x,
                rise: rise,
                width: streamerWidths[wIndex],
                height: streamerHeights[hIndex],
                progress: depth
            ))
        }
        return found.sorted { $0.progress < $1.progress }
    }
}

#endif
