#if LAA_BUILD
import LAAKit
import SwiftUI

/// The model and its effort as two Liquid Glass capsules side by side, each
/// opening its own menu: the harness's mark, the model's name and chevron;
/// then the effort's name and chevron (owner, 2026-11-12: one control for
/// both was one too few). Every place a model is chosen uses it (Chat's
/// composer, a Work session, the new-session sheet, a project's default, the
/// task form, an employee chat), so they read and press alike.
///
/// The harness is no capsule of its own (D-21 E, owner 2026-11-27): the
/// model's menu holds one section per harness, headed by its mark and name,
/// the running harness first, and the model capsule wears the harness's mark
/// in place of the maker's face. A model with one effort (Opus, Sol) shows
/// the effort as a value without a menu.
///
/// The model's name is always whole, beginning with its maker ("Claude Opus
/// 5.5"), never cut or "…" (owner, 2026-11-14): when the row is too narrow
/// the effort moves to the next line (LAAWrapRow). A strong selection holds
/// 「大理石の脈」 inside the glass: the model's colour, marble veins and a slow
/// light, by step (LAASelectionStep, values from tokens.json appSelection).
/// An applied change spreads the veins once from the leading end. Unknown
/// and stale values stay plain.
///
///     LAAModelEffortPickers(harness: .work("claude"), model: "claude-opus-5-5", provider: "claude",
///                           effort: "xhigh", identifier: "work.session") { sections } effortMenu: { effortRows }
///
/// The menus always open, even when nothing can be chosen: the caller puts
/// the reason in a disabled row (owner, 2026-11-11). Identifiers are
/// `<identifier>.model` and `<identifier>.effort`; VoiceOver reads the
/// harness with the model ("DSH Orchestrator, DeepSeek V4.1 Flash").
struct LAAModelEffortPickers<ModelMenu: View, EffortMenu: View>: View {
    /// The harness the conversation runs on; its mark leads the model capsule.
    var harness: LAAHarness? = nil
    /// The wire id ("claude-fable-5-2") or a display name ("Fable 5.2").
    let model: String?
    /// The provider id ("claude", "codex", "dsh").
    let provider: String?
    /// The applied effort's wire value ("high", "xhigh", "max").
    let effort: String?
    /// A name to show instead of the one read from `model` (a model table's label).
    var name: String? = nil
    /// False when the values are the last confirmed ones, not the current
    /// setting: the finish and movement are withheld while the names stay clean.
    var current = true
    /// A plum ▲ before the model's name: what runs differs from what was asked for.
    var attention = false
    /// On while a change this control asked for is being applied: 「変更中」
    /// shows, and the value that arrives next (or within a moment after)
    /// moves the capsule once. Pass the applied values, not the chosen ones.
    var changingModel = false
    var changingEffort = false
    /// The model offers this effort alone (D-21 E6: Opus and Sol): the value
    /// shows without a chevron or menu.
    var effortFixed = false
    /// "work.session" → "work.session.model" and "work.session.effort".
    let identifier: String
    /// Added to the model's spoken value ("、依頼 Fable 5.2").
    var modelValueSuffix: String? = nil
    var modelHint: String = "Change Model"
    var effortHint: String = "Change Effort"
    /// Shown for a value not known yet in place of 不明: 確認中… while it is
    /// being read, 未確認 when it can't be (D-25). Nil keeps 不明.
    var placeholder: String? = nil
    /// What the menus list, as a value. Given, the capsules and their menus are
    /// rebuilt only when it or a shown value changes: a screen that re-reads
    /// every few seconds (a running session, Chat) otherwise rebuilt an open
    /// menu and threw its scroll back to the top (owner, 2026-12-01).
    var menuKey: String? = nil
    var expandHitTargets: Bool = false
    var modelMenu: () -> ModelMenu
    var effortMenu: () -> EffortMenu
    var sheetBuilder: LAAModelPickerSnapshot.Builder?
    @State private var frozenSnapshot: LAAModelPickerSnapshot?

    private init(harness: LAAHarness?,
                 model: String?, provider: String?, effort: String?, name: String?, current: Bool,
                 attention: Bool, changingModel: Bool, changingEffort: Bool,
                 effortFixed: Bool, identifier: String,
                 modelValueSuffix: String?, modelHint: String, effortHint: String,
                 placeholder: String?, menuKey: String?, expandHitTargets: Bool,
                 sheetBuilder: LAAModelPickerSnapshot.Builder?,
                 @ViewBuilder modelMenu: @escaping () -> ModelMenu,
                 @ViewBuilder effortMenu: @escaping () -> EffortMenu) {
        self.harness = harness
        self.model = model; self.provider = provider; self.effort = effort; self.name = name; self.current = current
        self.attention = attention; self.changingModel = changingModel; self.changingEffort = changingEffort
        self.effortFixed = effortFixed
        self.identifier = identifier; self.modelValueSuffix = modelValueSuffix
        self.modelHint = modelHint; self.effortHint = effortHint; self.placeholder = placeholder
        self.menuKey = menuKey
        self.expandHitTargets = expandHitTargets
        self.sheetBuilder = sheetBuilder
        self.modelMenu = modelMenu; self.effortMenu = effortMenu
    }

    init(harness: LAAHarness? = nil,
         model: String?, provider: String?, effort: String?, name: String? = nil, current: Bool = true,
         attention: Bool = false, changingModel: Bool = false, changingEffort: Bool = false,
         effortFixed: Bool = false, identifier: String,
         modelValueSuffix: String? = nil, modelHint: String = "Change Model", effortHint: String = "Change Effort",
         placeholder: String? = nil, menuKey: String? = nil, expandHitTargets: Bool = false,
         @ViewBuilder modelMenu: @escaping () -> ModelMenu,
         @ViewBuilder effortMenu: @escaping () -> EffortMenu) {
        self.init(harness: harness, model: model, provider: provider, effort: effort, name: name, current: current,
                  attention: attention, changingModel: changingModel, changingEffort: changingEffort,
                  effortFixed: effortFixed, identifier: identifier, modelValueSuffix: modelValueSuffix,
                  modelHint: modelHint, effortHint: effortHint, placeholder: placeholder, menuKey: menuKey,
                  expandHitTargets: expandHitTargets,
                  sheetBuilder: nil, modelMenu: modelMenu, effortMenu: effortMenu)
    }

    private var modelText: String {
        LAAModelCapsule.text(model: model, provider: provider, name: name, current: current, placeholder: placeholder)
    }
    private var effortText: String { LAAEffortCapsule.text(effort: effort, current: current, placeholder: placeholder) }
    private var spokenModel: String { (harness.map { $0.name + ", " } ?? "") + modelText + (modelValueSuffix ?? "") }

    private var stableKey: String? {
        menuKey.map { key in
            [key, model ?? "", provider ?? "", effort ?? "", name ?? "", harness?.id ?? "",
             "\(current)\(attention)\(changingModel)\(changingEffort)\(effortFixed)",
             placeholder ?? "", modelValueSuffix ?? "", modelHint, effortHint].joined(separator: "\u{1F}")
        }
    }

    var body: some View {
        LAAStableContent(key: stableKey) { row }
            .equatable()
            .sheet(item: $frozenSnapshot) { snapshot in
                LAAModelPickerSheet(snapshot: snapshot) { frozenSnapshot = nil }
            }
    }

