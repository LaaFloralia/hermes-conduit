import SwiftUI

/// The role a layer of a Floralia glyph is painted in. Never a colour: themes decide that.
public enum LAAFloraPaint: Sendable { case ink, leaf, petal, dew, pollen }

public extension LAARGB {
    init(red: Double, green: Double, blue: Double) {
        func byte(_ c: Double) -> UInt32 { UInt32((min(1, max(0, c)) * 255).rounded()) }
        self.init(byte(red) << 16 | byte(green) << 8 | byte(blue))
    }

    /// An opaque step from this colour towards another (0 = this, 1 = the other).
    func mixed(with other: LAARGB, _ t: Double) -> LAARGB {
        LAARGB(red: red + (other.red - red) * t, green: green + (other.green - green) * t, blue: blue + (other.blue - blue) * t)
    }
}

public struct LAAFloraPigment: Sendable, Hashable {
    public let dew: LAARGB
    public let pollen: LAARGB
    public init(dew: LAARGB, pollen: LAARGB) { self.dew = dew; self.pollen = pollen }
}

public struct LAAFloraMotion: Sendable, Hashable {
    public enum Kind: Sendable { case trim, pop, swing, shift }
    public let kind: Kind
    public let start, end, x, y, from: Double
    public init(_ kind: Kind, _ start: Double, _ end: Double, x: Double, y: Double, from: Double) {
        self.kind = kind; self.start = start; self.end = end; self.x = x; self.y = y; self.from = from
    }

    /// This layer's own 0...1 inside the glyph's overall progress.
    func local(_ progress: Double) -> Double { min(1, max(0, (progress - start) / max(1e-6, end - start))) }

    /// Rises quickly, goes a little past its place and comes back. Exactly 0 and 1 at the ends.
    static func settle(_ x: Double) -> Double {
        guard x > 0 else { return 0 }
        guard x < 1 else { return 1 }
        let c = 1.35, u = x - 1
        return 1 + (c + 1) * u * u * u + c * u * u
    }

    func trimEnd(_ progress: Double) -> Double { from + (1 - from) * (1 - pow(1 - local(progress), 3)) }

    func transform(_ progress: Double) -> CGAffineTransform {
        let e = Self.settle(local(progress))
        switch kind {
        case .trim: return .identity
        case .pop:
            let s = max(0.0001, from + (1 - from) * e)
            return CGAffineTransform(translationX: x, y: y).scaledBy(x: s, y: s).translatedBy(x: -x, y: -y)
        case .swing:
            return CGAffineTransform(translationX: x, y: y).rotated(by: from * (1 - e) * .pi / 180).translatedBy(x: -x, y: -y)
        case .shift: return CGAffineTransform(translationX: x * (1 - e), y: y * (1 - e))
        }
    }
}

public struct LAAFloraLayer: Sendable, Hashable {
    public let data: String
    public let paint: LAAFloraPaint
    public let stroke: Double?
    public let motion: LAAFloraMotion?
    public init(_ data: String, _ paint: LAAFloraPaint, stroke: Double?, motion: LAAFloraMotion?) {
        self.data = data; self.paint = paint; self.stroke = stroke; self.motion = motion
    }
}

public struct LAAFloraGlyph: Sendable, Hashable {
    public let duration: Double
    public let layers: [LAAFloraLayer]
    public init(duration: Double, layers: [LAAFloraLayer]) { self.duration = duration; self.layers = layers }
}

public extension EnvironmentValues {
    /// Forces the Reduce Motion appearance of kit components (previews, snapshots, in-app settings).
    @Entry var laaForceReduceMotion = false
    /// True on a filled (accent) ground, where the pigments would not read: glyphs go back to one colour.
    var laaIconMono: Bool {
        get { self[LAAIconMonoKey.self] }
        set { self[LAAIconMonoKey.self] = newValue }
    }
}

private struct LAAIconMonoKey: EnvironmentKey { static let defaultValue = false }

/// One Floralia glyph at one moment. `ink` takes the caller's `foregroundStyle`; the other paints come from the
/// theme (leaf = accent, petal = second) and the two fixed pigments. At rest they are mixed towards the muted
/// text colour, opaquely, because petals overlap.
public struct LAAFloraArtwork: View, Animatable {
    public let glyph: LAAFloraGlyph
    public let size: Double
    public let selected: Bool
    public var progress: Double
    @Environment(\.laaPalette) private var palette
    @Environment(\.colorScheme) private var colorScheme

