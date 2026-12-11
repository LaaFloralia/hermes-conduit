#if LAA_BUILD
import LAAKit
import SwiftUI

/// Validated in-app Drive file target presented directly over a decision or finding
/// without dismissing voting context or switching tabs.
struct LAADecisionDrivePreviewTarget: Identifiable, Equatable {
    let id = UUID()
    let link: LAADriveDeepLink
    let url: URL
    let title: String?
}

/// Quiet ruled direct-video/file link rows shown directly beneath a decision summary
/// (`DESIGN.md` 罫線の行 + `LAAFileLink` tokens: 1px rules, subtle `wash` radius-4 backing,
/// monochrome Phosphor glyph 16pt iPhone / 14pt Mac, accent underlined Japanese label,
/// >= 44pt iPhone / >= 28pt Mac touch target, no second filled primary button or nested card).
struct LAADecisionDirectMediaRows: View {
    let matches: [LAADecisionDriveLinkMatch]
    let onSelect: (LAADecisionDriveLinkMatch) -> Void

    private var scale: CGFloat { LAAType.platformScale }
    private var iconSize: CGFloat {
        (LAAPlatform.current == .mac ? LAAComponentToken.FileLink.iconMac : LAAComponentToken.FileLink.iconIPhone) * scale
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(LAAColor.separator)
                .frame(height: LAAStroke.rule)
                .accessibilityHidden(true)

            ForEach(Array(matches.enumerated()), id: \.element.id) { index, match in
                if index > 0 {
                    Rectangle()
                        .fill(LAAColor.separator)
                        .frame(height: LAAStroke.rule)
                        .accessibilityHidden(true)
                }
                row(for: match, index: index)
            }

            Rectangle()
                .fill(LAAColor.separator)
                .frame(height: LAAStroke.rule)
                .accessibilityHidden(true)
        }
        .accessibilityIdentifier("work.decision.directMedia")
    }

    private func row(for match: LAADecisionDriveLinkMatch, index: Int) -> some View {
        let label = Self.rowLabel(for: match, index: index, total: matches.count)
        return Button { onSelect(match) } label: {
            HStack(alignment: .center, spacing: LAASpace.s8 * scale) {
                HStack(alignment: .center, spacing: LAASpace.s4 * scale) {
                    LAAIconImage(.video, size: iconSize)
                        .foregroundStyle(LAAColor.link)
                        .accessibilityHidden(true)
                    Text(verbatim: label)
                        .laaTextStyle(.body)
                        .fontWeight(.medium)
                        .underline(true, color: LAAColor.link)
                        .foregroundStyle(LAAColor.link)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, LAASpace.s8 * scale)
                .padding(.vertical, LAASpace.s4 * scale)
                .background(LAAColor.subtleSurface, in: RoundedRectangle(cornerRadius: LAARadius.small))

                Spacer(minLength: LAASpace.s8 * scale)

                LAAIconImage(.externalLink, size: iconSize)
                    .foregroundStyle(LAAColor.link)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, LAASpace.s8 * scale)
            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumTouchTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(LAADecisionPressStyle())
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityAddTraits(.isLink)
        .accessibilityIdentifier("work.decision.directMedia.\(index)")
    }

    static func rowLabel(for match: LAADecisionDriveLinkMatch, index: Int, total: Int) -> String {
        if let custom = match.label, !custom.isEmpty {
            return custom
        }
        return total == 1 ? "アプリ内で動画・ファイルを開く" : "アプリ内でファイルを開く（\(index + 1)）"
    }
}

/// In-place modal sheet presenting a validated Drive file (video auto-plays via
/// `LAADrivePreviewView`) directly over a decision or finding without dismissing it.
struct LAADecisionDrivePreviewSheet: View {
    private enum Copy {
        static let close = "閉じる"
        static let openLocation = "Driveで場所を開く"
        static let openInDrive = "Driveで開く"
        static let retry = "再試行"
        static let preparingVideo = "動画を準備しています…"
        static let preparingFile = "ファイルを準備しています…"
    }

