#if LAA_BUILD
import Foundation

// Work-specific navigation and actions live here, alongside the shared copy.
extension LAACopy {
    enum WorkTab {
        static let title = "Work"
        static let subtitle = "Sessions, projects and tasks."
        static let segments = ["Sessions", "Projects", "Tasks"]
        static let sessions = "Sessions"
        static let projects = "Projects"
        static let tasks = "Tasks"
        static let decisions = "Decisions"
        static let skills = "Skills"
        static let project = "Project"
        static let task = "Task"
        static let newSession = "New Session"
        static let newProject = "New Project"
        static let editProject = "Edit Project"
        static let successor = "Follow-up Session"
        static let settings = "Settings"
        static let connect = "Connect to Mac"
        static let retry = "Retry"
        static let reconnect = "Reconnect"
        static let ownerFilter = "Assignee"
        static let statusFilter = "Status"
        static let all = "All"
        static let create = "Create"
        static let cancel = "Cancel"
        static let retryRequest = "Resend"
        static let textSize = "Text Size"
        static let fullEditor = "Expand Composer"
        static let send = "Send"
        static let checkSuccessor = "Check Follow-up"
        static let resolveSend = "Check Delivery"
        static let confirmSent = "Confirm Sent"
        static let restoreDraft = "Restore Draft"
        static let hold = "Hold"
        static let refreshStatus = "Refresh Status"
        static let dismissStopNotice = "Dismiss Notice"
        static let resume = "Resume"
        static let stop = "Stop"
        static let openSuccessor = "Open Follow-up"
        static let startSuccessor = "Start Follow-up"
        static let resumeNewConversation = "続きは別の会話で開始します。履歴は引き継がれません。"
        static let resumeRemoveImages = "続きの会話を始める前に添付画像を外してください。"
        static let openPendingDecision = "Review Decision"
        static let followUpDecisionDraft = "追加指示は下書きに残しました。判断後に送信できます。"
        // Follow-ups held on the Mac while the Work engine does not answer.
        // Buttons stay in the app's English title case; status lines are Japanese.
        static let followUpHeldEngineDown = "Workエンジンが応答していません。指示はMacに保持し、復旧後に自動で送ります。"
        static let engineDownDetail = "Workエンジンが応答していません。表示は最後に確認できた状態です。送った指示はMacに保持し、復旧後に自動で送ります。"
        static let engineDownList = "Workエンジンが応答していません。一覧は最後に確認できた状態です。"
        static let modelSwitchChecking = "モデルの引継ぎを確認中です。"
        static let heldEngineDown = "Workエンジンの復旧待ち。復旧後に自動で送ります。"
        static let heldQueued = "強制送信済み・反映確認中"
        static let heldFailed = "送信できませんでした"
        static let heldResend = "Resend"
        static let heldWithdraw = "Withdraw to Draft"
        static let heldWithdrawnCopy = "取り消した指示（下書きが空でないため、ここに残しています）"
        static let unknownFollowUp = "送信結果を確認できませんでした。同じIDで再送しても二重には届きません。"
        static let resendSameID = "Resend Same ID"
        static let log = "Activity Log"
        static let edit = "Edit"
        static let clearLegacy = "Remove Old Reference"
        static let undoClearLegacy = "Keep Reference"
        static let useCurrent = "Use Current"
        static let saveMine = "Save Changes"
        static let compare = "Compare Versions"
        static let save = "Save"
        static let openTask = "Open"
        static let projectName = "Project Name"

        // Keep Work list headings and actions consistent with its menus.
        static let searchSessions = "Search"
        static let newest = "Newest"
        static let byProject = "By Project"
        static let pinned = "Pinned"
        static let recent = "Recent"
        static let archived = "Archived"
        static let pin = "Pin"
        static let unpin = "Unpin"
        static let archive = "Archive"
        static let unarchive = "Restore"
        static let showArchive = "Archived"
        static let backToRecent = "Recent"
        static func archivedMenuLabel(_ count: Int?) -> String {
            guard let count, count > 0 else { return archived }
            return "\(archived) (\(count.formatted()))"
        }
        static func recentArchivedLimit(_ count: Int) -> String {
            "Latest \(count)"
        }
    }

