#if LAA_BUILD
import LAAKit
import SwiftUI

/// Copy constants for the All Staff Owner Confirmation (`社長確認`) surface.
extension LAACopy {
    enum OwnerConfirmation {
        static let title = "社長確認"
        static let buttonLabel = "社長確認"
        static let buttonHint = "社長の判断・承認待ちで止まっている依頼を確認します"
        static let emptyTitle = "社長確認待ちはありません"
        static let emptyNote = "社長の判断待ちで止まっている依頼はありません。完了の確認は依頼一覧で行います。"
        static let sourceDecision = "判断確認"
        static let sourceApprovalLock = "着手承認"
        static let recommendedLabel = "推奨案・要点"
        static let relatedFollowupsLabel = "止まっている依頼"
        static let resultSummaryLabel = "成果の要点"
        static let detailsDisclosure = "詳細・経緯"
        static let approveNext = "承認して次へ"
        static let approveFinish = "承認して完了"
        static let sendBack = "差し戻す"
        static let submitSendBack = "差し戻しを送信"
        static let cancelSendBack = "キャンセル"
        static let sendBackPlaceholder = "修正点や別の指示を入力（1行で可）"
        static let working = "反映中…"
        static let unpairedNotice = "MacのBridgeと接続すると社長確認を読み込めます。"
        static let previousItem = "前へ"
        static let nextItem = "次へ"
        static let close = "閉じる"
        static let refresh = "更新"
        static func badgeValue(_ count: Int) -> String {
            count > 0 ? "社長確認待ち\(count)件" : "確認待ちなし"
        }
        static func progress(current: Int, total: Int) -> String {
            "\(current) / \(total) 件"
        }
    }
}

/// One unified owner-confirmation item aggregated from the two existing sources
/// (Decision Board items the owner has not answered + approval-locked active
/// Followups). Completion confirmation lives in the Request List only.
/// Never introduces a separate ledger: every action writes back idempotently to
/// the source record.
enum LAAOwnerConfirmationItem: Identifiable, Equatable {
    case decision(LAADecision)
    case followup(LAAAllStaffFollowup)

    var id: String {
        switch self {
        case .decision(let item): return "decision:\(item.id)"
        case .followup(let item): return "followup:\(item.id)"
        }
    }

    var sourceBadge: String {
        switch self {
        case .decision: return LAACopy.OwnerConfirmation.sourceDecision
        case .followup:
            return LAACopy.OwnerConfirmation.sourceApprovalLock
        }
    }

    var displayTitle: String {
        switch self {
        case .decision(let item):
            return item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        case .followup(let item):
            return LAAAllStaffFollowupPresentation.cleanTitle(item.title)
        }
    }

    var sortTimestamp: String {
        switch self {
        case .decision(let item):
            return item.createdAt ?? ""
        case .followup(let item):
            return item.updatedAt
        }
    }
}

