#if LAA_BUILD
import Foundation

// MARK: - Cognitive-Load Folder Taxonomy for Unified Astrantia & Drive (fup_394c2714c0d7)

/// Purpose-driven cognitive buckets that unify Studio outputs, references, and Google Drive
/// without destructively renaming or moving existing Drive folders/IDs.
enum LAADriveCognitiveBucket: String, CaseIterable, Identifiable, Sendable {
    case all
    case projects
    case references
    case official

    var id: String { rawValue }

    var jaTitle: String {
        switch self {
        case .all: "すべて"
        case .projects: "案件"
        case .references: "参考"
        case .official: "公式"
        }
    }

    var caption: String {
        switch self {
        case .all: "整理済みの全フォルダ"
        case .projects: "制作案件・作品・納品物"
        case .references: "審美眼・リファレンス・素材"
        case .official: "会社の正式資料・説明書・規約"
        }
    }

    var accessibilityIdentifier: String {
        "laa.drive.bucket.\(rawValue)"
    }
}

struct LAADriveAccountOption: Identifiable, Hashable, Sendable {
    let account: LAADriveAccountID
    let displayName: String
    let roleHint: String
    let configured: Bool
    var id: String { account.rawValue }
}

struct LAADriveTaxonomyResult: Equatable, Sendable {
    let visible: [LAADriveListingItem]
    let hiddenSystemCount: Int
}

/// Pure display-first classification & cognitive-load filtering for Drive + Astrantia.
/// Keeps underlying Drive IDs and fixed folder names untouched while isolating machine/temp,
/// backup, and internal rules entries behind an explicit opt-in toggle and surfacing the
/// owner's primary `確定版` and `最新版` folders at the top.
enum LAADriveFolderTaxonomy {
    private static let exactSystemNames: Set<String> = [
        "deriveddata", "node_modules", "build", "__pycache__", "tmp", "temp", "cache",
        "caches", "weights", "checkpoints", "intermediates", "raw-chunks", "scratch",
        "logs", "staging", "artifacts", "dist", "out", ".trash", ".cache", ".tmp",
        ".stversions", ".git", ".ds_store", "システム", "一時保管", "自動控え", "機械用",
        "laa｜バックアップ", "laa-ultra", "_backup", "_hp・制作中間物", "00-rules",
        "drive運用ルール", "drive運用ルール.md", "ultra運用ルール", "ultra運用ルール.md",
        "studio運用ルール", "studio運用ルール.md",
    ]

    private static let systemSubstrings: [String] = [
        "deriveddata", "render-cache", "exports-tmp", "raw-chunks", "auto-backup",
        "自動バックアップ", "一時作業", "中間物", "キャッシュ", "checkpoint",
        "運用ルール", "_backup",
    ]

    private static let officialKeywords: [String] = [
        "確定版", "会社・正式資料", "正式資料", "公式", "説明書", "manual", "定款", "契約",
        "contract", "財務", "税務", "会計", "経理", "legal", "規程", "規約",
        "バックアップ", "backup", "運用ルール", "brand-guide", "議事録",
    ]

    private static let referenceKeywords: [String] = [
        "参考", "審美眼", "インスピレーション", "inspiration", "reference", "ref",
        "moodboard", "ムードボード", "リファレンス", "素材", "assets", "specimen",
        "見本", "library", "ライブラリ", "inspiration-collect", "bookmark",
    ]

    private static let projectKeywords: [String] = [
        "最新版", "studio", "案件", "作品", "｜", "pr動画", "pr映像", "hp", "動画", "映像",
        "video", "design", "ai社員", "staff", "納品", "deliver", "制作", "project",
        "campaign", "hortensia", "campanula", "gazania", "triteleia", "astrantia",
        "alstroemeria",
    ]

    /// Returns `true` when an entry is a mechanical/cache/temp/backup/rules entry that adds cognitive noise.
    static func isSystemOrMechanical(_ item: LAADriveItem) -> Bool {
        let lower = item.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        if lower.hasPrefix(".") { return true }
        if exactSystemNames.contains(lower) { return true }
        if lower.contains("運用ルール") { return true }
        if item.isFolder && systemSubstrings.contains(where: { lower.contains($0) }) { return true }
        return false
    }

    /// Priority rank for owner-facing top-level folders so `確定版` and `最新版` always lead Drive root.
    static func rootPriority(for item: LAADriveItem) -> Int {
        let trimmed = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "確定版" { return 0 }
        if trimmed == "最新版" { return 1 }
        return 2
    }

