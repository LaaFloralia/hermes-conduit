#if LAA_BUILD && targetEnvironment(macCatalyst)
import LAAKit
import SwiftUI
import UniformTypeIdentifiers

/// Work › Sessions' detail on the Mac: one or more sessions side by side.
///
/// The panes are laid out from `LAAWorkPaneLayout.frames` and drawn flat, one
/// view per pane keyed by the pane's id. Splitting, closing or moving a pane
/// changes only frames, so the panes that stay keep their scroll position,
/// their half-typed follow-up and their live observation. A zoomed layout
/// draws its one pane: the others are not built at all, so a large layout
/// costs only what is on screen.
struct LAAWorkPaneArea: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Binding var layout: LAAWorkPaneLayout
    let sessions: [LAAWorkSession]
    let projects: [LAAWorkProject]
    let options: LAAWorkSessionOptions?
    @ObservedObject var drafts: ComposerDraftStore
    let canCreate: Bool
    let onNewSession: () -> Void
    var onModalPresentedChange: (Bool) -> Void = { _ in }
    var reviewFocusID: String? = nil

    private struct InitialInstructionTarget: Identifiable {
        let id: String
        let name: String
    }

    @State private var size: CGSize = .zero
    @State private var initialInstructionTarget: InitialInstructionTarget?

    static let space = "laa.work.panes"
    static let gap: CGFloat = 1
    /// The smallest pane that still holds a readable transcript and its
    /// follow-up row, in UIKit points (≈ 260 × 200 Mac points).
    static let minimumWidth: CGFloat = 340
    static let minimumHeight: CGFloat = 260

    private var bounds: CGRect { CGRect(origin: .zero, size: size) }

    static func canSplit(
        _ paneID: String,
        axis: LAAWorkPaneLayout.Axis,
        canSplitLayout: Bool,
        size: CGSize,
        frames: [String: CGRect]
    ) -> Bool {
        guard canSplitLayout else { return false }
        guard let frame = frames[paneID], size != .zero else { return true }
        return axis == .horizontal
            ? frame.width >= Self.minimumWidth * 2 + Self.gap
            : frame.height >= Self.minimumHeight * 2 + Self.gap
    }

    var body: some View {
        let layoutFrames = LAAWorkPaneLayout.frames(layout.root, in: bounds, gap: Self.gap)
        let displayedFrames = layout.zoomedID.map { [$0: bounds] } ?? layoutFrames
        let sessionsByID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let paneCommands = commands(layoutFrames: layoutFrames)
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                LAAColor.separator
                ForEach(layout.panes.filter { displayedFrames[$0.id] != nil }) { pane in
                    let frame = displayedFrames[pane.id] ?? .zero
                    LAAWorkPaneView(
                        pane: pane,
                        size: frame.size,
                        number: layout.number(of: pane.id) ?? 1,
                        listed: pane.sessionID.flatMap { sessionsByID[$0] },
                        sessions: sessions,
                        projects: projects, options: options, drafts: drafts,
                        focused: pane.id == layout.focusedID,
                        many: layout.panes.count > 1,
                        zoomed: layout.zoomedID != nil,
                        canSplitRight: Self.canSplit(pane.id, axis: .horizontal, canSplitLayout: layout.canSplit, size: size, frames: layoutFrames),
                        canSplitDown: Self.canSplit(pane.id, axis: .vertical, canSplitLayout: layout.canSplit, size: size, frames: layoutFrames),
                        canCreate: canCreate,
                        focusReviewer: pane.sessionID != nil && pane.sessionID == reviewFocusID,
                        onFocus: { if layout.focusedID != pane.id { layout.focus(pane.id) } },
                        onSplit: { edge in withAnimation(LAAGlassMotion.event(.bar)) { _ = layout.split(pane.id, edge: edge) } },
                        onClose: { withAnimation(LAAGlassMotion.event(.bar)) { layout.close(pane.id) } },
                        onZoom: { layout.focus(pane.id); withAnimation(LAAGlassMotion.event(.bar)) { layout.toggleZoom() } },
                        onNewSession: { layout.focus(pane.id); onNewSession() },
                        onShowInitialInstruction: { id, name in
                            initialInstructionTarget = InitialInstructionTarget(id: id, name: name)
                        },
                        onDrop: { payload, edge in drop(payload, on: pane.id, edge: edge, layoutFrames: layoutFrames) }
                    )
                    // A replacement gets a fresh navigation stack and heading
                    // registry. Resizing or moving the same pane keeps both.
                    .id(pane.sessionID)
                    .frame(width: max(0, frame.width), height: max(0, frame.height))
                    .offset(x: frame.minX, y: frame.minY)
                }
                if layout.zoomedID == nil {
                    ForEach(LAAWorkPaneLayout.dividers(layout.root, in: bounds, gap: Self.gap), id: \.splitID) { divider in
                        LAAWorkPaneDividerHandle(
                            divider: divider,
                            space: Self.space,
                            gap: Self.gap,
                            minimumWidth: Self.minimumWidth,
                            minimumHeight: Self.minimumHeight,
                            onRatioChange: { ratio in layout.setRatio(divider.splitID, ratio) },
                            onEqualize: { withAnimation(LAAGlassMotion.event(.bar)) { layout.setRatio(divider.splitID, 0.5) } }
                        )
                    }
                }
            }
            // Never interpolate a live transcript's width on every frame of
            // a split/close spring. Commit both panes and dividers together.
            .transaction { $0.animation = nil }
            .coordinateSpace(name: Self.space)
            .onAppear { size = proxy.size }
            .onChange(of: proxy.size) { _, value in size = value }
        }
        .background(LAAColor.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("work.panes")
        .accessibilityValue(Text(verbatim: "\(layout.panes.count)"))
        .laaWorkPaneCommands(paneCommands, enabled: initialInstructionTarget == nil)
        .sheet(item: $initialInstructionTarget) { target in
            LAAWorkInitialInstruction(sessionID: target.id, sessionName: target.name)
                .environmentObject(bridge)
                .laaSheetSize(.page)
        }
        .onChange(of: initialInstructionTarget != nil, initial: true) { _, open in
            onModalPresentedChange(open)
        }
        .onDisappear { onModalPresentedChange(false) }
    }

    // MARK: Operations

    private func drop(
        _ payload: LAAWorkPaneDrag.Payload,
        on paneID: String,
        edge: LAAWorkPaneLayout.Edge?,
        layoutFrames: [String: CGRect]
    ) {
        withAnimation(LAAGlassMotion.event(.bar)) {
            switch (payload, edge) {
            case (.session(let id), nil):
                layout.place(id, in: paneID)
            case (.session(let id), let edge?):
                let axis: LAAWorkPaneLayout.Axis = edge == .leading || edge == .trailing ? .horizontal : .vertical
                if Self.canSplit(paneID, axis: axis, canSplitLayout: layout.canSplit, size: size, frames: layoutFrames) {
                    layout.split(paneID, edge: edge, sessionID: id)
                } else {
                    layout.place(id, in: paneID)
                }
            case (.pane(let source), nil):
                layout.swap(source, paneID)
            case (.pane(let source), let edge?):
                layout.move(source, to: paneID, edge: edge)
            }
        }
    }

    private func commands(layoutFrames: [String: CGRect]) -> LAAWorkPaneCommands {
        let focused = layout.focusedID
        return LAAWorkPaneCommands(
            canSplitRight: Self.canSplit(focused, axis: .horizontal, canSplitLayout: layout.canSplit, size: size, frames: layoutFrames),
            canSplitDown: Self.canSplit(focused, axis: .vertical, canSplitLayout: layout.canSplit, size: size, frames: layoutFrames),
            canClose: layout.panes.count > 1 || layout.focused?.sessionID != nil,
            many: layout.panes.count > 1,
            zoomed: layout.zoomedID != nil,
            split: { edge in withAnimation(LAAGlassMotion.event(.bar)) { _ = layout.split(edge: edge) } },
            close: { withAnimation(LAAGlassMotion.event(.bar)) { layout.close() } },
            next: { layout.focusNext(1) },
            previous: { layout.focusNext(-1) },
            focus: { direction in
                layout.focus(direction, frames: LAAWorkPaneLayout.frames(layout.root, in: bounds, gap: Self.gap))
            },
            toggleZoom: { withAnimation(LAAGlassMotion.event(.bar)) { layout.toggleZoom() } },
            equalize: { withAnimation(LAAGlassMotion.event(.bar)) { layout.equalize() } }
        )
    }
}

