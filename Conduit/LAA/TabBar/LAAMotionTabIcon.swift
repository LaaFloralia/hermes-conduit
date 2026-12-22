#if LAA_BUILD
import LAAKit
import SwiftUI

/// Hortensia's 5 primary navigation tabs eligible for surgical `1.5pt` stroke micro-motion,
/// plus the iPhone Focus star artwork used by the glass tab bar adapter.
enum LAAMotionTabKind: String, CaseIterable, Identifiable, Sendable {
    case chat
    case work
    case today
    case console
    case usage
    case favorite

    /// Maps a Hortensia `LAATab` to its surgical 1.5pt motion glyph, when applicable.
    init?(tab: LAATab) {
        switch tab {
        case .chats: self = .chat
        case .work: self = .work
        case .today: self = .today
        case .studio: self = .console
        case .usage: self = .usage
        case .focus, .brain, .source: return nil
        }
    }

    var id: String { rawValue }

    /// Localized tab label delegated to `LAATab.title`.
    var label: String {
        switch self {
        case .chat: LAATab.chats.title
        case .work: LAATab.work.title
        case .today: LAATab.today.title
        case .console: LAATab.studio.title
        case .usage: LAATab.usage.title
        case .favorite: LAATab.focus.title
        }
    }

    /// The accent part's one movement, from the lens landing to rest. In the reference
    /// (2135189084490682839) a clock hand goes round in 0.45 s; anything under a quarter of a second
    /// is not seen under a finger.
    var settleDuration: TimeInterval {
        switch self {
        case .chat: 0.46
        case .work: 0.40
        case .today: 0.44
        case .console: 0.46
        case .usage: 0.56
        case .favorite: 0.50
        }
    }

    /// Even enough for the eye to follow the part all the way; `LAAMotionActionEasing` is over in
    /// the first third, which suits a button and not this.
    static let curve = UnitCurve.bezier(startControlPoint: UnitPoint(x: 0.35, y: 0.1), endControlPoint: UnitPoint(x: 0.25, y: 1))
}

/// Stateless drawing of one tab glyph at a given selection progress. Shared by
/// the live `LAAMotionTabIcon` and the pre-rendered strips.
///
/// As in the reference, one part of the glyph is the mechanism: it wears the second colour while its
/// tab is selected, and does what that part would really do, once.
struct LAAMotionTabArtwork: View {
    let kind: LAAMotionTabKind
    let selected: Bool
    let progress: CGFloat
    let size: CGFloat
    /// Colour of the moving part; `nil` draws it like the rest.
    var accent: Color? = nil
    /// The glass bar tints masks, so it needs the still ink and the moving part apart.
    var layer = Layer.whole

    enum Layer { case whole, ink, part }

    private var strokeStyle: StrokeStyle {
        StrokeStyle(lineWidth: LAAStroke.icon, lineCap: .round, lineJoin: .round)
    }
    private var ink: AnyShapeStyle { layer == .part ? AnyShapeStyle(.clear) : AnyShapeStyle(.foreground) }
    private var part: AnyShapeStyle {
        layer == .ink ? AnyShapeStyle(.clear) : selected ? accent.map(AnyShapeStyle.init) ?? AnyShapeStyle(.foreground) : AnyShapeStyle(.foreground)
    }

    var body: some View {
        let p = selected ? progress : 1
        let swing = sin(p * .pi)
        let unit = size / 24
        ZStack {
            switch kind {
            case .chat:
                // The message writes itself, one line after the other.
                LAAChatFrameShape().stroke(ink, style: strokeStyle)
                LAAChatWriteLineShape()
                    .trim(from: 0, to: max(0.03, p))
                    .stroke(part, style: strokeStyle)
            case .work:
                // The first task is ticked off.
                LAAWorkRowsShape().stroke(ink, style: strokeStyle)
                LAAWorkCheckSubpartShape()
                    .trim(from: 0, to: max(0.05, p))
                    .stroke(part, style: strokeStyle)
                    .scaleEffect(1 + 0.28 * swing, anchor: UnitPoint(x: 0.27, y: 0.30))
            case .today:
                // The day moves on: its marker hops from yesterday's cell into today's.
                LAATodayFrameShape().stroke(ink, style: strokeStyle)
                Group {
                    if selected { LAATodayTileSubpartShape().fill(part) }
                    LAATodayTileSubpartShape().stroke(part, style: strokeStyle)
                }
                .offset(x: -6.5 * (1 - p) * unit, y: -1.3 * swing * unit)
            case .console:
                // A command is typed: the prompt nudges on and the line runs out behind it.
                LAAConsoleFrameShape().stroke(ink, style: strokeStyle)
                LAAConsoleUnderscoreShape()
                    .trim(from: 0, to: max(0.03, p))
                    .stroke(ink, style: strokeStyle)
                LAAConsoleChevronSubpartShape()
                    .stroke(part, style: strokeStyle)
                    .offset(x: 2.2 * swing * unit)
            case .usage:
                // The needle swings up the dial and falls back to its reading.
                LAAUsageArcShape().stroke(ink, style: strokeStyle)
                LAAUsageNeedleSubpartShape()
                    .stroke(part, style: strokeStyle)
                    .rotationEffect(.degrees(selected ? -8 + 30 * Double(p) + 50 * Double(swing) : -8), anchor: UnitPoint(x: 0.5, y: 0.68))
            case .favorite:
                // The star turns by one point as its heart lights up.
                let fill = selected ? progress : 0
                Group {
                    LAAMotionActionShape(kind: .favorite, part: .detail, progress: fill, open: false, direction: .engage)
                        .fill(part)
                        .scaleEffect(0.1 + 0.52 * fill, anchor: UnitPoint(x: 0.5, y: 0.51))
                        .opacity(Double(min(1, fill * 4)))
                    LAAMotionActionShape(kind: .favorite, part: .base, progress: fill, open: false, direction: .engage)
                        .stroke(ink, style: strokeStyle)
                }
                .rotationEffect(.degrees(selected ? -72 * Double(1 - p) : 0), anchor: UnitPoint(x: 0.5, y: 0.51))
            }
        }
        .frame(width: size, height: size)
    }
}

