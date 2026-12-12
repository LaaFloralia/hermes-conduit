#if LAA_BUILD
import LAAKit
import SwiftUI
import UIKit

/// Visual collapse helper for owner-sent messages in Chat and Work Sessions.
///
/// Only the visual presentation is collapsed to a 1–2 line preview by default;
/// underlying transcript storage, Bridge/API history, copy/reply/quote actions,
/// and agent search/context always keep 100% of the full original text.
enum LAAOwnerMessageCollapse {
    /// Maximum visual lines shown while a sent message is collapsed.
    static let previewLineLimit = 2

    /// Prefix cap for line counting so very long voice dictations stay O(1)
    /// while still measuring real wrapped lines deterministically.
    private static let measurementPrefixLimit = 1500
    private static let measurementCacheLimit = 256

    private enum CachedOutcome {
        case fits
        case collapsed(cutLength: Int)
    }

    private struct CacheKey: Hashable {
        let sampleText: String
        let fontName: String
        let pointSize: CGFloat
        let lineSpacing: CGFloat
        let maxWidth: Int
        let maxLines: Int
        let styleSignature: Int
    }

    @MainActor
    private static var measurementCache: [CacheKey: CachedOutcome] = [:]
    @MainActor
    private static var measurementCacheOrder: [CacheKey] = []

    static func disclosureKey(for id: String) -> String {
        "owner-msg:" + id
    }

    /// Result of measuring an owner's message at a concrete bubble text width.
    struct Measurement {
        let exceedsPreview: Bool
        /// Visual slice of at most `previewLineLimit` lines with a trailing
        /// ellipsis when `exceedsPreview` is true; nil when the message fits.
        let collapsedPreview: NSAttributedString?
    }