    private var expandedHitTarget: CGFloat? {
        // All phone menus need a full target, not only the staff settings opt-in.
        #if targetEnvironment(macCatalyst)
        expandHitTargets ? LAAButtonMetrics.chromeSurfaceHit : nil
        #else
        LAASpacing.minimumTouchTarget
        #endif
    }

    private var row: some View {
        LAAWrapRow(lineSpacing: LAAWrapRow.capsuleLineSpacing) {
            if let sheetBuilder {
                Button {
                    Haptics.selection()
                    frozenSnapshot = sheetBuilder.build()
                } label: {
                    LAAModelCapsule(model: model, provider: provider, name: name, current: current,
                                    attention: attention, changing: changingModel, harness: harness,
                                    placeholder: placeholder)
                        .frame(minWidth: expandedHitTarget, minHeight: expandedHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "Model"))
                .accessibilityValue(Text(verbatim: spokenModel))
                .accessibilityHint(Text(verbatim: modelHint))
                .accessibilityIdentifier(identifier + ".model")
            } else {
                Menu { modelMenu() } label: {
                    LAAModelCapsule(model: model, provider: provider, name: name, current: current,
                                    attention: attention, changing: changingModel, harness: harness,
                                    placeholder: placeholder)
                        .frame(minWidth: expandedHitTarget, minHeight: expandedHitTarget)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "Model"))
                .accessibilityValue(Text(verbatim: spokenModel))
                .accessibilityHint(Text(verbatim: modelHint))
                .accessibilityIdentifier(identifier + ".model")
            }

            if effortFixed {
                LAAEffortCapsule(effort: effort, current: current, changing: changingEffort,
                                 tone: LAAModelRank.of(model).tone, placeholder: placeholder, chevron: false)
                    .fixedSize()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: "Effort"))
                    .accessibilityValue(Text(verbatim: effortText))
                    .accessibilityIdentifier(identifier + ".effort")
            } else {
                Menu { effortMenu() } label: {
                    LAAEffortCapsule(effort: effort, current: current, changing: changingEffort,
                                     tone: LAAModelRank.of(model).tone, placeholder: placeholder)
                        .frame(minWidth: expandedHitTarget, minHeight: expandedHitTarget)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel(Text(verbatim: "Effort"))
                .accessibilityValue(Text(verbatim: effortText))
                .accessibilityHint(Text(verbatim: effortHint))
                .accessibilityIdentifier(identifier + ".effort")
            }
        }
    }
}

/// Re-evaluates its content only when `key` changes; with no key it always
/// does, as a plain view would.
struct LAAStableContent<Content: View>: View, Equatable {
    let key: String?
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.key != nil && lhs.key == rhs.key }
}

extension LAAModelEffortPickers where ModelMenu == EmptyView {
    /// Categorized Model Picker Sheet paired with an Effort menu (zero lag,
    /// immune to background poll resets).
    init(harness: LAAHarness? = nil, model: String?, provider: String?, effort: String?, name: String? = nil,
         current: Bool = true, attention: Bool = false, changingModel: Bool = false, changingEffort: Bool = false,
         effortFixed: Bool = false, identifier: String,
         modelValueSuffix: String? = nil, modelHint: String = "Change Model", effortHint: String = "Change Effort",
         placeholder: String? = nil, menuKey: String? = nil, expandHitTargets: Bool = false,
         sheetBuilder: LAAModelPickerSnapshot.Builder,
         @ViewBuilder effortMenu: @escaping () -> EffortMenu) {
        self.init(harness: harness, model: model, provider: provider, effort: effort, name: name, current: current,
                  attention: attention, changingModel: changingModel, changingEffort: changingEffort,
                  effortFixed: effortFixed, identifier: identifier, modelValueSuffix: modelValueSuffix,
                  modelHint: modelHint, effortHint: effortHint, placeholder: placeholder, menuKey: menuKey,
                  expandHitTargets: expandHitTargets,
                  sheetBuilder: sheetBuilder, modelMenu: { EmptyView() }, effortMenu: effortMenu)
    }
}

extension LAAModelEffortPickers where EffortMenu == EmptyView {
    /// A model whose one effort needs no menu.
    init(harness: LAAHarness? = nil, model: String?, provider: String?, effort: String?, name: String? = nil,
         current: Bool = true, identifier: String, @ViewBuilder modelMenu: @escaping () -> ModelMenu) {
        self.init(harness: harness, model: model, provider: provider, effort: effort, name: name, current: current,
                  effortFixed: true, identifier: identifier, modelMenu: modelMenu, effortMenu: { EmptyView() })
    }
}

/// A harness's heading inside a model menu: its mark and its name (D-21
/// E2), a disabled first row of the harness's section. A menu draws only
/// text and plain images, so the mark is rendered once into an image at its
/// original colours (LAAHarnessMark.menuImage).
struct LAAHarnessHeading: View {
    let harness: LAAHarness
    var suffix: String? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button {} label: {
            Label {
                Text(verbatim: harness.name + (suffix ?? ""))
            } icon: {
                LAAHarnessMark.menuImage(harness, dark: scheme == .dark)
            }
        }
        .disabled(true)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The disabled first row of a menu that says why nothing in it can be
/// chosen, so a tap always answers.
struct LAAMenuReason: View {
    let text: String
    var body: some View {
        Section { Button {} label: { Text(verbatim: text) }.disabled(true) }
    }
}

/// Both capsules share these, so their height, padding, chevron and glass
/// match to the point.
private enum LAAPickerMetrics {
    // Layout height follows the chrome visual circle (36 phone / 28 native Mac,
    // 36.364 in Catalyst's scaled space) so the capsule never outgrows its row.
    static let height: CGFloat = LAAButtonMetrics.chromeIcon.visual
    static let radius: CGFloat = height / 2
    static let chevron = Image(systemName: "chevron.up.chevron.down")

    static func chevronView() -> some View {
        chevron.font(.system(size: 12, weight: .semibold))
            .scaleEffect(10.0 / 12.0)
            .foregroundStyle(LAAColor.secondaryText)
            .accessibilityHidden(true)
    }
}

/// The model capsule: face, ▲ when it differs from the request, the whole
/// name and the chevron.
struct LAAModelCapsule: View {
    let model: String?
    let provider: String?
    var name: String? = nil
    var current = true
    var attention = false
    var changing = false
    /// The harness the model runs on; its mark leads the capsule in place of
    /// the maker's face (D-21 E3). Nil: no mark.
    var harness: LAAHarness? = nil
    private var showsFace: Bool { harness != nil }
    /// In place of 不明 (LAAModelEffortPickers.placeholder).
    var placeholder: String? = nil

    static let unknown = "不明"
    static let checking = "確認中…"
    static let unavailable = "未確認"

    static func text(model: String?, provider: String?, name: String?, current: Bool,
                     placeholder: String? = nil) -> String {
        guard let known = name.map(fullName) ?? displayName(model: model, provider: provider) else {
            if let placeholder { return placeholder }
            return unknown
        }
        return known
    }

    @State private var start: Date?

    private var rank: LAAModelRank { current ? LAAModelRank.of(model) : .none }
    private var shown: String { Self.text(model: model, provider: provider, name: name, current: current, placeholder: placeholder) }
    private var isUncensored: Bool { LAAModelFilter.isUncensored(model: model, provider: provider, harness: harness) }

