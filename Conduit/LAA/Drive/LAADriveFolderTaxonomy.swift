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

struct LAADriveTaxonomyResult: Equatable, Sendable {
    let visible: [LAADriveListingItem]
    let hiddenSystemCount: Int
}

/// Pure display-first classification & cognitive-load filtering for Drive + Astrantia.
/// Keeps underlying Drive IDs and fixed folder names untouched while isolating machine/temp
/// folders behind an explicit opt-in toggle and grouping root entries into 3 clear buckets.
enum LAADriveFolderTaxonomy {
    private static let exactSystemNames: Set<String> = [
        "deriveddata", "node_modules", "build", "__pycache__", "tmp", "temp", "cache",
        "caches", "weights", "checkpoints", "intermediates", "raw-chunks", "scratch",
        "logs", "staging", "artifacts", "dist", "out", ".trash", ".cache", ".tmp",
        ".stversions", ".git", ".ds_store", "システム", "一時保管", "自動控え", "機械用",
    ]

    private static let systemSubstrings: [String] = [
        "deriveddata", "render-cache", "exports-tmp", "raw-chunks", "auto-backup",
        "自動バックアップ", "一時作業", "中間物", "キャッシュ", "checkpoint",
    ]

    private static let officialKeywords: [String] = [
        "会社・正式資料", "正式資料", "公式", "説明書", "manual", "定款", "契約",
        "contract", "財務", "税務", "会計", "経理", "legal", "規程", "規約",
        "バックアップ", "backup", "運用ルール", "brand-guide", "議事録",
    ]

    private static let referenceKeywords: [String] = [
        "参考", "審美眼", "インスピレーション", "inspiration", "reference", "ref",
        "moodboard", "ムードボード", "リファレンス", "素材", "assets", "specimen",
        "見本", "library", "ライブラリ", "inspiration-collect", "bookmark",
    ]

    private static let projectKeywords: [String] = [
        "studio", "案件", "作品", "｜", "pr動画", "pr映像", "hp", "動画", "映像",
        "video", "design", "ai社員", "staff", "納品", "deliver", "制作", "project",
        "campaign", "hortensia", "campanula", "gazania", "triteleia", "astrantia",
        "alstroemeria",
    ]

    /// Returns `true` when an entry is a mechanical/cache/temp folder that adds cognitive noise.
    static func isSystemOrMechanical(_ item: LAADriveItem) -> Bool {
        let lower = item.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        if lower.hasPrefix(".") { return true }
        if exactSystemNames.contains(lower) { return true }
        if item.isFolder && systemSubstrings.contains(where: { lower.contains($0) }) { return true }
        return false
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
    /// - Hides mechanical/system entries unless `includeSystem` is enabled.
    /// - Applies the selected cognitive bucket at root (inside subfolders, preserves every non-system child).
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
        return LAADriveTaxonomyResult(visible: visible, hiddenSystemCount: hiddenSystemCount)
    }

    /// Cognitive depth guidance: LAA recommends 2 folder levels (1 project = 1 folder).
    /// Returns a quiet note when navigated deeper than 2 levels so orientation stays clear.
    static func depthGuidance(trailCount: Int) -> String? {
        guard trailCount > 2 else { return nil }
        return "現在 \(trailCount) 階層目（2階層までの整理を推奨）"
    }

    /// Storage role hint separating Workspace Drive (company/official) and Ultra Drive (large/30TB).
    static func storageRoleHint(for account: LAADriveAccountID) -> String {
        switch account {
        case .workspace: "会社・公式・軽量納品"
        case .ultra: "大容量・映像原本・30TB"
        }
    }
}
#endif
