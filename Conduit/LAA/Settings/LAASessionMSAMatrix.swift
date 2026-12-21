#if LAA_BUILD
import Foundation

/// One row of the canonical Main / Sub / Adviser seat matrix.
struct LAASessionMSARow: Identifiable, Equatable, Sendable {
    let id: String
    let caseTitle: String
    let tier: String
    let mainSeat: String
    let subSeat: String
    let adviserSeat: String
    let preset: String
    let note: String
}

/// Pure Swift mirror of `bridge/src/sessions/auto-router.mjs` (`planRoute` at
/// `ed8787fbf`). Read-only reference data for Settings; no routing logic here.
enum LAASessionMSAMatrix {
    static let policyVersion = "bridge-subscriptions-v2 (2026-12-21)"

    static let invariants: [String] = [
        "GPT-6.3 Astra: Design・Review（Veritas）・Adviser 専用（サブ実装ワーカー禁止）",
        "Gemini Helium: Work Session 親（Orchestrator）専用（サブワーカー・フォールバック禁止）",
        "サブ実装ワーカー: DS1214 固定（pi-fireworks ZDR 主経路・pi-deepinfra ZDR 副経路／標準 High・難所 Max）",
        "Muse Glimmer 1.5 30B: Colab L4 warm・公開/合成データ専用（gate: false・通常版 / CHiPS-Abliterated 手動専用）",
        "有料 OpenAI API（pi-openai-api）: 無効（使用不可）",
    ]

    /// The five automatic router outcomes, in `planRoute` evaluation order:
    /// trading → Hard/Critical → design/Studio → security/architecture L → standard.
    static let rows: [LAASessionMSARow] = [
        LAASessionMSARow(
            id: "standard",
            caseTitle: "標準（実装・調査・日本語）",
            tier: "S / M / L",
            mainSeat: "Helium High",
            subSeat: "DS1214 High",
            adviserSeat: "—",
            preset: "preset-helium-ds1214",
            note: "Standard S/M/L・一般レビュー親・Architecture S/M"
        ),
        LAASessionMSARow(
            id: "design",
            caseTitle: "デザイン・UI・3D・Studio",
            tier: "S / M / L",
            mainSeat: "Helium High",
            subSeat: "Astra High (design)",
            adviserSeat: "—",
            preset: "preset-helium-astra",
            note: "Design / Studio S/M/L"
        ),
        LAASessionMSARow(
            id: "security",
            caseTitle: "セキュリティ・設計（L）",
            tier: "S / M / L · L",
            mainSeat: "Neon High",
            subSeat: "DS1214 High",
            adviserSeat: "—",
            preset: "preset-neon-ds1214",
            note: "Security S/M/L・Architecture L"
        ),
        LAASessionMSARow(
            id: "critical",
            caseTitle: "難所・重大（Hard / Critical）",
            tier: "Hard / Critical",
            mainSeat: "Neon XHigh",
            subSeat: "DS1214 Max",
            adviserSeat: "Astra Max",
            preset: "preset-neon-astra-helium",
            note: "非トレードの Hard / Critical（重大デザイン含む）"
        ),
        LAASessionMSARow(
            id: "trading",
            caseTitle: "トレード・Gazania（Apex）",
            tier: "全Tier",
            mainSeat: "Carbon High",
            subSeat: "DS1214 Max",
            adviserSeat: "Astra Max",
            preset: "preset-carbon-astra-helium",
            note: "Trading / Gazania 全Tier"
        ),
    ]

    /// Sub implementation workers are a separate note, never a sixth router row.
    static let workersNote = "DS1214 · High / Max — pi-fireworks ZDR 主経路 / pi-deepinfra ZDR 副経路（両方不可ならブロック）"

    /// Colab is a separate note, never a sixth automatic router row.
    static let colabNote = "Muse Glimmer 1.5 30B · Colab L4 — 公開・合成データのみ。CHiPS-Abliterated は手動専用。"
}
#endif
