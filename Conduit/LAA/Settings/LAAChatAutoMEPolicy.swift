#if LAA_BUILD
import Foundation
import Observation

/// Persisted switch for automatic model/effort (ME) recommendation in Chat.
/// Defaults to `false` so an existing manual selection is never changed until
/// the owner turns it on.
@Observable
@MainActor
final class LAAChatAutoMEStore {
    static let shared = LAAChatAutoMEStore()
    static let defaultsKey = "laa.chat.autoME.enabled"

    @ObservationIgnored private let defaults: UserDefaults

    var enabled: Bool {
        didSet {
            guard enabled != oldValue else { return }
            defaults.set(enabled, forKey: Self.defaultsKey)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.enabled = defaults.bool(forKey: Self.defaultsKey)
    }

    convenience init(suiteName: String) {
        self.init(defaults: UserDefaults(suiteName: suiteName) ?? .standard)
    }

    static func storedEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }

    func setEnabled(_ value: Bool) {
        enabled = value
    }

    func reload() {
        let stored = Self.storedEnabled(in: defaults)
        if stored != enabled {
            enabled = stored
        }
    }
}

/// Pure, deterministic classifier that maps a request to the LAA seat policy
/// (commit `ed8787fbf` / `bridge/src/sessions/auto-router.mjs`).
/// It never performs I/O and never overrides a manual composer selection.
enum LAAChatAutoMEPolicy {
    /// Manual selection in the composer always wins over any auto recommendation.
    static let manualOverrideWins = true

    /// Policy note for manual override semantics; the Settings screen shows
    /// `ComposerPreview.scopeNote` as its only secondary note.
    static let manualOverrideNote = "コンポーザーで手動選択したモデル・推論は常に送信に使われます。自動推薦は提案の表示のみで、選択や送信には適用されません。"

    enum TaskCategory: String, CaseIterable, Identifiable, Sendable {
        case design
        case review
        case trading
        case security
        case architecture
        case implementation
        case research
        case japanese
        case quick

        var id: String { rawValue }

        var title: String {
            switch self {
            case .design: return AppLocalization.string("Design · UI · 3D")
            case .review: return AppLocalization.string("Review · Audit")
            case .trading: return AppLocalization.string("Trading · Verification")
            case .security: return AppLocalization.string("Security · Permissions")
            case .architecture: return AppLocalization.string("System Design · Architecture")
            case .implementation: return AppLocalization.string("Implementation · Bug Fixes")
            case .research: return AppLocalization.string("Research · Comparison")
            case .japanese: return AppLocalization.string("Translation · Writing")
            case .quick: return AppLocalization.string("Small Talk · Default")
            }
        }
    }

    struct Recommendation: Equatable, Sendable {
        let category: TaskCategory
        let model: String
        let provider: String
        let effort: String
        let tier: String
        let presetLabel: String
        let reason: String
    }

    // MARK: - Rules (one row per category, in priority order)

    static let policyRules: [Recommendation] = [
        Recommendation(
            category: .design,
            model: "gpt-6.3-astra",
            provider: "pi",
            effort: "high",
            tier: "Design",
            presetLabel: "preset-helium-astra",
            reason: "UI/UX・デザイン・ロゴ・配色・動画・3D・Astrantia は Astra（Design/Review/Adviser 専用）"
        ),
        Recommendation(
            category: .review,
            model: "gpt-6.3-astra",
            provider: "pi",
            effort: "high",
            tier: "Review",
            presetLabel: "preset-helium-astra",
            reason: "レビュー・監査・検収は Veritas 独立検収（Astra High／重大は Max）"
        ),
        Recommendation(
            category: .trading,
            model: "gemini-4-carbon",
            provider: "antigravity",
            effort: "high",
            tier: "Trading",
            presetLabel: "preset-carbon-astra-helium",
            reason: "Gazania・Triteleia の売買・検証は Carbon High（Adviser は Astra Max）"
        ),
        Recommendation(
            category: .security,
            model: "gemini-4-neon",
            provider: "antigravity",
            effort: "high",
            tier: "L",
            presetLabel: "preset-neon-ds1214",
            reason: "セキュリティ・権限・認証・脆弱性・secret は Neon High（重大は XHigh）"
        ),
        Recommendation(
            category: .architecture,
            model: "gemini-4-neon",
            provider: "antigravity",
            effort: "high",
            tier: "L",
            presetLabel: "preset-neon-ds1214",
            reason: "設計・アーキテクチャ・system design・data model は Neon High"
        ),
        Recommendation(
            category: .implementation,
            model: "gemini-helium",
            provider: "antigravity",
            effort: "high",
            tier: "S / M",
            presetLabel: "preset-helium-ds1214",
            reason: "実装は Helium High 親 + サブ実装ワーカー DS1214（pi-fireworks ZDR High／難所は Max）"
        ),
        Recommendation(
            category: .research,
            model: "gemini-helium",
            provider: "antigravity",
            effort: "high",
            tier: "S / M",
            presetLabel: "preset-helium-ds1214",
            reason: "調査・比較・出典は Helium High（公開/合成データは Colab Muse Glimmer 1.5 30B 任意）"
        ),
        Recommendation(
            category: .japanese,
            model: "gemini-helium",
            provider: "antigravity",
            effort: "high",
            tier: "S / M",
            presetLabel: "preset-helium-ds1214",
            reason: "翻訳・文章・原稿・推敲・校正は Helium High"
        ),
        Recommendation(
            category: .quick,
            model: "gemini-helium",
            provider: "antigravity",
            effort: "high",
            tier: "S / M",
            presetLabel: "preset-helium-ds1214",
            reason: "短い雑談・既定は Helium High"
        ),
    ]

