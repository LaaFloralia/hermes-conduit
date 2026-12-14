#if LAA_BUILD
import ImageIO
import LAAKit
import SwiftUI
import UIKit

/// Decodes Iris's 1024px hero artwork off the main thread so large Atelier
/// hero/crafting views stay sharp on 3x Retina displays without blurring the
/// 256px compact avatar cache.
private final class LAAAtelierIrisHeroCache: @unchecked Sendable {
    static let shared = LAAAtelierIrisHeroCache()
    private let cache = NSCache<NSString, UIImage>()
    private let key: NSString = "laa-design-hero-1024"

    private init() {
        cache.countLimit = 1
    }

    var cached: UIImage? { cache.object(forKey: key) }

    func load() async -> UIImage? {
        if let existing = cache.object(forKey: key) { return existing }
        let resolved = StaffAssetResolver.bundled.resolve(profile: "laa-design")
        guard let url = resolved.hero ?? resolved.avatar else { return nil }
        return await Task.detached(priority: .userInitiated) { [cache, key] in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 1024,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            let image = UIImage(cgImage: cg)
            cache.setObject(image, forKey: key)
            return image
        }.value
    }
}

/// Pure lifecycle policy for Iris Atelier clip playback, 30 fps aura/craft
/// animations, and the 1 s elapsed timer so inactive iPhone tabs, backgrounded
/// scenes, and occluded windows do not burn GPU or run periodic timelines.
enum LAAAtelierIrisMotion {
    nonisolated static func shouldPlayClip(
        allowsClip: Bool,
        tabActive: Bool,
        scenePhase: ScenePhase,
        isVisibleActive: Bool,
        reduceMotion: Bool,
        lowPower: Bool
    ) -> Bool {
        allowsClip && tabActive && scenePhase == .active && isVisibleActive && !reduceMotion && !lowPower
    }

    nonisolated static func shouldAnimate(
        isActive: Bool,
        tabActive: Bool,
        scenePhase: ScenePhase,
        isVisibleActive: Bool,
        reduceMotion: Bool,
        lowPower: Bool
    ) -> Bool {
        isActive && tabActive && scenePhase == .active && isVisibleActive && !reduceMotion && !lowPower
    }