/// Deterministic, side-effect-free queue builder over the existing two stores.
enum LAAOwnerConfirmationQueue {
    /// Followups stopped until the owner approves the start: active and
    /// approval-locked, newest update first. A completion report awaiting the
    /// owner's confirmation never enters, whatever its quiet or attention state;
    /// it is confirmed in the Request List (owner, 2026-12-06).
    static func pendingFollowups(in items: [LAAAllStaffFollowup]) -> [LAAAllStaffFollowup] {
        items
            .filter { $0.status.isOpenWork && $0.isApprovalLocked }
            .sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                return lhs.id < rhs.id
            }
    }

    /// Unified queue: Decision Board items requiring the owner first (excluding
    /// read-only `.session` entries that cannot be answered via `/v1/decisions/:id/answer`),
    /// followed by approval-locked open Followups.
    static func items(decisions: [LAADecision], followups: [LAAAllStaffFollowup]) -> [LAAOwnerConfirmationItem] {
        let pendingDecisions = decisions
            .filter { $0.needsOwner && $0.kind != .session }
            .map(LAAOwnerConfirmationItem.decision)
        let pendingFups = pendingFollowups(in: followups)
            .map(LAAOwnerConfirmationItem.followup)
        return pendingDecisions + pendingFups
    }

    /// Cleaned titles of the requests stopped on a decision, at most `limit`.
    static func relatedTitles(for decision: LAADecision, limit: Int = 2) -> [String] {
        decision.relatedFollowups
            .map { LAAAllStaffFollowupPresentation.cleanTitle($0.title) }
            .filter { !$0.isEmpty }
            .prefix(limit)
            .map { $0 }
    }

    /// Computes the next item ID after an action resolves `resolvedID`,
    /// preserving queue position for smooth auto-advance.
    static func nextID(after resolvedID: String, in queue: [LAAOwnerConfirmationItem]) -> String? {
        guard let index = queue.firstIndex(where: { $0.id == resolvedID }) else {
            return queue.first?.id
        }
        if index + 1 < queue.count { return queue[index + 1].id }
        if index > 0 { return queue[index - 1].id }
        return nil
    }
}

