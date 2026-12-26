import SwiftUI

// LAA motion glyphs: the Swift twin of the Web motion icons (`web/components/motion-icons.js`,
// `MOTION_ICONS`). One glyph = still `ink`, an optional soft `wash` and a filled `dot`, and ONE working
// `part` in `second` that does what it would really do, once, when its control is selected; then
// everything is still. 24 × 24 grid, 1.5 stroke, round caps. Path data is identical to the Web twin
// (tests read motion-icons.js and compare every string).

/// What the working part does once, on selection. Names and meanings match the Web twin's `move`.
public enum LAAMotionGlyphMove: String, CaseIterable, Sendable {
    /// The part draws itself along its path.
    case draw
    /// Swings about its pivot (a needle).
    case swing
    /// Hops one cell to the right (a day).
    case hop
    /// Rises from below and settles.
    case rise
    /// Slides in from the left.
    case slide
    /// Blinks: the part squeezes vertically and opens.
    case blink
    /// One full turn about its centre.
    case turn
    /// Looks left, then right, then back to centre.
    case look
    /// Scales up from small, overshoots a little, then rests.
    case settle
}

/// The four paint roles of a glyph. `ink` is still; `part`, `wash` and `dot` take the working colour and
/// the move.
public enum LAAMotionGlyphRole: String, CaseIterable, Sendable {
    case ink, part, wash, dot
}

/// The nine LAA tab glyphs that move. Raw values are the Web twin's `MOTION_ICONS` keys.
public enum LAAMotionGlyph: String, CaseIterable, Sendable {
    case chart, today, chains, bots, records, playbook, automated, finance, thesis

    // MARK: Paths (24-unit box, identical to web/components/motion-icons.js)

    /// The still outline.
    public var ink: String {
        switch self {
        case .chart: "M4 4v13.5A2.5 2.5 0 0 0 6.5 20H20"
        case .today: "M6.5 5.500h11A2.5 2.5 0 0 1 20 8v9.500a2.5 2.5 0 0 1-2.5 2.500h-11A2.5 2.5 0 0 1 4 17.500V8a2.5 2.5 0 0 1 2.5-2.500zM8.5 3.500V7M15.5 3.500V7M4 10h16"
        case .chains: "M10.2 13.800a3.6 3.6 0 0 1 0-5.100l2.9-2.900a3.6 3.6 0 0 1 5.1 5.100l-1.5 1.5"
        case .bots: "M7 8.500h10a2.5 2.5 0 0 1 2.5 2.500v5.500A2.5 2.5 0 0 1 17 19H7a2.5 2.5 0 0 1-2.5-2.500V11A2.5 2.5 0 0 1 7 8.500zM12 8.500V5.200M2.5 12.500v3M21.5 12.500v3M10 16.200h4"
        case .records: "M6.5 5.500h11A2.5 2.5 0 0 1 20 8v9.500a2.5 2.5 0 0 1-2.5 2.500h-11A2.5 2.5 0 0 1 4 17.500V8a2.5 2.5 0 0 1 2.5-2.500zM8.5 3.500V7M15.5 3.500V7M4 10h16"
        case .playbook: "M12 6.500C10 5 7.2 4.5 4 4.800v13c3.2-.3 6 .2 8 1.7 2-1.5 4.8-2 8-1.700v-13c-3.2-.3-6 .2-8 1.700z"
        case .automated: "M9.5 4h5M10.5 4v5.500L5.3 17.800A1.8 1.8 0 0 0 6.8 20.500h10.400a1.8 1.8 0 0 0 1.5-2.700L13.5 9.500V4"
        case .finance: "M5.5 7.500h13A1.5 1.5 0 0 1 20 9v9a1.5 1.5 0 0 1-1.5 1.500h-13A1.5 1.5 0 0 1 4 18V9a1.5 1.5 0 0 1 1.5-1.500zM9 7.500V6a1.5 1.5 0 0 1 1.5-1.500h3A1.5 1.5 0 0 1 15 6v1.5"
        case .thesis: "M2.8 12S6.2 5.8 12 5.8 21.2 12 21.2 12 17.8 18.2 12 18.2 2.8 12 2.8 12z"
        }
    }

