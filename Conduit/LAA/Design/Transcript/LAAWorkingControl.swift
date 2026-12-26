#if LAA_BUILD
import SwiftUI
import UIKit

/// The floating working control above the composer (T3-style, ADVICE-V2 §3.5
/// "Working control", F12; D-21 C 2026-11-27): while a turn runs, one glass
/// capsule names what the speaker is doing and how long the turn has run, at
/// its content's width. Thinking alone is the small capsule; while agents
/// run it grows into the large one, with up to three agent rows (shape, name,
/// model) and `+N` for the rest. When the reader has scrolled up, a round
/// jump button separates from it. Composer, capsule and jump button share one
/// `LAAGlassClusterScope(spacing: 12)`, so the screen keeps one glass group
/// for its input cluster (C8).
enum LAAWorkingControlMetrics {
    static var scale: CGFloat { LAAReadingStyle.platformScale }
    /// `control.iphone.floating.height` 42 (Mac 34 Mac points).
    static var pillHeight: CGFloat {
        #if targetEnvironment(macCatalyst)
        34 * scale
        #else
        42
        #endif
    }
    /// 14 pt: the status word, the time, the count, agent names.
    static var labelSize: CGFloat { 14 * scale }
    /// `canvas.label` 12: an agent's shape, model and `+N`.
    static var detailSize: CGFloat { 12 * scale }
    static var paddingH: CGFloat { 12 * scale }
    static var orb: CGFloat { 24 * scale }
    /// The jump button: a 36 pt circle with a 20 pt arrow (Mac 28 / 16).
    static var jumpDiameter: CGFloat { LAAButtonMetrics.chromeIcon.visual }
    static var jumpIcon: CGFloat {
        #if targetEnvironment(macCatalyst)
        16 * scale
        #else
        20
        #endif
    }
    /// Gap above the composer and between the pill and the jump button.
    static var gapAboveComposer: CGFloat { 8 * scale }
    static let mergeSpacing: CGFloat = 12
    static var rowGap: CGFloat { 12 * scale }
    /// The floating row never comes nearer the screen's edge than this
    /// (`spacing` 16): Chat's composer spans the full width.
    static var edgeInset: CGFloat { 16 * scale }
    /// Between the items of one line (orb, word, time, count).
    static var itemGap: CGFloat { 8 * scale }
    /// Between two agent rows, and under the last one.
    static var agentRowGap: CGFloat { 4 * scale }
    static var largeBottom: CGFloat { 12 * scale }
    /// A hit area never under 44 pt (Mac 28 Mac points).
    static var hitHeight: CGFloat { max(44, pillHeight) }
    /// The transparent room above and below the visible capsule that makes
    /// its hit area 44.
    static var hitInset: CGFloat { (hitHeight - pillHeight) / 2 }
    /// The small capsule's ends are round; the large one keeps that radius,
    /// so the two are one shape that grows.
    static var cornerRadius: CGFloat { pillHeight / 2 }
    /// The room the floating row covers above the composer for this many
    /// agents at this text size; the transcript keeps it free at its end, so
    /// the capsule never covers the latest line.
    static func coverage(children: Int, typeSize: DynamicTypeSize = .large) -> CGFloat {
        LAAWorkingLayout(count: children).hitExtent(typeSize: typeSize) + gapAboveComposer
    }

    /// Widest capsule that can stay centred while the trailing jump button
    /// keeps at least `rowGap` clear on every side. The button's width is
    /// counted twice because centring uses the same room on the left.
    static func centeredPillMaxWidth(rowWidth: CGFloat, showsJump: Bool) -> CGFloat {
        guard showsJump else { return rowWidth }
        return max(0, rowWidth - 2 * (hitHeight + rowGap))
    }