    private typealias FailureKind = LAADecisionDrivePreviewFailure
    private typealias Phase = LAADecisionDrivePreviewPhase

    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.laaDesktop) private var laaDesktop

    let target: LAADecisionDrivePreviewTarget
    var onOpenInDrive: ((URL) -> Void)? = nil

    @State private var phase: Phase = .loading
    @State private var attempt = 0

    private var scale: CGFloat { LAAType.platformScale }
    private var iconSize: CGFloat {
        (LAAPlatform.current == .mac ? LAAComponentToken.FileLink.iconMac : LAAComponentToken.FileLink.iconIPhone) * scale
    }

    private var resolvedTitle: String {
        if case .playable(_, let listingItem) = phase, !listingItem.item.name.isEmpty {
            return listingItem.item.name
        }
        if let title = target.title, !title.isEmpty {
            return title
        }
        return "ファイル確認"
    }

    private var loadingCaption: String {
        let lower = (target.title ?? target.link.path ?? "").lowercased()
        let videoHints = ["動画", "映像", "ムービー", ".mp4", ".mov", ".m4v", ".webm"]
        return videoHints.contains(where: { lower.contains($0) }) ? Copy.preparingVideo : Copy.preparingFile
    }

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(LAAColor.background.ignoresSafeArea())
                .foregroundStyle(LAAColor.text)
                .tint(LAAColor.link)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    LAAChromeToolbarItem(placement: .cancellationAction) {
                        LAACloseButton(label: Copy.close) { dismiss() }
                            .accessibilityIdentifier("work.decision.drivePreview.close")
                            .keyboardShortcut(.cancelAction)
                    }
                    ToolbarItem(placement: .principal) {
                        Text(verbatim: resolvedTitle)
                            .laaTextStyle(.body)
                            .fontWeight(.semibold)
                            .foregroundStyle(LAAColor.text)
                            .lineLimit(1)
                            .accessibilityIdentifier("work.decision.drivePreview.title")
                    }
                    if onOpenInDrive != nil, case .playable = phase {
                        LAAChromeToolbarItem(placement: .topBarTrailing) {
                            Button { openLocationInDrive() } label: {
                                HStack(spacing: LAASpace.s4 * scale) {
                                    LAAIconImage(.folder, size: iconSize)
                                        .accessibilityHidden(true)
                                    Text(verbatim: Copy.openLocation)
                                        .laaTextStyle(.secondary)
                                        .fontWeight(.medium)
                                        .lineLimit(1)
                                }
                                .foregroundStyle(LAAColor.link)
                                .frame(minHeight: LAASpacing.minimumTouchTarget)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(LAADecisionPressStyle())
                            .accessibilityIdentifier("work.decision.drivePreview.openLocation")
                        }
                    }
                }
        }
        .task(id: "\(target.id.uuidString)|\(attempt)|\(bridge.revision)") {
            await load()
        }
        .accessibilityIdentifier("work.decision.drivePreview")
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .loading:
            loadingView
        case .playable(let account, let listingItem):
            let previewImages = (listingItem.item.isMedia || listingItem.item.isImage) ? [listingItem.item] : []
            LAADrivePreviewView(item: listingItem.item, account: account, images: previewImages)
                .id("\(account.rawValue):\(listingItem.id)")
                .accessibilityIdentifier("work.decision.drivePreview.playable")
        case .failed(let failure):
            errorView(failure)
        }
    }

    private var loadingView: some View {
        VStack(spacing: LAASpacing.x3) {
            ProgressView()
                .tint(LAAColor.link)
            Text(verbatim: loadingCaption)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
                .multilineTextAlignment(.center)
        }
        .padding(LAASpacing.x6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("work.decision.drivePreview.loading")
    }

    private func errorView(_ failure: FailureKind) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x4) {
            HStack(alignment: .center, spacing: LAASpacing.x2) {
                LAAIconImage(failure.icon, size: LAAIconSize.default * scale)
                    .foregroundStyle(failure.iconColor)
                    .accessibilityHidden(true)
                Text(verbatim: failure.heading)
                    .laaTextStyle(.heading)
                    .foregroundStyle(LAAColor.text)
            }
            Text(verbatim: failure.detail)
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.secondaryText)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: LAASpacing.x3) {
                Button { attempt &+= 1 } label: {
                    Text(verbatim: Copy.retry)
                }
                .laaButton(.secondary)
                .accessibilityIdentifier("work.decision.drivePreview.retry")

                if onOpenInDrive != nil {
                    Button { openLocationInDrive() } label: {
                        HStack(spacing: LAASpace.s4 * scale) {
                            Text(verbatim: Copy.openInDrive)
                                .underline(true, color: LAAColor.link)
                            LAAIconImage(.externalLink, size: iconSize)
                                .accessibilityHidden(true)
                        }
                    }
                    .laaButton(.text)
                    .accessibilityIdentifier("work.decision.drivePreview.openInDrive")
                }
            }
        }
        .padding(LAASpacing.horizontal)
        .frame(maxWidth: laaDesktop ? LAADesktopMetrics.documentWidth : .infinity, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        .accessibilityIdentifier("work.decision.drivePreview.error")
    }

    private func openLocationInDrive() {
        let url = target.url
        dismiss()
        guard let onOpenInDrive else { return }
        Task { @MainActor in
            onOpenInDrive(url)
        }
    }

    @MainActor
    private func load() async {
        phase = .loading
        if target.link.kind != .folder, let fileID = target.link.itemID {
            LAADriveStreamGrantCache.shared.prefetch(id: fileID, account: target.link.account ?? .workspace, bridge: bridge)
        }
        let next = await LAADecisionDrivePreviewLoader.phase(
            for: target.link,
            bridgeAvailable: LAADriveData.available(bridge),
            fetchMetadata: { id, account in
                try await LAADriveData.listingMetadata(id, account: account, bridge: bridge)
            },
            fetchListing: { query in
                try await LAADriveData.listingPage(query, bridge: bridge)
            }
        )
        guard let next, !Task.isCancelled else { return }
        phase = next
    }
}

