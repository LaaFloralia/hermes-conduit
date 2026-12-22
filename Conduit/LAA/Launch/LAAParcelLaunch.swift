#if LAA_BUILD
import LAAKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - The parcel opening
//
// Reference: 2122660570080104572 (second video), read frame by frame. A kraft parcel with stickers;
// a tear strip across the middle; the strip peels back after the finger, its ivory side up; then the
// two halves of the lid fold away. There the box holds a phone call. Here it holds Hortensia: the
// torn slit already shows the app underneath.

/// A strip of paper folded over so that its loose end is under the finger. Folding is a reflection,
/// and the crease is the line halfway between where the end was and where it is now, at right angles
/// to the pull. Everything drawn follows from that one line.
struct LAAParcelTape {
    static let notch: CGFloat = 27
    static let bandCentre: CGFloat = 0.53
    static let bandHeight: CGFloat = 56

    let size: CGSize
    /// The loose end's displacement from its place at the left edge.
    let pull: CGVector

    static func band(in size: CGSize) -> CGRect {
        CGRect(x: 0, y: size.height * bandCentre - bandHeight / 2, width: size.width, height: bandHeight)
    }

    var band: CGRect { Self.band(in: size) }
    private var origin: CGPoint { CGPoint(x: 0, y: band.midY) }
    private var length: CGFloat { (pull.dx * pull.dx + pull.dy * pull.dy).squareRoot() }
    /// Unit vector of the pull: from the paper still stuck towards the loose end.
    var direction: CGVector { length > 0 ? CGVector(dx: pull.dx / length, dy: pull.dy / length) : CGVector(dx: 1, dy: 0) }
    /// Distance from the origin to the crease, along `direction`.
    var crease: CGFloat { length / 2 }
    /// How much of the band is open along its middle.
    var torn: CGFloat { pull.dx > 0 ? min(size.width + 80, length * length / (2 * pull.dx)) : 0 }

    /// Keeps the crease from running along the band: past this slope real tape would lift, not fold.
    static func limited(_ pull: CGVector) -> CGVector {
        let dx = max(0, pull.dx)
        let reach = 1.9 * dx + 10
        return CGVector(dx: dx, dy: min(reach, max(-reach, pull.dy)))
    }

    /// An edge of the band from left to right: straight, with a small tooth at every notch.
    static func edge(y: CGFloat, width: CGFloat, tooth: CGFloat, from start: CGFloat = 0) -> [CGPoint] {
        var points = [CGPoint(x: start, y: y)]
        var x = notch * 0.6
        while x < width {
            if x - 4 > start {
                points += [CGPoint(x: x - 4, y: y), CGPoint(x: x, y: y + tooth), CGPoint(x: x + 4, y: y)]
            }
            x += notch
        }
        points.append(CGPoint(x: width, y: y))
        return points
    }

    private var strip: [CGPoint] {
        let far = size.width + 60, r: CGFloat = 9
        let corner = (0...4).map { Double($0) / 4 * .pi / 2 }
        let top = Self.edge(y: band.minY, width: far, tooth: 4, from: r)
        let bottom = Self.edge(y: band.maxY, width: far, tooth: -4, from: r)
        return corner.map { CGPoint(x: r - r * cos($0), y: band.minY + r - r * sin($0)) } + top
            + bottom.reversed() + corner.reversed().map { CGPoint(x: r - r * cos($0), y: band.maxY - r + r * sin($0)) }
    }

    private func depth(_ p: CGPoint) -> CGFloat {
        (p.x - origin.x) * direction.dx + (p.y - origin.y) * direction.dy - crease
    }

