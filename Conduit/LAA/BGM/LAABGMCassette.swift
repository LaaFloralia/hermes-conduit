#if LAA_BUILD
import LAAKit
import SwiftUI

// MARK: - Reels

/// The two spools. Speed eases towards what is asked of it, so the reels spin up, coast to a stop and whir when
/// the tape is wound; a fuller spool turns more slowly, as on a real tape.
final class LAABGMReels {
    /// Points of tape a second at play speed (about half a turn a second on a half-full spool).
    static let tapeSpeed = 52.0
    static let hub = 13.0
    static let full = 33.0

    private(set) var left = 0.0
    private(set) var right = 0.0
    private(set) var speed = 0.0
    private var last: Date?

    /// Spool radii at `progress` through the tape: the wound area is what is conserved, not the radius.
    static func radii(progress: Double) -> (left: Double, right: Double) {
        let p = min(1, max(0, progress)), area = full * full - hub * hub
        return ((hub * hub + (1 - p) * area).squareRoot(), (hub * hub + p * area).squareRoot())
    }

    func advance(to date: Date, target: Double, progress: Double) {
        defer { last = date }
        guard let last else { return }
        let step = min(max(date.timeIntervalSince(last), 0), 1.0 / 15)
        speed += (target - speed) * (1 - exp(-step / (abs(target) > abs(speed) ? 0.14 : 0.24)))
        let tape = speed * Self.tapeSpeed * step
        let radii = Self.radii(progress: progress)
        left += tape / radii.left
        right += tape / radii.right
    }
}

// MARK: - Cassette

/// LAA's cassette: ivory shell, a label striped in the colours of the track's cover, hydrangea florets for spools.
/// Drawn in a 248 × 156 box; `size.width` scales it.
struct LAABGMCassette: View {
    static let box = CGSize(width: 248, height: 156)

    let item: LAABGMDeckItem
    let leftAngle: Double
    let rightAngle: Double
    let progress: Double

    var body: some View {
        ZStack {
            Shell(item: item).equatable()
            spools
        }
        .frame(width: Self.box.width, height: Self.box.height)
        .accessibilityHidden(true)
    }

    private static let light = LAAThemeSets.laa.light
    private static let dark = LAAThemeSets.laa.dark
    /// Two sights through the label: the tape's window, and in it the two hubs.
    private static let window = CGRect(x: 48, y: 56, width: 152, height: 46)
    private static let hubs = (left: CGPoint(x: 77, y: 79), right: CGPoint(x: 171, y: 79))

    private var spools: some View {
        Canvas { context, _ in
            let radii = LAABGMReels.radii(progress: progress)
            let tape = Color(laa: Self.light.second.mixed(with: Self.light.text, 0.62))
            let grooves = Color(laa: Self.light.second.mixed(with: Self.light.text, 0.38))
            let paper = Color(laa: Self.light.bg)
            var glass = context
            glass.clip(to: Path(roundedRect: Self.window, cornerRadius: 23, style: .continuous))
            for (centre, radius) in [(Self.hubs.left, radii.left), (Self.hubs.right, radii.right)] {
                glass.fill(Self.disc(centre, radius), with: .color(tape))
                for ring in stride(from: LAABGMReels.hub + 4, to: radius - 1, by: 4) {
                    glass.stroke(Self.disc(centre, ring), with: .color(grooves), lineWidth: 0.5)
                }
            }
            for (centre, angle, petals) in [(Self.hubs.left, leftAngle, (Self.light.second, LAAFloraData.light.dew)),
                                            (Self.hubs.right, rightAngle, (Self.light.accent, LAAFloraData.light.dew))] {
                context.fill(Self.disc(centre, LAABGMReels.hub), with: .color(paper))
                for index in 0..<6 {
                    // Both spools turn the way the tape runs: anticlockwise.
                    let turn = CGAffineTransform(translationX: centre.x, y: centre.y).rotated(by: -angle + Double(index) * .pi / 3)
                    context.fill(Self.petal.applying(turn), with: .color(Color(laa: index.isMultiple(of: 2) ? petals.0 : petals.1)))
                }
                context.fill(Self.disc(centre, 2.6), with: .color(Color(laa: LAAFloraData.light.pollen)))
            }
        }
    }