/// Failure shown by `LAADecisionDrivePreviewSheet`: access/missing (403/404,
/// Drive access codes, folder links) versus network, Bridge-offline or other errors.
enum LAADecisionDrivePreviewFailure: Equatable {
    case accessOrMissing(String)
    case networkOrOther(String)

    var icon: LAAIcon {
        switch self {
        case .accessOrMissing: .caution
        case .networkOrOther: .critical
        }
    }

    var iconColor: Color {
        switch self {
        case .accessOrMissing: LAAColor.attention
        case .networkOrOther: LAAColor.critical
        }
    }

    var heading: String {
        switch self {
        case .accessOrMissing: LAADecisionDrivePreviewLoader.Copy.accessErrorHeading
        case .networkOrOther: LAADecisionDrivePreviewLoader.Copy.networkErrorHeading
        }
    }

    var detail: String {
        switch self {
        case .accessOrMissing(let message), .networkOrOther(let message): message
        }
    }
}

enum LAADecisionDrivePreviewPhase: Equatable {
    case loading
    case playable(account: LAADriveAccountID, item: LAADriveListingItem)
    case failed(LAADecisionDrivePreviewFailure)
}

/// The decision Drive preview's state mapping, kept out of the view so the
/// error paths are unit-tested offline (ConduitTests/LAADecisionDrivePreviewLoaderTests).
enum LAADecisionDrivePreviewLoader {
    enum Copy {
        static let accessErrorHeading = "ファイルを開けません"
        static let accessErrorDetail = "ファイルが見つからないか、このアカウントでの閲覧権限がありません。"
        static let folderErrorDetail = "このリンクはフォルダを指しています。Driveで開いて中身を確認してください。"
        static let networkErrorHeading = "通信エラー"
        static let bridgeOfflineDetail = "Mac miniのBridgeに未接続のためファイルを開けません。接続を確認して再試行してください。"
    }

    static let accessCodes: Set<String> = [
        "drive_not_found",
        "drive_access_denied",
        "drive_account_mismatch",
        "insufficient_scope",
        "not_found",
        "forbidden",
    ]

    /// Resolves `link` into the sheet's next phase. Returns `nil` when the load
    /// was cancelled (the sheet keeps its current phase).
    @MainActor
    static func phase(
        for link: LAADriveDeepLink,
        bridgeAvailable: Bool,
        fetchMetadata: (String, LAADriveAccountID) async throws -> LAADriveListingItem,
        fetchListing: (LAADriveBrowseQuery) async throws -> LAADriveListingPage
    ) async -> LAADecisionDrivePreviewPhase? {
        guard bridgeAvailable else {
            return .failed(.networkOrOther(Copy.bridgeOfflineDetail))
        }
        do {
            let resolution = try await LAADriveDeepLinkResolver.resolve(
                link,
                includeFileAncestors: false,
                fetchMetadata: fetchMetadata,
                fetchListing: fetchListing
            )
            try Task.checkCancellation()
            return phase(for: resolution)
        } catch is CancellationError {
            return nil
        } catch {
            return .failed(classifyError(error))
        }
    }

    @MainActor
    static func phase(for resolution: LAADriveDeepLinkResolver.Resolution) -> LAADecisionDrivePreviewPhase {
        switch resolution {
        case .file(let account, _, let listingItem):
            .playable(account: account, item: listingItem)
        case .folder, .root:
            .failed(.accessOrMissing(Copy.folderErrorDetail))
        }
    }

    @MainActor
    static func classifyError(_ error: Error) -> LAADecisionDrivePreviewFailure {
        if let http = error as? LAABridgeHTTPError,
           http.status == 403 || http.status == 404 || http.code.map(accessCodes.contains) == true {
            return .accessOrMissing(Copy.accessErrorDetail)
        }
        return .networkOrOther(LAADrivePresentation.message(error))
    }
}
#endif