    nonisolated static func shouldTickElapsed(
        isActive: Bool,
        tabActive: Bool,
        scenePhase: ScenePhase,
        isOnScreen: Bool,
        desktop: Bool
    ) -> Bool {
        guard isActive else { return false }
        return LAAAppActivityState.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: isOnScreen,
            desktop: desktop,
            tabActive: tabActive
        )
    }

    nonisolated static func formattedElapsed(since start: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// Renders Iris in Atelier with crisp 1024px artwork and optional silent 768px
/// Atelier idle clip (`design-idle-768.mov`, verified zero audio tracks).
/// Never alters Iris's eyes, mouth, or hands; Reduce Motion and Low Power
/// Mode stay on the crisp hero illustration.
struct LAAAtelierIrisMascot: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaTabActive) private var tabActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var appActivity = LAAAppActivity.shared
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var heroImage: UIImage? = LAAAtelierIrisHeroCache.shared.cached
    let size: CGFloat
    var allowsClip = true

    private var playsClip: Bool {
        LAAAtelierIrisMotion.shouldPlayClip(
            allowsClip: allowsClip,
            tabActive: tabActive,
            scenePhase: scenePhase,
            isVisibleActive: appActivity.isVisibleActive,
            reduceMotion: reduceMotion,
            lowPower: lowPower
        )
    }

    var body: some View {
        ZStack {
            if let heroImage {
                Image(uiImage: heroImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: size, height: size)
            } else {
                StaffAvatarView(
                    profile: "laa-design",
                    name: LAAStaff.design.name,
                    size: size,
                    motionState: .idle,
                    surface: .compact,
                    allowsSilentAtelierClips: false
                )
            }
            if playsClip {
                StaffAvatarView(
                    profile: "laa-design",
                    name: LAAStaff.design.name,
                    size: size,
                    motionState: .idle,
                    surface: .call,
                    allowsSilentAtelierClips: true
                )
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task {
            if heroImage == nil {
                heroImage = await LAAAtelierIrisHeroCache.shared.load()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }
}

/// Idle / ready Atelier stage featuring Iris larger and prominently with a quiet,
/// tasteful ambient craft halo and subtle interactive tap response.
/// Strictly obeys owner rule: never alters Iris's eyes, mouth, or hands;
/// Reduce Motion and Low Power Mode stay on the static 1024px hero illustration.
struct LAAAtelierIrisIdleStage: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaTabActive) private var tabActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var appActivity = LAAAppActivity.shared
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var pulseCount = 0
    @State private var pulseTimestamp: Double = 0
    let size: CGFloat
    var isActive = true
    var promptActive = false

    private var animate: Bool {
        LAAAtelierIrisMotion.shouldAnimate(
            isActive: isActive,
            tabActive: tabActive,
            scenePhase: scenePhase,
            isVisibleActive: appActivity.isVisibleActive,
            reduceMotion: reduceMotion,
            lowPower: lowPower
        )
    }

    var body: some View {
        let stageWidth = size * 1.24
        let stageHeight = size * 1.04
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animate)) { context in
            let now = animate ? context.date.timeIntervalSinceReferenceDate : nil
            let breath = now.map { sin($0 * 2 * .pi / 4.2) } ?? 0
            let pulseAge = now.map { max(0, $0 - pulseTimestamp) } ?? 99
            let pulseBoost = (now != nil && pulseAge < 1.2) ? sin((1.0 - pulseAge / 1.2) * .pi) : 0
            ZStack {
                Canvas { graphics, frame in
                    drawAmbientAura(
                        in: graphics,
                        size: frame,
                        time: now,
                        promptActive: promptActive,
                        pulseBoost: pulseBoost
                    )
                }
                .frame(width: stageWidth, height: stageHeight)
                .accessibilityHidden(true)

                LAAAtelierIrisMascot(size: size, allowsClip: false)
                    .scaleEffect(now == nil ? 1 : 1 + 0.012 * (1 + breath) / 2 + 0.016 * pulseBoost)
                    .offset(y: now == nil ? 0 : 2.2 * breath - 2.0 * pulseBoost)
            }
            .frame(width: stageWidth, height: stageHeight)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard animate else { return }
            Haptics.selection()
            pulseTimestamp = Date().timeIntervalSinceReferenceDate
            pulseCount &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .accessibilityHidden(true)
    }

    private func drawAmbientAura(
        in context: GraphicsContext,
        size: CGSize,
        time: Double?,
        promptActive: Bool,
        pulseBoost: Double
    ) {
        let center = CGPoint(x: size.width / 2, y: size.height * 0.54)
        let baseRadius = min(size.width, size.height) * 0.44
        let accentAlpha = (promptActive ? 0.34 : 0.20) + 0.18 * pulseBoost

        // Quiet ground orbit ring beneath Iris.
        let floorRect = CGRect(
            x: center.x - baseRadius * 0.92,
            y: size.height * 0.78,
            width: baseRadius * 1.84,
            height: max(18, baseRadius * 0.24)
        )
        context.stroke(
            Path(ellipseIn: floorRect),
            with: .color(LAAColor.separator.opacity(0.72)),
            lineWidth: LAAStroke.rule
        )

        // Subtle outer studio drafting circle.
        let outerRect = CGRect(
            x: center.x - baseRadius,
            y: center.y - baseRadius,
            width: baseRadius * 2,
            height: baseRadius * 2
        )
        context.stroke(
            Path(ellipseIn: outerRect),
            with: .color(LAAColor.separator.opacity(0.45)),
            style: StrokeStyle(lineWidth: LAAStroke.rule, dash: [3, 5])
        )

        // Two slow counter-drifting hairline arcs (atelier compass aesthetic).
        let slowAngle = (time?.truncatingRemainder(dividingBy: 14.0) ?? 0) / 14.0 * 360
        let arcRadius = baseRadius * (1.0 + 0.04 * pulseBoost)
        var primaryArc = Path()
        primaryArc.addArc(
            center: center,
            radius: arcRadius,
            startAngle: .degrees(slowAngle - 65),
            endAngle: .degrees(slowAngle - 10),
            clockwise: false
        )
        context.stroke(primaryArc, with: .color(LAAColor.link.opacity(accentAlpha)), lineWidth: LAAStroke.rule)

        var counterArc = Path()
        counterArc.addArc(
            center: center,
            radius: arcRadius * 0.88,
            startAngle: .degrees(-slowAngle + 115),
            endAngle: .degrees(-slowAngle + 158),
            clockwise: false
        )
        context.stroke(counterArc, with: .color(LAAColor.decorativeTan.opacity(0.32 + 0.16 * pulseBoost)), lineWidth: LAAStroke.rule)

        // Three delicate four-point studio glints positioned strictly outside Iris's portrait silhouette.
        let glints: [(CGPoint, CGFloat, Bool)] = [
            (CGPoint(x: center.x + baseRadius * 0.86, y: center.y - baseRadius * 0.56), 3.4, true),
            (CGPoint(x: center.x - baseRadius * 0.88, y: center.y - baseRadius * 0.34), 2.5, false),
            (CGPoint(x: center.x + baseRadius * 0.78, y: center.y + baseRadius * 0.38), 2.2, false),
        ]
        for (index, entry) in glints.enumerated() {
            let (anchor, radius, primary) = entry
            let shimmer = time.map { 0.36 + 0.26 * sin($0 * 1.7 + Double(index) * 2.1) } ?? 0.45
            let scaled = radius * CGFloat(1.0 + 0.25 * pulseBoost)
            let star = Path { path in
                for vertex in 0..<8 {
                    let angle = Double(vertex) * .pi / 4
                    let r = vertex.isMultiple(of: 2) ? scaled : scaled * 0.28
                    let pt = CGPoint(x: anchor.x + cos(angle) * r, y: anchor.y + sin(angle) * r)
                    if vertex == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                }
                path.closeSubpath()
            }
            let color = primary ? LAAColor.link : LAAColor.decorativeTan
            context.fill(star, with: .color(color.opacity(min(0.85, shimmer + 0.2 * pulseBoost))))
        }
    }
}