/// Keeps divider hover and drag highlight state local so crossing a 10 pt
/// splitter with the pointer never rebuilds the surrounding split panes.
private struct LAAWorkPaneDividerHandle: View {
    let divider: LAAWorkPaneLayout.Divider
    let space: String
    let gap: CGFloat
    let minimumWidth: CGFloat
    let minimumHeight: CGFloat
    let onRatioChange: (CGFloat) -> Void
    let onEqualize: () -> Void

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @State private var hovered = false
    @State private var dragging = false

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    var body: some View {
        let horizontal = divider.axis == .horizontal
        let grab: CGFloat = 10
        let active = hovered || dragging
        let hit = horizontal
            ? CGRect(x: divider.rect.midX - grab / 2, y: divider.rect.minY, width: grab, height: divider.rect.height)
            : CGRect(x: divider.rect.minX, y: divider.rect.midY - grab / 2, width: divider.rect.width, height: grab)
        ZStack {
            Rectangle()
                .fill(active ? LAAColor.link : Color.clear)
                .frame(width: horizontal ? 3 : nil, height: horizontal ? nil : 3)
                .animation(LAAGlassMotion.crossFade(.tactilePress, reduceMotion: reduceMotion), value: active)
        }
        .frame(width: hit.width, height: hit.height)
        .contentShape(Rectangle())
        .offset(x: hit.minX, y: hit.minY)
        .onHover { hovered = $0 }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named(space))
                .onChanged { value in
                    dragging = true
                    let minimum = horizontal ? minimumWidth : minimumHeight
                    onRatioChange(LAAWorkPaneLayout.ratio(for: value.location, divider: divider,
                                                          gap: gap, minimum: minimum))
                }
                .onEnded { _ in dragging = false }
        )
        .onTapGesture(count: 2, perform: onEqualize)
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: LAACopy.paneDivider))
        .accessibilityIdentifier("work.panes.divider.\(divider.splitID)")
        .help(LAACopy.paneDividerHelp)
    }
}