    /// Maps a root folder or item into its primary cognitive bucket (`案件` / `参考` / `公式`).
    static func bucket(for item: LAADriveItem) -> LAADriveCognitiveBucket {
        let lower = item.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if officialKeywords.contains(where: { lower.contains($0) }) {
            return .official
        }
        if referenceKeywords.contains(where: { lower.contains($0) }) {
            return .references
        }
        if projectKeywords.contains(where: { lower.contains($0) }) {
            return .projects
        }
        // Files or folders not explicitly official/reference default to active projects/works.
        return .projects
    }

    /// Filters Drive items for display:
    /// - Hides mechanical/system/backup/rules entries unless `includeSystem` is enabled.
    /// - Applies the selected cognitive bucket at root (inside subfolders, preserves every non-system child).
    /// - Promotes `確定版` and `最新版` to the top at root without disrupting relative order of other entries.
    static func filter(
        _ items: [LAADriveListingItem],
        bucket: LAADriveCognitiveBucket,
        includeSystem: Bool,
        atRoot: Bool
    ) -> LAADriveTaxonomyResult {
        var visible: [LAADriveListingItem] = []
        var hiddenSystemCount = 0

        for entry in items {
            let isSys = isSystemOrMechanical(entry.item)
            if isSys && !includeSystem {
                hiddenSystemCount += 1
                continue
            }
            if atRoot && bucket != .all {
                if self.bucket(for: entry.item) != bucket {
                    continue
                }
            }
            visible.append(entry)
        }
        if atRoot {
            visible = visible.enumerated()
                .sorted { lhs, rhs in
                    let lp = rootPriority(for: lhs.element.item)
                    let rp = rootPriority(for: rhs.element.item)
                    if lp != rp { return lp < rp }
                    return lhs.offset < rhs.offset
                }
                .map(\.element)
        }
        return LAADriveTaxonomyResult(visible: visible, hiddenSystemCount: hiddenSystemCount)
    }

    /// Resolves the dynamic Drive dropdown options from `/v1/drive/accounts`.
    /// Scales seamlessly if Ultra is cancelled (`configured == false`) or additional drives
    /// (e.g. Ultra 2) are connected later.
    static func accountOptions(
        from summaries: [LAADriveAccountSummary],
        selected: LAADriveAccountID
    ) -> [LAADriveAccountOption] {
        var options: [LAADriveAccountOption] = []
        var seen = Set<LAADriveAccountID>()

        for summary in summaries {
            guard let id = LAADriveAccountID(rawValue: summary.id), seen.insert(id).inserted else { continue }
            let isAvailable = summary.configured || summary.status == "connected"
            guard isAvailable || id == selected else { continue }
            let label = summary.name.trimmingCharacters(in: .whitespacesAndNewlines)
            options.append(
                LAADriveAccountOption(
                    account: id,
                    displayName: label.isEmpty ? id.accountName : label,
                    roleHint: storageRoleHint(for: id, role: summary.role),
                    configured: isAvailable
                )
            )
        }

        if options.isEmpty {
            let fallback: [LAADriveAccountID] = selected == .workspace ? [.workspace, .ultra] : [.workspace, selected]
            var unique: [LAADriveAccountID] = []
            for id in fallback where !unique.contains(id) { unique.append(id) }
            return unique.map { id in
                LAADriveAccountOption(
                    account: id,
                    displayName: id.accountName,
                    roleHint: storageRoleHint(for: id),
                    configured: true
                )
            }
        }
        return options
    }

    /// Cognitive depth guidance: LAA recommends 2 folder levels (1 project = 1 folder).
    /// Returns a quiet note when navigated deeper than 2 levels so orientation stays clear.
    static func depthGuidance(trailCount: Int) -> String? {
        guard trailCount > 2 else { return nil }
        return "現在 \(trailCount) 階層目（2階層までの整理を推奨）"
    }

    /// Storage role hint separating Workspace Drive (company/official) and Ultra/additional drives.
    static func storageRoleHint(for account: LAADriveAccountID, role: String? = nil) -> String {
        if account == .workspace { return "会社・公式・軽量納品" }
        if account == .ultra { return "大容量・映像原本・30TB" }
        switch role?.lowercased() {
        case "company": return "会社・公式ドライブ"
        case "personal": return "個人・大容量ドライブ"
        default: return "連携ドライブ"
        }
    }
}
#endif
