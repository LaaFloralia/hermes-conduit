#if LAA_BUILD
extension LAACopy {
    static let chatsTitle = "Chat"
    static let chatsSearch = "Search"
    static let chatsNew = "New Group"
    static let chatsMonet = "Monet"
    static let chatsEmployees = "Employees"
    static let chatsGroups = "Groups"
    static let chatsNewGroup = "New Group"
    static let groupDone = "Done"
    static let groupName = "Group Name"
    static let groupNameField = "Name"
    static let groupSelectEmployees = "参加者を2〜7名選ぶ"
    static let groupCreate = "作成"
    static let groupConfidential = "非公開"
    static let groupMonetChair = "Monetが議長を務めます。"
    static let groupAllHandsUnavailable = "この接続先は全員参加の会議に対応していません。"
    static let groupAgendaDraft = "議題を入力"
    static let groupAgenda = "議題"
    static let groupConclusion = "結論"

    /// Chat groups (owner, 2026-11-29): All Staff, 定期実行 and the owner's own.
    enum Groups {
        static let allStaff = "All Staff"
        static let routines = "定期実行"
        static let previous = "以前のグループ"
        static let addressee = "宛先"
        static func addresseeLabel(_ name: String) -> String { "宛先：\(name)" }
        static let members = "Members"
        static let main = "メイン"
        static let mainNote = "メインの社員が既定の宛先になり、グループの3Dに表示されます。"
        static let context = "Context"
        static let contextNote = "このグループで社員が前提にする内容です。"
        static let name = "Group Name"
        static let save = "Save"
        static let create = "作成"
        static let delete = "Delete Group"
        static let deleteTitle = "グループを削除しますか？"
        static let deleteNote = "一覧から外れます。会話はアーカイブに残ります。"
        static let call = "電話する相手"
        static let fixed = "All Staffと定期実行は削除できません。"
        static let invalid = "入力内容を確認してください。"
        static let unavailable = "グループを読み込めません。"
        static let saveFailed = "保存できませんでした。接続を確認して再試行してください。"
    }

    static let groupStaffTurns = "社員の発言"
    static let groupStaffExpanded = "Expanded"
    static let groupStaffCollapsed = "Collapsed"
    static let groupRename = "Rename"
    static let groupRemove = "Delete"
    static let groupAddEmployee = "Add Staff"
    static let groupMembers = "Members"
    static let groupSettings = "Group Settings"
    static let chatsRetry = "Retry"
    static let chatsCancel = "キャンセル"
    static let chatsNoResults = "一致する項目がありません。"
    static let chatsLoading = "Loading"
    static let chatsOpening = "チャットを開いています…"
    static let chatsOffline = "Macに接続できません。"
    static let chatsIncomplete = "一部を検索できませんでした。"
    static let chatsNoGroups = "グループはまだありません。"
    static let chatsNoEmployees = "社員を読み込めません。"
    static let chatsGroupUnsupported = "この接続先はグループに対応していません。"
    static let chatsUnavailable = "Macに接続すると社員が表示されます。"
    static let chatsNewUnavailable = "今は会話を作れません。Macとの接続を確認してください。"
    static let chatsCron = "Routines"
    static let chatsCronNone = "定期実行はありません。"
    static let chatsCronUnavailable = "定期実行を読み込めません。"
    static let chatsCronStale = "前回の内容を表示しています。"
    static let chatsCronRetry = "Reload"
    static let chatsCronPending = "定期実行を読み込み中…"
    static func chatsCronPartial(_ count: Int) -> String { "一部（\(count)件）を読み込めませんでした。" }
    static let chatsCronToChat = "このチャットに届く"
    static let chatsCronRecordOnly = "実行記録のみ（会話に残る）"
    static let chatsCronRuns = "Recent Runs"
    static func chatsUnread(_ count: Int) -> String { "未読\(count)件" }