/// One pane: an Orca-style heading — who is working, on which model, in what
/// state — over the session itself, which keeps its own scroll, follow-up
/// field and model controls.
private struct LAAWorkPaneView: View {
    let pane: LAAWorkPaneLayout.Pane
    /// The frame the area gave this pane, which a drop's location is
    /// measured against.
    let size: CGSize
    let number: Int
    /// The list's copy, until the pane's own observation reports.
    let listed: LAAWorkSession?
    let sessions: [LAAWorkSession]
    let projects: [LAAWorkProject]
    let options: LAAWorkSessionOptions?
    @ObservedObject var drafts: ComposerDraftStore
    let focused: Bool
    let many: Bool
    let zoomed: Bool
    let canSplitRight: Bool
    let canSplitDown: Bool
    let canCreate: Bool
    let focusReviewer: Bool
    let onFocus: () -> Void
    let onSplit: (LAAWorkPaneLayout.Edge) -> Void
    let onClose: () -> Void
    let onZoom: () -> Void
    let onNewSession: () -> Void
    let onShowInitialInstruction: (String, String) -> Void
    let onDrop: (LAAWorkPaneDrag.Payload, LAAWorkPaneLayout.Edge?) -> Void

    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @State private var headings = LAAWorkPaneHeadings()
    @State private var dropTarget: LAAWorkPaneDropTarget?

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    private var session: LAAWorkSession? {
        if let top = headings.top { return top.session }
        return listed
    }

