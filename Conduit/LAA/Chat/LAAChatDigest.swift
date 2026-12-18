#if LAA_BUILD
import Foundation

/// Structured, low-cognitive-load presentation for Chat completion reports,
/// proactive alerts, and expandable ordinary replies.
///
/// Short, flat replies stay native in `MarkdownText`. Multi-part, structured,
/// or long settled assistant replies render as an expandable `SUMMARY` card
/// (conclusion first, full formatted Markdown behind `Details`) without
/// fabricating, altering, or truncating the underlying answer. Existing fixed
/// reports (`DONE`, `IMPORTANT`, `RECOVERY`, and embedded completion reports)
/// retain their dedicated parsing.
///
/// Underlying message storage, copy/reply/quote, read-aloud, and search keep
/// 100% of the original raw text.
enum LAAChatDigestPresentation: Equatable {
    case plain
    case card(LAAChatDigestCardModel)
    case proseWithEmbeddedCard(prose: String, card: LAAChatDigestCardModel)
}

struct LAAChatDigestCardModel: Equatable {
    enum Kind: Equatable {
        case completionReport
        case importantAlert
        case recoveryAlert
        case reply

        var eyebrow: String {
            switch self {
            case .completionReport: "DONE"
            case .importantAlert: "IMPORTANT"
            case .recoveryAlert: "RECOVERY"
            case .reply: "SUMMARY"
            }
        }

        var glyph: String {
            switch self {
            case .completionReport, .recoveryAlert: "●"
            case .importantAlert: "▲"
            case .reply: "○"
            }
        }

        var isUrgent: Bool {
            self == .importantAlert
        }
    }

    let kind: Kind
    /// Optional concise top lead (single-sentence conclusion or report headline).
    let headline: String?
    /// Right-aligned compact metadata in the card header (e.g. `5件`, `締切 12/17`, `3 items · Table`).
    let trailMeta: String?
    /// Structured scannable rows separated by 1px rules inside the single card.
    let items: [LAAChatDigestItem]
    /// Number of items shown before collapsing behind the inline expansion row.
    let initialVisibleItemCount: Int
    /// Tappable card-level links (e.g. Drive deliverables, subsidy URLs).
    let links: [LAAChatDigestLink]
    /// Extracted technical references (SHAs, build numbers, paths, internal IDs, test counts).
    let technicalDetails: [LAAChatTechnicalDetail]
    /// Exact original message content for secondary disclosure.
    let rawMarkdown: String
    /// Standalone inline media/attachment lines (`@image:`, `@file:`, `MEDIA:`) rendered while
    /// collapsed so attachments remain immediately visible and are never hidden behind `Details`.
    var inlineMediaMarkdown: String? = nil
}

struct LAAChatDigestItem: Equatable, Identifiable {
    let id: String
    /// Optional small eyebrow tag for heterogeneous items (e.g. embedded completion report).
    let badge: String?
    let title: String
    let summary: String?
    /// Up to 3 concise muted metadata tokens (e.g. `iPhone`, `Mac`, `テスト合格`).
    let metaTags: [String]
    let links: [LAAChatDigestLink]
}

struct LAAChatDigestLink: Equatable, Identifiable {
    let id: String
    let label: String
    let url: URL
}

struct LAAChatTechnicalDetail: Equatable, Identifiable {
    let id: String
    let category: String
    let value: String
}

// MARK: - Deterministic, cached parser & technical sanitizer

enum LAAChatDigest {
    private static let defaultInitialItems = 3

    // MARK: Pre-compiled regular expressions (zero per-render compilation)

