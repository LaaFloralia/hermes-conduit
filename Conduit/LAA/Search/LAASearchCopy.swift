#if LAA_BUILD
import Foundation

/// Unified-search copy. Views pass these strings through `Text(verbatim:)`, so
/// this file is the single place to revise the wording without touching the
/// string catalog before the parent wires localization.
enum LAASearchCopy {
    static let title = "Search"
    static let placeholder = "LAA全体を検索"
    static let all = "All"
    static let recents = "Recent"
    static let results = "Results"
    static let emptyLead = "社員、会話、作業、文書を横断して探せます。"
    static let emptyHint = "T12・S4 などの番号、名前、単語で検索"
    static let typing = "入力中…"
    static let noResults = "見つかりませんでした"
    static let noResultsHint = "ひらがな・カタカナや全角・半角の違いは吸収されます。別の言葉も試せます。"
    static let offline = "Offline"
    static let offlineHint = "端末に残っている結果だけを表示しています。"
    static let errorTitle = "検索できませんでした"
    static let retry = "Retry"
    static let degraded = "一部の領域はまだ応答していません"
    static let open = "Open"
    static let cancel = "Close"
    static let quickUnfilled = "【記入】を探す"
    static let alstroemeriaTitle = "Alstroemeria で道具・スキルを探す"
    static let alstroemeriaSubtitle = "ツール・モデル・定期実行の横断検索"
    static let hqDocError = "文書を読み込めませんでした。"
    static let systemIndexing = "Spotlight Indexing"
    static let systemIndexingFooter = "オフにすると登録済みの項目を削除します。ローカル専用ノートは本文を登録しません。"
    static let staff = "Staff"
    static let chat = "Chat"
    static let session = "Session"
    static let decision = "Decisions"
    static let project = "Projects"
    static let task = "Tasks"
    static let doc = "Doc"
    static let driveWorkspace = "Workspace Drive"
    static let driveUltra = "Ultra Drive"
    static let calendar = "Schedule"
    static let studio = "Astrantia"
}
#endif
