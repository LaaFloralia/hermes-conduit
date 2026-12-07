#if LAA_BUILD
import LAAKit
import SwiftUI

/// The four internal tabs hosted inside Today (owner, 2026-12-05, fup_75f517321672):
/// - `schedule` (予定): CollectUI-crafted Liquid Glass Calendar & Schedule.
/// - `payments` (支払い): Modular slot for recurring payments / subscriptions (fup_b7accf1be938).
/// - `routine` (ルーティン): Modular slot for custom daily routines (fup_454d2876fd52), replacing legacy Habits.
/// - `goals` (目標): Short/Mid/Long goals & monthly profit target synced with Bridge `/v1/owner-goals`.
enum LAATodaySection: String, CaseIterable, Identifiable, Sendable {
    case schedule
    case payments
    case routine
    case goals

    var id: String { rawValue }

    var title: String {
        switch self {
        case .schedule: LAACopy.Today.sectionSchedule
        case .payments: LAACopy.Today.sectionPayments
        case .routine: LAACopy.Today.sectionRoutine
        case .goals: LAACopy.Today.sectionGoals
        }
    }

    var icon: LAAIcon {
        switch self {
        case .schedule: .calendar
        case .payments: .chart
        case .routine: .routine
        case .goals: .requirementOpen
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

/// Responsive 3-tab internal switcher for Today (`予定` / `支払い` / `ルーティン`).
/// Matches `LAAWorkSectionSelector` and `LAASegmentedControl` across iPhone (single Liquid Glass track)
/// and Mac Catalyst (crisp underline bar with hover states).
struct LAATodaySectionSelector: View {
    @Binding var selection: LAATodaySection
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Namespace private var highlight
    @State private var hovered: LAATodaySection?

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

    var body: some View {
        let items = LAATodaySection.allCases
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element) { index, item in
                let selected = selection == item
                if !desktop && index > 0 {
                    Rectangle()
                        .fill(LAAColor.separator)
                        .frame(width: LAAStroke.rule, height: LAASpace.s12)
                        .opacity(Self.showsDivider(before: index, in: items, selection: selection) ? 1 : 0)
                        .accessibilityHidden(true)
                }
                Button {
                    if reduceMotion {
                        selection = item
                    } else {
                        withAnimation(.spring(response: LAAMotionToken.snappy.response,
                                              dampingFraction: LAAMotionToken.snappy.damping)) {
                            selection = item
                        }
                    }
                } label: {
                    Text(verbatim: item.title)
                        .laaTextStyle(.secondary)
                        .fontWeight(selected ? .semibold : .medium)
                        .foregroundStyle(selected ? LAAColor.link : LAAColor.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, desktop ? LAASpace.s12 : LAASpace.s8)
                        .frame(maxWidth: desktop ? nil : .infinity,
                               minHeight: desktop ? trackHeight : LAATabHeaderLayout.innerTabPillHeightIPhone)
                        .background {
                            if selected && !desktop {
                                // laa-design:allow pill Selection inside the glass segmented track follows the OS shape.
                                Capsule()
                                    .fill(LAAColor.selectionFill)
                                    .overlay(
                                        // laa-design:allow pill Matching subtle outline for crisp glass contrast.
                                        Capsule().strokeBorder(LAAColor.link.opacity(0.28), lineWidth: LAAStroke.rule)
                                    )
                                    .matchedGeometryEffect(id: "today.section.pill", in: highlight)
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
        .padding(.horizontal, LAASpace.s4)
        .frame(height: (!desktop && !typeSize.isAccessibilitySize) ? trackHeight : nil)
        .modifier(LAATodaySectionTrackModifier(desktop: desktop))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.section")
    }
}

/// Applies Liquid Glass directly to the selector HStack on iPhone so iOS 26/27
/// `GlassEffectContainer` renders segment labels crisply above the glass layer.
private struct LAATodaySectionTrackModifier: ViewModifier {
    let desktop: Bool
    func body(content: Content) -> some View {
        if desktop {
            content
        } else {
            content.laaGlassCapsule(interactive: false)
        }
    }
}
#endif