    /// The working part: stroked in `second` when selected, and the only role the move acts on by default.
    public var part: String {
        switch self {
        case .chart: "M7.5 15.5l3.6-4.2 3 2.4L19.5 7M15.8 7h3.7v3.7"
        case .today: "M13 13h3.800v3.800H13z"
        case .chains: "M13.8 10.200a3.6 3.6 0 0 1 0 5.100l-2.9 2.900a3.6 3.6 0 0 1-5.1-5.100l1.5-1.5"
        case .bots: "M9 11.700v1.600M15 11.700v1.6"
        case .records: "M7.5 16.800v-1.300M10.5 16.800v-3.300M13.5 16.800v-2M16.5 16.800v-3.8"
        case .playbook: "M12 6.500v13"
        case .automated: "M8 15.500h8"
        case .finance: "M4 12.500c5 2 11 2 16 0M12 13v2"
        case .thesis: "M12 8.9a3.1 3.1 0 1 0 0 6.2 3.1 3.1 0 0 0 0-6.2z"
        }
    }

    /// The filled area shown behind the part while the glyph is active (16 % of `second`).
    public var wash: String? {
        switch self {
        case .today: "M13 13h3.800v3.800H13z"
        case .automated: "M8 15.500h8l2 3.200c.2.6-.2 1.3-.8 1.300H6.800c-.6 0-1-.7-.8-1.300z"
        case .thesis: "M12 8.9a3.1 3.1 0 1 0 0 6.2 3.1 3.1 0 0 0 0-6.2z"
        case .chart, .chains, .bots, .records, .playbook, .finance: nil
        }
    }

    /// A part drawn filled in `second` (a lamp, a pupil).
    public var dot: String? {
        switch self {
        case .bots: "M12 3a1.3 1.3 0 1 0 0 2.600A1.3 1.3 0 0 0 12 3z"
        case .automated: "M12.8 17.300a.9.9 0 1 0 0 1.8.9.9 0 0 0 0-1.800z"
        case .thesis: "M12 11a1 1 0 1 0 0 2 1 1 0 0 0 0-2z"
        case .chart, .today, .chains, .records, .playbook, .finance: nil
        }
    }

    // MARK: Motion

    /// What the working part does once, on selection.
    public var move: LAAMotionGlyphMove {
        switch self {
        case .chart, .playbook, .finance: .draw
        case .today: .hop
        case .chains, .records, .automated: .settle
        case .bots: .blink
        case .thesis: .look
        }
    }

    /// Transform origin on the 24-unit grid (the Web twin's `at`; centre when it names none).
    public var origin: CGPoint {
        switch self {
        case .chains: CGPoint(x: 9, y: 15)
        case .bots: CGPoint(x: 12, y: 12.5)
        case .records: CGPoint(x: 12, y: 17)
        case .automated: CGPoint(x: 12, y: 19)
        case .chart, .today, .playbook, .finance, .thesis: CGPoint(x: 12, y: 12)
        }
    }

    /// Seconds the move takes: the Web twin's `.46s` base, with its `swing` (.56), `turn` (.6) and `look` (.7).
    public var duration: Double {
        switch move {
        case .look: 0.7
        case .turn: 0.6
        case .swing: 0.56
        case .draw, .hop, .rise, .slide, .blink, .settle: 0.46
        }
    }

    /// The shared easing (the Web twin's `cubic-bezier(.35,.1,.25,1)`).
    public static let curve = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.35, y: 0.1),
                                               endControlPoint: UnitPoint(x: 0.25, y: 1))

    /// Strip sampling rate, matching the Web twin's per-frame keyframes.
    public static let frameRate: Double = 60

    /// The path data of one role, or nil when the glyph has no such layer.
    public func pathData(for role: LAAMotionGlyphRole) -> String? {
        switch role {
        case .ink: ink
        case .part: part
        case .wash: wash
        case .dot: dot
        }
    }

    /// Whether the move displaces this role (the Web twin's per-move selectors). The ink never moves.
    public func moves(_ role: LAAMotionGlyphRole) -> Bool {
        switch role {
        case .ink: false
        case .part: true
        case .dot: move == .swing || move == .rise || move == .blink || move == .look
        case .wash: move == .hop || move == .rise || move == .slide || move == .look || move == .settle
        }
    }

    /// Where the moving roles are at eased `progress` (0 = start of the move, 1 = at rest).
    /// Reduce Motion never displaces anything: colour changes, the glyph does not move.
    public func pose(progress: Double, reduceMotion: Bool = false) -> LAAMotionGlyphPose {
        if reduceMotion { return .rest }
        let p = progress.isFinite ? min(1, max(0, progress)) : 1
        guard p < 1 else { return .rest }
        var pose = LAAMotionGlyphPose.rest
        switch move {
        case .draw:
            pose.trim = p
        case .swing:
            pose.rotation = Self.key(p, [(0, -22), (0.55, 16), (1, 0)])
        case .hop:
            pose.offsetX = Self.key(p, [(0, -6), (0.5, -3), (1, 0)])
            pose.offsetY = Self.key(p, [(0, 0), (0.5, -1.6), (1, 0)])
        case .rise:
            pose.offsetY = Self.key(p, [(0, 3.5), (0.65, -1), (1, 0)])
        case .slide:
            pose.offsetX = Self.key(p, [(0, -3.5), (0.65, 0.8), (1, 0)])
        case .blink:
            pose.scaleY = Self.key(p, [(0, 1), (0.6, 1), (0.78, 0.12), (1, 1)])
        case .turn:
            pose.rotation = -360 * (1 - p)
        case .look:
            pose.offsetX = Self.key(p, [(0, 0), (0.3, -2.6), (0.7, 2.6), (1, 0)])
        case .settle:
            let s = Self.key(p, [(0, 0.55), (0.65, 1.1), (1, 1)])
            pose.scaleX = s
            pose.scaleY = s
        }
        return pose
    }

    /// Piecewise-linear keyframes on the 24-unit grid (the Web twin's `@keyframes`).
    static func key(_ p: Double, _ keys: [(Double, Double)]) -> Double {
        guard let first = keys.first else { return 0 }
        if p <= first.0 { return first.1 }
        for i in 1..<keys.count {
            let (t0, v0) = keys[i - 1], (t1, v1) = keys[i]
            if p <= t1 {
                let u = t1 == t0 ? 1 : (p - t0) / (t1 - t0)
                return v0 + (v1 - v0) * u
            }
        }
        return keys[keys.count - 1].1
    }
}

