#if LAA_BUILD
import LAAKit
import LAATokens
import SwiftUI
import UIKit

// MARK: - Progress while the turn runs

/// The one line at the end of a running session (owner, 2026-11-12): what the
/// provider is doing in a word, in place of the tool traffic: "Compacting"
/// or the shared “Thinking” status. Fixed
/// height, so the transcript above never jumps when it changes; Reduce
/// Motion keeps the orb still.
struct LAAWorkProgressLine: View {
    let compacting: Bool

    static var height: CGFloat { LAATranscriptMetrics.thoughtMinHeight }

    var body: some View {
        // The shared thinking row (LAAThoughtLine), as in Chat.
        LAAThoughtLine(text: compacting ? LAAWorkPresentation.compacting : LAACopy.chatThinking)
            .padding(.top, LAATranscriptMetrics.turnGap - LAATranscriptMetrics.rowGap)
            .accessibilityIdentifier(compacting ? "work.session.progress.compacting" : "work.session.progress.thinking")
    }
}

// MARK: - Request and running model

/// "▲ 依頼 Fable 5.2 → 実行 Opus 4.8", and when the Bridge saw the switch.
/// The plum stays on the triangle, as the house mark for "check this".
struct LAAWorkMismatchLine: View {
    let mismatch: LAAWorkSessionStyle.Mismatch

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: LAASpacing.x2) {
            Image(systemName: "triangle.fill")
                .laaTextStyle(.note).fontWeight(.semibold)
                .foregroundStyle(LAAColor.attention)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            VStack(alignment: .leading, spacing: 2) {
                (Text(verbatim: "依頼 ").foregroundColor(LAAColor.secondaryText)
                 + Text(verbatim: mismatch.requested).foregroundColor(LAAColor.text)
                 + Text(verbatim: "  →  ").foregroundColor(LAAColor.secondaryText)
                 + Text(verbatim: "実行 ").foregroundColor(LAAColor.secondaryText)
                 + Text(verbatim: mismatch.running).foregroundColor(LAAColor.text).fontWeight(.semibold))
                    .laaTextStyle(.secondary)
                Text(verbatim: mismatch.seen ?? "依頼と違うモデル・推論で動いています")
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Sent, not yet in the conversation

/// A follow-up this device sent, shown until Paseo's history has it. The
/// Bridge holds a follow-up while a turn runs, and only then hands it over.
struct LAAWorkSentEcho: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let attachments: [Attachment]
    /// The newest message the conversation showed when this was sent: only an
    /// owner's message after it can be this one. An ID, not a count: the page
    /// holds only the latest messages, so its length stays the same while the
    /// conversation grows, and an older page loaded above changes it.
    let after: String?
    let sentAt = Date()

    /// The echoes the conversation does not show yet. An owner's message newer
    /// than the echo is the message itself: the one with the same text first,
    /// else the oldest one not yet matched (the Bridge may have reworded it).
    static func pending(_ echoes: [LAAWorkSentEcho], in messages: [LAAWorkConversationMessage]) -> [LAAWorkSentEcho] {
        var claimed = Set<String>()
        var matched = Set<UUID>()
        func candidates(_ echo: LAAWorkSentEcho) -> [LAAWorkConversationMessage] {
            // A message the page no longer holds is older than everything on it.
            let newer = echo.after.flatMap { id in messages.lastIndex { $0.id == id } }
                .map { messages[($0 + 1)...] } ?? messages[...]
            return newer.filter { $0.role == "user" && !claimed.contains($0.id) }
        }
        // Same text first, for every echo; only then the oldest leftover.
        for echo in echoes {
            let trimmed = echo.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let match = candidates(echo).first(where: { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed }) {
                claimed.insert(match.id); matched.insert(echo.id)
            }
        }
        return echoes.filter { echo in
            if matched.contains(echo.id) { return false }
            if let match = candidates(echo).first { claimed.insert(match.id); return false }
            // A day-old echo is not waiting for anything any more.
            return Date().timeIntervalSince(echo.sentAt) < 86_400
        }
    }
}

/// The owner's bubble for an echo, as the transcript draws it, with its own
/// pictures from this device and one quiet line under it.
struct LAAWorkSentEchoRow: View {
    let echo: LAAWorkSentEcho
    let queued: Bool
    @State private var preview: LAAWorkImagePreview.Request?

    var body: some View {
        LAATranscriptOwnerTurn(continues: false) {
            VStack(alignment: .trailing, spacing: 4) {
                LAAOwnerCollapsiblePlainText(
                    text: echo.text, disclosureID: "work-echo:\(echo.id.uuidString)",
                    font: .laaReading(), textStyle: .body,
                    accessibilityPrefix: "work.message.echo",
                    imageCount: echo.attachments.count(where: { $0.kind == .image })
                ) {
                    let images = echo.attachments.compactMap(LAAWorkAttachmentImage.image)
                    if !images.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: LAASpacing.x2)],
                                  alignment: .leading, spacing: LAASpacing.x2) {
                            ForEach(Array(images.enumerated()), id: \.offset) { index, image in
                                Button { preview = .init(images: images, index: index) } label: {
                                    LAAWorkEchoThumb(image: image)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text(verbatim: "添付画像 \(index + 1)を開く"))
                                .accessibilityIdentifier("work.session.echo.image")
                            }
                        }
                    }
                }
                .laaTranscriptOwnerBubble()
                .opacity(0.86)
                Label { Text(verbatim: "送信済み・会話への反映を確認中") }
                    icon: { Image(systemName: "checkmark") }
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
                    // On the caption, not the row: a row's identifier would
                    // also rename its pictures.
                    .accessibilityIdentifier("work.session.echo")
            }
        }
        .laaImagePreview($preview)
    }
}

private struct LAAWorkEchoThumb: View {
    let image: UIImage

    var body: some View {
        Image(uiImage: image).resizable().scaledToFill()
            .frame(width: 96, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous))
    }
}

/// A follow-up the Bridge holds on the Mac (queued) or gave up on (failed).
/// Drawn from the session's own queue, so it survives reopening the page.
struct LAAWorkHeldMessageRow: View {
    let item: LAAWorkSession.Queue.Item
    let busy: Bool
    let resend: () -> Void
    let withdraw: () -> Void

