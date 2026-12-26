#if LAA_BUILD
import LAAKit
import SwiftUI

/// Scannable, low-cognitive-load card for automated Chat completion reports
/// and proactive alerts.
///
/// Uses the conversation’s glass setting or `LAAColor.surface`, 1px `rule`
/// border, `LAARadius.card` corners, internal 1px dividers (no nested cards,
/// no shadows, no pill chips), calm editorial hierarchy with open
/// line spacing, and full original Markdown / technical references tucked
/// behind a single secondary disclosure.
struct LAAChatDigestCard: View {
    let messageID: String
    let model: LAAChatDigestCardModel
    var gatewayResolver: GatewayMediaDataURLResolver? = nil

    static var embeddedSpacing: CGFloat { LAASpace.s12 * LAAType.platformScale }

    @Environment(\.chatRowDisclosure) private var disclosure
    @Environment(\.laaBubble) private var bubble
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @State private var localItemsExpanded: (id: String, value: Bool)?
    @State private var localDetailsExpanded: (id: String, value: Bool)?
    @State private var detailsRevision: UInt64 = 0

    private var scale: CGFloat { LAAType.platformScale }
    private var padH: CGFloat { LAASpace.s16 * scale }
    private var padV: CGFloat { LAASpace.s12 * scale }
    private var itemPadV: CGFloat { LAASpace.s16 * scale }

    private var itemsKey: String { "digest-items:" + messageID }
    private var detailsKey: String { "digest-details:" + messageID }

    private var itemsExpanded: Bool {
        if let local = localItemsExpanded, local.id == messageID { return local.value }
        return disclosure?.isExpanded(itemsKey, default: false) ?? false
    }

    /// Ordinary assistant replies open on the full formatted reply by default;
    /// fixed reports and alerts keep the collapsed summary default.
    static func defaultDetailsExpanded(_ model: LAAChatDigestCardModel) -> Bool {
        model.kind == .reply
    }

    /// Only reply cards toggle their disclosure from the card header; fixed
    /// reports keep the footer `Details` control.
    static func canToggleDetailsInHeader(_ model: LAAChatDigestCardModel) -> Bool {
        model.kind == .reply
    }

    static func replyHeaderStateLabel(isExpanded: Bool) -> String {
        isExpanded ? "FULL TEXT" : "SUMMARY"
    }

    static func replyHeaderActionLabel(isExpanded: Bool) -> String {
        isExpanded ? "Collapse" : "Expand"
    }

    static func replyHeaderAccessibilityLabel(isExpanded: Bool) -> String {
        isExpanded ? "Full reply" : "Reply summary"
    }

    static func replyHeaderAccessibilityHint(isExpanded: Bool) -> String {
        isExpanded ? "Shows the summary." : "Shows the full reply."
    }

    static func showsFooter(_ model: LAAChatDigestCardModel) -> Bool {
        model.kind != .reply
    }

    private var detailsExpanded: Bool {
        // Reading the revision registers the SwiftUI dependency so a toggle
        // redraws even though the disclosure store itself is not observable.
        _ = detailsRevision
        let defaultValue = Self.defaultDetailsExpanded(model)
        if let disclosure = disclosure {
            return disclosure.isExpanded(detailsKey, default: defaultValue)
        }
        if let local = localDetailsExpanded, local.id == messageID { return local.value }
        return defaultValue
    }

    private var hiddenItemCount: Int {
        max(0, model.items.count - model.initialVisibleItemCount)
    }

    private var visibleItems: [LAAChatDigestItem] {
        if itemsExpanded || hiddenItemCount == 0 {
            return model.items
        }
        return Array(model.items.prefix(model.initialVisibleItemCount))
    }

    private var footerMinHeight: CGFloat {
        #if targetEnvironment(macCatalyst)
        LAAControl.Mac.iconButton.visual * scale
        #else
        LAASpacing.minimumTouchTarget
        #endif
    }

