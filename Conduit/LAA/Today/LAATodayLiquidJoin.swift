#if LAA_BUILD
import LAAKit
import Observation
import SwiftUI

// MARK: - The join between Today › Day's two sheets
//
// Reference: @deslinz_ 2132815436857454790, read frame by frame. Two light sheets (the week above,
// the hours below) face each other across a dark ground. As the lower one rises, both facing edges
// swell at the middle, touch there first, and the ground is left as two rounded lobes that draw
// back to the screen's edges and close. Only then is it one page.

/// The scroll distance the two sheets need to meet, shared by the ground, the hours and the snap.
@MainActor
@Observable
final class LAATodayLiquidJoinState {
    /// `0` = apart, `1` = one page. Follows the finger; read only by the views that move.
    private(set) var progress: CGFloat = 0
    /// There is a next event, so there is ground between the sheets to close.
    private(set) var open = false
    /// Length added under the last hour, so that the sheets can meet from wherever the hours stood.
    private(set) var room: CGFloat = 0
    @ObservationIgnored let anchor = LAATodayLiquidJoinAnchor()
    @ObservationIgnored private var handled = false

    func reset() {
        handled = false
        anchor.offset = nil
        progress = 0
        room = 0
    }

    /// The next event came or went. The hours start again from where they are.
    func opened(_ now: Bool) {
        guard now != open else { return }
        open = now
        reset()
    }

    /// A finger (or a pointer) has the hours. Until then the timeline is only finding its first hour,
    /// and wherever that is, is where the sheets are apart. `left` is what could still be scrolled:
    /// closing the ground takes one travel for the finger and one for the taller view of the hours.
    func taken(left: CGFloat) {
        guard open, !handled else { return }
        handled = true
        let travel = LAATodayLiquidJoin.travel
        room = travel + min(travel, max(0, travel - left))
    }

    func scrolled(to offset: CGFloat) {
        guard open, handled, let baseline = anchor.offset else {
            anchor.offset = offset
            return
        }
        let next = min(1, max(0, (offset - baseline) / LAATodayLiquidJoin.travel))
        if next != progress { progress = next }
    }
}

/// Where the hours stood when they were taken. The snap reads it as it is then, not as it was when
/// the view was last built.
final class LAATodayLiquidJoinAnchor {
    var offset: CGFloat?
}

enum LAATodayLiquidJoin {
    static let corner: CGFloat = LAASpace.s24
    static let gap: CGFloat = 104
    static let travel: CGFloat = corner + gap

    /// The frames of the reference as fractions of the travel: edges start to swell, meet, and part
    /// from the middle until only the outer corners are left.
    static let swell: CGFloat = 0.20
    static let touch: CGFloat = 0.50
    static let parted: CGFloat = 0.95

    static func smooth(_ from: CGFloat, _ to: CGFloat, _ x: CGFloat) -> CGFloat {
        let t = min(1, max(0, (x - from) / (to - from)))
        return t * t * (3 - 2 * t)
    }

    static func height(_ progress: CGFloat) -> CGFloat { max(0, travel * (1 - progress)) }

    /// The sheets keep their corners until less than a corner's worth of ground is left.
    static func corner(_ progress: CGFloat) -> CGFloat { min(corner, height(progress) / 2) }

    /// Half the ground's thickness at `u` (`0` = where the sheets meet, `1` = the screen's edge), as
    /// a share of its thickness at the edge. One saddle: `√(m + (1 − m)·s)`. While `m > 0` the ground
    /// is a waist; at `0` the sheets touch in a point; below it the waist has parted into two lobes
    /// whose tips stay round.
    static func thickness(at u: CGFloat, progress: CGFloat) -> CGFloat {
        let s = slope(u)
        let parted = opening(progress)
        if parted > 0 {
            let start = slope(parted)
            guard s > start else { return 0 }
            return ((s - start) / (1 - start)).squareRoot()
        }
        let waist = 1 - smooth(swell, touch, progress)
        return (waist + (1 - waist) * s).squareRoot()
    }

    /// How far from the middle the ground has drawn back, `0` until the sheets touch.
    static func opening(_ progress: CGFloat) -> CGFloat {
        guard progress > touch else { return 0 }
        let t = min(1, (progress - touch) / (parted - touch))
        return min(0.999, t * (2 - t))
    }

    private static func slope(_ u: CGFloat) -> CGFloat {
        let v = 1 - min(1, u) * min(1, u)
        return 1 - v * v * v * v
    }
}

/// The ground that is still visible between the sheets. Its frame ends at the lower sheet's top
/// edge; the lower corners reach past it, over the hours.
struct LAATodayLiquidJoinShape: Shape {
    var progress: CGFloat
    var liquid = true
    /// The sheets meet a little left of centre, over the selected half of the week.
    var meeting: CGFloat = 0.47

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        typealias Join = LAATodayLiquidJoin
        let p = min(1, max(0, progress))
        let corner = Join.corner(p)
        let gap = rect.height - corner
        guard corner > 0.25, gap > 0.25, rect.width > 4 * corner else { return Path() }

        let half = gap / 2
        let middle = rect.minY + corner + half
        let centre = rect.width * meeting