    private var caption: String {
        if item.isFailed {
            let reason = item.error.map { "（\($0)）" } ?? ""
            return LAACopy.WorkTab.heldFailed + reason
        }
        return item.reason == "engine_unreachable" ? LAACopy.WorkTab.heldEngineDown : LAACopy.WorkTab.heldQueued
    }

    var body: some View {
        LAATranscriptOwnerTurn(continues: false) {
            VStack(alignment: .trailing, spacing: 4) {
                LAAOwnerCollapsiblePlainText(
                    text: item.text ?? "\(item.chars ?? 0)文字の指示",
                    disclosureID: "work-held:\(item.id)",
                    font: .laaReading(),
                    textStyle: .body,
                    foregroundStyle: LAAColor.text,
                    accessibilityPrefix: "work.message.held"
                )
                    .textSelection(.enabled)
                    .laaTranscriptOwnerBubble()
                    .opacity(0.86)
                Label { Text(verbatim: caption) }
                    icon: { Image(systemName: item.isFailed ? "exclamationmark.triangle.fill" : (item.reason == "engine_unreachable" ? "clock" : "checkmark")) }
                    .laaTextStyle(.note)
                    .foregroundStyle(item.isFailed ? LAAColor.attention : LAAColor.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("work.session.held")
                HStack(spacing: LAASpacing.x3) {
                    if item.isFailed, item.text != nil {
                        LAAWorkTextAction(title: LAACopy.WorkTab.heldResend, action: resend)
                            .accessibilityIdentifier("work.session.held.resend")
                    }
                    LAAWorkTextAction(title: LAACopy.WorkTab.heldWithdraw, action: withdraw)
                        .accessibilityIdentifier("work.session.held.withdraw")
                }
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.link)
                .disabled(busy)
            }
        }
    }
}

/// A text-only action in a session's recovery paths (resend, withdraw,
/// reconnect, retry, check delivery…). The words keep their style; on iPhone
/// the label's hit area grows to the 44 pt touch target (DESIGN: タップ領域は
/// 44×44pt以上), where a bare text button was only as tall as its line
/// (about 16 pt in the note style). The Mac keeps its pointer-sized controls.
struct LAAWorkTextAction: View {
    let title: String
    var role: ButtonRole? = nil
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            #if targetEnvironment(macCatalyst)
            Text(verbatim: title)
            #else
            Text(verbatim: title).laaControlHitTarget()
            #endif
        }
    }
}

// MARK: - Pictures

enum LAAWorkAttachmentImage {
    /// The picture inside a composer attachment's data URI.
    static func image(_ attachment: Attachment) -> UIImage? {
        guard attachment.kind == .image, let base64 = attachment.uri.components(separatedBy: ",").last,
              let data = Data(base64Encoded: base64) else { return nil }
        return UIImage(data: data)
    }
}

/// One picture to its full size: the whole screen, black, pinch or double-tap
/// to zoom, swipe between the pictures of one message, and a close button.
struct LAAWorkImagePreview: View {
    struct Request: Identifiable {
        let id = UUID()
        let images: [UIImage]
        let index: Int
    }

    let request: Request
    @Environment(\.dismiss) private var dismiss
    @State private var index = 0

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color(laa: LAAThemeSets.laa.dark.bg).ignoresSafeArea()
            TabView(selection: $index) {
                ForEach(Array(request.images.enumerated()), id: \.offset) { offset, image in
                    LAAZoomableImage(image: image).tag(offset)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: request.images.count > 1 ? .automatic : .never))
            .ignoresSafeArea()
            // On the pictures, not the whole stack: a container's identifier
            // would also rename the close button.
            .accessibilityIdentifier("work.image.preview")
            LAAChromeIconButton(icon: .close, label: "Close", identifier: "work.image.preview.close", tint: LAAColor.ivory) {
                dismiss()
            }
            .padding(LAASpacing.x4)
            .keyboardShortcut(.cancelAction)
        }
        .onAppear { index = request.index }
    }
}

private struct LAAZoomableImage: View {
    let image: UIImage
    @State private var scale: CGFloat = 1
    @State private var settled: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var settledOffset: CGSize = .zero

    var body: some View {
        Image(uiImage: image)
            .resizable().scaledToFit()
            .scaleEffect(scale)
            .offset(offset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(MagnifyGesture()
                .onChanged { value in scale = min(5, max(1, settled * value.magnification)) }
                .onEnded { _ in settled = scale; if scale == 1 { reset() } })
            .simultaneousGesture(scale > 1 ? DragGesture()
                .onChanged { value in
                    offset = CGSize(width: settledOffset.width + value.translation.width,
                                    height: settledOffset.height + value.translation.height)
                }
                .onEnded { _ in settledOffset = offset } : nil)
            .onTapGesture(count: 2) {
                withAnimation(LAAGlassMotion.event(.tactilePress)) {
                    if scale > 1 { reset() } else { scale = 2.5; settled = 2.5 }
                }
            }
            .accessibilityLabel(Text(verbatim: "Attachments"))
            .accessibilityAddTraits(.isImage)
    }

    private func reset() {
        scale = 1; settled = 1; offset = .zero; settledOffset = .zero
    }
}

extension View {
    /// Presents a picture request over the whole screen.
    func laaImagePreview(_ request: Binding<LAAWorkImagePreview.Request?>) -> some View {
        sheet(item: request) {
            LAAWorkImagePreview(request: $0).presentationDetents([.large]).presentationDragIndicator(.visible)
        }
    }
}

// MARK: - Visual Reviewer (Veritas)

/// Pure copy and ordering rules shared by the Veritas header cell, the
/// activity sheet, the per-row line and the detail inspection card.
enum LAAWorkReviewerCopy {
    struct Verdict: Equatable {
        let label: String
        let japanese: String
        let tone: LAAWorkTone
        let attention: Bool
    }

    struct HeaderLine2: Equatable {
        let full: String
        let narrow: String
        let tone: LAAWorkTone
    }

    struct Hero: Equatable {
        let sentence: String
        let second: String?
    }

    struct DeferredBreakdown: Equatable {
        let closure: Int?
        let retry: Int?
        let unknown: Int?
        let total: Int
    }

