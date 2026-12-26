#if LAA_BUILD
import LAAKit
import SwiftUI

// The node and graph half of `component.roleFlow`, shared by Work › Sessions and Usage:
// a square tile with a number, a state mark and an icon, and its words below the tile.
// Sizes are design points; views multiply them by `LAAType.platformScale`.

enum LAAFlowMetrics {
    static let tile: CGFloat = 64
    /// Tile plus the two text lines below it.
    static let nodeHeight: CGFloat = 104
    static let rowGap: CGFloat = 16
    static let tileInset: CGFloat = 8
    static let iconSize: CGFloat = LAAIconSize.tab
    static let iconBottom: CGFloat = 10
    static let portraitSize: CGFloat = 56
    static let portraitDrop: CGFloat = 4
    static let markSize: CGFloat = 8
    /// Visible line between two rows of the large-text list.
    static let stackGap: CGFloat = 32

    /// Above this size the words no longer fit under a tile, so the flow becomes a list.
    static func stacks(_ size: DynamicTypeSize) -> Bool { size > .xLarge }
}

// MARK: - Graph geometry

/// Where a flow's nodes sit and how its lines run, for one width. Pure, so tests can read it.
struct LAAFlowPlan: Equatable, Sendable {
    struct Link: Equatable, Sendable {
        let from: Int
        let to: Int
        /// Corner points, starting and ending under the two tiles.
        let points: [CGPoint]
        let step: Int
    }

    let width: CGFloat
    let height: CGFloat
    /// Whole nodes (tile and text): the hit areas.
    let nodes: [CGRect]
    let tiles: [CGRect]
    let links: [Link]

    init(width: CGFloat, height: CGFloat, cell: CGFloat, centres: [CGPoint], scale: CGFloat,
         links: (_ tiles: [CGRect], _ overlap: CGFloat) -> [Link]) {
        let side = LAAFlowMetrics.tile * scale
        let tiles = centres.map { CGRect(x: $0.x - side / 2, y: $0.y - side / 2, width: side, height: side) }
        self.width = width
        self.height = height
        self.tiles = tiles
        nodes = centres.map {
            CGRect(x: $0.x - cell / 2, y: $0.y - side / 2, width: cell, height: LAAFlowMetrics.nodeHeight * scale)
        }
        self.links = links(tiles, LAADotLineLayer.overlap * scale)
    }

    func routes(scale: CGFloat) -> [LAADotLineRoute] {
        links.map {
            LAADotLineRoute(path: LAADotLineRoute.orthogonal($0.points, radius: LAARadius.medium * scale), step: $0.step)
        }
    }
}

private struct LAAFlowGraphLayout: Layout {
    let idealWidth: CGFloat
    let plan: @Sendable (CGFloat) -> LAAFlowPlan

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: idealWidth, height: 0)).width
        return CGSize(width: width, height: plan(width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, node) in zip(subviews, plan(bounds.width).nodes) {
            subview.place(
                at: CGPoint(x: bounds.minX + node.minX, y: bounds.minY + node.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(node.size)
            )
        }
    }
}

/// Places one subview per node and draws the lines behind them. The same subviews are kept
/// at every width, so their polling state survives a window resize.
struct LAAFlowGraph<Content: View>: View {
    let idealWidth: CGFloat
    let plan: @Sendable (CGFloat) -> LAAFlowPlan
    @ViewBuilder let content: () -> Content

    var body: some View {
        LAAFlowGraphLayout(idealWidth: idealWidth, plan: { [plan] in plan($0) }) { content() }
            .background {
                GeometryReader { proxy in
                    LAADotLineLayer(routes: plan(proxy.size.width).routes(scale: LAAType.platformScale))
                }
            }
    }
}

// MARK: - State mark

/// State as a shape first, colour second. A hollow circle always means "not read";
/// something that was read and is resting is a hollow square.
enum LAAFlowMark: Hashable, Sendable {
    case active
    case idle
    case attention
    case error
    case unread

