#if LAA_BUILD
import LAAKit
import SwiftUI

/// Hortensia's 5 primary navigation tabs eligible for surgical `1.5pt` stroke micro-motion.
enum LAAMotionTabKind: String, CaseIterable, Identifiable, Sendable {
    case chat
    case work
    case today
    case console
    case usage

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
        }
    }

    /// One-shot settle duration (`160–240ms`, aligned with `LAAMotionToken.base`).
    var settleDuration: TimeInterval {
        switch self {
        case .chat: 0.20
        case .work: 0.18
        case .today: 0.22
        case .console: 0.18
        case .usage: 0.24
        }
    }
}

/// Surgical `1.5pt` stroke micro-animated tab icon inspired by `@MrBye32`.
///
/// Motion discipline (`laa-design show app`):
/// - Exactly ONE geometric sub-part animates once (`160–240ms`) when `isSelected` transitions
///   from `false` to `true`, then immediately settles to complete stillness.
/// - Zero idle looping, zero color gimmicks, zero drop shadows.
/// - Under `accessibilityReduceMotion` or `laaForceReduceMotion`, performs an instant
///   opacity/color swap with zero geometric displacement.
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

    private var strokeStyle: StrokeStyle {
        StrokeStyle(lineWidth: LAAStroke.icon, lineCap: .round, lineJoin: .round)
    }

    var body: some View {
        ZStack {
            switch kind {
            case .chat:
                chatGlyph
            case .work:
                workGlyph
            case .today:
                todayGlyph
            case .console:
                consoleGlyph
            case .usage:
                usageGlyph
            }
        }
        .frame(width: size, height: size)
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
                // Start slightly pre-settled so the single sub-part executes one crisp 180–240ms gesture.
                motionProgress = 0
                withAnimation(.timingCurve(0.25, 0.9, 0.3, 1.0, duration: kind.settleDuration)) {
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

    // MARK: - 1. Chat (Speech bubble frame + surgical writing line sweep)

    private var chatGlyph: some View {
        let lineTrim: CGFloat = reduceMotion ? 1.0 : (isSelected ? max(0.2, motionProgress) : 1.0)
        return ZStack {
            LAAChatFrameShape()
                .stroke(strokeColor, style: strokeStyle)

            LAAChatWriteLineShape()
                .trim(from: 0, to: lineTrim)
                .stroke(strokeColor, style: strokeStyle)
        }
    }

    // MARK: - 2. Work (Checklist frame + surgical top tick settle)

    private var workGlyph: some View {
        let tickTrim: CGFloat = reduceMotion ? 1.0 : (isSelected ? max(0.15, motionProgress) : 1.0)
        let tickOffsetX: CGFloat = reduceMotion ? 0 : (isSelected ? (1.0 - motionProgress) * -1.8 : 0)
        return ZStack {
            LAAWorkRowsShape()
                .stroke(strokeColor, style: strokeStyle)

            LAAWorkCheckSubpartShape()
                .trim(from: 0, to: tickTrim)
                .stroke(strokeColor, style: strokeStyle)
                .offset(x: tickOffsetX)
        }
    }

    // MARK: - 3. Today (Calendar frame + surgical inner day square lift-and-settle)

    private var todayGlyph: some View {
        let liftAngle: Angle = reduceMotion
            ? .zero
            : .degrees(isSelected ? Double(1.0 - motionProgress) * -12.0 : 0)
        let liftY: CGFloat = reduceMotion ? 0 : (isSelected ? (1.0 - motionProgress) * -1.4 : 0)
        return ZStack {
            LAATodayFrameShape()
                .stroke(strokeColor, style: strokeStyle)

            LAATodayTileSubpartShape()
                .stroke(strokeColor, style: strokeStyle)
                .rotationEffect(liftAngle, anchor: .topLeading)
                .offset(y: liftY)
        }
    }

    // MARK: - 4. Console (Terminal frame + surgical prompt chevron nudge)

    private var consoleGlyph: some View {
        let chevronOffsetX: CGFloat = reduceMotion ? 0 : (isSelected ? sin(motionProgress * .pi) * 1.8 : 0)
        return ZStack {
            LAAConsoleFrameShape()
                .stroke(strokeColor, style: strokeStyle)

            LAAConsoleChevronSubpartShape()
                .stroke(strokeColor, style: strokeStyle)
                .offset(x: chevronOffsetX)
        }
    }

    // MARK: - 5. Usage (Precision gauge arc + surgical needle sweep to settled angle)

    private var usageGlyph: some View {
        let sweepDegrees: Double = reduceMotion
            ? (isSelected ? 22.0 : -8.0)
            : (-8.0 + Double(motionProgress) * 30.0)
        return ZStack {
            LAAUsageArcShape()
                .stroke(strokeColor, style: strokeStyle)

            LAAUsageNeedleSubpartShape()
                .stroke(strokeColor, style: strokeStyle)
                .rotationEffect(.degrees(sweepDegrees), anchor: UnitPoint(x: 0.5, y: 0.68))
        }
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
        let tile = CGRect(x: 8.5 * sx, y: 12.5 * sy, width: 4.5 * sx, height: 4.5 * sy)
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
        // Static baseline underscore
        p.move(to: CGPoint(x: 12.5 * sx, y: 14.5 * sy))
        p.addLine(to: CGPoint(x: 16.5 * sx, y: 14.5 * sy))
        return p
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