    var body: some View {
        content(motion: .live(start))
        .laaCeremonyTrigger(value: model, changing: changing,
                            enabled: current && Self.displayName(model: model, provider: provider) != nil,
                            start: $start)
        .task(id: start) {
            guard let started = start else { return }
            try? await Task.sleep(for: .seconds(LAACeremony.duration(rank: rank)))
            if start == started { start = nil }
        }
    }

    /// The capsule held at one moment for a capture: at rest (`elapsed` nil)
    /// or that far into its movement, with the slow light at `light` (0 the
    /// leading end, 1 the trailing; nil: where the still light rests).
    func face(elapsed: Double?, light: Double? = nil) -> some View {
        content(motion: .frozen(elapsed: elapsed, light: light))
    }

    private func content(motion: LAAGlassMotion) -> some View {
        row
            .laaTextStyle(.secondary)
            // The face sits as far from the rim as it is from top and bottom.
            .padding(.leading, showsFace ? (LAAPickerMetrics.height - 22) / 2 : LAASpacing.x3)
            .padding(.trailing, LAASpacing.x3)
            .frame(minHeight: LAAPickerMetrics.height)
            .contentShape(Capsule())
            .laaGlassSelection(step: rank.step, tone: rank.tone, seed: LAAMarble.seed(model), motion: motion,
                               cornerRadius: LAAPickerMetrics.radius)
            .overlay {
                if isUncensored {
                    RoundedRectangle(cornerRadius: LAAPickerMetrics.radius, style: .continuous)
                        .strokeBorder(LAAModelInk.uncensoredBorder, lineWidth: 1)
                }
            }
    }

    private var row: some View {
        // The whole name on one line; only a row narrower than the name
        // itself (never at the phone's width) wraps it at a space, never "…".
        HStack(spacing: 6) {
            if let harness { LAAHarnessMark(harness: harness, size: 22) }
            if changing { Text(verbatim: "変更中").font(.caption).foregroundStyle(LAAColor.text).fixedSize() }
            if attention {
                // ▲ is the house mark for "check this".
                Image(systemName: "triangle.fill")
                    .font(.system(size: 12, weight: .bold))
                    .scaleEffect(7.0 / 12.0)
                    .foregroundStyle(LAAColor.attention)
                    .accessibilityHidden(true)
            }
            Text(verbatim: shown)
                .foregroundStyle(isUncensored ? LAAModelInk.uncensoredAccent : LAAColor.text)
                .fontWeight(.semibold)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            LAAPickerMetrics.chevronView()
        }
    }

    private static let apiDisplayProviders: Set<String> = [
        "pi-openai-api", "pi-gemini-api", "pi-claude-api",
    ]

    static func withAPISuffix(_ name: String, provider: String?) -> String {
        let cleanProvider = (provider ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "custom:", with: "")
        guard apiDisplayProviders.contains(cleanProvider),
              !name.hasSuffix("(API)"), !name.hasSuffix("（API）") else { return name }
        return name + " (API)"
    }

    /// The capsule's name from a wire id, whole and beginning with its maker:
    /// "claude-opus-4-8" → "Claude Opus 4.8", "gpt-6.1-sol" → "GPT 6.1 Sol";
    /// a name already written for people is kept. Nil when nothing readable
    /// is there.
    static func displayName(model: String?, provider: String?) -> String? {
        guard let raw = model?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        guard let base = readableName(raw).map(fullName) ?? LAAModelFace.face(model: raw, provider: provider).providerName else {
            return nil
        }
        return withAPISuffix(base, provider: provider)
    }

    /// A Claude model's short name with its maker in front ("Opus 5.5" →
    /// "Claude Opus 5.5"); any other name as it is ("GPT 6 Astra").
    static func fullName(_ name: String) -> String {
        guard let first = name.split(separator: " ").first,
              ["Opus", "Sonnet", "Haiku", "Fable", "Mythos"].contains(String(first)) else { return name }
        return "Claude " + name
    }

    /// The short name read from the id itself (a menu row under its
    /// provider's heading), without falling back to the provider's: nil for
    /// an id it cannot read ("laa-monet-local").
    static func readableName(_ value: String) -> String? {
        var raw = value.trimmingCharacters(in: .whitespaces)
        guard !raw.isEmpty else { return nil }
        // Explicit Pi metered API route prefixes distinguish API twins from subscription routes
        // on laa-pi (owner 2026-12-20: e.g. `pi-openai-api/gpt-6.3-astra` -> `GPT 6.3 Astra (API)`).
        for apiPrefix in ["pi-openai-api/", "pi-gemini-api/", "pi-claude-api/"] where raw.lowercased().hasPrefix(apiPrefix) {
            let inner = String(raw.dropFirst(apiPrefix.count))
            guard let base = readableName(inner) else { return nil }
            return base.hasSuffix("(API)") || base.hasSuffix("（API）") ? base : base + " (API)"
        }
        // A routed id: ["opencode-go","deepseek-v4.1-flash"].
        if let data = raw.data(using: .utf8), let route = try? JSONDecoder().decode([String].self, from: data),
           let last = route.last { raw = last }
        // A paid API route names its route before the id: "openai-api:gpt-5.5", "anthropic:claude-opus-5-5".
        for route in ["openai-api:", "openai:", "anthropic:", "google:", "gemini:"] where raw.lowercased().hasPrefix(route) {
            raw = String(raw.dropFirst(route.count))
        }
        if raw.hasPrefix("Claude ") { raw = String(raw.dropFirst("Claude ".count)) }
        // The 1M-context route of the same model: "claude-opus-5-5[1m]".
        if raw.hasSuffix("[1m]") { raw = String(raw.dropLast("[1m]".count)) }
        let lower = raw.lowercased()
        if let parsed = parseClaudeWireID(lower) {
            return parsed
        }
        if let parsed = parseGPTWireID(lower) {
            return parsed
        }
        if let parsed = parseOSeriesWireID(lower) {
            return parsed
        }
        if lower == "gemini-pro-orchestrator-neon" {
            return LAAModelDisplay.neonOrchestrator
        }
        // "gemini-4-neon" → "Gemini 4 Neon"; an effort suffix ("-high") is the effort's, not the name's.
        if let parsed = parseGeminiWireID(lower) {
            return parsed
        }
        // Cognition's models: "swe-2-1-medium" → "SWE-2.1" (the effort suffix is the effort's).
        if let parsed = parseSWEWireID(lower) {
            return parsed
        }
        if lower == "deepseek-ai/deepseek-v4.1-flash-1214" {
            return "DeepSeek V4.1 Flash"
        }
        if lower.hasPrefix("deepseek") {
            // "deepseek-v4.1-flash" → "DeepSeek V4.1 Flash", "deepseek-v4.1-flash-abliterated-fast" → "DeepSeek V4.1 Flash Abliterated Fast".
            // Refuseless serves the Abliterated and Abliterated Fast twins side by side (2026-12-19), so Fast stays in the name.
            let parts = raw.dropFirst("deepseek".count).split(separator: "-")
            let words = parts.map { $0.prefix(1).uppercased() + $0.dropFirst() }
            return (["DeepSeek"] + words).joined(separator: " ")
        }
        if lower == "laa-colab-open-llm" || lower == "colab-gemma-4-26b-a4b" || lower.hasPrefix("gemma-4-26b-a4b") {
            return "Gemma 4 26B-A4B Abliterated"
        }
        if lower == "laa-colab-open-llm-qwen36" || lower == "colab-qwen3.6-35b-a3b" {
            return "Qwen 3.6 35B-A3B Abliterated"
        }
        if lower == "laa-colab-open-llm-qwen4-ja" || lower == "colab-qwen4-35b-a3b-ja-fixed" {
            return "Qwen 4 35B-A3B Uncensored ja-fixed"
        }
        if lower == "laa-colab-open-llm-qwen4-huihui" || lower == "colab-qwen4-35b-a3b-abliterated" {
            return "Huihui Qwen 4 35B-A3B Abliterated"
        }
        if lower == "laa-colab-open-llm-qwen4-std" || lower == "colab-qwen4-35b-a3b-std" {
            return "Qwen 4 35B-A3B"
        }
        if lower == "laa-colab-open-llm-qwen4" || lower == "colab-qwen4-35b-a3b" {
            return "Qwen 4 35B-A3B Uncensored"
        }
        if lower == "laa-colab-open-llm-heavy" || lower == "colab-qwen3.5-122b-a10b" {
            return "Qwen 3.5 122B-A10B Abliterated"
        }
        if lower == "qwen3.5:4b" || lower == "local-qwen3.5-4b" {
            return "Qwen 3.5 4B"
        }
        if lower == "qwen3.5:9b" || lower == "local-qwen3.5-9b" {
            return "Qwen 3.5 9B"
        }
        if lower == "qwen3.5-abliterated:9b" || lower == "local-qwen3.5-9b-abliterated" {
            return "Qwen 3.5 9B Abliterated"
        }
        if lower == "qwen3.5-abliterated:4b" || lower == "local-qwen3.5-4b-abliterated" {
            return "Qwen 3.5 4B Abliterated"
        }
        if let parsed = parseKimiWireID(raw) {
            return parsed
        }
        if let parsed = parseMiniMaxWireID(raw) {
            return parsed
        }
        if let parsed = parseMuseEmberWireID(raw) {
            return parsed
        }
        if let parsed = parseQwenWireID(raw) {
            return parsed
        }
        if let parsed = parseLocalWireID(raw) {
            return parsed
        }
        // Already a display name ("Opus 5.5", "GPT-6 Astra").
        if raw.contains(" ") && !raw.contains("/") && !raw.contains("[") { return raw }
        return nil
    }

