#if LAA_BUILD
import LAAKit
import SwiftUI

/// What the Studio detail column is showing on the Mac.
enum LAAStudioDesktopSelection: Hashable {
    case work(String)
    case request(String)
}

/// Pure Mac desktop keyboard navigation, selection reconciliation, and
/// ScrollViewReader target resolution for Astrantia › Atelier and Works.
enum LAAStudioDesktopNavigation {
    /// Visual row order in Works: active/pending requests first, then current page projects.
    static func worksSelections(pendingIDs: [String], projectIDs: [String]) -> [LAAStudioDesktopSelection] {
        var result: [LAAStudioDesktopSelection] = []
        result.reserveCapacity(pendingIDs.count + projectIDs.count)
        var seen = Set<LAAStudioDesktopSelection>()
        for id in pendingIDs {
            let item = LAAStudioDesktopSelection.request(id)
            if seen.insert(item).inserted { result.append(item) }
        }
        for id in projectIDs {
            let item = LAAStudioDesktopSelection.work(id)
            if seen.insert(item).inserted { result.append(item) }
        }
        return result
    }

    static func stepWorks(
        current: LAAStudioDesktopSelection?,
        in ordered: [LAAStudioDesktopSelection],
        delta: Int
    ) -> LAAStudioDesktopSelection? {
        guard !ordered.isEmpty else { return nil }
        guard let current, let index = ordered.firstIndex(of: current) else {
            return delta >= 0 ? ordered.first : ordered.last
        }
        let next = min(max(index + delta, 0), ordered.count - 1)
        return ordered[next]
    }

    static func returnWorksSelection(
        current: LAAStudioDesktopSelection?,
        in ordered: [LAAStudioDesktopSelection]
    ) -> LAAStudioDesktopSelection? {
        guard !ordered.isEmpty else { return nil }
        if let current, ordered.contains(current) { return nil }
        return ordered.first
    }

    static func scrollID(for selection: LAAStudioDesktopSelection) -> String {
        switch selection {
        case .request(let id): return "studio-request-\(id)"
        case .work(let id): return "studio-work-\(id)"
        }
    }

    static func scrollTargetID(
        desktop: Bool,
        selection: LAAStudioDesktopSelection?,
        in ordered: [LAAStudioDesktopSelection]
    ) -> String? {
        guard desktop, let selection, ordered.contains(selection) else { return nil }
        return scrollID(for: selection)
    }

    static func stepAtelierPiece(
        currentID: String?,
        in pieceIDs: [String],
        delta: Int
    ) -> String? {
        guard !pieceIDs.isEmpty else { return nil }
        guard let currentID, let index = pieceIDs.firstIndex(of: currentID) else {
            return delta >= 0 ? pieceIDs.first : pieceIDs.last
        }
        let next = min(max(index + delta, 0), pieceIDs.count - 1)
        return pieceIDs[next]
    }

    static func returnAtelierPiece(
        currentID: String?,
        in pieceIDs: [String]
    ) -> String? {
        guard !pieceIDs.isEmpty else { return nil }
        if let currentID, pieceIDs.contains(currentID) { return nil }
        return pieceIDs.first
    }

    /// Reconciles Atelier's latest piece auto-selection while preserving an explicit Escape (`userCleared`).
    static func reconcileAtelierLatest(
        section: LAAStudioHomeView.Section,
        currentDetail: LAAStudioHomeView.Detail?,
        previousLatestID: String?,
        latestID: String?,
        userCleared: Bool
    ) -> LAAStudioHomeView.Detail? {
        guard section == .atelier else { return currentDetail }
        if case .piece(let id) = currentDetail {
            if let latestID, id == previousLatestID { return .piece(latestID) }
            return currentDetail
        }
        guard currentDetail == nil else { return currentDetail }
        if userCleared { return nil }
        if previousLatestID == nil { return latestID.map(LAAStudioHomeView.Detail.piece) }
        return nil
    }

    /// Drops a dangling `.piece`/`.work`/`.request` detail when its underlying item
    /// disappears from the live snapshot, while keeping `.create`/`.rules`/`.library` intact.
    static func reconcileLiveDetail(
        _ detail: LAAStudioHomeView.Detail?,
        pieceIDs: Set<String>?,
        projectIDs: Set<String>,
        requestIDs: Set<String>
    ) -> LAAStudioHomeView.Detail? {
        guard let detail else { return nil }
        switch detail {
        case .piece(let id):
            guard let pieceIDs else { return detail }
            return pieceIDs.contains(id) ? detail : nil
        case .work(let id):
            return projectIDs.contains(id) ? detail : nil
        case .request(let id):
            return requestIDs.contains(id) ? detail : nil
        case .create, .rules, .library:
            return detail
        }
    }

    /// Outer-split Escape clears Studio detail on Atelier/Works only (leaving Drive's layered Escape untouched).
    static func handlesOuterEscape(
        section: LAAStudioHomeView.Section,
        detail: LAAStudioHomeView.Detail?
    ) -> Bool {
        section != .drive && detail != nil
    }
}

/// A work or request row in the desktop list. Selection stays visible while
/// the detail column shows it.
struct LAAStudioDesktopRow: View {
    let title: String
    let detail: String
    var status: String? = nil
    var attention = false
    var thumbnail: String? = nil
    var symbol: String? = "doc.richtext"
    let isSelected: Bool
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: LAASpacing.x3) {
                if let symbol {
                    LAAStudioThumbnail(path: thumbnail, symbol: symbol)
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: LAARadius.small))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: LAASpacing.x1) {
                    Text(verbatim: title).laaTextStyle(.body).fontWeight(isSelected ? .semibold : .regular)
                        .foregroundStyle(LAAColor.text).lineLimit(2).multilineTextAlignment(.leading)
                    if !detail.isEmpty {
                        Text(verbatim: detail).laaTextStyle(.secondary)
                            .foregroundStyle(attention ? LAAColor.attention : LAAColor.secondaryText).lineLimit(2)
                    }
                    if let status {
                        Text(verbatim: status).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, LAASpacing.x3)
            .padding(.vertical, LAASpacing.x2)
            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumTouchTarget, alignment: .leading)
            .background { LAAListRowChrome(selected: isSelected, hovered: hovering) }
            .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Wraps the section chips instead of clipping them when the list column is
/// narrower than the row.
struct LAAMacFlowLayout: Layout {
    var spacing: CGFloat = LAASpacing.x2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : x, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

#endif