        func edge(_ x: CGFloat) -> CGFloat {
            let fromSide = min(x, rect.width - x)
            guard fromSide < corner else { return 0 }
            let d = corner - fromSide
            return corner - (corner * corner - d * d).squareRoot()
        }
        func reach(_ x: CGFloat) -> CGFloat {
            let u = abs(x - centre) / (x < centre ? centre : rect.width - centre)
            return half * (liquid ? Join.thickness(at: u, progress: p) : 1) + edge(x)
        }
        func lobe(_ xs: [CGFloat], into path: inout Path) {
            path.move(to: CGPoint(x: rect.minX + xs[0], y: middle - reach(xs[0])))
            for x in xs.dropFirst() { path.addLine(to: CGPoint(x: rect.minX + x, y: middle - reach(x))) }
            for x in xs.reversed() { path.addLine(to: CGPoint(x: rect.minX + x, y: middle + reach(x))) }
            path.closeSubpath()
        }

        var path = Path()
        let steps = 56
        let open = liquid ? Join.opening(p) : 0
        if open == 0 {
            lobe((0...(2 * steps)).map { i in
                // Denser towards both sides, where the corners turn.
                let t = CGFloat(i) / CGFloat(2 * steps)
                return rect.width * (0.5 - 0.5 * cos(.pi * t))
            }, into: &path)
        } else {
            let left = max(corner, centre * (1 - open))
            let right = max(corner, (rect.width - centre) * (1 - open))
            // Cosine spacing again: the tip and the corner are the two places with curvature.
            let ease = (0...steps).map { 0.5 - 0.5 * cos(.pi * CGFloat($0) / CGFloat(steps)) }
            lobe(ease.map { $0 * left }, into: &path)
            lobe(ease.map { rect.width - $0 * right }, into: &path)
        }
        return path
    }
}

/// Lets the hours keep pace with the finger while the ground closes above them, and comes to rest
/// either apart or joined, never halfway.
struct LAATodayLiquidJoinSnap: ScrollTargetBehavior {
    let anchor: LAATodayLiquidJoinAnchor
    let active: Bool

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard active, let baseline = anchor.offset else { return }
        let travelled = target.rect.minY - baseline
        guard travelled > 0, travelled < LAATodayLiquidJoin.travel else { return }
        target.rect.origin.y = baseline + (travelled < LAATodayLiquidJoin.travel / 2 ? 0 : LAATodayLiquidJoin.travel)
    }
}

/// The band shrinks by what was scrolled, which already lifts the hours. Without this they would
/// travel at twice the finger's speed.
struct LAATodayLiquidJoinPace: ViewModifier {
    let state: LAATodayLiquidJoinState

    func body(content: Content) -> some View {
        content
            .offset(y: LAATodayLiquidJoin.travel * state.progress)
            .padding(.bottom, state.room)
    }
}

/// Reads the scroll so that nothing around it has to. A day with nothing left to come has no opening:
/// choosing it joins the sheets, and choosing a day with a next event parts them again.
struct LAATodayLiquidJoinBand: View {
    let join: LAATodayLiquidJoinState
    let candidate: (entry: LAATodayFocusEntry, isNow: Bool)?
    let now: Date
    let bleed: CGFloat
    let reduceMotion: Bool
    var doneCount: Int = 0
    var nextTitle: String? = nil
    let onSelect: (LAATodayFocusEntry) -> Void

    var body: some View {
        LAATodayLiquidFocusHeader(
            focus: candidate?.entry,
            isNow: candidate?.isNow ?? false,
            now: now,
            collapseProgress: candidate == nil ? 1 : join.progress,
            bleed: bleed,
            doneCount: doneCount,
            nextTitle: nextTitle,
            onSelectFocus: onSelect
        )
        .animation(LAAGlassMotion.spring(.week, reduceMotion: reduceMotion), value: candidate == nil)
        // The minute that ends the last event closes the ground here, so the hours hear it from here:
        // they glide with the band instead of keeping pace with ground that is gone.
        .onChange(of: candidate == nil, initial: true) { _, none in
            LAAGlassMotion.perform(.week, reduceMotion: reduceMotion) { join.opened(!none) }
        }
    }
}

// MARK: - Selected day: the tear-off tile

/// The tile under the selected day: a coloured weekday cap on a plain leaf, as in the reference.
/// Its two sides move on their own springs, so between days it stretches and gathers like a drop
/// instead of sliding as a block.
struct LAATodayDayTileShape: Shape {
    enum Part { case leaf, cap }
    var part: Part
    /// Column of the left and the right side.
    var leading: CGFloat
    var trailing: CGFloat
    var capHeight: CGFloat
    var spacing: CGFloat = LAASpace.s4
    var columns = 7

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(leading, trailing) }
        set { leading = newValue.first; trailing = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        let cell = (rect.width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        guard cell > 0 else { return Path() }
        let low = min(leading, trailing), high = max(leading, trailing)
        let x = rect.minX + low * (cell + spacing)
        let width = (high - low) * (cell + spacing) + cell
        // A drop keeps its volume: the wider it is pulled, the lower it lies.
        let thin = min(5, (high - low) * 3)
        let leaf = CGRect(x: x, y: rect.minY + thin, width: width, height: rect.height - 2 * thin)
        let radius = min(LAARadius.selection, leaf.height / 2)
        switch part {
        case .leaf:
            return Path(roundedRect: leaf, cornerRadius: radius, style: .continuous)
        case .cap:
            let cap = CGRect(x: leaf.minX, y: leaf.minY, width: leaf.width, height: max(0, capHeight - thin))
            return UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius, style: .continuous).path(in: cap)
        }
    }
}
#endif