    var color: Color {
        switch self {
        case .active: LAAColor.link
        case .idle, .unread: LAAColor.secondaryText
        case .attention: LAAColor.attention
        case .error: LAAColor.end
        }
    }
}

struct LAAFlowMarkView: View {
    let mark: LAAFlowMark
    var size: CGFloat = LAAFlowMetrics.markSize
    /// Overrides the state colour, for example on the teal tile.
    var color: Color? = nil

    var body: some View {
        let scale = LAAType.platformScale
        let ink = color ?? mark.color
        Group {
            switch mark {
            case .active: Circle().fill(ink)
            case .idle: Rectangle().strokeBorder(ink, lineWidth: LAAStroke.icon * scale)
            case .unread: Circle().strokeBorder(ink, lineWidth: LAAStroke.icon * scale)
            case .attention, .error: Triangle().fill(ink)
            }
        }
        .frame(width: size * scale, height: size * scale)
        .accessibilityHidden(true)
    }

    private struct Triangle: Shape {
        func path(in rect: CGRect) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.midX, y: rect.minY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                path.closeSubpath()
            }
        }
    }
}

// MARK: - Node

/// Which neighbours a row of the large-text list is joined to.
struct LAAFlowNodeStack: Equatable, Sendable {
    let joinsAbove: Bool
    let joinsBelow: Bool
}

/// The line between two rows of the large-text list, on the tiles' centre.
struct LAAFlowStackConnector: View {
    let step: Int

    var body: some View {
        LAADotLineConnector(axis: .vertical, length: LAAFlowMetrics.stackGap, step: step)
            .padding(.leading, (LAAFlowMetrics.tile - LAADotLineConnector.thickness) / 2 * LAAType.platformScale)
    }
}

enum LAAFlowArtwork: Equatable, Sendable {
    /// A single-ink icon, tinted by the tile.
    case icon
    /// A provider mark in its own colours.
    case mark
    /// A staff portrait.
    case portrait
}

/// One role in a flow. Shows the words below the tile, or beside it in the large-text list.
struct LAAFlowNode<Icon: View>: View {
    let number: String
    let mark: LAAFlowMark
    let title: String
    /// Used when `title` does not fit on its one line.
    var shortTitle: String? = nil
    let detail: String
    var shortDetail: String? = nil
    var detailColor: Color = LAAColor.secondaryText
    /// The one stage in control now: solid teal with ivory contents for an icon. A mark or a
    /// portrait keeps its own colours, which fade on teal, so it gets a teal border instead.
    var isFocal = false
    var artwork: LAAFlowArtwork = .icon
    var isSelected = false
    /// Non-nil lays the node out as a row.
    var stack: LAAFlowNodeStack? = nil
    /// Widest text below the tile; nil keeps 8pt clear on each side of the cell.
    var textWidth: CGFloat? = nil
    @ViewBuilder let icon: () -> Icon

    @Environment(\.colorScheme) private var colorScheme

    private var scale: CGFloat { LAAType.platformScale }
    private var filled: Bool { isFocal && artwork == .icon }

    private var fill: Color {
        if filled { return LAAColor.ownBubble }
        // The staff portraits are dark ink on transparent paper; a dark tile swallows
        // the silhouette (Veritas bell ~1.1:1). Keep a light paper tile in dark mode,
        // ahead of the selection fill: the teal border already marks a selected tile.
        if artwork == .portrait {
            if colorScheme == .dark { return LAAColor.ivory }
            return isSelected ? LAAColor.selectionFill : LAAColor.surface
        }
        if isSelected { return LAAColor.selectionFill }
        return LAAColor.surface
    }

    /// A portrait tile is always a light surface (ivory in dark mode), so its number and
    /// state mark must resolve their light-mode inks or they wash out on the paper.
    private var contentsScheme: ColorScheme {
        artwork == .portrait ? .light : colorScheme
    }

    private var border: (color: Color, width: CGFloat) {
        if filled { return (LAAColor.ownBubble, LAAStroke.rule) }
        if isFocal || isSelected { return (LAAColor.link, LAAStroke.ruleStrong) }
        return (LAAColor.separator, LAAStroke.rule)
    }

