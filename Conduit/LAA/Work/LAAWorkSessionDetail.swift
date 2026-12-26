#if LAA_BUILD
import SwiftUI
import LAAKit
import os

private struct LAAWorkScrollHeightReader: ViewModifier {
    let onChange: (CGFloat) -> Void

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.contentSize.height
            } action: { _, height in
                onChange(height)
            }
        } else {
            content
        }
    }
}

/// How a Session transcript selects text, the same way Chat does (2026-12-11).
/// Before, every Markdown paragraph and list item of a reply was its own text
/// view and the page mounted no cross-block selection chrome: a drag over
/// several lines crossed views, the coordinator took the selection and
/// dismissed the native menu, and with no pill to copy it the owner's copy
/// reached only one view's range, so the lines in the other views dropped out.
enum LAAWorkTranscriptSelection {
    /// A reply's consecutive paragraphs, headings and lists share one text view.
    static let joinsProseRuns = true
}

private struct LAAWorkContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Where the transcript should be placed. The iOS 18 path pairs `ScrollViewReader`
/// with live `ScrollGeometry` offset tracking; iOS 17 keeps the height-based proxy.
private struct LAAWorkScrollRequest: Equatable {
    var target: LAAWorkScrollTarget = .top
    var token = 0
    mutating func move(to target: LAAWorkScrollTarget) {
        self.target = target
        token &+= 1
    }
}

/// Non-observable controller keeping geometry state off SwiftUI's view-body graph
/// so scroll ticks never trigger full transcript body re-evaluations unless
/// `showsJump` itself transitions.
@MainActor
private final class LAAWorkScrollController {
    var state = LAAWorkTranscriptScrollState()
    var latestGeometry: LAAWorkTranscriptGeometry?
    var isInteracting = false
    var isIdle = true
}

/// iOS 18 placement. Measures offset and content/viewport heights through
/// `onScrollGeometryChange` so streaming updates never get cut off under the
/// floating working pill or composer.
/// User scrolling is observed via `onScrollPhaseChange` (never a SwiftUI
/// `DragGesture`, which attaches a `UIKitResponderGestureRecognizer` that
/// blocks UINavigationController interactive pop and edge-swipe back).
@available(iOS 18.0, *)
private struct LAAWorkPositionedScroll<Content: View>: View {
    @MainActor
    private final class ObserverState {
        var scrollPhase: ScrollPhase = .idle
        var latestGeometry: LAAWorkTranscriptGeometry?
    }

    let request: LAAWorkScrollRequest
    let onGeometry: (LAAWorkTranscriptGeometry, Bool, Bool) -> Void
    let onDrag: () -> Void
    let refresh: () async -> Void
    @ViewBuilder let content: () -> Content
    @State private var observer = ObserverState()

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView { content() }
                .scrollDismissesKeyboard(.interactively)
                .onScrollGeometryChange(for: LAAWorkTranscriptGeometry.self) { value in
                    LAAWorkTranscriptGeometry(
                        contentHeight: value.contentSize.height,
                        containerHeight: value.containerSize.height,
                        contentOffsetY: value.contentOffset.y,
                        bottomInset: value.contentInsets.bottom
                    )
                } action: { _, value in
                    observer.latestGeometry = value
                    onGeometry(value, observer.scrollPhase == .interacting, observer.scrollPhase == .idle)
                }
                .onScrollPhaseChange { _, phase in
                    observer.scrollPhase = phase
                    if phase == .interacting {
                        onDrag()
                    } else if phase == .idle, let latest = observer.latestGeometry {
                        onGeometry(latest, false, true)
                    }
                }
                .refreshable { await refresh() }
                .onChange(of: request) { _, value in
                    switch value.target {
                    case .top:
                        proxy.scrollTo("top-start", anchor: .top)
                    case .bottom:
                        proxy.scrollTo("bottom-end", anchor: .bottom)
                    case .decision:
                        proxy.scrollTo("decision-start", anchor: .top)
                    case .message(let id):
                        proxy.scrollTo(id, anchor: .top)
                    }
                }
        }
    }
}

