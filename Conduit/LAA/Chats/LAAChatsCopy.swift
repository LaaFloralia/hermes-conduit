#if LAA_BUILD
extension LAACopy {
    static let chatsTitle = "Chat"
    static let chatsSearch = "Search"
    static let chatsNew = "New Group"
    static let chatsMonet = "Monet"
    static let chatsEmployees = "Employees"
    static let staffModels = "Staff Models"
    static let chatsGroups = "Groups"
    static let chatsNewGroup = "New Group"
    static let groupDone = "Done"
    static let groupName = "Group Name"
    static let groupNameField = "Name"
    static let groupSelectEmployees = "参加者を2〜7名選ぶ"
    static let groupCreate = "Create"
    static let groupConfidential = "Private"
    static let groupMonetChair = "Monetが議長を務めます。"
    static let groupAllHandsUnavailable = "この接続先は全員参加の会議に対応していません。"
    static let groupAgendaDraft = "議題を入力"
    static let groupAgenda = "議題"
    static let groupConclusion = "結論"

    /// Chat groups (owner, 2026-11-29): All Staff, Routines and the owner's own.
    /// The protocol group ID stays `"routines"` and legacy stored/server titles (`定期実行`)
    /// remain matched via `isRoutinesTitle(_:)`.
    enum Groups {
        static let allStaff = "All Staff"
        static let routines = "Routines"
        static let legacyRoutinesTitle = "定期実行"

        static func isRoutinesTitle(_ title: String) -> Bool {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed == legacyRoutinesTitle || trimmed.caseInsensitiveCompare(routines) == .orderedSame
        }

        static let previous = "Previous Groups"
        static let addressee = "To"
        static func addresseeLabel(_ name: String) -> String { "宛先：\(name)" }
        static let members = "Members"
        static let main = "Main"
        static let mainNote = "メインの社員が既定の宛先になり、グループの3Dに表示されます。"
        static let context = "Context"
        static let contextNote = "このグループで社員が前提にする内容です。"
        static let name = "Group Name"
        static let save = "Save"
        static let create = "Create"
        static let delete = "Delete Group"
        static let deleteTitle = "グループを削除しますか？"
        static let deleteNote = "一覧から外れます。会話はアーカイブに残ります。"
        static let call = "Call"
        static let fixed = "All StaffとRoutinesは削除できません。"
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
    static let chatsCancel = "Cancel"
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
    static func chatsCronPartial(_ count: Int) -> String { "一部（\(count)件）を読み込めませんでした。" }
    static let chatsCronToChat = "このチャットに届く"
    static let chatsCronRecordOnly = "実行記録のみ（会話に残る）"
    static let chatsCronRuns = "Recent Runs"
    static func chatsUnread(_ count: Int) -> String { "未読\(count)件" }
}
#endif