    /// The part of the strip on one side of the crease.
    private func cut(keepingLoose loose: Bool) -> [CGPoint] {
        let points = strip
        var kept: [CGPoint] = []
        for (index, a) in points.enumerated() {
            let b = points[(index + 1) % points.count]
            let da = loose ? -depth(a) : depth(a), db = loose ? -depth(b) : depth(b)
            if da >= 0 { kept.append(a) }
            if (da >= 0) != (db >= 0) {
                let t = da / (da - db)
                kept.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        return kept
    }

    private static func closed(_ points: [CGPoint]) -> Path {
        Path { path in
            guard points.count > 2 else { return }
            path.addLines(points)
            path.closeSubpath()
        }
    }

    var stuck: Path { Self.closed(cut(keepingLoose: false)) }

    /// The loose part, turned over about the crease.
    var flap: Path {
        Self.closed(cut(keepingLoose: true).map { point in
            let d = 2 * depth(point)
            return CGPoint(x: point.x - d * direction.dx, y: point.y - d * direction.dy)
        })
    }

    var creasePoint: CGPoint { CGPoint(x: origin.x + direction.dx * crease, y: origin.y + direction.dy * crease) }
}

/// Seconds, all read off the reference at 60 frames per second.
enum LAAParcelTiming {
    /// The strip lifts by itself if nobody touches it, as a hint.
    static let hintDelay = 1.1
    static let hintLength = 0.9
    static let hintEvery = 3.2
    static let tear = 0.42
    static let pause = 0.05
    static let upper = 0.27
    static let lower = 0.30
    static let lowerDelay = 0.07
    static var open: Double { pause + max(upper, lowerDelay + lower) }
    /// Share of the width torn after which letting go finishes the job.
    static let commit: CGFloat = 0.26

    static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
    static func inOut(_ x: Double) -> Double { let t = clamp(x); return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2 }
    static func easeIn(_ x: Double) -> Double { let t = clamp(x); return t * t * (1.6 - 0.6 * t) }

    static func hint(at elapsed: Double) -> CGVector {
        guard elapsed > hintDelay else { return .zero }
        let t = (elapsed - hintDelay).truncatingRemainder(dividingBy: hintEvery) / hintLength
        guard t < 1 else { return .zero }
        let lift = pow(sin(.pi * t), 2)
        return CGVector(dx: 46 * lift, dy: 15 * lift)
    }

    /// From wherever the finger left it, over the top and off to the right.
    static func tearing(from: CGVector, width: CGFloat, at elapsed: Double) -> CGVector {
        let t = CGFloat(easeIn(elapsed / tear))
        let end = CGVector(dx: 2 * width + 150, dy: -170)
        let lift = -60 * sin(.pi * t)
        return CGVector(dx: from.dx + (end.dx - from.dx) * t, dy: from.dy + (end.dy - from.dy) * t + lift)
    }
}

struct LAAParcelSticker: Identifiable {
    enum Art: Equatable { case landmark(String), staff(LAAStaff) }
    let art: Art
    /// Centre, as shares of the screen; size in points; tilt in degrees.
    let x, y, size, degrees: CGFloat
    var id: String { switch art { case .landmark(let name): name; case .staff(let staff): staff.rawValue } }

    static let all: [LAAParcelSticker] = [
        .init(art: .landmark("eiffel"), x: 0.22, y: 0.175, size: 112, degrees: -8),
        .init(art: .staff(.monet), x: 0.70, y: 0.150, size: 104, degrees: 7),
        .init(art: .landmark("taj-mahal"), x: 0.49, y: 0.315, size: 108, degrees: -3),
        .init(art: .staff(.reviewer), x: 0.15, y: 0.400, size: 84, degrees: 9),
        .init(art: .landmark("windmill"), x: 0.85, y: 0.385, size: 100, degrees: 6),
        .init(art: .staff(.design), x: 0.24, y: 0.665, size: 98, degrees: -6),
        .init(art: .landmark("colosseum"), x: 0.70, y: 0.660, size: 112, degrees: 5),
        .init(art: .landmark("giza"), x: 0.23, y: 0.845, size: 108, degrees: 4),
        .init(art: .landmark("elizabeth-tower"), x: 0.51, y: 0.800, size: 110, degrees: -5),
        .init(art: .staff(.cto), x: 0.81, y: 0.850, size: 96, degrees: 8),
    ]
}

/// One moment of the opening. `opened` counts seconds from the moment the strip is off.
struct LAAParcelFrame: View {
    let pull: CGVector
    let opened: Double?
    let staff: [LAAStaff: Image]
    var kraft = Image("LAAParcelKraft")
    var landmark: (String) -> Image = { Image("LAAParcel-\($0)") }

    private typealias Time = LAAParcelTiming
    private static let ink = LAAColorValues.color(LAAColorValues.burstRimLightHex)
    private static let ivory = Color(laa: LAAThemeSets.laa.light.bg)

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let tape = LAAParcelTape(size: size, pull: LAAParcelTape.limited(pull))
            let time = (opened ?? 0) - Time.pause
            let upper = Time.inOut(time / Time.upper), lower = Time.inOut((time - Time.lowerDelay) / Time.lower)
            ZStack {
                half(size: size, band: tape.band, upper: true, fold: upper)
                half(size: size, band: tape.band, upper: false, fold: lower)
                if opened == nil {
                    remaining(tape, size: size)
                    if tape.crease > 1 { loose(tape) }
                }
            }
            .frame(width: size.width, height: size.height)
        }
        .clipped()
    }

    private func paper(_ size: CGSize) -> some View {
        kraft.resizable(resizingMode: .tile).frame(width: size.width, height: size.height)
    }