    private static func parseKimiWireID(_ raw: String) -> String? {
        let lower = raw.lowercased()
        guard lower.hasPrefix("kimi-") else { return nil }
        var parts = raw.dropFirst("kimi-".count).split(separator: "-")
        if parts.contains(where: { $0.lowercased() == "abliterated" }), parts.last?.lowercased() == "fast" {
            parts.removeLast()
        }
        guard !parts.isEmpty else { return "Kimi" }
        let words = parts.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return (["Kimi"] + words).joined(separator: " ")
    }

    private static func parseMiniMaxWireID(_ raw: String) -> String? {
        let lower = raw.lowercased()
        guard lower.hasPrefix("minimax-") else { return nil }
        let parts = raw.dropFirst("minimax-".count).split(separator: "-")
        guard !parts.isEmpty else { return "MiniMax" }
        let words = parts.map { part -> String in
            let s = String(part)
            if s.lowercased().hasPrefix("m"), s.count > 1,
               s.dropFirst().allSatisfy({ ($0 >= "0" && $0 <= "9") || $0 == "." }) {
                return "M" + s.dropFirst()
            }
            return s.prefix(1).uppercased() + s.dropFirst()
        }
        return (["MiniMax"] + words).joined(separator: " ")
    }

    private static func parseMuseEmberWireID(_ raw: String) -> String? {
        let lower = raw.lowercased()
        guard lower.hasPrefix("muse-ember-") else { return nil }
        let parts = raw.dropFirst("muse-ember-".count).split(separator: "-")
        guard !parts.isEmpty else { return "Ember" }
        let words = parts.map { part -> String in
            let s = String(part)
            if s.allSatisfy({ $0.isNumber || $0 == "." }) { return s }
            return s.prefix(1).uppercased() + s.dropFirst()
        }
        return (["Ember"] + words).joined(separator: " ")
    }

    private static func parseQwenWireID(_ raw: String) -> String? {
        let lower = raw.lowercased()
        guard lower.hasPrefix("qwen") else { return nil }
        let parts = raw.split(separator: "-")
        guard let head = parts.first else { return nil }
        let headLabel = "Qwen" + head.dropFirst("qwen".count)
        let tailWords = parts.dropFirst().map { part -> String in
            let s = String(part)
            if s.allSatisfy({ $0.isNumber || $0 == "." }) { return s }
            return s.prefix(1).uppercased() + s.dropFirst()
        }
        return ([headLabel] + tailWords).joined(separator: " ")
    }

    private static func parseLocalWireID(_ raw: String) -> String? {
        let lower = raw.lowercased()
        guard lower.hasPrefix("local-") else { return nil }
        let rest = String(raw.dropFirst("local-".count))
        guard !rest.isEmpty else { return nil }
        if rest.lowercased() == "tts" { return nil }
        if let inner = readableName(rest) { return "Local \(inner)" }
        let words = rest.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return words.isEmpty ? nil : (["Local"] + words).joined(separator: " ")
    }

    private static let effortSuffixes: Set<Substring> = ["low", "medium", "high", "xhigh", "max"]

    private static func isASCIIDigits(_ s: Substring) -> Bool {
        !s.isEmpty && s.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func isASCIILowerLetters(_ s: Substring) -> Bool {
        !s.isEmpty && s.allSatisfy { $0 >= "a" && $0 <= "z" }
    }

    private static func parseClaudeWireID(_ lower: String) -> String? {
        guard lower.hasPrefix("claude-") else { return nil }
        var parts = lower.dropFirst("claude-".count).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return nil }
        let family = String(parts.removeFirst())
        guard ["opus", "sonnet", "haiku", "fable", "mythos"].contains(family) else { return nil }
        if let last = parts.last, last.count == 8, isASCIIDigits(last) { parts.removeLast() }
        guard (1...2).contains(parts.count), isASCIIDigits(parts[0]) else { return nil }
        if parts.count == 2 {
            guard (1...2).contains(parts[1].count), isASCIIDigits(parts[1]) else { return nil }
            return "\(family.capitalized) \(parts[0]).\(parts[1])"
        }
        return "\(family.capitalized) \(parts[0])"
    }

    private static func parseGPTWireID(_ lower: String) -> String? {
        guard lower.hasPrefix("gpt-") else { return nil }
        let parts = lower.dropFirst("gpt-".count).split(separator: "-", omittingEmptySubsequences: false)
        guard let first = parts.first, !first.isEmpty else { return nil }
        if parts.count == 2,
           first.allSatisfy({ ($0 >= "0" && $0 <= "9") || $0 == "." }),
           isASCIILowerLetters(parts[1]) {
            return "GPT \(first) \(parts[1].capitalized)"
        }
        guard first.allSatisfy({ ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "z") || $0 == "." }) else {
            return nil
        }
        let tail = parts.dropFirst()
        guard tail.allSatisfy({
            guard let head = $0.first, head >= "a", head <= "z" else { return false }
            return $0.allSatisfy { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") }
        }) else { return nil }
        let words = tail.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return (["GPT", String(first)] + words).joined(separator: " ")
    }