    struct HistoryRow: Equatable, Identifiable {
        let id: String
        let text: String
        let time: String?
        let isError: Bool
    }

    struct ReviewRow: Equatable, Identifiable {
        let id: String
        let sessionID: String
        let ref: String?
        let title: String
        let status: String
        let verdict: Verdict
        let counts: [String]
        let note: String?
        let time: String?
    }

    // MARK: Verdicts

    static func verdict(_ status: String) -> Verdict {
        switch status {
        case "verifying": return Verdict(label: "Verifying", japanese: "検収中", tone: .link, attention: false)
        case "queued": return Verdict(label: "Queued", japanese: "待機中", tone: .secondaryText, attention: false)
        case "verified": return Verdict(label: "Verified", japanese: "検収済み", tone: .secondaryText, attention: false)
        case "rework": return Verdict(label: "Rework", japanese: "手直し", tone: .attention, attention: true)
        case "needs_owner": return Verdict(label: "Decision", japanese: "判断待ち", tone: .attention, attention: true)
        case "archived": return Verdict(label: "Archived", japanese: "アーカイブ済み", tone: .secondaryText, attention: false)
        default:
            let label = status.isEmpty ? "Unknown" : status.capitalized
            return Verdict(label: label, japanese: "未確認", tone: .secondaryText, attention: false)
        }
    }

    static func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    // MARK: Deferred breakdown

    /// Validates the optional closure/retry split against the deferred total.
    /// Invalid or absent values stay unknown and are never counted as retry.
    static func deferredBreakdown(_ snapshot: LAAReviewerSnapshot?) -> DeferredBreakdown? {
        guard let snapshot else { return nil }
        let total: Int?
        if let deferred = snapshot.deferred {
            total = deferred
        } else if snapshot.state == "deferred" {
            total = snapshot.open
        } else {
            total = nil
        }
        guard let total, total >= 0 else { return nil }
        var closure = snapshot.closurePending.flatMap { $0 >= 0 && $0 <= total ? $0 : nil }
        var retry = snapshot.retryPending.flatMap { $0 >= 0 && $0 <= total ? $0 : nil }
        if let c = closure, let r = retry, c > total - r {
            closure = nil
            retry = nil
        }
        let unknown = total - (closure ?? 0) - (retry ?? 0)
        return DeferredBreakdown(closure: closure, retry: retry, unknown: unknown, total: total)
    }

    private static func queuedCount(_ snapshot: LAAReviewerSnapshot) -> Int? {
        guard let open = snapshot.open, open >= 0 else { return nil }
        let held = snapshot.deferred ?? 0
        return (0...open).contains(held) ? open - held : nil
    }

    static func deferredCompact(_ breakdown: DeferredBreakdown) -> String? {
        guard breakdown.total > 0 else { return nil }
        if breakdown.closure == nil && breakdown.retry == nil {
            return "保留 \(breakdown.total)"
        }
        var parts: [String] = []
        if let closure = breakdown.closure, closure > 0 { parts.append("閉鎖保留 \(closure)") }
        if let retry = breakdown.retry, retry > 0 { parts.append("再試行待ち \(retry)") }
        if let unknown = breakdown.unknown, unknown > 0 { parts.append("未確認 \(unknown)") }
        return parts.isEmpty ? "保留 \(breakdown.total)" : parts.joined(separator: "・")
    }

    static func deferredDetail(_ breakdown: DeferredBreakdown) -> String? {
        guard breakdown.total > 0 else { return nil }
        var parts: [String] = []
        if let closure = breakdown.closure, closure > 0 {
            parts.append("要件・配信証跡の完了待ち（閉鎖保留）\(closure)件")
        }
        if let retry = breakdown.retry, retry > 0 {
            parts.append("エラー再試行待ち\(retry)件")
        }
        if parts.isEmpty { return "保留\(breakdown.total)件（内訳未確認）" }
        if let unknown = breakdown.unknown, unknown > 0 {
            parts.append("内訳未確認\(unknown)件")
        }
        return "保留\(breakdown.total)件の内訳: " + parts.joined(separator: "、")
    }

    // MARK: State word

    static func stateWord(_ snapshot: LAAReviewerSnapshot?, loading: Bool = false) -> (text: String, tone: LAAWorkTone) {
        guard let snapshot else {
            return loading ? ("Checking", .secondaryText) : ("Unavailable", .end)
        }
        switch snapshot.state {
        case "running":
            return (snapshot.batchSize.map { "Verifying \($0)" } ?? "Verifying", .link)
        case "queued":
            let base = queuedCount(snapshot).map { "Queued \($0)" } ?? "Queued"
            if let breakdown = deferredBreakdown(snapshot), breakdown.total > 0,
               let compact = deferredCompact(breakdown) {
                return ("\(base)・\(compact)", .secondaryText)
            }
            return (base, .secondaryText)
        case "deferred":
            if let breakdown = deferredBreakdown(snapshot), let compact = deferredCompact(breakdown) {
                return (compact, .secondaryText)
            }
            return (snapshot.open.map { "保留 \($0)" } ?? "保留", .secondaryText)
        case "limited": return ("Limited", .text)
        case "idle": return ("Idle", .secondaryText)
        case "disabled": return ("Off", .secondaryText)
        case "stale": return ("Delayed", .attention)
        case "unavailable": return ("Unavailable", .end)
        default: return ("Unavailable", .end)
        }
    }

    // MARK: Header line 2

    private static func refNumber(_ ref: String) -> Int {
        let digits = ref.drop { !$0.isNumber }
        return Int(digits) ?? Int.max
    }

    static func refsUnderReview(_ sessions: [LAAWorkSession]) -> [String] {
        var seen = Set<String>()
        var refs: [String] = []
        for row in sessions where !row.isArchived {
            guard row.reviewer?.status == "verifying", let ref = LAAWorkRef.display(row.ref) else { continue }
            if seen.insert(ref).inserted { refs.append(ref) }
        }
        return refs.sorted { lhs, rhs in
            let l = refNumber(lhs)
            let r = refNumber(rhs)
            if l != r { return l < r }
            return lhs < rhs
        }
    }