    /// The floating row's own height, whether one control or both show.
    static func floatingRowHeight(children: Int, typeSize: DynamicTypeSize = .large, showsPill: Bool, showsJump: Bool) -> CGFloat {
        let pillHeight = showsPill ? LAAWorkingLayout(count: children).hitExtent(typeSize: typeSize) : 0
        return max(pillHeight, showsJump ? hitHeight : 0)
    }
    /// `motion.duration.base` / `.quick`.
    static let enter: Double = 0.22
    static let exit: Double = 0.12
}

/// The control's words: English, short (D-21 C1).
enum LAAWorkingCopy {
    static func agents(_ count: Int) -> String { count == 1 ? "Agent 1" : "Agents \(count)" }
    static func open(_ count: Int) -> String { count == 1 ? "Open agent" : "Open agents" }
    static func more(_ count: Int) -> String { "+\(count)" }
    static let jumpToLatest = "Jump to latest"

    /// A child's name as the screen shows it: without the `子｜` that the
    /// naming rule puts in front (the rule itself is unchanged).
    static func displayName(_ title: String) -> String {
        for prefix in ["子｜", "子|"] where title.hasPrefix(prefix) {
            let name = title.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? title : name
        }
        return title
    }

    /// `0:42`, `12:05`, `1:02:09`.
    static func elapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600, minutes = total / 60 % 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }
}

/// What the capsule holds and how tall it is: small for the turn alone,
/// large while agents run (up to three rows, then `+N`). Pure, so the
/// width and row rules are unit-tested and the transcript's free room
/// (`LAAWorkingControlMetrics.coverage`) is the same number the view draws.
struct LAAWorkingLayout: Equatable {
    enum Size: Equatable { case small, large }
    static let maxRows = 3
    /// Text grows with Dynamic Type up to this size and holds there: a
    /// floating control taller than that would cover the conversation.
    static let maxTypeSize: DynamicTypeSize = .accessibility2

    let count: Int
    let runningCount: Int
    let attentionCount: Int
    let waitingCount: Int
    let failedCount: Int
    let doneCount: Int
    /// The rows drawn, most urgent first (▲, then ●, then ○, then ✓).
    let rows: [LAAWorkingChild]
    /// How many agents the `+N` line stands for.
    let overflow: Int

    init(children: [LAAWorkingChild]) {
        count = children.count
        runningCount = children.filter { $0.state == .running }.count
        attentionCount = children.filter { $0.state == .attention }.count
        waitingCount = children.filter { $0.state == .waiting }.count
        failedCount = children.filter { $0.state == .failed }.count
        doneCount = children.filter { $0.state == .done }.count
        let ordered = children.enumerated().sorted { lhs, rhs in
            lhs.element.urgency == rhs.element.urgency ? lhs.offset < rhs.offset : lhs.element.urgency < rhs.element.urgency
        }.map(\.element)
        rows = Array(ordered.prefix(Self.maxRows))
        overflow = max(0, count - Self.maxRows)
    }

    /// Heights only: the count is all the transcript needs to know.
    init(count: Int) {
        self.count = max(0, count)
        runningCount = self.count
        attentionCount = 0
        waitingCount = 0
        failedCount = 0
        doneCount = 0
        rows = (0..<min(self.count, Self.maxRows)).map { LAAWorkingChild(id: String($0), title: "", state: .running) }
        overflow = max(0, self.count - Self.maxRows)
    }