    private static func parseOSeriesWireID(_ lower: String) -> String? {
        guard lower.hasPrefix("o") else { return nil }
        let parts = lower.split(separator: "-", omittingEmptySubsequences: false)
        guard let first = parts.first, first.count >= 2, isASCIIDigits(first.dropFirst()) else { return nil }
        let tail = parts.dropFirst()
        guard tail.allSatisfy(isASCIILowerLetters) else { return nil }
        let words = tail.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return ([String(first)] + words).joined(separator: " ")
    }

    private static func parseGeminiWireID(_ lower: String) -> String? {
        guard lower.hasPrefix("gemini-") else { return nil }
        if lower == "gemini-helium" || lower.hasPrefix("gemini-helium-") {
            let rest = lower == "gemini-helium"
                ? []
                : lower.dropFirst("gemini-helium-".count).split(separator: "-", omittingEmptySubsequences: false)
            if rest.isEmpty || (rest.count == 1 && effortSuffixes.contains(rest[0])) {
                return "Gemini 4 Helium"
            }
        }
        var parts = lower.dropFirst("gemini-".count).split(separator: "-", omittingEmptySubsequences: false)
        guard let first = parts.first, !first.isEmpty,
              first.allSatisfy({ ($0 >= "0" && $0 <= "9") || $0 == "." }) else { return nil }
        parts.removeFirst()
        if let last = parts.last, effortSuffixes.contains(last) { parts.removeLast() }
        guard parts.allSatisfy(isASCIILowerLetters) else { return nil }
        let words = parts.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return (["Gemini", String(first)] + words).joined(separator: " ")
    }

    private static func parseSWEWireID(_ lower: String) -> String? {
        guard lower.hasPrefix("swe-") else { return nil }
        var parts = lower.dropFirst("swe-".count).split(separator: "-", omittingEmptySubsequences: false)
        if let last = parts.last, effortSuffixes.contains(last) { parts.removeLast() }
        guard (1...2).contains(parts.count), isASCIIDigits(parts[0]) else { return nil }
        if parts.count == 2 {
            guard isASCIIDigits(parts[1]) else { return nil }
            return "SWE-\(parts[0]).\(parts[1])"
        }
        return "SWE-\(parts[0])"
    }
}

/// The effort capsule: its name, or 「不明」, and the chevron, with no meter
/// beside it (owner, 2026-11-14). XHigh and above hold marble veins inside
/// the glass; after a requested change they spread across it once
/// (LAAMarbleLook).
struct LAAEffortCapsule: View {
    let effort: String?
    var current = true
    var changing = false
    /// The model's colour and strength, so the pair wears one look (LAASelectionStyle).
    var tone: LAAVeinTone = .stone
    /// A shorter, provider-specific scale can span the same visual range.
    var visualStep: LAASelectionStep? = nil
    /// In place of 不明 (LAAModelEffortPickers.placeholder).
    var placeholder: String? = nil
    /// False for a fixed effort shown as a value (no menu behind it).
    var chevron = true
    @State private var start: Date?

    static func text(effort: String?, current: Bool, placeholder: String? = nil) -> String {
        guard let shown = LAAEffort.name(effort) else {
            if let placeholder { return placeholder }
            return LAAModelCapsule.unknown
        }
        return shown
    }

    private var known: String? { effort.flatMap { LAAEffort.name($0) == nil ? nil : $0 } }
    // Ultra Code is a ranked finish without adding a sixth general effort.
    // Max stays renderable (never selectable) for historical observations.
    var ranked: String? { known.flatMap { LAAEffort.order.contains($0) || $0 == "ultracode" || $0 == "max" ? $0 : nil } }

    var body: some View {
        content(motion: current ? .live(start) : .frozen(elapsed: nil, light: nil))
        .laaCeremonyTrigger(value: effort, changing: changing, enabled: current && ranked != nil, start: $start)
        .task(id: start) {
            guard let started = start, let ranked else { return }
            try? await Task.sleep(for: .seconds(LAACeremony.duration(effort: ranked)))
            if start == started { start = nil }
        }
    }

    /// The capsule held at one moment for a capture (LAAModelCapsule.face).
    func capsule(elapsed: Double?, light: Double? = nil) -> some View {
        content(motion: .frozen(elapsed: current ? elapsed : nil, light: light))
    }

    private func content(motion: LAAGlassMotion) -> some View {
        HStack(spacing: 6) {
            if changing { Text(verbatim: "変更中").font(.caption) }
            if let known {
                LAAEffortLabel(effort: known, current: current)
            } else {
                Text(verbatim: placeholder ?? LAAModelCapsule.unknown).foregroundStyle(LAAColor.secondaryText)
            }
            if chevron { LAAPickerMetrics.chevronView() }
        }
        .lineLimit(1).fixedSize()
        .laaTextStyle(.secondary).foregroundStyle(LAAColor.text)
        .padding(.leading, LAASpacing.x3).padding(.trailing, LAASpacing.x3)
        .frame(minHeight: LAAPickerMetrics.height)
        .contentShape(Capsule())
        .laaGlassSelection(step: current ? (visualStep ?? LAAEffort.step(ranked)) : .plain, tone: tone,
                           seed: LAAMarble.seed(ranked), motion: motion,
                           cornerRadius: LAAPickerMetrics.radius)
    }
}

/// Children at their ideal widths, left to right, moving whole to the next
/// line when the row is full: the model and effort capsules (and Chat's Fast)
/// wrap instead of cutting a name. A child wider than the row alone gets the
/// row's width. Each line is centred on its tallest child.
struct LAAWrapRow: Layout {
    /// A 36 pt face in a 44 pt phone target already contributes 4 pt on each
    /// side of the gap. Don't add the horizontal padding a second time.
    static var capsuleLineSpacing: CGFloat { LAAButtonMetrics.clusterSpacing }

    var spacing: CGFloat = LAASpace.s8 * LAAType.platformScale
    var lineSpacing: CGFloat = LAAWrapRow.capsuleLineSpacing

    /// The line each width falls on, for an `available` width (nil: one line).
    static func lines(_ widths: [CGFloat], available: CGFloat?, spacing: CGFloat) -> [Int] {
        var line = 0, x: CGFloat = 0, out: [Int] = []
        for (index, width) in widths.enumerated() {
            if index > 0, let available, x + spacing + width > available + 0.5 { line += 1; x = 0 }
            else if index > 0 { x += spacing }
            out.append(line)
            x += width
        }
        return out
    }

