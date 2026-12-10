#if LAA_BUILD && DEBUG
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

/// 440 × 956 pt light and dark captures of the model and effort pickers
/// (owner, 2026-11-15): every state of the two capsules, the marble veins
/// each standing holds, the new-session sheet and the task form. Attachments are
/// exported from the result bundle.
@MainActor
final class LAAModelEffortSnapshotTests: XCTestCase {
    private let options = LAAWorkSessionOptions(profiles: [
        .init(id: "opus-high", label: "Claude Opus 5.5", provider: "claude", model: "claude-opus-5-5", effort: "high", fast: true),
        .init(id: "opus-xhigh", label: "Claude Opus 5.5", provider: "claude", model: "claude-opus-5-5", effort: "xhigh", fast: true),
        .init(id: "mythos-high", label: "Claude Mythos 5.2", provider: "claude", model: "claude-mythos-5-2", effort: "high", fast: false),
        .init(id: "astra-max", label: "GPT-6 Astra", provider: "codex", model: "gpt-6.2-astra", effort: "max", fast: true),
        .init(id: "dsh-high", label: "DeepSeek V4.1 Flash", provider: "dsh", model: "deepseek-v4.1-flash", effort: "high", fast: false),
    ], defaultProfile: "opus-high", defaultMode: "bypass")