    static func formatRefs(_ refs: [String]) -> String? {
        guard !refs.isEmpty else { return nil }
        if refs.count <= 2 { return refs.joined(separator: ", ") }
        return "\(refs[0]) +\(refs.count - 1)"
    }

    static func newestEventDate(_ snapshot: LAAReviewerSnapshot?, kind: String) -> Date? {
        guard let snapshot else { return nil }
        var newest: Date?
        for event in snapshot.events where event.kind == kind {
            guard let date = LAAWorkFreshness.date(event.at) else { continue }
            if let current = newest {
                if current.timeIntervalSince(date) < 0 { newest = date }
            } else {
                newest = date
            }
        }
        return newest
    }

    static func newestEventAge(_ snapshot: LAAReviewerSnapshot?, kind: String, now: Date = Date()) -> String? {
        guard let date = newestEventDate(snapshot, kind: kind) else { return nil }
        return LAAWorkComputePresentation.shortAge(now.timeIntervalSince(date))
    }

    static func headerLine2(
        snapshot: LAAReviewerSnapshot?,
        sessions: [LAAWorkSession],
        tally: LAAWorkReviewerTally,
        now: Date = Date()
    ) -> HeaderLine2 {
        if snapshot?.state == "running" {
            let refs = formatRefs(refsUnderReview(sessions))
            let elapsed = newestEventAge(snapshot, kind: "started", now: now)
            let parts = [refs, elapsed].compactMap { $0 }.filter { !$0.isEmpty }
            let text = parts.isEmpty ? "—" : parts.joined(separator: " · ")
            return HeaderLine2(full: text, narrow: text, tone: .secondaryText)
        }
        if tally.rework > 0 || tally.needsOwner > 0 {
            var parts: [String] = []
            if tally.rework > 0 { parts.append("Rework \(tally.rework)") }
            if tally.needsOwner > 0 { parts.append("Decision \(tally.needsOwner)") }
            let narrow = tally.needsOwner > 0
                ? "▲ Decision \(tally.needsOwner)"
                : "▲ Rework \(tally.rework)"
            return HeaderLine2(full: "▲ " + parts.joined(separator: " · "), narrow: narrow, tone: .attention)
        }
        if let last = newestEventAge(snapshot, kind: "finished", now: now) {
            return HeaderLine2(full: "Last \(last)", narrow: "Last \(last)", tone: .secondaryText)
        }
        return HeaderLine2(full: "—", narrow: "—", tone: .secondaryText)
    }

    static func headerAccessibilityValue(
        snapshot: LAAReviewerSnapshot?,
        sessions: [LAAWorkSession],
        tally: LAAWorkReviewerTally,
        loading: Bool = false,
        now: Date = Date()
    ) -> String {
        var parts: [String] = []
        if let snapshot {
            switch snapshot.state {
            case "running":
                let refs = refsUnderReview(sessions)
                let count = snapshot.batchSize ?? (refs.isEmpty ? nil : refs.count)
                parts.append(count.map { "検収中\($0)件" } ?? "検収中")
                if !refs.isEmpty { parts.append(refs.joined(separator: "、")) }
            case "queued":
                var queued = queuedCount(snapshot).map { "待機\($0)件" } ?? "待機中"
                if let breakdown = deferredBreakdown(snapshot), breakdown.total > 0,
                   let detail = deferredDetail(breakdown) {
                    queued += "、\(detail)"
                }
                parts.append(queued)
            case "deferred":
                if let breakdown = deferredBreakdown(snapshot), let detail = deferredDetail(breakdown) {
                    parts.append(detail)
                } else {
                    parts.append((snapshot.deferred ?? snapshot.open).map { "保留\($0)件" } ?? "保留中")
                }
            case "limited": parts.append("上限で停止中")
            case "idle": parts.append("現在、検収処理は動いていません")
            case "disabled": parts.append("停止中")
            case "stale": parts.append("状態が遅れています")
            default: parts.append("状態を確認できません")
            }
        } else {
            parts.append(loading ? "状態を確認中" : "状態を確認できません")
        }
        var tallyParts: [String] = []
        if tally.rework > 0 { tallyParts.append("手直し\(tally.rework)件") }
        if tally.needsOwner > 0 { tallyParts.append("判断待ち\(tally.needsOwner)件") }
        if tally.verifying > 0 { tallyParts.append("検証中\(tally.verifying)件") }
        if tally.queued > 0 { tallyParts.append("待機\(tally.queued)件") }
        if tally.verified > 0 { tallyParts.append("検収済み\(tally.verified)件") }
        if !tallyParts.isEmpty { parts.append(tallyParts.joined(separator: "、")) }
        return parts.joined(separator: "。") + "。"
    }

    // MARK: Hero

    static func hero(
        _ snapshot: LAAReviewerSnapshot?,
        sessions: [LAAWorkSession],
        now: Date = Date()
    ) -> Hero {
        guard let snapshot else {
            return Hero(sentence: "検収の状態を確認できません。接続を確認してください。", second: nil)
        }
        switch snapshot.state {
        case "running":
            let refs = refsUnderReview(sessions)
            let sentence: String
            if refs.count == 2 {
                sentence = "\(refs[0])と\(refs[1])を検収しています。"
            } else if refs.count > 2 {
                sentence = "\(refs.joined(separator: "、"))を検収しています。"
            } else if let count = snapshot.batchSize ?? snapshot.open {
                sentence = "\(count)件を検収しています。"
            } else {
                sentence = "検収しています。"
            }
            let second = newestEventDate(snapshot, kind: "started").map {
                "\(LAADateText.string($0, .time))に開始"
            }
            return Hero(sentence: sentence, second: second)
        case "queued":
            let sentence = queuedCount(snapshot).map { "\($0)件が検収の順番を待っています。" }
                ?? "検収の順番を待っています。"
            let second = deferredBreakdown(snapshot).flatMap { $0.total > 0 ? deferredDetail($0) : nil }
            return Hero(sentence: sentence, second: second)
        case "deferred":
            guard let breakdown = deferredBreakdown(snapshot), breakdown.total > 0 else {
                return Hero(sentence: "保留中の検収があります。", second: nil)
            }
            let closure = breakdown.closure ?? 0
            let retry = breakdown.retry ?? 0
            let unknown = breakdown.unknown ?? 0
            let sentence: String
            if closure > 0 && retry > 0 {
                sentence = "\(closure)件が要件・配信証跡の完了待ち（閉鎖保留）、\(retry)件がエラー再試行待ちです。"
            } else if closure > 0 {
                sentence = "\(closure)件が要件・配信証跡の完了待ち（閉鎖保留）です。"
            } else if retry > 0 {
                sentence = "\(retry)件がエラー再試行待ちです。"
            } else {
                sentence = "\(breakdown.total)件が保留中です。"
            }
            let second: String? = unknown > 0 ? "内訳未確認\(unknown)件" : nil
            return Hero(sentence: sentence, second: second)
        case "limited":
            let second = snapshot.open.flatMap { $0 > 0 ? "\($0)件が待機中" : nil }
            return Hero(sentence: "上限に達したため、検収の起動を止めています。", second: second)
        case "idle":
            return Hero(sentence: "現在、検収処理は動いていません。", second: nil)
        case "disabled":
            return Hero(sentence: "検収は停止中です。", second: nil)
        case "stale":
            let sentence = LAAWorkFreshness.date(snapshot.checkedAt).map {
                "\(LAADateText.string($0, .time))から状態が更新されていません。"
            } ?? "状態が更新されていません。"
            return Hero(sentence: sentence, second: nil)
        default:
            return Hero(sentence: "検収の状態を確認できません。接続を確認してください。", second: nil)
        }
    }

