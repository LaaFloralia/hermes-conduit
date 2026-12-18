#if LAA_BUILD
import LAAKit
import SwiftUI

/// The two internal longer-term direction tabs hosted inside `Focus`:
/// - `goals` (目標): Short/Mid/Long goals & monthly profit target synced with Bridge `/v1/owner-goals`.
/// - `alignment` (壁打ち確定): Brain-synced Japanese view for 計画・ルーティン・目標・マインド・原則・経験 (`/v1/owner-alignment`).
enum LAAFocusSection: String, CaseIterable, Identifiable, Sendable {
    case goals
    case alignment

    var id: String { rawValue }

    var title: String {
        switch self {
        case .goals: LAACopy.Focus.sectionGoals
        case .alignment: LAACopy.Focus.sectionAlignment
        }
    }

    var icon: LAAIcon {
        switch self {
        case .goals: .requirementOpen
        case .alignment: .bookmark
        }
    }

    var accessibilityIdentifier: String {
        "laa.focus.section." + rawValue
    }

    /// Maps `laa://focus/...`, `hortensia://focus/...`, and legacy Plan aliases
    /// (`laa://today/goals`, `laa://today/alignment`, `plan`, `mind`, `principle`, `experience`)
    /// to the corresponding Focus section.
    static func section(for url: URL?) -> LAAFocusSection? {
        guard let url,
              let scheme = url.scheme?.lowercased(), scheme == "laa" || scheme == "hortensia",
              let host = url.host?.lowercased(), host == "focus" || host == "today" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let first = parts.first?.lowercased() else {
            return host == "focus" ? .goals : nil
        }
        switch first {
        case "goals", "goal":
            return .goals
        case "alignment", "align", "axis", "core", "plan", "mind", "mindset", "principle", "principles", "experience", "career":
            return .alignment
        default:
            return nil
        }
    }

    /// Single route resolver shared by the iPhone shell, Mac shell, and unified search
    /// for `today` (Plan) and `focus` (Focus) URLs.
    static func destinationTab(for url: URL) -> LAATab? {
        if section(for: url) != nil { return .focus }
        if LAATodaySection.section(for: url) != nil { return .today }
        guard let scheme = url.scheme?.lowercased(), scheme == "laa" || scheme == "hortensia",
              let host = url.host?.lowercased() else { return nil }
        switch host {
        case "focus": return .focus
        case "today": return .today
        default: return nil
        }
    }

    #if DEBUG
    static var launched: LAAFocusSection? {
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-laa-focus-section"),
           arguments.indices.contains(index + 1),
           let section = LAAFocusSection(rawValue: arguments[index + 1]) {
            return section
        }
        return nil
    }
    #endif
}

/// Responsive 2-tab internal switcher for Focus (`Goals` / `Align`).
struct LAAFocusSectionSelector: View {
    @Binding var selection: LAAFocusSection

    static func showsDivider(before index: Int, in items: [LAAFocusSection], selection: LAAFocusSection) -> Bool {
        LAAInlineSectionSelector<LAAFocusSection>.showsDivider(before: index, in: items, selection: selection)
    }

    static func sectionIndex(
        atX x: CGFloat,
        trackWidth: CGFloat,
        count: Int = LAAFocusSection.allCases.count,
        inset: CGFloat = LAASpace.s4
    ) -> Int {
        LAAInlineSectionSelector<LAAFocusSection>.sectionIndex(atX: x, trackWidth: trackWidth, count: count, inset: inset)
    }

    var body: some View {
        LAAInlineSectionSelector(
            items: LAAFocusSection.allCases,
            selection: $selection,
            title: \.title,
            identifier: \.accessibilityIdentifier,
            containerIdentifier: "laa.focus.section",
            pillID: "focus.section.pill",
            trackSpace: "laa.focus.section.track"
        )
    }
}
#endif