    enum ChatProjects {
        static let title = "Projects"
        static let new = "New"
        static let edit = "Edit"
        static let save = "Save"
        static let done = "Done"
        static let running = "Running"
        static let delete = "Delete"
        static let deleteTitle = "Delete Project?"
        static let deleteHistory = "この端末の会話履歴と前提知識も削除します。"
        static let name = "Name"
        static let context = "Context"
        static let question = "Enter Question"
        static let everyday = "Instant"
        static let pokemon = "Pokémon Size Marks"
        static let empty = "No Projects"
        static let storageError = "プロジェクトを保存できません。端末の空き容量を確認してください。"
        static let storageReadError = "プロジェクトの保存内容を読み取れません。元のデータは変更していません。"
        static let check = "Check Status"
        static let keepDraft = "Restore Draft"
        static let unknownDelivery = "送信結果は未確認です。自動では再送しません。"
        static let longInput = "質問と前提知識を短くしてから送信してください。"
        static func unavailable(_ model: String) -> String { "\(model) は現在利用できません。別のモデルには切り替えません。" }
        static func quota(_ model: String, at: String) -> String { "\(model) の利用枠を使い切りました。再開予定：\(at)" }
        static let pokemonContext = """
        route: go-home-sv

        GOからHOMEを経由し、SVのサイズ鑑定を前提にする。メートル表示だけでは証を保証しない。
        SVでの判定だけに切り替えるには、先頭行を `route: sv-native` に変更。
        """
        static let pokemonCaveat = "メートル表示だけでは証を保証しません。確定はSVのサイズ鑑定です。希少個体を境界値の確認だけのために送らないでください。"
        static let pokemonAudited = "照合済み（GO設定と一致）"
        static let pokemonInferred = "図鑑の高さから計算（GOの基準身長が図鑑と同じ前提・未照合）"
        static let pokemonUnknown = "どのポケモンですか？名前をもう一度入力してください。\n\n\(pokemonCaveat)"
        static let pokemonDataUnavailable = "サイズ表を読み取れません。証の判定は保留します。\n\n\(pokemonCaveat)"
        static func pokemonAmbiguous(_ forms: String) -> String { "どの姿ですか？　\(forms)\n\n\(pokemonCaveat)" }
        static func pokemonUnsupported(_ name: String, tags: LAAChatPokemon.Estimate.TagRanges?) -> String {
            var text = "\(name)はこの姿のままSVの証の判定対象になりません。"
            if let tags { text += "\n\n\(pokemonAudited)\n\n\(pokemonTagRanges(tags))" }
            return text + "\n\n" + pokemonCaveat
        }
        static func pokemonSpecialForm(_ name: String) -> String {
            "\(name)は特殊な姿のため通常の換算は使えません。別の姿の数値では判定しません。\n\n\(pokemonCaveat)"
        }
        static func pokemonSpecialSize(_ name: String) -> String {
            "\(name)はGOで高さの決まりが異なるため、通常の換算は使えません。\n\n\(pokemonCaveat)"
        }
        static func pokemonNoBase(_ name: String) -> String {
            "\(name)の基準身長は未確認のため、数値の目安は出しません。\n\n\(pokemonCaveat)"
        }
        static func pokemonNative(_ name: String) -> String {
            "\(name)：SVで鑑定できる個体なら、Scale 0は「ちっちゃいあかし」、255は「でっかいあかし」です。\n\n\(pokemonCaveat)"
        }
        static func pokemonEstimate(_ name: String, estimate: LAAChatPokemon.Estimate) -> String {
            typealias E = LAAChatPokemon.Estimate
            let source = estimate.tags == nil ? pokemonInferred : pokemonAudited
            var text = """
            \(name)（GO → HOME → SV）

            直接移せる通常個体では、実際のGOの**高さタグ**が **XXS** → ちっちゃいあかし（Scale 0）、**XXL** → でっかいあかし（Scale 255）。複数の実例が一致しています。一部のXS・XLも対象で、重さのタグは別です。

            **表示身長の推定**（基準 \(E.metres(cm: estimate.baseCentimetres)) m）

            \(source)

            - ちっちゃい：\(E.metres(cm: estimate.miniAll)) m以下は丸め幅全体、\(E.metres(cm: estimate.miniPossible)) m は一部のみ該当。
            - でっかい：\(E.metres(cm: estimate.jumboAll)) m以上は丸め幅全体、\(E.metres(cm: estimate.jumboPossible)) m は一部のみ該当。
            """
            if let tags = estimate.tags { text += "\n\n" + pokemonTagRanges(tags) }
            return text + "\n\n" + pokemonCaveat
        }
        private static func pokemonTagRanges(_ tags: LAAChatPokemon.Estimate.TagRanges) -> String {
            typealias E = LAAChatPokemon.Estimate
            return "GOの高さタグの実値範囲：XXS \(E.metres(mm: tags.xxsLow))–\(E.metres(mm: tags.xxsHigh)) m（上端を除く）、XXL \(E.metres(mm: tags.xxlLow))–\(E.metres(mm: tags.xxlHigh)) m。"
        }
        static func pokemonRender(_ answer: String) -> String { "この判定資料だけを改変せず返してください。数値・条件・注意書きは変更しないでください。\n\n\(answer)" }
    }
}
#endif