/// iOS 17 drag observer that listens directly to the enclosing `UIScrollView`'s
/// own `panGestureRecognizer` without adding a competing SwiftUI `DragGesture`.
private struct LAAWorkLegacyScrollDragObserver: UIViewRepresentable {
    let onDrag: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onDrag: onDrag) }

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.onWindowChange = { [weak coordinator = context.coordinator, weak view] in
            guard let coordinator, let view else { return }
            coordinator.attachIfNeeded(from: view)
        }
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        context.coordinator.onDrag = onDrag
        context.coordinator.attachIfNeeded(from: uiView)
    }

    static func dismantleUIView(_ uiView: ProbeView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class ProbeView: UIView {
        var onWindowChange: (() -> Void)?
        override func didMoveToWindow() { super.didMoveToWindow(); onWindowChange?() }
        override func didMoveToSuperview() { super.didMoveToSuperview(); onWindowChange?() }
    }

    final class Coordinator: NSObject {
        var onDrag: () -> Void
        private weak var scrollView: UIScrollView?

        init(onDrag: @escaping () -> Void) { self.onDrag = onDrag }

        func attachIfNeeded(from view: UIView) {
            var candidate: UIView? = view.superview
            while let current = candidate, !(current is UIScrollView) {
                candidate = current.superview
            }
            guard let found = candidate as? UIScrollView, found !== scrollView else { return }
            detach()
            found.panGestureRecognizer.addTarget(self, action: #selector(handlePan(_:)))
            scrollView = found
        }

        func detach() {
            scrollView?.panGestureRecognizer.removeTarget(self, action: #selector(handlePan(_:)))
            scrollView = nil
        }

        @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
            if recognizer.state == .began { onDrag() }
        }
    }
}

/// During a push or an interactive pop two details can be on screen. The
/// deepest visible route owns the pane, even before its first record lands.
struct LAAWorkPaneHeadings {
    struct Entry: Equatable {
        let depth: Int
        let id: String
        let session: LAAWorkSession?
        let paused: Bool
        var working: LAAWorkingStatus? = nil
    }

    private var levels: [Int: Entry] = [:]
    var top: Entry? { levels.values.max { $0.depth < $1.depth } }

    mutating func update(_ entry: Entry, visible: Bool) {
        if visible {
            levels[entry.depth] = entry
        } else if levels[entry.depth]?.id == entry.id {
            levels[entry.depth] = nil
        }
    }
}

/// One projection for both edges of a Work Session detail, mirroring `LAAChatTurn`:
/// the running turn's thinking/phase indicator lives inside the top header label,
/// while active/relevant subagents remain in the bottom-center overlay.
struct LAAWorkTurn: Equatable {
    let header: LAAWorkingStatus?
    let composer: LAAWorkingStatus?

    init(
        session: LAAWorkSession,
        canStop: Bool,
        compacting: Bool,
        messages: [LAAWorkConversationMessage],
        workChildren: [LAAWorkSession],
        options: LAAWorkSessionOptions?
    ) {
        let start = LAAWorkChildren.turnStart(messages)
        let parentEnded = session.isArchived || ["closed", "retired"].contains(session.phase)
        let mapped = parentEnded ? [] : workChildren.map { LAAWorkChildren.child($0, options: options) }
        let word = compacting ? LAAWorkPresentation.compacting : LAAWorkPresentation.phase(session.phase)

        if canStop {
            // A turn has exactly one clock. When subagents are active, it sits
            // beside the agent count in the bottom-center subagent pill.
            header = LAAWorkingStatus(
                word: word,
                startedAt: mapped.isEmpty ? start : nil,
                orb: .thinking,
                children: mapped
            )
            composer = mapped.isEmpty ? nil : LAAWorkingStatus(
                word: word,
                startedAt: start,
                orb: .thinking,
                children: mapped,
                agentsOnly: true
            )
        } else {
            header = nil
            composer = mapped.isEmpty ? nil : LAAWorkingStatus(
                word: LAAWorkPresentation.phase(session.phase),
                startedAt: nil,
                orb: .idle,
                children: mapped,
                agentsOnly: true
            )
        }
    }

    func bottomRoom(typeSize: DynamicTypeSize) -> CGFloat {
        guard let composer else { return 1 }
        return LAAWorkingControlMetrics.coverage(children: composer.children.count, typeSize: typeSize)
    }
}

struct LAAWorkSessionDetail: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.laaDesktop) private var laaDesktop
    /// The working capsule's height follows the text size (the transcript's end room).
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var drafts: ComposerDraftStore
    let id: String
    let projects: [LAAWorkProject]
    let workspaces: [LAAWorkWorkspace]
    @State private var showingInitialInstruction = false
    @State private var session: LAAWorkSession?
    @State private var events: [LAAWorkEvent] = []
    @State private var messages: [LAAWorkConversationMessage] = []
    @State private var historyReady = false
    /// Preserves expanded/collapsed owner prompt state across LazyVStack recycling.
    @State private var rowDisclosure = ChatRowDisclosure()
    /// Older pages are offered above the newest one, as in Chat.
    @State private var canLoadOlder = false
    @State private var backfilled = false
    @State private var automaticPrefix = false
    @State private var recentAttempt: String?
    @State private var loadingOlder = false
    /// The provider is compacting the conversation's context now.
    @State private var compacting = false
    /// Messages this device sent that the conversation does not show yet: a
    /// follow-up the Bridge holds until the running turn ends is not in
    /// Paseo's history, so without these it looked lost, pictures and all.
    @State private var sentEchoes: [LAAWorkSentEcho] = []
    @State private var lastDetailData: Data?
    private struct HistoryFingerprint: Equatable {
        let count: Int
        let firstID: String?
        let lastID: String?
        let lastRole: String?
        let lastTextCount: Int
        let lastTimestamp: String?
        let lastImagesCount: Int
        let lastModel: LAAWorkModel?

        init(_ items: [LAAWorkConversationMessage]) {
            self.count = items.count
            self.firstID = items.first?.id
            self.lastID = items.last?.id
            self.lastRole = items.last?.role
            self.lastTextCount = items.last?.text.utf8.count ?? 0
            self.lastTimestamp = items.last?.timestamp
            self.lastImagesCount = items.last?.images?.count ?? 0
            self.lastModel = items.last?.model
        }
    }

    @State private var lastHistoryFingerprint: HistoryFingerprint?
    @State private var detailETag: String?
    @State private var historyETag: String?
    @State private var detailFromCacheOrLive = false
    @State private var conversationUnavailable = false
    @State private var cursor: String?
    @State private var notice: String?
    @State private var failure: String?
    @State private var stopping = false
    @State private var historyGapSeen = false
    @State private var observationEpoch = 0
    @State private var appliedObservationEpoch = 0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.laaTabActive) private var tabActive
    @Environment(\.laaBehindSettingsCard) private var behindSettingsCard
    @State private var transcriptVisible = false
    @State private var poll = LAAWorkTranscriptPoll()
    @State private var snapshotInFlight = false
    @State private var cacheIdentity: String?
    /// This session's children (`parentId`), for the working pill and the
    /// subagent cards; read at most every `childrenInterval` seconds.
    @State private var workChildren: [LAAWorkSession] = []
    @State private var childrenReadAt: Date?
    @State private var openedChildID: String?
    @State private var showingChildren = false
    @State private var showingLauncher = false
    /// True once the transcript can be placed: the cached copy counts, so a
    /// remembered conversation opens at its bottom without waiting for the Mac.
    @State private var openingReady = false
    @State private var contentHeight: CGFloat = 0
    @State private var scrollContentHeight: CGFloat = 0
    @State private var viewportHeight: CGFloat = 0
    @State private var scrollController = LAAWorkScrollController()
    @State private var showsJump = false
    @State private var scrollRequest = LAAWorkScrollRequest()
    @State private var screenWidth: CGFloat = 0
    @State private var options: LAAWorkSessionOptions?
    @State private var changingEffort = false
    @State private var changingFast = false
    @State private var effortNotice: String?
    /// The last message the owner asked to quote into the follow-up field.
    @State private var quote: LAAWorkQuoteRequest?
    @AppStorage(ChatTypography.preferenceKey) private var responseSize = ChatTypography.defaultSize.rawValue
    /// A held or failed follow-up is being re-sent or withdrawn.
    @State private var heldBusy = false
    @State private var heldNotice: String?
    /// A withdrawn follow-up that could not go back into a non-empty draft.
    @State private var withdrawnText: String?
    /// A withdrawn follow-up put back into the (empty) field.
    @State private var restoreRequest: LAAWorkQuoteRequest?
    @State private var openSignpost: OSSignpostIntervalState?
    @State private var fmpSignpost: LAAPerfSignpost.Interval?
    @State private var historySignpost: LAAPerfSignpost.Interval?
    @State private var lastMessagePreview: LAAWorkLastMessagePreview?
    private static let signposter = OSSignposter(subsystem: "com.laa.hortensia", category: "Work")
    /// The list row the page was opened from, shown until the first read
    /// (BUS-575). Never cached: the first read replaces it.
    let seed: LAAWorkSession?
    private let cacheDeviceID: String?

    let paneDepth: Int
    let focusReviewer: Bool
    let onSession: ((LAAWorkPaneHeadings.Entry, Bool) -> Void)?

    init(id: String, projects: [LAAWorkProject], workspaces: [LAAWorkWorkspace], drafts: ComposerDraftStore,
         seed: LAAWorkSession? = nil, initialChildren: [LAAWorkSession] = [], cacheDeviceID: String? = nil,
         paneDepth: Int = 0, focusReviewer: Bool = false,
         onSession: ((LAAWorkPaneHeadings.Entry, Bool) -> Void)? = nil) {
        self.id = id; self.projects = projects; self.workspaces = workspaces; self.drafts = drafts
        let validSeed = seed?.id == id ? seed : nil
        self.seed = validSeed
        self.cacheDeviceID = cacheDeviceID
        // The seed is state from the first frame: navigation title, phase,
        // model, and known subagents never wait for the session request (BUS-575/FMP).
        _session = State(initialValue: validSeed)
        let directChildren = initialChildren.filter { $0.parentId == id }
        if !directChildren.isEmpty {
            _workChildren = State(initialValue: directChildren)
        } else if let cacheDeviceID {
            let cached = LAAWorkSessionCache.readMemoryOnly([LAAWorkSession].self, device: cacheDeviceID, target: id + ":children") ?? []
            _workChildren = State(initialValue: cached.filter { $0.parentId == id })
        }
        self.paneDepth = paneDepth
        self.focusReviewer = focusReviewer
        self.onSession = onSession
    }

    /// Child, newly launched session and successor share the same pane, not
    /// its root session. The parent publishes its current record again on pop.
    func pushedSession(_ nextID: String) -> LAAWorkSessionDetail {
        LAAWorkSessionDetail(id: nextID, projects: projects, workspaces: workspaces, drafts: drafts,
                             seed: workChildren.first { $0.id == nextID }, initialChildren: workChildren,
                             cacheDeviceID: cacheDeviceID, paneDepth: paneDepth + 1, onSession: onSession)
    }

    enum Heading: Equatable { case pane, inline, stacked }
    func heading(desktop: Bool) -> Heading {
        if onSession != nil { return .pane }
        return desktop ? .inline : .stacked
    }

    private var avatarPaused: Bool { !canObserve || pendingStop != nil || stopping }
    private var paneEntry: LAAWorkPaneHeadings.Entry? {
        guard onSession != nil else { return nil }
        return .init(
            depth: paneDepth,
            id: id,
            session: session,
            paused: avatarPaused,
            working: session.map(workTurn)?.header
        )
    }

    private var stopKey: ComposerDraftKey? {
        bridge.deviceID.map { LAAWorkDrafts.key(deviceID: $0, target: "interrupt:\(id)") }
    }
    private var pendingStop: ComposerDraftStore.Submission? {
        stopKey.flatMap { LAAWorkDrafts.pending(drafts, key: $0) }
    }
    private var unknownPendingStop: ComposerDraftStore.Submission? {
        stopKey.flatMap { LAAWorkDrafts.unknownPending(drafts, key: $0) }
    }

    /// A safe-area inset changes the scroll limits but still permits the
    /// review and connection error to paint under the translucent composer.
    /// Keep selection and the scroll geometry in the actual reading viewport.
    private var readingViewport: some View {
        ZStack {
            LAAColor.background.ignoresSafeArea()
            if #available(iOS 18.0, *) {
                LAAWorkPositionedScroll(request: scrollRequest, onGeometry: handleGeometry,
                                        onDrag: {
                                            scrollController.state.userStartedDrag()
                                            syncScrollJump()
                                        },
                                        refresh: { await refreshSnapshot() }) { page }
            } else {
                legacyScroll
            }
        }
        // Selection parity with Chat (owner, 2026-12-11: 「Sessionのチャット内容を
        // 複数行選択してコピーしようとすると、2行目が消える」). A reply's prose
        // blocks share one text view, so a selection over several lines stays
        // a native one; a selection that still crosses blocks (code, tables,
        // quotes) is copied by the coordinator's pill, which only this
        // screen-level root draws.
        .environment(\.markdownJoinsProseRuns, LAAWorkTranscriptSelection.joinsProseRuns)
        .overlay { MarkdownSelectionChromeRoot() }
        .background(GeometryReader { proxy in
            Color.clear
                .onAppear { viewportHeight = proxy.size.height }
                .onChange(of: proxy.size.height) { _, height in viewportHeight = height }
        })
        .background(GeometryReader { proxy in
            Color.clear
                .onAppear { screenWidth = proxy.size.width }
                .onChange(of: proxy.size.width) { _, width in screenWidth = width }
        })
    }

    private var chrome: some View {
        let currentTurn = session.map { workTurn($0) }
        return VStack(spacing: 0) {
            readingViewport
                .frame(maxHeight: .infinity)
                .clipped()
            if let session {
                // Only active/relevant subagents float at bottom-center above the
                // composer; the running turn's thinking indicator sits in the top header.
                let floatingRow = LAAWorkingControlMetrics.floatingRowHeight(
                    children: currentTurn?.composer?.children.count ?? 0,
                    typeSize: typeSize,
                    showsPill: currentTurn?.composer != nil,
                    showsJump: showsJump)
                LAAWorkingCluster(status: currentTurn?.composer, showsJump: showsJump,
                                  jump: returnToEnd, openChildren: openChildren, identifier: "work.working") {
                    followUp(session)
                }
                    // The pill and jump button are an overlay above the composer;
                    // reserve their row in the stack so the transcript's
                    // last rows never sit under them.
                    .padding(.top, floatingRow > 0 ? floatingRow + LAAWorkingControlMetrics.gapAboveComposer : 0)
                    .padding(.horizontal, LAASpacing.horizontal).padding(.vertical, LAASpace.s8)
                    // The Mac window's rounded bottom edge: the field's last
                    // row keeps clear of it rather than resting on it.
                    .padding(.bottom, laaDesktop ? LAASpacing.x2 : 0)
                    .frame(maxWidth: laaDesktop ? LAADesktopMetrics.readingWidth : 720)
                    .frame(maxWidth: .infinity)
                    .layoutPriority(1)
            }
        }
        .background(LAAColor.background.ignoresSafeArea())
        .v2EdgeBar(.top) { sessionHeading(turn: currentTurn) }
        .navigationTitle(Text(verbatim: session == nil && onSession == nil ? LAACopy.WorkTab.sessions : ""))
        .tint(LAAColor.link)
        .navigationBarTitleDisplayMode(.inline)
        .laaHidesTabBar()
        // Uses the system Back button and the stack root's `laaInteractivePopEnabled()`;
        // do not layer `.laaEdgeSwipeBack()` here (displacing EdgeDelegate / adding a
        // duplicate edge recognizer fights interactive pop and child-session pops).
        // The bar keeps the system's glass, as in Chat; painting the paper
        // here flattened it under the session pill.
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            if !laaDesktop {
                LAAChromeToolbarItem {
                    LAAChromeIconButton(systemName: "plus", label: AppLocalization.string("New"), identifier: "work.session.detail.new") {
                        showingLauncher = true
                    }
                    .disabled(bridge.status != .paired)
                }
            }
        }
    }

    /// A principal toolbar item clips tall content. On iPhone only Ada's
    /// transparent frame overlaps the controls. Standalone desktop details
    /// share a compact inline row; a pane already has its own heading.
    @ViewBuilder private func sessionHeading(turn: LAAWorkTurn?) -> some View {
        let placement = heading(desktop: laaDesktop)
        if let session, let turn, placement != .pane {
            let compact = typeSize.isAccessibilitySize
            let layout = LAAConversationHeaderLayout.self
            let size = compact ? layout.compactMascotSize : layout.mascotSize
            let overlap = placement == .inline ? 0 : layout.nameOverlap(compact: compact)
            let arrangement = placement == .inline ? AnyLayout(HStackLayout(spacing: LAASpace.s4))
                : AnyLayout(VStackLayout(spacing: -overlap))
            arrangement {
                Button { showingInitialInstruction = true } label: {
                    LAAWorkHeaderAvatar(session: session, size: placement == .inline ? 44 : size, obscured: avatarPaused)
                        .contentShape(LAAHeaderMascotHitShape(bottomInset: overlap))
                }
                .buttonStyle(.plain)
                .contentShape(LAAHeaderMascotHitShape(bottomInset: overlap))
                .zIndex(1)
                .accessibilityHidden(true)

                LAAWorkSessionHeaderPill(
                    session: session,
                    working: turn.header,
                    obscured: avatarPaused,
                    action: { showingInitialInstruction = true }
                )
                .frame(maxWidth: compact ? nil : layout.nameWidth(screenWidth: screenWidth))
                .zIndex(0)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: LAAButtonMetrics.chromeSurfaceHit)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, LAASpacing.horizontal)
            .padding(.top, placement == .inline ? LAASpace.s4 : -LAAWorkHeaderAvatar.topOverlap(compact: compact))
            .padding(.bottom, LAASpace.s4)
        }
    }

    private struct FollowArrivalKey: Equatable {
        let messageCount: Int
        let lastMessageText: String?
        let sentEchoCount: Int
        let childCount: Int
        let phase: String?
        let compacting: Bool
        let heldCount: Int
    }

    private var followArrivalKey: FollowArrivalKey {
        FollowArrivalKey(
            messageCount: messages.count,
            lastMessageText: messages.last?.text,
            sentEchoCount: sentEchoes.count,
            childCount: workChildren.count,
            phase: session?.phase,
            compacting: compacting,
            heldCount: heldItems.count
        )
    }

    var body: some View {
        presentedChrome
            .onChange(of: session?.needsDecision) { _, waiting in
                if waiting == true {
                    if scrollController.state.parkOnDecision(explicit: false) {
                        scrollRequest.move(to: .decision)
                    }
                    syncScrollJump()
                } else {
                    scrollController.state.clearDecisionParkIfNeeded(needsDecision: false)
                    syncScrollJump()
                    if let latest = scrollController.latestGeometry {
                        handleGeometry(latest, interacting: scrollController.isInteracting, idle: scrollController.isIdle)
                    }
                }
            }
            .onChange(of: paneEntry) { _, entry in
                if transcriptVisible, let entry { onSession?(entry, true) }
            }
            .onChange(of: openingReady) { _, ready in
                guard ready else { return }
                if let latest = scrollController.latestGeometry {
                    handleGeometry(latest, interacting: scrollController.isInteracting, idle: scrollController.isIdle)
                } else {
                    placeLegacy(scrollController.state.measuredContent, scrollController.state.measuredViewport)
                }
            }
            .onChange(of: focusReviewer) { _, focus in
                guard focus, session?.reviewer != nil else { return }
                scrollController.state.parkOnReviewer()
                syncScrollJump()
                scrollRequest.move(to: .top)
            }
            .onChange(of: historyReady) { _, ready in
                if ready {
                    endOpenSignpost()
                    endFMPSignpost()
                    LAAPerfSignpost.shared.end(&historySignpost, bridge: bridge)
                }
            }
            .onChange(of: messages.count) { _, _ in
                LAAWorkSessionCache.shared.saveLastMessage(from: messages, store: drafts, device: bridge.deviceID, sessionID: id)
            }
            .onChange(of: followArrivalKey) { _, _ in followNewArrival() }
            .onAppear {
                transcriptVisible = true
                if cacheIdentity == nil { restoreTranscriptCache() }
                if let paneEntry { onSession?(paneEntry, true) }
            }
            .onDisappear {
                transcriptVisible = false
                if let paneEntry { onSession?(paneEntry, false) }
            }
            .task(id: observationKey) {
                guard canObserve else { return }
                await observe()
            }
            .task(id: recentHistoryKey, priority: .utility) {
                await extendRecentHistory()
            }
            .task {
                if options == nil { options = try? await LAAWorkOptionsStore.read(bridge) }
            }
    }

    private var presentedChrome: some View {
        chrome
        .sheet(isPresented: $showingLauncher) {
            LAAWorkSessionLauncher(projects: projects, options: options, drafts: drafts) { created in
                showingLauncher = false
                openedChildID = created.id
            }
            .environmentObject(bridge)
            .laaSheetSize(.form)
        }
        .navigationDestination(item: $openedChildID) { childID in
            pushedSession(childID)
        }
        .sheet(isPresented: $showingChildren) {
            LAASubagentSheet(children: childRows, open: { child in
                showingChildren = false
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    openedChildID = child.id
                }
            }, done: { showingChildren = false })
        }
        .sheet(isPresented: $showingInitialInstruction) {
            LAAWorkInitialInstruction(sessionID: id, sessionName: session?.name ?? "", session: session,
                                      projects: projects) { moved in session = moved }
                .environmentObject(bridge)
        }
    }

    static func shouldObserve(
        transcriptVisible: Bool,
        scenePhase: ScenePhase,
        isOnScreen: Bool,
        desktop: Bool,
        tabActive: Bool = true,
        covered: Bool = false
    ) -> Bool {
        transcriptVisible && LAAAppActivityState.shouldPoll(
            scenePhase: scenePhase,
            isOnScreen: isOnScreen,
            desktop: desktop,
            tabActive: tabActive,
            covered: covered
        )
    }

    private var canObserve: Bool {
        Self.shouldObserve(
            transcriptVisible: transcriptVisible,
            scenePhase: scenePhase,
            isOnScreen: windowOnScreen,
            desktop: laaDesktop,
            tabActive: tabActive,
            covered: Self.isCovered(
                openedChildID: openedChildID,
                behindSettingsCard: behindSettingsCard,
                showingLauncher: showingLauncher,
                showingChildren: showingChildren,
                showingInitialInstruction: showingInitialInstruction
            )
        )
    }

    /// The transcript stays covered while a child subagent is pushed, while the
    /// iPhone settings card sits over the screen, or while one of the detail's
    /// own sheets (launcher, subagents, first prompt) is open; the long-poll
    /// and snapshot refresh must pause until the transcript is back.
    nonisolated static func isCovered(openedChildID: String?,
                                      behindSettingsCard: Bool,
                                      showingLauncher: Bool,
                                      showingChildren: Bool,
                                      showingInitialInstruction: Bool) -> Bool {
        openedChildID != nil || behindSettingsCard || showingLauncher || showingChildren || showingInitialInstruction
    }

    /// What restarts the observation. Built outside `body`: inside the long
    /// modifier chain the interpolation did not type-check in time.
    private var observationKey: String {
        let parts: [String] = [String(describing: bridge.revision), id, String(observationEpoch),
                               String(canObserve)]
        return parts.joined(separator: "-")
    }

    // MARK: - The page

    private var page: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x4) {
            // The bottom sentinel stays outside the lazy transcript.
            LazyVStack(alignment: .leading, spacing: LAATranscriptMetrics.rowGap) {
                Color.clear.frame(height: 0).id("top-start")
                if let session {
                    if session.modelMismatch { mismatchLabel(session) }
                    if let reviewer = session.reviewer {
                        LAAWorkReviewerInspectionCard(reviewer: reviewer, sessionID: session.id)
                    }
                    if let notice { Label(notice, systemImage: "exclamationmark.triangle.fill").foregroundStyle(LAAColor.attention).workCard() }
                    if let failure {
                        VStack(alignment: .leading) {
                            Label(failure, systemImage: "exclamationmark.triangle.fill").foregroundStyle(LAAColor.end)
                            LAAWorkTextAction(title: LAACopy.WorkTab.reconnect) { observationEpoch += 1 }
                        }.workCard()
                    }
                    if session.needsDecision { LAAWorkSessionDecision(sessionID: id, drafts: drafts) { observationEpoch += 1 }.id("decision-start") }
                    if conversationUnavailable {
                        Text(verbatim: "履歴の応答がありません。接続を確認し、もう一度お試しください。")
                            .foregroundStyle(LAAColor.end)
                    } else if !historyReady {
                        // Header and field are usable at once; only the
                        // history is still on its way (BUS-575). The wait is
                        // the particles alone, never a loading line
                        // (DESIGN.md); the dots say "Loading" to VoiceOver.
                        HStack(spacing: LAASpacing.x2) {
                            LAALoadingDots()
                        }
                        if let lastMessagePreview, messages.isEmpty {
                            LAAWorkMessageRow(
                                message: LAAWorkConversationMessage(id: lastMessagePreview.id,
                                                                    role: lastMessagePreview.role,
                                                                    text: lastMessagePreview.text,
                                                                    timestamp: lastMessagePreview.timestamp,
                                                                    model: lastMessagePreview.model),
                                sessionID: id,
                                agentName: LAAWorkSpeaker.replyName(
                                    LAAWorkConversationMessage(id: lastMessagePreview.id, role: lastMessagePreview.role,
                                                               text: lastMessagePreview.text, timestamp: lastMessagePreview.timestamp,
                                                               model: lastMessagePreview.model),
                                    session: session, options: options),
                                continues: false,
                                responseSize: responseSize,
                                model: lastMessagePreview.model,
                                harness: LAAHarness.sessionHarness(for: session),
                                cwd: session.cwd)
                        }
                    } else if messages.isEmpty && heldItems.isEmpty && sentEchoes.isEmpty && !canStop(session) && !session.needsDecision {
                        // Only a quiet, idle session is empty: while it thinks
                        // or waits on a decision the line would contradict it.
                        Text(verbatim: "会話はまだありません。").foregroundStyle(LAAColor.secondaryText)
                    }
                    if canLoadOlder, !messages.isEmpty, !conversationUnavailable {
                        TranscriptBackfillControl(isLoading: loadingOlder) { loadOlder() }
                            .accessibilityIdentifier("work.session.loadOlder")
                    }
                    let shown = messages
                    let speakers = shown.map(LAAWorkSpeaker.speaker)
                    // The children, one card per spawn batch, after the
                    // message each batch followed (LAASubagentGroup).
                    let placements = LAAWorkChildren.placements(workChildren, messages: shown)
                    let placementsByAnchor = Dictionary(grouping: placements, by: \.afterMessageID)
                    ForEach(placementsByAnchor[nil] ?? [], id: \.id) { placement in
                        subagentGroup(placement)
                    }
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, message in
                        LAAWorkMessageRow(message: message, sessionID: id,
                                          agentName: LAAWorkSpeaker.replyName(message, session: session, options: options),
                                          continues: LAASenderRun.continues(speakers, at: index),
                                          responseSize: responseSize,
                                          model: LAAWorkSpeaker.replyModel(message, session: session),
                                          harness: LAAHarness.sessionHarness(for: session),
                                          onQuote: { text in
                                              quote = LAAWorkQuoteRequest(text: text, token: (quote?.token ?? 0) &+ 1)
                                          }, cwd: session.cwd)
                        .id(message.id)
                        ForEach(placementsByAnchor[message.id] ?? [], id: \.id) { placement in
                            subagentGroup(placement)
                        }
                    }
                    // A follow-up the Bridge holds is drawn from its queue
                    // below; its echo would draw it twice.
                    let heldTexts = Set(heldItems.compactMap(\.text))
                    ForEach(sentEchoes.filter { !heldTexts.contains($0.text) }) { echo in
                        LAAWorkSentEchoRow(echo: echo, queued: false)
                    }
                    ForEach(heldItems) { item in
                        LAAWorkHeldMessageRow(item: item, busy: heldBusy,
                                              resend: { resendHeld(item) }, withdraw: { withdrawHeld(item) })
                    }
                    if let heldNotice {
                        Text(verbatim: heldNotice).laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                    }
                    if let withdrawnText {
                        VStack(alignment: .leading, spacing: LAASpacing.x2) {
                            Text(verbatim: LAACopy.WorkTab.heldWithdrawnCopy).laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                            Text(verbatim: withdrawnText).textSelection(.enabled)
                            LAAWorkTextAction(title: LAACopy.WorkTab.cancel) { self.withdrawnText = nil }.foregroundStyle(LAAColor.link)
                        }.workCard()
                    }
                    // One line while the turn runs, in place of the tool
                    // traffic the transcript no longer lists (owner, 2026-11-12).
                    if canStop(session) { LAAWorkProgressLine(compacting: compacting) }
                    if unknownPendingStop != nil || session.phase == "stop_unconfirmed" { actions(session) }
                } else if let failure {
                    Label(failure, systemImage: "exclamationmark.triangle.fill").foregroundStyle(LAAColor.attention)
                    LAAWorkTextAction(title: LAACopy.WorkTab.retry) { observationEpoch += 1 }
                } else { LAALoadingDots() }
            }
            .accessibilityIdentifier(historyReady ? "work.session.history.ready" : "work.session.history.loading")
            .environment(\.chatRowDisclosure, rowDisclosure)
            // The end of the page, outside the lazy transcript. The stack
            // already reserves the composer and its floating row, so this
            // only keeps the page's bottom margin flush with `bottom-end`.
            Color.clear.frame(height: LAASpacing.x4).id("bottom-end")
                .onAppear {
                    if #unavailable(iOS 18.0) {
                        scrollController.state.legacySentinelChanged(visible: true)
                        syncScrollJump()
                    }
                }
                .onDisappear {
                    if #unavailable(iOS 18.0) {
                        scrollController.state.legacySentinelChanged(visible: false)
                        syncScrollJump()
                    }
                }
        }
        .padding(.horizontal, LAASpacing.horizontal).padding(.top, LAASpacing.x4)
        .frame(maxWidth: laaDesktop ? LAADesktopMetrics.readingWidth : 720, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: laaDesktop ? .center : .leading)
        // The page's own height, used by the iOS 17 path to tell a short page
        // from a long one.
        .background(GeometryReader { proxy in
            Color.clear.preference(key: LAAWorkContentHeightKey.self, value: proxy.size.height)
        })
    }

    // MARK: - Working control and children

    /// How often the children list is read again while the page is open.
    private static let childrenInterval: TimeInterval = 10

    private var childRows: [LAAWorkingChild] {
        workChildren.map { LAAWorkChildren.child($0, options: options) }
    }

    /// Top header thinking indicator and bottom-center subagent pill projection.
    static func workingTurn(
        session: LAAWorkSession,
        canStop: Bool,
        compacting: Bool,
        messages: [LAAWorkConversationMessage],
        workChildren: [LAAWorkSession],
        options: LAAWorkSessionOptions?
    ) -> LAAWorkTurn {
        LAAWorkTurn(
            session: session,
            canStop: canStop,
            compacting: compacting,
            messages: messages,
            workChildren: workChildren,
            options: options
        )
    }

    /// Bottom-center subagent pill status (nil when no subagents are active/relevant).
    static func workingStatus(
        session: LAAWorkSession,
        canStop: Bool,
        compacting: Bool,
        messages: [LAAWorkConversationMessage],
        workChildren: [LAAWorkSession],
        options: LAAWorkSessionOptions?
    ) -> LAAWorkingStatus? {
        workingTurn(
            session: session,
            canStop: canStop,
            compacting: compacting,
            messages: messages,
            workChildren: workChildren,
            options: options
        ).composer
    }

    private func workTurn(_ session: LAAWorkSession) -> LAAWorkTurn {
        Self.workingTurn(
            session: session,
            canStop: canStop(session),
            compacting: compacting,
            messages: messages,
            workChildren: workChildren,
            options: options
        )
    }

    /// A spawn batch's card; a row opens that child's session here.
    private func subagentGroup(_ placement: LAAWorkChildren.Placement) -> some View {
        LAASubagentGroup(children: placement.children.map { LAAWorkChildren.child($0, options: options) },
                         open: { openedChildID = $0.id }, identifier: "work.session.subagents")
            .padding(.top, LAATranscriptMetrics.turnGap - LAATranscriptMetrics.rowGap)
            .id("children-" + placement.id)
    }

    /// One child opens itself; two or more open the list.
    private func openChildren() {
        guard let session, let children = workTurn(session).composer?.children, !children.isEmpty else { return }
        if children.count == 1 { openedChildID = children[0].id } else { showingChildren = true }
    }

    @MainActor private func refreshChildren() async {
        if let last = childrenReadAt, Date().timeIntervalSince(last) < Self.childrenInterval { return }
        childrenReadAt = Date()
        let query = [
            URLQueryItem(name: "parentId", value: id),
            URLQueryItem(name: "includeArchived", value: "true"),
        ]
        if let loaded: [LAAWorkSession] = try? await LAAWorkPaging.all(bridge, "/v1/sessions", query: query) {
            // An older Bridge ignores the query and lists every session.
            let filtered = loaded.filter { $0.parentId == id }
            workChildren = filtered
            LAAWorkSessionCache.save(filtered, store: drafts, device: bridge.deviceID, target: id + ":children")
        }
    }

    /// The one row under the field: picture, model, Fast, stop, Send.
    @ViewBuilder private func followUp(_ session: LAAWorkSession) -> some View {
        let pendingMessage = bridge.deviceID.flatMap {
            LAAWorkDrafts.pending(drafts, key: LAAWorkDrafts.key(deviceID: $0, target: "message:\(id)"))
        }
        if let nextID = session.resumedTo, pendingMessage == nil {
            successorLink(nextID)
        } else {
            messageForm(session)
        }
    }

    private func messageForm(_ session: LAAWorkSession) -> some View {
        LAAWorkMessageForm(
            sessionID: id,
            readiness: .resolve(phase: session.phase, needsDecision: session.needsDecision,
                                stopPending: pendingStop != nil, hasSuccessor: session.resumedTo != nil), drafts: drafts,
            settingsRow: AnyView(
                LAAWorkSessionControls(session: session, options: options,
                                       changing: $changingEffort, changingFast: $changingFast,
                                       notice: $effortNotice) {
                    _ = await refreshSnapshot()
                }),
            interrupt: canStop(session) ? AnyView(stopButton) : nil,
            actionNotice: effortNotice,
            quote: quote,
            restore: restoreRequest,
            onCheckState: { Task { await refreshSnapshot(.user, force: true) } },
            onDecision: {
                _ = scrollController.state.parkOnDecision(explicit: true)
                syncScrollJump()
                scrollRequest.move(to: .decision)
            },
            onSent: { text, attachments in
                sentEchoes.append(LAAWorkSentEcho(text: text, attachments: attachments, after: messages.last?.id))
                returnToEnd()
            }
        ) { _ in
            Task { await refreshSnapshot() }
        }
    }

    private func successorLink(_ id: String) -> some View {
        NavigationLink(LAACopy.WorkTab.openSuccessor) {
            pushedSession(id)
        }
        .accessibilityIdentifier("work.session.successor")
    }

    private var legacyScroll: some View {
        ScrollViewReader { scroll in
            ScrollView {
                page
                    .background(LAAWorkLegacyScrollDragObserver {
                        scrollController.state.userStartedDrag()
                        syncScrollJump()
                    })
            }
                .scrollDismissesKeyboard(.interactively)
                .modifier(LAAWorkScrollHeightReader { height in
                    // Only growth matters here: a late image or a freshly
                    // measured lazy row must still reach the bottom.
                    let grew = height > scrollContentHeight + 1
                    scrollContentHeight = height
                    if !openingReady || grew { placeLegacy(max(contentHeight, scrollContentHeight), viewportHeight) }
                })
                .refreshable { await refreshSnapshot() }
                .onPreferenceChange(LAAWorkContentHeightKey.self) { height in
                    contentHeight = height
                    placeLegacy(max(height, scrollContentHeight), viewportHeight)
                }
                .onChange(of: scrollRequest) { _, value in apply(value, to: scroll) }
        }
    }

    private func syncScrollJump() {
        let next = scrollController.state.showsJump
        if showsJump != next { showsJump = next }
    }

    private func handleGeometry(_ geometry: LAAWorkTranscriptGeometry, interacting: Bool, idle: Bool) {
        scrollController.latestGeometry = geometry
        scrollController.isInteracting = interacting
        scrollController.isIdle = idle
        let target = scrollController.state.applyGeometry(
            geometry,
            openingReady: openingReady,
            needsDecision: session?.needsDecision == true,
            focusReviewer: (focusReviewer || scrollController.state.parkedOnReviewer) && session?.reviewer != nil,
            isUserScrolling: interacting,
            isScrollIdle: idle
        )
        syncScrollJump()
        if let target {
            scrollRequest.move(to: target)
        }
    }

    /// The legacy path passes the page's measured height and the viewport.
    private func placeLegacy(_ height: CGFloat, _ viewport: CGFloat) {
        let target = scrollController.state.applyLegacyGeometry(
            contentHeight: height,
            viewportHeight: viewport,
            openingReady: openingReady,
            needsDecision: session?.needsDecision == true,
            focusReviewer: (focusReviewer || scrollController.state.parkedOnReviewer) && session?.reviewer != nil
        )
        syncScrollJump()
        if let target {
            scrollRequest.move(to: target)
        }
    }

    private func apply(_ request: LAAWorkScrollRequest, to scroll: ScrollViewProxy) {
        switch request.target {
        case .top:
            DispatchQueue.main.async { scroll.scrollTo("top-start", anchor: .top) }
        case .bottom:
            DispatchQueue.main.async { scroll.scrollTo("bottom-end", anchor: .bottom) }
        case .decision:
            DispatchQueue.main.async { scroll.scrollTo("decision-start", anchor: .top) }
        case .message(let id):
            DispatchQueue.main.async { scroll.scrollTo(id, anchor: .top) }
        }
    }

    /// Sending is an explicit "back to the end" (owner, 2026-11-12): wherever
    /// the owner had scrolled, the page moves to the message just sent and the
    /// progress line under it, and follows again. Placed once now and once
    /// after the new row has been laid out, as a late row or picture would
    /// otherwise stop it short. A reply that only arrives still leaves the
    /// reading position alone (followNewArrival).
    private func returnToEnd() {
        scrollController.state.returnToEnd()
        syncScrollJump()
        scrollRequest.move(to: .bottom)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !scrollController.state.userDragged else { return }
            scrollRequest.move(to: .bottom)
        }
    }

    /// A new turn follows only while the owner is at the bottom and no decision
    /// is waiting for them.
    private func followNewArrival() {
        guard scrollController.state.newArrival(needsDecision: session?.needsDecision == true) else { return }
        scrollRequest.move(to: .bottom)
    }


    /// The heading card is gone; a mismatch between what was asked for and
    /// what the daemon reports still belongs at the top of the conversation,
    /// named: "依頼 Fable 5.2 → 実行 Opus 4.8", and when the Bridge saw the
    /// switch itself, when.
    @ViewBuilder private func mismatchLabel(_ session: LAAWorkSession) -> some View {
        if let mismatch = LAAWorkSessionStyle.mismatch(session, options: options) {
            LAAWorkMismatchLine(mismatch: mismatch)
                .accessibilityIdentifier("work.session.modelMismatch")
        } else {
            Label(LAAWorkPresentation.japanese("要求と観測が一致しません"), systemImage: "exclamationmark.triangle.fill")
                .laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                .accessibilityIdentifier("work.session.modelMismatch")
        }
    }

    private func canInterrupt(_ session: LAAWorkSession) -> Bool {
        pendingStop == nil && !["stop_unconfirmed", "stopped"].contains(session.phase)
    }

    /// The stop control only appears while there is a turn to stop.
    private func canStop(_ session: LAAWorkSession) -> Bool {
        canInterrupt(session) && ["running", "awaiting_decision"].contains(session.phase)
    }

    /// The same 36 pt glass circle as Send beside it (owner, 2026-11-11: the
    /// stop's ring was larger than Send's); only the square and its colour
    /// say which one ends the turn.
    private var stopButton: some View {
        LAAGlassActionButton(systemImage: "stop.fill", label: LAACopy.WorkTab.stop, role: .stop, enabled: !stopping,
                             identifier: "work.session.stop") { beginStop() }
    }

    private func actions(_ session: LAAWorkSession) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x3) {
            if let unknownStop = unknownPendingStop {
                Label(LAAWorkPresentation.japanese("中断要求の結果は未確認です。通知を閉じても中断要求は再送されません。"), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(LAAColor.attention)
                // A later turn may now be running. Never replay a lost stop response.
                LAAWorkTextAction(title: LAACopy.WorkTab.dismissStopNotice) {
                    if !drafts.finishSubmission(unknownStop.id, restoring: false) {
                        failure = "中断要求の記録を更新できませんでした。"
                    }
                    Task { await refreshSnapshot(.user, force: true) }
                }.disabled(stopping)
            } else if session.phase == "stop_unconfirmed" {
                Label(LAAWorkPresentation.japanese("停止はまだ確認できていません。"), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(LAAColor.attention)
            }
        }.workCard()
    }

    @discardableResult @MainActor private func refreshSnapshot(
        _ trigger: LAAWorkTranscriptPoll.Trigger = .user,
        force: Bool = false
    ) async -> Bool {
        guard !Task.isCancelled, canObserve else { return session != nil }
        if snapshotInFlight {
            // A forced resync (e.g. after 410 event_history_gap) must wait briefly
            // for the in-flight snapshot instead of silently keeping stale oldestSeq.
            guard force else { return session != nil }
            for _ in 0..<25 where snapshotInFlight && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
            }
            guard !Task.isCancelled, !snapshotInFlight else { return session != nil }
        }
        guard force || poll.allows(trigger) else { return session != nil }
        snapshotInFlight = true
        defer { snapshotInFlight = false }
        do {
            // Detail, latest history, and SWR-backed children list run concurrently
            // so the bottom-center subagent pill appears immediately without waiting
            // for full transcript parsing.
            let bridge = self.bridge, sessionID = id
            let sentDetailTag = (!force && detailFromCacheOrLive) ? detailETag : nil
            let sentHistoryTag = (!force && historyReady) ? historyETag : nil
            async let historyRead = Self.latestHistory(bridge, sessionID, ifNoneMatch: sentHistoryTag)
            async let childrenRead: Void = refreshChildren()
            let detail: LAAWorkSession
            do {
                let response: LAABridgeResponse<LAAWorkSession> = try await bridge.request(
                    method: "GET", path: "/v1/sessions/\(id)", ifNoneMatch: sentDetailTag)
                try Task.checkCancellation()
                detail = response.data
                detailFromCacheOrLive = true
                detailETag = response.etag
                LAAWorkSessionCache.saveETag(response.etag, store: drafts, device: bridge.deviceID, target: id)
                let detailData = try? snapshotData(detail)
                if detailData != lastDetailData {
                    session = detail; lastDetailData = detailData
                    LAAWorkSessionCache.save(detail, store: drafts, device: bridge.deviceID, target: id)
                }
            } catch let error as LAABridgeHTTPError where error.status == 304 && sentDetailTag != nil {
                try Task.checkCancellation()
                if let freshTag = error.currentETag {
                    detailETag = freshTag
                    LAAWorkSessionCache.saveETag(freshTag, store: drafts, device: bridge.deviceID, target: id)
                }
                guard let existing = session else {
                    detailETag = nil
                    return false
                }
                detail = existing
            }
            let retired = detail.isArchived || ["retired", "closed"].contains(detail.phase) || detail.resumedTo != nil
            if retired { poll.complete(.stopped) }
            else if poll.isStopped { poll = LAAWorkTranscriptPoll() }
            // Opening or explicitly refreshing an archived conversation is a
            // one-shot read, not an automated transcript poll.
            if retired && trigger != .user {
                await childrenRead
                failure = nil; return true
            }
            do {
                let historyOutcome = try await historyRead.get()
                try Task.checkCancellation()
                if !retired { poll.complete(.success) }
                switch historyOutcome {
                case .unchanged(let tag):
                    // The cache holds only the latest rows. A 304 does not repeat
                    // hasOlder, so allow one probe for a full cached page too.
                    if !backfilled, recentAttempt == nil, messages.count == LAAWorkTranscriptPages.pageSize {
                        canLoadOlder = true
                    }
                    if let tag {
                        historyETag = tag
                        LAAWorkSessionCache.saveETag(tag, store: drafts, device: bridge.deviceID, target: id + ":messages")
                    }
                case .updated(let history, let tag):
                    historyETag = tag
                    LAAWorkSessionCache.saveETag(tag, store: drafts, device: bridge.deviceID, target: id + ":messages")
                    compacting = history.compacting == true
                    // An older Bridge still sends tool rows; they are not part of
                    // the conversation the owner reads.
                    let items = history.items.filter { $0.role != "tool" }
                    let fingerprint = HistoryFingerprint(items)
                    if fingerprint != lastHistoryFingerprint {
                        let shown = LAAWorkTranscriptPages.latest(items, hasOlder: history.hasOlder, onto: shownPages)
                        applyHistory(shown)
                        lastHistoryFingerprint = fingerprint
                        // Only the latest page is remembered, so a long session
                        // reopens as fast as a short one.
                        Task { @MainActor in
                            await LAAWorkSessionCache.shared.saveAsync(items, store: drafts, device: bridge.deviceID, target: id + ":messages")
                        }
                        LAAWorkSessionCache.shared.saveLastMessage(from: items, store: drafts, device: bridge.deviceID, sessionID: id)
                    } else if !backfilled {
                        // The remembered page matches; only the Bridge knows
                        // whether older pages exist.
                        canLoadOlder = history.hasOlder ?? false
                    }
                }
                sentEchoes = LAAWorkSentEcho.pending(sentEchoes, in: messages)
                historyReady = true
                conversationUnavailable = false
            } catch is CancellationError {
                return false
            } catch {
                guard !Task.isCancelled else { return false }
                if !retired { poll.complete(Self.pollOutcome(for: error)) }
                conversationUnavailable = true
            }
            await childrenRead
            failure = nil
            if detail.phase == "stopped", !stopping, let pendingStop,
               !drafts.finishSubmission(pendingStop.id, restoring: false) {
                failure = "確認した停止状態を端末に保存できませんでした。"
            }
            if detail.observation?.available == false {
                notice = Self.observationNotice(detail.observation?.code)
            }
            return true
        } catch is CancellationError {
        } catch let error as LAABridgeError {
            poll.complete(Self.pollOutcome(for: error))
            failure = error.japaneseText
        } catch {
            poll.complete(Self.pollOutcome(for: error))
            failure = (error as? LAABridgeHTTPError).map(LAAWorkHTTP.message) ?? "セッションを読み取れませんでした。"
        }
        return false
    }

    /// What an unavailable observation means, by the Bridge's code.
    static func observationNotice(_ code: String?) -> String {
        switch code {
        case "paseo_unavailable", "delegation_failed": return LAACopy.WorkTab.engineDownDetail
        case "model_switch_pending": return LAACopy.WorkTab.modelSwitchChecking
        default: return "委譲先の状態を観測できていません。表示は最後に確認できた記録です。"
        }
    }

    private enum LatestHistoryFetch {
        case unchanged(etag: String?)
        case updated(LAAWorkConversationPage, etag: String?)
    }

    @MainActor private static func latestHistory(
        _ bridge: LAABridgeSession,
        _ id: String,
        ifNoneMatch: String?
    ) async -> Result<LatestHistoryFetch, Error> {
        do {
            let response: LAABridgeResponse<LAAWorkConversationPage> = try await bridge.request(
                method: "GET", path: LAAWorkTranscriptPages.latestPath(id), ifNoneMatch: ifNoneMatch)
            return .success(.updated(response.data, etag: response.etag))
        } catch let error as LAABridgeHTTPError where error.status == 304 && ifNoneMatch != nil {
            return .success(.unchanged(etag: error.currentETag ?? ifNoneMatch))
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Held follow-ups

    /// Queued and failed follow-ups the Bridge holds for this session.
    private var heldItems: [LAAWorkSession.Queue.Item] {
        (session?.queue?.items ?? []).filter { $0.status == nil || $0.status == "queued" || $0.status == "failed" }
    }

    /// A failed row goes back to the Mac immediately under its own id, so it
    /// cannot reach the session twice.
    private func resendHeld(_ item: LAAWorkSession.Queue.Item) {
        struct Body: Encodable { let message: String; let messageId: String; let delivery: String }
        guard !heldBusy, let text = item.text,
              let body = try? JSONEncoder().encode(Body(message: text, messageId: item.id, delivery: "now")) else { return }
        heldBusy = true
        Task { @MainActor in
            defer { heldBusy = false }
            do {
                let _: LAAWorkSession = try await LAAWorkHTTP.write(
                    bridge, path: "/v1/sessions/\(id)/messages", body: body, key: LAABridgeIdempotencyKey())
                heldNotice = nil
            } catch let error as LAABridgeHTTPError {
                heldNotice = LAAWorkHTTP.message(error)
            } catch let error as LAABridgeError {
                heldNotice = error.japaneseText
            } catch {
                heldNotice = "再送の結果を確認できませんでした。状態を読み直してください。"
            }
            await refreshSnapshot()
        }
    }

    /// Takes a held or failed row off the Mac and gives its text back: into
    /// the field when it is empty, otherwise as a line the owner can copy.
    private func withdrawHeld(_ item: LAAWorkSession.Queue.Item) {
        struct Withdrawn: Decodable { let session: LAAWorkSession?; let text: String? }
        guard !heldBusy else { return }
        heldBusy = true
        Task { @MainActor in
            defer { heldBusy = false }
            do {
                let response: LAABridgeResponse<Withdrawn> = try await bridge.request(
                    method: "DELETE", path: "/v1/sessions/\(id)/queue/\(item.id)",
                    idempotencyKey: LAABridgeIdempotencyKey(), timeout: 30)
                heldNotice = nil
                if let moved = response.data.session { session = moved }
                if let text = response.data.text ?? item.text, !text.isEmpty { giveBack(text) }
            } catch let error as LAABridgeHTTPError {
                heldNotice = LAAWorkHTTP.message(error)
            } catch let error as LAABridgeError {
                heldNotice = error.japaneseText
            } catch {
                heldNotice = "取り消しの結果を確認できませんでした。状態を読み直してください。"
            }
            await refreshSnapshot()
        }
    }

    private func giveBack(_ text: String) {
        let key = bridge.deviceID.map { LAAWorkDrafts.key(deviceID: $0, target: "message:\(id)") }
        let draftEmpty = key.map { drafts.draft(for: $0).text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        if draftEmpty {
            restoreRequest = LAAWorkQuoteRequest(text: text, token: (restoreRequest?.token ?? 0) &+ 1)
        } else {
            withdrawnText = text
        }
    }

    private func endFMPSignpost() {
        LAAPerfSignpost.shared.end(&fmpSignpost, bridge: bridge)
    }

    private func endOpenSignpost() {
        guard let state = openSignpost else { return }
        Self.signposter.endInterval("work.session.open", state)
        openSignpost = nil
    }

    private static func pollOutcome(for error: Error) -> LAAWorkTranscriptPoll.Outcome {
        if let status = (error as? LAABridgeHTTPError)?.status, [401, 403, 404, 410].contains(status) {
            return .stopped
        }
        return .unavailable
    }

    private var shownPages: LAAWorkTranscriptPages.Shown {
        LAAWorkTranscriptPages.Shown(messages: messages, canLoadOlder: canLoadOlder,
                                     backfilled: backfilled, automatic: automaticPrefix)
    }

    private func applyHistory(_ shown: LAAWorkTranscriptPages.Shown) {
        messages = shown.messages
        canLoadOlder = shown.canLoadOlder
        backfilled = shown.backfilled
        automaticPrefix = shown.automatic
    }

    private var recentHistoryKey: String? {
        guard canObserve, historyReady, openingReady, canLoadOlder, !backfilled,
              !conversationUnavailable, !compacting, !loadingOlder,
              cacheIdentity == "\(bridge.revision)-\(id)" else { return nil }
        return cacheIdentity
    }

    private var mayExtendAtBottom: Bool {
        let state = scrollController.state
        return state.didInitialScroll && state.followsConversation && !state.userDragged
            && !scrollController.isInteracting && session?.needsDecision != true
    }

    @MainActor private func extendRecentHistory() async {
        guard let key = recentHistoryKey, recentAttempt != key else { return }
        do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        guard !Task.isCancelled, recentHistoryKey == key, recentAttempt != key, mayExtendAtBottom,
              let anchor = messages.first?.id else { return }
        recentAttempt = key
        let path = LAAWorkTranscriptPages.olderPath(id, before: anchor,
            limit: PersistedTranscriptPagination.recentHistoryExtraRows)
        guard let response: LAABridgeResponse<LAAWorkConversationPage> = try? await bridge.request(
            method: "GET", path: path, timeout: 1.5), !Task.isCancelled, recentHistoryKey == key,
            messages.first?.id == anchor, mayExtendAtBottom else { return }
        if response.data.items.isEmpty, response.data.hasOlder == false {
            canLoadOlder = false
        } else if let shown = LAAWorkTranscriptPages.recent(response.data, before: anchor, onto: shownPages) {
            applyHistory(shown)
        }
    }

    /// "Load earlier messages": the page before the oldest message shown lands
    /// above it, and the page is held on that message, so what the owner was
    /// reading stays where it was. Holding counts as the owner's own scroll:
    /// nothing pulls the page back to the end until they return there.
    private func loadOlder() {
        guard !loadingOlder, let anchor = messages.first?.id else { return }
        loadingOlder = true
        scrollController.state.userStartedDrag()
        syncScrollJump()
        Task { @MainActor in
            defer { loadingOlder = false }
            do {
                // `request` keeps the HTTP status, so a cursor the Bridge no
                // longer has (410) is told apart from a failed read.
                let response: LAABridgeResponse<LAAWorkConversationPage> = try await bridge.request(
                    method: "GET", path: LAAWorkTranscriptPages.olderPath(id, before: anchor))
                let page = response.data
                guard messages.first?.id == anchor else { return }
                let older = page.items.filter { $0.role != "tool" }
                let shown = LAAWorkTranscriptPages.prepend(older, hasOlder: page.hasOlder, onto: shownPages)
                applyHistory(shown)
                scrollRequest.move(to: .message(anchor))
            } catch let error as LAABridgeHTTPError where error.status == 410 {
                // The history was rewritten under the page: start again from
                // the latest page.
                lastHistoryFingerprint = nil; historyETag = nil; backfilled = false
                await refreshSnapshot()
            } catch {}
        }
    }

    private func snapshotData<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return try encoder.encode(value)
    }

    /// Computes the next `/events` position after a `410 event_history_gap` or
    /// `410 cursor_expired` response. Prefers the server-supplied recovery cursor
    /// (`details.cursor`) or `details.oldestSeq` so resync completes in one shot
    /// without re-issuing a stale `afterSeq`.
    nonisolated static func eventGapRecovery(
        from error: LAABridgeHTTPError,
        fallbackOldestSeq: Int?
    ) -> (cursor: String?, afterSeq: Int?) {
        if let recoveredCursor = error.details?.stringValue(forKey: "cursor"), !recoveredCursor.isEmpty {
            return (cursor: recoveredCursor, afterSeq: nil)
        }
        let oldest = error.details?.intValue(forKey: "oldestSeq") ?? fallbackOldestSeq ?? 1
        return (cursor: nil, afterSeq: max(0, oldest - 1))
    }

    @MainActor private func observe() async {
        let identity = "\(bridge.revision)-\(id)"
        let opening = cacheIdentity != identity
        if opening {
            cacheIdentity = identity
            scrollController.state.resetForSession()
            syncScrollJump()
            LAAPerfSignpost.shared.attach(bridge: bridge)
            endOpenSignpost()
            LAAPerfSignpost.shared.end(&fmpSignpost, bridge: bridge)
            LAAPerfSignpost.shared.end(&historySignpost, bridge: bridge)
            openSignpost = Self.signposter.beginInterval("work.session.open", id: Self.signposter.makeSignpostID())
            fmpSignpost = LAAPerfSignpost.shared.begin(.workFMP)
            historySignpost = LAAPerfSignpost.shared.begin(.workHistory)
            poll = LAAWorkTranscriptPoll()
            restoreTranscriptCache()
            if lastMessagePreview != nil || historyReady { endFMPSignpost() }
            if historyReady {
                endOpenSignpost()
                LAAPerfSignpost.shared.end(&historySignpost, bridge: bridge)
            } else {
                await restoreTranscriptCacheAsync()
                if lastMessagePreview != nil || historyReady { endFMPSignpost() }
                if historyReady {
                    endOpenSignpost()
                    LAAPerfSignpost.shared.end(&historySignpost, bridge: bridge)
                }
            }
        }
        let retry = observationEpoch != appliedObservationEpoch
        appliedObservationEpoch = observationEpoch
        var loaded = await refreshSnapshot(opening || retry ? .user : .heartbeat)
        guard !poll.isStopped else { return }
        if !loaded {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled && !poll.isStopped else { return }
            loaded = await refreshSnapshot(.heartbeat, force: true)
        }
        var afterSeq: Int? = cursor == nil ? max(0, (session?.events.oldestSeq ?? 1) - 1) : nil
        var consecutiveGaps = 0
        while !Task.isCancelled && !poll.isStopped {
            do {
                let pollStarted = ContinuousClock.now
                var query = [URLQueryItem(name: "wait", value: "12"), URLQueryItem(name: "limit", value: "100")]
                if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
                else if let afterSeq { query.append(URLQueryItem(name: "afterSeq", value: String(afterSeq))) }
                let response: LAABridgeResponse<LAAWorkEventPage> = try await bridge.request(
                    method: "GET", path: LAAWorkPresentation.path("/v1/sessions/\(id)/events", query: query), timeout: 20)
                try Task.checkCancellation()
                let page = response.data
                let known = Set(events.map(\.seq))
                let fresh = page.items.filter { !known.contains($0.seq) }
                // Existing events on initial catch-up aren't a change signal.
                let changed = cursor != nil && !fresh.isEmpty
                consecutiveGaps = 0
                historyGapSeen = false
                events.append(contentsOf: fresh)
                events.sort { $0.seq < $1.seq }
                cursor = page.nextCursor
                afterSeq = nil
                if page.resyncRequired {
                    notice = "委譲先を観測できず再同期が必要です。詳細と成果物を読み直しています。"
                    await refreshSnapshot(changed ? .changed : .heartbeat)
                    try await Task.sleep(for: .seconds(5))
                } else {
                    await refreshSnapshot(changed ? .changed : .heartbeat)
                    if session?.observation?.available != false { notice = nil }
                    // Archived/finished feeds may return empty immediately; skip extra sleep after a full long-poll.
                    if fresh.isEmpty && pollStarted.duration(to: .now) < .seconds(2) {
                        try await Task.sleep(for: .seconds(1))
                    }
                }
            } catch is CancellationError { return }
            catch let error as LAABridgeHTTPError where error.status == 410 {
                historyGapSeen = true
                notice = "記録の取得位置が期限切れか、履歴に欠落があります。詳細と成果物を読み直しています。"
                // Single-shot resync: bypass stale ETag / in-flight skip, then adopt
                // the server-provided recovery cursor (or freshly fetched oldestSeq).
                detailETag = nil
                await refreshSnapshot(.changed, force: true)
                let recovery = Self.eventGapRecovery(from: error, fallbackOldestSeq: session?.events.oldestSeq)
                cursor = recovery.cursor
                afterSeq = recovery.afterSeq
                events.removeAll()
                consecutiveGaps += 1
                if consecutiveGaps >= 3 { return }
                if consecutiveGaps >= 2 { try? await Task.sleep(for: .seconds(2)) }
            } catch {
                guard !Task.isCancelled else { return }
                guard Self.pollOutcome(for: error) != .stopped else { poll.complete(.stopped); return }
                // Losing the event feed shouldn't prevent the deadline from
                // reopening the transcript once the Bridge becomes reachable.
                await refreshSnapshot(.heartbeat)
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func restoreTranscriptCache() {
        let cache = LAAWorkSessionCache.shared
        if let cachedSession: LAAWorkSession = cache.readMemoryOnly(LAAWorkSession.self, device: bridge.deviceID, target: id) {
            session = cachedSession
            detailFromCacheOrLive = true
            detailETag = cache.etag(store: drafts, device: bridge.deviceID, target: id)
        } else if session?.id != id {
            session = seed
            detailFromCacheOrLive = false
            detailETag = nil
        }
        lastMessagePreview = cache.readMemoryOnly(LAAWorkLastMessagePreview.self, device: bridge.deviceID, target: id + ":last")
            ?? cache.lastMessage(device: bridge.deviceID, sessionID: id)
        let cachedHistory: [LAAWorkConversationMessage]? = cache.readMemoryOnly(
            [LAAWorkConversationMessage].self, device: bridge.deviceID, target: id + ":messages")
        if cachedHistory != nil {
            historyETag = cache.etag(store: drafts, device: bridge.deviceID, target: id + ":messages")
        }
        if workChildren.isEmpty,
           let cachedChildren: [LAAWorkSession] = cache.readMemoryOnly([LAAWorkSession].self, device: bridge.deviceID, target: id + ":children") {
            workChildren = cachedChildren.filter { $0.parentId == id }
        }
        applyTranscriptCache(cachedHistory)
    }

    /// The disk path runs before the first network request but off the main
    /// actor; a RAM hit above already became the first frame synchronously.
    private func restoreTranscriptCacheAsync() async {
        let cache = LAAWorkSessionCache.shared
        if workChildren.isEmpty,
           let cachedChildren: [LAAWorkSession] = await cache.readAsync(
            [LAAWorkSession].self, store: drafts, device: bridge.deviceID, target: id + ":children") {
            if workChildren.isEmpty {
                workChildren = cachedChildren.filter { $0.parentId == id }
            }
        }
        if !detailFromCacheOrLive,
           let cachedSession: LAAWorkSession = await cache.readAsync(
            LAAWorkSession.self, store: drafts, device: bridge.deviceID, target: id) {
            session = cachedSession
            detailFromCacheOrLive = true
            detailETag = cache.etag(store: drafts, device: bridge.deviceID, target: id)
            lastDetailData = try? snapshotData(cachedSession)
        }
        if lastMessagePreview == nil,
           let preview: LAAWorkLastMessagePreview = await cache.readAsync(
            LAAWorkLastMessagePreview.self, store: drafts, device: bridge.deviceID, target: id + ":last") {
            lastMessagePreview = preview
        }
        if !historyReady {
            let cachedHistory: [LAAWorkConversationMessage]? = await cache.readAsync(
                [LAAWorkConversationMessage].self, store: drafts, device: bridge.deviceID, target: id + ":messages")
            if !historyReady, let cachedHistory {
                historyETag = cache.etag(store: drafts, device: bridge.deviceID, target: id + ":messages")
                applyTranscriptCache(cachedHistory)
            }
        }
    }

    private func applyTranscriptCache(_ cachedHistory: [LAAWorkConversationMessage]?) {
        // A copy saved before paging may hold the whole history: open on its
        // latest page, and let the first read say whether older ones exist.
        messages = Array((cachedHistory ?? []).filter { $0.role != "tool" }.suffix(LAAWorkTranscriptPages.pageSize))
        historyReady = cachedHistory != nil
        canLoadOlder = false; backfilled = false; automaticPrefix = false; loadingOlder = false; recentAttempt = nil
        sentEchoes = []
        compacting = false
        lastDetailData = session.flatMap { try? snapshotData($0) }
        lastHistoryFingerprint = HistoryFingerprint(messages)
        cursor = nil
        events.removeAll()
        // The remembered conversation is enough to place the page: waiting for
        // the Mac here left a long transcript at its top, and a touch in that
        // window stopped it from ever following to the bottom.
        openingReady = true
    }

    private func beginStop() {
        guard let key = stopKey, let body = "{}".data(using: .utf8),
              let item = LAAWorkDrafts.reserve(drafts, key: key, text: "中断要求", body: body,
                                               idempotency: LAABridgeIdempotencyKey()) else {
            Haptics.error()
            failure = "中断要求を端末に安全に記録できませんでした。"; return
        }
        Haptics.warning()
        Task { await performStop(item) }
    }

    @MainActor private func performStop(_ item: ComposerDraftStore.Submission) async {
        guard LAAWorkDrafts.canRepeat(item) else { failure = LAAWorkDrafts.expiredMessage; return }
        guard let (body, key) = LAAWorkDrafts.request(item) else { failure = "中断要求の記録を読み取れません。"; return }
        drafts.markSubmissionActive(item.id)
        stopping = true
        defer { stopping = false }
        do {
            let _: LAAWorkSession = try await LAAWorkHTTP.write(bridge, path: "/v1/sessions/\(id)/interrupt", body: body, key: key)
            if !drafts.finishSubmission(item.id, restoring: false) { failure = "結果を端末に保存できません。中断状態を確認してください。" }
            await refreshSnapshot()
        } catch let error as LAABridgeHTTPError {
            if LAAWorkHTTP.outcomeUnknown(error) { drafts.markSubmissionUnknown(item.id) }
            else { _ = drafts.finishSubmission(item.id, restoring: false) }
            let explanation = LAAWorkHTTP.message(error)
            await refreshSnapshot()
            notice = explanation
        } catch {
            drafts.markSubmissionUnknown(item.id)
            notice = "中断要求の結果は未確認です。中断済みとは表示しません。"
            await refreshSnapshot()
        }
    }
}

/// Ada is Work's host, not the session's harness or its selected model.
struct LAAWorkHeaderAvatar: View {
    static let staff = LAAStaff.cto
    let session: LAAWorkSession
    let size: CGFloat
    let obscured: Bool

    static func motion(phase: String, needsDecision: Bool) -> LAAStaffMotionState {
        if needsDecision { return .idle }
        switch LAAWorkStatus.session(phase) {
        case .running: return .thinking
        case .error: return .error
        case .done, .stopped: return .done
        case .waiting, .pending, .decision: return .idle
        }
    }

    static func topOverlap(compact: Bool) -> CGFloat {
        // Ada's first opaque pixel is 16% down, a little higher than Chat's
        // typical art. Leave three points for the goggles during the lean.
        LAAConversationHeaderLayout.controlHeight + (compact ? 8 : 10)
    }

    var body: some View {
        LAAHeaderAvatar(profile: LAAGroup.profile(Self.staff), name: Self.staff.name, size: size,
                        motion: Self.motion(phase: session.phase, needsDecision: session.needsDecision),
                        surface: .work, obscured: obscured || session.isArchived)
    }
}

/// Compact inline Colab-allocation cue placed inside an existing header row.
/// Never adds an extra row or nested pill, relies on DESIGN.md semantic/accent
/// tokens (Light/Dark contrast >= 4.5:1), and hides cleanly when idle, stale,
/// or unknown.
struct LAAWorkColabInlineBadge: View {
    let colab: LAAWorkSession.ColabStatus?
    var now: Date = Date()
    var showsLeadingDivider: Bool = true

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    static func usesFixedHorizontalWidth(for typeSize: DynamicTypeSize) -> Bool {
        !typeSize.isAccessibilitySize
    }

    var body: some View {
        if let colab, let label = colab.inlineText(at: now) {
            let dotColor = colab.scope == .session ? LAAColor.positive : LAAColor.link
            let fixedWidth = Self.usesFixedHorizontalWidth(for: dynamicTypeSize)
            HStack(spacing: LAASpace.s4) {
                if showsLeadingDivider {
                    Rectangle()
                        .fill(LAAColor.separator)
                        .frame(width: LAAStroke.rule, height: LAASpace.s12)
                        .accessibilityHidden(true)
                }
                Circle()
                    .fill(dotColor)
                    .frame(width: LAASpace.s8 - LAAStroke.rule * 2, height: LAASpace.s8 - LAAStroke.rule * 2)
                    .accessibilityHidden(true)
                Text(verbatim: label)
                    .laaTextStyle(.note)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.link)
                    .lineLimit(fixedWidth ? 1 : 2)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: fixedWidth, vertical: false)
            }
            .fixedSize(horizontal: fixedWidth, vertical: false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: colab.accessibilityDescription(at: now) ?? label))
            .accessibilityIdentifier("work.session.header.colab")
        }
    }
}

/// Session header pill backed by the shared `LAAConversationHeaderPill`:
/// compact identity row (harness, title, optional inline Colab status) when idle,
/// expanding downward for the running turn's thinking orb, status word, and clock.
struct LAAWorkSessionHeaderPill: View {
    let session: LAAWorkSession
    var working: LAAWorkingStatus? = nil
    var obscured: Bool = false
    var now: Date = Date()
    var action: () -> Void = {}

    static func accessibilityLabel(
        session: LAAWorkSession,
        phase: String,
        now: Date = Date()
    ) -> String {
        let base = session.name + "、" + LAAWorkPresentation.phase(phase)
        if let colabText = session.colab?.accessibilityDescription(at: now) {
            return base + "、" + colabText
        }
        return base
    }

    private var phase: String {
        session.needsDecision ? "awaiting_decision" : session.phase
    }

    var body: some View {
        LAAConversationHeaderPill(
            working: working,
            obscured: obscured,
            label: Self.accessibilityLabel(session: session, phase: phase, now: now),
            value: "",
            hint: "Show First Prompt",
            identifier: "work.session.detail.title",
            activityIdentifier: "work.working",
            action: action
        ) {
            HStack(spacing: LAASpace.s8) {
                LAAHarnessMark(harness: LAAHarness.sessionHarness(for: session), size: 26)
                Text(verbatim: session.name)
                    .laaTextStyle(.body).fontWeight(.semibold)
                    .foregroundStyle(LAAColor.text)
                    .multilineTextAlignment(.center)
                    .lineLimit(2).allowsTightening(true).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                LAAWorkColabInlineBadge(colab: session.colab, now: now)
            }
        }
    }
}
#endif