/// Where the moving roles sit on the 24-unit grid: translation, scale, rotation and (for `draw`) the
/// fraction of the part's stroke that is drawn. Values are grid units / degrees / 0…1.
public struct LAAMotionGlyphPose: Equatable, Sendable {
    public var offsetX: Double
    public var offsetY: Double
    public var scaleX: Double
    public var scaleY: Double
    public var rotation: Double
    public var trim: Double

    /// Nothing displaced: no offset, no rotation, full scale, full stroke.
    public static let rest = LAAMotionGlyphPose(offsetX: 0, offsetY: 0, scaleX: 1, scaleY: 1, rotation: 0, trim: 1)

    public init(offsetX: Double, offsetY: Double, scaleX: Double, scaleY: Double, rotation: Double, trim: Double) {
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.scaleX = scaleX
        self.scaleY = scaleY
        self.rotation = rotation
        self.trim = trim
    }

    /// True when any role would be drawn away from its resting geometry.
    public var isDisplaced: Bool {
        offsetX != 0 || offsetY != 0 || scaleX != 1 || scaleY != 1 || rotation != 0 || trim != 1
    }
}

/// The pure drawing of one glyph at one moment: no state, no motion, colours only from the palette
/// (`.foreground` for the ink and the resting part, `accent` — `palette.second` — for the working part).
/// The kit tab bar draws it three ways as template masks: `.whole` (regular, `textMuted`), `.ink` and
/// `.part` (selected, `accent` and `second`).
public struct LAAMotionGlyphArtwork: View {
    /// Which colour role a render is for. `.ink` and `.part` never admit the same role.
    public enum Layer: Sendable {
        case whole, ink, part

        /// Whether a role is drawn in this layer: `.ink` only the outline, `.part` the part, its wash and
        /// its dot, `.whole` everything.
        public func admits(_ role: LAAMotionGlyphRole) -> Bool {
            switch self {
            case .whole: true
            case .ink: role == .ink
            case .part: role != .ink
            }
        }
    }

    public let glyph: LAAMotionGlyph
    public let selected: Bool
    public let progress: Double
    public let layer: Layer
    public let accent: Color?
    public let size: Double
    public let reduceMotion: Bool

    public init(_ glyph: LAAMotionGlyph, selected: Bool, progress: Double, layer: Layer = .whole,
                accent: Color? = nil, size: Double = LAATabBarToken.icon, reduceMotion: Bool = false) {
        self.glyph = glyph
        self.selected = selected
        self.progress = progress
        self.layer = layer
        self.accent = accent
        self.size = size
        self.reduceMotion = reduceMotion
    }

