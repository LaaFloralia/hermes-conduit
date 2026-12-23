#if LAA_BUILD
import LAAKit
import SwiftUI

/// Shared layout constants for the Work › Decisions family of card boards
/// (`SPEC.md` §A, canon exception `decision-card`).
enum LAADecisionCardMetrics {
    static var scale: CGFloat { LAAType.platformScale }
    /// Card container inner padding (`16` pt).
    static var padding: CGFloat { LAASpace.s16 * scale }
    /// Vertical gap between cards (`12` pt).
    static var cardGap: CGFloat { LAASpace.s12 * scale }
    /// Gap from a section header to its first card (`12` pt).
    static var headerToCard: CGFloat { LAASpace.s12 * scale }
    /// Gap from the last card of a section to the next section header (`32` pt).
    static var sectionGap: CGFloat { LAASpace.s32 * scale }
    /// Outer horizontal margin on iPhone (`24` pt per SPEC.md §A).
    static var phoneMargin: CGFloat { LAACanvas.iphone.margin }
    /// Chosen-option thumbnail size (`44 × 44` pt, square corners).
    static var thumbSize: CGFloat { 44 * scale }
    /// Mac list card target width (`432`, min `400`, max `480` Mac pt).
    static var macCardWidth: CGFloat { 432 * scale }
    static var macCardMinWidth: CGFloat { 400 * scale }
    static var macCardMaxWidth: CGFloat { 480 * scale }
    /// Mac detail minimum comfortable width so a narrow window stays readable.
    static var macDetailMinWidth: CGFloat { 360 * scale }
    /// Mac horizontal padding: leading aligns with Work hub chrome (`LAASpacing.horizontal`),
    /// trailing keeps `32` Mac pt before the `1px` rule.
    static var macListLeading: CGFloat { LAASpacing.horizontal }
    static var macListTrailing: CGFloat { LAASpace.s32 * scale }

    /// Computes the Mac list column width (including leading and trailing padding)
    /// for a given available split width, keeping card width at 432 (400–480) whenever room allows.
    static func macListColumnWidth(available: CGFloat) -> CGFloat {
        let chrome = macListLeading + macListTrailing
        let preferred = macCardWidth + chrome
        let maxForDetail = available - macDetailMinWidth
        if maxForDetail >= preferred {
            return preferred
        }
        let minPreferred = macCardMinWidth + chrome
        if maxForDetail >= minPreferred {
            return maxForDetail.rounded(.down)
        }
        let fallback = max(LAADesktopMetrics.listMinWidth, (available * 0.46).rounded(.down))
        return min(preferred, fallback)
    }

    private static let markdownDriveLinkPattern = try! NSRegularExpression(
        pattern: #"\[([^\]\n]+)\]\(((?i:hortensia|laa)://drive[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]*)\)"#
    )
    private static let backtickDriveURIPattern = try! NSRegularExpression(
        pattern: #"`\s*(?i:hortensia|laa)://drive[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]*\s*`"#
    )
    private static let bareDriveURIPattern = try! NSRegularExpression(
        pattern: #"(?i:hortensia|laa)://drive[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]*"#
    )
    private static let emptyParensPattern = try! NSRegularExpression(
        pattern: #"\(\s*\)|（\s*）"#
    )
    private static let danglingColonPattern = try! NSRegularExpression(
        pattern: #"[:：]\s*(?=$|\n|[。、，,・•\-])"#
    )
    private static let whitespacePattern = try! NSRegularExpression(
        pattern: #"\s+"#
    )