    var size: Size { count == 0 ? .small : .large }
    var countText: String? { count == 0 ? nil : LAAWorkingCopy.agents(count) }
    var moreText: String? { overflow == 0 ? nil : LAAWorkingCopy.more(overflow) }
    /// Running/done summary beside the count. Nil while every agent is still
    /// active, so the active-only pill stays unchanged.
    var statusSummary: String? {
        guard doneCount > 0 || failedCount > 0 else { return nil }
        let segments: [String?] = [
            attentionCount > 0 ? "\(attentionCount) decision" : nil,
            runningCount > 0 ? "\(runningCount) running" : nil,
            waitingCount > 0 ? "\(waitingCount) waiting" : nil,
            failedCount > 0 ? "\(failedCount) failed" : nil,
            doneCount > 0 ? "\(doneCount) done" : nil,
        ]
        let parts = segments.compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    /// Agent rows plus the `+N` line.
    var lines: Int { rows.count + (overflow > 0 ? 1 : 0) }

    // MARK: Sizes

    /// A token size at this Dynamic Type size (footnote's curve, held at
    /// `maxTypeSize`). Mac keeps its fixed sizes.
    static func scaled(_ base: CGFloat, _ typeSize: DynamicTypeSize) -> CGFloat {
        #if targetEnvironment(macCatalyst)
        return base
        #else
        let held = min(typeSize, maxTypeSize)
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(held))
        return UIFontMetrics(forTextStyle: .footnote).scaledValue(for: base, compatibleWith: traits)
        #endif
    }

    static func lineHeight(_ size: CGFloat) -> CGFloat {
        ceil(UIFont.systemFont(ofSize: size, weight: .medium).lineHeight)
    }

    /// The top line: the small capsule's whole height.
    static func topHeight(_ typeSize: DynamicTypeSize) -> CGFloat {
        max(LAAWorkingControlMetrics.pillHeight,
            lineHeight(scaled(LAAWorkingControlMetrics.labelSize, typeSize)) + 2 * LAAWorkingControlMetrics.itemGap)
    }

    /// One agent row (or the `+N` line).
    static func rowHeight(_ typeSize: DynamicTypeSize) -> CGFloat {
        lineHeight(scaled(LAAWorkingControlMetrics.labelSize, typeSize)) + LAAWorkingControlMetrics.agentRowGap
    }

    /// The visible capsule's height.
    func height(typeSize: DynamicTypeSize = .large) -> CGFloat {
        let top = Self.topHeight(typeSize)
        guard lines > 0 else { return top }
        let metrics = LAAWorkingControlMetrics.self
        return top + CGFloat(lines) * Self.rowHeight(typeSize) + CGFloat(lines - 1) * metrics.agentRowGap + metrics.largeBottom
    }

    /// The capsule with its transparent hit room (44 for the small one).
    func hitExtent(typeSize: DynamicTypeSize = .large) -> CGFloat {
        height(typeSize: typeSize) + 2 * LAAWorkingControlMetrics.hitInset
    }
}

/// What the pill says. Nil while no turn runs.
struct LAAWorkingStatus: Equatable {
    var word: String
    /// What VoiceOver reads for the word: without emoji and kaomoji.
    var spokenWord: String {
        let words = LAASpokenWords.label(word)
        return words.isEmpty ? LAAStaffThinking.fallback : words
    }
    /// The turn's stable start: the timer is derived from it, never counted.
    var startedAt: Date?
    var orb: LAAOrbState = .thinking
    var children: [LAAWorkingChild] = []
    /// The heading already describes this turn. Keep only the agent controls here.
    var agentsOnly = false
}

/// Only the digits tick, never the heading, player or transcript.
struct LAAWorkingElapsed: View {
    let startedAt: Date
    var obscured = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaVisibleActive) private var visibleActive
    @Environment(\.laaTabActive) private var tabActive

    var body: some View {
        Group {
            if !obscured && scenePhase == .active && visibleActive && tabActive {
                TimelineView(.periodic(from: startedAt, by: 1)) { context in
                    digits(at: context.date)
                }
            } else {
                digits(at: Date())
            }
        }
        .monospacedDigit()
        .foregroundStyle(LAAColor.secondaryText)
        .fixedSize()
        .layoutPriority(2)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private func digits(at date: Date) -> Text {
        Text(verbatim: LAAWorkingCopy.elapsed(date.timeIntervalSince(startedAt)))
    }
}