    // MARK: - Classification

    private static let designKeywords = [
        "ui", "ux", "デザイン", "design", "ロゴ", "logo", "配色", "動画", "映像",
        "3d", "astrantia", "studio", "レイアウト", "余白", "タイポグラフィ", "typography",
        "アイコン", "icon", "ビジュアル", "visual", "モーション", "motion", "ブランド",
    ]
    private static let reviewKeywords = [
        "レビュー", "review", "監査", "audit", "検収", "veritas", "検証結果", "受入",
    ]
    private static let tradingKeywords = [
        "gazania", "triteleia", "トレード", "trade", "売買", "backtest", "バックテスト",
        "ポジション", "損益", "裁量", "エントリー", "entry", "利確", "損切",
    ]
    private static let securityKeywords = [
        "セキュリティ", "security", "権限", "認証", "脆弱性", "secret", "秘密", "漏洩",
        "トークン", "token", "パスワード", "password", "暗号", "暗号化", "監査ログ",
    ]
    private static let architectureKeywords = [
        "設計", "アーキテクチャ", "architecture", "system design", "data model",
        "データモデル", "スキーマ", "schema", "構成図", "モジュール分割",
    ]
    private static let implementationKeywords = [
        "コード", "code", "実装", "implement", "バグ", "bug", "テスト", "test",
        ".swift", ".mjs", ".py", ".ts", ".js", "fix", "リファクタ", "refactor",
        "ビルド", "build", "コンパイル", "compile", "関数", "function", "api",
    ]
    private static let researchKeywords = [
        "調査", "research", "比較", "compare", "出典", "文献", "source", "根拠",
        "一次情報", "反証", "リサーチ", "調べて",
    ]
    private static let japaneseKeywords = [
        "翻訳", "translate", "文章", "原稿", "推敲", "校正", "作文", "要約", "summary",
        "メール文", "文案", "コピー", "日本語",
    ]

    private static let majorDesignKeywords = ["ブランド", "3d", "pr映像", "キービジュアル"]
    private static let criticalSecurityKeywords = ["重大", "critical", "漏洩", "侵害", "secret", "鍵", "トークン"]
    private static let hardImplementationKeywords = ["難所", "hard", "critical", "大規模", "移行", "migration", "リファクタ", "refactor"]

    /// Pure deterministic classification. Empty or whitespace-only input falls
    /// back to `.quick` (Helium High).
    static func classify(_ text: String) -> Recommendation {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return rule(for: .quick) }