    /// A project's detail: its requirements, Monet's note and its sessions.
    /// Status names are short English words; the requirements stay Japanese
    /// (DESIGN 「日本語と英語」, owner 2026-11-26).
    enum WorkProject {
        static let requirements = "Requirements"
        static let specification = "仕様"
        static let openSpecification = "Open"
        static let editSpecification = "Edit"
        static let copyMarkdown = "Copy"
        static let copiedMarkdown = "Copied"
        static let specificationEmpty = "伝達済みの仕様はまだありません。要件が登録されると自動で最新仕様に反映されます。"
        static let specificationSearchPrompt = "仕様を検索"
        static let specificationNoMatches = "一致する仕様はありません。"
        static let specificationFilterAll = "すべて"
        static let specificationFilterOpen = "未消化"
        static let specificationFilterImplemented = "反映済"
        static let specificationOverviewHeading = "概要"
        static let specificationBodyPrompt = "このプロジェクトの最新仕様の概要や方針をまとめられます。空にすると要件からの自動集計のみを表示します。"
        static let specificationEditTitle = "仕様概要を編集"
        static let specificationClear = "概要をクリア"
        static func specificationCounts(_ total: Int, open: Int, completed: Int) -> String {
            "全\(total)件 · 未消化 \(open) · 反映済 \(completed)"
        }
        static func specificationNewSinceBody(_ count: Int) -> String {
            "概要の更新後に追加・更新された仕様が \(count)件あります（下の一覧に反映済み）。"
        }
        static func specificationMore(_ remaining: Int) -> String {
            "ほか \(remaining)件の仕様を見る"
        }
        static let instructions = "Instructions"
        static let files = "Files"
        static let note = "Note"
        static let add = "Add"
        static let addRequirement = "Add Requirement"
        static let requirementTitle = "Requirement"
        static let requirementTitlePrompt = "社長の言葉のまま"
        static let requirementDetails = "Details (Optional)"
        static let addFooter = "社長の要件として登録します。題名は後から変えず、補足と状態で進みを表します。"
        static let changeStatus = "Change Status"
        static let withdraw = "Withdraw"
        static func withdrawTitle(_ title: String) -> String { "「\(title)」を取り下げますか？" }
        static let withdrawMessage = "一覧から外します。元の文はMacに残ります。"
        static let addedByAI = "AI-added"
        static let owner = "Owner"
        static let startSession = "New"
        static let startSessionHint = "Start Project Session"
        static let showArchived = "Archived"
        static let hideArchived = "Hide"
        /// Spoken names of the disclosure chevron: the control itself is an icon.
        static let expandHint = "Expand"
        static let collapseHint = "Collapse"
        static let expandedValue = "Expanded"
        static let collapsedValue = "Collapsed"
        static let noRequirements = "要件はまだありません。社長の依頼を、Monetがここへ項目に分けて登録します。"
        static let noRequirementsShort = "No Requirements"
        static let noSessions = "No Sessions"
        static let requirementsUnread = "Macから読み取れた後に表示します。"
        static let unlistedSession = "Unlisted Session"
        static let readMore = "More"
        static let noArchived = "No Archived Sessions"
        static func archivedCount(_ count: Int) -> String { "Archived \(count)" }
        static let bridgeTooOld = "MacのLAAアプリを更新すると、要件の一覧と進捗を表示できます。"
        static let conflict = "別の端末で更新されていました。読み直したので、もう一度操作してください。"
        static let limitReached = "このプロジェクトの要件は上限に達しています。"
        static let archivedProject = "アーカイブしたプロジェクトの要件は変更できません。"
        static let saveFailed = "変更を保存できませんでした。"
        static let readFailed = "プロジェクトを読み取れませんでした。"
        static let instructionsEmpty = "このプロジェクトの全セッションに渡す指示を書けます。"
        static let filesEmpty = "PDF・画像・メモなどを追加すると、セッションが必要な時に読みます。"
        static let fileHint = "長押しで削除できます。"
        static let details = "Details"
        static let linkedSessions = "Sessions"
        static let approvalLocked = "Locked"
        static let approvalApproved = "Approved"
        static let approveStart = "Approve"
        static let unlockApproval = "Unlock"
        static let requireApproval = "Require Approval"
        static let lockAgain = "Lock"
        static let approvalLockedNotice = "社長の承認がおりるまで着手（Session作成・要件フロー実行）を停止しています。"
        static let approvalApprovedNotice = "社長承認済みのため着手できます。"
        static let ownerApprovalRequired = "社長承認が必要な要件のため開始できません。承認または解除してから実行してください。"
        static let ownerApprovalUnlockForbidden = "承認ロックの解除は社長のみ操作できます。"
        static func updated(_ text: String) -> String { "Updated \(text)" }
        static let edit = "Edit"
        static let sending = "Sending"

        static func offline(since date: Date?) -> String {
            let when = date.map { LAADateText.string($0, .monthDayTime) } ?? "Unknown"
            return "Macに届きません。\(when)に取得した内容です。"
        }
        static func done(_ completed: Int, of total: Int) -> String { "Done \(completed) / \(total)" }
        static func progressLabel(_ completed: Int, of total: Int) -> String { "要件 \(total)件中 \(completed)件完了" }
        /// The list row's spoken progress: the count, then the percent it shows.
        static func rowProgressLabel(_ completed: Int, of total: Int) -> String {
            guard let value = percent(completed, of: total) else { return noRequirementsShort }
            return "\(progressLabel(completed, of: total))、\(value)%"
        }

        /// The whole percent a project row shows. Nil without requirements.
        /// Only a finished project reads 100, and one finished requirement
        /// never reads 0: 199 of 200 is 99 %, 1 of 300 is 1 %.
        static func percent(_ completed: Int, of total: Int) -> Int? {
            guard total > 0 else { return nil }
            guard completed < total else { return 100 }
            guard completed > 0 else { return 0 }
            let value = Int((Double(completed) / Double(total) * 100).rounded())
            return min(99, max(1, value))
        }

        static func status(_ status: LAAWorkRequirementStatus) -> String {
            switch status {
            case .inProgress: "In progress"
            case .awaitingDecision: "Decision"
            case .notStarted: "Not started"
            case .completed: "Done"
            case .unknown: "Unknown"
            }
        }

        static func sessionStatus(_ status: LAAWorkStatus) -> String {
            switch status {
            case .decision: "Waiting"
            case .waiting: "Idle"
            case .pending: "Unknown"
            default: status.displayLabel
            }
        }

        static func activity(_ activity: LAAWorkProjectActivity) -> String? {
            switch activity {
            case .idle: nil
            case .running(let count): "\(sessionStatus(.running)) \(count)"
            case .decision(let count): "\(sessionStatus(.decision)) \(count)"
            }
        }
    }
}
#endif