/// Left-side bottom composer control placed next to `+` in All Staff.
/// The teal seal separates Owner Confirmation (`社長確認`) at a glance from
/// Followups (`依頼一覧`) on the right; both use the same right-top dot.
struct LAAOwnerConfirmationButton: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var bridge: LAABridgeSession
    @EnvironmentObject private var decisions: LAADecisionBoard
    @ObservedObject private var followups = LAAAllStaffFollowupsStore.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSheet = false

    private var pendingCount: Int {
        LAAOwnerConfirmationQueue.items(decisions: decisions.items, followups: followups.items).count
    }

    private var showsDot: Bool {
        LAAAllStaffComposerBadges.ownerConfirmDot(decisions: decisions.items, followups: followups.items)
    }

    var body: some View {
        Button {
            Haptics.selection()
            showSheet = true
        } label: {
            surface
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityLabel(Text(verbatim: LAACopy.OwnerConfirmation.buttonLabel))
        .accessibilityValue(Text(verbatim: LAACopy.OwnerConfirmation.badgeValue(pendingCount)))
        .accessibilityHint(Text(verbatim: LAACopy.OwnerConfirmation.buttonHint))
        .accessibilityIdentifier("laa.allStaff.ownerConfirm.button")
        .macTooltip(LAACopy.OwnerConfirmation.buttonLabel)
        .task(id: "\(bridge.status)|\(bridge.revision)|\(scenePhase == .active)") {
            guard bridge.status == .paired, scenePhase == .active else { return }
            while !Task.isCancelled {
                async let d: Void = decisions.refreshIfStale(bridge)
                async let f: Void = followups.refreshIfStale(bridge)
                _ = await (d, f)
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
        .sheet(isPresented: $showSheet) {
            LAAOwnerConfirmationSheet(onClose: { showSheet = false })
                .environmentObject(appState)
                .environmentObject(bridge)
                .environmentObject(decisions)
                .laaSheetSize(.page)
        }
    }

    /// The shared chrome surface with the same presence dot as 依頼一覧 and 送信予約;
    /// the filled seal is the only other pending cue (no count, no tinted disc).
    private var surface: some View {
        LAAChromeIconSurface(systemName: showsDot ? "checkmark.seal.fill" : "checkmark.seal", tint: LAAColor.link,
                             badgeCount: showsDot ? 1 : 0,
                             badgeIdentifier: "laa.allStaff.ownerConfirm.badge", badgeDot: true,
                             probeIdentifier: "laa.allStaff.ownerConfirm.button")
    }
}

/// One-handed Owner Confirmation sheet:
/// - Aggregates unanswered owner decisions and approval-locked Followups (no new ledger).
/// - Surfaces only key comparison image/preview + concise recommendation rationale on the main card.
/// - Collapses technical details & full history behind a disclosure by default.
/// - Pins Approve and Send Back actions to the bottom thumb edge and auto-advances after each decision.
struct LAAOwnerConfirmationSheet: View {
    let onClose: () -> Void
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var bridge: LAABridgeSession
    @EnvironmentObject private var decisions: LAADecisionBoard
    @ObservedObject private var followups = LAAAllStaffFollowupsStore.shared

    @State private var currentID: String?
    @State private var selectedOptionIndex: Int?
    @State private var detailsExpanded = false
    @State private var showingSendBack = false
    @State private var sendBackNote = ""
    @State private var submitting = false
    @State private var errorMessage: String?
    @State private var viewerRequest: LAADecisionImageViewer.Request?
    @FocusState private var sendBackFocused: Bool

    private var queue: [LAAOwnerConfirmationItem] {
        LAAOwnerConfirmationQueue.items(decisions: decisions.items, followups: followups.items)
    }

    private var currentIndex: Int {
        guard !queue.isEmpty else { return 0 }
        if let currentID, let idx = queue.firstIndex(where: { $0.id == currentID }) {
            return idx
        }
        return 0
    }

    private var currentItem: LAAOwnerConfirmationItem? {
        guard !queue.isEmpty else { return nil }
        return queue[currentIndex]
    }

    var body: some View {
        NavigationStack {
            Group {
                if bridge.status != .paired && queue.isEmpty {
                    emptyCard(title: LAACopy.OwnerConfirmation.title,
                              note: LAACopy.OwnerConfirmation.unpairedNotice,
                              symbol: "wifi.slash")
                } else if let item = currentItem {
                    ScrollView {
                        VStack(alignment: .leading, spacing: LAASpacing.x4) {
                            progressStrip(for: item)
                            mainCard(for: item)
                            detailsDisclosure(for: item)
                            if let errorMessage, !errorMessage.isEmpty {
                                Text(verbatim: errorMessage)
                                    .laaTextStyle(.secondary)
                                    .foregroundStyle(LAAColor.attention)
                                    .padding(.horizontal, LAASpacing.x1)
                            }
                        }
                        .padding(.horizontal, LAASpacing.horizontal)
                        .padding(.top, LAASpacing.x3)
                        .padding(.bottom, LAASpacing.x6)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        thumbActionBar(for: item)
                    }
                } else {
                    emptyCard(title: LAACopy.OwnerConfirmation.emptyTitle,
                              note: LAACopy.OwnerConfirmation.emptyNote,
                              symbol: "checkmark.seal")
                }
            }
            .background(LAAColor.background)
            .navigationTitle(Text(verbatim: LAACopy.OwnerConfirmation.title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                LAAChromeToolbarItem(placement: .cancellationAction) {
                    LAACloseButton(action: onClose)
                        .accessibilityIdentifier("laa.ownerConfirm.close")
                }
                LAAChromeToolbarItem(placement: .primaryAction) {
                    LAAChromeIconButton(systemName: "arrow.clockwise", label: LAACopy.OwnerConfirmation.refresh,
                                        identifier: "laa.ownerConfirm.refresh") {
                        Task { await refreshAll() }
                    }
                    .disabled(submitting || bridge.status != .paired)
                }
            }
        }
        .task {
            syncSelectionForCurrentItem()
            await refreshAll()
        }
        .onChange(of: currentItem?.id) { _, _ in
            syncSelectionForCurrentItem()
        }
        .fullScreenCover(item: $viewerRequest) { request in
            LAADecisionImageViewer(request: request)
                .environmentObject(bridge)
        }
    }

    // MARK: - Header Progress

    private func progressStrip(for item: LAAOwnerConfirmationItem) -> some View {
        HStack(spacing: LAASpacing.x2) {
            HStack(spacing: 5) {
                Circle()
                    .fill(LAAColor.link)
                    .frame(width: 6, height: 6)
                Text(verbatim: item.sourceBadge)
                    .laaTextStyle(.note)
                    .fontWeight(.medium)
                    .foregroundStyle(LAAColor.link)
            }
            Text(verbatim: LAACopy.OwnerConfirmation.progress(current: currentIndex + 1, total: queue.count))
                .laaTextStyle(.note)
                .monospacedDigit()
                .foregroundStyle(LAAColor.secondaryText)
                .accessibilityIdentifier("laa.ownerConfirm.progress")
            Spacer(minLength: LAASpacing.x2)
            if queue.count > 1 {
                HStack(spacing: LAASpacing.x2) {
                    Button {
                        step(by: -1)
                    } label: {
                        Image(systemName: "arrow.left")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(currentIndex > 0 ? LAAColor.text : LAAColor.secondaryText.opacity(0.4))
                    .disabled(currentIndex <= 0 || submitting)
                    .accessibilityLabel(Text(verbatim: LAACopy.OwnerConfirmation.previousItem))

                    Button {
                        step(by: 1)
                    } label: {
                        Image(systemName: "arrow.right")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(currentIndex + 1 < queue.count ? LAAColor.text : LAAColor.secondaryText.opacity(0.4))
                    .disabled(currentIndex + 1 >= queue.count || submitting)
                    .accessibilityLabel(Text(verbatim: LAACopy.OwnerConfirmation.nextItem))
                }
            }
        }
    }

    // MARK: - Main Card (Preview + Recommendation Rationale)

    @ViewBuilder
    private func mainCard(for item: LAAOwnerConfirmationItem) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x3) {
            Text(verbatim: item.displayTitle)
                .font(LAAType.title(item.displayTitle, size: 22, relativeTo: .title2))
                .foregroundStyle(LAAColor.text)
                .fixedSize(horizontal: false, vertical: true)

            switch item {
            case .decision(let decision):
                decisionMainContent(decision)
            case .followup(let followup):
                followupMainContent(followup)
            }
        }
        .padding(LAASpacing.x4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                .strokeBorder(LAAColor.separator.opacity(0.7), lineWidth: 0.5)
        )
    }

    @ViewBuilder
    private func decisionMainContent(_ decision: LAADecision) -> some View {
        if !decision.generalImages.isEmpty {
            LAADecisionImageStrip(item: decision) { image in
                viewerRequest = .init(item: decision, start: image)
            }
        } else if !decision.viewerImages.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: LAASpacing.x2) {
                    ForEach(decision.viewerImages, id: \.id) { image in
                        LAADecisionImageView(decisionID: decision.id, image: image, size: .thumb)
                            .frame(width: 160 * min(max(image.aspect, 0.6), 2.0), height: 160)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: LAARadius.photo, style: .continuous))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                viewerRequest = .init(item: decision, start: image)
                            }
                            .accessibilityAddTraits(.isImage)
                    }
                }
            }
        }

        relatedFollowupsRow(decision)

        if let rec = decision.recommended ?? decision.options.first {
            VStack(alignment: .leading, spacing: LAASpacing.x1) {
                Text(verbatim: LAACopy.OwnerConfirmation.recommendedLabel)
                    .laaTextStyle(.note)
                    .fontWeight(.medium)
                    .foregroundStyle(LAAColor.link)
                Text(verbatim: rec.label)
                    .laaTextStyle(.rowTitle)
                    .foregroundStyle(LAAColor.text)
                if let detail = rec.detail, !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(verbatim: detail)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(LAASpacing.x3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LAAColor.subtleSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }

        let cleanSummary = decision.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanSummary.isEmpty {
            Text(verbatim: cleanSummary)
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.text)
                .lineLimit(5)
                .fixedSize(horizontal: false, vertical: true)
        }

        if decision.options.count > 1 {
            VStack(alignment: .leading, spacing: LAASpacing.x2) {
                ForEach(Array(decision.options.enumerated()), id: \.offset) { idx, option in
                    let isSelected = (selectedOptionIndex ?? defaultOptionIndex(for: decision)) == idx
                    Button {
                        Haptics.selection()
                        selectedOptionIndex = idx
                    } label: {
                        HStack(alignment: .top, spacing: LAASpacing.x2) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(isSelected ? LAAColor.link : LAAColor.secondaryText)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: LAASpacing.x1) {
                                    Text(verbatim: option.label)
                                        .laaTextStyle(.secondary)
                                        .fontWeight(isSelected ? .semibold : .regular)
                                        .foregroundStyle(LAAColor.text)
                                    if option.recommended {
                                        Text(verbatim: "推奨")
                                            .laaTextStyle(.note)
                                            .foregroundStyle(LAAColor.link)
                                    }
                                }
                                if let detail = option.detail, !detail.isEmpty {
                                    Text(verbatim: detail)
                                        .laaTextStyle(.note)
                                        .foregroundStyle(LAAColor.secondaryText)
                                        .lineLimit(2)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, LAASpacing.x3)
                        .padding(.vertical, LAASpacing.x2)
                        .background(
                            isSelected ? LAAColor.link.opacity(0.08) : LAAColor.background,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(isSelected ? LAAColor.link.opacity(0.55) : LAAColor.separator, lineWidth: isSelected ? 1 : 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(submitting)
                }
            }
        }
    }

    /// Up to two requests stopped on this decision, so a buried request is seen
    /// where the owner answers. Nothing when the Bridge sends none.
    @ViewBuilder
    private func relatedFollowupsRow(_ decision: LAADecision) -> some View {
        let titles = LAAOwnerConfirmationQueue.relatedTitles(for: decision)
        if !titles.isEmpty {
            VStack(alignment: .leading, spacing: LAASpacing.x1) {
                Text(verbatim: LAACopy.OwnerConfirmation.relatedFollowupsLabel)
                    .laaTextStyle(.note)
                    .fontWeight(.medium)
                    .foregroundStyle(LAAColor.secondaryText)
                ForEach(titles, id: \.self) { title in
                    Text(verbatim: title)
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.text)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("laa.ownerConfirm.relatedFollowups")
        }
    }

    @ViewBuilder
    private func followupMainContent(_ followup: LAAAllStaffFollowup) -> some View {
        let summary = LAAAllStaffFollowupPresentation.detailSummary(for: followup)
        VStack(alignment: .leading, spacing: LAASpacing.x1) {
            Text(verbatim: LAACopy.OwnerConfirmation.resultSummaryLabel)
                .laaTextStyle(.note)
                .fontWeight(.medium)
                .foregroundStyle(LAAColor.link)
            Text(verbatim: summary.isEmpty ? followup.concisePreview : summary)
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(LAASpacing.x3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LAAColor.subtleSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

        let deliverables = LAAAllStaffFollowupPresentation.deliverables(for: followup)
        if !deliverables.isEmpty {
            VStack(alignment: .leading, spacing: LAASpacing.x1) {
                ForEach(deliverables.prefix(3)) { deliverable in
                    HStack(alignment: .firstTextBaseline, spacing: LAASpacing.x2) {
                        Circle()
                            .fill(LAAColor.link)
                            .frame(width: 5, height: 5)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: deliverable.title)
                                .laaTextStyle(.secondary)
                                .foregroundStyle(LAAColor.text)
                                .lineLimit(2)
                            if let detail = deliverable.detail, !detail.isEmpty {
                                Text(verbatim: detail)
                                    .laaTextStyle(.note)
                                    .foregroundStyle(LAAColor.secondaryText)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Collapsed Details Disclosure

    private func detailsDisclosure(for item: LAAOwnerConfirmationItem) -> some View {
        DisclosureGroup(isExpanded: $detailsExpanded) {
            VStack(alignment: .leading, spacing: LAASpacing.x2) {
                switch item {
                case .decision(let decision):
                    if let source = decision.sourceLine, !source.isEmpty {
                        detailRow(label: "依頼元", value: source)
                    }
                    if let impact = decision.impact, !impact.isEmpty {
                        detailRow(label: "影響・区分", value: impact)
                    }
                    if !decision.summary.isEmpty {
                        detailRow(label: "全文", value: decision.summary)
                    }
                    if let created = decision.createdAt, let formatted = LAAAllStaffFollowupAPI.formattedTimestamp(created) {
                        detailRow(label: "起票日時", value: formatted)
                    }
                case .followup(let followup):
                    if !followup.instruction.isEmpty {
                        detailRow(label: "元の依頼", value: followup.instruction)
                    }
                    if let reason = followup.ownerApprovalReason, !reason.isEmpty {
                        detailRow(label: "承認ロック理由", value: reason)
                    }
                    if let project = followup.linkedProjectName, !project.isEmpty {
                        detailRow(label: "プロジェクト", value: project)
                    }
                    if let reported = LAAAllStaffFollowupAPI.formattedTimestamp(followup.updatedAt) {
                        detailRow(label: "更新日時", value: reported)
                    }
                }
            }
            .padding(.top, LAASpacing.x2)
        } label: {
            Text(verbatim: LAACopy.OwnerConfirmation.detailsDisclosure)
                .laaTextStyle(.secondary)
                .fontWeight(.medium)
                .foregroundStyle(LAAColor.secondaryText)
        }
        .tint(LAAColor.secondaryText)
        .padding(.horizontal, LAASpacing.x4)
        .padding(.vertical, LAASpacing.x3)
        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
        .accessibilityIdentifier("laa.ownerConfirm.details")
    }

    private func detailRow(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: label)
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
            Text(verbatim: value)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Pinned Bottom Thumb Action Bar

    private func thumbActionBar(for item: LAAOwnerConfirmationItem) -> some View {
        VStack(spacing: LAASpacing.x2) {
            Rectangle().fill(LAAColor.separator).frame(height: 0.5)

            if showingSendBack {
                VStack(spacing: LAASpacing.x2) {
                    TextField(
                        "",
                        text: $sendBackNote,
                        prompt: Text(verbatim: LAACopy.OwnerConfirmation.sendBackPlaceholder),
                        axis: .vertical
                    )
                    .lineLimit(1...3)
                    .laaTextStyle(.body)
                    .padding(.horizontal, LAASpacing.x3)
                    .padding(.vertical, LAASpacing.x2)
                    .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
                            .strokeBorder(LAAColor.separator, lineWidth: 0.5)
                    )
                    .focused($sendBackFocused)
                    .accessibilityIdentifier("laa.ownerConfirm.sendBack.input")

                    HStack(spacing: LAASpacing.x2) {
                        Button {
                            showingSendBack = false
                            sendBackNote = ""
                            sendBackFocused = false
                        } label: {
                            Text(verbatim: LAACopy.OwnerConfirmation.cancelSendBack)
                                .laaTextStyle(.secondary)
                                .fontWeight(.medium)
                                .foregroundStyle(LAAColor.secondaryText)
                                .padding(.vertical, LAASpacing.x3)
                                .frame(maxWidth: .infinity)
                                .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous)
                                        .strokeBorder(LAAColor.separator, lineWidth: 1)
                                )
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(submitting)

                        Button {
                            Task { await performSendBack(item) }
                        } label: {
                            Text(verbatim: submitting ? LAACopy.OwnerConfirmation.working : LAACopy.OwnerConfirmation.submitSendBack)
                                .laaTextStyle(.secondary)
                                .fontWeight(.semibold)
                                .foregroundStyle(LAAColor.filledButtonText)
                                .padding(.vertical, LAASpacing.x3)
                                .frame(maxWidth: .infinity)
                                .background(LAAColor.attention, in: RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous))
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(submitting || sendBackNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("laa.ownerConfirm.sendBack.submit")
                    }
                }
                .padding(.horizontal, LAASpacing.horizontal)
                .padding(.top, LAASpacing.x2)
                .padding(.bottom, LAASpacing.x3)
            } else {
                let canSendBack: Bool = {
                    switch item {
                    case .decision(let d): return d.allowOther && !(d.status == "answered" && d.delivery?.state == "failed")
                    case .followup: return true
                    }
                }()
                let isRetryDecision: Bool = {
                    if case .decision(let d) = item { return d.status == "answered" && d.delivery?.state == "failed" }
                    return false
                }()
                HStack(spacing: LAASpacing.x3) {
                    if canSendBack {
                        Button {
                            Haptics.selection()
                            showingSendBack = true
                            sendBackFocused = true
                        } label: {
                            Text(verbatim: LAACopy.OwnerConfirmation.sendBack)
                                .laaTextStyle(.body)
                                .fontWeight(.medium)
                                .foregroundStyle(LAAColor.text)
                                .padding(.vertical, LAASpacing.x3)
                                .frame(maxWidth: .infinity)
                                .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous)
                                        .strokeBorder(LAAColor.separator, lineWidth: 1)
                                )
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(submitting)
                        .accessibilityIdentifier("laa.ownerConfirm.sendBack")
                    }

                    Button {
                        Task { await performApprove(item) }
                    } label: {
                        HStack(spacing: LAASpacing.x2) {
                            if submitting {
                                ProgressView()
                                    .tint(LAAColor.filledButtonText)
                                    .controlSize(.small)
                            }
                            Text(verbatim: isRetryDecision ? "回答を再送" : approveLabel)
                                .laaTextStyle(.body)
                                .fontWeight(.semibold)
                                .foregroundStyle(LAAColor.filledButtonText)
                        }
                        .padding(.vertical, LAASpacing.x3)
                        .frame(maxWidth: .infinity)
                        .background(LAAColor.filledButton, in: RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous))
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(submitting)
                    .accessibilityIdentifier("laa.ownerConfirm.approve")
                }
                .padding(.horizontal, LAASpacing.horizontal)
                .padding(.top, LAASpacing.x2)
                .padding(.bottom, LAASpacing.x3)
            }
        }
        .background(LAAColor.background.opacity(0.96))
    }

    private var approveLabel: String {
        if submitting { return LAACopy.OwnerConfirmation.working }
        return queue.count > 1 ? LAACopy.OwnerConfirmation.approveNext : LAACopy.OwnerConfirmation.approveFinish
    }

    private func emptyCard(title: String, note: String, symbol: String) -> some View {
        VStack(spacing: LAASpacing.x3) {
            Image(systemName: symbol)
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(LAAColor.link)
            Text(verbatim: title)
                .laaTextStyle(.rowTitle)
                .foregroundStyle(LAAColor.text)
            Text(verbatim: note)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal, LAASpacing.x6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Actions & Auto-Advance

    private func defaultOptionIndex(for decision: LAADecision) -> Int? {
        if let rec = decision.recommended, let idx = decision.index(of: rec) {
            return idx
        }
        return decision.options.isEmpty ? nil : 0
    }

    private func syncSelectionForCurrentItem() {
        detailsExpanded = false
        showingSendBack = false
        sendBackNote = ""
        errorMessage = nil
        guard let item = currentItem else {
            selectedOptionIndex = nil
            return
        }
        if case .decision(let decision) = item {
            selectedOptionIndex = defaultOptionIndex(for: decision)
        } else {
            selectedOptionIndex = nil
        }
    }

    private func step(by delta: Int) {
        let next = currentIndex + delta
        guard queue.indices.contains(next) else { return }
        Haptics.selection()
        currentID = queue[next].id
    }

    private func refreshAll() async {
        guard bridge.status == .paired else { return }
        async let d: Void = decisions.load(bridge)
        async let f: Void = followups.refresh(bridge)
        _ = await (d, f)
    }

    private func performApprove(_ item: LAAOwnerConfirmationItem) async {
        guard !submitting else { return }
        let nextTargetID = LAAOwnerConfirmationQueue.nextID(after: item.id, in: queue)
        submitting = true
        errorMessage = nil
        defer { submitting = false }

        switch item {
        case .decision(let decision):
            let outcome: LAADecisionBoard.Outcome
            if decision.status == "answered" && decision.delivery?.state == "failed" {
                outcome = await decisions.retry(decision, bridge: bridge)
            } else {
                let optionIndex = selectedOptionIndex ?? defaultOptionIndex(for: decision)
                outcome = await decisions.answer(decision, optionIndex: optionIndex, note: nil, bridge: bridge)
            }
            switch outcome {
            case .done, .gone:
                decisions.noteClosed(decision.id)
                Haptics.light()
                currentID = nextTargetID
            case .notDelivered:
                Haptics.error()
                errorMessage = Self.answerDeliveryRetryCopy
            case .failed(let message):
                Haptics.error()
                errorMessage = message
            }

        case .followup(let followup):
            do {
                let result = try await followups.trigger(bridge, id: followup.id, ownerConfirmed: true)
                Haptics.light()
                currentID = nextTargetID
                let handoff = result.handoffMessage.isEmpty
                    ? LAAAllStaffFollowupAPI.fallbackHandoffMessage(for: followup)
                    : result.handoffMessage
                _ = await appState.sendMessage(handoff, queued: appState.isBusy)
                await followups.refresh(bridge)
            } catch {
                Haptics.error()
                errorMessage = LAAAllStaffFollowupAPI.errorMessage(error)
            }
        }
    }

    private func performSendBack(_ item: LAAOwnerConfirmationItem) async {
        let note = sendBackNote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !submitting, !note.isEmpty else { return }
        let nextTargetID = LAAOwnerConfirmationQueue.nextID(after: item.id, in: queue)
        submitting = true
        errorMessage = nil
        defer { submitting = false }

        switch item {
        case .decision(let decision):
            guard decision.allowOther else {
                Haptics.error()
                errorMessage = Self.sendBackUnsupportedCopy
                return
            }
            let outcome = await decisions.answer(decision, optionIndex: nil, note: note, bridge: bridge)
            switch outcome {
            case .done, .gone:
                decisions.noteClosed(decision.id)
                Haptics.light()
                showingSendBack = false
                sendBackNote = ""
                sendBackFocused = false
                currentID = nextTargetID
            case .notDelivered:
                Haptics.error()
                showingSendBack = false
                sendBackNote = ""
                sendBackFocused = false
                errorMessage = Self.sendBackDeliveryRetryCopy
            case .failed(let message):
                Haptics.error()
                errorMessage = message
            }

        case .followup(let followup):
            do {
                let result = try await followups.reopen(bridge, id: followup.id, note: note)
                Haptics.light()
                showingSendBack = false
                sendBackNote = ""
                sendBackFocused = false
                currentID = nextTargetID
                if !result.handoffMessage.isEmpty {
                    _ = await appState.sendMessage(result.handoffMessage, queued: appState.isBusy)
                }
                await followups.refresh(bridge)
            } catch {
                Haptics.error()
                errorMessage = LAAAllStaffFollowupAPI.errorMessage(error)
            }
        }
    }

    private static let answerDeliveryRetryCopy = "回答は保存されましたが、セッションへの送信に失敗しました。もう一度押して再送してください。"
    private static let sendBackUnsupportedCopy = "この判断は自由記述の差し戻しに対応していません。選択肢を選んで回答してください。"
    private static let sendBackDeliveryRetryCopy = "差し戻しは保存されましたが、セッションへの送信に失敗しました。もう一度押して再送してください。"
}
#endif