    var body: some View {
        VStack(spacing: 0) {
            LAAWorkPaneHeader(
                session: session, sessionID: headings.top?.id ?? pane.sessionID, number: number, options: options,
                avatarPaused: headings.top?.paused ?? true,
                working: headings.top?.working,
                focused: focused, many: many, zoomed: zoomed,
                canSplitRight: canSplitRight, canSplitDown: canSplitDown,
                onSplit: onSplit, onClose: onClose, onZoom: onZoom,
                onShowInitialInstruction: {
                    if let session { onShowInitialInstruction(session.id, session.name) }
                }
            )
            .onDrag { LAAWorkPaneDrag.provider(.pane(pane.id)) } preview: {
                LAAWorkPaneDragPreview(title: session?.name ?? LAACopy.paneEmptyTitle,
                                       model: session?.observed ?? session?.requested,
                                       harness: session.flatMap(LAAHarness.sessionHarness(for:)))
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    // Ghostty dims the splits that don't have the keyboard;
                    // a light veil here, so the focused pane reads first
                    // without the others becoming hard to read.
                    if many && !focused {
                        LAAColor.background.opacity(0.22).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
        }
        .background(LAAColor.surface)
        .overlay { dropOverlay }
        .clipped()
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { onFocus() })
        .onDrop(of: [LAAWorkPaneDrag.type], delegate: LAAWorkPaneDropDelegate(
            paneID: pane.id, size: size, canSplitRight: canSplitRight, canSplitDown: canSplitDown,
            target: $dropTarget, perform: onDrop))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("work.pane.\(number)")
        .accessibilityValue(Text(verbatim: focused ? LAACopy.paneFocusedValue : ""))
        .accessibilityAddTraits(focused ? .isSelected : [])
    }

    @ViewBuilder private var content: some View {
        if let id = pane.sessionID {
            NavigationStack {
                LAAWorkSessionDetail(id: id, projects: projects, workspaces: [], drafts: drafts,
                                     seed: listed, initialChildren: sessions.filter { $0.parentId == id },
                                     cacheDeviceID: bridge.deviceID,
                                     focusReviewer: focusReviewer) { entry, visible in
                    headings.update(entry, visible: visible)
                }
                    // The pane's heading names the session; the bar would
                    // repeat it in every pane.
                    .toolbar(.hidden, for: .navigationBar)
            }
        } else {
            VStack(spacing: LAASpacing.x3) {
                Image(systemName: "rectangle.dashed")
                    .font(.system(size: LAAControl.Mac.primary.height, weight: .light))
                    .foregroundStyle(LAAColor.secondaryText)
                    .accessibilityHidden(true)
                Text(verbatim: LAACopy.paneEmptyTitle)
                    .font(LAAType.employeeName)
                    .foregroundStyle(LAAColor.text)
                Text(verbatim: LAACopy.paneEmptyMessage)
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .multilineTextAlignment(.center)
                if canCreate {
                    Button(action: onNewSession) {
                        Label { Text(verbatim: LAACopy.paneNewSession) } icon: { Image(systemName: "plus") }
                            .laaTextStyle(.secondary).fontWeight(.semibold)
                    }
                    .laaGlassButton()
                    .padding(.top, LAASpacing.x2)
                    .accessibilityIdentifier("work.pane.\(number).new")
                }
            }
            .padding(LAASpacing.x6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LAAColor.background)
            .accessibilityIdentifier("work.pane.\(number).empty")
        }
    }

    /// Where a drop will land: the half of the pane it splits off, or the
    /// whole pane when it replaces (or trades places with) what is shown.
    @ViewBuilder private var dropOverlay: some View {
        if let dropTarget {
            GeometryReader { proxy in
                let rect = dropTarget.rect(in: proxy.size)
                RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                    .fill(LAAColor.link.opacity(0.12))
                    .overlay(RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                        .stroke(LAAColor.link, lineWidth: 2))
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
                    .animation(LAAGlassMotion.spring(.tactilePress, reduceMotion: reduceMotion), value: dropTarget)
            }
            .padding(LAASpacing.x2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// The pane's heading. The focused pane carries the link colour on its top
/// edge and the selection tint, as the sidebar marks its selected row.
private struct LAAWorkPaneHeader: View {
    let session: LAAWorkSession?
    let sessionID: String?
    let number: Int
    let options: LAAWorkSessionOptions?
    let avatarPaused: Bool
    var working: LAAWorkingStatus? = nil
    let focused: Bool
    let many: Bool
    let zoomed: Bool
    let canSplitRight: Bool
    let canSplitDown: Bool
    let onSplit: (LAAWorkPaneLayout.Edge) -> Void
    let onClose: () -> Void
    let onZoom: () -> Void
    let onShowInitialInstruction: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.laaForceReduceMotion) private var forceStill
    @Environment(\.laaTabActive) private var tabActive
    @Environment(\.laaVisibleActive) private var visibleActive
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    private var activityObscured: Bool { !focused || avatarPaused }
    private var still: Bool { reduceMotion || forceStill || lowPower || activityObscured || !tabActive || !visibleActive }

    var body: some View {
        HStack(spacing: LAASpacing.x2) {
            Button(action: onShowInitialInstruction) {
                identity.frame(maxWidth: .infinity, alignment: .leading).laaControlHitTarget()
            }
                .buttonStyle(.plain)
                .disabled(session == nil)
                .accessibilityLabel(Text(verbatim: paneAccessibilityLabel))
                .accessibilityHint(Text(verbatim: "Show First Prompt"))
                .accessibilityIdentifier("work.pane.initialInstruction")
            if canSplitRight || canSplitDown || many || sessionID != nil { controls }
        }
        .padding(.leading, LAASpacing.x3)
        .padding(.trailing, LAASpacing.x2)
        .frame(minHeight: LAASpacing.minimumTouchTarget + LAASpace.s8)
        .background(focused && many ? LAAColor.selectionFill : LAAColor.background)
        .overlay(alignment: .top) {
            if focused && many { Rectangle().fill(LAAColor.link).frame(height: 2).accessibilityHidden(true) }
        }
        .overlay(alignment: .bottom) { Rectangle().fill(LAAColor.separator).frame(height: 1).accessibilityHidden(true) }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("work.pane.\(number).header")
    }

    private var model: LAAWorkModel? { session?.observed ?? session?.requested }

    private var paneAccessibilityLabel: String {
        guard let session else { return "" }
        if let colabText = session.colab?.accessibilityDescription() {
            return session.name + "、" + colabText
        }
        return session.name
    }

    @ViewBuilder private var identity: some View {
        HStack(spacing: LAASpacing.x2) {
            if many { LAAWorkPaneBadge(value: .init(number: number, focused: focused)) }
            if let session {
                // Reuse the mark column, not a second title or toolbar. Only
                // the focused pane runs a loop, even with six splits open.
                VStack(spacing: -6) {
                    LAAWorkHeaderAvatar(session: session, size: 36, obscured: !focused || avatarPaused)
                    LAAHarnessMark(harness: LAAHarness.sessionHarness(for: session), size: 24)
                }
                .padding(.bottom, LAASpace.s4)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: LAASpacing.x1) {
                        Text(verbatim: session.name)
                            .laaTextStyle(.body).fontWeight(.semibold)
                            .foregroundStyle(LAAColor.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("work.pane.\(number).title")
                        LAAWorkRefLabel(ref: session.ref)
                        LAAWorkColabInlineBadge(colab: session.colab)
                    }
                    HStack(spacing: 0) {
                        if let working {
                            HStack(spacing: LAASpace.s4) {
                                LAAOrbView(state: working.orb, diameter: LAAHeaderActivityLayout.orbSize(typeSize), isOnScreen: !still)
                                    .layoutPriority(2)
                                    .accessibilityHidden(true)
                                Text(verbatim: working.word)
                                    .fontWeight(.medium)
                                    .foregroundStyle(LAAColor.text)
                                    .lineLimit(1)
                                    .contentTransition(still ? .identity : .opacity)
                                    .modifier(LAAShimmerTextModifier(active: !still && contrast != .increased, baseOpacity: 0.85))
                                    .accessibilityLabel(Text(verbatim: working.spokenWord))
                                if let start = working.startedAt {
                                    LAAWorkingElapsed(startedAt: start, obscured: activityObscured)
                                }
                            }
                            .fixedSize(horizontal: true, vertical: false)
                            let meta = modelStatus(session)
                            if !meta.isEmpty {
                                Text(verbatim: " · " + meta)
                                    .foregroundStyle(LAAColor.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        } else {
                            Text(verbatim: LAAWorkPresentation.phaseSymbol(session.needsDecision ? "awaiting_decision" : session.phase))
                                .foregroundStyle(LAAWorkSessionStyle.statusColor(session.needsDecision ? "awaiting_decision" : session.phase))
                            Text(verbatim: " " + status(session))
                                .foregroundStyle(LAAColor.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        // The effort is always beside the model, whole.
                        if let effort = session.observed?.effort, LAAWorkSessionStyle.appliedModel(session, options: options) != nil {
                            Text(verbatim: "  ")
                            LAAEffortLabel(effort: effort, current: session.observation?.available != false)
                        }
                        if let mismatch = LAAWorkSessionStyle.mismatch(session, options: options) {
                            Text(verbatim: "  ")
                            // Same mark as the transcript's mismatch line (12 pt note, semibold):
                            // `.imageScale(.small)` drew it at about 6 pt (iPhone findings 2026-11).
                            Image(systemName: "triangle.fill").laaTextStyle(.note).fontWeight(.semibold)
                                .foregroundStyle(LAAColor.attention)
                                .accessibilityHidden(true)
                            Text(verbatim: " 依頼 " + mismatch.requested)
                                .foregroundStyle(LAAColor.secondaryText)
                                .lineLimit(1).fixedSize()
                                .help("依頼 \(mismatch.requested) → 実行 \(mismatch.running)" + (mismatch.seen.map { "（\($0)）" } ?? ""))
                        }
                    }
                    .laaTextStyle(.note)
                    .animation(LAAGlassMotion.spring(.snappy, reduceMotion: still), value: working?.word)
                    .animation(LAAGlassMotion.spring(.snappy, reduceMotion: still), value: working?.startedAt == nil)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("work.pane.\(number).status")
                }
            } else if sessionID != nil {
                LAALoadingDots()
            } else {
                Text(verbatim: LAACopy.paneEmptyHeading)
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            }
        }
        .accessibilityElement(children: .combine)
        .help(session?.name ?? LAACopy.paneEmptyHeading)
    }

    /// Model and account suffix for a pane's status line.
    private func modelStatus(_ session: LAAWorkSession) -> String {
        let model: String?
        if LAAWorkSessionStyle.appliedModel(session, options: options) != nil, let observed = session.observed {
            model = LAAWorkSessionStyle.modelName(observed.model, provider: observed.provider, options: options)
                ?? LAAWorkSessionStyle.providerName(observed.provider, model: observed.model)
        } else {
            model = LAAWorkSessionStyle.model(session, options: options)
        }
        return [model, LAAWorkSessionStyle.accountLabel(session.account)].compactMap { $0 }.joined(separator: " · ")
    }

    /// Phase first, then the model the pane is on: the two things the owner
    /// scans across panes. The effort follows as its own mark.
    private func status(_ session: LAAWorkSession) -> String {
        let phase = LAAWorkPresentation.phase(session.needsDecision ? "awaiting_decision" : session.phase)
        let meta = modelStatus(session)
        return meta.isEmpty ? phase : phase + " · " + meta
    }

    private var controls: some View {
        HStack(spacing: 0) {
            // A split that wouldn't fit isn't offered: a narrow pane keeps
            // its heading for the name rather than for greyed buttons.
            if canSplitRight {
                control("rectangle.split.2x1", LAACopy.paneSplitRight, shortcut: "⌘D", id: "splitRight") { onSplit(.trailing) }
            }
            if canSplitDown {
                control("rectangle.split.1x2", LAACopy.paneSplitDown, shortcut: "⇧⌘D", id: "splitDown") { onSplit(.bottom) }
            }
            if many {
                control(zoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                        zoomed ? LAACopy.paneUnzoom : LAACopy.paneZoom, shortcut: "⇧⌘↩", id: "zoom", action: onZoom)
            }
            if many || sessionID != nil {
                control("xmark", many ? LAACopy.paneClose : LAACopy.paneClear, shortcut: "⇧⌘W", id: "close", action: onClose)
            }
        }
        .padding(.horizontal, LAASpace.s4)
    }

    private func control(_ symbol: String, _ title: String, shortcut: String, id: String,
                         action: @escaping () -> Void) -> some View {
        LAAChromeIconButton(systemName: symbol, label: title, identifier: "work.pane.\(number).\(id)",
                            tint: LAAColor.text, action: action)
            .help("\(title) (\(shortcut))")
    }
}

/// What dragging a pane's heading or a list row shows under the pointer.
struct LAAWorkPaneDragPreview: View {
    let title: String
    let model: LAAWorkModel?
    var harness: LAAHarness? = nil

    var body: some View {
        HStack(spacing: LAASpacing.x2) {
            LAAHarnessMark(harness: harness ?? LAAHarness.work(model?.provider), size: 20)
            Text(verbatim: title).laaTextStyle(.secondary).fontWeight(.semibold)
                .foregroundStyle(LAAColor.text).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, LAASpacing.x3)
        .padding(.vertical, LAASpacing.x2)
        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous).strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule))
    }
}

// MARK: - Drag and drop

/// Drags inside the window carry an id of this app's own type, which only
/// this process reads: a text field never takes one as typed text.
enum LAAWorkPaneDrag {
    enum Payload: Equatable {
        case session(String)
        case pane(String)
    }

    static let type = UTType(exportedAs: "com.laa-inc.laa.work-pane")

    /// What is being dragged now. The provider only announces the type; the
    /// payload stays in memory, so a drop never waits on a load.
    @MainActor static var current: Payload?

    @MainActor static func provider(_ payload: Payload) -> NSItemProvider {
        current = payload
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) { done in
            done(Data(), nil)
            return nil
        }
        return provider
    }
}

/// The part of a pane a drop is over: its centre or one of its edges.
enum LAAWorkPaneDropTarget: Equatable {
    case center
    case edge(LAAWorkPaneLayout.Edge)

    var edge: LAAWorkPaneLayout.Edge? {
        if case .edge(let edge) = self { return edge }
        return nil
    }

    func rect(in size: CGSize) -> CGRect {
        switch self {
        case .center: return CGRect(origin: .zero, size: size)
        case .edge(.leading): return CGRect(x: 0, y: 0, width: size.width / 2, height: size.height)
        case .edge(.trailing): return CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height)
        case .edge(.top): return CGRect(x: 0, y: 0, width: size.width, height: size.height / 2)
        case .edge(.bottom): return CGRect(x: 0, y: size.height / 2, width: size.width, height: size.height / 2)
        }
    }
}

private struct LAAWorkPaneDropDelegate: DropDelegate {
    let paneID: String
    let size: CGSize
    let canSplitRight: Bool
    let canSplitDown: Bool
    @Binding var target: LAAWorkPaneDropTarget?
    let perform: (LAAWorkPaneDrag.Payload, LAAWorkPaneLayout.Edge?) -> Void

    @MainActor private var payload: LAAWorkPaneDrag.Payload? {
        // A pane dropped on itself has nowhere to go.
        guard let current = LAAWorkPaneDrag.current, current != .pane(paneID) else { return nil }
        return current
    }

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [LAAWorkPaneDrag.type])
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        MainActor.assumeIsolated {
            guard payload != nil else { target = nil; return DropProposal(operation: .forbidden) }
            let region = region(info.location)
            if target != region { target = region }
            return DropProposal(operation: .move)
        }
    }

