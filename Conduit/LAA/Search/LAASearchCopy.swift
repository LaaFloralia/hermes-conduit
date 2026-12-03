#if LAA_BUILD
import Foundation

/// Unified-search copy. Views pass these strings through `Text(verbatim:)`, so
/// this file is the single place to revise the wording without touching the
/// string catalog before the parent wires localization.
enum LAASearchCopy {
    static let title = "検索"
    static let placeholder = "LAA全体を検索"
    static let all = "すべて"
    static let recents = "最近の検索"
    static let results = "結果"
    static let emptyLead = "社員、会話、作業、文書を横断して探せます。"
    static let emptyHint = "T12・S4 などの番号、名前、単語で検索"
    static let typing = "入力中…"
    static let noResults = "見つかりませんでした"
    static let noResultsHint = "ひらがな・カタカナや全角・半角の違いは吸収されます。別の言葉も試せます。"
    static let offline = "オフライン"
    static let offlineHint = "端末に残っている結果だけを表示しています。"
    static let errorTitle = "検索できませんでした"
    static let retry = "再試行"
    static let degraded = "一部の領域はまだ応答していません"
    static let open = "開く"
    static let cancel = "閉じる"
    static let quickUnfilled = "【記入】を探す"
    static let alstroemeriaTitle = "Alstroemeria で道具・スキルを探す"
    static let alstroemeriaSubtitle = "ツール・モデル・定期実行の横断検索"
    static let hqDocError = "文書を読み込めませんでした。"
    static let systemIndexing = "Spotlightに登録"
    static let systemIndexingFooter = "オフにすると登録済みの項目を削除します。ローカル専用ノートは本文を登録しません。"
    static let staff = "AI社員"
    static let chat = "チャット"
    static let session = "Session"
    static let decision = "判断"
    static let project = "案件"
    static let task = "タスク"
    static let doc = "Doc"
    static let driveWorkspace = "Workspace Drive"
    static let driveUltra = "Ultra Drive"
    static let calendar = "予定"
    static let studio = "Astrantia"
}
#endif