/// The live tab icon: one part moves once when `isSelected` becomes true, then everything is still.
/// Under Reduce Motion the colour changes and nothing is displaced.
struct LAAMotionTabIcon: View {
    let kind: LAAMotionTabKind
    let isSelected: Bool
    var size: CGFloat = LAAIconSize.default

    @Environment(\.laaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion

    /// Monotonic impulse (`0 -> 1` on select) driving the single-part surgical animation.
    @State private var motionProgress: CGFloat = 0

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    private var strokeColor: Color {
        isSelected ? palette.accent : palette.textMuted
    }

    var body: some View {
        LAAMotionTabArtwork(kind: kind, selected: isSelected, progress: motionProgress, size: size, accent: palette.second)
            .foregroundStyle(strokeColor)
            .onAppear {
                motionProgress = isSelected ? 1 : 0
            }
            .onChange(of: isSelected) { _, selected in
                if reduceMotion {
                    motionProgress = selected ? 1 : 0
                    return
                }
                if selected {
                    motionProgress = 0
                    withAnimation(.timingCurve(LAAMotionTabKind.curve, duration: kind.settleDuration)) {
                        motionProgress = 1
                    }
                } else {
                    withAnimation(.easeOut(duration: LAAMotionToken.quick)) {
                        motionProgress = 0
                    }
                }
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Platform Hit-Target Tab Button Wrapper

/// Drop-in tab button enforcing `44pt` iPhone / `28pt` Mac hit targets around `LAAMotionTabIcon`.
struct LAAMotionTabButton: View {
    let kind: LAAMotionTabKind
    let isSelected: Bool
    var showsLabel: Bool = false
    let action: () -> Void

    @Environment(\.laaPalette) private var palette

    var body: some View {
        let hit = LAAPlatform.current == .mac ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea
        Button(action: action) {
            VStack(spacing: LAASpace.s4) {
                LAAMotionTabIcon(
                    kind: kind,
                    isSelected: isSelected,
                    size: LAAPlatform.current == .mac ? LAAIconSize.row : LAAIconSize.default
                )
                if showsLabel {
                    Text(verbatim: kind.label)
                        .font(.system(size: LAACanvas.iphone.tab, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? palette.accent : palette.textMuted)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: hit, minHeight: hit)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: kind.label))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("laa.tab.motion.\(kind.rawValue)")
    }
}

// MARK: - Normalized 24x24 Geometric Vector Shapes (1.5pt Stroke)

private struct LAAChatFrameShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24
        let sy = rect.height / 24
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * sx, y: y * sy) }

        var p = Path()
        p.move(to: pt(6, 4.5))
        p.addLine(to: pt(18, 4.5))
        p.addQuadCurve(to: pt(20.5, 7), control: pt(20.5, 4.5))
        p.addLine(to: pt(20.5, 14.5))
        p.addQuadCurve(to: pt(18, 17), control: pt(20.5, 17))
        p.addLine(to: pt(10, 17))
        p.addLine(to: pt(5.5, 20))
        p.addLine(to: pt(6.5, 17))
        p.addLine(to: pt(6, 17))
        p.addQuadCurve(to: pt(3.5, 14.5), control: pt(3.5, 17))
        p.addLine(to: pt(3.5, 7))
        p.addQuadCurve(to: pt(6, 4.5), control: pt(3.5, 4.5))
        p.closeSubpath()
        return p
    }
}

private struct LAAChatWriteLineShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24
        let sy = rect.height / 24
        var p = Path()
        p.move(to: CGPoint(x: 8 * sx, y: 10.5 * sy))
        p.addLine(to: CGPoint(x: 16 * sx, y: 10.5 * sy))
        p.move(to: CGPoint(x: 8 * sx, y: 13.5 * sy))
        p.addLine(to: CGPoint(x: 13 * sx, y: 13.5 * sy))
        return p
    }
}