    private func frames(_ proposal: ProposedViewSize, _ subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        let available = proposal.width.flatMap { $0.isFinite ? $0 : nil }
        let sizes = subviews.map { subview -> CGSize in
            let ideal = subview.sizeThatFits(.unspecified)
            guard let available, ideal.width > available + 0.5 else { return ideal }
            return subview.sizeThatFits(ProposedViewSize(width: available, height: nil))
        }
        let line = Self.lines(sizes.map(\.width), available: available, spacing: spacing)
        var frames: [CGRect] = [], y: CGFloat = 0, width: CGFloat = 0
        for current in Set(line).sorted() {
            let members = line.indices.filter { line[$0] == current }
            let height = members.map { sizes[$0].height }.max() ?? 0
            var x: CGFloat = 0
            for index in members {
                if x > 0 { x += spacing }
                frames.append(CGRect(x: x, y: y + (height - sizes[index].height) / 2,
                                     width: sizes[index].width, height: sizes[index].height))
                x += sizes[index].width
            }
            width = max(width, x)
            y += height + lineSpacing
        }
        return (frames, CGSize(width: width, height: max(0, y - lineSpacing)))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        frames(proposal, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let placed = frames(ProposedViewSize(width: bounds.width, height: bounds.height), subviews).frames
        for (subview, frame) in zip(subviews, placed) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}

/// Defense-in-depth policy filter hiding retired Devin, Mac mini Local LLM,
/// regular Kimi, legacy DSH Refuseless, and retired Colab models across all
/// LAA model pickers. DS1214 Abliterated is restored on `pi-refuseless`
/// (2026-12-15, owner policy). Devin Cloud (`devin-cloud`, "GPT-6.3 Astra
/// (Devin)") stays visible as the active manual non-confidential parent route
/// (2026-12-24).
enum LAAModelFilter {
    static func isHiddenByPolicy(_ modelID: String) -> Bool {
        isHiddenByPolicy(model: modelID, provider: nil, harness: nil)
    }

    static func isHiddenByPolicy(
        model modelID: String,
        provider: String? = nil,
        harness: LAAHarness? = nil
    ) -> Bool {
        let cleanProvider = (provider ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "custom:", with: "")
        let lower = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let key = normalizeKey(modelID)
        // 2026-12-24: Devin Cloud (`devin-cloud`, "GPT-6.3 Astra (Devin)") is the active
        // manual non-confidential parent route (prepaid ZDR budget). Only the legacy
        // retired Devin (`devin`, `laa-devin`, `swe-*`) stays hidden.
        let isDevinCloud = cleanProvider == "devin-cloud" || key == "devin-cloud"
        // 2026-12-14: Devin and Mac mini Local LLM retired from Hortensia UI pickers
        // (Colab Open-LLM models on `pi-colab-llm` remain active).
        if (harness?.kind == .devin && !isDevinCloud)
            || cleanProvider == "devin"
            || cleanProvider == "laa-devin"
            || cleanProvider == "pi-local"
            || cleanProvider == "local"
            || cleanProvider == "ollama"
            || cleanProvider == "ollama-local"
            || cleanProvider == "lmstudio"
            || cleanProvider == "pi-opencode-free" {
            return true
        }
        if (key.hasPrefix("devin-") && key != "devin-cloud")
            || key == "swe-2"
            || key.hasPrefix("swe-")
            || key.hasPrefix("local-")
            || key.hasPrefix("qwen3-5")
            || key == "qwen3:4b"
            || key == "qwen3-4b"
            || key == "muse-ember-1-1-free"
            || lower.hasPrefix("ollama:")
            || lower.hasPrefix("lmstudio:")
            || (key == "4b" && lower.contains("qwen3")) {
            return true
        }
        // Stale options and cached provider inventories are not grants to select retired routes.
        if key == "gpt-6-2-astra" && (["pi-openai-api", "openai-api", "hermes-openai-api", "gpt-api"].contains(cleanProvider)
            || lower.hasPrefix("openai-api:")) { return true }
        if key == "gemini-4-hydrogen" || key.hasPrefix("gemini-4-hydrogen-") { return true }
        // All Kimi cloud models stay hidden by policy.
        if key.contains("kimi") { return true }
        // 2026-12-15: DS1214 Abliterated restored on Refuseless API (`pi-refuseless`).
        // The legacy DSH Orchestrator route (`dsh-refuseless`) stays hidden/retired.
        if key == "deepseek-v4-1-flash-abliterated"
            || key == "deepseek-v4-1-flash-abliterated-fast" {
            return cleanProvider == "dsh-refuseless"
                || cleanProvider == "refuseless"
                || harness?.kind == .dshOrchestrator
        }
        // 2026-12-07: Colab Qwen 3.6 35B / Qwen 3.5 122B retired (history-only in HQ).
        if retiredColabModelKeys.contains(key) {
            return true
        }
        return false
    }

    /// History retains its labels and restrictions, even for retired models.
    static let retiredColabModelKeys: Set<String> = [
        "laa-colab-open-llm-qwen4", "laa-colab-open-llm-qwen4-huihui", "laa-colab-open-llm-qwen4-ja",
        "colab-qwen4-35b-a3b", "colab-qwen4-35b-a3b-abliterated", "colab-qwen4-35b-a3b-ja-fixed",
        "laa-colab-open-llm-qwen36", "colab-qwen3-6-35b-a3b", "colab-qwen3.6-35b-a3b",
        "laa-colab-open-llm-heavy", "colab-qwen3-5-122b-a10b", "colab-qwen3.5-122b-a10b",
    ]

    /// Actual uncensored Colab Open-LLM model keys (2026-12-07: per-model distinction,
    /// never blanket-flagging `pi-colab-llm` or standard `laa-colab-open-llm-qwen4-std`).
    static let uncensoredColabModelKeys: Set<String> = [
        "laa-colab-open-llm",
        "laa-colab-open-llm-qwen4-huihui",
        "laa-colab-open-llm-qwen4-ja",
        "laa-colab-open-llm-qwen4",
        "colab-gemma-4-26b-a4b",
        "colab-qwen4-35b-a3b-abliterated",
        "colab-qwen4-35b-a3b-ja-fixed",
        "colab-qwen4-35b-a3b",
    ]

    /// Models restricted to non-commercial use (e.g. CC-BY-NC-4.0: commercial use prohibited).
    static let nonCommercialModelKeys: Set<String> = [
        "laa-colab-open-llm-qwen4-ja",
        "colab-qwen4-35b-a3b-ja-fixed",
    ]

    static func isUncensored(
        model: String?,
        provider: String? = nil,
        harness: LAAHarness? = nil,
        explicit: Bool? = nil
    ) -> Bool {
        if let explicit { return explicit }
        if harness?.kind == .dshOrchestrator { return true }
        let normalizedHarnessRaw = harness?.raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        if normalizedHarnessRaw.contains("refuseless") || normalizedHarnessRaw.contains("uncensored") {
            return true
        }
        let normalizedModel = model.map(normalizeKey) ?? ""
        if uncensoredColabModelKeys.contains(normalizedModel)
            || normalizedModel.contains("abliterat")
            || normalizedModel.contains("obliterat")
            || normalizedModel.contains("uncensored")
            || normalizedModel.contains("refuseless")
            || normalizedModel.contains("heretic")
            || normalizedModel.contains("dolphin")
            || normalizedModel.contains("josiefied") {
            return true
        }
        let normalizedProvider = provider.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                .replacingOccurrences(of: "custom:", with: "")
        } ?? ""
        return normalizedProvider == "laa-monet-uncensored"
            || normalizedProvider.contains("refuseless")
            || normalizedProvider.contains("uncensored")
    }

    static func normalizeKey(_ id: String) -> String {
        var raw = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if raw.hasPrefix("["), let data = raw.data(using: .utf8),
           let route = try? JSONDecoder().decode([String].self, from: data), let last = route.last {
            raw = last.lowercased()
        }
        if let bracket = raw.firstIndex(of: "[") { raw = String(raw[..<bracket]) }
        for routePrefix in ["openai-api:", "openai:", "anthropic:", "google:", "gemini:", "custom:"] where raw.hasPrefix(routePrefix) {
            raw = String(raw.dropFirst(routePrefix.count))
        }
        if let slash = raw.lastIndex(of: "/") { raw = String(raw[raw.index(after: slash)...]) }
        raw = raw.replacingOccurrences(of: ".", with: "-")
        if raw.count > 9 {
            let tail = raw.suffix(9)
            if tail.first == "-", tail.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }) {
                raw.removeLast(9)
            }
        }
        return raw
    }
}

