#if LAA_BUILD
import Foundation

/// When a group of rows applies. The app shows the condition only; it never
/// knows or claims which route is active now.
enum LAASessionMSARoute: String, CaseIterable, Identifiable, Sendable {
    case normal
    case googleExhausted = "google-exhausted"
    case common

    var id: String { rawValue }

    /// Fixed Japanese reference text, like `caseTitle`; this screen is not localized.
    var routeTitle: String {
        switch self {
        case .normal: return "通常時"
        case .googleExhausted: return "Google枠切れ時"
        case .common: return "共通"
        }
    }

    var condition: String {
        switch self {
        case .normal: return "Googleの利用枠がある間の選定です。"
        case .googleExhausted: return "Googleの利用枠が切れている間だけ、通常時の代わりに使います。"
        case .common: return "Googleの枠に関係なく同じ選定です。起動できるかは各モデルの残量で変わります。"
        }
    }
}

/// One row of the canonical Main / Sub / Adviser seat matrix.
struct LAASessionMSARow: Identifiable, Equatable, Sendable {
    static let none = "—"

    let id: String
    let route: LAASessionMSARoute
    let caseTitle: String
    let tier: String
    let mainSeat: String
    let subSeat: String
    let adviserSeat: String
    /// `orchestratorPresets[].id`, or `none` when the router attaches no preset.
    let preset: String
}

/// Pure Swift mirror of the automatic parent outcomes of `planRoute` in
/// `bridge/src/sessions/auto-router.mjs` (at `88132e03a`) resolved against
/// `hq/harness/models.json` (at HQ `bffd18a1`, `dispatch.claudeWork` and
/// `orchestratorPresets`). Read-only reference data for Settings; no routing
/// logic and no live capacity here.
enum LAASessionMSAMatrix {
    static let policyVersion = "bridge-subscriptions-v2 (2026-12-22)"

    static let invariants: [String] = [
        "Claude Opus 5.6: デザイン・3Dは常に担当。ほかの親はGoogle枠切れ時だけ（自動はXHighまで・Maxは手動のみ）",
        "GPT-6.3 Astra: レビュー・助言・重要な実装の専用（通常の補助実装には使わない・Maxは自動で選ばない）",
        "Gemini Helium / Carbon: この表の自動選定では使わない",
        "定期作業: Sはコードだけで実行。Hard / Criticalは自動で起動せず、親の確認を待つ",
        "有料 OpenAI API（pi-openai-api）: 停止中（自動選定の対象外）",
    ]