    /// Half of the lid, hinged on the screen's edge.
    private func half(size: CGSize, band: CGRect, upper: Bool, fold: Double) -> some View {
        let edge = LAAParcelHalf(band: band, upper: upper)
        return ZStack {
            paper(size)
            if upper {
                Text(verbatim: "Hortensia")
                    .font(.custom("Georgia", size: 17))
                    .foregroundStyle(Self.ink.opacity(0.72))
                    .position(x: 62, y: 84)
            }
            ForEach(LAAParcelSticker.all.filter { ($0.y < LAAParcelTape.bandCentre) == upper }) { item in
                sticker(item).position(x: item.x * size.width, y: item.y * size.height)
            }
            edge.stroke(Self.ink.opacity(0.34), lineWidth: 0.75)
            Self.ink.opacity(0.5 * fold)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(edge)
        .rotation3DEffect(.degrees((upper ? -86 : 86) * fold), axis: (1, 0, 0), anchor: upper ? .top : .bottom, perspective: 0.35)
        .opacity(fold < 1 ? 1 : 0)
    }

    @ViewBuilder private func sticker(_ item: LAAParcelSticker) -> some View {
        Group {
            switch item.art {
            case .landmark(let name): landmark(name).resizable().scaledToFit()
            case .staff(let person):
                if let image = staff[person] {
                    image.resizable().scaledToFit().transition(.scale(scale: 1.18).combined(with: .opacity))
                }
            }
        }
        .frame(width: item.size, height: item.size)
        .rotationEffect(.degrees(item.degrees))
    }

    private func remaining(_ tape: LAAParcelTape, size: CGSize) -> some View {
        let stuck = tape.stuck
        return ZStack {
            paper(size)
            HStack(spacing: LAASpace.s8) {
                Circle().strokeBorder(Self.ink, lineWidth: LAAStroke.ruleStrong).frame(width: 9, height: 9)
                Text(verbatim: "Pull to open").font(.system(size: LAACanvas.iphone.small, weight: .medium))
            }
            .foregroundStyle(Self.ink.opacity(0.86))
            .fixedSize()
            .position(x: 84, y: tape.band.midY)
        }
        .frame(width: size.width, height: size.height)
        .mask { stuck }
        .overlay { stuck.stroke(Self.ink.opacity(0.34), lineWidth: 0.75) }
    }

    private func loose(_ tape: LAAParcelTape) -> some View {
        let flap = tape.flap
        let from = tape.creasePoint, way = tape.direction
        let bend = min(34, tape.crease * 0.9)
        return Canvas { context, _ in
            context.drawLayer { shadow in
                shadow.addFilter(.blur(radius: 7))
                shadow.fill(flap.offsetBy(dx: 9, dy: 7), with: .color(Self.ink.opacity(0.42)))
            }
            context.fill(flap, with: .color(Self.ivory))
            // The paper turns towards the light over the first few points past the crease.
            context.fill(flap, with: .linearGradient(
                Gradient(stops: [
                    .init(color: Self.ink.opacity(0.44), location: 0),
                    .init(color: Self.ink.opacity(0.17), location: 0.22),
                    .init(color: Self.ink.opacity(0.02), location: 0.55),
                    .init(color: Self.ink.opacity(0.07), location: 0.78),
                    .init(color: .clear, location: 1),
                ]),
                startPoint: from, endPoint: CGPoint(x: from.x + way.dx * bend, y: from.y + way.dy * bend)))
        }
    }
}

/// The lid above or below the band, with the teeth the strip left behind.
struct LAAParcelHalf: Shape {
    let band: CGRect
    let upper: Bool

    func path(in rect: CGRect) -> Path {
        Path { path in
            if upper {
                path.addLines([CGPoint(x: 0, y: -2), CGPoint(x: rect.width, y: -2)]
                    + LAAParcelTape.edge(y: band.minY, width: rect.width, tooth: 4).reversed())
            } else {
                path.addLines(LAAParcelTape.edge(y: band.maxY, width: rect.width, tooth: -4)
                    + [CGPoint(x: rect.width, y: rect.height + 2), CGPoint(x: 0, y: rect.height + 2)])
            }
            path.closeSubpath()
        }
    }
}

#if canImport(UIKit)
/// Cold launch only, once per process, and only when nothing else wants the screen
/// (`LAAStaffRiseModel.eligible`, the rule the first opening set). The app is live underneath: it
/// loads while the parcel is closed and takes touches from the moment the strip comes off.
struct LAAParcelLaunch: View {
    let interrupted: Bool
    @Binding var dismissed: Bool

    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.laaForceReduceTransparency) private var forceReduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var staff: [LAAStaff: Image] = [:]
    @State private var act = Act.resting(since: Date())
    @State private var notch = 0
    @State private var opened = false

    private enum Act: Equatable {
        case resting(since: Date)
        case pulling(CGVector)
        case returning(CGVector, since: Date)
        case tearing(CGVector, since: Date)
    }

