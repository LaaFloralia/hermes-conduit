#if LAA_BUILD
import LAAKit
import SwiftUI

// MARK: - The sleeves behind the player
//
// Reference: ozzyx.xyz/craft#nowplaying, read frame by frame. One narrow player stands still; every
// other sleeve hangs behind it on a roof-shaped line that runs off both sides. Skipping moves the
// whole line by one place, and the player's own cover dissolves as its sleeve passes behind.

/// Where a sleeve hangs, `slot` places from the player (`0` = behind it, fractions while moving).
struct LAABGMSleevePlace: Equatable {
    static let pitch: CGFloat = 68
    /// Extra step from the player to its first neighbour, so that one still shows beside it.
    static let clearance: CGFloat = 64
    static let slope: Double = 26
    static let bend: CGFloat = 0.55

    let x: CGFloat
    let y: CGFloat
    let degrees: Double
    let opacity: Double

    init(slot: CGFloat) {
        x = Self.pitch * slot + Self.clearance * tanh(1.5 * slot)
        // The line's own tangent: `y` is the integral of the slope, so no sleeve ever looks pinned on.
        degrees = Self.slope * Double(tanh(Self.bend * slot))
        y = Self.pitch * CGFloat(Self.slope * .pi / 180) / Self.bend * log(cosh(Self.bend * slot))
        opacity = Double(min(1, max(0, 1 - (abs(slot) - 1.6) / 2.8)))
    }
}

/// Animates one number, the line's position, instead of each tile: every sleeve then follows the
/// curve between two places rather than cutting straight across.
struct LAABGMSleeveRibbon: View, Animatable {
    let items: [LAABGMDeckItem]
    /// Unbounded, in sleeves. Whole numbers are rest positions.
    var position: CGFloat
    let still: Bool
    let onSelect: (Int) -> Void
    @Environment(\.laaPalette) private var palette

    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    static let tile: CGFloat = 68
    private static let reach = 4

    static func index(slot: Int, count: Int) -> Int { ((slot % count) + count) % count }

    /// The shorter way round, so that stepping past the last sleeve goes on to the first.
    static func steps(from: Int, to: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let forward = index(slot: to - from, count: count)
        return forward * 2 > count ? forward - count : forward
    }