struct LAAAtelierIrisCraftView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaTabActive) private var tabActive
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject private var appActivity = LAAAppActivity.shared
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    let size: CGFloat
    let status: String
    let phase: LAAAtelierCraftPhase?
    var start: Date? = nil
    var isActive = false
    var centered = false

    private var animate: Bool {
        LAAAtelierIrisMotion.shouldAnimate(
            isActive: isActive,
            tabActive: tabActive,
            scenePhase: scenePhase,
            isVisibleActive: appActivity.isVisibleActive,
            reduceMotion: reduceMotion,
            lowPower: lowPower
        )
    }
    private var ticksElapsed: Bool {
        LAAAtelierIrisMotion.shouldTickElapsed(
            isActive: isActive,
            tabActive: tabActive,
            scenePhase: scenePhase,
            isOnScreen: windowOnScreen,
            desktop: desktop
        )
    }
    private var canvasHeight: CGFloat { min(size, 116) }
    private var canvasWidth: CGFloat { canvasHeight * 1.12 }

    var body: some View {
        Group {
            if centered {
                VStack(spacing: LAASpacing.x3) {
                    animatedArtwork
                    statusContent
                }
                .frame(maxWidth: .infinity)
            } else {
                HStack(spacing: LAASpacing.x3) {
                    animatedArtwork
                    statusContent
                }
            }
        }
        .accessibilityElement(children: .contain)
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }

    private var animatedArtwork: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animate)) { context in
            artwork(time: animate ? context.date.timeIntervalSinceReferenceDate : nil)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private var statusContent: some View {
        if let start {
            if ticksElapsed {
                TimelineView(.periodic(from: start, by: 1)) { context in
                    statusLabel(LAAAtelierIrisMotion.formattedElapsed(since: start, now: context.date))
                }
            } else {
                statusLabel(LAAAtelierIrisMotion.formattedElapsed(since: start, now: Date()))
            }
        } else {
            statusLabel(nil)
        }
    }

    private func statusLabel(_ elapsed: String?) -> some View {
        let refining = phase == .refining
        let visibleStatus = refining ? "Importing" : status
        return VStack(alignment: centered ? .center : .leading, spacing: LAASpacing.x1) {
            Text(verbatim: visibleStatus)
                .laaTextStyle(centered ? .body : .secondary)
                .fontWeight(centered ? .semibold : .regular)
                .foregroundStyle(centered ? LAAColor.text : LAAColor.secondaryText)
                .lineLimit(1)
            if let elapsed {
                Text(verbatim: elapsed)
                    .laaTextStyle(.secondary)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
                    .accessibilityIdentifier("laa.atelier.elapsed")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(phase == nil ? Text(verbatim: status) : Text(verbatim: "Iris is crafting"))
        .accessibilityValue(Text(verbatim: [visibleStatus, elapsed].compactMap { $0 }.joined(separator: ", ")))
    }

    private func artwork(time: Double?) -> some View {
        // Gentle breathing on Iris only — never alter eyes, mouth, or hands.
        let breath = time.map { sin($0 * 2 * .pi / 3.6) } ?? 0
        let tilt = time.map { sin($0 * 2 * .pi / 5.2) } ?? 0
        let stack = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: LAASpacing.x3))
            : AnyLayout(HStackLayout(alignment: .center, spacing: LAASpacing.x3))
        return stack {
            LAAAtelierIrisMascot(size: size, allowsClip: false)
                .scaleEffect(time == nil ? 1 : 1 + 0.015 * (1 + breath) / 2)
                .rotationEffect(.degrees(tilt * 1.5))
                .offset(y: 2.5 * breath)
            Canvas { context, frame in
                draw(in: context, size: frame, time: time)
            }
            .frame(width: canvasWidth, height: canvasHeight)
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
