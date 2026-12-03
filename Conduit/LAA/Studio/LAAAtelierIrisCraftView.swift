#if LAA_BUILD
import LAAKit
import SwiftUI

struct LAAAtelierIrisCraftView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    let size: CGFloat
    let status: String
    let phase: LAAAtelierCraftPhase?
    var start: Date? = nil
    var isActive = false

    private var animate: Bool { isActive && scenePhase == .active && !reduceMotion && !lowPower }

    var body: some View {
        HStack(spacing: LAASpacing.x2) {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animate)) { context in
                artwork(time: animate ? context.date.timeIntervalSinceReferenceDate : nil)
            }
            .accessibilityHidden(true)
            if let start {
                TimelineView(.periodic(from: start, by: 1)) { context in
                    let seconds = max(0, Int(context.date.timeIntervalSince(start)))
                    let elapsed = String(format: "%d:%02d", seconds / 60, seconds % 60)
                    statusLabel(elapsed)
                }
            } else { statusLabel(nil) }
        }
        .accessibilityElement(children: .contain)
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }

    private func statusLabel(_ elapsed: String?) -> some View {
        let refining = phase == .refining
        let visibleStatus = refining ? "Importing" : status
        return VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: visibleStatus).lineLimit(1)
            if let elapsed { Text(verbatim: elapsed).monospacedDigit().accessibilityIdentifier("laa.atelier.elapsed") }
        }
        .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(phase == nil ? Text(verbatim: status) : Text(verbatim: "Iris is crafting"))
        .accessibilityValue(Text(verbatim: [visibleStatus, elapsed].compactMap { $0 }.joined(separator: ", ")))
    }

    private func artwork(time: Double?) -> some View {
        let breath = time.map { sin($0 * 2 * .pi / 3.6) } ?? 0
        let tilt = time.map { sin($0 * 2 * .pi / 5.2) } ?? 0
        return HStack(spacing: LAASpacing.x2) {
            StaffAvatarView(profile: "laa-design", name: LAAStaff.design.name, size: size, motionState: .idle,
                            surface: .compact, allowsSilentAtelierClips: false)
                .scaleEffect(time == nil ? 1 : 1 + 0.015 * (1 + breath) / 2)
                .rotationEffect(.degrees(tilt * 1.5))
                .offset(y: 2.5 * breath)
                .frame(width: size, height: size)
            Canvas { context, frame in
                draw(in: context, size: frame, time: time)
            }
            .frame(width: size + LAASpacing.x2, height: size)
        }
    }

    private func draw(in context: GraphicsContext, size: CGSize, time: Double?) {
        let stage = phase?.rawValue ?? 0
        let rect = CGRect(x: size.width * 0.10, y: size.height * 0.14, width: size.width * 0.73, height: size.height * 0.68)
        func point(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: rect.minX + CGFloat(x) * rect.width, y: rect.minY + CGFloat(y) * rect.height)
        }
        func line(_ points: [CGPoint], closes: Bool = false) -> Path {
            Path { path in
                path.addLines(points)
                if closes { path.closeSubpath() }
            }
        }
        func ridge(_ elevation: Double, offset: Double) -> [CGPoint] {
            (0...8).map { i in
                let fraction = Double(i) / 8
                let relief = 0.09 * sin(fraction * 15 + offset) + 0.11 * cos(fraction * 6 - offset)
                return point(fraction, elevation + relief)
            }
        }
        let paper = Path(roundedRect: rect, cornerRadius: LAARadius.small)
        context.fill(paper, with: .color(LAAColor.surface))
        var painting = context
        painting.clip(to: paper)
        let reveal = time.map { 0.5 + 0.5 * sin($0 * 2.2) } ?? 1
        let far = ridge(0.49, offset: 1.1)
        let near = ridge(0.76, offset: -1.2)
        if stage >= 1 {
            painting.fill(line(far + [point(1, 1), point(0, 1)], closes: true), with: .color(LAAColor.link.opacity(0.13 + 0.06 * reveal)))
            painting.fill(line(near + [point(1, 1), point(0, 1)], closes: true), with: .color(LAAColor.link.opacity(0.25)))
        }
        painting.stroke(line(far), with: .color(LAAColor.link.opacity(stage == 0 ? 0.59 : 0.84)),
                        style: StrokeStyle(lineWidth: LAAStroke.rule, dash: stage == 0 ? [2, 2] : []))
        painting.stroke(line(near), with: .color(LAAColor.link.opacity(0.68)), lineWidth: LAAStroke.rule)
        if stage == 0 {
            painting.stroke(line([point(0, 0.33), point(1, 0.33)]), with: .color(LAAColor.separator),
                            style: StrokeStyle(lineWidth: LAAStroke.rule, dash: [2, 2]))
        }
        let sun = point(0.69, 0.28)
        let diameter = rect.height * 0.19
        let disk = Path(ellipseIn: CGRect(x: sun.x - diameter / 2, y: sun.y - diameter / 2, width: diameter, height: diameter))
        if stage == 2 {
            painting.fill(disk, with: .color(LAAColor.decorativeTan.opacity(0.84)))
            for i in 1...6 {
                let x = 0.1 + Double(i) * 0.105
                let y = 0.80 + Double(i % 3) * 0.047
                painting.stroke(line([point(x, y), point(x + 0.07, y - 0.017)]),
                                with: .color(LAAColor.link.opacity(0.36 + 0.12 * reveal)), lineWidth: LAAStroke.rule)
            }
        } else {
            painting.stroke(disk, with: .color(LAAColor.link.opacity(0.55)), lineWidth: LAAStroke.rule)
        }
        context.stroke(paper, with: .color(LAAColor.separator), lineWidth: LAAStroke.rule)

        // The halo, phase marks, and glints belong to the canvas, not the mascot.
        let start = (time?.truncatingRemainder(dividingBy: 2.4) ?? 0) / 2.4 * 360 - 75
        var arc = Path()
        arc.addArc(center: point(0.48, 0.52), radius: rect.width * 0.67,
                   startAngle: .degrees(start), endAngle: .degrees(start + 38), clockwise: false)
        var halo = context
        var outside = Path(CGRect(origin: .zero, size: size))
        outside.addPath(paper)
        halo.clip(to: outside, style: FillStyle(eoFill: true))
        halo.stroke(arc, with: .color(LAAColor.link.opacity(0.55)), lineWidth: LAAStroke.rule)
        for i in 0...2 {
            let x = 0.32 + Double(i) * 0.16
            context.stroke(line([point(x - 0.035, 1.16), point(x + 0.035, 1.16)]),
                           with: .color(i <= stage ? LAAColor.link : LAAColor.separator), lineWidth: LAAStroke.ruleStrong)
        }
        for (i, anchor) in [point(1.14, 0.14), point(1.13, 0.79), point(0.12, -0.11)].enumerated() {
            let r = CGFloat(i == 0 ? 2.8 : 1.8)
            let glint = Path { path in
                for vertex in 0..<8 {
                    let angle = Double(vertex) * .pi / 4
                    let radius = vertex.isMultiple(of: 2) ? r : r * 0.26
                    let p = CGPoint(x: anchor.x + cos(angle) * radius, y: anchor.y + sin(angle) * radius)
                    if vertex == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                path.closeSubpath()
            }
            let alpha = time.map { 0.42 + 0.25 * sin($0 * 2 + Double(i) * 2) } ?? 0.53
            context.fill(glint, with: .color(LAAColor.link.opacity(alpha)))
        }
    }
}
#endif