    private static let petal: Path = {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: -1.5))
        path.addCurve(to: CGPoint(x: 0, y: -11.4), control1: CGPoint(x: 5.6, y: -3.6), control2: CGPoint(x: 5.8, y: -10.2))
        path.addCurve(to: CGPoint(x: 0, y: -1.5), control1: CGPoint(x: -5.8, y: -10.2), control2: CGPoint(x: -5.6, y: -3.6))
        return path
    }()

    private static func disc(_ centre: CGPoint, _ radius: Double) -> Path {
        Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius))
    }

    /// Everything that does not move.
    private struct Shell: View, Equatable {
        let item: LAABGMDeckItem

        private var stripes: some View {
            let print = LAABGMSleeveArtwork.colours(seed: item.motifSeed)
            return Canvas { context, size in
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(print[0]))
                // The label's origin is (14, 11) in the shell.
                let window = LAABGMCassette.window.offsetBy(dx: -14, dy: -11)
                for (index, colour) in print.dropFirst().enumerated() {
                    let out = 4.5 + Double(index) * 6
                    context.stroke(Path(roundedRect: window.insetBy(dx: -out, dy: -out), cornerRadius: 23 + out, style: .continuous),
                                   with: .color(colour), lineWidth: 6.2)
                }
            }
        }

        var body: some View {
            let light = LAABGMCassette.light, dark = LAABGMCassette.dark
            let shell = RoundedRectangle(cornerRadius: 11, style: .continuous)
            let label = RoundedRectangle(cornerRadius: 7, style: .continuous)
            ZStack(alignment: .topLeading) {
                shell.fill(Color(laa: light.wash))
                // The printed label: stripes running round the window, a strip of paper to write on.
                ZStack(alignment: .top) {
                    stripes
                    HStack(spacing: LAASpace.s8) {
                        Text(verbatim: "A").font(.system(size: 13, weight: .semibold, design: .serif))
                            .foregroundStyle(Color(laa: light.second))
                        Text(verbatim: item.title).font(.system(size: 13, weight: .medium, design: .serif)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Color(laa: light.text))
                    .padding(.horizontal, LAASpace.s12)
                    .frame(height: 32)
                    .background(Color(laa: light.surface))
                    .overlay(alignment: .bottom) { Rectangle().fill(Color(laa: light.rule)).frame(height: LAAStroke.rule) }
                }
                .frame(width: 220, height: 102)
                .clipShape(label)
                .offset(x: 14, y: 11)
                RoundedRectangle(cornerRadius: 23, style: .continuous).fill(Color(laa: dark.bg))
                    .frame(width: LAABGMCassette.window.width, height: LAABGMCassette.window.height)
                    .offset(x: LAABGMCassette.window.minX, y: LAABGMCassette.window.minY)
                Canvas { context, size in
                    let line = Color(laa: light.textMuted.mixed(with: light.wash, 0.45))
                    var foot = Path()
                    foot.move(to: CGPoint(x: 52, y: size.height))
                    foot.addLine(to: CGPoint(x: 60, y: 124))
                    foot.addLine(to: CGPoint(x: 188, y: 124))
                    foot.addLine(to: CGPoint(x: 196, y: size.height))
                    context.stroke(foot, with: .color(line), style: StrokeStyle(lineWidth: 1, lineJoin: .round))
                    for x in [84.0, 164] { context.fill(LAABGMCassette.disc(CGPoint(x: x, y: 142), 4.2), with: .color(Color(laa: dark.bg))) }
                    for x in [106.0, 142] { context.fill(LAABGMCassette.disc(CGPoint(x: x, y: 144), 2.6), with: .color(Color(laa: dark.bg))) }
                    for (x, y) in [(8.0, 8.0), (240, 8), (8, 148), (240, 148)] {
                        context.stroke(LAABGMCassette.disc(CGPoint(x: x, y: y), 2.4), with: .color(line), lineWidth: 1)
                        context.stroke(Path { $0.move(to: CGPoint(x: x - 1.5, y: y)); $0.addLine(to: CGPoint(x: x + 1.5, y: y)) }, with: .color(line), lineWidth: 0.8)
                    }
                }
                shell.strokeBorder(Color(laa: light.rule), lineWidth: 1)
            }
        }
    }
}

// MARK: - Bay

/// The deck's well: a cassette drops in, the head comes up to the tape when it plays, and skipping throws the
/// cassette out to one side and seats the next one from the other.
struct LAABGMCassetteBay: View {
    let item: LAABGMDeckItem?
    let state: LAABGMState
    /// 0...1 through the track; a live stream has no end and stands at the middle of the tape.
    let progress: Double
    /// +1 when the last change went forward, -1 when it went back.
    var direction = 1
    /// Whether anything may move now (visible, in front, no Reduce Motion).
    let animates: Bool
    let reduceMotion: Bool
    let width: CGFloat