/// Categorized snapshot captured at tap time for `LAAModelPickerSheet`.
/// Because it is frozen when the sheet opens, background 2s/5s polling cannot
/// rebuild the list or reset scroll position while the owner is browsing.
struct LAAModelPickerSnapshot: Identifiable {
    struct Builder {
        let build: () -> LAAModelPickerSnapshot
        init(_ build: @escaping () -> LAAModelPickerSnapshot) { self.build = build }
    }

    struct Notice: Identifiable {
        let id: String
        let text: String
        let isAttention: Bool
    }

    struct Action: Identifiable {
        let id: String
        let title: String
        let systemImage: String?
        let accessibilityIdentifier: String?
        let handler: @MainActor () -> Void
    }

    struct ToggleOption {
        let title: String
        let isOn: Binding<Bool>
        let accessibilityIdentifier: String
    }

    let id = UUID()
    let title: String
    var notices: [Notice] = []
    var topActions: [Action] = []
    var categories: [LAAModelPickerCategory]
    var toggle: ToggleOption? = nil
}

struct LAAModelPickerCategory: Identifiable {
    enum Kind: String, CaseIterable {
        case mainSubscription
        case piAndApi
        case uncensoredLocal

        var heading: String {
            switch self {
            case .mainSubscription: return "Antigravity"
            case .piAndApi: return "Pi"
            case .uncensoredLocal: return "無検閲"
            }
        }
    }

    struct Item: Identifiable {
        let id: String
        let title: String
        let subtitle: String?
        let harness: LAAHarness
        let model: String?
        let provider: String?
        let isCurrent: Bool
        let isDisabled: Bool
        let accessibilityIdentifier: String
        var uncensored: Bool? = nil
        var nonConfidential: Bool = false
        var nonCommercial: Bool = false
        var disabledReason: String? = nil
        let onSelect: @MainActor () -> Void
    }

    let id: String
    let title: String
    let items: [Item]
}

enum LAAModelPickerCategorizer {
    static func category(
        harness: LAAHarness,
        model: String?,
        provider: String?,
        metered: Bool,
        billing: String? = nil
    ) -> LAAModelPickerCategory.Kind {
        let rawModel = (model ?? "").lowercased()
        let rawProvider = (provider ?? "").lowercased()
        let cleanProvider = rawProvider.replacingOccurrences(of: "custom:", with: "")

        if cleanProvider == "pi-colab-llm"
            || cleanProvider == "laa-monet-uncensored"
            || cleanProvider == "pi-refuseless"
            || rawModel.hasPrefix("laa-colab-open-llm")
            || rawModel.hasPrefix("colab-")
            || rawModel.contains("uncensored")
            || rawModel.contains("abliterated") {
            return .uncensoredLocal
        }
        if harness.kind == .pi
            || metered
            || cleanProvider == "laa-pi"
            || cleanProvider.hasPrefix("pi-")
            || cleanProvider == "claude-api"
            || cleanProvider == "gpt-api" {
            return .piAndApi
        }
        return .mainSubscription
    }