private struct LAAWorkRowsShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24
        let sy = rect.height / 24
        var p = Path()
        // Row 1 text line
        p.move(to: CGPoint(x: 11 * sx, y: 7 * sy))
        p.addLine(to: CGPoint(x: 20 * sx, y: 7 * sy))
        // Row 2 node + line
        p.move(to: CGPoint(x: 4.5 * sx, y: 12.5 * sy))
        p.addLine(to: CGPoint(x: 7.5 * sx, y: 12.5 * sy))
        p.move(to: CGPoint(x: 11 * sx, y: 12.5 * sy))
        p.addLine(to: CGPoint(x: 20 * sx, y: 12.5 * sy))
        // Row 3 node + line
        p.move(to: CGPoint(x: 4.5 * sx, y: 18 * sy))
        p.addLine(to: CGPoint(x: 7.5 * sx, y: 18 * sy))
        p.move(to: CGPoint(x: 11 * sx, y: 18 * sy))
        p.addLine(to: CGPoint(x: 17 * sx, y: 18 * sy))
        return p
    }
}

private struct LAAWorkCheckSubpartShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24
        let sy = rect.height / 24
        var p = Path()
        p.move(to: CGPoint(x: 4.2 * sx, y: 7.2 * sy))
        p.addLine(to: CGPoint(x: 6.0 * sx, y: 9.0 * sy))
        p.addLine(to: CGPoint(x: 8.8 * sx, y: 5.2 * sy))
        return p
    }
}

private struct LAATodayFrameShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24
        let sy = rect.height / 24
        var p = Path()
        let box = CGRect(x: 4 * sx, y: 5.5 * sy, width: 16 * sx, height: 14.5 * sy)
        p.addRoundedRect(in: box, cornerSize: CGSize(width: 2.5 * sx, height: 2.5 * sy))
        // Top binding pins
        p.move(to: CGPoint(x: 8.5 * sx, y: 3.5 * sy))
        p.addLine(to: CGPoint(x: 8.5 * sx, y: 7 * sy))
        p.move(to: CGPoint(x: 15.5 * sx, y: 3.5 * sy))
        p.addLine(to: CGPoint(x: 15.5 * sx, y: 7 * sy))
        // Header hairline
        p.move(to: CGPoint(x: 4 * sx, y: 10 * sy))
        p.addLine(to: CGPoint(x: 20 * sx, y: 10 * sy))
        return p
    }
}

private struct LAATodayTileSubpartShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24
        let sy = rect.height / 24
        let tile = CGRect(x: 13 * sx, y: 13 * sy, width: 3.8 * sx, height: 3.8 * sy)
        return Path(roundedRect: tile, cornerRadius: 1 * sx)
    }
}

private struct LAAConsoleFrameShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24
        let sy = rect.height / 24
        var p = Path()
        let box = CGRect(x: 3.5 * sx, y: 5 * sy, width: 17 * sx, height: 14 * sy)
        p.addRoundedRect(in: box, cornerSize: CGSize(width: 2.5 * sx, height: 2.5 * sy))
        return p
    }
}

private struct LAAConsoleUnderscoreShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24, sy = rect.height / 24
        return Path { p in
            p.move(to: CGPoint(x: 12.5 * sx, y: 14.5 * sy))
            p.addLine(to: CGPoint(x: 16.5 * sx, y: 14.5 * sy))
        }
    }
}

private struct LAAConsoleChevronSubpartShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24
        let sy = rect.height / 24
        var p = Path()
        p.move(to: CGPoint(x: 7.5 * sx, y: 9.5 * sy))
        p.addLine(to: CGPoint(x: 10.5 * sx, y: 12 * sy))
        p.addLine(to: CGPoint(x: 7.5 * sx, y: 14.5 * sy))
        return p
    }
}

private struct LAAUsageArcShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24
        let sy = rect.height / 24
        let center = CGPoint(x: 12 * sx, y: 16.3 * sy)
        let r = 8.2 * min(sx, sy)
        var p = Path()
        p.addArc(center: center, radius: r, startAngle: .degrees(188), endAngle: .degrees(352), clockwise: false)
        // Baseline ticks
        p.move(to: CGPoint(x: 5 * sx, y: 18 * sy))
        p.addLine(to: CGPoint(x: 19 * sx, y: 18 * sy))
        return p
    }
}

private struct LAAUsageNeedleSubpartShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 24
        let sy = rect.height / 24
        var p = Path()
        p.move(to: CGPoint(x: 12 * sx, y: 16.3 * sy))
        p.addLine(to: CGPoint(x: 12 * sx, y: 10.2 * sy))
        return p
    }
}
#endif