/// A child of the turn: a Work child session or a Hermes delegate agent.
struct LAAWorkingChild: Identifiable, Equatable {
    enum State: Equatable { case running, attention, waiting, failed, done }
    let id: String
    var title: String
    var state: State
    /// The model (and effort) it runs on, when its source reports one.
    var meta: String? = nil
    var preview: String? = nil
    var startedAt: Date? = nil
    /// False when the app cannot open it: the row draws no arrow and takes no tap.
    var resolvable = true
    /// The source's own word for its state (Work's phase); else the state's.
    var label: String? = nil

    /// The name on screen: without a leading `子｜`.
    var displayTitle: String { LAAWorkingCopy.displayName(title) }

    /// ● running, ▲ needs attention or failed, ○ waiting, ✓ done.
    var shape: String {
        switch state {
        case .running: return "●"
        case .attention, .failed: return "▲"
        case .waiting: return "○"
        case .done: return "✓"
        }
    }

    var word: String {
        if let label { return label }
        switch state {
        case .running: return "Running"
        case .attention: return "Decision"
        case .waiting: return "Waiting"
        case .failed: return "Failed"
        case .done: return "Done"
        }
    }

    var color: Color {
        switch state {
        case .running: return LAAColor.link
        case .attention: return LAASemanticColor.caution
        case .waiting, .done: return LAAColor.secondaryText
        case .failed: return LAASemanticColor.critical
        }
    }

    /// ▲ first, then ●, then ○.
    var urgency: Int {
        switch state {
        case .attention, .failed: return 0
        case .running: return 1
        case .waiting: return 2
        case .done: return 3
        }
    }
}

/// The meaning colours (`color.semantic`), shared by every theme.
enum LAASemanticColor {
    static var caution: Color { LAAColor.caution }
    static var critical: Color { LAAColor.critical }
}

/// The composer with the working pill and the jump button floating above it,
/// all in one glass group. The floating row is an overlay: it takes no room,
/// so the composer and the transcript stay where they are as it comes and goes.
struct LAAWorkingCluster<Composer: View>: View {
    let status: LAAWorkingStatus?
    let showsJump: Bool
    let jump: () -> Void
    let openChildren: () -> Void
    var identifier = "chat.working"
    @ViewBuilder let composer: Composer

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Namespace private var glass

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    var body: some View {
        LAAGlassClusterScope(spacing: LAAWorkingControlMetrics.mergeSpacing) {
            stack
        }
    }

    private var stack: some View {
        let rowHeight = LAAWorkingControlMetrics.floatingRowHeight(
            children: status?.children.count ?? 0,
            typeSize: dynamicTypeSize,
            showsPill: status != nil,
            showsJump: showsJump
        )
        return composer
            .overlay(alignment: .top) {
                GeometryReader { geometry in
                    ZStack(alignment: .bottom) {
                        if let status {
                            // Centred in the composer's width; its width leaves
                            // the trailing jump control the same clear room on both sides.
                            LAAWorkingPill(status: status, openChildren: openChildren, identifier: identifier, glass: glass)
                                .frame(maxWidth: LAAWorkingControlMetrics.centeredPillMaxWidth(
                                    rowWidth: geometry.size.width,
                                    showsJump: showsJump
                                ))
                                .transition(transition)
                        }
                        HStack {
                            Spacer(minLength: 0)
                            if showsJump {
                                LAAWorkingJumpButton(action: jump, identifier: identifier + ".jump", glass: glass)
                                    .transition(transition)
                            }
                        }
                    }
                    .frame(width: geometry.size.width, height: rowHeight, alignment: .bottom)
                }
                .frame(height: rowHeight)
                .padding(.horizontal, LAAWorkingControlMetrics.edgeInset)
                .frame(maxWidth: .infinity)
                // The row's bottom sits 8 above the composer whatever its height.
                .alignmentGuide(.top) { $0[.bottom] + LAAWorkingControlMetrics.gapAboveComposer }
                // The floating row is an overlay that takes no room, so under Reduce Motion its pill
                // and jump button can cross-fade in place; otherwise they arrive on the bar spring.
                .animation(LAAGlassMotion.crossFade(.bar, reduceMotion: reduceMotion), value: status == nil)
                .animation(LAAGlassMotion.crossFade(.bar, reduceMotion: reduceMotion), value: showsJump)
            }
    }

