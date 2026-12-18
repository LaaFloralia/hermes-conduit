#if LAA_BUILD
import LAAKit
import SwiftUI

/// The three internal daily-execution tabs hosted inside Today (Plan):
/// - `schedule` (予定): CollectUI-crafted Liquid Glass Calendar & Schedule.
/// - `payments` (支払い): Modular slot for recurring payments / subscriptions (fup_b7accf1be938).
/// - `routine` (ルーティン): Modular slot for custom daily routines (fup_454d2876fd52), replacing legacy Habits.
/// Longer-term `goals` and `alignment` moved to the primary `Focus` tab (`LAAFocusSection`).
enum LAATodaySection: String, CaseIterable, Identifiable, Sendable {
    case schedule
    case payments
    case routine

    var id: String { rawValue }

    var title: String {
        switch self {
        case .schedule: LAACopy.Today.sectionSchedule
        case .payments: LAACopy.Today.sectionPayments
        case .routine: LAACopy.Today.sectionRoutine
        }
    }

    var icon: LAAIcon {
        switch self {
        case .schedule: .calendar
        case .payments: .chart
        case .routine: .routine
        }
    }

    var accessibilityIdentifier: String {
        "laa.today.section." + rawValue
    }

    /// Maps `laa://today/...` and `hortensia://today/...` daily-execution deep links to Plan.
    /// Former `goals` and `alignment` aliases resolve through `LAAFocusSection.section(for:)`.
    /// Legacy `laa://today/habits` is no longer routed to a standalone Habit surface.
    static func section(for url: URL?) -> LAATodaySection? {
        guard let url,
              let scheme = url.scheme?.lowercased(), scheme == "laa" || scheme == "hortensia",
              url.host?.lowercased() == "today" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let first = parts.first?.lowercased() else { return .schedule }
        switch first {
        case "schedule", "calendar", "events": return .schedule
        case "payments", "subscriptions": return .payments
        case "routine", "routines": return .routine
        default: return nil
        }
    }

    #if DEBUG
    static var launched: LAATodaySection? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-laa-today-section"),
              arguments.indices.contains(index + 1) else { return nil }
        return LAATodaySection(rawValue: arguments[index + 1])
    }
    #endif
}

/// Shared bottom clearance calculations ensuring Today's floating CollectUI mode dock
/// and schedule content sit cleanly above `LAAGlassTabBar` on every iPhone geometry.
enum LAATodayLayoutMetrics {
    /// Visual height of the floating CollectUI calendar mode dock capsule row.
    static let modeDockVisualHeight: Double = 40
    /// Touch-target height of the floating mode dock container.
    static let modeDockHeight: Double = LAAControl.IPhone.hitArea
    /// Vertical breathing gap between the floating mode dock and `LAAGlassTabBar`.
    static let modeDockBottomSpacing: Double = LAASpace.s8
    /// Gap between scrolling schedule content and the top edge of the floating mode dock.
    static let modeDockTopSpacing: Double = LAASpace.s8

    /// Total inset above the bottom safe area needed so scrolling content clears both
    /// the global `LAAGlassTabBar` (when visible) and Today's floating mode dock (when active).
    static func combinedBottomClearance(safeBottom: Double, barVisible: Bool, showsModeDock: Bool) -> Double {
        let tabBarReserve = barVisible ? LAAGlassTabBarLayout.contentClearance(safeBottom: safeBottom) : 0
        let dockReserve = showsModeDock ? (modeDockHeight + modeDockTopSpacing + modeDockBottomSpacing) : 0
        return tabBarReserve + dockReserve
    }
}

/// Responsive 3-tab internal switcher for Plan (`Schedule` / `Payments` / `Routine`).
struct LAATodaySectionSelector: View {
    @Binding var selection: LAATodaySection

    static func showsDivider(before index: Int, in items: [LAATodaySection], selection: LAATodaySection) -> Bool {
        LAAInlineSectionSelector<LAATodaySection>.showsDivider(before: index, in: items, selection: selection)
    }