    func dropExited(info: DropInfo) {
        MainActor.assumeIsolated { target = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        MainActor.assumeIsolated {
            defer { target = nil; LAAWorkPaneDrag.current = nil }
            guard let payload else { return false }
            perform(payload, region(info.location).edge)
            return true
        }
    }

    /// An edge only where the pane has room to split that way; otherwise the
    /// drop replaces, and the highlight says so before the button is let go.
    private func region(_ location: CGPoint) -> LAAWorkPaneDropTarget {
        guard let edge = LAAWorkPaneLayout.dropEdge(at: location, in: size) else { return .center }
        let fits = edge == .leading || edge == .trailing ? canSplitRight : canSplitDown
        return fits ? .edge(edge) : .center
    }
}

#if DEBUG
/// `-laa-work-panes ses_a,ses_b:v,ses_c` opens those sessions in panes, each
/// split to the right of the previous one, or under it with `:v`; `-` is an
/// empty pane. `-laa-work-pane-focus 2` focuses the second and
/// `-laa-work-pane-zoom` zooms it. For `scripts/laa/mac-screens.sh`, which
/// photographs the window without driving the mouse. A release build has no
/// such arguments.
enum LAAWorkPanePreset {
    static var launched: LAAWorkPaneLayout? {
        let arguments = ProcessInfo.processInfo.arguments
        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        guard let raw = value("-laa-work-panes") else { return nil }
        var layout = LAAWorkPaneLayout()
        for (index, item) in raw.split(separator: ",").enumerated() {
            let parts = item.split(separator: ":")
            let id = parts.first.map(String.init).flatMap { $0 == "-" ? nil : $0 }
            if index == 0 {
                if let id { layout.open(id) }
            } else {
                layout.split(edge: parts.dropFirst().first == "v" ? .bottom : .trailing, sessionID: id)
            }
        }
        if let focus = value("-laa-work-pane-focus").flatMap(Int.init), layout.panes.indices.contains(focus - 1) {
            layout.focus(layout.panes[focus - 1].id)
        }
        if arguments.contains("-laa-work-pane-zoom") { layout.toggleZoom() }
        return layout
    }
}
#endif

// MARK: - Menu commands

/// What the Pane menu can do in the pane area the window shows.
struct LAAWorkPaneCommands: Equatable {
    final class Handlers {
        var split: (LAAWorkPaneLayout.Edge) -> Void
        var close: () -> Void
        var next: () -> Void
        var previous: () -> Void
        var focus: (LAAWorkPaneLayout.Direction) -> Void
        var toggleZoom: () -> Void
        var equalize: () -> Void
        init(split: @escaping (LAAWorkPaneLayout.Edge) -> Void = { _ in },
             close: @escaping () -> Void = {},
             next: @escaping () -> Void = {},
             previous: @escaping () -> Void = {},
             focus: @escaping (LAAWorkPaneLayout.Direction) -> Void = { _ in },
             toggleZoom: @escaping () -> Void = {},
             equalize: @escaping () -> Void = {}) {
            self.split = split
            self.close = close
            self.next = next
            self.previous = previous
            self.focus = focus
            self.toggleZoom = toggleZoom
            self.equalize = equalize
        }
    }