    private static let rxBatchReportHeader = try! NSRegularExpression(
        pattern: #"^検証済みの完了項目[（(]\s*(\d+)\s*件\s*[）)]をお届けします[。．.]?"#
    )
    private static let rxSingleReportHeader = try! NSRegularExpression(
        pattern: #"^検証済みの完了報告をお届けします\s*[:：]\s*(.+)$"#
    )
    private static let rxEmbeddedReportSplit = try! NSRegularExpression(
        pattern: #"(?:^|(?<=[。．.\n\s]))検証済みの完了報告をお届けします\s*[:：]\s*"#
    )
    private static let rxImportantPrefix = try! NSRegularExpression(
        pattern: #"^【\s*重要\s*】\s*"#
    )
    private static let rxRecoveryHeader = try! NSRegularExpression(
        pattern: #"^【\s*(復旧|異常|注意|通知|緊急(?:アラート)?|障害|警告)\s*[｜|]\s*([^】]+)】\s*"#
    )
    private static let rxBulletBoldPrefix = try! NSRegularExpression(
        pattern: #"^[-*・•]\s*\*\*([^*\n]+?)\*\*\s*[:：]\s*(.+)$"#
    )
    private static let rxBulletPlainPrefix = try! NSRegularExpression(
        pattern: #"^[-*・•]\s+(.+)$"#
    )
    private static let rxMarkdownHeading = try! NSRegularExpression(
        pattern: #"^#{1,6}\s+(.+)$"#
    )
    private static let rxNumberedSectionHeader = try! NSRegularExpression(
        pattern: #"^(\d{1,2})\.\s+([^\n]{2,80})$"#
    )
    private static let rxMarkdownLink = try! NSRegularExpression(
        pattern: #"\[([^\]\n]+)\]\(((?i:https?|hortensia|laa)://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+)\)"#
    )
    private static let rxMentionOrFileMarkdownLink = try! NSRegularExpression(
        pattern: #"\[([^\]\n]+)\]\((?i:conduit-mention|conduit)://[^)\n]+\)"#
    )
    private static let rxBareURL = try! NSRegularExpression(
        pattern: #"(?i:(?:https?|hortensia|laa)://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+)"#
    )
    private static let rxRepoCommit = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])(?:git:)?(?:LaaFloralia/)?(?:[\w.-]+/)?(?:hq|dev|hp|brain|work-engine|hermes-conduit|trading-bot|voice-input|studio|journal|inventory|magnolia|codex-skills|laa-[\w.-]+)\s*[@:=]\s*[0-9a-f]{7,40}(?:\.{2,3}[0-9a-f]{7,40})?(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])work-engine\s+[0-9a-f]{7,40}(?![A-Za-z0-9_])"#,
        options: [.caseInsensitive]
    )
    private static let rxBareHash = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_/#-])(?=[0-9a-f]*[a-f])(?=[0-9a-f]*[0-9])[0-9a-f]{7,40}(?:\.{2,3}[0-9a-f]{7,40})?(?![A-Za-z0-9_])"#,
        options: [.caseInsensitive]
    )
    private static let rxInternalID = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])(?:prj|req|fup|ses|evt|dec|flw|msg|run|pkg)_[0-9a-z_-]{6,32}(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}(?![A-Za-z0-9_])"#,
        options: [.caseInsensitive]
    )
    private static let rxAbsolutePath = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9@._%+\-:/])/(?:Users|Volumes|Applications|Library|var|tmp)/[^\s,、。）)「」『』\"'<>]+"#
    )
    private static let rxRepoRelativePath = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])(?:hq|dev|Conduit|bridge|scripts|docs)/[A-Za-z0-9._/\-]+\.[A-Za-z0-9]+(?::\d+)?(?![A-Za-z0-9_])"#
    )
    private static let rxSourceFileLine = try! NSRegularExpression(
        pattern: #"(?:(?<![A-Za-z0-9_])hq\s+)?(?<![A-Za-z0-9_])[A-Za-z][A-Za-z0-9_+-]{2,}\.(?:swift|mjs|js|ts|py|json|ya?ml|jsonl|md|sh|sql)(?:/[A-Za-z0-9_.+-]+\.(?:swift|mjs|js|ts|py|json|ya?ml|jsonl|md|sh|sql))*(?::\d+)?(?![A-Za-z0-9_])"#
    )
    private static let rxKeyValueFlag = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])[A-Za-z][A-Za-z0-9_.-]{1,36}\s*=\s*[A-Za-z0-9._/\-:]+(?:/[A-Za-z][A-Za-z0-9_.-]*=[A-Za-z0-9._/\-:]+)*(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])[a-z]+-[a-z0-9-]+\s+stale\s*:\s*\d+(?![A-Za-z0-9_])|(?<![A-Za-z0-9_])PID\s+\d+(?:/\d+)*(?![A-Za-z0-9_])"#,
        options: [.caseInsensitive]
    )
    private static let rxMachineSlug = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_])(?:laa-[a-z0-9-]{4,}|pi-[a-z0-9-]{3,}|test_[a-z0-9_]{3,}|all-projects-[a-z0-9-]+)(?![A-Za-z0-9_])"#
    )
    private static let rxTestScore = try! NSRegularExpression(
        pattern: #"(?:[A-Za-z][A-Za-z0-9_ .+-]{2,40}\s+)?(\d{1,4})\s*/\s*(\d{1,4})\s*(?:件)?(?:合格|PASS|passed|tests?)|(?:[A-Za-z][A-Za-z0-9_+-]{3,}(?:Tests?|\.test\.mjs)|laa-console\s+integrity)\s*(?:\d+/\d+)?\s*(?:合格|通過|PASS)?"#,
        options: [.caseInsensitive]
    )
    private static let rxBuildToken = try! NSRegularExpression(
        pattern: #"(?:(?:iPhone|Hortensia|Campanula|Gazania|Alstroemeria|Triteleia|Magnolia)\s+)?(?:TestFlight|TF|Mac\s*Catalyst|Mac\s*mini|Mac)\s*(?:ビルド\s*)?(?:\d{8,12}|\d{2,4})(?:\b|(?=[・、。）)\s]))"#,
        options: [.caseInsensitive]
    )
    private static let rxResidualBoilerplate = try! NSRegularExpression(
        pattern: #"[（(]\s*(?:残件なし|未完了要件\s*0\s*件|pass|包括事前承認に基づき判断ボードは起票しません[^）)]*|詳細は機密保護のため省略)\s*[）)]|、?\s*残件なし"#,
        options: [.caseInsensitive]
    )
    private static let rxDeadlineToken = try! NSRegularExpression(
        pattern: #"締切\s*(\d{4}-\d{2}-\d{2}|\d{1,2}/\d{1,2})"#
    )
    private static let rxWhitespace = try! NSRegularExpression(pattern: #"[ \t]+"#)
    private static let rxMultiNewline = try! NSRegularExpression(pattern: #"\n{3,}"#)
    private static let rxDanglingTruncatedParen = try! NSRegularExpression(
        pattern: #"[（(][^）)\n]*$"#
    )
    private static let rxDanglingAsciiTail = try! NSRegularExpression(
        pattern: #"(?:[・、,]\s*[A-Za-z0-9._/-]{1,8}|[・、,]\s*)$"#
    )
    private static let rxEmptyParens = try! NSRegularExpression(
        pattern: #"[（(]\s*[・、,./:：;；\-\s]*\s*[）)]"#
    )

    // MARK: Per-message memoization cache (watchdog & S17 zero-churn safe)

    private final class CachedEntry {
        let content: String
        let role: MessageRole
        let sourceKind: LAAMessageSourceKind?
        let ownerNote: Bool
        let speaker: String?
        let displayKind: String?
        let presentation: LAAChatDigestPresentation

        init(message: ChatMessage, presentation: LAAChatDigestPresentation) {
            content = message.content
            role = message.role
            sourceKind = message.laaSourceKind
            ownerNote = message.laaOwnerNote
            speaker = message.laaSpeaker
            displayKind = message.displayKind
            self.presentation = presentation
        }

        func matches(_ message: ChatMessage) -> Bool {
            content == message.content
                && role == message.role
                && sourceKind == message.laaSourceKind
                && ownerNote == message.laaOwnerNote
                && speaker == message.laaSpeaker
                && displayKind == message.displayKind
        }
    }

    private static let cache: NSCache<NSString, CachedEntry> = {
        let cache = NSCache<NSString, CachedEntry>()
        cache.countLimit = 4_000
        return cache
    }()

    static func presentation(for message: ChatMessage) -> LAAChatDigestPresentation {
        let key = message.id as NSString
        if let cached = cache.object(forKey: key), cached.matches(message) {
            return cached.presentation
        }
        let computed = computePresentation(for: message)
        cache.setObject(CachedEntry(message: message, presentation: computed), forKey: key)
        return computed
    }

    /// Direct entry point for previews/tests/group rooms without a full `ChatMessage`.
    static func presentation(
        text: String,
        role: MessageRole = .assistant,
        sourceKind: LAAMessageSourceKind? = nil,
        isOwnerNote: Bool = false,
        speaker: String? = nil
    ) -> LAAChatDigestPresentation {
        var synthetic = ChatMessage(id: "", role: role, content: text, timestamp: "")
        synthetic.laaSourceKind = sourceKind
        synthetic.laaOwnerNote = isOwnerNote
        synthetic.laaSpeaker = speaker
        return computePresentation(for: synthetic)
    }

    /// Single-line clean preview string for the Chat list row (`LAAChatsPreviewText`)
    /// when a message classifies as a structured digest card; returns `nil` for plain
    /// replies so `LAAChatsPreviewText` keeps its file-link and code-span handling intact.
    static func listPreview(for raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let pres = presentation(text: trimmed)
        guard case .card(let model) = pres else {
            return nil
        }
        switch model.kind {
        case .completionReport:
            if model.items.count > 1, let first = model.items.first {
                return "完了報告（\(model.items.count)件）：\(first.title)"
            }
            if let first = model.items.first {
                return "完了報告：\(first.title)"
            }
            if let headline = model.headline {
                return "完了報告：\(headline)"
            }
            return nil
        case .importantAlert:
            if let first = model.items.first {
                let tail = model.trailMeta.map { "（\($0)）" } ?? ""
                return "重要：\(first.title)\(tail)"
            }
            return model.headline.map { "重要：\($0)" }
        case .recoveryAlert:
            if let headline = model.headline {
                return headline
            }
            return model.items.first?.title
        case .reply:
            return nil
        }
    }

    // MARK: Core classification

    private static let rxNumberedItem = try! NSRegularExpression(
        pattern: #"^(\d{1,2})\.\s+(.+)$"#
    )
    private static let rxTableSeparator = try! NSRegularExpression(
        pattern: #"^\|?(?:\s*:?-{2,}:?\s*\|)+\s*:?-{2,}:?\s*\|?$"#
    )
    private static let rxOrdinaryReplyBoldPrefix = try! NSRegularExpression(
        pattern: #"^\*\*([^*\n]{1,64}?)\*\*\s*[:：]\s*(.+)$"#
    )

    private static func computePresentation(for message: ChatMessage) -> LAAChatDigestPresentation {
        // Only settled assistant replies are cardified; never touch streaming/partial/user/tool turns.
        guard message.role == .assistant else { return .plain }
        if let kind = message.displayKind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           kind == "failed_turn" {
            return .plain
        }
        let normalized = message.content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, normalized != "[SILENT]" else { return .plain }

        let hasMediaOrCode = containsInlineMediaOrCodeFence(normalized)

        // 1. Explicit completion reports (source_kind == .workReport or canonical header).
        if !hasMediaOrCode,
           message.laaSourceKind == .workReport
            || matches(rxBatchReportHeader, in: normalized)
            || matches(rxSingleReportHeader, in: normalized) {
            if let card = parseCompletionReport(normalized) {
                return .card(card)
            }
        }

        // 2. Proactive alerts & structured system banners (【重要】 / 【復旧｜...】 / 【緊急アラート｜...】 / source_kind == .proactiveAlert).
        if !hasMediaOrCode,
           message.laaSourceKind == .proactiveAlert
            || matches(rxImportantPrefix, in: normalized)
            || matches(rxRecoveryHeader, in: normalized) {
            if let card = parseProactiveAlert(normalized) {
                return .card(card)
            }
        }

        // 3. Embedded completion report appended to the tail of a normal reply:
        // keep the conversational prose native in MarkdownText and isolate only the trailing report.
        if !hasMediaOrCode, let embedded = parseEmbeddedCompletionReportIfPresent(normalized) {
            return embedded
        }

        // 4. Ordinary settled replies (All Staff, Routines, custom groups, direct Chat):
        // leave dedicated report/alert/system-notice rows untouched so fixed reports stay as designed.
        if message.laaSourceKind == .workReport
            || message.laaSourceKind == .proactiveAlert
            || message.laaSourceKind == .systemNotice {
            return .plain
        }

        if let replyCard = parseOrdinaryReply(normalized, sourceRaw: message.content) {
            return .card(replyCard)
        }

        return .plain
    }

    // MARK: - 4. Ordinary Reply Card Parser

    private static func isInlineMediaLine(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("@image:") || trimmed.hasPrefix("@file:") || trimmed.hasPrefix("MEDIA:")
    }

    private static func isFenceDelimiter(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~")
    }

    /// Cleans only Markdown framing/link syntax for collapsed summary display without stripping
    /// numbers, conditions, or identifiers and without rewriting wording.
    private static func cleanReplySummaryText(_ raw: String) -> (text: String, links: [LAAChatDigestLink]) {
        let extracted = extractLinks(from: raw)
        var text = stripMarkdownEmphasis(extracted.withoutLinks)
        text = replace(rxWhitespace, in: text, with: " ")
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (text, extracted.links)
    }

    /// Extracts the first meaningful conclusion sentence from prose. Keeps a second sentence when
    /// the opener is a brief acknowledgement particle (e.g. "是。", "解。", "了解。").
    private static func firstReplyConclusionSentence(_ text: String) -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return "" }

        func sentenceEnd(from start: String.Index) -> String.Index? {
            var idx = start
            while idx < clean.endIndex {
                let ch = clean[idx]
                if ch == "。" || ch == "！" || ch == "？" {
                    return clean.index(after: idx)
                }
                if ch == "." || ch == "!" || ch == "?" {
                    let next = clean.index(after: idx)
                    if next == clean.endIndex || clean[next].isWhitespace {
                        // Avoid splitting numbered decimals like "6.3 " or abbreviations.
                        let prevIsDigit = idx > clean.startIndex && clean[clean.index(before: idx)].isNumber
                        if !prevIsDigit {
                            return next
                        }
                    }
                }
                if ch == "\n" {
                    return idx
                }
                idx = clean.index(after: idx)
            }
            return nil
        }

        guard let firstEnd = sentenceEnd(from: clean.startIndex) else {
            return clean
        }
        let first = String(clean[..<firstEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        if first.count < 8 {
            var afterFirst = firstEnd
            while afterFirst < clean.endIndex && clean[afterFirst].isWhitespace {
                afterFirst = clean.index(after: afterFirst)
            }
            if afterFirst < clean.endIndex, let secondEnd = sentenceEnd(from: afterFirst) {
                return String(clean[..<secondEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return first
    }

    private static func parseOrdinaryReply(_ normalized: String, sourceRaw: String) -> LAAChatDigestCardModel? {
        let lines = normalized.components(separatedBy: "\n")

        var inFence = false
        var hasCodeFence = false
        var hasTable = false
        var mediaLines: [String] = []
        var paragraphs: [String] = []
        var currentParagraph: [String] = []
        var listItems: [(number: String?, body: String)] = []
        var headings: [(title: String, firstBodyLine: String?)] = []
        var pendingHeadingIndex: Int? = nil
        var allProseLinks: [LAAChatDigestLink] = []
        var firstBlockWasHeading: String? = nil

        func flushParagraph() {
            guard !currentParagraph.isEmpty else { return }
            let joined = currentParagraph.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                paragraphs.append(joined)
            }
            currentParagraph.removeAll()
        }

        for (index, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if isFenceDelimiter(trimmed) {
                flushParagraph()
                pendingHeadingIndex = nil
                inFence.toggle()
                hasCodeFence = true
                continue
            }
            if inFence { continue }

            if trimmed.isEmpty {
                flushParagraph()
                continue
            }

            if isInlineMediaLine(trimmed) {
                flushParagraph()
                pendingHeadingIndex = nil
                mediaLines.append(trimmed)
                continue
            }

            // Markdown table header / separator / row
            if matches(rxTableSeparator, in: trimmed) {
                flushParagraph()
                pendingHeadingIndex = nil
                hasTable = true
                continue
            }
            if trimmed.hasPrefix("|") {
                let nextTrimmed = index + 1 < lines.count ? lines[index + 1].trimmingCharacters(in: .whitespaces) : ""
                if hasTable || matches(rxTableSeparator, in: nextTrimmed) || trimmed.hasSuffix("|") {
                    flushParagraph()
                    pendingHeadingIndex = nil
                    if matches(rxTableSeparator, in: nextTrimmed) { hasTable = true }
                    allProseLinks.append(contentsOf: extractLinks(from: trimmed).links)
                    continue
                }
            }

            if let match = firstMatch(rxMarkdownHeading, in: trimmed),
               let title = capture(1, from: match, in: trimmed) {
                flushParagraph()
                let cleaned = cleanReplySummaryText(title)
                allProseLinks.append(contentsOf: cleaned.links)
                if !cleaned.text.isEmpty {
                    if paragraphs.isEmpty && listItems.isEmpty && headings.isEmpty {
                        firstBlockWasHeading = cleaned.text
                    }
                    headings.append((title: cleaned.text, firstBodyLine: nil))
                    pendingHeadingIndex = headings.count - 1
                }
                continue
            }

            if isBulletLine(trimmed) {
                flushParagraph()
                pendingHeadingIndex = nil
                let body = firstMatch(rxBulletPlainPrefix, in: trimmed)
                    .flatMap { capture(1, from: $0, in: trimmed) }
                    ?? trimmed.drop(while: { $0 == "・" || $0 == " " }).description
                if !body.isEmpty {
                    listItems.append((number: nil, body: body))
                }
                continue
            }

            if let match = firstMatch(rxNumberedItem, in: trimmed),
               let num = capture(1, from: match, in: trimmed),
               let body = capture(2, from: match, in: trimmed) {
                flushParagraph()
                pendingHeadingIndex = nil
                if !body.isEmpty {
                    listItems.append((number: num, body: body))
                }
                continue
            }

            if let hIdx = pendingHeadingIndex, headings[hIdx].firstBodyLine == nil {
                let cleaned = cleanReplySummaryText(trimmed)
                if !cleaned.text.isEmpty {
                    headings[hIdx].firstBodyLine = firstReplyConclusionSentence(cleaned.text)
                }
                pendingHeadingIndex = nil
            }
            currentParagraph.append(trimmed)
        }
        flushParagraph()

        let hasAnyTextualContent = !paragraphs.isEmpty || !listItems.isEmpty || !headings.isEmpty || hasTable
        // Leave pure code blocks and pure media/attachment messages directly in MarkdownText.
        guard hasAnyTextualContent else { return nil }
        if hasCodeFence && paragraphs.isEmpty && listItems.isEmpty && headings.isEmpty && !hasTable {
            return nil
        }

        let cleanedParagraphs = paragraphs.map { cleanReplySummaryText($0) }
        for entry in cleanedParagraphs {
            allProseLinks.append(contentsOf: entry.links)
        }
        let proseText = cleanedParagraphs.map(\.text).joined(separator: "\n")
        let nonEmptyLineCount = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        let isStructured = hasCodeFence || hasTable || !listItems.isEmpty || !headings.isEmpty || !mediaLines.isEmpty

        // Keep short, flat conversational replies in native MarkdownText without card chrome.
        if !isStructured {
            if cleanedParagraphs.count <= 1 && proseText.count <= 140 && nonEmptyLineCount <= 3 {
                return nil
            }
            if cleanedParagraphs.count == 2 && proseText.count <= 100 && nonEmptyLineCount <= 4 {
                return nil
            }
        }

        // Build concise conclusion headline (never fabricated).
        var headline: String? = nil
        if let firstPara = cleanedParagraphs.first(where: { !$0.text.isEmpty })?.text {
            let lead = firstReplyConclusionSentence(firstPara)
            if !lead.isEmpty {
                headline = truncateClean(lead, maxLength: 180)
            }
        } else if let heading = firstBlockWasHeading, !heading.isEmpty {
            headline = truncateClean(heading, maxLength: 140)
        }

        // Build structured summary items from list entries (preferred) or multiple headings.
        var items: [LAAChatDigestItem] = []
        if !listItems.isEmpty {
            for (idx, entry) in listItems.enumerated() {
                let rawBody = entry.body.trimmingCharacters(in: .whitespacesAndNewlines)
                let prefix = entry.number.map { "\($0). " } ?? ""
                if let boldMatch = firstMatch(rxOrdinaryReplyBoldPrefix, in: rawBody),
                   let rawTitle = capture(1, from: boldMatch, in: rawBody),
                   let rawDetail = capture(2, from: boldMatch, in: rawBody) {
                    let cleanTitle = cleanReplySummaryText(rawTitle)
                    let cleanDetail = cleanReplySummaryText(rawDetail)
                    let itemLinks = dedupeLinks(cleanTitle.links + cleanDetail.links)
                    let title = prefix + cleanTitle.text
                    let summary = cleanDetail.text.isEmpty ? nil : truncateClean(cleanDetail.text, maxLength: 140)
                    guard !title.isEmpty else { continue }
                    items.append(LAAChatDigestItem(
                        id: "reply-item-\(idx)",
                        badge: nil,
                        title: title,
                        summary: summary,
                        metaTags: [],
                        links: itemLinks
                    ))
                } else {
                    let cleaned = cleanReplySummaryText(rawBody)
                    guard !cleaned.text.isEmpty else { continue }
                    let split = splitLeadAndDetail(cleaned.text)
                    let title = truncateClean(prefix + split.lead, maxLength: 120)
                    let summary = split.detail.map { truncateClean($0, maxLength: 140) }
                    items.append(LAAChatDigestItem(
                        id: "reply-item-\(idx)",
                        badge: nil,
                        title: title,
                        summary: summary,
                        metaTags: [],
                        links: cleaned.links
                    ))
                }
            }
        } else if headings.count >= 2 {
            for (idx, sec) in headings.enumerated() {
                if let headline, isEffectivelyDuplicate(headline, sec.title) { continue }
                let summary: String?
                if let body = sec.firstBodyLine, !body.isEmpty,
                   headline.map({ !isEffectivelyDuplicate($0, body) }) ?? true {
                    summary = truncateClean(body, maxLength: 140)
                } else {
                    summary = nil
                }
                items.append(LAAChatDigestItem(
                    id: "reply-sec-\(idx)",
                    badge: nil,
                    title: truncateClean(sec.title, maxLength: 120),
                    summary: summary,
                    metaTags: [],
                    links: []
                ))
            }
        }

        // Lift all links not already placed on an initially visible item so every link stays reachable.
        let visibleItemLinkIDs = Set(items.prefix(defaultInitialItems).flatMap { $0.links.map(\.id) })
        let hiddenItemLinks = items.dropFirst(defaultInitialItems).flatMap(\.links)
        let cardLinks = dedupeLinks((allProseLinks + hiddenItemLinks).filter { !visibleItemLinkIDs.contains($0.id) })

        // Avoid showing a Details disclosure when the collapsed view already shows the entire flat sentence.
        if !isStructured && items.isEmpty && cardLinks.isEmpty && cleanedParagraphs.count <= 1 {
            if let headline, !headline.hasSuffix("…"), proseText.count <= headline.count + 4 {
                return nil
            }
        }
        if headline == nil && items.isEmpty && cardLinks.isEmpty && mediaLines.isEmpty {
            return nil
        }

        var metaParts: [String] = []
        if items.count >= 2 {
            metaParts.append("\(items.count) items")
        }
        if hasTable { metaParts.append("Table") }
        if hasCodeFence { metaParts.append("Code") }
        if !mediaLines.isEmpty {
            metaParts.append(mediaLines.count == 1 ? "Attachment" : "\(mediaLines.count) files")
        }
        let trailMeta = metaParts.isEmpty ? nil : metaParts.joined(separator: " · ")

        return LAAChatDigestCardModel(
            kind: .reply,
            headline: headline,
            trailMeta: trailMeta,
            items: items,
            initialVisibleItemCount: defaultInitialItems,
            links: cardLinks,
            technicalDetails: [],
            rawMarkdown: sourceRaw,
            inlineMediaMarkdown: mediaLines.isEmpty ? nil : mediaLines.joined(separator: "\n")
        )
    }

    private static func containsInlineMediaOrCodeFence(_ text: String) -> Bool {
        if text.contains("```") { return true }
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("@image:") || trimmed.hasPrefix("@file:") || trimmed.hasPrefix("MEDIA:") {
                return true
            }
        }
        return false
    }

    // MARK: - 1. Completion Report Parser

    private static func parseCompletionReport(_ raw: String) -> LAAChatDigestCardModel? {
        var allDetails: [LAAChatTechnicalDetail] = []
        var items: [LAAChatDigestItem] = []

        let lines = raw.components(separatedBy: "\n")
        let firstLine = lines.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // Case 1A: Multi-item batch report ("検証済みの完了項目（N件）をお届けします。")
        if let batchMatch = firstMatch(rxBatchReportHeader, in: firstLine) {
            let restLines = lines.dropFirst()
            var bulletLines: [String] = []
            for line in restLines {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                if isBulletLine(trimmed) {
                    bulletLines.append(trimmed)
                } else if !bulletLines.isEmpty {
                    bulletLines[bulletLines.count - 1] += " " + trimmed
                } else {
                    bulletLines.append(trimmed)
                }
            }

            for (idx, bullet) in bulletLines.enumerated() {
                let parsed = parseReportBullet(bullet, index: idx)
                items.append(parsed.item)
                allDetails.append(contentsOf: parsed.details)
            }

            let countText = capture(1, from: batchMatch, in: firstLine)
                .flatMap(Int.init)
                .map { "\($0)件" } ?? (items.isEmpty ? nil : "\(items.count)件")

            if !items.isEmpty {
                return LAAChatDigestCardModel(
                    kind: .completionReport,
                    headline: nil,
                    trailMeta: countText,
                    items: items,
                    initialVisibleItemCount: defaultInitialItems,
                    links: [],
                    technicalDetails: dedupeDetails(allDetails),
                    rawMarkdown: raw
                )
            }
        }

        // Case 1B: Single-item report ("検証済みの完了報告をお届けします：**Title**")
        if let singleMatch = firstMatch(rxSingleReportHeader, in: firstLine),
           let rawTitle = capture(1, from: singleMatch, in: firstLine) {
            let bodyRaw = lines.dropFirst()
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            let cleanedTitle = repairAndCleanTitle(rawTitle, fullBody: bodyRaw)
            let bodyProcessed = cleanReportBody(bodyRaw, titleForDedup: cleanedTitle)
            allDetails.append(contentsOf: bodyProcessed.details)
            let item = LAAChatDigestItem(
                id: "report-0",
                badge: nil,
                title: cleanedTitle,
                summary: bodyProcessed.summary,
                metaTags: bodyProcessed.tags,
                links: bodyProcessed.links
            )
            return LAAChatDigestCardModel(
                kind: .completionReport,
                headline: nil,
                trailMeta: nil,
                items: [item],
                initialVisibleItemCount: 1,
                links: [],
                technicalDetails: dedupeDetails(allDetails),
                rawMarkdown: raw
            )
        }

        // Preserve Markdown tables in native MarkdownText rather than flattening rows.
        if raw.contains("\n|") {
            return nil
        }

        // Case 1C: Structured multi-section work_report (e.g. lead sentence + `1. ...` / `### ...` sections)
        let sections = parseSections(raw)
        let headedCount = sections.filter { $0.heading != nil }.count
        if headedCount >= 2 {
            var headline: String? = nil
            var sectionItems: [LAAChatDigestItem] = []
            var sectionLinks: [LAAChatDigestLink] = []
            for (offset, sec) in sections.enumerated() {
                if offset == 0, sec.heading == nil {
                    let leadProcessed = cleanProseBlock(sec.body)
                    allDetails.append(contentsOf: leadProcessed.details)
                    sectionLinks.append(contentsOf: leadProcessed.links)
                    if !leadProcessed.clean.isEmpty {
                        headline = truncateClean(leadProcessed.clean, maxLength: 200)
                    }
                } else if let item = makeSectionItem(sec, id: "report-sec-\(offset)", details: &allDetails) {
                    sectionItems.append(item)
                }
            }
            if !sectionItems.isEmpty {
                return LAAChatDigestCardModel(
                    kind: .completionReport,
                    headline: headline,
                    trailMeta: "\(sectionItems.count)項目",
                    items: sectionItems,
                    initialVisibleItemCount: defaultInitialItems,
                    links: dedupeLinks(sectionLinks),
                    technicalDetails: dedupeDetails(allDetails),
                    rawMarkdown: raw
                )
            }
        }

        // Case 1D: General single-paragraph work_report (e.g. "解。Hortensia（prj_...）の残要件を完遂し...")
        // Keep short, clean single-sentence work reports with zero technical noise in plain MarkdownText
        // since the turn header already carries the 完了報告 badge.
        let processed = cleanReportBody(raw, titleForDedup: nil)
        let hasStructuredSignal = !processed.details.isEmpty
            || !processed.tags.isEmpty
            || !processed.links.isEmpty
            || raw.count >= 180
        guard hasStructuredSignal else { return nil }
        allDetails.append(contentsOf: processed.details)
        let split = splitLeadAndDetail(processed.fullCleanText)
        let item = LAAChatDigestItem(
            id: "report-0",
            badge: nil,
            title: split.lead,
            summary: split.detail,
            metaTags: processed.tags,
            links: processed.links
        )
        return LAAChatDigestCardModel(
            kind: .completionReport,
            headline: nil,
            trailMeta: nil,
            items: [item],
            initialVisibleItemCount: 1,
            links: [],
            technicalDetails: dedupeDetails(allDetails),
            rawMarkdown: raw
        )
    }

    private static func parseReportBullet(_ bullet: String, index: Int) -> (item: LAAChatDigestItem, details: [LAAChatTechnicalDetail]) {
        if let match = firstMatch(rxBulletBoldPrefix, in: bullet),
           let rawTitle = capture(1, from: match, in: bullet),
           let rawBody = capture(2, from: match, in: bullet) {
            let repairedTitle = repairAndCleanTitle(rawTitle, fullBody: rawBody)
            let processed = cleanReportBody(rawBody, titleForDedup: repairedTitle)
            let item = LAAChatDigestItem(
                id: "item-\(index)",
                badge: nil,
                title: repairedTitle,
                summary: processed.summary,
                metaTags: processed.tags,
                links: processed.links
            )
            return (item, processed.details)
        }

        let plain = firstMatch(rxBulletPlainPrefix, in: bullet)
            .flatMap { capture(1, from: $0, in: bullet) } ?? bullet
        let processed = cleanReportBody(plain, titleForDedup: nil)
        let split = splitLeadAndDetail(processed.fullCleanText)
        let item = LAAChatDigestItem(
            id: "item-\(index)",
            badge: nil,
            title: split.lead,
            summary: split.detail,
            metaTags: processed.tags,
            links: processed.links
        )
        return (item, processed.details)
    }

    // MARK: - 2. Proactive Alert Parser

    private static func parseProactiveAlert(_ raw: String) -> LAAChatDigestCardModel? {
        let lines = raw.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let first = lines.first else { return nil }

        // Case 2A: Important subsidy / campaign share ("【重要】Title｜上限...｜締切 YYYY-MM-DD")
        if matches(rxImportantPrefix, in: first) {
            let withoutPrefix = replace(rxImportantPrefix, in: first, with: "")
            let segments = withoutPrefix.components(separatedBy: "｜")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let rawTitle = segments.first ?? withoutPrefix
            var facts: [String] = []
            var deadline: String? = nil

            for seg in segments.dropFirst() {
                if let match = firstMatch(rxDeadlineToken, in: seg),
                   let dateRaw = capture(1, from: match, in: seg) {
                    deadline = "締切 " + compactDate(dateRaw)
                } else {
                    facts.append(seg)
                }
            }

            var links: [LAAChatDigestLink] = []
            var details: [LAAChatTechnicalDetail] = []
            var extraNotes: [String] = []

            for line in lines.dropFirst() {
                let extractedLinks = extractLinks(from: line)
                links.append(contentsOf: extractedLinks.links)
                let cleanedLine = replace(rxResidualBoilerplate, in: extractedLinks.withoutLinks, with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanedLine.isEmpty else { continue }
                if cleanedLine.hasPrefix("理由:") || cleanedLine.hasPrefix("理由：") {
                    let reasonVal = cleanedLine.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !reasonVal.isEmpty, !reasonVal.contains("見込み") || facts.isEmpty {
                        extraNotes.append(reasonVal)
                    } else if reasonVal.contains("新着") {
                        extraNotes.append("新着")
                    }
                } else {
                    let stripped = stripTechnicalStrings(from: cleanedLine)
                    details.append(contentsOf: stripped.details)
                    if !stripped.visible.isEmpty {
                        extraNotes.append(stripped.visible)
                    }
                }
            }

            let titleClean = stripMarkdownEmphasis(rawTitle)
            let summaryText = facts.isEmpty ? nil : facts.joined(separator: " · ")
            let item = LAAChatDigestItem(
                id: "alert-0",
                badge: nil,
                title: titleClean,
                summary: summaryText,
                metaTags: Array(extraNotes.prefix(2)),
                links: dedupeLinks(links)
            )
            return LAAChatDigestCardModel(
                kind: .importantAlert,
                headline: nil,
                trailMeta: deadline,
                items: [item],
                initialVisibleItemCount: 1,
                links: [],
                technicalDetails: dedupeDetails(details),
                rawMarkdown: raw
            )
        }

        // Case 2B: Recovery / Status alert ("【復旧｜Gazania】\n・対象：...\n・内容：...")
        if let match = firstMatch(rxRecoveryHeader, in: first),
           let kindWord = capture(1, from: match, in: first),
           let targetName = capture(2, from: match, in: first) {
            let isRecovery = kindWord == "復旧"
            var contentLine: String? = nil
            var detectedTime: String? = nil
            var nextAction: String? = nil
            var links: [LAAChatDigestLink] = []
            var details: [LAAChatTechnicalDetail] = []

            for line in lines.dropFirst() {
                let extracted = extractLinks(from: line)
                links.append(contentsOf: extracted.links)
                let clean = extracted.withoutLinks.trimmingCharacters(in: CharacterSet(charactersIn: " ・•-*"))
                guard !clean.isEmpty else { continue }
                if clean.hasPrefix("内容：") || clean.hasPrefix("内容:") {
                    let body = clean.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleaned = replace(rxResidualBoilerplate, in: body, with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    contentLine = cleaned
                } else if clean.hasPrefix("検知：") || clean.hasPrefix("検知:") {
                    detectedTime = clean.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)
                        .replacingOccurrences(of: " JST", with: "")
                } else if clean.hasPrefix("次の対応：") || clean.hasPrefix("次の対応:") {
                    nextAction = clean.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
                } else if clean.hasPrefix("対象：") || clean.hasPrefix("対象:") {
                    // Already named in the card title.
                    continue
                } else {
                    let stripped = stripTechnicalStrings(from: clean)
                    details.append(contentsOf: stripped.details)
                    if contentLine == nil, !stripped.visible.isEmpty {
                        contentLine = stripped.visible
                    }
                }
            }

            let title = "\(targetName.trimmingCharacters(in: .whitespaces))（\(kindWord)）"
            let item = LAAChatDigestItem(
                id: "status-0",
                badge: nil,
                title: title,
                summary: contentLine,
                metaTags: nextAction.map { [$0] } ?? [],
                links: dedupeLinks(links)
            )
            return LAAChatDigestCardModel(
                kind: isRecovery ? .recoveryAlert : .importantAlert,
                headline: nil,
                trailMeta: detectedTime,
                items: [item],
                initialVisibleItemCount: 1,
                links: [],
                technicalDetails: dedupeDetails(details),
                rawMarkdown: raw
            )
        }

        // Case 2C: Generic proactiveAlert fallback
        let processed = cleanReportBody(raw, titleForDedup: nil)
        let split = splitLeadAndDetail(processed.fullCleanText)
        let item = LAAChatDigestItem(
            id: "proactive-0",
            badge: nil,
            title: split.lead,
            summary: split.detail,
            metaTags: processed.tags,
            links: processed.links
        )
        return LAAChatDigestCardModel(
            kind: .importantAlert,
            headline: nil,
            trailMeta: nil,
            items: [item],
            initialVisibleItemCount: 1,
            links: [],
            technicalDetails: dedupeDetails(processed.details),
            rawMarkdown: raw
        )
    }

    // MARK: - 3. Embedded Completion Report Splitter

    /// Splits a trailing automated completion report (`検証済みの完了報告をお届けします：...`)
    /// concatenated onto a normal conversational reply so the prose stays untouched in
    /// `MarkdownText` while only the appended report renders as a structured `DONE` card.
    private static func parseEmbeddedCompletionReportIfPresent(_ raw: String) -> LAAChatDigestPresentation? {
        guard let embeddedRange = firstMatch(rxEmbeddedReportSplit, in: raw),
              let range = Range(embeddedRange.range, in: raw) else {
            return nil
        }

        let mainPart = String(raw[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let embeddedRaw = String(raw[range.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let embeddedBody = String(raw[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !embeddedBody.isEmpty else { return nil }

        let lines = embeddedBody.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let rawTitle = lines.first ?? embeddedBody
        let rawBody = lines.dropFirst().joined(separator: " ")
        let title = repairAndCleanTitle(rawTitle, fullBody: rawBody)
        let processed = cleanReportBody(rawBody.isEmpty ? rawTitle : rawBody, titleForDedup: title)
        let item = LAAChatDigestItem(
            id: "embedded-report",
            badge: nil,
            title: title,
            summary: processed.summary,
            metaTags: processed.tags,
            links: processed.links
        )
        let card = LAAChatDigestCardModel(
            kind: .completionReport,
            headline: nil,
            trailMeta: nil,
            items: [item],
            initialVisibleItemCount: 1,
            links: [],
            technicalDetails: dedupeDetails(processed.details),
            rawMarkdown: embeddedRaw
        )

        if mainPart.isEmpty {
            return .card(card)
        }
        return .proseWithEmbeddedCard(prose: mainPart, card: card)
    }

    private struct RawSection {
        let heading: String?
        let body: String
    }

    private static func parseSections(_ text: String) -> [RawSection] {
        guard !text.isEmpty else { return [] }
        let lines = text.components(separatedBy: "\n")
        var sections: [RawSection] = []
        var currentHeading: String? = nil
        var buffer: [String] = []

        func flush() {
            let joined = buffer.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if currentHeading != nil || !joined.isEmpty {
                sections.append(RawSection(heading: currentHeading, body: joined))
            }
            currentHeading = nil
            buffer.removeAll()
        }

        for (idx, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let match = firstMatch(rxMarkdownHeading, in: trimmed),
               let title = capture(1, from: match, in: trimmed) {
                flush()
                currentHeading = stripMarkdownEmphasis(title)
            } else if let match = firstMatch(rxNumberedSectionHeader, in: trimmed),
                      !trimmed.hasSuffix("。"),
                      let num = capture(1, from: match, in: trimmed),
                      let title = capture(2, from: match, in: trimmed),
                      idx + 1 < lines.count {
                // Treat standalone numbered header (`1. Title`) followed by body prose as a section heading.
                flush()
                currentHeading = "\(num). \(stripMarkdownEmphasis(title))"
            } else if trimmed.isEmpty {
                if currentHeading == nil, !buffer.isEmpty {
                    flush()
                } else if !buffer.isEmpty {
                    buffer.append("")
                }
            } else {
                // Skip pure Markdown table divider lines inside summary extraction
                if trimmed.hasPrefix("|"), trimmed.contains("---") { continue }
                buffer.append(trimmed)
            }
        }
        flush()
        return sections
    }

    private static func makeSectionItem(
        _ sec: RawSection,
        id: String,
        details: inout [LAAChatTechnicalDetail]
    ) -> LAAChatDigestItem? {
        let processed = cleanProseBlock(sec.body)
        details.append(contentsOf: processed.details)
        if let heading = sec.heading, !heading.isEmpty {
            let cleanHeading = stripTechnicalStrings(from: heading)
            details.append(contentsOf: cleanHeading.details)
            let summary = processed.clean.isEmpty ? nil : truncateClean(firstSentence(processed.clean), maxLength: 180)
            return LAAChatDigestItem(
                id: id,
                badge: nil,
                title: cleanHeading.visible.isEmpty ? heading : cleanHeading.visible,
                summary: summary,
                metaTags: processed.tags,
                links: processed.links
            )
        }
        guard !processed.clean.isEmpty else { return nil }
        let split = splitLeadAndDetail(processed.clean)
        return LAAChatDigestItem(
            id: id,
            badge: nil,
            title: truncateClean(split.lead, maxLength: 140),
            summary: split.detail.map { truncateClean($0, maxLength: 180) },
            metaTags: processed.tags,
            links: processed.links
        )
    }

    // MARK: - Sanitizer & Repair Helpers

    private struct CleanedBodyResult {
        let fullCleanText: String
        let summary: String?
        let tags: [String]
        let links: [LAAChatDigestLink]
        let details: [LAAChatTechnicalDetail]
    }

    private static func cleanReportBody(_ raw: String, titleForDedup: String?) -> CleanedBodyResult {
        let linkExtract = extractLinks(from: raw)
        let stripped = stripTechnicalStrings(from: linkExtract.withoutLinks)
        var text = stripped.visible
        text = replace(rxResidualBoilerplate, in: text, with: "")
        text = stripMarkdownEmphasis(text)
        text = cleanPunctuationAndTruncations(text)

        // Remove verbatim prefix repetition of the item title (a major cognitive-load bug in batch reports).
        if let titleForDedup, !titleForDedup.isEmpty {
            text = stripRepeatedTitlePrefix(title: titleForDedup, from: text)
        }

        let summary: String?
        if text.isEmpty {
            summary = nil
        } else if let titleForDedup, isEffectivelyDuplicate(titleForDedup, text) {
            summary = nil
        } else {
            summary = truncateClean(text, maxLength: 180)
        }

        return CleanedBodyResult(
            fullCleanText: text.isEmpty ? (titleForDedup ?? "") : text,
            summary: summary,
            tags: stripped.tags,
            links: linkExtract.links,
            details: stripped.details
        )
    }

    private static func cleanProseBlock(_ raw: String) -> (clean: String, tags: [String], links: [LAAChatDigestLink], details: [LAAChatTechnicalDetail]) {
        // Condense Markdown table rows into clean "A: B" snippets so dense tables don't dump pipes.
        let flattened = raw.components(separatedBy: "\n").compactMap { rawLine -> String? in
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { return nil }
            if line.hasPrefix("|"), line.hasSuffix("|") {
                let cells = line.trimmingCharacters(in: CharacterSet(charactersIn: "|"))
                    .components(separatedBy: "|")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                guard !cells.isEmpty else { return nil }
                if cells.allSatisfy({ $0.allSatisfy { ch in ch == "-" || ch == ":" || ch == " " } }) { return nil }
                if ["対象", "モデル", "経路", "活用領域", "項目"].contains(where: { cells[0].contains($0) }) { return nil }
                return cells.prefix(3).joined(separator: "：")
            }
            return line
        }.joined(separator: " ")

        let linkExtract = extractLinks(from: flattened)
        let stripped = stripTechnicalStrings(from: linkExtract.withoutLinks)
        var clean = stripMarkdownEmphasis(stripped.visible)
        clean = replace(rxResidualBoilerplate, in: clean, with: "")
        clean = cleanPunctuationAndTruncations(clean)
        return (clean, stripped.tags, linkExtract.links, stripped.details)
    }

    /// Repairs mid-word truncated batch bullet titles (e.g. `…無検閲Mo`, `…表示/活`, `…とLiqu`)
    /// using the fuller prefix from the bullet body when available, and strips technical clutter.
    static func repairAndCleanTitle(_ rawTitle: String, fullBody: String) -> String {
        var title = stripMarkdownEmphasis(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip unclosed trailing parenthetical caused by upstream 55-char hard-slicing.
        title = replace(rxDanglingTruncatedParen, in: title, with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // If the body starts with a longer unbroken match of this title's stem, prefer the clean natural boundary.
        let bodyClean = stripMarkdownEmphasis(fullBody).trimmingCharacters(in: .whitespacesAndNewlines)
        if title.count >= 12, !bodyClean.isEmpty {
            let probeLen = min(title.count, 18)
            let probe = String(title.prefix(probeLen))
            if bodyClean.hasPrefix(probe), looksMidWordCut(title) {
                if let natural = extractNaturalTitlePrefix(from: bodyClean, minLength: probeLen, maxLength: 48) {
                    title = natural
                }
            }
        }

        let stripped = stripTechnicalStrings(from: title)
        var cleaned = cleanPunctuationAndTruncations(stripped.visible)
        // Trim dangling single ASCII/katakana fragment after a delimiter if still cut mid-token.
        cleaned = replace(rxDanglingAsciiTail, in: cleaned, with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ・、,.:：-（("))
        if cleaned.isEmpty {
            cleaned = stripMarkdownEmphasis(rawTitle).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return truncateClean(cleaned, maxLength: 72)
    }

    private static func looksMidWordCut(_ title: String) -> Bool {
        if title.count >= 48 { return true }
        let openJP = title.filter { $0 == "（" }.count
        let closeJP = title.filter { $0 == "）" }.count
        let openEN = title.filter { $0 == "(" }.count
        let closeEN = title.filter { $0 == ")" }.count
        if openJP > closeJP || openEN > closeEN { return true }
        if let last = title.last, last == "・" || last == "/" || last == "と" || last == "の" { return true }
        return false
    }

    private static func extractNaturalTitlePrefix(from body: String, minLength: Int, maxLength: Int) -> String? {
        let stripped = stripTechnicalStrings(from: body).visible
        let boundaries: [Character] = ["。", "、", "（", "(", "：", ":"]
        if let idx = stripped.firstIndex(where: { boundaries.contains($0) }) {
            let dist = stripped.distance(from: stripped.startIndex, to: idx)
            if dist >= minLength && dist <= maxLength {
                return String(stripped[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    private static func stripRepeatedTitlePrefix(title: String, from body: String) -> String {
        let normTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normTitle.count >= 6 else { return body }
        if body.hasPrefix(normTitle) {
            let remainder = String(body.dropFirst(normTitle.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: " 、。・:：-—–"))
            return remainder
        }
        // Also strip when the body repeats the first segment (before `・`) of a compound title verbatim.
        if let dotIdx = normTitle.firstIndex(of: "・") {
            let firstSeg = String(normTitle[..<dotIdx]).trimmingCharacters(in: .whitespaces)
            if firstSeg.count >= 8, body.hasPrefix(firstSeg) {
                let after = String(body.dropFirst(firstSeg.count))
                    .trimmingCharacters(in: CharacterSet(charactersIn: " 、。・:：-—–"))
                if !after.isEmpty { return after }
            }
        }
        return body
    }

    private static func isEffectivelyDuplicate(_ title: String, _ summary: String) -> Bool {
        let a = title.replacingOccurrences(of: " ", with: "")
        let b = summary.replacingOccurrences(of: " ", with: "")
        return a == b || (b.count <= a.count && a.contains(b))
    }

    // MARK: Technical string extraction & stripping

    struct TechnicalStripResult {
        let visible: String
        let tags: [String]
        let details: [LAAChatTechnicalDetail]
    }

    static func stripTechnicalStrings(from raw: String) -> TechnicalStripResult {
        var text = raw
        var details: [LAAChatTechnicalDetail] = []
        var tags: [String] = []

        func addTag(_ tag: String) {
            if !tags.contains(tag), tags.count < 3 {
                tags.append(tag)
            }
        }

        func extract(_ regex: NSRegularExpression, category: String, tagHint: ((String) -> Void)? = nil) {
            let ns = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { return }
            let mutable = NSMutableString(string: text)
            for match in matches.reversed() {
                let token = ns.substring(with: match.range).trimmingCharacters(in: .whitespacesAndNewlines)
                if !token.isEmpty {
                    details.append(LAAChatTechnicalDetail(
                        id: "\(category):\(token)",
                        category: category,
                        value: token
                    ))
                    tagHint?(token)
                }
                mutable.replaceCharacters(in: match.range, with: "")
            }
            text = mutable as String
        }

        // Order matters: extract longer compound patterns before shorter bare patterns.
        extract(rxRepoCommit, category: "Commit")
        extract(rxAbsolutePath, category: "Path")
        extract(rxRepoRelativePath, category: "Path")
        extract(rxSourceFileLine, category: "File")
        extract(rxInternalID, category: "ID")
        extract(rxKeyValueFlag, category: "Key")
        extract(rxBuildToken, category: "Build") { token in
            let lower = token.lowercased()
            if lower.contains("testflight") || lower.contains("tf") || lower.contains("iphone") {
                addTag("iPhone")
            }
            if lower.contains("mac") {
                addTag("Mac")
            }
        }
        extract(rxTestScore, category: "Test") { _ in
            addTag("テスト合格")
        }
        extract(rxMachineSlug, category: "Key")
        extract(rxBareHash, category: "Commit")

        // Preserve extraction order (we iterated reversed for safe string replacement).
        details.reverse()
        // Canonical deterministic tag ordering: iPhone -> Mac -> テスト合格 -> others.
        let tagPriority = ["iPhone": 0, "Mac": 1, "テスト合格": 2]
        tags.sort { (tagPriority[$0] ?? 9) < (tagPriority[$1] ?? 9) }

        // Clean empty/orphaned brackets & punctuation left behind after stripping.
        text = cleanPunctuationAndTruncations(text)
        return TechnicalStripResult(visible: text, tags: tags, details: dedupeDetails(details))
    }

    private static func cleanPunctuationAndTruncations(_ input: String) -> String {
        var text = input
        // Remove empty or punctuation-only parentheticals (run twice for nested empty parens).
        for _ in 0..<2 {
            text = replace(rxEmptyParens, in: text, with: "")
        }
        // Remove dangling unclosed parenthetical at end (e.g. "(0b99a34c4・C" after hash strip -> "(・C").
        text = replace(rxDanglingTruncatedParen, in: text, with: "")
        // Normalize spaces around Japanese punctuation left after stripping inline tokens.
        let spacingPairs: [(String, String)] = [
            ("、 ", "、"), (" 、", "、"), ("。 ", "。"), (" 。", "。"),
            ("（ ", "（"), (" ）", "）"), ("が に", "が台帳に"), ("を で", "を"),
            ("をで", "で"), ("を、", "、"), ("を。", "。"), ("および、", "、"),
            ("はで", "は"), ("は・で", "は"),
        ]
        // Collapse repeated delimiters left when technical items sat between separators.
        let repeatPairs: [(String, String)] = [
            ("・・", "・"), ("、、", "、"), ("，，", "、"), ("。。", "。"),
            ("・、", "、"), ("、・", "、"), ("（・", "（"), ("・）", "）"),
            ("（、", "（"), ("、）", "）"), ("(・", "("), ("・)", ")"),
        ]
        for _ in 0..<3 {
            for (bad, good) in spacingPairs {
                text = text.replacingOccurrences(of: bad, with: good)
            }
            for (bad, good) in repeatPairs {
                text = text.replacingOccurrences(of: bad, with: good)
            }
        }
        // Strip empty/broken trailing punctuation or cut fragments.
        text = replace(rxDanglingAsciiTail, in: text, with: "")
        text = replace(rxWhitespace, in: text, with: " ")
        text = replace(rxMultiNewline, in: text, with: "\n\n")
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n・、,.:：;；-を"))
        return text
    }

    private static func extractLinks(from raw: String) -> (withoutLinks: String, links: [LAAChatDigestLink]) {
        // Unwrap internal mention / file markdown wrappers (`[@Iris](conduit-mention://...)`) to their visible label.
        var text = replace(rxMentionOrFileMarkdownLink, in: raw, with: "$1")
        var links: [LAAChatDigestLink] = []

        // 1. Markdown links [label](url)
        do {
            let ns = text as NSString
            let matches = rxMarkdownLink.matches(in: text, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                let mutable = NSMutableString(string: text)
                for match in matches.reversed() {
                    let label = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                    let urlStr = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if let url = URL(string: urlStr) {
                        let friendly = friendlyLinkLabel(label: label, url: url)
                        links.append(LAAChatDigestLink(id: url.absoluteString, label: friendly, url: url))
                        mutable.replaceCharacters(in: match.range, with: label.isEmpty ? "" : label)
                    }
                }
                text = mutable as String
            }
        }

        // 2. Bare URLs
        do {
            let ns = text as NSString
            let matches = rxBareURL.matches(in: text, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                let mutable = NSMutableString(string: text)
                let trimPunct = CharacterSet(charactersIn: ".,;:!?)）。、」』\"'")
                for match in matches.reversed() {
                    let rawURL = ns.substring(with: match.range).trimmingCharacters(in: trimPunct)
                    if let url = URL(string: rawURL) {
                        let friendly = friendlyLinkLabel(label: nil, url: url)
                        links.append(LAAChatDigestLink(id: url.absoluteString, label: friendly, url: url))
                        mutable.replaceCharacters(in: match.range, with: "")
                    }
                }
                text = mutable as String
            }
        }

        links.reverse()
        return (text, dedupeLinks(links))
    }

    private static func friendlyLinkLabel(label: String?, url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        if let label, !label.isEmpty, !label.contains("://"), label.count <= 40 {
            return label
        }
        if scheme == "hortensia" || scheme == "laa" {
            if let drive = LAADriveDeepLink(url: url) {
                return drive.kind == .folder ? "Driveフォルダ" : "Driveファイル"
            }
            return "アプリ内で開く"
        }
        var host = url.host ?? url.absoluteString
        if host.lowercased().hasPrefix("www.") {
            host = String(host.dropFirst(4))
        }
        return host
    }

    // MARK: - Small text utilities

    private static func isBulletLine(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("・") || trimmed.hasPrefix("• ")
    }

    private static func splitLeadAndDetail(_ text: String) -> (lead: String, detail: String?) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return ("", nil) }
        if let end = clean.firstIndex(where: { $0 == "。" || $0 == "\n" }) {
            let leadEnd = clean[end] == "。" ? clean.index(after: end) : end
            let lead = String(clean[..<leadEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            let rest = String(clean[leadEnd...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if lead.count >= 10 {
                return (lead, rest.isEmpty ? nil : rest)
            }
        }
        return (clean, nil)
    }

    private static func firstSentence(_ text: String) -> String {
        splitLeadAndDetail(text).lead
    }

    private static func stripMarkdownEmphasis(_ text: String) -> String {
        let unwrapped = replace(rxMentionOrFileMarkdownLink, in: text, with: "$1")
        return unwrapped
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
    }

    private static func compactDate(_ raw: String) -> String {
        let parts = raw.split(separator: "-")
        if parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) {
            return "\(m)/\(d)"
        }
        return raw
    }

    private static func truncateClean(_ text: String, maxLength: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > maxLength else { return trimmed }
        let idx = trimmed.index(trimmed.startIndex, offsetBy: maxLength)
        var slice = String(trimmed[..<idx])

        // Avoid cutting right inside an unclosed parenthetical or quotation.
        let unclosedOpeners: [(Character, Character)] = [("（", "）"), ("(", ")"), ("「", "」"), ("『", "』")]
        for (open, close) in unclosedOpeners {
            if let openIdx = slice.lastIndex(of: open) {
                let tail = slice[openIdx...]
                if !tail.contains(close) {
                    let prefix = String(slice[..<openIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if prefix.count >= max(12, maxLength / 2) {
                        slice = prefix
                    }
                }
            }
        }

        // Prefer a natural clause/punctuation boundary near the cut so words aren't chopped mid-token.
        let naturalDelimiters: [Character] = ["。", "、", "・", "）", ")", "」", "』", " "]
        let searchWindow = min(20, slice.count / 3)
        if searchWindow >= 4,
           let startSearch = slice.index(slice.endIndex, offsetBy: -searchWindow, limitedBy: slice.startIndex),
           let boundary = slice[startSearch...].lastIndex(where: { naturalDelimiters.contains($0) }) {
            let candidate = String(slice[...boundary]).trimmingCharacters(in: CharacterSet(charactersIn: " ・、,.:：-（(「『"))
            if candidate.count >= max(12, maxLength / 2) {
                slice = candidate
            }
        }

        slice = slice.trimmingCharacters(in: CharacterSet(charactersIn: " ・、,.:：-（(「『"))
        return slice + "…"
    }

    private static func dedupeLinks(_ links: [LAAChatDigestLink]) -> [LAAChatDigestLink] {
        var seen = Set<String>()
        return links.filter { seen.insert($0.id).inserted }
    }

    private static func dedupeDetails(_ details: [LAAChatTechnicalDetail]) -> [LAAChatTechnicalDetail] {
        var seen = Set<String>()
        return details.filter { seen.insert($0.id).inserted }
    }

    private static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        firstMatch(regex, in: text) != nil
    }

    private static func firstMatch(_ regex: NSRegularExpression, in text: String) -> NSTextCheckingResult? {
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length))
    }

    private static func capture(_ group: Int, from match: NSTextCheckingResult, in text: String) -> String? {
        guard group < match.numberOfRanges else { return nil }
        let range = match.range(at: group)
        guard range.location != NSNotFound else { return nil }
        return (text as NSString).substring(with: range)
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        let ns = text as NSString
        return regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: template)
    }
}
#endif