    /// Normalizes a multi-line body string into a compact 2-line preview, stripping raw
    /// `hortensia://drive...` and `laa://drive...` URIs while keeping clean sanitized Markdown labels.
    static func compactPreview(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var text = raw
        // 1. Replace Markdown Drive links with their sanitized label (drop spoofed address/invisible labels).
        let mdMatches = markdownDriveLinkPattern.matches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
        if !mdMatches.isEmpty {
            let mutable = NSMutableString(string: text)
            for match in mdMatches.reversed() {
                let rawLabel = mutable.substring(with: match.range(at: 1))
                let replacement = LAADecisionLinks.sanitizedDirectLabel(rawLabel) ?? ""
                mutable.replaceCharacters(in: match.range, with: replacement)
            }
            text = mutable as String
        }
        // 2. Strip backtick-wrapped and bare hortensia://drive / laa://drive URIs.
        let hadBareDriveURI = bareDriveURIPattern.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
        if hadBareDriveURI {
            text = backtickDriveURIPattern.stringByReplacingMatches(
                in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
            text = bareDriveURIPattern.stringByReplacingMatches(
                in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
            text = emptyParensPattern.stringByReplacingMatches(
                in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
            text = danglingColonPattern.stringByReplacingMatches(
                in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "")
        }
        let collapsed = whitespacePattern.stringByReplacingMatches(
            in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: " "
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed.isEmpty ? nil : collapsed
    }

    /// Formats an ISO-8601 date (`YYYY-MM-DD`) or timestamp into the spec's short deadline text
    /// without using `Date <=` or `Date >=` (PROJECT-RULES).
    static func deadlineText(isoDate value: String?, now: Date = Date()) -> String? {
        guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if let described = LAADecisionDeadline.describe(raw, now: now) {
            return described.text
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Tokyo") ?? .current
        let parts = raw.split(separator: "-").compactMap { Int($0) }
        guard parts.count >= 3,
              let target = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else {
            return raw
        }
        let today = calendar.startOfDay(for: now)
        if target < today { return "期限を過ぎています" }
        let days = calendar.dateComponents([.day], from: today, to: target).day ?? 0
        if days == 0 { return "今日まで" }
        if days < 7 { return "あと\(days)日" }
        return LAADateText.string(target, .monthDay, timeZone: calendar.timeZone) + "まで"
    }
}

enum LAADecisionCardMarkShape: Equatable {
    /// `■` in `text` (owner must act / open).
    case solidSquare
    /// `□` in `textMuted` (delegated / deferred / settled Monet answer).
    case hollowSquare
    /// `●` in `textMuted` (done / settled / adopted / decided).
    case solidCircle

    var glyph: String {
        switch self {
        case .solidSquare: "■"
        case .hollowSquare: "□"
        case .solidCircle: "●"
        }
    }

    var color: Color {
        switch self {
        case .solidSquare: LAAColor.text
        case .hollowSquare, .solidCircle: LAAColor.secondaryText
        }
    }
}

enum LAADecisionCardTitleWeight: Equatable {
    /// 600 — open owner decision / open finding / open proposal.
    case strong
    /// 500 — delegated finding / deferred proposal.
    case medium
    /// 400 — settled / done / decided / adopted.
    case regular

    var fontWeight: Font.Weight {
        switch self {
        case .strong: .semibold
        case .medium: .medium
        case .regular: .regular
        }
    }
}

struct LAADecisionCardTrailingStatus: Equatable {
    enum Kind: Equatable {
        case plain
        case urgent
        case waiting
        case settled
    }

    let kind: Kind
    let text: String
}

struct LAADecisionCardKeyLine: Equatable {
    let checked: Bool
    let key: String
    let value: String
}

struct LAADecisionCardNoteAction {
    let label: String
    let icon: LAAIcon?
    let disabled: Bool
    let identifier: String
    let action: () -> Void
}

struct LAADecisionCardNote {
    let warning: String?
    let text: String?
    let action: LAADecisionCardNoteAction?
    let secondaryAction: LAADecisionCardNoteAction?

    init(warning: String?, text: String?, action: LAADecisionCardNoteAction?,
         secondaryAction: LAADecisionCardNoteAction? = nil) {
        self.warning = warning
        self.text = text
        self.action = action
        self.secondaryAction = secondaryAction
    }
}

/// Shared card view for Work › Decisions, Findings and Proposals (`SPEC.md` §A).
/// Surface fill, 1px `rule` outline, radius 16, no glass, no shadow, no nested cards.
/// Plum (`attention`) is used only as ink, `▲`, and a 2pt left spine — never a fill.
struct LAADecisionCard<Thumbnail: View, ContextMenuContent: View>: View {
    typealias MarkShape = LAADecisionCardMarkShape
    typealias TitleWeight = LAADecisionCardTitleWeight
    typealias TrailingStatus = LAADecisionCardTrailingStatus
    typealias KeyLine = LAADecisionCardKeyLine
    typealias NoteAction = LAADecisionCardNoteAction
    typealias Note = LAADecisionCardNote

    let shape: MarkShape
    let category: String
    let ref: String?
    let trailingStatus: TrailingStatus?
    let title: String
    let titleWeight: TitleWeight
    let summary: String?
    let keyLine: KeyLine?
    let source: String?
    let showsImageGlyph: Bool
    let note: Note?
    let needsAttention: Bool
    let selected: Bool
    let desktop: Bool
    let open: () -> Void
    let accessibilityLabel: String
    let accessibilityIdentifier: String
    private let hasThumbnail: Bool
    @ViewBuilder let thumbnail: () -> Thumbnail
    @ViewBuilder let contextMenuContent: () -> ContextMenuContent

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        shape: MarkShape,
        category: String,
        ref: String? = nil,
        trailingStatus: TrailingStatus? = nil,
        title: String,
        titleWeight: TitleWeight = .strong,
        summary: String? = nil,
        keyLine: KeyLine? = nil,
        source: String? = nil,
        showsImageGlyph: Bool = false,
        note: Note? = nil,
        needsAttention: Bool = false,
        selected: Bool = false,
        desktop: Bool,
        open: @escaping () -> Void,
        accessibilityLabel: String,
        accessibilityIdentifier: String,
        hasThumbnail: Bool = false,
        @ViewBuilder thumbnail: @escaping () -> Thumbnail = { EmptyView() },
        @ViewBuilder contextMenu: @escaping () -> ContextMenuContent = { EmptyView() }
    ) {
        self.shape = shape
        self.category = category
        self.ref = ref
        self.trailingStatus = trailingStatus
        self.title = title
        self.titleWeight = titleWeight
        self.summary = summary
        self.keyLine = keyLine
        self.source = source
        self.showsImageGlyph = showsImageGlyph
        self.note = note
        self.needsAttention = needsAttention
        self.selected = selected
        self.desktop = desktop
        self.open = open
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityIdentifier = accessibilityIdentifier
        self.hasThumbnail = hasThumbnail
        self.thumbnail = thumbnail
        self.contextMenuContent = contextMenu
    }

    private var scale: CGFloat { LAADecisionCardMetrics.scale }
    private var pad: CGFloat { LAADecisionCardMetrics.padding }
    private var isAccessibility: Bool { dynamicTypeSize.isAccessibilitySize }
    private var hasKeyRow: Bool { keyLine != nil || (source?.isEmpty == false) || showsImageGlyph }
    private var hasNoteAction: Bool { note?.action != nil }
    private var hasInlineNote: Bool { note != nil && note?.action == nil }

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: LAARadius.card * scale, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            Button(action: open) {
                mainContent
                    .padding(.horizontal, pad)
                    .padding(.top, pad)
                    .padding(.bottom, hasNoteAction ? noteActionTopGap : pad)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(LAADecisionPressStyle())
            .contextMenu { contextMenuContent() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: accessibilityLabel))
            .accessibilityAddTraits(.isButton)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier(accessibilityIdentifier)

            if let note, let action = note.action {
                noteWithActionRow(note: note, action: action)
                    .padding(.horizontal, pad)
                    .padding(.bottom, desktop ? LAASpace.s12 * scale : LAASpace.s4)
            }
        }
        .background(LAAColor.surface, in: cardShape)
        .overlay {
            cardShape.strokeBorder(
                selected ? LAAColor.link : LAAColor.separator,
                lineWidth: LAAStroke.rule * scale
            )
            .accessibilityHidden(true)
        }
        .overlay(alignment: .leading) {
            if needsAttention {
                Rectangle()
                    .fill(LAAColor.attention)
                    .frame(width: LAAStroke.ruleStrong * scale)
                    .padding(.vertical, pad)
                    .accessibilityHidden(true)
            }
        }
    }

    /// Keeps the visual gap between Row 4 and Row 5 close to 8pt while giving `Resend`
    /// a real 44pt (iPhone) / 28pt (Mac) hit target without bloating card height.
    private var noteActionTopGap: CGFloat {
        desktop ? LAASpace.s4 * scale : 0
    }

    private var mainContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            topRow
            midRow
                .padding(.top, LAASpace.s8 * scale)
            if hasKeyRow || hasInlineNote || hasNoteAction {
                Rectangle()
                    .fill(LAAColor.separator)
                    .frame(height: LAAStroke.rule)
                    .padding(.vertical, LAASpace.s12 * scale)
                    .accessibilityHidden(true)
            }
            if hasKeyRow {
                footRow
            }
            if let note, note.action == nil {
                plainNoteRow(note)
                    .padding(.top, hasKeyRow ? LAASpace.s8 * scale : 0)
            }
        }
    }