    var canSplitRight: Bool
    var canSplitDown: Bool
    var canClose: Bool
    var many: Bool
    var zoomed: Bool
    let handlers: Handlers

    var split: (LAAWorkPaneLayout.Edge) -> Void { { handlers.split($0) } }
    var close: () -> Void { { handlers.close() } }
    var next: () -> Void { { handlers.next() } }
    var previous: () -> Void { { handlers.previous() } }
    var focus: (LAAWorkPaneLayout.Direction) -> Void { { handlers.focus($0) } }
    var toggleZoom: () -> Void { { handlers.toggleZoom() } }
    var equalize: () -> Void { { handlers.equalize() } }

    init(canSplitRight: Bool,
         canSplitDown: Bool,
         canClose: Bool,
         many: Bool,
         zoomed: Bool,
         split: @escaping (LAAWorkPaneLayout.Edge) -> Void,
         close: @escaping () -> Void,
         next: @escaping () -> Void,
         previous: @escaping () -> Void,
         focus: @escaping (LAAWorkPaneLayout.Direction) -> Void,
         toggleZoom: @escaping () -> Void,
         equalize: @escaping () -> Void) {
        self.canSplitRight = canSplitRight
        self.canSplitDown = canSplitDown
        self.canClose = canClose
        self.many = many
        self.zoomed = zoomed
        self.handlers = Handlers(
            split: split,
            close: close,
            next: next,
            previous: previous,
            focus: focus,
            toggleZoom: toggleZoom,
            equalize: equalize
        )
    }