    /// Measures using the same TextKit 2 engine and line-box styling as
    /// `SelectableTextCanvas` / `OwnerVerbatimText` so Japanese/English wrapping,
    /// Dynamic Type, inline mention icons, and explicit line breaks match
    /// pixel-for-pixel.
    @MainActor
    static func measure(
        attributed: NSAttributedString,
        font: UIFont,
        textColor: UIColor,
        lineSpacing: CGFloat = 4,
        maxWidth: CGFloat,
        maxLines: Int = previewLineLimit
    ) -> Measurement {
        guard attributed.length > 0, maxWidth > 1, maxLines > 0 else {
            return Measurement(exceedsPreview: false, collapsedPreview: nil)
        }

        let wasCapped = attributed.length > measurementPrefixLimit
        let sampleLength = wasCapped
            ? (attributed.string as NSString).rangeOfComposedCharacterSequence(at: measurementPrefixLimit - 1).upperBound
            : attributed.length
        let sample = wasCapped
            ? attributed.attributedSubstring(from: NSRange(location: 0, length: min(sampleLength, attributed.length)))
            : attributed

        let cacheKey = CacheKey(
            sampleText: sample.string,
            fontName: font.fontName,
            pointSize: font.pointSize,
            lineSpacing: lineSpacing,
            maxWidth: Int((maxWidth * 2).rounded()),
            maxLines: maxLines,
            styleSignature: layoutStyleSignature(for: sample)
        )
        if let cached = measurementCache[cacheKey] {
            switch cached {
            case .fits:
                return Measurement(exceedsPreview: false, collapsedPreview: nil)
            case .collapsed(let cutLength):
                return Measurement(
                    exceedsPreview: true,
                    collapsedPreview: slicedPreview(from: sample, cutLength: cutLength, font: font, textColor: textColor)
                )
            }
        }

        let styled = styledForMeasurement(sample, font: font, lineSpacing: lineSpacing)
        let storage = NSTextContentStorage()
        let layoutManager = NSTextLayoutManager()
        let container = NSTextContainer(size: CGSize(width: maxWidth, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = 0
        container.lineBreakMode = .byWordWrapping
        layoutManager.textContainer = container
        storage.addTextLayoutManager(layoutManager)
        storage.primaryTextLayoutManager = layoutManager
        storage.attributedString = styled

        var totalLines = 0
        var previewEndOffset = 0
        var previewSecondLineRange: NSRange?
        var exceeded = false

        layoutManager.enumerateTextLayoutFragments(
            from: layoutManager.documentRange.location,
            options: [.ensuresLayout]
        ) { fragment in
            let fragmentStart = storage.offset(
                from: storage.documentRange.location,
                to: fragment.rangeInElement.location
            )
            let lineFragments = fragment.textLineFragments
            if lineFragments.isEmpty {
                totalLines += 1
                if totalLines > maxLines {
                    exceeded = true
                    return false
                }
                let fragmentEnd = storage.offset(
                    from: storage.documentRange.location,
                    to: fragment.rangeInElement.endLocation
                )
                previewEndOffset = max(previewEndOffset, fragmentEnd)
                return true
            }
            for line in lineFragments {
                totalLines += 1
                if totalLines > maxLines {
                    exceeded = true
                    return false
                }
                let rangeInDoc = NSRange(
                    location: fragmentStart + line.characterRange.location,
                    length: line.characterRange.length
                )
                previewEndOffset = max(previewEndOffset, NSMaxRange(rangeInDoc))
                if totalLines == maxLines {
                    previewSecondLineRange = rangeInDoc
                }
            }
            return true
        }

        if wasCapped && !exceeded {
            exceeded = true
        }
        guard exceeded else {
            storeCachedOutcome(.fits, for: cacheKey)
            return Measurement(exceedsPreview: false, collapsedPreview: nil)
        }

        let cutLength = computeCollapsedCutLength(
            from: sample,
            previewEndOffset: previewEndOffset,
            lastVisibleLineRange: previewSecondLineRange,
            font: font,
            textColor: textColor,
            lineSpacing: lineSpacing,
            maxWidth: maxWidth,
            maxLines: maxLines
        )
        storeCachedOutcome(.collapsed(cutLength: cutLength), for: cacheKey)
        let preview = slicedPreview(from: sample, cutLength: cutLength, font: font, textColor: textColor)
        return Measurement(exceedsPreview: true, collapsedPreview: preview)
    }

    @MainActor
    private static func storeCachedOutcome(_ outcome: CachedOutcome, for key: CacheKey) {
        if measurementCache[key] == nil {
            if measurementCacheOrder.count >= measurementCacheLimit,
               let evicted = measurementCacheOrder.first {
                measurementCacheOrder.removeFirst()
                measurementCache.removeValue(forKey: evicted)
            }
            measurementCacheOrder.append(key)
        }
        measurementCache[key] = outcome
    }

    private static func layoutStyleSignature(for sample: NSAttributedString) -> Int {
        var hasher = Hasher()
        let fullRange = NSRange(location: 0, length: sample.length)
        sample.enumerateAttribute(.font, in: fullRange, options: []) { value, range, _ in
            if let f = value as? UIFont {
                hasher.combine(range.location)
                hasher.combine(range.length)
                hasher.combine(f.fontName)
                hasher.combine(f.pointSize)
            }
        }
        sample.enumerateAttribute(.attachment, in: fullRange, options: []) { value, range, _ in
            if let attachment = value as? NSTextAttachment {
                hasher.combine(range.location)
                hasher.combine(range.length)
                hasher.combine(attachment.bounds.width)
                hasher.combine(attachment.bounds.height)
            }
        }
        return hasher.finalize()
    }

    private static func slicedPreview(
        from source: NSAttributedString,
        cutLength: Int,
        font: UIFont,
        textColor: UIColor
    ) -> NSAttributedString {
        let clamped = min(max(cutLength, 0), source.length)
        let result = NSMutableAttributedString()
        if clamped > 0 {
            result.append(source.attributedSubstring(from: NSRange(location: 0, length: clamped)))
        }
        result.append(NSAttributedString(
            string: "…",
            attributes: [.font: font, .foregroundColor: textColor]
        ))
        return result
    }

    @MainActor
    static func exceedsPreviewLines(
        text: String,
        font: UIFont,
        lineSpacing: CGFloat = 4,
        maxWidth: CGFloat,
        maxLines: Int = previewLineLimit
    ) -> Bool {
        let shown = OwnerVerbatimText.displayed(text)
        guard !shown.isEmpty else { return false }
        let attributed = NSAttributedString(string: shown, attributes: [.font: font])
        return measure(
            attributed: attributed,
            font: font,
            textColor: .label,
            lineSpacing: lineSpacing,
            maxWidth: maxWidth,
            maxLines: maxLines
        ).exceedsPreview
    }

    private static func styledForMeasurement(
        _ source: NSAttributedString,
        font: UIFont,
        lineSpacing: CGFloat
    ) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: source)
        let fullRange = NSRange(location: 0, length: mutable.length)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.lineBreakMode = .byWordWrapping
        mutable.addAttribute(.paragraphStyle, value: paragraph, range: fullRange)
        mutable.enumerateAttribute(.font, in: fullRange, options: []) { value, subrange, _ in
            if value == nil {
                mutable.addAttribute(.font, value: font, range: subrange)
            }
        }
        return LAAReadingStyle.lineBoxed(mutable)
    }