    @State private var reels = LAABGMReels()
    @State private var winding = 0.0
    @State private var coasting = false
    @State private var seated = false

    private var scale: CGFloat { (width - 2 * LAASpace.s12) / LAABGMCassette.box.width }
    static func height(width: CGFloat) -> CGFloat {
        (width - 2 * LAASpace.s12) / LAABGMCassette.box.width * LAABGMCassette.box.height + LAASpace.s12 + LAASpace.s16
    }

    private var playing: Bool { state == .playing }
    private var target: Double { winding != 0 ? winding : (playing ? 1 : 0) }
    private var place: Double { item?.isLiveStream == true ? 0.5 : progress }

    var body: some View {
        let dark = LAAThemeSets.laa.dark
        let well = RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
        ZStack(alignment: .top) {
            well.fill(Color(laa: dark.bg.mixed(with: LAARGB(0x000000), 0.35)))
            head(dark).frame(maxHeight: .infinity, alignment: .bottom)
            if seated || reduceMotion, let item {
                TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !animates || !(playing || coasting || winding != 0))) { timeline in
                    let _ = reels.advance(to: timeline.date, target: animates ? target : 0, progress: place)
                    LAABGMCassette(item: item, leftAngle: reels.left, rightAngle: reels.right, progress: place)
                }
                .scaleEffect(scale)
                .frame(width: LAABGMCassette.box.width * scale, height: LAABGMCassette.box.height * scale)
                .shadow(color: .black.opacity(0.28), radius: 5, y: 3)
                .padding(.top, LAASpace.s12)
                .id(item.id)
                .transition(reduceMotion ? .opacity : .asymmetric(
                    insertion: .modifier(active: LAABGMCassetteSeat(side: seated && winding != 0 ? Double(direction) : 0, drop: 1), identity: LAABGMCassetteSeat(side: 0, drop: 0)),
                    removal: .modifier(active: LAABGMCassetteSeat(side: -Double(direction), drop: 0.35), identity: LAABGMCassetteSeat(side: 0, drop: 0))))
            }
            // The door's glass.
            LinearGradient(stops: [.init(color: .white.opacity(0.10), location: 0), .init(color: .white.opacity(0.02), location: 0.34),
                                   .init(color: .clear, location: 0.35)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .allowsHitTesting(false)
        }
        .frame(width: width, height: Self.height(width: width))
        .clipShape(well)
        .overlay { well.strokeBorder(Color(laa: dark.rule), lineWidth: LAAStroke.rule).allowsHitTesting(false) }
        .animation(reduceMotion ? .easeInOut(duration: LAAMotionToken.quick) : .spring(response: 0.44, dampingFraction: 0.78), value: item?.id)
        .onAppear {
            guard !seated else { return }
            withAnimation(reduceMotion ? nil : .spring(response: 0.46, dampingFraction: 0.72).delay(0.06)) { seated = true }
        }
        .onChange(of: playing) { _, _ in coast() }
        .onChange(of: item?.id) { _, _ in wind() }
        .accessibilityHidden(true)
    }

    /// Head and pinch rollers: down at rest, against the tape while it plays.
    private func head(_ dark: LAAThemeColors) -> some View {
        HStack(alignment: .bottom, spacing: LAASpace.s12) {
            Circle().fill(Color(laa: dark.textMuted)).frame(width: 9, height: 9)
            RoundedRectangle(cornerRadius: 2, style: .continuous).fill(Color(laa: LAAFloraData.dark.pollen)).frame(width: 30, height: 12)
            Circle().fill(Color(laa: dark.textMuted)).frame(width: 9, height: 9)
        }
        .offset(y: playing ? -3 : 9)
        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.7), value: playing)
    }

    /// Keeps drawing while the reels come to rest.
    private func coast() {
        coasting = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.1))
            coasting = false
        }
    }

    private func wind() {
        guard !reduceMotion else { return }
        winding = 8 * Double(direction)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(0.42))
            winding = 0
            coast()
        }
    }
}

private struct LAABGMCassetteSeat: ViewModifier {
    /// -1...1 across the deck; 0 with `drop` 1 is above the well.
    let side: Double
    let drop: Double

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(side == 0 ? 34 * drop : 0), axis: (x: 1, y: 0, z: 0), anchor: .bottom, perspective: 0.5)
            .rotationEffect(.degrees(side * 7))
            .offset(x: side * 300, y: side == 0 ? -190 * drop : -14 * drop)
    }
}
#endif