    // MARK: History

    static func durationLabel(_ interval: TimeInterval) -> String {
        let total = max(0, Int(interval.rounded()))
        if total >= 3600 { return "\(total / 3600)時間\((total % 3600) / 60)分" }
        if total >= 60 { return "\(total / 60)分\(total % 60)秒" }
        return "\(total)秒"
    }

    static func isErrorEvent(_ kind: String) -> Bool {
        kind == "failed" || kind == "launch_failed" || kind == "timeout"
    }

    static func eventText(_ event: LAAReviewerSnapshot.Event) -> String {
        switch event.kind {
        case "started": return "検収を開始（\(event.count)件）"
        case "finished": return "検収を完了（\(event.count)件）"
        case "archived": return "アーカイブしました（\(event.count)件）"
        case "failed": return "検収が中断しました"
        case "launch_failed": return "検収を起動できませんでした"
        case "timeout": return "時間切れで停止しました"
        default: return "種類を確認できない記録です"
        }
    }

    static func historyRows(_ events: [LAAReviewerSnapshot.Event], now: Date = Date()) -> [HistoryRow] {
        let ordered = events.enumerated().sorted { lhs, rhs in
            let l = LAAWorkFreshness.date(lhs.element.at)?.timeIntervalSince1970 ?? -Double.greatestFiniteMagnitude
            let r = LAAWorkFreshness.date(rhs.element.at)?.timeIntervalSince1970 ?? -Double.greatestFiniteMagnitude
            if l != r { return r < l }
            return lhs.offset < rhs.offset
        }.map(\.element)
        let limited = Array(ordered.prefix(8))
        var rows: [HistoryRow] = []
        var index = 0
        while index < limited.count {
            let event = limited[index]
            if event.kind == "finished", index + 1 < limited.count {
                let next = limited[index + 1]
                if next.kind == "started", next.count == event.count,
                   let finished = LAAWorkFreshness.date(event.at),
                   let started = LAAWorkFreshness.date(next.at) {
                    rows.append(HistoryRow(
                        id: "\(event.at):merged:\(index)",
                        text: "検収を完了（\(event.count)件・\(durationLabel(finished.timeIntervalSince(started)))）",
                        time: LAAWorkComputePresentation.timeLabel(event.at, now: now),
                        isError: false
                    ))
                    index += 2
                    continue
                }
            }
            rows.append(HistoryRow(
                id: "\(event.at):\(event.kind):\(index)",
                text: eventText(event),
                time: LAAWorkComputePresentation.timeLabel(event.at, now: now),
                isError: isErrorEvent(event.kind)
            ))
            index += 1
        }
        return rows
    }

    // MARK: Counts

    static func checkedTotal(_ reviewer: LAAWorkSession.ReviewerState) -> Int? {
        if let count = reviewer.checkedCount { return count }
        if let items = reviewer.checkedItems { return items.count }
        return nil
    }

    static func unmetTotal(_ reviewer: LAAWorkSession.ReviewerState) -> Int? {
        if let count = reviewer.unmetCount { return count }
        if let codes = reviewer.surfaceTruth?.failedCodes { return codes.count }
        return nil
    }

    static func residualTotal(_ reviewer: LAAWorkSession.ReviewerState) -> Int? {
        reviewer.residualCount
    }

    static func passedLabel(_ reviewer: LAAWorkSession.ReviewerState) -> String {
        reviewer.status == "verified" && reviewer.verifierBy == "reviewer" ? "Passed" : "Checked"
    }

    static func reviewRowCounts(_ reviewer: LAAWorkSession.ReviewerState) -> [String] {
        var parts: [String] = []
        if let unmet = unmetTotal(reviewer), unmet > 0 { parts.append("Unmet \(unmet)") }
        if let residual = residualTotal(reviewer), residual > 0 { parts.append("Residual \(residual)") }
        if let checked = checkedTotal(reviewer), checked > 0 {
            parts.append("\(passedLabel(reviewer)) \(checked)")
        }
        return parts
    }

    static func rowCount(_ reviewer: LAAWorkSession.ReviewerState) -> (english: String, japanese: String)? {
        if let unmet = unmetTotal(reviewer), unmet > 0 {
            return ("Unmet \(unmet)", "未達\(unmet)件")
        }
        if let residual = residualTotal(reviewer), residual > 0 {
            return ("Residual \(residual)", "残り\(residual)件")
        }
        if let checked = checkedTotal(reviewer), checked > 0 {
            return ("\(passedLabel(reviewer)) \(checked)", "確認済み\(checked)件")
        }
        return nil
    }