    // MARK: Row 1 — Category mark, ref, trailing status

    @ViewBuilder
    private var topRow: some View {
        if isAccessibility {
            VStack(alignment: .leading, spacing: LAASpace.s4 * scale) {
                whoGroup
                if let trailingStatus {
                    trailingStatusView(trailingStatus)
                }
            }
        } else {
            HStack(alignment: .center, spacing: LAASpace.s12 * scale) {
                whoGroup
                Spacer(minLength: LAASpace.s8 * scale)
                if let trailingStatus {
                    trailingStatusView(trailingStatus)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .frame(minHeight: LAASpace.s16 * scale)
        }
    }

    private var whoGroup: some View {
        HStack(alignment: .center, spacing: LAASpace.s8 * scale) {
            Text(verbatim: shape.glyph)
                .laaTextStyle(.note)
                .fontWeight(.regular)
                .foregroundStyle(shape.color)
                .accessibilityHidden(true)
            Text(verbatim: category)
                .laaTextStyle(.note)
                .fontWeight(.medium)
                .textCase(.uppercase)
                .tracking(LAAType.sectionSize * 0.11)
                .foregroundStyle(LAAColor.secondaryText)
                .lineLimit(isAccessibility ? 2 : 1)
            if let ref = LAAWorkRef.display(ref) {
                Text(verbatim: ref)
                    .laaTextStyle(.note)
                    .fontWeight(.regular)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
                    .fixedSize()
            }
        }
    }

    @ViewBuilder
    private func trailingStatusView(_ status: TrailingStatus) -> some View {
        switch status.kind {
        case .plain:
            Text(verbatim: status.text)
                .laaTextStyle(.note)
                .fontWeight(.regular)
                .monospacedDigit()
                .foregroundStyle(LAAColor.secondaryText)
                .lineLimit(isAccessibility ? 2 : 1)
        case .urgent:
            HStack(alignment: .center, spacing: LAASpace.s4 * scale) {
                Text(verbatim: "▲")
                    .laaTextStyle(.note)
                    .fontWeight(.semibold)
                    .foregroundStyle(LAAColor.attention)
                    .accessibilityHidden(true)
                Text(verbatim: status.text)
                    .laaTextStyle(.note)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.attention)
                    .lineLimit(isAccessibility ? 2 : 1)
            }
        case .waiting:
            HStack(alignment: .center, spacing: LAASpace.s4 * scale) {
                Text(verbatim: "○")
                    .laaTextStyle(.note)
                    .fontWeight(.regular)
                    .foregroundStyle(LAAColor.secondaryText)
                    .accessibilityHidden(true)
                Text(verbatim: status.text)
                    .laaTextStyle(.note)
                    .fontWeight(.regular)
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(isAccessibility ? 2 : 1)
            }
        case .settled:
            HStack(alignment: .center, spacing: LAASpace.s4 * scale) {
                Text(verbatim: "●")
                    .laaTextStyle(.note)
                    .fontWeight(.regular)
                    .foregroundStyle(LAAColor.secondaryText)
                    .accessibilityHidden(true)
                Text(verbatim: status.text)
                    .laaTextStyle(.note)
                    .fontWeight(.regular)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(isAccessibility ? 2 : 1)
            }
        }
    }

    // MARK: Rows 2–3 — Title, summary, optional chosen-image thumbnail

    private var midRow: some View {
        HStack(alignment: .top, spacing: LAASpace.s12 * scale) {
            VStack(alignment: .leading, spacing: LAASpace.s4 * scale) {
                Text(verbatim: title)
                    .laaTextStyle(.body)
                    .fontWeight(titleWeight.fontWeight)
                    .foregroundStyle(selected ? LAAColor.link : LAAColor.text)
                    .lineSpacing(2 * scale)
                    .lineLimit(isAccessibility ? nil : 2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if let summary, !summary.isEmpty {
                    Text(verbatim: summary)
                        .laaTextStyle(.secondary)
                        .fontWeight(.regular)
                        .foregroundStyle(LAAColor.text)
                        .lineSpacing(3 * scale)
                        .lineLimit(isAccessibility ? nil : 2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if hasThumbnail {
                thumbnail()
                    .frame(width: LAADecisionCardMetrics.thumbSize, height: LAADecisionCardMetrics.thumbSize)
                    .clipped()
                    .accessibilityHidden(true)
            }
        }
    }

    // MARK: Row 4 — Key line and source (+ image glyph)

    @ViewBuilder
    private var footRow: some View {
        if isAccessibility {
            VStack(alignment: .leading, spacing: LAASpace.s4 * scale) {
                if let keyLine { keyLineView(keyLine) }
                if source?.isEmpty == false || showsImageGlyph { sourceGroup }
            }
        } else {
            LAADecisionFootLayout(spacing: LAASpace.s12 * scale, trailingMaxShare: 0.42) {
                Group {
                    if let keyLine {
                        keyLineView(keyLine)
                    } else {
                        Color.clear.frame(width: 0, height: 0)
                    }
                }
                Group {
                    if source?.isEmpty == false || showsImageGlyph {
                        sourceGroup
                    } else {
                        Color.clear.frame(width: 0, height: 0)
                    }
                }
            }
            .frame(minHeight: 18 * scale)
        }
    }

    private func keyLineView(_ line: KeyLine) -> some View {
        HStack(alignment: .center, spacing: LAASpace.s8 * scale) {
            if line.checked {
                LAAIconImage(.check, size: LAAIconSize.inline * scale)
                    .foregroundStyle(LAAColor.secondaryText)
            }
            Text(verbatim: line.key)
                .laaTextStyle(.note)
                .fontWeight(.regular)
                .foregroundStyle(LAAColor.secondaryText)
                .fixedSize(horizontal: !isAccessibility, vertical: false)
            Text(verbatim: line.value)
                .laaTextStyle(.secondary)
                .fontWeight(.medium)
                .foregroundStyle(LAAColor.text)
                .lineLimit(isAccessibility ? nil : 1)
                .multilineTextAlignment(.leading)
        }
    }

    private var sourceGroup: some View {
        HStack(alignment: .center, spacing: LAASpace.s8 * scale) {
            if let source, !source.isEmpty {
                Text(verbatim: source)
                    .laaTextStyle(.note)
                    .fontWeight(.regular)
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(isAccessibility ? nil : 1)
            }
            if showsImageGlyph {
                LAAIconImage(.image, size: LAAIconSize.inline * scale)
                    .foregroundStyle(LAAColor.secondaryText)
                    .accessibilityIdentifier("work.decision.row.photo")
            }
        }
    }

    // MARK: Row 5 — State note (+ optional sibling action)

    private func plainNoteRow(_ note: Note) -> some View {
        noteTextContent(note)
            .frame(maxWidth: .infinity, minHeight: LAASpace.s16 * scale, alignment: .leading)
    }

    private var decisionHitMinHeight: CGFloat {
        desktop ? LAACanvas.mac.touchTarget : LAASpacing.minimumTouchTarget
    }

    @ViewBuilder
    private func noteWithActionRow(note: Note, action: NoteAction) -> some View {
        if let secondary = note.secondaryAction {
            VStack(alignment: .leading, spacing: LAASpace.s4 * scale) {
                noteTextContent(note, allowMultiLine: true)
                    .frame(maxWidth: .infinity, minHeight: decisionHitMinHeight, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: open)
                HStack(alignment: .center, spacing: LAASpace.s16 * scale) {
                    if !isAccessibility { Spacer(minLength: 0) }
                    secondaryActionButton(secondary)
                        .fixedSize(horizontal: true, vertical: false)
                    resendButton(action)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if isAccessibility {
            VStack(alignment: .leading, spacing: LAASpace.s4 * scale) {
                noteTextContent(note)
                    .frame(maxWidth: .infinity, minHeight: decisionHitMinHeight, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: open)
                resendButton(action)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .center, spacing: LAASpace.s12 * scale) {
                noteTextContent(note)
                    .frame(maxWidth: .infinity, minHeight: decisionHitMinHeight, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: open)
                resendButton(action)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    @ViewBuilder
    private func noteTextContent(_ note: Note, allowMultiLine: Bool = false) -> some View {
        if isAccessibility {
            VStack(alignment: .leading, spacing: LAASpace.s4 * scale) {
                if let warning = note.warning, !warning.isEmpty {
                    warningLabel(warning)
                }
                if let text = note.text, !text.isEmpty {
                    Text(verbatim: text)
                        .laaTextStyle(.note)
                        .fontWeight(.regular)
                        .foregroundStyle(LAAColor.secondaryText)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            HStack(alignment: allowMultiLine ? .firstTextBaseline : .center, spacing: LAASpace.s8 * scale) {
                if let warning = note.warning, !warning.isEmpty {
                    warningLabel(warning)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if let text = note.text, !text.isEmpty {
                    Text(verbatim: text)
                        .laaTextStyle(.note)
                        .fontWeight(.regular)
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(allowMultiLine ? 2 : 1)
                        .multilineTextAlignment(.leading)
                }
            }
        }
    }

    private func warningLabel(_ warning: String) -> some View {
        HStack(alignment: .center, spacing: LAASpace.s4 * scale) {
            Text(verbatim: "▲")
                .laaTextStyle(.note)
                .fontWeight(.semibold)
                .foregroundStyle(LAAColor.attention)
                .accessibilityHidden(true)
            Text(verbatim: warning)
                .laaTextStyle(.note)
                .fontWeight(.semibold)
                .foregroundStyle(LAAColor.attention)
        }
    }

    private func secondaryActionButton(_ action: NoteAction) -> some View {
        Button(action: action.action) {
            Text(verbatim: action.label)
                .laaTextStyle(.secondary)
                .underline()
                .foregroundStyle(LAAColor.secondaryText)
                .frame(minHeight: decisionHitMinHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(LAADecisionPressStyle())
        .disabled(action.disabled)
        .accessibilityIdentifier(action.identifier)
    }

    private func resendButton(_ action: NoteAction) -> some View {
        Button(action: action.action) {
            HStack(alignment: .center, spacing: LAASpace.s4 * scale) {
                if let icon = action.icon {
                    LAAIconImage(icon, size: LAAIconSize.inline * scale)
                        .foregroundStyle(action.disabled ? LAAColor.secondaryText : LAAColor.link)
                }
                Text(verbatim: action.label)
                    .laaTextStyle(.secondary)
                    .fontWeight(.medium)
                    .foregroundStyle(action.disabled ? LAAColor.secondaryText : LAAColor.link)
            }
            .frame(minHeight: decisionHitMinHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(LAADecisionPressStyle())
        .disabled(action.disabled)
        .accessibilityIdentifier(action.identifier)
    }
}

/// Keeps the trailing source within `trailingMaxShare` (42%) of the row width when both
/// key line and source are present, so the recommended/answer value keeps at least 58%.
private struct LAADecisionFootLayout: Layout {
    let spacing: CGFloat
    let trailingMaxShare: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let width = proposal.width ?? 0
        let trailingIntrinsic = subviews[1].sizeThatFits(.unspecified)
        let leadingIntrinsic = subviews[0].sizeThatFits(.unspecified)
        let hasTrailing = trailingIntrinsic.width > 0.5
        let hasLeading = leadingIntrinsic.width > 0.5

        if !hasTrailing {
            let leadingSize = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
            return CGSize(width: proposal.width ?? leadingSize.width, height: leadingSize.height)
        }
        if !hasLeading {
            let trailingSize = subviews[1].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
            return CGSize(width: proposal.width ?? trailingSize.width, height: trailingSize.height)
        }

        let maxTrailing = width > 0 ? floor(width * trailingMaxShare) : trailingIntrinsic.width
        let trailingWidth = min(trailingIntrinsic.width, maxTrailing)
        let trailingSize = subviews[1].sizeThatFits(ProposedViewSize(width: trailingWidth, height: nil))
        let leadingAvailable = max(0, width - trailingSize.width - spacing)
        let leadingSize = subviews[0].sizeThatFits(ProposedViewSize(width: width > 0 ? leadingAvailable : nil, height: nil))
        return CGSize(width: width > 0 ? width : leadingSize.width + spacing + trailingSize.width,
                      height: max(leadingSize.height, trailingSize.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let trailingIntrinsic = subviews[1].sizeThatFits(.unspecified)
        let leadingIntrinsic = subviews[0].sizeThatFits(.unspecified)
        let hasTrailing = trailingIntrinsic.width > 0.5
        let hasLeading = leadingIntrinsic.width > 0.5

        if !hasTrailing {
            let size = subviews[0].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            subviews[0].place(
                at: CGPoint(x: bounds.minX, y: bounds.midY - size.height / 2),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: size.height)
            )
            subviews[1].place(at: bounds.origin, proposal: .zero)
            return
        }
        if !hasLeading {
            let size = subviews[1].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            subviews[0].place(at: bounds.origin, proposal: .zero)
            subviews[1].place(
                at: CGPoint(x: bounds.maxX - size.width, y: bounds.midY - size.height / 2),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: size.width, height: size.height)
            )
            return
        }

        let maxTrailing = floor(bounds.width * trailingMaxShare)
        let trailingWidth = min(trailingIntrinsic.width, maxTrailing)
        let trailingSize = subviews[1].sizeThatFits(ProposedViewSize(width: trailingWidth, height: nil))
        let leadingWidth = max(0, bounds.width - trailingSize.width - spacing)
        let leadingSize = subviews[0].sizeThatFits(ProposedViewSize(width: leadingWidth, height: nil))

        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.midY - leadingSize.height / 2),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: leadingWidth, height: leadingSize.height)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.maxX - trailingSize.width, y: bounds.midY - trailingSize.height / 2),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: trailingSize.width, height: trailingSize.height)
        )
    }
}

/// Eyebrow section header (`OPEN` left, tabular count right) per `SPEC.md` §A.
/// Uppercase + 0.11em tracking applies to English eyebrow labels; Japanese labels stay at 0 tracking.
struct LAADecisionSectionHeader: View {
    let title: String
    var count: Int? = nil
    var urgent: Bool = false

    private var scale: CGFloat { LAADecisionCardMetrics.scale }
    private var isASCII: Bool { title.allSatisfy(\.isASCII) }

    var body: some View {
        HStack(alignment: .center, spacing: LAASpace.s8 * scale) {
            Text(verbatim: title)
                .laaTextStyle(.note)
                .fontWeight(.medium)
                .textCase(isASCII ? .uppercase : nil)
                .tracking(isASCII ? LAAType.sectionSize * 0.11 : 0)
                .foregroundStyle(urgent ? LAAColor.attention : LAAColor.secondaryText)
                .lineLimit(1)
            Spacer(minLength: LAASpace.s8 * scale)
            if let count {
                Text(verbatim: "\(count)")
                    .laaTextStyle(.note)
                    .fontWeight(.regular)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
            }
        }
        .frame(minHeight: LAASpace.s16 * scale)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Folded section header (`ANSWERED`, tabular count, icon-only caret 16) per `SPEC.md` §A.
/// The entire header is the 44pt (Mac 28pt) hit target.
struct LAADecisionFoldHeader: View {
    let title: String
    let count: Int
    let expanded: Bool
    let identifier: String
    let toggle: () -> Void

    @Environment(\.laaDesktop) private var desktop
    private var scale: CGFloat { LAADecisionCardMetrics.scale }
    private var isASCII: Bool { title.allSatisfy(\.isASCII) }

    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .center, spacing: LAASpace.s8 * scale) {
                Text(verbatim: title)
                    .laaTextStyle(.note)
                    .fontWeight(.medium)
                    .textCase(isASCII ? .uppercase : nil)
                    .tracking(isASCII ? LAAType.sectionSize * 0.11 : 0)
                    .foregroundStyle(LAAColor.secondaryText)
                Spacer(minLength: LAASpace.s8 * scale)
                Text(verbatim: "\(count)")
                    .laaTextStyle(.note)
                    .fontWeight(.regular)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
                LAAIconImage(.back, size: LAAIconSize.inline * scale)
                    .foregroundStyle(LAAColor.secondaryText)
                    .rotationEffect(.degrees(expanded ? 270 : 180))
                    .accessibilityHidden(true)
            }
            .frame(minHeight: desktop ? LAACanvas.mac.touchTarget : LAASpacing.minimumTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .textCase(nil)
        .accessibilityLabel(Text(verbatim: "\(title)、\(count)件"))
        .accessibilityValue(Text(verbatim: expanded ? "Expanded" : "Collapsed"))
        .accessibilityHint(Text(verbatim: expanded ? "Collapse" : "Expand"))
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier(identifier)
    }
}

/// Mac list + detail split for the four decision boards (`SPEC.md` §A):
/// card column 432 (400–480) on `bg`, 1px `rule` vertical line, detail on `bg` to its right.
struct LAADecisionListDetail<List: View, Detail: View>: View {
    @ViewBuilder var list: () -> List
    @ViewBuilder var detail: () -> Detail

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                list()
                    .frame(width: LAADecisionCardMetrics.macListColumnWidth(available: proxy.size.width))
                    .frame(maxHeight: .infinity)
                    .background(LAAColor.background)
                Rectangle()
                    .fill(LAAColor.separator)
                    .frame(width: LAAStroke.rule)
                    .accessibilityHidden(true)
                detail()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(LAAColor.background)
            }
        }
    }
}
#endif
