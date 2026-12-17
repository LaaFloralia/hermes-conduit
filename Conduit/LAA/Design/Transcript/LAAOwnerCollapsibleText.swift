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

    /// Even a single photo preview exceeds the two-line budget. Decide before
    /// constructing any attachments, without fetching or decoding originals.
    enum Presentation: Equatable { case inline, collapsed, expanded }

    static func presentation(longText: Bool, imageCount: Int, expanded: Bool) -> Presentation {
        guard longText || imageCount > 0 else { return .inline }
        return expanded ? .expanded : .collapsed
    }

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
/// Short text-only messages render directly with zero extra chrome.
struct LAAOwnerCollapsibleText<Files: View>: View {
    let text: String
    let disclosureID: String
    let foregroundStyle: Color
    let usesAccentSurface: Bool
    let links: ((String) -> [OwnerVerbatimText.Link])?
    let accessibilityPrefix: String
    let imageCount: Int
    let files: () -> Files

    init(text: String, disclosureID: String, foregroundStyle: Color = LAAColor.text,
         usesAccentSurface: Bool = false, links: ((String) -> [OwnerVerbatimText.Link])? = nil,
         accessibilityPrefix: String = "chat.message.user", imageCount: Int = 0,
         @ViewBuilder files: @escaping () -> Files = { EmptyView() }) {
        self.text = text
        self.disclosureID = disclosureID
        self.foregroundStyle = foregroundStyle
        self.usesAccentSurface = usesAccentSurface
        self.links = links
        self.accessibilityPrefix = accessibilityPrefix
        self.imageCount = imageCount
        self.files = files
    }

    @Environment(\.chatTextSize) private var chatTextSize
    @Environment(\.sizeCategory) private var sizeCategory
    @Environment(\.laaOwnerBubbleMaxTextWidth) private var maxTextWidth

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

        let preview = measurement.collapsedPreview ?? attributed
        return LAAOwnerDisclosure(disclosureID: disclosureID, accessibilityPrefix: accessibilityPrefix,
                                  imageCount: imageCount, longText: measurement.exceedsPreview, summary: preview.string) {
            HugsIdealWidth {
                SelectableTextView(attributedText: preview, font: font, textColor: color, lineSpacing: 4,
                                   maximumNumberOfLines: LAAOwnerMessageCollapse.previewLineLimit,
                                   linkColor: linkColor)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .allowsHitTesting(false)
            }
        } full: {
            if !text.isEmpty {
                HugsIdealWidth {
                    OwnerVerbatimText(text: text, foregroundStyle: foregroundStyle,
                                      usesAccentSurface: usesAccentSurface, links: links)
                }
            }
            files()
        }
    }
}

/// Compact collapsible text for plain-style owner transcripts (such as voice
/// message transcripts in `UserMessageContent`) using SwiftUI `Text`.
struct LAAOwnerCollapsiblePlainText<Files: View>: View {
    let text: String
    let disclosureID: String
    let font: Font
    let textStyle: UIFont.TextStyle
    let foregroundStyle: Color
    let accessibilityPrefix: String
    let imageCount: Int
    let files: () -> Files

    init(text: String, disclosureID: String, font: Font = .subheadline, textStyle: UIFont.TextStyle = .subheadline,
         foregroundStyle: Color = LAAColor.text, accessibilityPrefix: String = "chat.message.user",
         imageCount: Int = 0, @ViewBuilder files: @escaping () -> Files = { EmptyView() }) {
        self.text = text
        self.disclosureID = disclosureID
        self.font = font
        self.textStyle = textStyle
        self.foregroundStyle = foregroundStyle
        self.accessibilityPrefix = accessibilityPrefix
        self.imageCount = imageCount
        self.files = files
    }

    @Environment(\.sizeCategory) private var sizeCategory
    @Environment(\.laaOwnerBubbleMaxTextWidth) private var maxTextWidth

    private var scaledUIFont: UIFont {
        let trait = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(sizeCategory))
        return UIFont.preferredFont(forTextStyle: textStyle, compatibleWith: trait)
    }

    var body: some View {
        let shown = OwnerVerbatimText.displayed(text)
        let long = LAAOwnerMessageCollapse.exceedsPreviewLines(text: shown, font: scaledUIFont,
                                                              lineSpacing: 0, maxWidth: maxTextWidth)
        let prose = HugsIdealWidth {
            Text(verbatim: shown).font(font).foregroundStyle(foregroundStyle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        return LAAOwnerDisclosure(disclosureID: disclosureID, accessibilityPrefix: accessibilityPrefix,
                                  imageCount: imageCount, longText: long, summary: shown) {
            prose.lineLimit(LAAOwnerMessageCollapse.previewLineLimit).truncationMode(.tail)
        } full: {
            if !shown.isEmpty { prose }
            files()
        }
    }
}

/// One scroll-engine notification, one disclosure key, one lazy subtree for the original
/// text and its interactive pictures. Collapsed pictures have no views or loading tasks.
private struct LAAOwnerDisclosure<Preview: View, Full: View>: View {
    let disclosureID: String
    let accessibilityPrefix: String
    let imageCount: Int
    let longText: Bool
    let summary: String
    @ViewBuilder let preview: () -> Preview
    @ViewBuilder let full: () -> Full

    @Environment(\.chatRowDisclosure) private var disclosure
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var choice: (id: String, expanded: Bool)?

    private var disclosureKey: String { LAAOwnerMessageCollapse.disclosureKey(for: disclosureID) }
    private var isExpanded: Bool {
        if let choice, choice.id == disclosureID { return choice.expanded }
        return disclosure?.isExpanded(disclosureKey, default: false) ?? false
    }

    var body: some View {
        switch LAAOwnerMessageCollapse.presentation(longText: longText, imageCount: imageCount, expanded: isExpanded) {
        case .inline:
            full()
        case .expanded:
            VStack(alignment: .leading, spacing: LAASpacing.x2) {
                full()
                Button(action: toggle) {
                    LAAOwnerCollapseToggleLabel(expanded: true)
                        .frame(minHeight: LAASpacing.minimumTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "Collapse"))
                .accessibilityValue(Text(verbatim: "Expanded"))
                .accessibilityIdentifier("\(accessibilityPrefix).toggle")
            }
        case .collapsed:
            let photos = imageCount > 0 ? "画像 \(imageCount)枚" : ""
            Button(action: toggle) {
                VStack(alignment: .leading, spacing: LAASpacing.x1) {
                    if !summary.isEmpty { preview() }
                    LAAOwnerCollapseToggleLabel(expanded: false, photos: photos)
                }
                .frame(minHeight: LAASpacing.minimumTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: [summary, photos].filter { !$0.isEmpty }.joined(separator: ", ")))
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
            choice = (disclosureID, next)
        }
    }
}

private struct LAAOwnerCollapseToggleLabel: View {
    let expanded: Bool
    var photos = ""

    var body: some View {
        HStack(spacing: LAASpacing.x1) {
            if !photos.isEmpty {
                Image(systemName: "photo.on.rectangle").accessibilityHidden(true)
                Text(verbatim: photos).monospacedDigit().padding(.trailing, LAASpacing.x1)
            }
            Text(verbatim: expanded ? "Collapse" : "Expand")
            Image(systemName: expanded ? "chevron.up" : "chevron.down").accessibilityHidden(true)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(LAAColor.secondaryText)
        .padding(.top, 2)
    }
}
#endif
