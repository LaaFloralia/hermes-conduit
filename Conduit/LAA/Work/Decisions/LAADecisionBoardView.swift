#if LAA_BUILD
import LAAKit
import SwiftUI

/// The Work hub's board: one row per thing waiting for the owner. The title
/// says what to decide; one quiet line adds source, deadline and the
/// recommended choice. On the Mac the list keeps its column and the chosen
/// decision opens beside it instead of in a sheet.
struct LAADecisionBoardView: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.laaDesktop) private var laaDesktop
    @ObservedObject var board: LAADecisionBoard
    @ObservedObject var drafts: ComposerDraftStore
    @State private var selected: LAADecision?
    /// The decision shown in the Mac detail column.
    @State private var selectedID: String?
    /// Answers sent from this screen. A delivered answer leaves the board, so
    /// the list keeps its own record for the Answered section and the detail.
    @State private var answered: [LAADecision] = []
    /// For each row in `answered`, the board reads started when it got there.
    /// It leaves once a later read has come back without it, so a delivered
    /// answer does not stay on the board (2026-11-23). A record opened from a
    /// link stays while it is the one shown.
    @State private var answeredMark: [String: Int] = [:]
    @State private var linkedOnly = Set<String>()
    @State private var retrying: String?
    @State private var retryFailure: [String: String] = [:]
    @State private var retried = 0
    @FocusState private var listFocused: Bool
    /// A picture viewer is open over the detail: Esc is the viewer's.
    @State private var viewerOpen = false
    /// Monet-delegable open items stay folded away from the owner's Open list
    /// until Monet answers or the owner opens the section (owner policy 2026-11-26/28).
    @State private var monetExpanded = false
    /// 回答済み is closed until the owner opens it, on the phone and the Mac.
    @State private var settledExpanded: Bool = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-laa-decisions-expand-settled") { return true }
        #endif
        return LAADecisionSettled.expandedByDefault
    }()
    #if DEBUG
    /// Snapshots draw the list without a network read.
    var loadsOnAppear = true
    #endif

    var body: some View {
        content
            .background(LAAColor.background)
            .tint(LAAColor.link)
            .refreshable { await board.load(bridge) }
            .task(id: bridge.revision) {
                #if DEBUG
                guard loadsOnAppear else { return }
                #endif
                await board.refreshIfStale(bridge)
            }
            .onChange(of: board.linkedID, initial: true) { _, _ in openLinked() }
            .onChange(of: board.items) { _, _ in openLinked() }
            .onChange(of: knownIDs, initial: true) { _, _ in selectFirstIfNeeded() }
            .onChange(of: board.lastLoadStart) { _, start in pruneAnswered(after: start) }
            .laaPhoneDetail(desktop: laaDesktop, item: $selected) { item in
                NavigationStack {
                    LAADecisionDetailView(item: item, board: board, drafts: drafts, onAnswered: remember) { _ in
                        selected = nil
                    }
                }
                .environmentObject(bridge)
                .laaSheetSize(.page)
            }
            .sensoryFeedback(.success, trigger: retried)
            .laaMacSectionCommands(LAAMacSectionCommands(
                canCreate: false,
                canReload: Self.macReloadEnabled(paired: bridge.status == .paired, loading: board.loading),
                reload: { Task { await board.load(bridge) } }
            ))
            .accessibilityIdentifier("work.decisions")
    }

    static func macReloadEnabled(paired: Bool, loading: Bool) -> Bool {
        paired && !loading
    }

    @ViewBuilder private var content: some View {
        switch board.phase {
        case .unsupported:
            message(title: LAADecisionCopy.unsupported, detail: LAADecisionCopy.unsupportedDetail,
                    identifier: "work.decisions.unsupported")
        case .failed(let text) where board.items.isEmpty && settledItems.isEmpty:
            message(title: "判断ボードを読めません", detail: text,
                    identifier: "work.decisions.failure", retry: true)
        case .idle where board.loading:
            LAALoadingDots().padding(LAASpace.s24)
        default:
            if openItems.isEmpty && inFlightItems.isEmpty && monetQueueItems.isEmpty && settledItems.isEmpty && !board.loading {
                message(title: LAADecisionCopy.empty, identifier: "work.decisions.empty")
            } else if laaDesktop {
                desktopBoard
            } else {
                phoneList
            }
        }
    }

    // MARK: Rows

    /// Splits active board rows so Monet-delegable (`【任せられる】` / `unmarked`) items
    /// never appear mixed into the owner's Open list (owner policy 2026-11-26 / 2026-11-28).
    static func partitionBoard(_ items: [LAADecision]) -> (open: [LAADecision], inFlight: [LAADecision], monetQueue: [LAADecision]) {
        let open = items.filter { $0.answer == nil && !$0.isMonetQueue }
        let inFlight = items.filter { $0.answer != nil && !($0.isMonetQueue && $0.answeredByMonet) }
        let monetQueue = items.filter { ($0.answer == nil && $0.isMonetQueue) || ($0.answer != nil && $0.isMonetQueue && $0.answeredByMonet) }
        return (open, inFlight, monetQueue)
    }

    private var openItems: [LAADecision] { Self.partitionBoard(board.items).open }

    /// Answers the Bridge still holds for the owner: a failed delivery with its
    /// retry, or one on its way. They stay in view under Open, never folded away.
    private var inFlightItems: [LAADecision] { Self.partitionBoard(board.items).inFlight }

    /// Open items Monet answers on the owner's behalf, folded out of the owner's
    /// Open section so only owner-required decisions stay in view.
    private var monetQueueItems: [LAADecision] { Self.partitionBoard(board.items).monetQueue }

    /// The one 回答済み area: the Bridge's settled answers of the last day,
    /// with this device's just-sent answers and linked records.
    private var settledItems: [LAADecision] {
        LAADecisionSettled.rows(board: board.settled, local: answered, linkedOnly: linkedOnly,
                                onBoard: Set(board.items.map(\.id)))
    }

    /// The rows the arrow keys walk: folded sections are skipped.
    private var rowIDs: [String] {
        (openItems + inFlightItems + (monetExpanded ? monetQueueItems : []) + (settledExpanded ? settledItems : [])).map(\.id)
    }

    /// Every row that can stay selected, folded or not.
    private var knownIDs: [String] { (openItems + inFlightItems + monetQueueItems + settledItems).map(\.id) }

    private var selectedItem: LAADecision? {
        guard let selectedID else { return nil }
        return board.items.first { $0.id == selectedID } ?? settledItems.first { $0.id == selectedID }
            ?? answered.first { $0.id == selectedID }
    }

    /// Card rows on the paper under English eyebrow headers (`SPEC.md` §A, `decision-card`).
    private var phoneList: some View {
        List {
            if case .failed(let text) = board.phase {
                Section {
                    loadNotice(text)
                        .listRowInsets(EdgeInsets(top: LAASpace.s8, leading: LAADecisionCardMetrics.phoneMargin,
                                                  bottom: LAASpace.s8, trailing: LAADecisionCardMetrics.phoneMargin))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            if openItems.isEmpty && inFlightItems.isEmpty {
                Section {
                    Text(verbatim: LAADecisionCopy.empty)
                        .laaTextStyle(.body).foregroundStyle(LAAColor.secondaryText)
                        .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
                        .listRowInsets(EdgeInsets(top: 0, leading: LAADecisionCardMetrics.phoneMargin,
                                                  bottom: LAASpace.s12, trailing: LAADecisionCardMetrics.phoneMargin))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .accessibilityIdentifier("work.decisions.empty")
                }
            }
            if !openItems.isEmpty || !inFlightItems.isEmpty {
                Section {
                    ForEach(openItems + inFlightItems) { item in phoneRow(item) }
                } header: {
                    phoneHeader(LAADecisionCopy.openSection, count: openItems.count + inFlightItems.count)
                }
            }
            if !monetQueueItems.isEmpty {
                Section {
                    if monetExpanded {
                        ForEach(monetQueueItems) { item in phoneRow(item) }
                    }
                } header: {
                    monetHeader
                        .padding(.horizontal, LAADecisionCardMetrics.phoneMargin)
                        .padding(.top, (!openItems.isEmpty || !inFlightItems.isEmpty) ? LAASpace.s8 : LAASpace.s4)
                        .listRowInsets(EdgeInsets())
                        .background(LAAColor.background)
                }
            }
            if !settledItems.isEmpty {
                Section {
                    if settledExpanded {
                        ForEach(settledItems) { item in phoneRow(item) }
                    }
                } header: {
                    settledHeader
                        .padding(.horizontal, LAADecisionCardMetrics.phoneMargin)
                        .padding(.top, (!openItems.isEmpty || !inFlightItems.isEmpty || !monetQueueItems.isEmpty) ? LAASpace.s8 : LAASpace.s4)
                        .listRowInsets(EdgeInsets())
                        .background(LAAColor.background)
                }
            }
        }
        .listStyle(.plain).textCase(nil)
        .listSectionSpacing(0)
        .scrollIndicators(.hidden)
        .environment(\.defaultMinListRowHeight, 1)
        .scrollContentBackground(.hidden)
    }

    private func phoneRow(_ item: LAADecision) -> some View {
        row(item)
            .listRowInsets(EdgeInsets(top: 0, leading: LAADecisionCardMetrics.phoneMargin,
                                      bottom: LAADecisionCardMetrics.cardGap, trailing: LAADecisionCardMetrics.phoneMargin))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    private func phoneHeader(_ title: String, count: Int) -> some View {
        LAADecisionSectionHeader(title: title, count: count)
            .padding(.horizontal, LAADecisionCardMetrics.phoneMargin)
            .padding(.top, LAASpace.s8)
            .padding(.bottom, LAADecisionCardMetrics.headerToCard)
            .listRowInsets(EdgeInsets())
            .background(LAAColor.background)
    }

    private func loadNotice(_ text: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: LAASpace.s8) { loadNote(text); reloadAction }
            VStack(alignment: .leading, spacing: LAASpace.s4) { loadNote(text); reloadAction }
        }
    }

    @ViewBuilder private func loadNote(_ text: String) -> some View {
        if board.readIsStale && (!board.items.isEmpty || !settledItems.isEmpty) {
            LAAReconnectNotice(active: board.loading)
        } else {
            Text(verbatim: text).laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
        }
    }

    private var reloadAction: some View {
        Button { Task { await board.load(bridge) } } label: {
            Text(verbatim: "Retry").laaControlHitTarget()
        }
        .buttonStyle(.plain).foregroundStyle(LAAColor.link)
        .disabled(board.loading)
    }

    private var desktopBoard: some View {
        let scale = LAADecisionCardMetrics.scale
        return LAADecisionListDetail {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: LAADecisionCardMetrics.cardGap) {
                        if case .failed(let text) = board.phase {
                            loadNotice(text)
                        }
                        if openItems.isEmpty && inFlightItems.isEmpty {
                            HStack(spacing: LAASpace.s8 * scale) {
                                Text(verbatim: LAADecisionCopy.empty)
                                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                                    .accessibilityIdentifier("work.decisions.empty")
                                Spacer(minLength: 0)
                                desktopReloadButton
                            }
                            .padding(.vertical, LAASpace.s8 * scale)
                        } else {
                            HStack(alignment: .center, spacing: LAASpace.s8 * scale) {
                                LAADecisionSectionHeader(title: LAADecisionCopy.openSection,
                                                         count: openItems.count + inFlightItems.count)
                                desktopReloadButton
                            }
                            ForEach(openItems + inFlightItems) { item in
                                row(item, selected: selectedID == item.id).id(item.id)
                            }
                        }
                        if !monetQueueItems.isEmpty {
                            monetHeader
                                .padding(.top, (!openItems.isEmpty || !inFlightItems.isEmpty) ? LAASpace.s16 * scale : 0)
                            if monetExpanded {
                                ForEach(monetQueueItems) { item in
                                    row(item, selected: selectedID == item.id).id(item.id)
                                }
                            }
                        }
                        if !settledItems.isEmpty {
                            settledHeader
                                .padding(.top, (!openItems.isEmpty || !inFlightItems.isEmpty || !monetQueueItems.isEmpty) ? LAASpace.s16 * scale : 0)
                            if settledExpanded {
                                ForEach(settledItems) { item in
                                    row(item, selected: selectedID == item.id).id(item.id)
                                }
                            }
                        }
                    }
                    .padding(.leading, LAADecisionCardMetrics.macListLeading)
                    .padding(.trailing, LAADecisionCardMetrics.macListTrailing)
                    .padding(.top, LAASpace.s16 * scale)
                    .padding(.bottom, LAASpace.s32 * scale)
                }
                .onChange(of: selectedID) { _, id in
                    guard let id else { return }
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { proxy.scrollTo(id) }
                }
            }
            .background(LAAColor.background)
            .focusable()
            .focusEffectDisabled()
            .focused($listFocused)
            .onAppear { listFocused = true }
            // A Mac outline's keys: → opens 回答済み, ← closes it.
            .onKeyPress(.rightArrow) {
                guard !settledItems.isEmpty, !settledExpanded else { return .ignored }
                setSettled(true); return .handled
            }
            .onKeyPress(.leftArrow) {
                guard settledExpanded else { return .ignored }
                setSettled(false); return .handled
            }
            .onKeyPress(.upArrow) { move(-1); return .handled }
            .onKeyPress(.downArrow) { move(1); return .handled }
            .onKeyPress(.return) { if selectedID == nil { selectedID = rowIDs.first }; return .handled }
            .onKeyPress(.escape) { guard !viewerOpen else { return .ignored }; selectedID = nil; return .handled }
            .accessibilityIdentifier("work.decisions.list")
        } detail: {
            if let item = selectedItem {
                LAADecisionDetailView(item: item, board: board, drafts: drafts, onAnswered: remember) { _ in }
                    // A retry that went through is a new record: the screen
                    // starts over, so no stale failure line can stay.
                    .id(item.id + ":" + (item.delivery?.state ?? "-"))
                    .environment(\.laaDecisionViewerOpen, $viewerOpen)
            } else {
                LAAMacEmptyDetail(symbol: "tray", title: "判断を選んでください。")
            }
        }
        .accessibilityIdentifier("work.decisions.desktop")
    }

    private var desktopReloadButton: some View {
        LAAChromeIconButton(systemName: "arrow.clockwise", label: "再読み込み", identifier: "work.decisions.reload") {
            Task { await board.load(bridge) }
        }
        .disabled(board.loading)
    }

    private var monetHeader: some View {
        LAADecisionFoldHeader(
            title: LAADecisionCopy.monetSection,
            count: monetQueueItems.count,
            expanded: monetExpanded,
            identifier: "work.decisions.monet"
        ) {
            setMonet(!monetExpanded)
        }
    }

    private func setMonet(_ open: Bool) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { monetExpanded = open }
    }

    private var settledHeader: some View {
        LAADecisionFoldHeader(
            title: LAADecisionSettled.title,
            count: settledItems.count,
            expanded: settledExpanded,
            identifier: "work.decisions.settled"
        ) {
            setSettled(!settledExpanded)
        }
    }

    private func setSettled(_ open: Bool) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { settledExpanded = open }
    }

    private func row(_ item: LAADecision, selected: Bool = false) -> some View {
        let chosenImage = item.answeredOptionImage
        let identifier = item.answer == nil ? "work.decision.\(item.id)" : "work.decision.answered.\(item.id)"
        return LAADecisionCard(
            shape: item.isMonetQueue ? .hollowSquare : .solidSquare,
            category: item.isMonetQueue ? "Monet" : "Owner",
            ref: item.kind == .board ? item.ref : nil,
            trailingStatus: Self.cardTrailingStatus(item),
            title: item.title,
            titleWeight: Self.cardTitleWeight(item),
            summary: LAADecisionCardMetrics.compactPreview(item.summary),
            keyLine: Self.cardKeyLine(item),
            source: item.sourceLine,
            showsImageGlyph: !item.images.isEmpty && chosenImage == nil,
            note: cardNote(item),
            needsAttention: Self.needsAttention(item),
            selected: selected,
            desktop: laaDesktop,
            open: { show(item) },
            accessibilityLabel: LAADecisionCopy.accessibilityLabel(item),
            accessibilityIdentifier: identifier,
            hasThumbnail: chosenImage != nil,
            thumbnail: {
                if let chosenImage {
                    LAADecisionImageView(decisionID: item.id, image: chosenImage, size: .thumb)
                        .accessibilityIdentifier("work.decision.row.chosenImage")
                }
            },
            contextMenu: { rowMenu(item) }
        )
    }

    @ViewBuilder private func rowMenu(_ item: LAADecision) -> some View {
        Button { show(item) } label: { Text(verbatim: "Open") }
        if item.deliveryFailed {
            Button { Task { await retry(item) } } label: { Text(verbatim: "Resend") }
        }
    }

    /// Monet's one-line reason under its settled answer.
    private func settledReason(_ item: LAADecision) -> String? {
        guard item.isSettled, item.answeredByMonet, let reason = item.answer?.reason?
            .trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty else { return nil }
        return reason
    }

    private func cardNote(_ item: LAADecision) -> LAADecisionCardNote? {
        if item.deliveryFailed {
            let reason = retryFailure[item.id] ?? LAADecisionCopy.deliveryError(item.delivery?.error)
            let isSending = retrying == item.id
            return .init(
                warning: LAADecisionCopy.notDelivered,
                text: reason,
                action: .init(
                    label: isSending ? "Sending…" : "Resend",
                    icon: isSending ? nil : .sync,
                    disabled: retrying != nil,
                    identifier: "work.decision.retry.\(item.id)"
                ) {
                    Task { await retry(item) }
                }
            )
        }
        if item.answer != nil, !item.isSettled, item.delivery?.state == "pending" {
            return .init(
                warning: nil,
                text: item.deliveryWaiting ? LAADecisionCopy.waiting : LAADecisionCopy.pendingDetail,
                action: nil
            )
        }
        if let reason = settledReason(item) {
            return .init(warning: nil, text: reason, action: nil)
        }
        return nil
    }

    static func cardTitleWeight(_ item: LAADecision) -> LAADecisionCardTitleWeight {
        if item.isSettled { return .regular }
        if item.isMonetQueue && item.answer == nil { return .medium }
        return .strong
    }

    static func cardTrailingStatus(_ item: LAADecision, now: Date = Date()) -> LAADecisionCardTrailingStatus? {
        if item.isSettled, let answer = item.answer {
            let word = item.delivery?.state == "stored" ? LAADecisionCopy.recorded : LAADecisionCopy.replied
            let text = Self.clock(answer.answeredAt).map { "\(word) \($0)" } ?? word
            return .init(kind: .settled, text: text)
        }
        if item.deliveryFailed { return nil }
        if item.answer != nil && item.delivery?.state == "pending" {
            return .init(kind: .waiting, text: "Waiting")
        }
        if let deadline = LAADecisionDeadline.describe(item.deadline, now: now) {
            let urgent = deadline.urgent && !item.isMonetQueue
            return .init(kind: urgent ? .urgent : .plain, text: deadline.text)
        }
        return nil
    }

    static func cardKeyLine(_ item: LAADecision) -> LAADecisionCardKeyLine? {
        if item.isSettled, let answer = item.answer {
            let key = LAADecisionSettled.mark(item) ?? "回答"
            return .init(checked: true, key: key, value: answer.label)
        }
        if let answer = item.answer {
            return .init(checked: false, key: "回答", value: answer.label)
        }
        if let recommended = item.recommended {
            return .init(checked: false, key: LAADecisionCopy.recommended, value: recommended.label)
        }
        return nil
    }

    private func message(title: String, detail: String? = nil, identifier: String, retry: Bool = false) -> some View {
        VStack(spacing: LAASpacing.x3) {
            Text(verbatim: title)
                .laaTextStyle(.body).foregroundStyle(LAAColor.secondaryText)
                .multilineTextAlignment(.center)
            if let detail {
                Text(verbatim: detail)
                    .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    .multilineTextAlignment(.center)
            }
            if retry {
                Button { Task { await board.load(bridge) } } label: { Text(verbatim: "Retry") }
                    .laaGlassButton()
            }
        }
        .padding(LAASpacing.x8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier(identifier)
    }

    // MARK: Selection

    private func show(_ item: LAADecision) {
        if laaDesktop {
            // A record read from a link is not in the list yet; keep it so the
            // detail column has something to show.
            if !board.items.contains(where: { $0.id == item.id }) {
                if !board.settled.contains(where: { $0.id == item.id }) { store(item) }
                setSettled(true)
            } else if monetQueueItems.contains(where: { $0.id == item.id }) {
                setMonet(true)
            }
            selectedID = item.id
        } else {
            selected = item
        }
    }

    private func store(_ item: LAADecision) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.35)) {
            answered.removeAll { $0.id == item.id }
            answered.insert(item, at: 0)
        }
        answeredMark[item.id] = board.loadsStarted
        linkedOnly.insert(item.id)
    }

    /// An answer that left for the conversation: the row moves to Answered
    /// until the next board read comes back.
    private func remember(_ item: LAADecision) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.35)) {
            answered.removeAll { $0.id == item.id }
            answered.insert(item, at: 0)
            board.remove(item.id)
        }
        answeredMark[item.id] = board.loadsStarted
        linkedOnly.remove(item.id)
    }

    /// Drops the Answered rows a read that began after them no longer lists.
    private func pruneAnswered(after start: Int) {
        let keep = Self.keptAnswered(answered, marks: answeredMark, linkedOnly: linkedOnly, selectedID: selectedID,
                                     boardIDs: Set((board.items + board.settled).map(\.id)), lastLoadStart: start)
        guard keep.count != answered.count else { return }
        let kept = Set(keep.map(\.id))
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.35)) { answered = keep }
        answeredMark = answeredMark.filter { kept.contains($0.key) }
        linkedOnly = linkedOnly.intersection(kept)
    }

    /// Pure rule for `pruneAnswered`, for unit tests.
    static func keptAnswered(_ answered: [LAADecision], marks: [String: Int], linkedOnly: Set<String>,
                             selectedID: String?, boardIDs: Set<String>, lastLoadStart: Int) -> [LAADecision] {
        answered.filter { item in
            if boardIDs.contains(item.id) { return true }
            if linkedOnly.contains(item.id), item.id == selectedID { return true }
            guard let mark = marks[item.id] else { return false }
            return lastLoadStart <= mark
        }
    }

    /// A selection inside a closed 回答済み stays; a vanished one moves to the
    /// first row the keys can reach.
    private func selectFirstIfNeeded() {
        guard laaDesktop else { return }
        if let selectedID, knownIDs.contains(selectedID) { return }
        selectedID = rowIDs.first
    }

    private func move(_ delta: Int) {
        let ids = rowIDs
        guard !ids.isEmpty else { return }
        guard let current = selectedID.flatMap(ids.firstIndex(of:)) else {
            selectedID = delta > 0 ? ids.first : ids.last
            return
        }
        selectedID = ids[min(max(current + delta, 0), ids.count - 1)]
    }

    private func openLinked() {
        #if DEBUG
        guard loadsOnAppear else { return }
        #endif
        guard let id = board.linkedID, board.phase != .idle else { return }
        if let item = board.items.first(where: { $0.id == id }) {
            board.linkedID = nil
            show(item)
        } else if board.phase == .loaded, id.hasPrefix("dec_") {
            // An answered or withdrawn decision is not on the board; read it so
            // the link still shows what happened instead of doing nothing.
            board.linkedID = nil
            Task {
                if let record: LAADecision = try? await bridge.read("/v1/decisions/\(id)"),
                   record.id == id { show(record) }
            }
        }
    }

    private func retry(_ item: LAADecision) async {
        retrying = item.id
        defer { retrying = nil }
        switch await board.retry(item, bridge: bridge) {
        case .done:
            retryFailure[item.id] = nil
            retried += 1
            remember(board.records[item.id] ?? Self.delivered(item))
        case .notDelivered(let reason), .failed(let reason):
            retryFailure[item.id] = reason
        case .gone:
            // The row already left the board; nothing is left to retry.
            retryFailure[item.id] = nil
        }
    }

    /// The same record with its delivery confirmed, so the Answered row does
    /// not keep the retry block after it went through.
    static func delivered(_ item: LAADecision) -> LAADecision {
        LAADecision(kind: item.kind, id: item.id, ref: item.ref, status: item.status, title: item.title,
                    summary: item.summary, options: item.options, allowOther: item.allowOther, impact: item.impact,
                    deadline: item.deadline, source: item.source, sourceRef: item.sourceRef, createdAt: item.createdAt,
                    answer: item.answer,
                    delivery: .init(state: "delivered", attempts: item.delivery?.attempts,
                                    deliveredAt: item.delivery?.deliveredAt, error: nil),
                    sessionId: item.sessionId, category: item.category, images: item.images,
                    overturned: item.overturned, monetAnswer: item.monetAnswer)
    }

    // MARK: Text

    /// Source, deadline and the recommended choice on one quiet line; a close
    /// deadline is the only part that takes the attention colour.
    static func meta(_ item: LAADecision, now: Date = Date()) -> AttributedString? {
        var line = AttributedString()
        func add(_ text: String, color: Color = LAAColor.secondaryText, strong: Bool = false) {
            if !line.characters.isEmpty {
                var separator = AttributedString(" · ")
                separator.foregroundColor = LAAColor.secondaryText
                line += separator
            }
            var piece = AttributedString(text)
            piece.foregroundColor = color
            if strong { piece.inlinePresentationIntent = .stronglyEmphasized }
            line += piece
        }
        if let source = item.sourceLine { add(source) }
        if item.isMonetQueue { add("Monet担当") }
        if let deadline = LAADecisionDeadline.describe(item.deadline, now: now) {
            add(deadline.text, color: deadline.urgent ? LAAColor.attention : LAAColor.secondaryText, strong: deadline.urgent)
        }
        // An answer that did not arrive shows what was chosen, not the advice.
        if let answer = item.answer { add("回答 \(answer.label)") }
        else if let recommended = item.recommended { add("\(LAADecisionCopy.recommended) \(recommended.label)") }
        else if item.kind == .session, !item.summary.isEmpty { add(item.summary) }
        return line.characters.isEmpty ? nil : line
    }

    /// `S5 · 会話 · 返答済み 20:40`: the source, then when the answer went back.
    static func answeredLine(_ item: LAADecision, answer: LAADecision.Answer) -> AttributedString {
        var line = AttributedString()
        if let source = item.sourceLine {
            var piece = AttributedString(source)
            piece.foregroundColor = LAAColor.secondaryText
            line += piece
        }
        if answer.answeredBy == "monet" {
            if !line.characters.isEmpty { line += AttributedString(" · ") }
            var piece = AttributedString(LAADecisionSettled.monetMark)
            piece.foregroundColor = LAAColor.secondaryText
            line += piece
        }
        if item.deliveryWaiting {
            if !line.characters.isEmpty {
                var separator = AttributedString(" · ")
                separator.foregroundColor = LAAColor.secondaryText
                line += separator
            }
            var piece = AttributedString(LAADecisionCopy.waiting)
            piece.foregroundColor = LAAColor.secondaryText
            line += piece
        } else if let time = clock(answer.answeredAt) {
            if !line.characters.isEmpty {
                var separator = AttributedString(" · ")
                separator.foregroundColor = LAAColor.secondaryText
                line += separator
            }
            var piece = AttributedString(LAADecisionCopy.replied + " " + time)
            piece.foregroundColor = LAAColor.secondaryText
            line += piece
        }
        return line
    }

    /// A settled row's line: `Monetの回答 · <label>`, `社長が変更 · <label>`, or
    /// the owner's label alone. The mark is quiet; the choice is in the ink.
    static func settledLine(_ item: LAADecision, answer: LAADecision.Answer) -> AttributedString {
        var line = AttributedString()
        if let mark = LAADecisionSettled.mark(item) {
            var piece = AttributedString(mark + " · ")
            piece.foregroundColor = LAAColor.secondaryText
            line += piece
        }
        var label = AttributedString(answer.label)
        label.foregroundColor = LAAColor.text
        line += label
        return line
    }

    /// `20:40` for a stamped answer, nil when the record carries no time.
    static func clock(_ stamp: String?) -> String? {
        guard let date = LAAWorkFreshness.date(stamp) else { return nil }
        let parts = Calendar.autoupdatingCurrent.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// A row that wants the owner now: a deadline inside a day, or an answer
    /// that did not reach its conversation.
    static func needsAttention(_ item: LAADecision) -> Bool {
        if item.answer != nil { return item.deliveryFailed && !item.canOverturn }
        if item.isMonetQueue { return false }
        return item.deliveryFailed || LAADecisionDeadline.describe(item.deadline)?.urgent == true
    }
}

extension LAADecision {
    /// A settled answer's chosen option's picture, for the Answered row's
    /// thumbnail (D-47 B9). Nil for an open row, a free answer, or an
    /// option without a picture.
    var answeredOptionImage: Image? {
        guard isSettled, let index = answer?.optionIndex else { return nil }
        return image(forOption: index)
    }
}
#endif
