#if LAA_BUILD
import Foundation

/// Reference only. The app never infers live quota state from this table.
enum LAASessionMSARoute: String, CaseIterable, Identifiable, Sendable {
    case normal
    case googleExhausted = "google-exhausted"

    var id: String { rawValue }
    var routeTitle: String {
        switch self {
        case .normal: return "通常時"
        case .googleExhausted: return "Google枠切れ時"
        }
    }

    var condition: String {
        switch self {
        case .normal: return "Googleの利用枠がある間の選定です。"
        case .googleExhausted: return "親を別のモデルに切り替えず、利用枠の回復を待ちます。"
        }
    }
}

struct LAASessionMSARow: Identifiable, Equatable, Sendable {
    static let none = "—"
    let id: String
    let route: LAASessionMSARoute
    let caseTitle: String
    let tier: String
    let mainSeat: String
    let subSeat: String
    let adviserSeat: String
    let preset: String
}

/// Mirror of new-parent outcomes in bridge/src/sessions/auto-router.mjs, not Chat or child roles.
enum LAASessionMSAMatrix {
    static let policyVersion = "bridge-subscriptions-v3"
    static let invariants: [String] = [
        "小規模も親はNeon Highです。最難関のCarbon Highは手動で選びます。",
        "無検閲プリセットは非機密の依頼に限り、手動で選べます。",
        "Claude Opus 5.6とGPT-6.3 Astraは子や助言を担当します。親の代替には使いません。Maxは全モデル全面禁止です。",
        "定期作業: Sはコードだけで実行。Hard / Criticalは自動で起動せず、親の確認を待ちます。",
    ]

    static let rows: [LAASessionMSARow] = [
        .init(id: "small", route: .normal, caseTitle: "小規模", tier: "S", mainSeat: "Neon High",
              subSeat: "DS1214 High", adviserSeat: LAASessionMSARow.none, preset: "preset-helium-ds1214"),
        .init(id: "standard", route: .normal, caseTitle: "標準（実装・調査など）", tier: "M / L", mainSeat: "Neon High",
              subSeat: "DS1214 High", adviserSeat: LAASessionMSARow.none, preset: "preset-neon-ds1214"),
        .init(id: "critical", route: .normal, caseTitle: "難所・重大", tier: "Hard / Critical", mainSeat: "Neon XHigh",
              subSeat: "DS1214 High", adviserSeat: "Astra XHigh", preset: "preset-neon-astra-helium"),
        .init(id: "trading", route: .normal, caseTitle: "トレード・重要な3D", tier: "全Tier", mainSeat: "Neon XHigh",
              subSeat: "DS1214 High", adviserSeat: "Astra XHigh", preset: "preset-neon-astra-helium"),
        .init(id: "routine", route: .normal, caseTitle: "定期作業", tier: "M / L", mainSeat: "Neon High",
              subSeat: LAASessionMSARow.none, adviserSeat: LAASessionMSARow.none, preset: LAASessionMSARow.none),
        .init(id: "exhausted", route: .googleExhausted, caseTitle: "自動起動を保留", tier: "全Tier", mainSeat: LAASessionMSARow.none,
              subSeat: LAASessionMSARow.none, adviserSeat: LAASessionMSARow.none, preset: LAASessionMSARow.none),
    ]

    static func rows(for route: LAASessionMSARoute) -> [LAASessionMSARow] {
        rows.filter { $0.route == route }
    }

    static let presetTitles: [String: String] = [
        "preset-helium-ds1214": "Small: Neon High + V4.1 Flash",
        "preset-neon-ds1214": "Medium: Neon High + V4.1 Flash",
        "preset-neon-astra-helium": "Large: Neon XHigh + Astra, Opus 5.6 & V4.1 Flash",
    ]

    static let workersNote = "DS1214（V4.1 Flash）通常版 · Medium / High — 通常実装の委譲先はOpenGateway（Santa → Eco）です。Effort: Max は全モデル全面禁止です。"
    static let colabNote = "Muse Glimmer 1.5 30B · Colab L4 — 公開・合成データのみ。通常版はGPUの空きを確認できた時だけ補助に使用。CHiPS-Abliterated は手動専用。"
}
#endif