    init(copying other: LAAWorkPaneCommands, handlers: Handlers) {
        self.canSplitRight = other.canSplitRight
        self.canSplitDown = other.canSplitDown
        self.canClose = other.canClose
        self.many = other.many
        self.zoomed = other.zoomed
        self.handlers = handlers
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.canSplitRight == rhs.canSplitRight
            && lhs.canSplitDown == rhs.canSplitDown
            && lhs.canClose == rhs.canClose
            && lhs.many == rhs.many
            && lhs.zoomed == rhs.zoomed
            && lhs.handlers === rhs.handlers
    }
}

private struct LAAWorkPaneCommandsKey: FocusedValueKey {
    typealias Value = LAAWorkPaneCommands
}

extension FocusedValues {
    var laaWorkPaneCommands: LAAWorkPaneCommands? {
        get { self[LAAWorkPaneCommandsKey.self] }
        set { self[LAAWorkPaneCommandsKey.self] = newValue }
    }
}

private struct LAAWorkPaneCommandsModifier: ViewModifier {
    let commands: LAAWorkPaneCommands
    @State private var handlers = LAAWorkPaneCommands.Handlers()

    func body(content: Content) -> some View {
        handlers.split = commands.handlers.split
        handlers.close = commands.handlers.close
        handlers.next = commands.handlers.next
        handlers.previous = commands.handlers.previous
        handlers.focus = commands.handlers.focus
        handlers.toggleZoom = commands.handlers.toggleZoom
        handlers.equalize = commands.handlers.equalize
        return content.focusedSceneValue(
            \.laaWorkPaneCommands,
            LAAWorkPaneCommands(copying: commands, handlers: handlers)
        )
    }
}

private struct LAAWorkPaneCommandsWriter: View {
    let commands: LAAWorkPaneCommands
    let enabled: Bool
    @Environment(\.laaMacModalPresented) private var modalPresented