    static func collapsedCounts(_ reviewer: LAAWorkSession.ReviewerState) -> String? {
        var parts: [String] = []
        if let checked = checkedTotal(reviewer), checked > 0 {
            parts.append("\(passedLabel(reviewer)) \(checked)")
        }
        if let unmet = unmetTotal(reviewer), unmet > 0 { parts.append("Unmet \(unmet)") }
        if let residual = residualTotal(reviewer), residual > 0 { parts.append("Residual \(residual)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func rowNote(_ reviewer: LAAWorkSession.ReviewerState) -> String? {
        guard reviewer.needsAttention else { return nil }
        return nonEmpty(reviewer.note)
    }

    static func rowAccessibility(_ reviewer: LAAWorkSession.ReviewerState) -> String {
        let verdict = verdict(reviewer.status)
        var parts = ["Veritas", verdict.japanese]
        if let count = rowCount(reviewer) { parts.append(count.japanese) }
        if let note = rowNote(reviewer) { parts.append(note) }
        return parts.joined(separator: "、")
    }

    // MARK: Details

    static func hasDetails(_ reviewer: LAAWorkSession.ReviewerState) -> Bool {
        if nonEmpty(reviewer.note) != nil { return true }
        if nonEmpty(reviewer.evidence) != nil { return true }
        if let items = reviewer.checkedItems, !items.isEmpty { return true }
        if reviewer.surfaceTruth != nil { return true }
        if let residual = reviewer.residualCount, residual > 0 { return true }
        if let unmet = reviewer.unmetCount, unmet > 0 { return true }
        return false
    }

    static func failureMessage(_ code: String) -> String {
        failureMessageKnown(code) ?? "そのほかの未達 1件"
    }

    private static func failureMessageKnown(_ code: String) -> String? {
        switch code {
        case "surface_truth_ios_unverified": return "iPhone版を確認できていません"
        case "surface_truth_missing_proof": return "依頼された画面の証跡がありません"
        case "surface_truth_mac_unverified": return "Mac版を確認できていません"
        case "surface_truth_video_unverified": return "動画を確認できていません"
        case "surface_truth_visual_unverified": return "画面の見た目を確認できていません"
        case "surface_truth_backend_only": return "画面ではなくバックエンドだけの確認です"
        case "surface_truth_subpage_only": return "依頼されたページ本体を確認できていません"
        case "surface_truth_route_mismatch": return "確認した画面が依頼と違います"
        case "surface_truth_device_mismatch": return "確認した端末が依頼と違います"
        case "live_hp_root_unverified": return "HPの本体を確認できていません"
        case "backend_only_proof": return "バックエンドだけの証跡です"
        default: return nil
        }
    }

    static func unmetMessages(_ reviewer: LAAWorkSession.ReviewerState) -> [String] {
        let codes = reviewer.surfaceTruth?.failedCodes ?? []
        var messages: [String] = []
        var unknown = 0
        for code in codes {
            if let message = failureMessageKnown(code) {
                messages.append(message)
            } else {
                unknown += 1
            }
        }
        if unknown > 0 { messages.append("そのほかの未達 \(unknown)件") }
        if messages.isEmpty, let unmet = reviewer.unmetCount, unmet > 0 {
            messages.append("そのほかの未達 \(unmet)件")
        }
        return messages
    }

    static func surfaceLabel(_ raw: String) -> String? {
        switch raw {
        case "ios_testflight": return "iPhone（TestFlight）"
        case "mac_app": return "Macアプリ"
        case "web_top_route": return "Webトップ"
        case "web_explicit_route", "web_route": return "Webページ"
        case "web_visual_asset": return "Webの画像・3D"
        case "drive_video": return "動画（Drive）"
        default: return nil
        }
    }

    static func requiredSurfacesText(_ required: [String]) -> String? {
        guard !required.isEmpty else { return nil }
        var labels: [String] = []
        var seen = Set<String>()
        var unknown = 0
        for raw in required {
            if let label = surfaceLabel(raw) {
                if seen.insert(label).inserted { labels.append(label) }
            } else {
                unknown += 1
            }
        }
        if unknown > 0 { labels.append("その他の対象面 \(unknown)件") }
        return labels.isEmpty ? nil : labels.joined(separator: "、")
    }

    static func metadata(_ reviewer: LAAWorkSession.ReviewerState) -> String? {
        var parts: [String] = []
        parts.append(reviewer.verifierDisplayName ?? nonEmpty(reviewer.reviewer) ?? "Veritas")
        if let reworks = reviewer.reworkCount, reworks > 0 {
            parts.append("手直し\(reworks)回目")
        }
        if let date = LAAWorkFreshness.date(reviewer.updatedAt) {
            parts.append(LAAWorkComputePresentation.monthDayMinute(date))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Review list

    static func reviewRows(_ sessions: [LAAWorkSession], now: Date = Date()) -> [ReviewRow] {
        struct Ranked {
            let row: ReviewRow
            let rank: Int
            let time: TimeInterval
        }
        var ranked: [Ranked] = []
        for session in sessions where !session.isArchived {
            guard let reviewer = session.reviewer else { continue }
            let rank: Int
            switch reviewer.status {
            case "needs_owner": rank = 0
            case "rework": rank = 1
            case "verifying": rank = 2
            case "queued": rank = 3
            case "verified": rank = 4
            default: continue
            }
            let rawTime = reviewer.updatedAt ?? session.updatedAt
            let time = LAAWorkFreshness.date(rawTime)?.timeIntervalSince1970 ?? -Double.greatestFiniteMagnitude
            let row = ReviewRow(
                id: session.id,
                sessionID: session.id,
                ref: LAAWorkRef.display(session.ref),
                title: session.name,
                status: reviewer.status,
                verdict: verdict(reviewer.status),
                counts: reviewRowCounts(reviewer),
                note: rowNote(reviewer),
                time: LAAWorkComputePresentation.timeLabel(rawTime, now: now)
            )
            ranked.append(Ranked(row: row, rank: rank, time: time))
        }
        ranked.sort { lhs, rhs in
            if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
            if lhs.time != rhs.time { return rhs.time < lhs.time }
            return lhs.row.id < rhs.row.id
        }
        var verifiedCount = 0
        var result: [ReviewRow] = []
        for item in ranked {
            if item.row.status == "verified" {
                guard verifiedCount < 10 else { continue }
                verifiedCount += 1
            }
            result.append(item.row)
        }
        return result
    }
}

/// Live Reviewer (Veritas) tallies across unarchived sessions so the owner can
/// see verification running, queued, reworked, or passed at a glance.
struct LAAWorkReviewerTally: Equatable {
    var verifying = 0
    var queued = 0
    var rework = 0
    var verified = 0
    var needsOwner = 0

    var isEmpty: Bool {
        verifying == 0 && queued == 0 && rework == 0 && verified == 0 && needsOwner == 0
    }

    init(sessions: [LAAWorkSession]) {
        for row in sessions where !row.isArchived {
            guard let status = row.reviewer?.status else { continue }
            switch status {
            case "verifying": verifying += 1
            case "queued": queued += 1
            case "rework": rework += 1
            case "verified": verified += 1
            case "needs_owner": needsOwner += 1
            default: break
            }
        }
    }

    init(verifying: Int = 0, queued: Int = 0, rework: Int = 0, verified: Int = 0, needsOwner: Int = 0) {
        self.verifying = verifying
        self.queued = queued
        self.rework = rework
        self.verified = verified
        self.needsOwner = needsOwner
    }

    var accessibilityText: String {
        var parts: [String] = []
        if verifying > 0 { parts.append("Verifying \(verifying)") }
        if queued > 0 { parts.append("Queued \(queued)") }
        if rework > 0 { parts.append("Rework \(rework)") }
        if needsOwner > 0 { parts.append("Decision \(needsOwner)") }
        if verified > 0 { parts.append("Verified \(verified)") }
        return parts.isEmpty ? "Veritas idle" : "Veritas: " + parts.joined(separator: ", ")
    }
}

/// Five equal columns summarizing the visible Session rows in the review
/// activity sheet. At accessibility text sizes they become five rows.
struct LAAWorkReviewerActivityStrip: View {
    let tally: LAAWorkReviewerTally
    var listLoaded: Bool = true
    @Environment(\.dynamicTypeSize) private var typeSize

    private struct Column: Identifiable {
        let id: String
        let label: String
        let value: Int
        let attention: Bool
    }

    private var columns: [Column] {
        [
            Column(id: "verifying", label: "Verifying", value: tally.verifying, attention: false),
            Column(id: "queued", label: "Queued", value: tally.queued, attention: false),
            Column(id: "rework", label: "Rework", value: tally.rework, attention: true),
            Column(id: "decision", label: "Decision", value: tally.needsOwner, attention: true),
            Column(id: "verified", label: "Verified", value: tally.verified, attention: false),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            Text(verbatim: "Sessions")
                .laaTextStyle(.section).foregroundStyle(LAAColor.text)
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: LAASpace.s8) {
                    ForEach(columns) { column in
                        HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                            Text(verbatim: column.label)
                                .laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                            Spacer(minLength: LAASpace.s8)
                            columnValue(column)
                        }
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    ForEach(columns) { column in
                        VStack(alignment: .leading, spacing: LAASpace.s4) {
                            columnValue(column)
                            Text(verbatim: column.label)
                                .laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: tally.accessibilityText))
        .accessibilityIdentifier("work.sessions.reviewer.strip")
    }

    @ViewBuilder private func columnValue(_ column: Column) -> some View {
        Text(verbatim: listLoaded ? "\(column.value)" : "—")
            .laaTextStyle(.body).fontWeight(.semibold).monospacedDigit()
            .foregroundStyle(column.attention && listLoaded && column.value > 0 ? LAAColor.attention : LAAColor.text)
    }
}

/// Compact one-line Veritas inspection status inside each Work Session row.
struct LAAWorkReviewerRowLine: View {
    let reviewer: LAAWorkSession.ReviewerState
    let sessionID: String

    private var badgeState: LAAStaffMotionState {
        switch reviewer.status {
        case "verifying": .thinking
        case "verified": .done
        case "rework": .error
        default: .idle
        }
    }

    private var countTone: Color {
        if let unmet = LAAWorkReviewerCopy.unmetTotal(reviewer), unmet > 0 { return LAAColor.attention }
        return LAAColor.secondaryText
    }

    var body: some View {
        let verdict = LAAWorkReviewerCopy.verdict(reviewer.status)
        let note = LAAWorkReviewerCopy.rowNote(reviewer)
        return Group {
            if let note {
                ViewThatFits(in: .horizontal) {
                    row(verdict: verdict, note: note)
                    row(verdict: verdict, note: nil)
                }
            } else {
                row(verdict: verdict, note: nil)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: LAAWorkReviewerCopy.rowAccessibility(reviewer)))
        .accessibilityIdentifier("work.session.\(sessionID).reviewer")
    }

    private func row(verdict: LAAWorkReviewerCopy.Verdict, note: String?) -> some View {
        HStack(alignment: .center, spacing: LAASpace.s4) {
            LAAStaffThinkingBadge(
                profile: reviewer.profile ?? "laa-reviewer",
                state: badgeState,
                size: 15
            )
            if verdict.attention {
                Text(LAAShape.attention)
                    .laaTextStyle(.note)
                    .foregroundStyle(verdict.tone.color)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityHidden(true)
            }
            Text(verbatim: verdict.label)
                .laaTextStyle(.note)
                .fontWeight(.semibold)
                .foregroundStyle(verdict.tone.color)
                .fixedSize(horizontal: true, vertical: false)
            if let count = LAAWorkReviewerCopy.rowCount(reviewer) {
                Text(verbatim: "·")
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityHidden(true)
                Text(verbatim: count.english)
                    .laaTextStyle(.note)
                    .foregroundStyle(countTone)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if let note {
                Text(verbatim: "·")
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityHidden(true)
                Text(verbatim: note)
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }
}

/// Expandable Veritas independent inspection card at the top of Session Detail:
/// flat editorial section between two hairlines, with verdict note, unmet items
/// in Japanese, residual items, checks, surface proof, evidence and metadata.
struct LAAWorkReviewerInspectionCard: View {
    let reviewer: LAAWorkSession.ReviewerState
    let sessionID: String

    @State private var expanded: Bool

    init(reviewer: LAAWorkSession.ReviewerState, sessionID: String) {
        self.reviewer = reviewer
        self.sessionID = sessionID
        _expanded = State(initialValue: reviewer.needsAttention)
    }

    private var badgeState: LAAStaffMotionState {
        switch reviewer.status {
        case "verifying": .thinking
        case "verified": .done
        case "rework": .error
        default: .idle
        }
    }

    private var hasDetails: Bool { LAAWorkReviewerCopy.hasDetails(reviewer) }

    private var defaultSubtitle: String {
        switch reviewer.status {
        case "verifying": "実物を検収しています。"
        case "queued": "完了ターンの独立検収を待機しています"
        case "verified": "実物・依頼面の独立検収を通過しました"
        case "rework": "実物確認の不足または依頼面不一致のため手直しを指示しました"
        case "needs_owner": "社長判断が必要な項目を判断ボードへ分離しました"
        case "archived": "独立検収後にアーカイブされました"
        default: "独立検収の状態を確認しています"
        }
    }

    private var collapsedSecondLine: String {
        if let counts = LAAWorkReviewerCopy.collapsedCounts(reviewer) { return counts }
        if let note = LAAWorkReviewerCopy.nonEmpty(reviewer.note) { return note }
        return defaultSubtitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle().fill(LAAColor.separator)
                .frame(height: LAAStroke.rule)
                .accessibilityHidden(true)
            if hasDetails {
                Button {
                    withAnimation(LAAGlassMotion.event(.bar)) { expanded.toggle() }
                } label: {
                    collapsed
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("work.session.\(sessionID).reviewerCard.toggle")
                .accessibilityHint(Text(verbatim: expanded ? "閉じる" : "開く"))
            } else {
                collapsed
            }
            if expanded && hasDetails {
                Rectangle().fill(LAAColor.separator)
                    .frame(height: LAAStroke.rule)
                    .accessibilityHidden(true)
                expandedContent
                    .padding(.top, LAASpace.s8)
                    .padding(.bottom, LAASpace.s12)
            }
            Rectangle().fill(LAAColor.separator)
                .frame(height: LAAStroke.rule)
                .accessibilityHidden(true)
        }
        .onChange(of: reviewer.status) { _, status in
            if status == "rework" || status == "needs_owner" {
                withAnimation(LAAGlassMotion.event(.bar)) { expanded = true }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("work.session.\(sessionID).reviewerCard")
    }

    private var collapsed: some View {
        let verdict = LAAWorkReviewerCopy.verdict(reviewer.status)
        return HStack(alignment: .center, spacing: LAASpace.s8) {
            LAAStaffThinkingBadge(
                profile: reviewer.profile ?? "laa-reviewer",
                state: badgeState,
                size: 28
            )
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: LAASpace.s4) {
                    if verdict.attention {
                        Text(LAAShape.attention)
                            .laaTextStyle(.body)
                            .foregroundStyle(verdict.tone.color)
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: verdict.label)
                        .laaTextStyle(.body)
                        .fontWeight(.semibold)
                        .foregroundStyle(verdict.tone.color)
                    Spacer(minLength: LAASpace.s8)
                    if let time = LAAWorkComputePresentation.timeLabel(reviewer.updatedAt) {
                        Text(verbatim: time)
                            .laaTextStyle(.note).monospacedDigit()
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                    if hasDetails {
                        Image(systemName: "chevron.down")
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                    }
                }
                Text(verbatim: collapsedSecondLine)
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, LAASpace.s8)
        .frame(minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var expandedContent: some View {
        VStack(alignment: .leading, spacing: LAASpace.s16) {
            if let note = LAAWorkReviewerCopy.nonEmpty(reviewer.note) {
                section(title: "Note") {
                    Text(verbatim: note)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            let unmet = LAAWorkReviewerCopy.unmetMessages(reviewer)
            if !unmet.isEmpty {
                section(title: "Unmet") {
                    VStack(alignment: .leading, spacing: LAASpace.s4) {
                        ForEach(Array(unmet.enumerated()), id: \.offset) { _, message in
                            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                                Text(LAAShape.attention)
                                    .laaTextStyle(.note)
                                    .foregroundStyle(LAAColor.attention)
                                    .accessibilityHidden(true)
                                Text(verbatim: message)
                                    .laaTextStyle(.secondary)
                                    .foregroundStyle(LAAColor.text)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            if let residual = reviewer.residualCount, residual > 0 {
                section(title: "Residual") {
                    Text(verbatim: "\(residual)件は別の作業で対応します。")
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let items = reviewer.checkedItems, !items.isEmpty {
                section(title: "Checks") {
                    VStack(alignment: .leading, spacing: LAASpace.s4) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                                LAAIconImage(.check, size: LAAIconSize.inline * LAAType.platformScale)
                                    .foregroundStyle(LAAColor.link)
                                Text(verbatim: item)
                                    .laaTextStyle(.secondary)
                                    .foregroundStyle(LAAColor.text)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            if let surface = reviewer.surfaceTruth {
                section(title: "Surface") {
                    VStack(alignment: .leading, spacing: LAASpace.s4) {
                        HStack(spacing: LAASpace.s4) {
                            if !surface.ok {
                                Text(LAAShape.attention)
                                    .laaTextStyle(.note)
                                    .foregroundStyle(LAAColor.attention)
                                    .accessibilityHidden(true)
                            }
                            Text(verbatim: surface.ok ? "Passed" : "Unmet")
                                .laaTextStyle(.note)
                                .fontWeight(.semibold)
                                .foregroundStyle(surface.ok ? LAAColor.link : LAAColor.attention)
                        }
                        if let required = surface.required,
                           let text = LAAWorkReviewerCopy.requiredSurfacesText(required) {
                            Text(verbatim: "対象面: \(text)")
                                .laaTextStyle(.secondary)
                                .foregroundStyle(LAAColor.text)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if let evidence = LAAWorkReviewerCopy.nonEmpty(reviewer.evidence) {
                section(title: "Evidence") {
                    Text(verbatim: evidence)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            if let meta = LAAWorkReviewerCopy.metadata(reviewer) {
                Text(verbatim: meta)
                    .laaTextStyle(.note).monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func section<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            Text(verbatim: title)
                .laaTextStyle(.note).fontWeight(.medium)
                .foregroundStyle(LAAColor.secondaryText)
            content()
        }
    }
}
#endif