    /// Every automatic parent outcome, grouped by the condition it depends on.
    static let rows: [LAASessionMSARow] = [
        // Google available: Neon parents.
        LAASessionMSARow(
            id: "standard",
            route: .normal,
            caseTitle: "標準（実装・調査など）",
            tier: "S / M / L",
            mainSeat: "Neon High",
            subSeat: "DS1214 High",
            adviserSeat: LAASessionMSARow.none,
            preset: "preset-neon-ds1214"
        ),
        LAASessionMSARow(
            id: "security",
            route: .normal,
            caseTitle: "セキュリティ",
            tier: "S / M / L",
            mainSeat: "Neon High",
            subSeat: "DS1214 High",
            adviserSeat: LAASessionMSARow.none,
            preset: "preset-neon-ds1214"
        ),
        LAASessionMSARow(
            id: "critical",
            route: .normal,
            caseTitle: "難所・重大",
            tier: "Hard / Critical",
            mainSeat: "Neon XHigh",
            subSeat: "DS1214 High",
            adviserSeat: "Astra XHigh",
            preset: "preset-neon-astra-helium"
        ),
        LAASessionMSARow(
            id: "trading",
            route: .normal,
            caseTitle: "トレード・Gazania",
            tier: "全Tier",
            mainSeat: "Neon XHigh",
            subSeat: "DS1214 High",
            adviserSeat: "Astra XHigh",
            preset: "preset-neon-astra-helium"
        ),
        // `dispatch.claudeWork.activation == google_exhausted`: Opus 5.6 parents.
        LAASessionMSARow(
            id: "exhausted-standard",
            route: .googleExhausted,
            caseTitle: "標準（実装・調査など）",
            tier: "S / M",
            mainSeat: "Opus 5.6 Medium",
            subSeat: "DS1214 Medium",
            adviserSeat: "Astra XHigh",
            preset: "preset-opus-ds1214-medium"
        ),
        LAASessionMSARow(
            id: "exhausted-hard",
            route: .googleExhausted,
            caseTitle: "難所・セキュリティ",
            tier: "L / Hard（セキュリティは S から）",
            mainSeat: "Opus 5.6 High",
            subSeat: "DS1214 High",
            adviserSeat: "Astra XHigh",
            preset: "preset-opus-ds1214-high"
        ),
        LAASessionMSARow(
            id: "exhausted-critical",
            route: .googleExhausted,
            caseTitle: "重大・トレード・Gazania",
            tier: "Critical（トレードは全Tier）",
            mainSeat: "Opus 5.6 XHigh",
            subSeat: "DS1214 High",
            adviserSeat: "Astra XHigh",
            preset: "preset-opus-work-xhigh"
        ),
        // Same outcome in both Google states.
        LAASessionMSARow(
            id: "design",
            route: .common,
            caseTitle: "デザイン・UI・3D・Studio",
            tier: "S / M",
            mainSeat: "Opus 5.6 Medium",
            subSeat: "DS1214 Medium",
            adviserSeat: "Astra XHigh",
            preset: "preset-opus-ds1214-medium"
        ),
        LAASessionMSARow(
            id: "design-hard",
            route: .common,
            caseTitle: "デザインの難所",
            tier: "L / Hard（セキュリティを含めば S から）",
            mainSeat: "Opus 5.6 High",
            subSeat: "DS1214 High",
            adviserSeat: "Astra XHigh",
            preset: "preset-opus-ds1214-high"
        ),
        LAASessionMSARow(
            id: "design-critical",
            route: .common,
            caseTitle: "重大なデザイン・重要な3D",
            tier: "Critical（重要な3D・トレードを含めば全Tier）",
            mainSeat: "Opus 5.6 XHigh",
            subSeat: "DS1214 High",
            adviserSeat: "Astra XHigh",
            preset: "preset-opus56-xhigh"
        ),
        LAASessionMSARow(
            id: "review",
            route: .common,
            caseTitle: "レビュー・検収",
            tier: "S / M",
            mainSeat: "Astra High",
            subSeat: LAASessionMSARow.none,
            adviserSeat: LAASessionMSARow.none,
            preset: LAASessionMSARow.none
        ),
        LAASessionMSARow(
            id: "review-hard",
            route: .common,
            caseTitle: "難所のレビュー・検収",
            tier: "L / Hard / Critical",
            mainSeat: "Astra XHigh",
            subSeat: LAASessionMSARow.none,
            adviserSeat: LAASessionMSARow.none,
            preset: LAASessionMSARow.none
        ),
        LAASessionMSARow(
            id: "routine",
            route: .common,
            caseTitle: "定期作業",
            tier: "M",
            mainSeat: "Hydrogen Medium",
            subSeat: LAASessionMSARow.none,
            adviserSeat: LAASessionMSARow.none,
            preset: LAASessionMSARow.none
        ),
        LAASessionMSARow(
            id: "routine-large",
            route: .common,
            caseTitle: "定期作業",
            tier: "L",
            mainSeat: "Hydrogen High",
            subSeat: LAASessionMSARow.none,
            adviserSeat: LAASessionMSARow.none,
            preset: LAASessionMSARow.none
        ),
    ]

    static func rows(for route: LAASessionMSARoute) -> [LAASessionMSARow] {
        rows.filter { $0.route == route }
    }

    /// `orchestratorPresets[].label` for the presets the router can attach.
    static let presetTitles: [String: String] = [
        "preset-neon-ds1214": "Pro: Neon + V4.1 Flash (H)",
        "preset-neon-astra-helium": "Flagship: Neon + Astra + V4.1 Flash",
        "preset-opus-ds1214-medium": "Claude · Opus 5.6 + V4.1 Flash (M)",
        "preset-opus-ds1214-high": "Claude · Opus 5.6 + V4.1 Flash (H)",
        "preset-opus-work-xhigh": "Claude · Opus 5.6 XHigh + V4.1 Flash (H)",
        "preset-opus56-xhigh": "Claude · Opus 5.6 XHigh + V4.1 Flash (Iris design)",
    ]

    /// Sub implementation workers are a separate note, never a router row.
    static let workersNote = "DS1214（V4.1 Flash）通常版 · Medium / High — 非機密の作業だけ。pi-fireworks が使えない時は pi-deepinfra、両方不可なら待機。Max は難所で親が選ぶ時だけ、UltraFast は手動専用。"

    /// Colab is a separate note, never an automatic router row.
    static let colabNote = "Muse Glimmer 1.5 30B · Colab L4 — 公開・合成データのみ。通常版はGPUの空きを確認できた時だけ補助に使用。CHiPS-Abliterated は手動専用。"
}
#endif