    var body: some View {
        if enabled && !modalPresented {
            Color.clear
                .frame(width: 0, height: 0)
                .modifier(LAAWorkPaneCommandsModifier(commands: commands))
                .accessibilityHidden(true)
        }
    }
}

extension View {
    func laaWorkPaneCommands(_ commands: LAAWorkPaneCommands, enabled: Bool = true) -> some View {
        background {
            LAAWorkPaneCommandsWriter(commands: commands, enabled: enabled)
        }
    }
}

/// The Pane menu: Ghostty's split keys, in a menu of their own so each one is
/// written once and shows its shortcut.
struct LAAWorkPaneMenu: Commands {
    @FocusedValue(\.laaWorkPaneCommands) private var panes

    var body: some Commands {
        CommandMenu(LAACopy.paneMenu) {
            Button(LAACopy.paneSplitRight) { panes?.split(.trailing) }
                .keyboardShortcut("d", modifiers: .command)
                .disabled(panes?.canSplitRight != true)
            Button(LAACopy.paneSplitDown) { panes?.split(.bottom) }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(panes?.canSplitDown != true)
            Divider()
            Button(LAACopy.paneNext) { panes?.next() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(panes?.many != true)
            Button(LAACopy.panePrevious) { panes?.previous() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(panes?.many != true)
            Button(LAACopy.paneFocusLeft) { panes?.focus(.left) }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(panes?.many != true)
            Button(LAACopy.paneFocusRight) { panes?.focus(.right) }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(panes?.many != true)
            Button(LAACopy.paneFocusUp) { panes?.focus(.up) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                .disabled(panes?.many != true)
            Button(LAACopy.paneFocusDown) { panes?.focus(.down) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                .disabled(panes?.many != true)
            Divider()
            Button(panes?.zoomed == true ? LAACopy.paneUnzoom : LAACopy.paneZoom) { panes?.toggleZoom() }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(panes?.many != true)
            Button(LAACopy.paneEqualize) { panes?.equalize() }
                .keyboardShortcut("=", modifiers: [.command, .control])
                .disabled(panes?.many != true || panes?.zoomed == true)
            Divider()
            Button(panes?.many == false ? LAACopy.paneClear : LAACopy.paneClose) { panes?.close() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(panes?.canClose != true)
        }
    }
}

extension LAACopy {
    static let paneMenu = "Panes"
    static let paneSplitRight = "Split Right"
    static let paneSplitDown = "Split Down"
    static let paneNext = "Next Pane"
    static let panePrevious = "Previous Pane"
    static let paneFocusLeft = "Left Pane"
    static let paneFocusRight = "Right Pane"
    static let paneFocusUp = "Upper Pane"
    static let paneFocusDown = "Lower Pane"
    static let paneZoom = "Expand Pane"
    static let paneUnzoom = "Restore Pane"
    static let paneEqualize = "Equalize Panes"
    static let paneClose = "Close Pane"
    static let paneClear = "Close Session"
    static let paneDivider = "Pane Divider"
    static let paneDividerHelp = "ドラッグで大きさを変更・ダブルクリックで等分"
    static let paneEmptyTitle = "セッションを選んでください。"
    static let paneEmptyMessage = "左の一覧から選ぶか、ここへドラッグします。"
    static let paneEmptyHeading = "Empty Pane"
    static let paneNewSession = "New Session"
    static let paneFocusedValue = "Selected"
    static let paneOpenRight = "Split Right"
    static let paneOpenBelow = "Split Below"
}
#endif
