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
                VStack(alignment: .leading, spacing: LAASpacing.x2) {
                    if !echo.text.isEmpty {
                        LAAOwnerCollapsiblePlainText(
                            text: echo.text,
                            disclosureID: "work-echo:\(echo.id.uuidString)",
                            font: .laaReading(),
                            textStyle: .body,
                            foregroundStyle: LAAColor.text,
                            accessibilityPrefix: "work.message.echo"
                        )
                    }
                    let images = echo.attachments.compactMap(LAAWorkAttachmentImage.image)
                    if !images.isEmpty {
                        HStack(spacing: LAASpacing.x2) {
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
                        Button(LAACopy.WorkTab.heldResend, action: resend)
                            .accessibilityIdentifier("work.session.held.resend")
                    }
                    Button(LAACopy.WorkTab.heldWithdraw, action: withdraw)
                        .accessibilityIdentifier("work.session.held.withdraw")
                }
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.link)
                .disabled(busy)
            }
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
                withAnimation(.easeOut(duration: 0.2)) {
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

/// Calm hairline-bordered live Veritas activity strip placed beneath the
/// Sessions tally line (iPhone and Mac).
struct LAAWorkReviewerActivityStrip: View {
    let tally: LAAWorkReviewerTally

    var body: some View {
        HStack(alignment: .center, spacing: LAASpacing.x2) {
            LAAStaffThinkingBadge(
                profile: "laa-reviewer",
                state: tally.verifying > 0 ? .thinking : (tally.rework > 0 ? .error : .idle),
                size: 20
            )
            Text(verbatim: "Veritas")
                .laaTextStyle(.secondary)
                .fontWeight(.medium)
                .foregroundStyle(LAAColor.text)
                .fixedSize(horizontal: true, vertical: false)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: LAASpace.s12) { counts.fixedSize() }
                VStack(alignment: .leading, spacing: LAASpace.s4) { counts }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, LAASpacing.x3)
        .padding(.vertical, LAASpacing.x2)
        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: tally.accessibilityText))
        .accessibilityIdentifier("work.sessions.reviewer.strip")
    }

    @ViewBuilder private var counts: some View {
        if tally.verifying > 0 {
            HStack(spacing: LAASpace.s4) {
                LAAStatusMark(.running)
                Text(verbatim: "Verifying \(tally.verifying)")
                    .laaTextStyle(.note).monospacedDigit()
                    .foregroundStyle(LAAColor.link)
            }
        }
        if tally.queued > 0 {
            HStack(spacing: LAASpace.s4) {
                LAAStatusMark(.waiting)
                Text(verbatim: "Queued \(tally.queued)")
                    .laaTextStyle(.note).monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
            }
        }
        if tally.rework > 0 {
            HStack(spacing: LAASpace.s4) {
                Text(LAAShape.attention)
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.attention)
                Text(verbatim: "Rework \(tally.rework)")
                    .laaTextStyle(.note).monospacedDigit()
                    .foregroundStyle(LAAColor.attention)
            }
        }
        if tally.needsOwner > 0 {
            HStack(spacing: LAASpace.s4) {
                Text(LAAShape.attention)
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.attention)
                Text(verbatim: "Decision \(tally.needsOwner)")
                    .laaTextStyle(.note).monospacedDigit()
                    .foregroundStyle(LAAColor.attention)
            }
        }
        if tally.verified > 0 {
            HStack(spacing: LAASpace.s4) {
                LAAStatusMark(.done)
                Text(verbatim: "Verified \(tally.verified)")
                    .laaTextStyle(.note).monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
            }
        }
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

    private var statusColor: Color {
        switch reviewer.status {
        case "verifying", "verified": LAAColor.link
        case "rework", "needs_owner": LAAColor.attention
        default: LAAColor.secondaryText
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: LAASpace.s4) {
            LAAStaffThinkingBadge(
                profile: reviewer.profile ?? "laa-reviewer",
                state: badgeState,
                size: 15
            )
            if reviewer.needsAttention {
                Text(LAAShape.attention)
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.attention)
                    .accessibilityHidden(true)
            }
            Text(verbatim: "\(reviewer.reviewer ?? "Veritas") · \(reviewer.shortLabel)")
                .laaTextStyle(.note)
                .fontWeight(.medium)
                .foregroundStyle(statusColor)
                .fixedSize(horizontal: true, vertical: false)
            if let summary = reviewer.displaySummary, !summary.isEmpty {
                Text(verbatim: summary)
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("work.session.\(sessionID).reviewer")
    }
}

/// Expandable Veritas independent inspection card at the top of Session Detail,
/// surfacing real-time stage, Surface-Truth gate proof, verdict note, evidence,
/// and checked items.
struct LAAWorkReviewerInspectionCard: View {
    let reviewer: LAAWorkSession.ReviewerState
    let sessionID: String

    @State private var expanded: Bool

    init(reviewer: LAAWorkSession.ReviewerState, sessionID: String) {
        self.reviewer = reviewer
        self.sessionID = sessionID
        _expanded = State(initialValue: reviewer.needsAttention || reviewer.isActivelyVerifying)
    }

    private var badgeState: LAAStaffMotionState {
        switch reviewer.status {
        case "verifying": .thinking
        case "verified": .done
        case "rework": .error
        default: .idle
        }
    }

    private var statusColor: Color {
        switch reviewer.status {
        case "verifying", "verified": LAAColor.link
        case "rework", "needs_owner": LAAColor.attention
        default: LAAColor.secondaryText
        }
    }

