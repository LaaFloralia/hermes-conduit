#if LAA_BUILD
import LAAKit
import SwiftUI

/// The five internal tabs hosted inside Today (Plan):
/// - `schedule` (予定): CollectUI-crafted Liquid Glass Calendar & Schedule.
/// - `payments` (支払い): Modular slot for recurring payments / subscriptions (fup_b7accf1be938).
/// - `routine` (ルーティン): Modular slot for custom daily routines (fup_454d2876fd52), replacing legacy Habits.
/// - `goals` (目標): Short/Mid/Long goals & monthly profit target synced with Bridge `/v1/owner-goals`.
/// - `alignment` (壁打ち確定): Brain-synced Japanese view for 計画・ルーティン・目標・マインド・原則・経験 (`req_bfc1cb0df0bf`).
enum LAATodaySection: String, CaseIterable, Identifiable, Sendable {
    case schedule
    case payments
    case routine
    case goals
    case alignment

    var id: String { rawValue }

    var title: String {
        switch self {
        case .schedule: LAACopy.Today.sectionSchedule
        case .payments: LAACopy.Today.sectionPayments
        case .routine: LAACopy.Today.sectionRoutine
        case .goals: LAACopy.Today.sectionGoals
        case .alignment: LAACopy.Today.sectionAlignment
        }
    }

    var icon: LAAIcon {
        switch self {
        case .schedule: .calendar
        case .payments: .chart
        case .routine: .routine
        case .goals: .requirementOpen
        case .alignment: .bookmark
        }
    }

    var accessibilityIdentifier: String {
        "laa.today.section." + rawValue
    }

    /// Maps `laa://today/...` deep links to the corresponding internal tab.
    /// Legacy `laa://today/habits` is no longer routed to a standalone Habit surface.
    static func section(for url: URL?) -> LAATodaySection? {
        guard let url, url.host == "today" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let first = parts.first?.lowercased() else { return .schedule }
        switch first {
        case "schedule", "calendar", "events": return .schedule
        case "payments", "subscriptions": return .payments
        case "routine", "routines": return .routine
        case "goals", "goal": return .goals
        case "alignment", "align", "axis", "core", "plan", "mind", "mindset", "principle", "principles", "experience", "career":
            return .alignment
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

/// Responsive 4-tab internal switcher for Today (`Schedule` / `Payments` / `Routine` / `Goals`).
/// Matches `LAAWorkSectionSelector` and `LAASegmentedControl` across iPhone (single interactive
/// Liquid Glass track with `LAAGlassTravelingLens`) and Mac Catalyst (crisp underline bar with hover states).
struct LAATodaySectionSelector: View {
    @Binding var selection: LAATodaySection
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Namespace private var highlight
    @State private var hovered: LAATodaySection?
    @State private var trackWidth: CGFloat = 0
    @State private var dragX: CGFloat? = nil
    @State private var dragHoverIndex: Int? = nil
    @State private var suppressTap = false
    @GestureState private var fingerDown = false

    private static let trackSpace = "laa.today.section.track"

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    private var isDragging: Bool { !desktop && dragX != nil }

    private var hitHeight: CGFloat {
        desktop ? LAAControl.Mac.hitArea * LAAType.platformScale : LAAControl.IPhone.hitArea
    }

    private var trackHeight: CGFloat {
        desktop ? LAATabHeaderLayout.innerTabTrackHeightMac : LAATabHeaderLayout.innerTabTrackHeightIPhone
    }

    static func showsDivider(before index: Int, in items: [LAATodaySection], selection: LAATodaySection) -> Bool {
        guard index > 0, items.indices.contains(index) else { return false }
        return selection != items[index] && selection != items[index - 1]
    }

    /// Maps a local X position inside the iPhone glass track to a section index.
    static func sectionIndex(
        atX x: CGFloat,
        trackWidth: CGFloat,
        count: Int = LAATodaySection.allCases.count,
        inset: CGFloat = LAASpace.s4
    ) -> Int {
        guard count > 0, trackWidth > 2 * inset else { return 0 }
        let itemWidth = (trackWidth - 2 * inset) / CGFloat(count)
        return LAAGlassTravelingLens.index(atX: x, count: count, itemWidth: itemWidth, inset: inset)
    }

    var body: some View {
        let items = LAATodaySection.allCases
        let inset = CGFloat(LAASpace.s4)
        let itemWidth = max(1, (trackWidth - 2 * inset) / CGFloat(max(items.count, 1)))
        let activeSection = (isDragging ? dragHoverIndex.flatMap { items.indices.contains($0) ? items[$0] : nil } : nil) ?? selection

        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element) { index, item in
                let selected = selection == item
                let lit = desktop ? selected : (activeSection == item)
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
                    Text(verbatim: item.title)
                        .laaTextStyle(.secondary)
                        .fontWeight(lit ? .semibold : .medium)
                        .foregroundStyle(lit ? LAAColor.link : LAAColor.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, desktop ? LAASpace.s12 : LAASpace.s4)
                        .frame(maxWidth: desktop ? nil : .infinity,
                               minHeight: desktop ? trackHeight : LAATabHeaderLayout.innerTabPillHeightIPhone)
                        .background {
                            if selected && !desktop && !isDragging {
                                LAAGlassTravelingLens(id: "today.section.pill", in: highlight)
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
                .accessibilityLabel(Text(verbatim: item.title))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(item.accessibilityIdentifier)
                .accessibilityShowsLargeContentViewer { Text(verbatim: item.title) }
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
        .coordinateSpace(.named(Self.trackSpace))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if abs(width - trackWidth) >= 0.5 { trackWidth = width }
        }
        .laaSwipeNavigationExcluded()
        .simultaneousGesture(slideGesture(items: items, inset: inset))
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
        .accessibilityIdentifier("laa.today.section")
    }

    private func slideGesture(items: [LAATodaySection], inset: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.trackSpace))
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