    public var body: some View {
        let pose = glyph.pose(progress: selected ? progress : 1, reduceMotion: reduceMotion)
        let unit = size / 24
        let anchor = UnitPoint(x: glyph.origin.x / 24, y: glyph.origin.y / 24)
        let stroke = StrokeStyle(lineWidth: LAAStroke.icon * unit, lineCap: .round, lineJoin: .round)
        ZStack {
            if layer.admits(.wash), let wash = glyph.wash, selected {
                glyphShape(wash, trim: nil)
                    .fill(partStyle)
                    .opacity(0.16)
                    .modifier(GlyphPose(pose: pose, applies: glyph.moves(.wash), unit: unit, anchor: anchor))
            }
            if layer.admits(.ink) {
                glyphShape(glyph.ink, trim: nil)
                    .stroke(inkStyle, style: stroke)
            }
            if layer.admits(.part) {
                glyphShape(glyph.part, trim: glyph.move == .draw ? pose.trim : nil)
                    .stroke(partStyle, style: stroke)
                    .modifier(GlyphPose(pose: pose, applies: glyph.moves(.part), unit: unit, anchor: anchor))
            }
            if layer.admits(.dot), let dot = glyph.dot {
                glyphShape(dot, trim: nil)
                    .fill(partStyle)
                    .modifier(GlyphPose(pose: pose, applies: glyph.moves(.dot), unit: unit, anchor: anchor))
            }
        }
        .frame(width: size, height: size)
    }

    private var inkStyle: AnyShapeStyle {
        layer == .part ? AnyShapeStyle(Color.clear) : AnyShapeStyle(.foreground)
    }

    private var partStyle: AnyShapeStyle {
        if layer == .ink { return AnyShapeStyle(Color.clear) }
        if selected, let accent { return AnyShapeStyle(accent) }
        return AnyShapeStyle(.foreground)
    }

    private func glyphShape(_ data: String, trim: Double?) -> AnyShape {
        let base = LAAMotionGlyphShape(data: data)
        if let trim { return AnyShape(base.trim(from: 0, to: trim)) }
        return AnyShape(base)
    }
}

/// One SVG path on the 24-unit grid scaled into the frame (the kit's `LAASVGPath` parser).
private struct LAAMotionGlyphShape: Shape {
    let data: String

    func path(in rect: CGRect) -> Path {
        let unit = LAASVGPath.parse(data)
        let scale = min(rect.width, rect.height) / 24
        let dx = rect.minX + (rect.width - 24 * scale) / 2
        let dy = rect.minY + (rect.height - 24 * scale) / 2
        return unit.applying(CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: dx, ty: dy))
    }
}

/// Applies a glyph pose to one role: scale, then rotation, then offset, about the glyph's origin
/// (the order of the Web twin's `transform: translate() rotate() scale()`).
private struct GlyphPose: ViewModifier {
    let pose: LAAMotionGlyphPose
    let applies: Bool
    let unit: Double
    let anchor: UnitPoint

    @ViewBuilder
    func body(content: Content) -> some View {
        if applies {
            content
                .scaleEffect(x: pose.scaleX, y: pose.scaleY, anchor: anchor)
                .rotationEffect(.degrees(pose.rotation), anchor: anchor)
                .offset(x: pose.offsetX * unit, y: pose.offsetY * unit)
        } else {
            content
        }
    }
}

/// A standalone glyph (for headers, lists, empty states): still `textMuted` ink, and on selection the
/// working part moves once — with this glyph's own move — in `accent` with the part in `second`, then
/// everything is still. Reduce Motion changes colour only.
public struct LAAMotionGlyphIcon: View {
    public let glyph: LAAMotionGlyph
    public let isSelected: Bool
    public let size: Double
    @State private var progress: Double = 0
    @Environment(\.laaPalette) private var basePalette
    @Environment(\.colorScheme) private var scheme
    private var palette: LAAPalette { basePalette.matching(scheme) }
    @LAAReduceMotion private var reduceMotion

    public init(_ glyph: LAAMotionGlyph, isSelected: Bool, size: Double = LAATabBarToken.icon) {
        self.glyph = glyph
        self.isSelected = isSelected
        self.size = size
    }

    public var body: some View {
        LAAMotionGlyphArtwork(glyph, selected: isSelected, progress: progress, layer: .whole,
                              accent: palette.second, size: size, reduceMotion: reduceMotion)
            .foregroundStyle(isSelected ? palette.accent : palette.textMuted)
            .onAppear { progress = isSelected ? 1 : 0 }
            .onChange(of: isSelected) { _, selected in
                if reduceMotion {
                    progress = selected ? 1 : 0
                } else if selected {
                    progress = 0
                    withAnimation(.timingCurve(LAAMotionGlyph.curve, duration: glyph.duration)) { progress = 1 }
                } else {
                    progress = 0
                }
            }
            .onChange(of: reduceMotion) { _, reduced in
                if reduced { progress = isSelected ? 1 : 0 }
            }
            .accessibilityHidden(true)
    }
}