    /// Computes the UTF-16 cut offset into `source` so `slicedPreview` fits
    /// cleanly within `maxLines` with a trailing `"…"` that never spills onto line `maxLines + 1`.
    @MainActor
    private static func computeCollapsedCutLength(
        from source: NSAttributedString,
        previewEndOffset: Int,
        lastVisibleLineRange: NSRange?,
        font: UIFont,
        textColor: UIColor,
        lineSpacing: CGFloat,
        maxWidth: CGFloat,
        maxLines: Int
    ) -> Int {
        let nsString = source.string as NSString
        var cut = min(max(previewEndOffset, 0), source.length)

        // Trim trailing whitespace/newlines so the ellipsis sits snugly after
        // the last visible word rather than on an empty second line.
        while cut > 0 {
            let seq = nsString.rangeOfComposedCharacterSequence(at: cut - 1)
            let piece = nsString.substring(with: seq)
            if piece.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                cut = seq.location
            } else {
                break
            }
        }

        // Back off a few characters if appending "…" wraps onto line 3.
        let lowerBound = max(0, lastVisibleLineRange?.location ?? 0)
        var attempts = 0
        while cut > lowerBound && attempts < 12 {
            let preview = slicedPreview(from: source, cutLength: cut, font: font, textColor: textColor)
            if fitsWithin(preview, font: font, lineSpacing: lineSpacing, maxWidth: maxWidth, maxLines: maxLines) {
                return cut
            }
            let seq = nsString.rangeOfComposedCharacterSequence(at: cut - 1)
            cut = seq.location
            while cut > lowerBound {
                let prev = nsString.rangeOfComposedCharacterSequence(at: cut - 1)
                let piece = nsString.substring(with: prev)
                if piece.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    cut = prev.location
                } else {
                    break
                }
            }
            attempts += 1
        }
        return cut
    }

    @MainActor
    private static func fitsWithin(
        _ attributed: NSAttributedString,
        font: UIFont,
        lineSpacing: CGFloat,
        maxWidth: CGFloat,
        maxLines: Int
    ) -> Bool {
        let styled = styledForMeasurement(attributed, font: font, lineSpacing: lineSpacing)
        let storage = NSTextContentStorage()
        let layoutManager = NSTextLayoutManager()
        let container = NSTextContainer(size: CGSize(width: maxWidth, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = 0
        container.lineBreakMode = .byWordWrapping
        layoutManager.textContainer = container
        storage.addTextLayoutManager(layoutManager)
        storage.primaryTextLayoutManager = layoutManager
        storage.attributedString = styled

        var totalLines = 0
        layoutManager.enumerateTextLayoutFragments(
            from: layoutManager.documentRange.location,
            options: [.ensuresLayout]
        ) { fragment in
            totalLines += max(fragment.textLineFragments.count, 1)
            return totalLines <= maxLines
        }
        return totalLines <= maxLines
    }
}

private struct LAAOwnerBubbleMaxTextWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = LAATranscriptMetrics.defaultOwnerBubbleTextWidth
}