    var body: some View {
        let nearest = Int(position.rounded())
        // With only a few sleeves the line ends instead of repeating the same cover side by side.
        let reach = min(Self.reach, items.count - 1)
        ZStack {
            if reach > 0 {
                ForEach((nearest - reach)...(nearest + reach), id: \.self) { slot in
                    let place = LAABGMSleevePlace(slot: CGFloat(slot) - position)
                    let index = Self.index(slot: slot, count: items.count)
                    let edge = RoundedRectangle(cornerRadius: LAARadius.small, style: .continuous)
                    LAABGMSleeveArtwork(seed: items[index].motifSeed)
                        .equatable()
                        .frame(width: Self.tile, height: Self.tile)
                        .clipShape(edge)
                        .overlay { edge.strokeBorder(palette.rule, lineWidth: LAAStroke.rule) }
                        .contentShape(Rectangle())
                        .onTapGesture { onSelect(index) }
                        .rotationEffect(.degrees(still ? 0 : place.degrees))
                        .offset(x: place.x, y: still ? 0 : place.y)
                        .opacity(place.opacity)
                        .zIndex(-Double(abs(CGFloat(slot) - position)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Sleeve artwork

/// A flat printed cover in LAA's own colours: a flower, a rising sun, a pair of leaves or crossing
/// rings, chosen by the track. No gradients, no photographs to license, legible at 68 points.
struct LAABGMSleeveArtwork: View, Equatable {
    let seed: UInt64

    private struct Print { let ground, first, second, detail: Color }

    private static let prints: [Print] = {
        let light = LAAThemeSets.laa.light, dark = LAAThemeSets.laa.dark
        let ivory = Color(laa: light.bg), teal = Color(laa: light.accentFill), plum = Color(laa: light.second)
        let mist = Color(laa: light.wash), night = Color(laa: dark.surface), mint = Color(laa: dark.accent)
        let rose = Color(laa: dark.second), ink = Color(laa: light.text)
        return [
            Print(ground: teal, first: ivory, second: mint, detail: plum),
            Print(ground: ivory, first: plum, second: teal, detail: ink),
            Print(ground: plum, first: rose, second: ivory, detail: teal),
            Print(ground: mint, first: teal, second: ivory, detail: plum),
            Print(ground: mist, first: teal, second: rose, detail: plum),
            Print(ground: night, first: rose, second: mint, detail: ivory),
        ]
    }()

    /// Ground, first, second and detail of the cover this seed prints.
    static func colours(seed: UInt64) -> [Color] {
        let print = prints[Int(seed % UInt64(prints.count))]
        return [print.ground, print.first, print.second, print.detail]
    }

    var body: some View {
        let print = Self.prints[Int(seed % UInt64(Self.prints.count))]
        let motif = Int((seed >> 8) % 4)
        let turn = Double((seed >> 16) % 360)
        Canvas { context, size in
            let side = min(size.width, size.height)
            let centre = CGPoint(x: size.width / 2, y: size.height / 2)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(print.ground))
            func disc(_ point: CGPoint, _ radius: CGFloat) -> Path {
                Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius))
            }
            func leaf(length: CGFloat, width: CGFloat) -> Path {
                var path = Path()
                path.move(to: .zero)
                path.addCurve(to: CGPoint(x: 0, y: -length), control1: CGPoint(x: width, y: -length * 0.25),
                              control2: CGPoint(x: width * 0.8, y: -length * 0.8))
                path.addCurve(to: .zero, control1: CGPoint(x: -width * 0.8, y: -length * 0.8),
                              control2: CGPoint(x: -width, y: -length * 0.25))
                return path
            }
            func placed(_ path: Path, at point: CGPoint, degrees: Double) -> Path {
                path.applying(CGAffineTransform(translationX: point.x, y: point.y).rotated(by: degrees * .pi / 180))
            }
            switch motif {
            case 0:
                let count = 5 + Int((seed >> 24) % 4)
                for ring in 0..<2 {
                    let petal = leaf(length: side * (ring == 0 ? 0.43 : 0.27), width: side * (ring == 0 ? 0.15 : 0.10))
                    for index in 0..<count {
                        let angle = turn + 360 * (Double(index) + (ring == 0 ? 0 : 0.5)) / Double(count)
                        context.fill(placed(petal, at: centre, degrees: angle), with: .color(ring == 0 ? print.first : print.second))
                    }
                }
                context.fill(disc(centre, side * 0.075), with: .color(print.detail))
            case 1:
                let low = CGPoint(x: size.width / 2, y: size.height * 0.80)
                for (index, radius) in [0.56, 0.43, 0.30, 0.17].enumerated() {
                    let color = index == 3 ? print.detail : (index.isMultiple(of: 2) ? print.first : print.second)
                    var arc = Path()
                    arc.addArc(center: low, radius: side * radius, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
                    arc.closeSubpath()
                    context.fill(arc, with: .color(color))
                }
                context.fill(Path(CGRect(x: 0, y: low.y, width: size.width, height: side * 0.025)), with: .color(print.detail))
            case 2:
                let foot = CGPoint(x: size.width * 0.5, y: size.height * 0.90)
                for index in 0..<3 {
                    let node = CGPoint(x: foot.x, y: foot.y - side * (0.08 + 0.22 * CGFloat(index)))
                    let size = 1 - 0.18 * CGFloat(index)
                    let shape = leaf(length: side * 0.36 * size, width: side * 0.13 * size)
                    context.fill(placed(shape, at: node, degrees: -52), with: .color(print.first))
                    context.fill(placed(shape, at: node, degrees: 52), with: .color(print.second))
                }
                var stem = Path()
                stem.move(to: foot)
                stem.addLine(to: CGPoint(x: foot.x, y: size.height * 0.20))
                context.stroke(stem, with: .color(print.detail), style: StrokeStyle(lineWidth: side * 0.022, lineCap: .round))
                context.fill(disc(CGPoint(x: foot.x, y: size.height * 0.19), side * 0.065), with: .color(print.detail))
            default:
                let radius = side * 0.25
                for index in 0..<3 {
                    let angle = (turn + 120 * Double(index)) * .pi / 180
                    let point = CGPoint(x: centre.x + cos(angle) * radius * 0.62, y: centre.y + sin(angle) * radius * 0.62)
                    context.stroke(disc(point, radius), with: .color(index == 0 ? print.first : (index == 1 ? print.second : print.detail)),
                                   style: StrokeStyle(lineWidth: side * 0.07))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
#endif