    static func sectionIndex(
        atX x: CGFloat,
        trackWidth: CGFloat,
        count: Int = LAATodaySection.allCases.count,
        inset: CGFloat = LAASpace.s4
    ) -> Int {
        LAAInlineSectionSelector<LAATodaySection>.sectionIndex(atX: x, trackWidth: trackWidth, count: count, inset: inset)
    }

    var body: some View {
        LAAInlineSectionSelector(
            items: LAATodaySection.allCases,
            selection: $selection,
            title: \.title,
            identifier: \.accessibilityIdentifier,
            containerIdentifier: "laa.today.section",
            pillID: "today.section.pill",
            trackSpace: "laa.today.section.track"
        )
    }
}

/// Shared internal section switcher for Plan and Focus.
/// Matches `LAAWorkSectionSelector` and `LAASegmentedControl` across iPhone (single interactive
/// Liquid Glass track with `LAAGlassTravelingLens`) and Mac Catalyst (crisp underline bar with hover states).
struct LAAInlineSectionSelector<Item: Hashable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String
    let identifier: (Item) -> String
    let containerIdentifier: String
    let pillID: String
    let trackSpace: String

    @Environment(\.laaDesktop) private var desktop
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Namespace private var highlight
    @State private var hovered: Item?
    @State private var trackWidth: CGFloat = 0
    @State private var dragX: CGFloat? = nil
    @State private var dragHoverIndex: Int? = nil
    @State private var suppressTap = false
    @GestureState private var fingerDown = false

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    private var isDragging: Bool { !desktop && dragX != nil }

    private var hitHeight: CGFloat {
        desktop ? LAAControl.Mac.hitArea * LAAType.platformScale : LAAControl.IPhone.hitArea
    }

    private var trackHeight: CGFloat {
        desktop ? LAATabHeaderLayout.innerTabTrackHeightMac : LAATabHeaderLayout.innerTabTrackHeightIPhone
    }

    static func showsDivider(before index: Int, in items: [Item], selection: Item) -> Bool {
        guard index > 0, items.indices.contains(index) else { return false }
        return selection != items[index] && selection != items[index - 1]
    }

    /// Maps a local X position inside the iPhone glass track to a section index.
    static func sectionIndex(
        atX x: CGFloat,
        trackWidth: CGFloat,
        count: Int,
        inset: CGFloat = LAASpace.s4
    ) -> Int {
        guard count > 0, trackWidth > 2 * inset else { return 0 }
        let itemWidth = (trackWidth - 2 * inset) / CGFloat(count)
        return LAAGlassTravelingLens.index(atX: x, count: count, itemWidth: itemWidth, inset: inset)
    }

    var body: some View {
        let inset = CGFloat(LAASpace.s4)
        let itemWidth = max(1, (trackWidth - 2 * inset) / CGFloat(max(items.count, 1)))
        let activeSection = (isDragging ? dragHoverIndex.flatMap { items.indices.contains($0) ? items[$0] : nil } : nil) ?? selection

        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element) { index, item in
                let selected = selection == item
                let lit = desktop ? selected : (activeSection == item)
                let label = title(item)
                if !desktop && index > 0 {
                    Rectangle()
                        .fill(LAAColor.separator)
                        .frame(width: LAAStroke.rule, height: LAASpace.s12)
                        .opacity(Self.showsDivider(before: index, in: items, selection: activeSection) ? 1 : 0)
                        .accessibilityHidden(true)
                }
                Button {
                    guard !suppressTap else {
                        suppressTap = false
                        return
                    }
                    LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion) {
                        selection = item
                    }
                } label: {
                    Text(verbatim: label)
                        .laaTextStyle(.secondary)
                        .fontWeight(lit ? .semibold : .medium)
                        .foregroundStyle(lit ? LAAColor.link : LAAColor.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .fixedSize(horizontal: desktop, vertical: false)
                        .padding(.horizontal, desktop ? LAASpace.s12 : LAASpace.s8)
                        .frame(maxWidth: desktop ? nil : .infinity,
                               minHeight: desktop ? trackHeight : LAATabHeaderLayout.innerTabPillHeightIPhone)
                        .background {
                            if selected && !desktop && !isDragging {
                                LAAGlassTravelingLens(id: pillID, in: highlight)
                            } else if desktop && hovered == item && !selected {
                                RoundedRectangle(cornerRadius: LAARadius.selection)
                                    .fill(LAAColor.subtleSurface)
                            }
                        }
                        .overlay(alignment: .bottom) {
                            if desktop && selected {
                                Rectangle()
                                    .fill(LAAColor.link)
                                    .frame(height: LAAStroke.ruleStrong)
                                    .padding(.horizontal, LAASpace.s12)
                                    .accessibilityHidden(true)
                            }
                        }
                        .frame(minHeight: hitHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hovered = item } else if hovered == item { hovered = nil }
                }
                .accessibilityLabel(Text(verbatim: label))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(identifier(item))
                .accessibilityShowsLargeContentViewer { Text(verbatim: label) }
            }
        }
        .animation(LAAGlassMotion.spring(.snappy, reduceMotion: reduceMotion), value: selection)
        .padding(.horizontal, LAASpace.s4)
        .frame(height: (!desktop && !typeSize.isAccessibilitySize) ? trackHeight : nil)
        .background(alignment: .leading) {
            if !desktop, let x = dragX, items.count > 1, trackWidth > 2 * inset {
                let center = LAAGlassTravelingLens.clampedCenterX(
                    x,
                    count: items.count,
                    itemWidth: itemWidth,
                    inset: inset
                )
                LAAGlassTravelingLens(lifted: true)
                    .frame(width: itemWidth, height: LAATabHeaderLayout.innerTabPillHeightIPhone)
                    .offset(x: center - itemWidth / 2)
                    .animation(LAAGlassMotion.follow(reduceMotion: reduceMotion), value: dragX)
            }
        }
        .modifier(LAATodaySectionTrackModifier(desktop: desktop))
        .coordinateSpace(.named(trackSpace))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if abs(width - trackWidth) >= 0.5 { trackWidth = width }
        }
        .laaSwipeNavigationExcluded()
        .simultaneousGesture(slideGesture(inset: inset))
        .sensoryFeedback(.selection, trigger: selection)
        .sensoryFeedback(.selection, trigger: dragHoverIndex) { old, new in
            old != nil && new != nil && old != new
        }
        .onChange(of: fingerDown) { _, down in
            guard !down else { return }
            Task { @MainActor in
                if !fingerDown, dragX != nil { endSlide() }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(containerIdentifier)
    }

    private func slideGesture(inset: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(trackSpace))
            .updating($fingerDown) { _, down, _ in down = true }
            .onChanged { value in
                guard !desktop, items.count > 1, trackWidth > 2 * inset else { return }
                if dragX == nil, abs(value.translation.height) > abs(value.translation.width) {
                    return
                }
                let x = value.location.x
                let hover = Self.sectionIndex(atX: x, trackWidth: trackWidth, count: items.count, inset: inset)
                dragX = x
                if hover != dragHoverIndex { dragHoverIndex = hover }
            }
            .onEnded { value in
                guard !desktop, dragX != nil else { return }
                let targetIndex = Self.sectionIndex(atX: value.location.x, trackWidth: trackWidth, count: items.count, inset: inset)
                endSlide()
                suppressTap = true
                Task { @MainActor in suppressTap = false }
                if items.indices.contains(targetIndex), items[targetIndex] != selection {
                    LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion) {
                        selection = items[targetIndex]
                    }
                }
            }
    }

    private func endSlide() {
        dragX = nil
        dragHoverIndex = nil
    }
}

/// Applies interactive Liquid Glass directly to the selector HStack on iPhone so iOS 26/27
/// `GlassEffectContainer` renders segment labels crisply above the glass layer.
private struct LAATodaySectionTrackModifier: ViewModifier {
    let desktop: Bool
    func body(content: Content) -> some View {
        if desktop {
            content
        } else {
            // laa-design:allow pill Interactive Liquid Glass Today section track follows OS capsule geometry.
            content.laaInteractiveGlass(in: Capsule(), interactive: true)
        }
    }
}
#endif