    /// Bar spring morph (LAAInteractionMotion.bar); Reduce Motion fades only.
    private var transition: AnyTransition {
        if reduceMotion { return .opacity }
        let spring = LAAGlassMotion.spring(.bar, reduceMotion: false)
        return .asymmetric(
            insertion: .opacity.combined(with: .scale(scale: 0.92)).animation(spring),
            removal: .opacity.animation(spring)
        )
    }
}

/// Small: orb · status word · `0:42`. Large: that line with `Agents N`, then
/// up to three agent rows (shape · name · model) and `+N`. One glass shape
/// that grows and shrinks between the two (spring `snappy`; Reduce Motion
/// switches). The time and the count never truncate; the word and the names
/// do, at their ends.
struct LAAWorkingPill: View {
    let status: LAAWorkingStatus
    let openChildren: () -> Void
    var identifier = "chat.working"
    var glass: Namespace.ID? = nil

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    private typealias Metrics = LAAWorkingControlMetrics
    private var layout: LAAWorkingLayout { LAAWorkingLayout(children: status.children) }
    private var textSize: CGFloat { LAAWorkingLayout.scaled(Metrics.labelSize, typeSize) }
    private var detailSize: CGFloat { LAAWorkingLayout.scaled(Metrics.detailSize, typeSize) }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous) }

    var body: some View {
        let layout = self.layout
        VStack(alignment: .leading, spacing: Metrics.agentRowGap) {
            topLine(layout)
            ForEach(Array(layout.rows.enumerated()), id: \.element.id) { index, child in
                agentRow(child, index: index)
                    .transition(.opacity)
            }
            if let more = layout.moreText {
                Text(verbatim: more)
                    .font(.system(size: detailSize, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(height: LAAWorkingLayout.rowHeight(typeSize))
                    .accessibilityLabel(Text(verbatim: more))
                    .accessibilityIdentifier(identifier + ".more")
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, Metrics.paddingH)
        .padding(.bottom, layout.lines > 0 ? Metrics.largeBottom : 0)
        .frame(height: layout.height(typeSize: typeSize), alignment: .top)
        .laaFloatingGlass(in: shape, id: "working", namespace: glass)
        .contentShape(shape)
        .onTapGesture { if layout.count > 0 { openChildren() } }
        .padding(.vertical, Metrics.hitInset)
        .contentShape(Rectangle())
        // Growing and shrinking is travel: the bar spring, or at once under Reduce Motion.
        .animation(LAAGlassMotion.spring(.bar, reduceMotion: reduceMotion), value: layout)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(identifier)
    }

    private func topLine(_ layout: LAAWorkingLayout) -> some View {
        let summary = layout.statusSummary
        return HStack(spacing: Metrics.itemGap) {
            if !status.agentsOnly {
                LAAOrbView(state: status.orb, diameter: Metrics.orb)
                Text(verbatim: status.word)
                    .font(.system(size: textSize, weight: .medium))
                    .foregroundStyle(LAAColor.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .modifier(LAAShimmerTextModifier())
                    // An employee's emoji and kaomoji are for the eye only.
                    .accessibilityLabel(Text(verbatim: status.spokenWord))
                    .accessibilityIdentifier(identifier + ".word")
            }
            if let startedAt = status.startedAt {
                LAAWorkingElapsed(startedAt: startedAt)
                    .font(.system(size: textSize, weight: .medium))
                    .accessibilityIdentifier(identifier + ".elapsed")
            }
            if let count = layout.countText {
                Spacer(minLength: Metrics.rowGap)
                Text(verbatim: count)
                    .font(.system(size: textSize, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.text)
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(2)
                    .accessibilityElement()
                    .accessibilityLabel(Text(verbatim: summary.map { "\(count) · \($0)" } ?? count))
                    .accessibilityHint(Text(verbatim: LAAWorkingCopy.open(layout.count)))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { openChildren() }
                    .accessibilityIdentifier(identifier + ".children")
                if let summary {
                    Text(verbatim: "· " + summary)
                        .font(.system(size: detailSize, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(height: LAAWorkingLayout.topHeight(typeSize))
    }

    private func agentRow(_ child: LAAWorkingChild, index: Int) -> some View {
        let hasMeta = child.meta.map { !$0.isEmpty } ?? false
        return LAAWorkingAgentRowLayout(
            itemGap: Metrics.itemGap,
            minRowGap: Metrics.rowGap,
            hasMeta: hasMeta
        ) {
            Text(verbatim: child.shape)
                .font(.system(size: detailSize, weight: .medium))
                .foregroundStyle(child.color)
                .fixedSize()
            Text(verbatim: child.displayTitle)
                .font(.system(size: textSize, weight: .medium))
                .foregroundStyle(LAAColor.text)
                .lineLimit(1)
                .truncationMode(.tail)
            if let meta = child.meta, !meta.isEmpty {
                Text(verbatim: meta)
                    .font(.system(size: detailSize, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                // On a narrow row both shorten, so neither the name nor the model shrinks to a letter.
            }
        }
        .frame(height: LAAWorkingLayout.rowHeight(typeSize))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: [child.word, child.displayTitle, child.meta].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")))
        .accessibilityAction { openChildren() }
        .accessibilityIdentifier(identifier + ".child.\(index)")
    }
}

/// Exact-width layout for a working agent row (`shape · title [gap] meta`).
/// Avoids SwiftUI `HStack` + `Spacer` fractional pixel rounding that pushed
/// short rows 1 px (`+0.3333 pt` at 3x) beyond their container width.
private struct LAAWorkingAgentRowLayout: Layout {
    let itemGap: CGFloat
    let minRowGap: CGFloat
    let hasMeta: Bool

    private func allocations(limit: CGFloat?, subviews: Subviews) -> (shape: CGSize, title: CGSize, meta: CGSize, rowWidth: CGFloat) {
        guard subviews.count >= 2 else { return (.zero, .zero, .zero, 0) }
        let shapeSize = subviews[0].sizeThatFits(.unspecified)
        let titleNatural = subviews[1].sizeThatFits(.unspecified)
        let metaNatural = (hasMeta && subviews.count >= 3) ? subviews[2].sizeThatFits(.unspecified) : .zero
        let gapTotal = itemGap + ((hasMeta && subviews.count >= 3) ? minRowGap : 0)
        let naturalWidth = shapeSize.width + gapTotal + titleNatural.width + metaNatural.width

        guard let limit, limit.isFinite else {
            return (shapeSize, titleNatural, metaNatural, naturalWidth)
        }
        let clampedLimit = max(0, limit)
        let avail = max(0, clampedLimit - shapeSize.width - gapTotal)
        if !hasMeta || subviews.count < 3 {
            let titleWidth = min(titleNatural.width, avail)
            let titleSize = subviews[1].sizeThatFits(ProposedViewSize(width: titleWidth, height: nil))
            let rowWidth = min(shapeSize.width + gapTotal + min(titleSize.width, avail), clampedLimit)
            return (shapeSize, CGSize(width: min(titleSize.width, avail), height: titleSize.height), .zero, rowWidth)
        }
        let titleWidth: CGFloat
        let metaWidth: CGFloat
        if titleNatural.width + metaNatural.width <= avail {
            titleWidth = titleNatural.width
            metaWidth = metaNatural.width
        } else {
            let half = avail / 2
            if metaNatural.width <= half {
                metaWidth = metaNatural.width
                titleWidth = avail - metaWidth
            } else if titleNatural.width <= half {
                titleWidth = titleNatural.width
                metaWidth = avail - titleWidth
            } else {
                titleWidth = half
                metaWidth = avail - half
            }
        }
        let titleSize = subviews[1].sizeThatFits(ProposedViewSize(width: titleWidth, height: nil))
        let metaSize = subviews[2].sizeThatFits(ProposedViewSize(width: metaWidth, height: nil))
        return (
            shapeSize,
            CGSize(width: min(titleSize.width, titleWidth), height: titleSize.height),
            CGSize(width: min(metaSize.width, metaWidth), height: metaSize.height),
            clampedLimit
        )
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let a = allocations(limit: proposal.width, subviews: subviews)
        let height = max(a.shape.height, a.title.height, a.meta.height)
        return CGSize(width: a.rowWidth, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count >= 2 else { return }
        let a = allocations(limit: bounds.width, subviews: subviews)
        let midY = bounds.midY
        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: midY),
            anchor: .leading,
            proposal: ProposedViewSize(a.shape)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.minX + a.shape.width + itemGap, y: midY),
            anchor: .leading,
            proposal: ProposedViewSize(a.title)
        )
        if hasMeta && subviews.count >= 3 {
            subviews[2].place(
                at: CGPoint(x: bounds.maxX, y: midY),
                anchor: .trailing,
                proposal: ProposedViewSize(a.meta)
            )
        }
    }
}

/// The round jump-to-latest button: 36 pt, `arrow-down` 20.
struct LAAWorkingJumpButton: View {
    let action: () -> Void
    var identifier = "chat.working.jump"
    var glass: Namespace.ID? = nil

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.down")
                .font(.system(size: LAAWorkingControlMetrics.jumpIcon, weight: .regular))
                .foregroundStyle(LAAColor.text)
                .frame(width: LAAWorkingControlMetrics.jumpDiameter, height: LAAWorkingControlMetrics.jumpDiameter)
                .laaFloatingGlass(in: Circle(), id: "jump", namespace: glass)
                .frame(width: LAAWorkingControlMetrics.hitHeight, height: LAAWorkingControlMetrics.hitHeight)
                .contentShape(Circle())
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityLabel(Text(verbatim: LAAWorkingCopy.jumpToLatest))
        .accessibilityIdentifier(identifier)
    }
}

/// Luminous left-to-right sweep matching the reference choreography (a dim base
/// with a ~36% width highlight beam sweeping in 1.25s + 0.45s pause = 1.7s cycle).
/// Static full-contrast readable text under Reduce Motion.
struct LAAShimmerTextModifier: ViewModifier {
    var active: Bool = true
    /// The words between sweeps: 4.5:1 or better in every theme on the
    /// metadata plate. 0.40 left "Thinking" at 2.2:1 in light.
    var baseOpacity: Double = 0.72
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaTabActive) private var tabActive
    @ObservedObject private var appActivity = LAAAppActivity.shared
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var anchor = Date()

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    /// Slow text shimmer sweeps stay smooth at 24 fps (15 fps in Low Power)
    /// while cutting foreground AttributeGraph text re-layout cost by ~60%.
    static let standardFrameInterval: TimeInterval = 1.0 / 24.0
    static let lowPowerFrameInterval: TimeInterval = 1.0 / 15.0

    private static let sweepDuration: TimeInterval = 1.25
    private static let pauseDuration: TimeInterval = 0.45
    private static let cycleDuration: TimeInterval = sweepDuration + pauseDuration
    private static let halfBand: CGFloat = 0.18 // 36% beam width

    static func shouldAnimate(
        active: Bool,
        reduceMotion: Bool,
        scenePhase: ScenePhase,
        visibleActive: Bool,
        tabActive: Bool = true
    ) -> Bool {
        active && !reduceMotion && scenePhase == .active && visibleActive && tabActive
    }

    private var shouldAnimate: Bool {
        Self.shouldAnimate(
            active: active,
            reduceMotion: reduceMotion,
            scenePhase: scenePhase,
            visibleActive: appActivity.isVisibleActive,
            tabActive: tabActive
        )
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if !active || reduceMotion {
            content
        } else {
            TimelineView(.animation(minimumInterval: lowPower ? Self.lowPowerFrameInterval : Self.standardFrameInterval, paused: !shouldAnimate)) { context in
                let elapsed = shouldAnimate
                    ? max(0, context.date.timeIntervalSince(anchor)).truncatingRemainder(dividingBy: Self.cycleDuration)
                    : 0.45
                let sweeping = elapsed <= Self.sweepDuration
                let progress = sweeping ? CGFloat(elapsed / Self.sweepDuration) : 1.0
                let center: CGFloat = -0.22 + 1.44 * progress
                let maskBaseOpacity = baseOpacity

                content
                    .mask {
                        Canvas { canvas, size in
                            guard size.width > 0, size.height > 0 else { return }
                            let bounds = Path(CGRect(origin: .zero, size: size))
                            canvas.fill(
                                bounds,
                                with: .color(LAAModelInk.burstCoreWhite.opacity(maskBaseOpacity))
                            )
                            if sweeping {
                                let start = CGPoint(x: size.width * (center - Self.halfBand), y: size.height * 0.5)
                                let end = CGPoint(x: size.width * (center + Self.halfBand), y: size.height * 0.5)
                                let gradient = Gradient(stops: [
                                    .init(color: LAAModelInk.burstCoreWhite.opacity(0.0), location: 0.0),
                                    .init(color: LAAModelInk.burstCoreWhite.opacity(0.45), location: 0.25),
                                    .init(color: LAAModelInk.burstCoreWhite, location: 0.50),
                                    .init(color: LAAModelInk.burstCoreWhite.opacity(0.45), location: 0.75),
                                    .init(color: LAAModelInk.burstCoreWhite.opacity(0.0), location: 1.0),
                                ])
                                canvas.fill(
                                    bounds,
                                    with: .linearGradient(gradient, startPoint: start, endPoint: end)
                                )
                            }
                        }
                    }
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        }
    }
}

/// OS Liquid Glass for a floating control, unified on `laaInteractiveGlass`.
/// With an ID in the cluster's namespace, `glassEffectID` and `.glassEffectTransition`
/// preserve glass identity across pill expand/collapse and jump-button morphing.
private struct LAAFloatingGlass<S: Shape & InsettableShape>: ViewModifier {
    let shape: S
    var id: String? = nil
    var namespace: Namespace.ID? = nil
    @Environment(\.laaBackgroundKind) private var kind
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    @Environment(\.laaWallpaperGround) private var ground

    /// Over a photo the glass alone does not hold the pill's muted words, so
    /// the same plate as the transcript's metadata lies under them.
    private var plate: Color {
        guard kind == .photo else { return .clear }
        let palette = LAAChatReadingTone.palette(dark: scheme == .dark)
        return palette.surface.opacity(LAAChatReadingTone.metadata.opacity(palette, ground: ground))
    }

    func body(content: Content) -> some View {
        content.background(plate, in: shape).laaInteractiveGlass(
            in: shape,
            interactive: true,
            glassID: id,
            namespace: namespace
        )
        .transformEnvironment(\.laaForceReduceTransparency) { if contrast == .increased { $0 = true } }
    }
}

extension View {
    func laaFloatingGlass<S: Shape & InsettableShape>(in shape: S, id: String? = nil, namespace: Namespace.ID? = nil) -> some View {
        modifier(LAAFloatingGlass(shape: shape, id: id, namespace: namespace))
    }
}
#endif