    func testPickerStatesLightAndDark() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            try capture(gallery, style: style, settle: 1.6, name: "pickers-states-\(style == .dark ? "dark" : "light")")
        }
    }

    /// The one movement, held at moments 0 to 420 ms (owner, 2026-11-15): the
    /// veins spread from the leading end with the light riding the front.
    /// Two blocks, so every capsule fits the 440 pt width.
    func testCeremonyMomentsLightAndDark() throws {
        let moments: [Double] = [0, 0.07, 0.14, 0.21, 0.28, 0.35, 0.42]
        func block(@ViewBuilder _ capsules: @escaping (Double) -> some View) -> some View {
            VStack(alignment: .leading, spacing: LAASpacing.x3) {
                ForEach(moments, id: \.self) { t in
                    HStack(spacing: LAASpacing.x2) {
                        Text(verbatim: "\(Int((t * 1000).rounded()))").font(.caption.monospacedDigit())
                            .foregroundStyle(LAAColor.secondaryText).frame(width: 28, alignment: .trailing)
                        capsules(t)
                    }
                }
            }
        }
        let strip = VStack(alignment: .leading, spacing: LAASpacing.x6) {
            block { t in
                LAAModelCapsule(model: "claude-mythos-5-2", provider: "claude").face(elapsed: t).fixedSize()
                LAAEffortCapsule(effort: "max").capsule(elapsed: t)
            }
            block { t in
                LAAEffortCapsule(effort: "xhigh").capsule(elapsed: t)
                LAAEffortCapsule(effort: "high").capsule(elapsed: t)
                LAAEffortCapsule(effort: "low").capsule(elapsed: t)
            }
        }
        .padding(LAASpacing.horizontal)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(LAAColor.background.ignoresSafeArea())
        for style in [UIUserInterfaceStyle.light, .dark] {
            try capture(strip, style: style, name: "pickers-ceremony-\(style == .dark ? "dark" : "light")")
        }
    }

    /// The same movement frame by frame at 30 a second, on the real glass, for
    /// a short recording put together from the attachments: each model
    /// standing and each effort, then their finishes at rest.
    func testCeremonyFramesLightAndDark() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            for frame in 0...18 {
                let t = Double(frame) / 30
                let board = VStack(alignment: .leading, spacing: LAASpacing.x4) {
                    HStack(spacing: LAASpacing.x2) {
                        LAAModelCapsule(model: "claude-mythos-5-2", provider: "claude").face(elapsed: t).fixedSize()
                        LAAEffortCapsule(effort: "max").capsule(elapsed: t)
                    }
                    HStack(spacing: LAASpacing.x2) {
                        LAAModelCapsule(model: "gemini-4-neon", provider: "antigravity").face(elapsed: t).fixedSize()
                        LAAEffortCapsule(effort: "xhigh").capsule(elapsed: t)
                    }
                    HStack(spacing: LAASpacing.x2) {
                        LAAModelCapsule(model: "gpt-6.2-sol", provider: "codex").face(elapsed: t).fixedSize()
                        LAAEffortCapsule(effort: "high").capsule(elapsed: t)
                    }
                    HStack(spacing: LAASpacing.x2) {
                        LAAModelCapsule(model: #"["opencode-go","deepseek-v4.1-flash"]"#, provider: "dsh").face(elapsed: t).fixedSize()
                        LAAEffortCapsule(effort: "medium").capsule(elapsed: t)
                        LAAEffortCapsule(effort: "low").capsule(elapsed: t)
                    }
                }
                .padding(LAASpacing.horizontal)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(LAAColor.background.ignoresSafeArea())
                try capture(board, style: style, settle: 0.25,
                            name: String(format: "ceremony-frame-%@-%02d", style == .dark ? "dark" : "light", frame))
            }
        }
    }

    /// The slow light along the veins, 24 held positions across the capsule,
    /// for the recording and the strip: each step from plain to crystal.
    func testVeinFramesLightAndDark() throws {
        let rows: [(String, String, String)] = [
            ("claude-mythos-5-2", "claude", "ultracode"), ("gpt-6.2-astra", "codex", "max"),
            ("gemini-4-neon", "antigravity", "xhigh"), ("claude-opus-5-5", "claude", "high"),
        ]
        for style in [UIUserInterfaceStyle.light, .dark] {
            for frame in 0..<24 {
                let light = LAAMarble.lightFrom + (LAAMarble.lightTo - LAAMarble.lightFrom) * Double(frame) / 23
                let board = VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: LAASpacing.x2) {
                            LAAModelCapsule(model: row.0, provider: row.1).face(elapsed: nil, light: light).fixedSize()
                            LAAEffortCapsule(effort: row.2).capsule(elapsed: nil, light: light)
                        }
                        .frame(height: 48, alignment: .leading)
                    }
                }
                .padding(.top, 24).padding(.horizontal, LAASpacing.horizontal)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(LAAColor.background.ignoresSafeArea())
                try capture(board, style: style, settle: 0.15, scale: 3,
                            name: String(format: "veins-%@-%02d", style == .dark ? "dark" : "light", frame))
            }
        }
    }

    /// Every effort on each provider's model (owner, 2026-11-14: Mythos, Opus,
    /// GPT and DeepSeek at each effort), then the other faces at High.
    func testEveryModelAndEffortLightAndDark() throws {
        let models: [(String, String)] = [("claude-mythos-5-2", "claude"), ("claude-opus-5-5", "claude"),
                                          ("gpt-6.2-sol", "codex"), (#"["opencode-go","deepseek-v4.1-flash"]"#, "dsh")]
        let efforts = ["low", "medium", "high", "xhigh", "max"]
        let others: [(String, String)] = [("gpt-6.2-astra", "codex"), ("claude-sonnet-5-5", "claude"),
                                          ("gpt-6.1-terra", "codex"), ("claude-haiku-5-5", "claude"),
                                          ("gemini-4-neon", "antigravity"), ("gemini-4-hydrogen", "antigravity"),
                                          ("openai-api:gpt-6.2-sol", "hermes-openai-api"), ("anthropic:claude-opus-5-5", "hermes-claude-api")]
        func page(_ rows: [(String, String, String)]) -> some View {
            VStack(alignment: .leading, spacing: LAASpacing.x2) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in self.pickers(row.0, row.1, row.2) }
            }
            .padding(LAASpacing.horizontal)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(LAAColor.background.ignoresSafeArea())
        }
        let grid = models.flatMap { model in efforts.map { (model.0, model.1, $0) } }
        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            try capture(page(grid), style: style, settle: 1.6, name: "pickers-grid-\(suffix)")
            try capture(page(others.map { ($0.0, $0.1, "high") }), style: style, settle: 1.6, name: "pickers-others-\(suffix)")
        }
    }

    // MARK: Before and after a choice, for comparing one version with another

    /// The four models the owner compares, and every effort including Ultra Code.
    private static let compareModels: [(model: String, provider: String, slug: String)] = [
        ("claude-mythos-5-2", "claude", "mythos"), ("claude-opus-5-5", "claude", "opus"),
        ("gpt-6.2-sol", "codex", "gpt"), (#"["opencode-go","deepseek-v4.1-flash"]"#, "dsh", "dsh"),
        ("gpt-6.2-astra", "codex", "astra"),
        ("gemini-4-neon", "antigravity", "neon"), ("gemini-4-hydrogen", "antigravity", "hydrogen"),
    ]
    private static let compareEfforts = ["low", "medium", "high", "xhigh", "max", "ultracode"]
    /// What the capsules showed before the choice: the house default, or one
    /// step down when the default itself is the choice.
    private static func previous(_ model: String, _ effort: String) -> (String, String, String) {
        model == "claude-opus-5-5" && effort == "high"
            ? ("claude-opus-5-5", "claude", "medium") : ("claude-opus-5-5", "claude", "high")
    }

    /// One pair of capsules for a target, `phase` "before" (the previous value
    /// at rest), "moment" (`fraction` of each moving capsule's own movement)
    /// or "after" (at rest). Only a capsule whose value changed moves.
    @ViewBuilder
    private func comparePair(_ model: String, _ provider: String, _ effort: String,
                             phase: String, fraction: Double) -> some View {
        let before = Self.previous(model, effort)
        let shown = phase == "before" ? before : (model, provider, effort)
        let modelMoves = phase == "moment" && before.0 != model
        let effortMoves = phase == "moment" && before.2 != effort
        HStack(spacing: LAASpacing.x2) {
            LAAModelCapsule(model: shown.0, provider: shown.1)
                .face(elapsed: modelMoves ? fraction * LAACeremony.duration(rank: LAAModelRank.of(model)) : nil)
                .fixedSize()
            LAAEffortCapsule(effort: shown.2)
                .capsule(elapsed: effortMoves ? fraction * LAACeremony.duration(effort: effort) : nil)
        }
        .frame(height: 48, alignment: .leading)
    }

    /// A 440 pt page per model, scheme and phase: six rows of 48 pt from
    /// y = 24, one per effort, so the boards can be cut and set side by side.
    func testCompareBoardsLightAndDark() throws {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            for entry in Self.compareModels {
                for phase in ["before", "moment", "after"] {
                    let page = VStack(alignment: .leading, spacing: 0) {
                        ForEach(Self.compareEfforts, id: \.self) { effort in
                            self.comparePair(entry.model, entry.provider, effort, phase: phase, fraction: 0.45)
                        }
                    }
                    .padding(.top, 24).padding(.horizontal, LAASpacing.horizontal)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(LAAColor.background.ignoresSafeArea())
                    try capture(page, style: style, settle: 0.6, scale: 2, name: "compare-\(suffix)-\(entry.slug)-\(phase)")
                }
            }
        }
    }

    /// The movement at 120 frames a second from the moment the value arrives
    /// to 500 ms, after the previous values at rest: frame "pre", then 000 to
    /// 060. Five choices: Mythos Max, Opus XHigh, GPT Medium, DeepSeek Low,
    /// Mythos Ultra Code.
    func testCompareMotionFramesLightAndDark() throws {
        let rows: [(String, String, String)] = [
            ("claude-mythos-5-2", "claude", "max"), ("claude-opus-5-5", "claude", "xhigh"),
            ("gpt-6.2-sol", "codex", "medium"), (#"["opencode-go","deepseek-v4.1-flash"]"#, "dsh", "low"),
            ("claude-mythos-5-2", "claude", "ultracode"),
        ]
        func board(phase: String, seconds: Double) -> some View {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    self.motionPair(row.0, row.1, row.2, phase: phase, seconds: seconds)
                }
            }
            .padding(.top, 24).padding(.horizontal, LAASpacing.horizontal)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(LAAColor.background.ignoresSafeArea())
        }
        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            try capture(board(phase: "before", seconds: 0), style: style, settle: 0.4, scale: 2, name: "motion-\(suffix)-pre")
            for frame in 0...60 {
                try capture(board(phase: "moment", seconds: Double(frame) / 120), style: style, settle: 0.15, scale: 2,
                            name: String(format: "motion-%@-%03d", suffix, frame))
            }
        }
    }

    @ViewBuilder
    private func motionPair(_ model: String, _ provider: String, _ effort: String,
                            phase: String, seconds: Double) -> some View {
        let before = Self.previous(model, effort)
        let shown = phase == "before" ? before : (model, provider, effort)
        let moving = phase == "moment"
        HStack(spacing: LAASpacing.x2) {
            LAAModelCapsule(model: shown.0, provider: shown.1)
                .face(elapsed: moving && before.0 != model ? seconds : nil)
                .fixedSize()
            LAAEffortCapsule(effort: shown.2)
                .capsule(elapsed: moving && before.2 != effort ? seconds : nil)
        }
        .frame(height: 48, alignment: .leading)
    }

    func testLauncherAndTaskFormLightAndDark() throws {
        UserDefaults.standard.removeObject(forKey: LAAWorkModelPreferences.lastKey)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            try capture(LAAWorkSessionLauncher(projects: [], options: options,
                                               drafts: LAAWorkDrafts.makeStore(fileURL: tempFile())) { _ in },
                        style: style, name: "pickers-launcher-\(suffix)")
            try capture(LAALinearTaskEditor(id: "new", task: nil, busy: false, failure: .constant(nil), options: options) { _ in },
                        style: style, name: "pickers-task-\(suffix)")
        }
    }

    /// New Session's pinned Liquid Glass Start (owner, 2026-12-10) in each
    /// state: ready, not ready, starting, and a refused start with its reason.
    func testLauncherStartBarStatesLightAndDark() throws {
        let board = VStack(spacing: LAASpacing.x5) {
            LAAWorkLaunchStartBar(error: nil, phase: nil, enabled: true) {}
            LAAWorkLaunchStartBar(error: nil, phase: nil, enabled: false) {}
            LAAWorkLaunchStartBar(error: nil, phase: .submitting, enabled: false) {}
            LAAWorkLaunchStartBar(error: "利用枠を使い切っています。別のモデルを選んでください。", phase: nil, enabled: true) {}
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LAAColor.background.ignoresSafeArea())
        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            try capture(board, style: style, name: "launcher-start-bar-\(suffix)")
        }
    }

    /// The new-session sheet with an unconfirmed launch on top (owner, 2026-12-07):
    /// the card offers 「破棄」 beside the retry. The fixture Bridge address is a
    /// closed local port, so the sheet-open lookup fails and the card stays.
    func testLauncherUnconfirmedLaunchCardLightAndDark() throws {
        UserDefaults.standard.removeObject(forKey: LAAWorkModelPreferences.lastKey)
        let credentials = LAABridgeCredentials(baseURL: URL(string: "http://127.0.0.1:9")!, deviceID: "dev-snapshot", token: "fixture")
        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            let drafts = ComposerDraftStore(capacity: .max)
            let key = LAAWorkDrafts.key(deviceID: "dev-snapshot", target: "launch-session")
            let body = Data(#"{"requestId":"req-snapshot","profile":"opus-high","prompt":"無検閲でどれくらいできるかのテストです。","projectId":"prj_000000000000","mode":"bypass","fast":false}"#.utf8)
            let item = try XCTUnwrap(LAAWorkDrafts.reserve(drafts, key: key, text: "無検閲でどれくらいできるかのテストです。", body: body,
                                                           idempotency: LAABridgeIdempotencyKey(), independentLaunch: true))
            drafts.markSubmissionUnknown(item.id)
            try capture(LAAWorkSessionLauncher(projects: [], options: options, drafts: drafts) { _ in },
                        style: style, bridge: LAABridgeSession(credentialsForTesting: credentials),
                        name: "launcher-unconfirmed-\(suffix)")
        }
    }

    /// The harness's mark leads the model capsule (D-21 E3): every harness
    /// beside a model it runs, DSH's Orchestrator on purple, and the
    /// new-session sheet on the live options' shape (codex on Pi).
    func testHarnessCapsulesLightAndDark() throws {
        func harnessed(_ harness: String, _ model: String, _ provider: String, _ effort: String) -> some View {
            LAAModelEffortPickers(harness: LAAHarness.work(harness), model: model, provider: provider, effort: effort,
                                  identifier: "snapshot") { EmptyView() } effortMenu: { EmptyView() }
        }
        let board = VStack(alignment: .leading, spacing: LAASpacing.x5) {
            row("Claude Code", harnessed("claude", "claude-opus-5-5", "claude", "high"))
            row("Claude Code · Mythos", harnessed("claude", "claude-mythos-5-2", "claude", "max"))
            row("Pi", harnessed("pi", "gpt-6.2-sol", "codex", "high"))
            row("Codex（Fast）", harnessed("codex", "gpt-6.2-astra", "codex", "xhigh"))
            row("DSH Orchestrator", harnessed("dsh-orchestrator", #"["opencode-go","deepseek-v4.1-flash"]"#, "dsh", "high"))
            row("DSH Worker", harnessed("dsh-worker", #"["opencode-go","deepseek-v4.1-flash"]"#, "dsh", "high"))
            row("Antigravity", harnessed("antigravity", "gemini-4-neon", "antigravity", "high"))
            row("Hermes", harnessed("hermes-openai-api", "gpt-6.2-sol", "codex", "high"))
            row("Echo（試験レーン）", harnessed("echo", "echo", "echo", "high"))
        }
        .padding(LAASpacing.horizontal)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(LAAColor.background.ignoresSafeArea())
        let live = LAAWorkSessionOptions(profiles: [
            .init(id: "opus-high", label: "Claude Opus 5.5", provider: "claude", model: "claude-opus-5-5", effort: "high", fast: true, harness: "claude"),
            .init(id: "sol-high", label: "GPT-6.2 Sol", provider: "codex", model: "gpt-6.2-sol", effort: "high", fast: true,
                  harness: "pi", fastHarness: "codex"),
            .init(id: "dsh-high", label: "DeepSeek V4.1 Flash", provider: "dsh", model: "deepseek-v4.1-flash", effort: "high", fast: false, harness: "dsh"),
            .init(id: "neon-high", label: "Gemini 4 Neon", provider: "antigravity", model: "gemini-4-neon", effort: "high", fast: false,
                  harness: "antigravity"),
        ], defaultProfile: "opus-high", defaultMode: "bypass")
        UserDefaults.standard.removeObject(forKey: LAAWorkModelPreferences.lastKey)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            try capture(board, style: style, settle: 1.2, name: "harness-capsules-\(suffix)")
            try capture(LAAWorkSessionLauncher(projects: [], options: live,
                                               drafts: LAAWorkDrafts.makeStore(fileURL: tempFile())) { _ in },
                        style: style, name: "harness-launcher-\(suffix)")
        }
    }

    /// 2026-12-05: Model pickers (Session + Chat) with two-tier local/Colab Pi models
    /// + bottom collapsed/expanded `On Hold` disclosure, and redesigned New Session
    /// form compared against New Project editor in Light and Dark modes (iPhone + Mac).
    func testOnHoldPickersAndRedesignedNewSessionLightAndDark() throws {
        let fullOptions = LAAWorkSessionOptions(profiles: [
            .init(id: "opus-medium", label: "Claude Opus 5.5", provider: "claude", model: "claude-opus-5-5", effort: "medium", fast: true, harness: "claude", billing: "Claude 定額"),
            .init(id: "neon-high", label: "Gemini 4 Neon", provider: "antigravity", model: "gemini-4-neon", effort: "high", fast: false, harness: "antigravity", billing: "Pro優先 → Ultra · 開始時固定"),
            .init(id: "pi-local-medium", label: "Qwen 3.5 4B (Mac mini)", provider: "pi-local", model: "qwen3.5:4b", effort: "medium", fast: false, harness: "pi-local", manual: true, billing: "Mac mini ローカル · Pi（私的データ可・従量0）"),
            .init(id: "pi-colab-llm-medium", label: "Gemma 4 26B-A4B (Colab L4)", provider: "pi-colab-llm", model: "laa-colab-open-llm", effort: "medium", fast: false, harness: "pi-colab-llm", manual: true, billing: "Colab L4 · Pi（公開データ専用・無検閲）", nonConfidential: true, uncensored: true),
            .init(id: "pi-colab-qwen4-medium", label: "Qwen 4 35B-A3B (Colab A100)", provider: "pi-colab-llm", model: "laa-colab-open-llm-qwen4", effort: "medium", fast: false, harness: "pi-colab-llm", manual: true, billing: "Colab A100 · Pi（公開データ専用・無検閲）", nonConfidential: true, uncensored: true),
            .init(id: "pi-colab-qwen4-std-medium", label: "Qwen 4 35B-A3B (Colab A100)", provider: "pi-colab-llm", model: "laa-colab-open-llm-qwen4-std", effort: "medium", fast: false, harness: "pi-colab-llm", manual: true, billing: "Colab A100 · Pi（公開データ専用・通常）", nonConfidential: true, uncensored: false),
            .init(id: "pi-sol-high", label: "GPT-6.2 Sol", provider: "pi", model: "gpt-6.2-sol", effort: "high", fast: false, harness: "pi", manual: true, billing: "ChatGPT 定額 · Pi", onHold: true),
            .init(id: "pi-minimax-m4-high", label: "MiniMax M4", provider: "pi-opencode-go", model: "minimax-m4", effort: "high", fast: false, harness: "pi-opencode-go", manual: true, billing: "OpenCode Go 定額 · Pi（手動・非機密専用）", nonConfidential: true, onHold: true),
            .init(id: "pi-kimi-abliterated-high", label: "Kimi K3.1 Pro Abliterated", provider: "pi-refuseless", model: "kimi-k3.1-pro-abliterated", effort: "high", fast: false, harness: "pi-refuseless", manual: true, billing: "Refuseless 従量 · Pi（Abliterated）", onHold: true),
        ], defaultProfile: "opus-medium", defaultMode: "bypass")

        let sessionModels = LAAWorkModelSelection.models(fullOptions)
        let sessionGroups = LAAWorkModelSelection.harnesses(sessionModels)
        let currentModel = LAAWorkModelSelection.model(of: "opus-medium", in: fullOptions)
        let currentGroup = LAAWorkModelSelection.group(of: "opus-medium", fast: false, in: sessionGroups)
        let sessionSnapshot = LAAWorkModelSelection.pickerSnapshot(
            groups: sessionGroups,
            current: currentGroup,
            chosen: currentModel,
            identifier: "snapshot.session"
        ) { _, _ in }

        let chatChoices: [LAAChatModelCatalog.Choice] = [
            .init(model: "claude-opus-5-5[1m]", provider: "claude-subscription-directsdk-experimental", providerName: "Claude", label: "Opus 5.5", reasoning: true, current: true, billing: "Claude 定額"),
            .init(model: "gemini-4-neon", provider: "laa-agy", providerName: "Gemini", label: "Gemini 4 Neon", reasoning: true, current: false, billing: "Pro優先 → Ultra · 開始時固定"),
            .init(model: "qwen3.5:4b", provider: "laa-pi", providerName: "Pi", label: "Qwen 3.5 4B (Mac mini)", reasoning: true, current: false, billing: "Mac mini ローカル · Pi（私的データ可・従量0）"),
            .init(model: "laa-colab-open-llm", provider: "laa-pi", providerName: "Pi", label: "Gemma 4 26B-A4B Abliterated", reasoning: true, current: false, billing: "Colab L4 · Pi（公開データ専用・無検閲）", uncensored: true, nonConfidential: true),
            .init(model: "laa-colab-open-llm-qwen4", provider: "laa-pi", providerName: "Pi", label: "Qwen 4 35B-A3B Uncensored", reasoning: true, current: false, billing: "Colab A100 · Pi（公開データ専用・無検閲）", uncensored: true, nonConfidential: true),
            .init(model: "laa-colab-open-llm-qwen4-std", provider: "laa-pi", providerName: "Pi", label: "Qwen 4 35B-A3B", reasoning: true, current: false, billing: "Colab A100 · Pi（公開データ専用・通常）", uncensored: false, nonConfidential: true),
            .init(model: "gpt-6.2-sol", provider: "laa-pi", providerName: "Pi", label: "GPT 6.2 Sol", reasoning: true, current: false, billing: "ChatGPT 定額 · Pi", onHold: true),
            .init(model: "minimax-m4", provider: "laa-pi", providerName: "Pi", label: "MiniMax M4", reasoning: true, current: false, billing: "OpenCode Go 定額 · Pi（手動・非機密専用）", nonConfidential: true, onHold: true),
            .init(model: "kimi-k3.1-pro-abliterated", provider: "laa-pi", providerName: "Pi", label: "Kimi K3.1 Pro Abliterated", reasoning: true, current: false, billing: "Refuseless 従量 · Pi（Abliterated）", onHold: true),
        ]
        let chatSnapshot = LAAChatModelCatalog.pickerSnapshot(
            choices: chatChoices,
            runningHarness: LAAHarness.chat(provider: "claude-subscription-directsdk-experimental"),
            currentChoiceID: "claude-subscription-directsdk-experimental\u{1F}claude-opus-5-5[1m]",
            identifier: "snapshot.chat"
        ) { _ in }

        UserDefaults.standard.removeObject(forKey: LAAWorkModelPreferences.lastKey)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            for expanded in [false, true] {
                let stateTag = expanded ? "expanded" : "collapsed"
                try capture(
                    LAAModelPickerSheet(snapshot: sessionSnapshot, onHoldInitiallyExpanded: expanded) {},
                    style: style, settle: 0.6, scale: 2,
                    size: CGSize(width: 440, height: expanded ? 1180 : 956),
                    name: "picker-session-onhold-\(stateTag)-\(suffix)"
                )
                try capture(
                    LAAModelPickerSheet(snapshot: chatSnapshot, onHoldInitiallyExpanded: expanded) {},
                    style: style, settle: 0.6, scale: 2,
                    size: CGSize(width: 440, height: expanded ? 1180 : 956),
                    name: "picker-chat-onhold-\(stateTag)-\(suffix)"
                )
            }
            try capture(
                LAAWorkSessionLauncher(projects: [], options: fullOptions,
                                       drafts: LAAWorkDrafts.makeStore(fileURL: tempFile())) { _ in },
                style: style, settle: 0.6, scale: 2,
                size: CGSize(width: 440, height: 956),
                name: "new-session-redesigned-iphone-\(suffix)"
            )
            try capture(
                LAAWorkSessionLauncher(projects: [], options: fullOptions,
                                       drafts: LAAWorkDrafts.makeStore(fileURL: tempFile())) { _ in }
                    .environment(\.laaDesktop, true),
                style: style, settle: 0.6, scale: 2,
                size: CGSize(width: 720, height: 820),
                compact: false,
                name: "new-session-redesigned-mac-\(suffix)"
            )
            try capture(
                LAAWorkProjectEditor(project: nil, canEditInstructions: true,
                                     drafts: LAAWorkDrafts.makeStore(fileURL: tempFile())),
                style: style, settle: 0.6, scale: 2,
                size: CGSize(width: 440, height: 956),
                name: "new-project-reference-iphone-\(suffix)"
            )
        }
    }

    private func row(_ title: String, _ pickers: some View) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            Text(verbatim: title).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            pickers
        }
    }

    private func pickers(_ model: String?, _ provider: String?, _ effort: String?, current: Bool = true,
                         attention: Bool = false, changing: Bool = false) -> some View {
        LAAModelEffortPickers(model: model, provider: provider, effort: effort, current: current,
                              attention: attention, changingEffort: changing, identifier: "snapshot") {
            EmptyView()
        } effortMenu: { EmptyView() }
    }

    private var gallery: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LAASpacing.x5) {
                // Standing is light in the glass; menu rows have no ring ornaments.
                row("Mythos · Max（crystal・crystal）", pickers("claude-mythos-5-2", "claude", "max"))
                row("Neon · XHigh（polished・polished）", pickers("gemini-4-neon", "antigravity", "xhigh"))
                row("Opus · High（脈なし）", pickers("claude-opus-5-5", "claude", "high"))
                row("Astra · Ultra Code", pickers("gpt-6.2-astra", "codex", "ultracode"))
                row("Sol · Medium", pickers("gpt-6.2-sol", "codex", "medium"))
                row("DeepSeek · Low（脈なし）", pickers(#"["opencode-go","deepseek-v4.1-flash"]"#, "dsh", "low"))
                row("不明 · 不明", pickers(nil, nil, nil))
                row("前回値（plain）", pickers("gemini-4-neon", "antigravity", "xhigh", current: false))
                row("依頼と実行の不一致・変更中", pickers("claude-opus-4-8", "claude", "high", attention: true, changing: true))
                row("狭い行（名前は切らず、推論を次の行へ）", HStack(spacing: LAASpacing.x2) {
                    LAAGlassActionButton(systemImage: "photo", label: "写真", role: .neutral) {}
                    pickers("claude-mythos-5-2", "claude", "xhigh")
                    Spacer(minLength: 0)
                }.frame(width: 250, alignment: .leading))
                row("静止（Reduce Motion・低電力）", HStack(spacing: LAASpacing.x2) {
                    LAAModelCapsule(model: "claude-mythos-5-2", provider: "claude").face(elapsed: nil, light: nil).fixedSize()
                    LAAEffortCapsule(effort: "max").capsule(elapsed: nil, light: nil)
                })
            }
            .padding(LAASpacing.horizontal)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(LAAColor.background.ignoresSafeArea())
    }

    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("laa-picker-snapshot-\(UUID().uuidString).json")
    }

    private func capture<V: View>(_ view: V, style: UIUserInterfaceStyle, settle: TimeInterval = 0.8, scale: CGFloat = 1,
                                  size: CGSize = CGSize(width: 440, height: 956), compact: Bool = true,
                                  bridge: LAABridgeSession? = nil,
                                  name: String) throws {
        let bridge = bridge ?? LAABridgeSession(statusForTesting: .paired)
        let screen = view.environmentObject(bridge)
            .environment(\.locale, Locale(identifier: "ja_JP"))
            .preferredColorScheme(style == .dark ? .dark : .light)
        let host = UIHostingController(rootView: screen)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        if compact {
            window.traitOverrides.horizontalSizeClass = .compact
            window.traitOverrides.verticalSizeClass = .regular
        } else {
            window.traitOverrides.horizontalSizeClass = .regular
            window.traitOverrides.verticalSizeClass = .regular
        }
        window.traitOverrides.userInterfaceStyle = style
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(settle))
        let format = UIGraphicsImageRendererFormat(); format.scale = scale; format.opaque = true
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        XCTAssertEqual(image.cgImage?.width, Int(size.width * scale))
        XCTAssertEqual(image.cgImage?.height, Int(size.height * scale))
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["LAA_CAPTURE_DIR"], !dir.isEmpty,
           let png = image.pngData() {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }
}
#endif