    var body: some View {
        // A long reply in glass is still an employee turn. Trace the same
        // corners as short prose; reports and alerts keep their card shape.
        let radius = model.kind == .reply && bubble == .glass
            ? LAATranscriptMetrics.ownerBubbleRadius : LAARadius.card * scale
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let showsExpandedReplyOnly = model.kind == .reply && detailsExpanded
        VStack(alignment: .leading, spacing: 0) {
            if Self.canToggleDetailsInHeader(model) {
                replyHeaderButton
            } else {
                headerRow
                    .padding(.horizontal, padH)
                    .padding(.vertical, padV)
            }

            if showsExpandedReplyOnly {
                ruleLine
                expandedDisclosureSection
                    .padding(.horizontal, padH)
                    .padding(.vertical, itemPadV)
            } else {
                if let headline = model.headline, !headline.isEmpty {
                    ruleLine
                    Text(verbatim: headline)
                        .laaTextStyle(.body)
                        .lineSpacing(LAASpace.s4 * scale)
                        .foregroundStyle(LAAColor.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .padding(.horizontal, padH)
                        .padding(.vertical, itemPadV)
                        .accessibilityIdentifier("chat.digest.headline")
                }

                if !visibleItems.isEmpty {
                    ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                        if index == 0 {
                            ruleLine
                        } else {
                            ruleLine
                                .padding(.horizontal, padH)
                        }
                        itemRow(item, isSingle: model.items.count == 1 && model.headline == nil)
                            .padding(.horizontal, padH)
                            .padding(.vertical, itemPadV)
                            .accessibilityIdentifier("chat.digest.item")
                    }
                }

                if !model.links.isEmpty {
                    ruleLine
                        .padding(.horizontal, padH)
                    linksRow(model.links)
                        .padding(.horizontal, padH)
                        .padding(.vertical, LAASpace.s8 * scale)
                }

                if !detailsExpanded, let inlineMedia = model.inlineMediaMarkdown, !inlineMedia.isEmpty {
                    ruleLine
                        .padding(.horizontal, padH)
                    MarkdownText(
                        source: inlineMedia,
                        gatewayMediaDataURL: gatewayResolver.map { resolver in
                            { path in await resolver.dataURL(for: path) }
                        }
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, padH)
                    .padding(.vertical, padV)
                    .accessibilityIdentifier("chat.digest.media")
                }

                if Self.showsFooter(model) {
                    ruleLine
                    footerBar
                        .padding(.horizontal, padH)
                }

                if detailsExpanded {
                    ruleLine
                    expandedDisclosureSection
                        .padding(.horizontal, padH)
                        .padding(.vertical, padV)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .laaChatReadingSurface(model.kind.readingTone, radius: radius, fallback: LAAColor.surface)
        .overlay {
            shape.strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule * scale)
                .accessibilityHidden(true)
        }
        .overlay(alignment: .leading) {
            if model.kind.isUrgent {
                Rectangle()
                    .fill(LAAColor.attention)
                    .frame(width: LAAStroke.ruleStrong * scale)
                    .padding(.vertical, LAASpace.s16 * scale)
                    .accessibilityHidden(true)
            }
        }
        .clipShape(shape)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.digest.card")
    }

    // MARK: - Header

    /// Reply header: the whole row is the disclosure toggle (`FULL TEXT` /
    /// `SUMMARY` plus `Collapse` / `Expand` and a chevron). No glyph, no trail
    /// metadata, no pill chip, no hover fill.
    private var replyHeaderButton: some View {
        Button(action: toggleDetails) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: LAASpace.s8 * scale) {
                    replyHeaderStateText
                    Spacer(minLength: LAASpace.s8 * scale)
                    replyHeaderActionCluster
                }
                VStack(alignment: .leading, spacing: LAASpace.s4 * scale) {
                    replyHeaderStateText
                    replyHeaderActionCluster
                }
            }
            .padding(.horizontal, padH)
            .padding(.vertical, LAASpace.s4 * scale)
            .frame(maxWidth: .infinity, minHeight: footerMinHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: Self.replyHeaderAccessibilityLabel(isExpanded: detailsExpanded)))
        .accessibilityValue(detailsExpanded ? LAACopy.groupStaffExpanded : LAACopy.groupStaffCollapsed)
        .accessibilityHint(Text(verbatim: Self.replyHeaderAccessibilityHint(isExpanded: detailsExpanded)))
        .accessibilityIdentifier("chat.digest.header.toggle")
    }

    private var replyHeaderStateText: some View {
        Text(verbatim: Self.replyHeaderStateLabel(isExpanded: detailsExpanded))
            .laaTextStyle(.section)
            .fontWeight(.semibold)
            .tracking(LAAType.sectionSize * 0.11)
            .foregroundStyle(LAAColor.secondaryText)
    }

    private var replyHeaderActionCluster: some View {
        HStack(spacing: LAASpace.s4 * scale) {
            Text(verbatim: Self.replyHeaderActionLabel(isExpanded: detailsExpanded))
                .laaTextStyle(.note)
                .fontWeight(.medium)
                .foregroundStyle(LAAColor.link)
            Image(systemName: detailsExpanded ? "chevron.up" : "chevron.down")
                .font(.system(size: LAAType.sectionSize, weight: .regular))
                .foregroundStyle(LAAColor.link)
                .accessibilityHidden(true)
        }
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: LAASpace.s8 * scale) {
            Text(verbatim: model.kind.glyph)
                .laaTextStyle(.note)
                .foregroundStyle(glyphColor)
                .accessibilityHidden(true)
            Text(verbatim: model.kind.eyebrow)
                .laaTextStyle(.note)
                .fontWeight(.semibold)
                .tracking(LAAType.sectionSize * 0.11)
                .foregroundStyle(model.kind.isUrgent ? LAAColor.attention : LAAColor.secondaryText)
            Spacer(minLength: LAASpace.s8 * scale)
            if let trail = model.trailMeta, !trail.isEmpty {
                Text(verbatim: trail)
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(model.kind.isUrgent ? LAAColor.attention : LAAColor.secondaryText)
                    .fixedSize()
            }
        }
    }

    private var glyphColor: Color {
        switch model.kind {
        case .completionReport, .recoveryAlert: LAAColor.positive
        case .importantAlert: LAAColor.attention
        case .reply: LAAColor.secondaryText
        }
    }

    // MARK: - Item Row

    private func itemRow(_ item: LAAChatDigestItem, isSingle: Bool) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s8 * scale) {
            if let badge = item.badge, !badge.isEmpty {
                HStack(spacing: LAASpace.s4 * scale) {
                    Text(verbatim: "●")
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.positive)
                        .accessibilityHidden(true)
                    Text(verbatim: badge)
                        .laaTextStyle(.note)
                        .fontWeight(.semibold)
                        .tracking(LAAType.sectionSize * 0.11)
                        .foregroundStyle(LAAColor.secondaryText)
                }
            }

            Text(verbatim: item.title)
                .laaTextStyle(.rowTitle)
                .fontWeight(.medium)
                .lineSpacing(LAASpace.s4 * scale)
                .foregroundStyle(LAAColor.text)
                .lineLimit(isSingle ? 5 : 3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            if let summary = item.summary, !summary.isEmpty {
                Text(verbatim: summary)
                    .laaTextStyle(.secondary)
                    .lineSpacing(LAASpace.s4 * scale)
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(isSingle ? 6 : 3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            if !item.metaTags.isEmpty {
                Text(verbatim: item.metaTags.joined(separator: " · "))
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1)
            }

            if !item.links.isEmpty {
                linksRow(item.links)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func linksRow(_ links: [LAAChatDigestLink]) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s4 * scale) {
            ForEach(links) { link in
                Button {
                    openURL(link.url)
                } label: {
                    HStack(spacing: LAASpace.s4 * scale) {
                        Text(verbatim: link.label)
                            .laaTextStyle(.secondary)
                            .underline()
                            .foregroundStyle(LAAColor.link)
                            .lineLimit(1)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: LAAType.sectionSize, weight: .regular))
                            .foregroundStyle(LAAColor.link)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: footerMinHeight, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: link.label))
                .accessibilityAddTraits(.isLink)
            }
        }
    }

    // MARK: - Footer Controls

    private var footerBar: some View {
        HStack(spacing: LAASpace.s12 * scale) {
            if hiddenItemCount > 0, Self.showsFooter(model) {
                Button(action: toggleItems) {
                    HStack(spacing: LAASpace.s4 * scale) {
                        Text(verbatim: itemsExpanded ? "Collapse" : "+\(hiddenItemCount) more")
                            .laaTextStyle(.note)
                            .fontWeight(.medium)
                            .monospacedDigit()
                            .foregroundStyle(LAAColor.link)
                        Image(systemName: itemsExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: LAAType.sectionSize, weight: .regular))
                            .foregroundStyle(LAAColor.link)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: footerMinHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(itemsExpanded ? LAACopy.groupStaffExpanded : LAACopy.groupStaffCollapsed)
                .accessibilityIdentifier("chat.digest.more")
            }

            Spacer(minLength: LAASpace.s8 * scale)

            Button(action: toggleDetails) {
                HStack(spacing: LAASpace.s4 * scale) {
                    Text(verbatim: detailsExpanded ? "Collapse" : "Details")
                        .laaTextStyle(.note)
                        .fontWeight(.medium)
                        .foregroundStyle(LAAColor.secondaryText)
                    Image(systemName: detailsExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: LAAType.sectionSize, weight: .regular))
                        .foregroundStyle(LAAColor.secondaryText)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: footerMinHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(detailsExpanded ? LAACopy.groupStaffExpanded : LAACopy.groupStaffCollapsed)
            .accessibilityHint(Text(verbatim: detailsExpanded ? "Collapses the full reply" : "Shows the full formatted reply"))
            .accessibilityIdentifier("chat.digest.details")
        }
    }

    // MARK: - Secondary Disclosure (Original Text + Extracted Technical Details)

    private var expandedDisclosureSection: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12 * scale) {
            if !model.technicalDetails.isEmpty {
                VStack(alignment: .leading, spacing: LAASpace.s4 * scale) {
                    Text(verbatim: "TECHNICAL")
                        .laaTextStyle(.note)
                        .fontWeight(.semibold)
                        .tracking(LAAType.sectionSize * 0.11)
                        .foregroundStyle(LAAColor.secondaryText)
                    ForEach(model.technicalDetails) { detail in
                        Text(verbatim: "\(detail.category): \(detail.value)")
                            .font(.system(size: LAAType.sectionSize, weight: .regular, design: .monospaced))
                            .foregroundStyle(LAAColor.secondaryText)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityIdentifier("chat.digest.technical")
                ruleLine
            }

            MarkdownText(
                source: model.rawMarkdown,
                gatewayMediaDataURL: gatewayResolver.map { resolver in
                    { path in await resolver.dataURL(for: path) }
                }
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
            .accessibilityIdentifier("chat.digest.raw")
        }
    }

    private var ruleLine: some View {
        Rectangle()
            .fill(LAAColor.separator)
            .frame(height: LAAStroke.rule)
            .accessibilityHidden(true)
    }

    // MARK: - Actions

    private func toggleItems() {
        Haptics.selection()
        let next = !itemsExpanded
        disclosure?.willToggle(itemsKey, to: next)
        withAnimation(ConduitMotion.ease(reduceMotion: reduceMotion)) {
            localItemsExpanded = (messageID, next)
        }
    }

    private func toggleDetails() {
        Haptics.selection()
        let next = !detailsExpanded
        disclosure?.willToggle(detailsKey, to: next)
        withAnimation(ConduitMotion.ease(reduceMotion: reduceMotion)) {
            localDetailsExpanded = (messageID, next)
            detailsRevision &+= 1
        }
    }
}

extension LAAChatDigestCardModel.Kind {
    /// The surface each notice reads on; its glyph and label still name it.
    var readingTone: LAAChatReadingTone {
        switch self {
        case .reply: .reply
        case .completionReport, .recoveryAlert: .completion
        case .importantAlert: .urgent
        }
    }
}

/// Inline, dismissible turn/send failure notice rendered above the composer when
/// a connected chat's composer stays enabled (`ComposerBar` hides `shownErrorMessage`
/// while enabled). Styled with LAA DESIGN.md tokens: opaque surface, 1px rule,
/// 2px leading attention accent bar, no filled plum background. Over Liquid
/// Glass bubbles it is the alert's glass plate, in the composer's one group.
struct LAAChatTurnFailureBanner: View {
    let message: String
    let onDismiss: () -> Void

    private var scale: CGFloat { LAAType.platformScale }
    private var dismissTarget: CGFloat {
        #if targetEnvironment(macCatalyst)
        LAAControl.Mac.iconButton.visual * scale
        #else
        LAASpacing.minimumTouchTarget
        #endif
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LAARadius.card * scale, style: .continuous)
        HStack(alignment: .top, spacing: LAASpace.s8 * scale) {
            Text(verbatim: "▲")
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.attention)
                .padding(.top, 2)
                .accessibilityHidden(true)

            Text(verbatim: message)
                .laaTextStyle(.secondary)
                .lineSpacing(LAASpace.s4 * scale)
                .foregroundStyle(LAAColor.text)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("chat.turn.failure.message")

            Button(action: onDismiss) {
                LAAIconImage(.close, size: LAAIconSize.inline * LAAType.platformScale)
                    .foregroundStyle(LAAColor.secondaryText)
                    .frame(width: dismissTarget, height: dismissTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "Dismiss"))
            .accessibilityIdentifier("chat.turn.failure.dismiss")
        }
        .padding(.leading, LAASpace.s16 * scale)
        .padding(.trailing, LAASpace.s8 * scale)
        .padding(.vertical, LAASpace.s8 * scale)
        .laaChatReadingSurface(.urgent, radius: LAARadius.card * scale, fallback: LAAColor.surface)
        .overlay {
            shape.strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule * scale)
                .accessibilityHidden(true)
        }
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(LAAColor.attention)
                .frame(width: LAAStroke.ruleStrong * scale)
                .padding(.vertical, LAASpace.s12 * scale)
                .accessibilityHidden(true)
        }
        .clipShape(shape)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.turn.failure")
    }
}
#endif
