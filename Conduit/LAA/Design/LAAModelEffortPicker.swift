#if LAA_BUILD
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
    var modelMenu: () -> ModelMenu
    var effortMenu: () -> EffortMenu

    init(harness: LAAHarness? = nil,
         model: String?, provider: String?, effort: String?, name: String? = nil, current: Bool = true,
         attention: Bool = false, changingModel: Bool = false, changingEffort: Bool = false,
         effortFixed: Bool = false, identifier: String,
         modelValueSuffix: String? = nil, modelHint: String = "Change Model", effortHint: String = "Change Effort",
         placeholder: String? = nil, menuKey: String? = nil,
         @ViewBuilder modelMenu: @escaping () -> ModelMenu,
         @ViewBuilder effortMenu: @escaping () -> EffortMenu) {
        self.harness = harness
        self.model = model; self.provider = provider; self.effort = effort; self.name = name; self.current = current
        self.attention = attention; self.changingModel = changingModel; self.changingEffort = changingEffort
        self.effortFixed = effortFixed
        self.identifier = identifier; self.modelValueSuffix = modelValueSuffix
        self.modelHint = modelHint; self.effortHint = effortHint; self.placeholder = placeholder
        self.menuKey = menuKey
        self.modelMenu = modelMenu; self.effortMenu = effortMenu
    }

    private var modelText: String {
        LAAModelCapsule.text(model: model, provider: provider, name: name, current: current, placeholder: placeholder)
    }
    private var effortText: String { LAAEffortCapsule.text(effort: effort, current: current, placeholder: placeholder) }
    private var spokenModel: String { (harness.map { $0.name + ", " } ?? "") + modelText + (modelValueSuffix ?? "") }

    private var stableKey: String? {
        menuKey.map { key in
            [key, model ?? "", provider ?? "", effort ?? "", name ?? "", harness.map { String(describing: $0) } ?? "",
             "\(current)\(attention)\(changingModel)\(changingEffort)\(effortFixed)",
             placeholder ?? "", modelValueSuffix ?? "", modelHint, effortHint].joined(separator: "\u{1F}")
        }
    }

    var body: some View {
        LAAStableContent(key: stableKey) { row }.equatable()
    }

    private var row: some View {
        LAAWrapRow {
            Menu { modelMenu() } label: {
                LAAModelCapsule(model: model, provider: provider, name: name, current: current,
                                attention: attention, changing: changingModel, harness: harness,
                                placeholder: placeholder)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "Model"))
            .accessibilityValue(Text(verbatim: spokenModel))
            .accessibilityHint(Text(verbatim: modelHint))
            .accessibilityIdentifier(identifier + ".model")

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
                }
                .menuStyle(.button)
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
    static let height: CGFloat = 36
    static let radius: CGFloat = 18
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
                .foregroundStyle(LAAColor.text)
                .fontWeight(.semibold)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            LAAPickerMetrics.chevronView()
        }
    }

    /// The capsule's name from a wire id, whole and beginning with its maker:
    /// "claude-opus-4-8" → "Claude Opus 4.8", "gpt-6.1-sol" → "GPT 6.1 Sol";
    /// a name already written for people is kept. Nil when nothing readable
    /// is there.
    static func displayName(model: String?, provider: String?) -> String? {
        guard let raw = model?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        return readableName(raw).map(fullName) ?? LAAModelFace.face(model: raw, provider: provider).providerName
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
            return "Orchestrator（Neon＋Hydrogen）"
        }
        // "gemini-4-neon" → "Gemini 4 Neon"; an effort suffix ("-high") is the effort's, not the name's.
        if let parsed = parseGeminiWireID(lower) {
            return parsed
        }
        // Cognition's models: "swe-2-1-medium" → "SWE-2.1" (the effort suffix is the effort's).
        if let parsed = parseSWEWireID(lower) {
            return parsed
        }
        if lower.hasPrefix("deepseek") {
            // "deepseek-v4.1-flash" → "DeepSeek V4.1 Flash", "deepseek-v4.1-flash-abliterated-fast" → "DeepSeek V4.1 Flash Abliterated".
            var parts = raw.dropFirst("deepseek".count).split(separator: "-")
            if parts.contains(where: { $0.lowercased() == "abliterated" }), parts.last?.lowercased() == "fast" {
                parts.removeLast()
            }
            let words = parts.map { $0.prefix(1).uppercased() + $0.dropFirst() }
            return (["DeepSeek"] + words).joined(separator: " ")
        }
        // Already a display name ("Opus 5.5", "GPT-6 Astra").
        if raw.contains(" ") && !raw.contains("/") && !raw.contains("[") { return raw }
        return nil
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
    var ranked: String? { known.flatMap { LAAEffort.order.contains($0) || $0 == "ultracode" ? $0 : nil } }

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
        .laaGlassSelection(step: current ? LAAEffort.step(ranked) : .plain, tone: tone,
                           seed: LAAMarble.seed(ranked), motion: motion,
                           cornerRadius: LAAPickerMetrics.radius)
    }
}

/// Children at their ideal widths, left to right, moving whole to the next
/// line when the row is full: the model and effort capsules (and Chat's Fast)
/// wrap instead of cutting a name. A child wider than the row alone gets the
/// row's width. Each line is centred on its tallest child.
struct LAAWrapRow: Layout {
    var spacing: CGFloat = LAASpacing.x2
    var lineSpacing: CGFloat = LAASpacing.x2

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
#endif