        if matches(trimmed, anyOf: designKeywords) {
            let major = matches(trimmed, anyOf: majorDesignKeywords)
            return adjusted(.design, effort: major ? "max" : "high")
        }
        if matches(trimmed, anyOf: reviewKeywords) {
            return rule(for: .review)
        }
        if matches(trimmed, anyOf: tradingKeywords) {
            return rule(for: .trading)
        }
        if matches(trimmed, anyOf: securityKeywords) {
            let critical = matches(trimmed, anyOf: criticalSecurityKeywords)
            return adjusted(.security, effort: critical ? "xhigh" : "high")
        }
        if matches(trimmed, anyOf: architectureKeywords) {
            return rule(for: .architecture)
        }
        if matches(trimmed, anyOf: implementationKeywords) {
            let hard = matches(trimmed, anyOf: hardImplementationKeywords)
            return adjusted(.implementation, effort: "high", tier: hard ? "Hard" : "S / M")
        }
        if matches(trimmed, anyOf: researchKeywords) {
            return rule(for: .research)
        }
        if matches(trimmed, anyOf: japaneseKeywords) {
            return rule(for: .japanese)
        }
        return rule(for: .quick)
    }

    static func rule(for category: TaskCategory) -> Recommendation {
        policyRules.first { $0.category == category } ?? policyRules[policyRules.count - 1]
    }

    private static func adjusted(_ category: TaskCategory, effort: String, tier: String? = nil) -> Recommendation {
        let base = rule(for: category)
        return Recommendation(
            category: base.category,
            model: base.model,
            provider: base.provider,
            effort: effort,
            tier: tier ?? base.tier,
            presetLabel: base.presetLabel,
            reason: base.reason
        )
    }

    private static func matches(_ text: String, anyOf keywords: [String]) -> Bool {
        keywords.contains { containsKeyword(text, $0) }
    }

    /// ASCII keywords match on word boundaries so short tokens (`ui`, `api`,
    /// `3d`) do not fire inside unrelated words; Japanese keywords match as
    /// plain substrings.
    private static func containsKeyword(_ text: String, _ keyword: String) -> Bool {
        let lower = text.lowercased()
        let key = keyword.lowercased()
        guard !key.isEmpty else { return false }
        let asciiOnly = key.unicodeScalars.allSatisfy { $0.isASCII }
        guard asciiOnly else { return lower.contains(key) }

        let checkBefore = isWordCharacter(key.first)
        let checkAfter = isWordCharacter(key.last)
        var searchStart = lower.startIndex
        while searchStart < lower.endIndex,
              let range = lower.range(of: key, range: searchStart..<lower.endIndex) {
            let beforeOK: Bool
            if checkBefore, range.lowerBound > lower.startIndex {
                beforeOK = !isWordCharacter(lower[lower.index(before: range.lowerBound)])
            } else {
                beforeOK = true
            }
            let afterOK: Bool
            if checkAfter, range.upperBound < lower.endIndex {
                afterOK = !isWordCharacter(lower[range.upperBound])
            } else {
                afterOK = true
            }
            if beforeOK && afterOK { return true }
            guard range.upperBound < lower.endIndex else { break }
            searchStart = lower.index(after: range.lowerBound)
        }
        return false
    }

    private static func isWordCharacter(_ character: Character?) -> Bool {
        guard let character else { return false }
        return character.isLetter || character.isNumber || character == "_"
    }

    /// Pure, bounded gate and copy for the opt-in composer preview. It only
    /// suggests a model and effort; it never changes the manual selection,
    /// the draft, or what is sent, and it performs no I/O, timers, logging or
    /// telemetry.
    enum ComposerPreview {
        /// Input beyond this many characters is ignored so classification is
        /// bounded even for very long drafts.
        static let maxInputCharacters = 2000

        /// Plain boundary copy shown once in Settings.
        static let boundaryNote = "入力中の依頼からモデルと推論の強さを提案します。送信には選択中の設定を使います。"

        /// Short secondary note shown once in Settings.
        static let scopeNote = "グループ・音声・コマンド入力は対象外です。利用できないモデルが候補に含まれる場合があります。"

        /// Prefix that marks the composer line as a suggestion, not a setting.
        static let previewPrefix = "提案: "

        /// Boundary sentence used in the composer's accessibility label.
        static let accessibilityBoundary = "送信には選択中の設定を使います。"

        struct Context: Equatable, Sendable {
            let isEnabled: Bool
            let isComposerEnabled: Bool
            let isGroup: Bool
            let isVoice: Bool
            let isSessionCurrent: Bool
        }

        /// Returns the bounded, trimmed request text when the preview may run,
        /// else nil. Skips disabled/unknown composer state, group, voice,
        /// blank, command and stale session states.
        static func candidateText(for text: String, context: Context) -> String? {
            guard context.isEnabled, context.isComposerEnabled,
                  !context.isGroup, !context.isVoice, context.isSessionCurrent else {
                return nil
            }
            let bounded = String(text.prefix(maxInputCharacters))
            let trimmed = bounded.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            guard !trimmed.hasPrefix("/") else { return nil }
            return trimmed
        }

        /// Pure recommendation for the current composer text, or nil when the
        /// preview must stay hidden.
        static func recommendation(for text: String, context: Context) -> LAAChatAutoMEPolicy.Recommendation? {
            guard let candidate = candidateText(for: text, context: context) else { return nil }
            return LAAChatAutoMEPolicy.classify(candidate)
        }

        static func effortName(_ effort: String) -> String {
            switch effort {
            case "xhigh": return "XHigh"
            case "high": return "High"
            case "medium": return "Medium"
            case "max": return "Max"
            default: return effort
            }
        }

        /// Concise suggestion line. It never says the model will be used.
        static func previewText(modelName: String, effort: String) -> String {
            "\(previewPrefix)\(modelName) · \(effortName(effort))"
        }

        static func accessibilityLabel(modelName: String, effort: String) -> String {
            "モデルと推論の提案: \(modelName)、\(effortName(effort))。\(accessibilityBoundary)"
        }
    }
}
#endif