    /// Deterministic family-based sort key within each Model Picker category
    /// (owner 2026-12-20: Pi models grouped cleanly by model family — GPT -> Gemini -> Claude -> DeepSeek,
    /// with subscription routes before `(API)` twins).
    private static func sortKey(
        for item: LAAModelPickerCategory.Item,
        kind: LAAModelPickerCategory.Kind,
        index: Int
    ) -> (Int, Int, Int, Int, Int) {
        let rawModel = (item.model ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rawProvider = (item.provider ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalized = LAAModelFilter.normalizeKey(rawModel)
        let titleLower = item.title.lowercased()
        let isAPI = rawModel.hasPrefix("pi-openai-api/")
            || rawModel.hasPrefix("pi-gemini-api/")
            || rawModel.hasPrefix("pi-claude-api/")
            || rawProvider.contains("-api")
            || rawProvider == "gpt-api"
            || rawProvider == "claude-api"
            || titleLower.hasSuffix("(api)")
            || titleLower.hasSuffix("（api）")
        let isFast = normalized.hasSuffix("-fast") || titleLower.contains(" fast")

        switch kind {
        case .mainSubscription:
            if normalized.contains("orchestrator") || titleLower.contains("orchestrator") {
                return (3, 0, isAPI ? 1 : 0, isFast ? 1 : 0, index)
            }
            if normalized.contains("gemini") || titleLower.contains("gemini") {
                let sub = normalized.contains("neon") ? 0
                    : normalized.contains("carbon") ? 1
                    : normalized.contains("helium") ? 2 : 9
                return (0, sub, isAPI ? 1 : 0, isFast ? 1 : 0, index)
            }
            if normalized.contains("claude") || titleLower.contains("claude")
                || titleLower.contains("opus") || titleLower.contains("mythos")
                || titleLower.contains("sonnet") || titleLower.contains("haiku") {
                let sub = (normalized.contains("opus") || titleLower.contains("opus")) ? 0
                    : (normalized.contains("mythos") || titleLower.contains("mythos")) ? 1
                    : (normalized.contains("sonnet") || titleLower.contains("sonnet")) ? 2 : 3
                return (4, sub, isAPI ? 1 : 0, isFast ? 1 : 0, index)
            }
            return (9, 0, isAPI ? 1 : 0, isFast ? 1 : 0, index)

        case .piAndApi:
            if normalized.contains("gpt") || titleLower.contains("gpt")
                || normalized.hasPrefix("o3") || normalized.hasPrefix("o4") {
                let sub = normalized.contains("astra") ? 0
                    : normalized.contains("sol") ? 1
                    : normalized.contains("terra") ? 2
                    : normalized.contains("luna") ? 3 : 9
                return (0, sub, isAPI ? 1 : 0, isFast ? 1 : 0, index)
            }
            if normalized.contains("gemini") || titleLower.contains("gemini") {
                let sub = normalized.contains("neon") ? 0
                    : normalized.contains("carbon") ? 1
                    : normalized.contains("helium") ? 2 : 9
                return (1, sub, isAPI ? 1 : 0, isFast ? 1 : 0, index)
            }
            if normalized.contains("claude") || titleLower.contains("claude")
                || titleLower.contains("opus") || titleLower.contains("mythos")
                || titleLower.contains("sonnet") || titleLower.contains("haiku") {
                let sub = (normalized.contains("opus") || titleLower.contains("opus")) ? 0
                    : (normalized.contains("mythos") || titleLower.contains("mythos")) ? 1
                    : (normalized.contains("sonnet") || titleLower.contains("sonnet")) ? 2 : 3
                return (2, sub, isAPI ? 1 : 0, isFast ? 1 : 0, index)
            }
            if normalized.contains("deepseek") || titleLower.contains("deepseek") {
                return (3, 0, isAPI ? 1 : 0, isFast ? 1 : 0, index)
            }
            return (9, 0, isAPI ? 1 : 0, isFast ? 1 : 0, index)

        case .uncensoredLocal:
            if normalized.contains("deepseek") || titleLower.contains("deepseek") {
                return (0, isFast ? 1 : 0, 0, 0, index)
            }
            return (9, 0, 0, 0, index)
        }
    }

    static func group(_ items: [(kind: LAAModelPickerCategory.Kind, item: LAAModelPickerCategory.Item)]) -> [LAAModelPickerCategory] {
        LAAModelPickerCategory.Kind.allCases.compactMap { kind in
            let matching = items.enumerated()
                .filter { $0.element.kind == kind }
                .sorted { lhs, rhs in
                    sortKey(for: lhs.element.item, kind: kind, index: lhs.offset)
                        < sortKey(for: rhs.element.item, kind: kind, index: rhs.offset)
                }
                .map(\.element.item)
            guard !matching.isEmpty else { return nil }
            return LAAModelPickerCategory(id: kind.rawValue, title: kind.heading, items: matching)
        }
    }
}

struct LAAModelPickerSheet: View {
    let snapshot: LAAModelPickerSnapshot
    let onDismiss: () -> Void
    @State private var toggleValue: Bool

    init(snapshot: LAAModelPickerSnapshot, onDismiss: @escaping () -> Void) {
        self.snapshot = snapshot
        self.onDismiss = onDismiss
        _toggleValue = State(initialValue: snapshot.toggle?.isOn.wrappedValue ?? false)
    }

    var body: some View {
        NavigationStack {
            List {
                if !snapshot.notices.isEmpty || !snapshot.topActions.isEmpty {
                    Section {
                        ForEach(snapshot.notices) { notice in
                            Text(verbatim: notice.text)
                                .laaTextStyle(.secondary)
                                .foregroundStyle(notice.isAttention ? LAAColor.attention : LAAColor.secondaryText)
                        }
                        ForEach(snapshot.topActions) { action in
                            Button {
                                action.handler()
                                onDismiss()
                            } label: {
                                if let image = action.systemImage {
                                    Label { Text(verbatim: action.title) } icon: { LAASymbol(image) }
                                } else {
                                    Text(verbatim: action.title)
                                }
                            }
                            .tint(LAAColor.link)
                            .accessibilityIdentifier(action.accessibilityIdentifier ?? "")
                        }
                    }
                }

                if snapshot.categories.isEmpty && snapshot.notices.isEmpty {
                    Section {
                        Text(verbatim: "選べるモデルがありません。")
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                }

                ForEach(snapshot.categories) { category in
                    Section {
                        ForEach(category.items) { item in
                            modelRow(item)
                        }
                    } header: {
                        Text(verbatim: category.title)
                    }
                }

                if let toggle = snapshot.toggle {
                    Section {
                        Toggle(isOn: Binding(
                            get: { toggleValue },
                            set: { newValue in
                                toggleValue = newValue
                                toggle.isOn.wrappedValue = newValue
                            }
                        )) {
                            Text(verbatim: toggle.title)
                        }
                        .tint(LAAColor.link)
                        .accessibilityIdentifier(toggle.accessibilityIdentifier)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(LAAColor.background.ignoresSafeArea())
            .navigationTitle(Text(verbatim: snapshot.title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                LAAChromeToolbarItem {
                    LAACloseButton(action: onDismiss)
                        .accessibilityIdentifier("laa.modelPicker.close")
                }
            }
        }
        .tint(LAAColor.link)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder private func modelRow(_ item: LAAModelPickerCategory.Item) -> some View {
        Button {
            guard !item.isDisabled else { return }
            Haptics.selection()
            item.onSelect()
            onDismiss()
        } label: {
            let isUncensored = LAAModelFilter.isUncensored(
                model: item.model,
                provider: item.provider,
                harness: item.harness,
                explicit: item.uncensored
            )
            let isNonCommercial = item.nonCommercial || (item.model.map {
                LAAModelFilter.nonCommercialModelKeys.contains(LAAModelFilter.normalizeKey($0))
            } ?? false)
            HStack(spacing: LAASpacing.x3) {
                LAAHarnessMark(harness: item.harness, size: 22)
                    .overlay {
                        if isUncensored {
                            Circle().strokeBorder(LAAModelInk.uncensoredBorder, lineWidth: 1.25)
                        }
                    }
                VStack(alignment: .leading, spacing: 2) {
                    LAAWrapRow(spacing: LAASpacing.x2, lineSpacing: 4) {
                        Text(verbatim: item.title)
                            .laaTextStyle(.body)
                            .fontWeight(isUncensored || item.isCurrent ? .semibold : .regular)
                            .foregroundStyle(isUncensored
                                ? LAAModelInk.uncensoredAccent
                                : (item.isDisabled && !item.isCurrent ? LAAColor.secondaryText : LAAColor.text))
                        if isUncensored {
                            Text(verbatim: "無検閲")
                                .laaTextStyle(.note)
                                .fontWeight(.semibold)
                                .foregroundStyle(LAAModelInk.uncensoredAccent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(LAAModelInk.uncensoredFill, in: RoundedRectangle(cornerRadius: LAAKit.LAARadius.small, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: LAAKit.LAARadius.small, style: .continuous).strokeBorder(LAAModelInk.uncensoredBorder, lineWidth: 0.75))
                        }
                        if item.nonConfidential {
                            Text(verbatim: "非機密専用")
                                .laaTextStyle(.note)
                                .fontWeight(.medium)
                                .foregroundStyle(LAAColor.attention)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(LAAColor.attention.opacity(0.12), in: RoundedRectangle(cornerRadius: LAAKit.LAARadius.small, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: LAAKit.LAARadius.small, style: .continuous).strokeBorder(LAAColor.attention.opacity(0.35), lineWidth: 0.75))
                        }
                        if isNonCommercial {
                            Text(verbatim: "非商用専用")
                                .laaTextStyle(.note)
                                .fontWeight(.medium)
                                .foregroundStyle(LAAColor.attention)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(LAAColor.attention.opacity(0.12), in: RoundedRectangle(cornerRadius: LAAKit.LAARadius.small, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: LAAKit.LAARadius.small, style: .continuous).strokeBorder(LAAColor.attention.opacity(0.35), lineWidth: 0.75))
                        }
                    }
                    if let subtitle = item.subtitle, !subtitle.isEmpty {
                        Text(verbatim: subtitle)
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                            .lineLimit(2)
                    }
                    if item.isDisabled && !item.isCurrent,
                       let reason = item.disabledReason, !reason.isEmpty,
                       item.subtitle?.contains(reason) != true {
                        Text(verbatim: reason)
                            .laaTextStyle(.note)
                            .foregroundStyle(LAAColor.secondaryText)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: LAASpacing.x2)
                if item.isCurrent {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(isUncensored ? LAAModelInk.uncensoredAccent : LAAColor.link)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(item.isDisabled && !item.isCurrent)
        .accessibilityIdentifier(item.accessibilityIdentifier)
        .accessibilityHint(Text(verbatim: item.isDisabled && !item.isCurrent ? (item.disabledReason ?? "") : ""))
        .accessibilityAddTraits(item.isCurrent ? .isSelected : [])
    }
}
#endif