extension EnvironmentValues {
    /// Available text width inside an owner bubble, measured from the enclosing
    /// `LAATranscriptOwnerTurn` column so overflow detection stays accurate across
    /// iPhone, iPad, and Mac Catalyst window sizes without layout feedback loops.
    var laaOwnerBubbleMaxTextWidth: CGFloat {
        get { self[LAAOwnerBubbleMaxTextWidthKey.self] }
        set { self[LAAOwnerBubbleMaxTextWidthKey.self] = newValue }
    }
}

/// Renders an owner-sent message verbatim (preserving all line breaks, mentions,
/// URLs, and Mac file links), collapsing messages taller than 2 visual lines to
/// a clean 1–2 line preview by default with tap-to-expand / tap-to-collapse.
///
/// Short 1–2 line messages render directly with zero extra chrome.
struct LAAOwnerCollapsibleText: View {
    let text: String
    let disclosureID: String
    var foregroundStyle: Color = LAAColor.text
    var usesAccentSurface = false
    var links: ((String) -> [OwnerVerbatimText.Link])? = nil
    var accessibilityPrefix = "chat.message.user"

    @Environment(\.chatTextSize) private var chatTextSize
    @Environment(\.sizeCategory) private var sizeCategory
    @Environment(\.laaOwnerBubbleMaxTextWidth) private var maxTextWidth
    @Environment(\.chatRowDisclosure) private var disclosure
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Nil until tapped here so a recycled LazyVStack row restores its choice
    /// from `ChatRowDisclosure`.
    @State private var tappedExpanded: Bool?

    private var disclosureKey: String {
        LAAOwnerMessageCollapse.disclosureKey(for: disclosureID)
    }

    private var isExpanded: Bool {
        tappedExpanded ?? disclosure?.isExpanded(disclosureKey, default: false) ?? false
    }

    var body: some View {
        let appearance = chatTextSize.resolving(sizeCategory)
        let font = ChatTypography.font(for: .body, appearance: appearance)
        let color = UIColor(usesAccentSurface ? LAAColor.ownBubbleText : foregroundStyle)
        let linkColor = MarkdownRichPalette.link(usesAccentSurface: usesAccentSurface, usesLAARichContentStyle: true)
        let attributed = OwnerVerbatimText.attributed(
            text,
            font: font,
            color: color,
            usesAccentSurface: usesAccentSurface,
            links: links
        )
        let measurement = LAAOwnerMessageCollapse.measure(
            attributed: attributed,
            font: font,
            textColor: color,
            lineSpacing: 4,
            maxWidth: maxTextWidth
        )

        if !measurement.exceedsPreview {
            HugsIdealWidth {
                OwnerVerbatimText(
                    text: text,
                    foregroundStyle: foregroundStyle,
                    usesAccentSurface: usesAccentSurface,
                    links: links
                )
            }
        } else if isExpanded {
            VStack(alignment: .leading, spacing: LAASpacing.x1) {
                HugsIdealWidth {
                    OwnerVerbatimText(
                        text: text,
                        foregroundStyle: foregroundStyle,
                        usesAccentSurface: usesAccentSurface,
                        links: links
                    )
                }
                Button(action: toggle) {
                    LAAOwnerCollapseToggleLabel(expanded: true)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .padding(.vertical, -4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "折りたたむ"))
                .accessibilityValue(Text(verbatim: "展開"))
                .accessibilityHint(Text(verbatim: "タップして折りたたむ"))
                .accessibilityIdentifier("\(accessibilityPrefix).toggle")
            }
        } else {
            let preview = measurement.collapsedPreview ?? attributed
            Button(action: toggle) {
                VStack(alignment: .leading, spacing: LAASpacing.x1) {
                    HugsIdealWidth {
                        SelectableTextView(
                            attributedText: preview,
                            font: font,
                            textColor: color,
                            lineSpacing: 4,
                            maximumNumberOfLines: LAAOwnerMessageCollapse.previewLineLimit,
                            linkColor: linkColor
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .allowsHitTesting(false)
                    }
                    LAAOwnerCollapseToggleLabel(expanded: false)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: preview.string))
            .accessibilityValue(Text(verbatim: "折りたたみ"))
            .accessibilityHint(Text(verbatim: "タップして全文を表示"))
            .accessibilityIdentifier("\(accessibilityPrefix).toggle")
        }
    }

    private func toggle() {
        Haptics.selection()
        let next = !isExpanded
        disclosure?.willToggle(disclosureKey, to: next)
        withAnimation(ConduitMotion.ease(reduceMotion: reduceMotion)) {
            tappedExpanded = next
        }
    }
}

/// Compact collapsible text for plain-style owner transcripts (such as voice
/// message transcripts in `UserMessageContent`) using SwiftUI `Text`.
struct LAAOwnerCollapsiblePlainText: View {
    let text: String
    let disclosureID: String
    var font: Font = .subheadline
    var textStyle: UIFont.TextStyle = .subheadline
    var foregroundStyle: Color = LAAColor.text
    var accessibilityPrefix = "chat.message.user"