    private var defaultSubtitle: String {
        switch reviewer.status {
        case "verifying": "依頼面と実物を独立検収しています"
        case "queued": "完了ターンの独立検収を待機しています"
        case "verified": "実物・依頼面の独立検収を通過しました"
        case "rework": "実物確認の不足または依頼面不一致のため手直しを指示しました"
        case "needs_owner": "社長判断が必要な項目を判断ボードへ分離しました"
        case "archived": "独立検収後にアーカイブされました"
        default: "独立検収の状態を確認しています"
        }
    }

    private var hasDetails: Bool {
        reviewer.surfaceTruth != nil
            || !(reviewer.note ?? "").isEmpty
            || !(reviewer.evidence ?? "").isEmpty
            || !(reviewer.checkedItems ?? []).isEmpty
            || reviewer.verifierDisplayName != nil
            || reviewer.updatedAt != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                guard hasDetails else { return }
                withAnimation(.easeOut(duration: 0.18)) { expanded.toggle() }
            } label: {
                HStack(alignment: .center, spacing: LAASpacing.x3) {
                    LAAStaffThinkingBadge(
                        profile: reviewer.profile ?? "laa-reviewer",
                        state: badgeState,
                        size: 28
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: LAASpace.s4) {
                            Text(verbatim: reviewer.reviewer ?? "Veritas")
                                .laaTextStyle(.secondary)
                                .fontWeight(.semibold)
                                .foregroundStyle(LAAColor.text)
                            if reviewer.needsAttention {
                                Text(LAAShape.attention)
                                    .laaTextStyle(.note)
                                    .foregroundStyle(LAAColor.attention)
                            }
                            Text(verbatim: reviewer.shortLabel)
                                .laaTextStyle(.note)
                                .fontWeight(.semibold)
                                .foregroundStyle(statusColor)
                            if let reworks = reviewer.reworkCount, reworks > 0 {
                                Text(verbatim: "· Rework \(reworks)")
                                    .laaTextStyle(.note).monospacedDigit()
                                    .foregroundStyle(LAAColor.secondaryText)
                            }
                        }
                        Text(verbatim: reviewer.displaySummary ?? defaultSubtitle)
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                            .lineLimit(expanded ? nil : 1)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if hasDetails {
                        Image(systemName: "chevron.down")
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                    }
                }
                .padding(LAASpacing.x3)
                .frame(minHeight: LAASpacing.minimumTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("work.session.\(sessionID).reviewerCard.toggle")

            if expanded && hasDetails {
                Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                VStack(alignment: .leading, spacing: LAASpacing.x3) {
                    if let surface = reviewer.surfaceTruth {
                        surfaceTruthSection(surface)
                    }
                    if let note = reviewer.note, !note.isEmpty {
                        detailBlock(title: "Verdict Note", value: note)
                    }
                    if let evidence = reviewer.evidence, !evidence.isEmpty {
                        detailBlock(title: "Surface Evidence", value: evidence)
                    }
                    if let items = reviewer.checkedItems, !items.isEmpty {
                        VStack(alignment: .leading, spacing: LAASpace.s4) {
                            Text(verbatim: "Checked Items")
                                .laaTextStyle(.note).fontWeight(.medium)
                                .foregroundStyle(LAAColor.secondaryText)
                            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                                HStack(alignment: .firstTextBaseline, spacing: LAASpace.s4) {
                                    Text(verbatim: "·")
                                        .laaTextStyle(.note)
                                        .foregroundStyle(LAAColor.secondaryText)
                                    Text(verbatim: item)
                                        .laaTextStyle(.note)
                                        .foregroundStyle(LAAColor.text)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                    if let meta = metadataLine {
                        Text(verbatim: meta)
                            .laaTextStyle(.note).monospacedDigit()
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                }
                .padding(LAASpacing.x3)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("work.session.\(sessionID).reviewerCard")
    }

    @ViewBuilder
    private func surfaceTruthSection(_ surface: LAAWorkSession.ReviewerState.SurfaceTruth) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            HStack(spacing: LAASpace.s4) {
                Text(verbatim: "Surface-Truth")
                    .laaTextStyle(.note).fontWeight(.medium)
                    .foregroundStyle(LAAColor.secondaryText)
                if !surface.ok {
                    Text(LAAShape.attention)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.attention)
                }
                Text(verbatim: surface.ok ? "Passed" : "Rework Required")
                    .laaTextStyle(.note).fontWeight(.semibold)
                    .foregroundStyle(surface.ok ? LAAColor.link : LAAColor.attention)
            }
            if let required = surface.required, !required.isEmpty {
                Text(verbatim: "対象面: \(required.joined(separator: ", "))")
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.text)
            }
            if let failed = surface.failedCodes, !failed.isEmpty {
                Text(verbatim: "未達項目: \(failed.joined(separator: ", "))")
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.attention)
            }
        }
    }

    private func detailBlock(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            Text(verbatim: title)
                .laaTextStyle(.note).fontWeight(.medium)
                .foregroundStyle(LAAColor.secondaryText)
            Text(verbatim: value)
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.text)
                .textSelection(.enabled)
        }
    }

    private var metadataLine: String? {
        var parts: [String] = []
        if let verifier = reviewer.verifierDisplayName, !verifier.isEmpty {
            parts.append("Verifier: \(verifier)")
        }
        if let updated = LAAWorkFreshness.date(reviewer.updatedAt) {
            parts.append(LAADateText.string(updated, .monthDayTime))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
#endif