    private var allowed: Bool {
        LAAStaffRiseModel.eligible(
            phone: UIDevice.current.userInterfaceIdiom == .phone, interrupted: interrupted,
            voiceOver: voiceOver || UIAccessibility.isVoiceOverRunning,
            reduceMotion: reduceMotion || forceReduceMotion,
            reduceTransparency: reduceTransparency || forceReduceTransparency,
            increaseContrast: contrast == .increased, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    }

    private var isTearing: Bool { if case .tearing = act { true } else { false } }
    private var isPulling: Bool { if case .pulling = act { true } else { false } }

    var body: some View {
        GeometryReader { proxy in
            if !dismissed, allowed {
                TimelineView(.animation(paused: isPulling)) { context in
                    let moment = moment(at: context.date, width: proxy.size.width)
                    LAAParcelFrame(pull: moment.pull, opened: moment.opened, staff: staff)
                }
                .contentShape(Rectangle())
                .gesture(drag(width: proxy.size.width))
                .onTapGesture { tear(from: .zero) }
                .allowsHitTesting(!isTearing)
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits([.isButton, .isModal])
                .accessibilityLabel(Text(verbatim: "Enter Hortensia"))
                .accessibilityIdentifier("laa.parcel.enter")
                .accessibilityAction { tear(from: .zero) }
            }
        }
        .ignoresSafeArea()
        .statusBarHidden(false)
        .onChange(of: allowed, initial: true) { _, allowed in if !allowed { dismissed = true } }
        .onChange(of: phase) { _, phase in if phase == .background { dismissed = true } }
        .onOpenURL { _ in dismissed = true }
        .task {
            let people = LAAParcelSticker.all.compactMap { item -> LAAStaff? in
                if case .staff(let person) = item.art { person } else { nil }
            }
            let cut = await Task.detached(priority: .userInitiated) {
                people.compactMap { person -> (LAAStaff, CGImage)? in
                    guard let url = StaffAssetResolver.bundled.resolve(profile: "laa-" + person.rawValue).avatar,
                          let image = LAAStaffRiseArt.sticker(url) else { return nil }
                    return (person, image)
                }
            }.value
            withAnimation(LAAGlassMotion.spring(.snappy, reduceMotion: false)) {
                staff = Dictionary(uniqueKeysWithValues: cut.map { ($0.0, Image(decorative: $0.1, scale: 3)) })
            }
        }
        .task(id: isTearing) {
            guard isTearing else { return }
            try? await Task.sleep(for: .seconds(LAAParcelTiming.tear))
            guard !Task.isCancelled else { return }
            UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.7)
            try? await Task.sleep(for: .seconds(LAAParcelTiming.open + 0.02))
            dismissed = true
        }
        .sensoryFeedback(.selection, trigger: notch)
    }

    private func moment(at date: Date, width: CGFloat) -> (pull: CGVector, opened: Double?) {
        switch act {
        case .resting(let since):
            return (LAAParcelTiming.hint(at: date.timeIntervalSince(since)), nil)
        case .pulling(let pull):
            return (pull, nil)
        case .returning(let pull, let since):
            let left = CGFloat(1 - LAAParcelTiming.inOut(date.timeIntervalSince(since) / 0.32))
            return (CGVector(dx: pull.dx * left, dy: pull.dy * left), nil)
        case .tearing(let pull, let since):
            let elapsed = date.timeIntervalSince(since)
            return (LAAParcelTiming.tearing(from: pull, width: width, at: elapsed),
                    elapsed < LAAParcelTiming.tear ? nil : elapsed - LAAParcelTiming.tear)
        }
    }

    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                guard !isTearing else { return }
                let pull = LAAParcelTape.limited(CGVector(dx: value.translation.width + 12, dy: value.translation.height))
                act = .pulling(pull)
                let torn = LAAParcelTape(size: CGSize(width: width, height: 1), pull: pull).torn
                // One tick for every tooth the crease passes.
                let passed = Int(torn / LAAParcelTape.notch)
                if passed != notch { notch = passed }
                if torn > width * 0.62 { tear(from: pull) }
            }
            .onEnded { value in
                guard case .pulling(let pull) = act else { return }
                let torn = LAAParcelTape(size: CGSize(width: width, height: 1), pull: pull).torn
                let flicked = value.velocity.width > 500 && torn > 16
                if flicked || torn > width * LAAParcelTiming.commit { tear(from: pull) } else {
                    let since = Date()
                    act = .returning(pull, since: since)
                    Task {
                        try? await Task.sleep(for: .seconds(0.34))
                        if act == .returning(pull, since: since) { act = .resting(since: Date()) }
                    }
                }
            }
    }

    private func tear(from pull: CGVector) {
        guard !isTearing else { return }
        act = .tearing(pull, since: Date())
    }
}
#endif
#endif