    @Environment(\.sizeCategory) private var sizeCategory
    @Environment(\.laaOwnerBubbleMaxTextWidth) private var maxTextWidth
    @Environment(\.chatRowDisclosure) private var disclosure
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tappedExpanded: Bool?

    private var disclosureKey: String {
        LAAOwnerMessageCollapse.disclosureKey(for: disclosureID)
    }

    private var isExpanded: Bool {
        tappedExpanded ?? disclosure?.isExpanded(disclosureKey, default: false) ?? false
    }

    private var scaledUIFont: UIFont {
        let trait = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(sizeCategory))
        return UIFont.preferredFont(forTextStyle: textStyle, compatibleWith: trait)
    }

    var body: some View {
        let shown = OwnerVerbatimText.displayed(text)
        let isCollapsible = LAAOwnerMessageCollapse.exceedsPreviewLines(
            text: shown,
            font: scaledUIFont,
            lineSpacing: 0,
            maxWidth: maxTextWidth
        )
        if !isCollapsible {
            HugsIdealWidth {
                Text(verbatim: shown)
                    .font(font)
                    .foregroundStyle(foregroundStyle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if isExpanded {
            VStack(alignment: .leading, spacing: LAASpacing.x1) {
                HugsIdealWidth {
                    Text(verbatim: shown)
                        .font(font)
                        .foregroundStyle(foregroundStyle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Button(action: toggle) {
                    LAAOwnerCollapseToggleLabel(expanded: true)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                        .padding(.vertical, -4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "折りたたむ"))
                .accessibilityValue(Text(verbatim: "展開"))
                .accessibilityHint(Text(verbatim: "タップして折りたたむ"))
                .accessibilityIdentifier("\(accessibilityPrefix).toggle")
            }
        } else {
            Button(action: toggle) {
                VStack(alignment: .leading, spacing: LAASpacing.x1) {
                    HugsIdealWidth {
                        Text(verbatim: shown)
                            .font(font)
                            .foregroundStyle(foregroundStyle)
                            .lineLimit(LAAOwnerMessageCollapse.previewLineLimit)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    LAAOwnerCollapseToggleLabel(expanded: false)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: shown))
            .accessibilityValue(Text(verbatim: "折りたたみ"))
            .accessibilityHint(Text(verbatim: "タップして全文を表示"))
            .accessibilityIdentifier("\(accessibilityPrefix).toggle")
        }
    }

    private func toggle() {
        Haptics.selection()
        let next = !isExpanded
        disclosure?.willToggle(disclosureKey, to: next)
        withAnimation(ConduitMotion.ease(reduceMotion: reduceMotion)) {
            tappedExpanded = next
        }
    }
}

private struct LAAOwnerCollapseToggleLabel: View {
    let expanded: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: expanded ? "折りたたむ" : "全文を表示")
                .font(.caption.weight(.medium))
            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                .font(.caption.weight(.medium))
                .accessibilityHidden(true)
        }
        .foregroundStyle(LAAColor.secondaryText)
        .padding(.top, 2)
    }
}
#endif