    private var titleColor: Color { isFocal && !filled ? LAAColor.link : LAAColor.text }

    var body: some View {
        if let stack {
            row(stack)
        } else {
            column
        }
    }

    private var column: some View {
        VStack(spacing: 0) {
            tile
            VStack(spacing: 0) {
                oneLine(title, short: shortTitle, role: .secondary, color: titleColor)
                oneLine(detail, short: shortDetail, role: .note, color: detailColor)
            }
            .padding(.top, LAASpace.s4 * scale)
            .frame(maxWidth: textWidth.map { $0 * scale } ?? .infinity)
            .padding(.horizontal, textWidth == nil ? LAASpace.s8 * scale : 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
    }

    private func row(_ stack: LAAFlowNodeStack) -> some View {
        HStack(alignment: .center, spacing: LAASpace.s12 * scale) {
            tile
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                Text(verbatim: title)
                    .laaTextStyle(.secondary).fontWeight(.medium)
                    .foregroundStyle(titleColor)
                Text(verbatim: detail)
                    .laaTextStyle(.note).monospacedDigit()
                    .foregroundStyle(detailColor)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: LAAFlowMetrics.tile * scale, alignment: .leading)
        .background(alignment: .topLeading) { rowLine(stack) }
        .contentShape(Rectangle())
    }

    /// Text can make a row taller than its tile. This carries the line across that space,
    /// behind the opaque tile, so the connectors above and below still meet it.
    private func rowLine(_ stack: LAAFlowNodeStack) -> some View {
        GeometryReader { proxy in
            let height = proxy.size.height
            Path { path in
                let x = LAAFlowMetrics.tile * scale / 2
                path.move(to: CGPoint(x: x, y: stack.joinsAbove ? 0 : height / 2))
                path.addLine(to: CGPoint(x: x, y: stack.joinsBelow ? height : height / 2))
            }
            .stroke(LAADotLineRole.forward.color, lineWidth: LAADotLineLayer.lineWidth * scale)
        }
        .accessibilityHidden(true)
    }

    private var tile: some View {
        let side = LAAFlowMetrics.tile * scale
        let radius = LAARadius.medium * scale
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return ZStack {
            if artwork == .portrait {
                icon().offset(y: LAAFlowMetrics.portraitDrop * scale)
            } else {
                icon()
                    .foregroundStyle(filled ? LAAColor.ownBubbleText : LAAColor.secondaryText)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, LAAFlowMetrics.iconBottom * scale)
            }
            HStack(alignment: .center, spacing: 0) {
                Text(verbatim: number)
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(filled ? LAAColor.ownBubbleText : LAAColor.link)
                    .fixedSize()
                Spacer(minLength: 0)
                LAAFlowMarkView(mark: mark, color: filled ? LAAColor.ownBubbleText : nil)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(LAAFlowMetrics.tileInset * scale)
            .environment(\.colorScheme, contentsScheme)
        }
        .frame(width: side, height: side)
        .background(fill)
        .clipShape(shape)
        .overlay { shape.strokeBorder(border.color, lineWidth: border.width * scale) }
        .overlay {
            if filled && isSelected {
                RoundedRectangle(cornerRadius: radius + 3 * scale, style: .continuous)
                    .strokeBorder(LAAColor.link, lineWidth: LAAStroke.rule * scale)
                    .padding(-3 * scale)
            }
        }
        // The tile is a fixed square; only the words beside or below it grow.
        .dynamicTypeSize(...DynamicTypeSize.large)
    }

    private func oneLine(_ text: String, short: String?, role: LAAType.TextRole, color: Color) -> some View {
        ViewThatFits(in: .horizontal) {
            Text(verbatim: text).fixedSize(horizontal: true, vertical: false)
            Text(verbatim: short ?? text).fixedSize(horizontal: true, vertical: false)
            Text(verbatim: short ?? text).truncationMode(.tail)
        }
        .lineLimit(1)
        .monospacedDigit()
        .fontWeight(.medium)
        .laaTextStyle(role)
        .foregroundStyle(color)
    }
}
#endif