    public init(_ glyph: LAAFloraGlyph, size: Double, selected: Bool = false, progress: Double = 1) {
        self.glyph = glyph; self.size = size; self.selected = selected; self.progress = progress
    }

    nonisolated public var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    public var body: some View {
        let shades = shades
        // Room for the overshoot, so a petal is never cut at the frame.
        let bleed = size / 6
        Canvas(rendersAsynchronously: false) { context, _ in
            let scale = size / LAAFloraData.grid
            context.translateBy(x: bleed, y: bleed)
            context.scaleBy(x: scale, y: scale)
            for layer in glyph.layers {
                var path = LAASVGPath.parse(layer.data)
                if let motion = layer.motion, progress < 1 {
                    if motion.kind == .trim {
                        let end = motion.trimEnd(progress)
                        guard end > 0.004 else { continue }
                        path = path.trimmedPath(from: 0, to: end)
                    } else {
                        path = path.applying(motion.transform(progress))
                    }
                }
                let shade = shades[layer.paint] ?? .foreground
                if let width = layer.stroke {
                    context.stroke(path, with: shade, style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                } else {
                    context.fill(path, with: shade)
                }
            }
        }
        .frame(width: size + bleed * 2, height: size + bleed * 2)
        .padding(-bleed)
        .accessibilityHidden(true)
    }

    private var shades: [LAAFloraPaint: GraphicsContext.Shading] {
        let dark = colorScheme == .dark
        let pigment = dark ? LAAFloraData.dark : LAAFloraData.light
        let quiet = selected ? 0 : LAAFloraData.quietMix
        func shade(_ colour: LAARGB) -> GraphicsContext.Shading {
            .color(Color(laa: colour.mixed(with: palette.raw.textMuted, quiet)))
        }
        return [.leaf: shade(palette.raw.accent), .petal: shade(palette.raw.second),
                .dew: shade(pigment.dew), .pollen: shade(pigment.pollen)]
    }
}

/// A Floralia glyph that plays its one movement when it becomes selected, or when `trigger` changes.
/// Still when nothing happened to it, and always still under Reduce Motion.
public struct LAAFloraIcon: View {
    public let name: String
    public let size: Double
    public let selected: Bool
    public let trigger: Int
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @State private var plays = 0

    public init(_ name: String, size: Double = LAAIconSize.default, selected: Bool = false, trigger: Int = 0) {
        self.name = name; self.size = size; self.selected = selected; self.trigger = trigger
    }

    public static func has(_ name: String) -> Bool { LAAFloraData.glyphs[name] != nil }

    public var body: some View {
        if let glyph = LAAFloraData.glyphs[name] {
            LAAFloraArtwork(glyph, size: size, selected: selected)
                .keyframeAnimator(initialValue: 1.0, trigger: plays) { _, progress in
                    LAAFloraArtwork(glyph, size: size, selected: selected, progress: progress)
                } keyframes: { _ in
                    MoveKeyframe(0)
                    LinearKeyframe(1, duration: glyph.duration)
                }
                .onChange(of: selected) { _, now in if now { play() } }
                .onChange(of: trigger) { _, _ in play() }
        }
    }

    private func play() { if !systemReduceMotion, !forceReduceMotion { plays += 1 } }
}

/// `Image(systemName:)` for the app's own meanings: takes the same room as the symbol would (so `.font` still
/// sizes it) and draws the Floralia glyph in its place. Symbols with no glyph are drawn by the system.
public struct LAASymbol: View {
    public let systemName: String
    public let selected: Bool
    @Environment(\.laaIconMono) private var mono

    public init(_ systemName: String, selected: Bool = false) { self.systemName = systemName; self.selected = selected }

    public var body: some View {
        if !mono, let name = LAAFloraData.symbols[systemName], let glyph = LAAFloraData.glyphs[name] {
            // One reference symbol, so every glyph in a list is the same size whatever symbol it replaces.
            Image(systemName: "square").hidden().overlay {
                GeometryReader { box in
                    let side = max(box.size.width, box.size.height) * 1.14
                    LAAFloraArtwork(glyph, size: side, selected: selected)
                        .position(x: box.size.width / 2, y: box.size.height / 2)
                }
            }
            .accessibilityHidden(true)
        } else {
            Image(systemName: systemName)
        }
    }
}
