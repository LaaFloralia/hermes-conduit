#if LAA_BUILD
import Foundation
import SwiftUI
import UserNotifications

/// Shared polling and Mac split-view selection rules for Work › Decisions
/// (Decisions, Proposals): quiet background polls keep `loading`
/// steady once loaded, and explicit Escape clears stay cleared across polls
/// while still auto-selecting on initial load or when the selected item leaves.
enum LAADecisionDesktopSelection {
    static func showsVisibleLoading(isLoaded: Bool, hasItems: Bool, quiet: Bool) -> Bool {
        if !quiet { return true }
        return !isLoaded && !hasItems
    }

    static func reconcile(
        current: String?,
        availableIDs: [String],
        navigableIDs: [String],
        userCleared: Bool
    ) -> String? {
        if let current, availableIDs.contains(current) { return current }
        if current == nil && userCleared { return nil }
        return navigableIDs.first
    }

    static func step(current: String?, navigableIDs: [String], delta: Int) -> String? {
        guard !navigableIDs.isEmpty else { return nil }
        guard let current, let index = navigableIDs.firstIndex(of: current) else {
            return delta > 0 ? navigableIDs.first : navigableIDs.last
        }
        return navigableIDs[min(max(index + delta, 0), navigableIDs.count - 1)]
    }

    static func returnSelection(current: String?, navigableIDs: [String]) -> String? {
        guard current == nil else { return current }
        return navigableIDs.first
    }
}

/// Read-only mirror of the owner's Decisions board state for Work's pipeline
/// Intake card (`01 Owner Intake`) so Sessions can display the exact same
/// waiting count and titles as the Decisions tab badge without duplicating
/// `/v1/decisions` polling or requiring an extra `@EnvironmentObject`.
@MainActor final class LAADecisionBoardSnapshotStore: ObservableObject {
    struct Snapshot: Equatable {
        let isLoaded: Bool
        let waitingItems: [LAADecision]

        var waitingCount: Int { waitingItems.count }

        static let unloaded = Snapshot(isLoaded: false, waitingItems: [])
    }

    static let shared = LAADecisionBoardSnapshotStore()

    @Published private(set) var snapshot: Snapshot = .unloaded

    func publish(phase: LAADecisionBoard.Phase, items: [LAADecision]) {
        let next = Snapshot(
            isLoaded: phase == .loaded || !items.isEmpty,
            waitingItems: items.filter(\.needsOwner)
        )
        if snapshot != next {
            snapshot = next
        }
    }
}

/// The board's state, shared by the Work hub (pill count, default section)
/// and the list. Reads and writes go through the existing Bridge session.
@MainActor final class LAADecisionBoard: ObservableObject {
    enum Phase: Equatable { case idle, loaded, unsupported, failed(String) }
    enum Outcome: Equatable {
        /// Delivered to the conversation, or stored for an agent without one.
        case done(stored: Bool)
        /// The answer is saved but the conversation did not receive it.
        case notDelivered(String)
        /// Nothing was recorded, or the result is unknown; the same request can be sent again.
        case failed(String)
        /// The conversation that asked no longer exists (or the decision was
        /// withdrawn): the row left the board and nothing can be resent.
        case gone(String)
    }

    @Published private(set) var items: [LAADecision] = [] {
        didSet { LAADecisionBoardSnapshotStore.shared.publish(phase: phase, items: items) }
    }
    /// Settled answers of the last day (Monet's and the owner's), for
    /// the closed 回答済み section. Failed and pending deliveries stay in `items`.
    @Published private(set) var settled: [LAADecision] = []
    @Published private(set) var phase: Phase = .idle {
        didSet { LAADecisionBoardSnapshotStore.shared.publish(phase: phase, items: items) }
    }
    @Published private(set) var loading = false
    @Published private(set) var readIsStale = false
    /// The hub picks the board once, the first time it has something waiting.
    var choseDefaultSection = false
    /// A link's decision id, consumed once the list can present it.
    @Published var linkedID: String?
    /// Same request id for a repeat after an unknown outcome, so the Bridge
    /// replays instead of answering twice.
    private var requestIDs: [String: LAABridgeIdempotencyKey] = [:]

    @Published private(set) var records: [String: LAADecision] = [:]
    /// What the owner typed for each open decision, kept until the answer is
    /// recorded: a refused or failed send leaves it to send again, and
    /// reopening the decision finds it.
    var noteDrafts: [String: String] = [:]
    private var sendingIDs = Set<String>()
    private var writeRevisions: [String: Int] = [:]

    private var loadedAt: Date?
    /// Last ETag returned by `GET /v1/decisions` for conditional 304 polls.
    private(set) var currentETag: String?
    /// Full last-loaded decision page for SWR snapshot persistence.
    private(set) var cachedSnapshot: [LAADecision] = []
    private var hasRestoredCache = false
    /// Board reads started so far, and the start number of the last read
    /// that finished. A row answered here leaves Answered once a read that
    /// began after the answer has come back (2026-11-23: answered rows stayed
    /// on the board for as long as the screen lived).
    private(set) var loadsStarted = 0
    @Published private(set) var lastLoadStart = 0
    /// Incremented only when the cached decision snapshot or ETag changes so
    /// steady-state 304 polls do not re-encode the snapshot on the main actor.
    @Published private(set) var snapshotRevision = 0
    /// True after a local answer or linked-record insert until the next board
    /// read confirms it and advances `lastLoadStart` for `pruneAnswered`.
    private var needsAnsweredPrune = false
    private var visibleLoadCount = 0
    /// Decisions answered from this device. A read that was already under way
    /// when the answer went out still lists them as open; they must not come
    /// back to Open because of it.
    private var answeredHere = Set<String>()

    /// The badge and segment number: only what still needs the owner.
    var count: Int { items.filter(\.needsOwner).count }
    var badgeCount: Int { items.filter(\.countsTowardBadge).count }

    func reset() {
        loadsStarted += 1 // Discard a read initiated for the previous pairing.
        items = []; settled = []; records = [:]; phase = .idle; loadedAt = nil; answeredHere = []; readIsStale = false
        currentETag = nil; cachedSnapshot = []; hasRestoredCache = false; needsAnsweredPrune = false
    }

    func markNeedsAnsweredPrune() {
        needsAnsweredPrune = true
    }

    func restoreIfNeeded(_ cached: [LAADecision], etag: String? = nil) {
        guard phase == .idle, items.isEmpty else { return }
        cachedSnapshot = cached
        currentETag = etag
        hasRestoredCache = true
        apply(cached)
    }

    /// The hub's first read: true once, when the board has something waiting
    /// and the owner has not been sent elsewhere by a link.
    func loadForDefaultSection(_ bridge: LAABridgeSession) async -> Bool {
        await load(bridge)
        guard phase == .loaded, !choseDefaultSection else { return false }
        choseDefaultSection = true
        return count > 0
    }

    /// The list's read on appear, skipped right after the hub's own read.
    func refreshIfStale(_ bridge: LAABridgeSession, quiet: Bool = false) async {
        if let loadedAt, Date().timeIntervalSince(loadedAt) < 5, phase == .loaded { return }
        await load(bridge, quiet: quiet)
    }

    func load(_ bridge: LAABridgeSession, quiet: Bool = false) async {
        guard bridge.status == .paired else {
            if !items.isEmpty { items = [] }
            if phase != .idle { phase = .idle }
            currentETag = nil
            if readIsStale { readIsStale = false }
            return
        }
        let showLoading = LAADecisionDesktopSelection.showsVisibleLoading(
            isLoaded: phase == .loaded,
            hasItems: !items.isEmpty || !settled.isEmpty,
            quiet: quiet
        )
        if showLoading {
            visibleLoadCount += 1
            if !loading { loading = true }
        }
        defer {
            if showLoading {
                visibleLoadCount = max(0, visibleLoadCount - 1)
                if visibleLoadCount == 0 && loading { loading = false }
            }
        }
        loadsStarted += 1
        let start = loadsStarted
        let sentTag = (phase == .loaded || hasRestoredCache) ? currentETag : nil
        do {
            let response: LAABridgeResponse<LAADecisionPage> = try await bridge.request(
                method: "GET", path: "/v1/decisions", ifNoneMatch: sentTag)
            guard !Task.isCancelled, start == loadsStarted else { return }
            let snapshotChanged = response.data.items != cachedSnapshot
            let etagChanged = response.etag != currentETag
            currentETag = response.etag
            cachedSnapshot = response.data.items
            apply(response.data.items)
            if phase != .loaded { phase = .loaded }
            loadedAt = Date()
            if readIsStale { readIsStale = false }
            if snapshotChanged || etagChanged { snapshotRevision += 1 }
            if needsAnsweredPrune || snapshotChanged {
                needsAnsweredPrune = false
                if start > lastLoadStart { lastLoadStart = start }
            }
        } catch is CancellationError {
        } catch let error as LAABridgeHTTPError where error.status == 304 && sentTag != nil {
            guard !Task.isCancelled, start == loadsStarted else { return }
            let previousETag = currentETag
            if let freshTag = error.currentETag, freshTag != currentETag { currentETag = freshTag }
            if phase != .loaded { phase = .loaded }
            loadedAt = Date()
            if readIsStale { readIsStale = false }
            if currentETag != previousETag { snapshotRevision += 1 }
            if needsAnsweredPrune {
                needsAnsweredPrune = false
                if start > lastLoadStart { lastLoadStart = start }
            }
        } catch let error as LAABridgeHTTPError {
            guard start == loadsStarted, !Task.isCancelled else { return }
            let stale = error.legacyError.isConnectionInterrupted
            if readIsStale != stale { readIsStale = stale }
            if error.status == 404 {
                if !items.isEmpty { items = [] }
                if phase != .unsupported { phase = .unsupported }
            } else {
                let nextPhase: Phase = .failed(error.legacyError.japaneseText)
                if phase != nextPhase { phase = nextPhase }
            }
        } catch let error as LAABridgeError {
            guard start == loadsStarted, !Task.isCancelled else { return }
            let stale = error.isConnectionInterrupted
            if readIsStale != stale { readIsStale = stale }
            if case .other(status: 404, code: _) = error {
                if !items.isEmpty { items = [] }
                if phase != .unsupported { phase = .unsupported }
            } else {
                let nextPhase: Phase = .failed(error.japaneseText)
                if phase != nextPhase { phase = nextPhase }
            }
        } catch {
            guard start == loadsStarted, !Task.isCancelled else { return }
            if readIsStale { readIsStale = false }
            let nextPhase: Phase = .failed(LAABridgeError.invalidResponse.japaneseText)
            if phase != nextPhase { phase = nextPhase }
        }
    }

    /// One read's rows: settled answers of the last day go to `settled`, the
    /// rest (open, failed or pending) stay on the board.
    private func apply(_ page: [LAADecision], now: Date = Date()) {
        let split = Self.split(page, answeredHere: answeredHere, now: now)
        // Every settled record is known, even past the section's 24 hours, so a
        // stale card can never answer it again.
        let known = page.filter { $0.isSettled && !($0.canOverturn && answeredHere.contains($0.id)) }
        var updatedRecords = records
        for item in split.board + known { updatedRecords[item.id] = item }
        if updatedRecords != records { records = updatedRecords }
        let nextItems = LAADecisionOrder.sorted(split.board)
        if nextItems != items { items = nextItems }
        if split.settled != settled { settled = split.settled }
    }

    /// The board's rows and the 回答済み rows of one read. A Monet answer this
    /// device has since replaced is a read that crossed the overturn: it is
    /// left out rather than shown over the owner's choice. Unsettled Monet-lane
    /// items are dropped here (including when restoring a cached snapshot).
    static func split(_ page: [LAADecision], answeredHere: Set<String>,
                      now: Date = Date()) -> (board: [LAADecision], settled: [LAADecision]) {
        let board = visible(page.filter { !$0.isSettled && !$0.hidesFromOwnerBoard }, answeredHere: answeredHere)
        let settled = page.filter {
            $0.isSettled && $0.answered(now: now) && !($0.canOverturn && answeredHere.contains($0.id))
        }
        return (board, LAADecisionSettled.rows(board: settled, local: [], linkedOnly: [], onBoard: [], now: now))
    }

    /// An answer this device settled: listed under 回答済み at once, ahead of
    /// the next read.
    /// A record that is not settled (a failed or pending overturn) leaves it.
    private func noteSettled(_ decision: LAADecision) {
        settled.removeAll { $0.id == decision.id }
        if decision.isSettled && decision.answered() { settled.insert(decision, at: 0) }
    }

    #if DEBUG
    /// Snapshot and unit tests set a state directly.
    func setForTesting(_ items: [LAADecision], phase: Phase = .loaded, now: Date = Date()) {
        apply(items, now: now); self.phase = phase
    }

    /// Unit tests: a board read that finished, as `load` records it.
    func finishLoadForTesting(_ items: [LAADecision], now: Date = Date()) {
        loadsStarted += 1
        apply(items, now: now); phase = .loaded
        lastLoadStart = loadsStarted
    }

    func noteAnsweredForTesting(_ id: String) { answeredHere.insert(id); items.removeAll { $0.id == id } }
    #endif

    func remove(_ id: String) {
        needsAnsweredPrune = true
        items.removeAll { $0.id == id }
    }

    func noteClosed(_ id: String) {
        answeredHere.insert(id)
        remove(id)
    }

    /// The board's rows from one read, without the open copies of decisions
    /// this device has already answered (a read that crossed the answer), and
    /// without unsettled Monet-lane items (`hidesFromOwnerBoard`).
    /// A row that carries an owner answer, such as a failed delivery, stays.
    static func visible(_ items: [LAADecision], answeredHere: Set<String>) -> [LAADecision] {
        items.filter { !$0.hidesFromOwnerBoard && (($0.answer != nil && !$0.canOverturn) || !answeredHere.contains($0.id)) }
    }

    /// The answer body. A free answer keeps `optionIndex` null on the wire
    /// (not omitted) and carries the words in `note`; choosing an option may
    /// still add a short note beside it.
    struct AnswerBody: Encodable {
        let optionIndex: Int?
        let note: String?
        let requestId: String

        private enum CodingKeys: String, CodingKey { case optionIndex, note, requestId }
        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            if let optionIndex { try values.encode(optionIndex, forKey: .optionIndex) }
            else { try values.encodeNil(forKey: .optionIndex) }
            if let note { try values.encode(note, forKey: .note) }
            else { try values.encodeNil(forKey: .note) }
            try values.encode(requestId, forKey: .requestId)
        }
    }

    static func answerBody(optionIndex: Int?, note: String?, requestId: String) -> AnswerBody {
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        return AnswerBody(optionIndex: optionIndex, note: trimmed?.isEmpty == false ? trimmed : nil, requestId: requestId)
    }

    func answer(_ item: LAADecision, optionIndex: Int?, note: String?, bridge: LAABridgeSession) async -> Outcome {
        let current = records[item.id] ?? item
        if current.answer != nil && !current.canOverturn { return Self.outcome(of: current, replacing: item, in: self) }
        guard current.status == "open" || current.canOverturn else { return .failed("この判断はすでに閉じられています。") }
        let key = requestIDs[item.id] ?? LAABridgeIdempotencyKey()
        requestIDs[item.id] = key
        if let note, !note.isEmpty { noteDrafts[item.id] = note }
        let outcome = await send(item, path: "/v1/decisions/\(item.id)/answer", key: key, bridge: bridge,
                                 body: Self.answerBody(optionIndex: optionIndex, note: note, requestId: key.value))
        if case .failed = outcome { return outcome }
        noteDrafts[item.id] = nil
        return outcome
    }

    func retry(_ item: LAADecision, bridge: LAABridgeSession) async -> Outcome {
        struct Body: Encodable { let requestId: String }
        // Read before retrying: another device or the original request may
        // already have delivered this saved answer.
        if let current = await refreshRecord(item.id, bridge: bridge), current.delivery?.state != "failed" {
            return Self.outcome(of: current, replacing: item, in: self)
        }
        let key = requestIDs[item.id] ?? LAABridgeIdempotencyKey()
        requestIDs[item.id] = key
        return await send(item, path: "/v1/decisions/\(item.id)/retry", key: key, bridge: bridge, body: Body(requestId: key.value))
    }

    /// Retire an answered decision whose delivery failed so it leaves the board
    /// cleanly while keeping the saved answer in Bridge history (2026-12-10).
    func dismiss(_ item: LAADecision, bridge: LAABridgeSession) async -> Outcome {
        struct Body: Encodable { let requestId: String }
        if let current = await refreshRecord(item.id, bridge: bridge), current.delivery?.state != "failed" {
            return Self.outcome(of: current, replacing: item, in: self)
        }
        let slot = "\(item.id):dismiss"
        let key = requestIDs[slot] ?? LAABridgeIdempotencyKey()
        requestIDs[slot] = key
        return await send(item, path: "/v1/decisions/\(item.id)/dismiss", key: key, keySlot: slot, bridge: bridge, body: Body(requestId: key.value))
    }

    private func send<B: Encodable>(_ item: LAADecision, path: String, key: LAABridgeIdempotencyKey,
                                    keySlot: String? = nil, bridge: LAABridgeSession, body: B) async -> Outcome {
        let slot = keySlot ?? item.id
        guard sendingIDs.insert(item.id).inserted else { return .failed("回答を送信中です。") }
        writeRevisions[item.id, default: 0] += 1
        defer {
            sendingIDs.remove(item.id)
            writeRevisions[item.id, default: 0] += 1
        }
        do {
            let data = try JSONEncoder().encode(body)
            let result: LAADecisionAnswerResult = try await LAAWorkHTTP.write(bridge, path: path, body: data, key: key)
            requestIDs[slot] = nil
            return Self.outcome(of: result.decision, replacing: item, in: self)
        } catch let error as LAABridgeHTTPError {
            // A refusal the Bridge confirms means nothing was recorded; a new
            // request may follow. Anything else keeps the id for a replay.
            if let current = await refreshRecord(item.id, bridge: bridge), current.answer != nil,
               !path.hasSuffix("/answer") || !current.canOverturn {
                // A failed record may predate an unknown retry. Keep that
                // retry's key until its attempt or delivery is observed.
                if path.hasSuffix("/answer") || ["pending", "stored", "delivered", "gone"].contains(current.delivery?.state ?? "")
                    || (current.delivery?.attempts ?? 0) > (item.delivery?.attempts ?? 0) {
                    requestIDs[slot] = nil
                }
                return Self.outcome(of: current, replacing: item, in: self)
            }
            if !LAAWorkHTTP.outcomeUnknown(error) { requestIDs[slot] = nil }
            return .failed(LAADecisionCopy.answerError(error))
        } catch {
            if let current = await refreshRecord(item.id, bridge: bridge), current.answer != nil,
               !path.hasSuffix("/answer") || !current.canOverturn {
                // A failed record may predate an unknown retry. Keep that
                // retry's key until its attempt or delivery is observed.
                if path.hasSuffix("/answer") || ["pending", "stored", "delivered", "gone"].contains(current.delivery?.state ?? "")
                    || (current.delivery?.attempts ?? 0) > (item.delivery?.attempts ?? 0) {
                    requestIDs[slot] = nil
                }
                return Self.outcome(of: current, replacing: item, in: self)
            }
            return .failed(LAADecisionCopy.answerError(error))
        }
    }

    /// Reconcile by reading only. Never replay a production answer to discover
    /// whether a timed-out response was actually accepted.
    func refreshRecord(_ id: String, bridge: LAABridgeSession) async -> LAADecision? {
        guard bridge.status == .paired else { return nil }
        let revision = bridge.revision
        let writeRevision = writeRevisions[id, default: 0]
        guard let record: LAADecision = try? await bridge.read("/v1/decisions/\(id)"),
              !Task.isCancelled, bridge.revision == revision,
              writeRevisions[id, default: 0] == writeRevision else { return nil }
        records[id] = record
        if record.isGone || record.hidesFromOwnerBoard { items.removeAll { $0.id == id } }
        if record.isGone { settled.removeAll { $0.id == id } }
        else if !record.hidesFromOwnerBoard, let index = items.firstIndex(where: { $0.id == id }) { items[index] = record }
        else if let index = settled.firstIndex(where: { $0.id == id }) { settled[index] = record }
        return record
    }

    private static func outcome(of decision: LAADecision, replacing item: LAADecision, in board: LAADecisionBoard) -> Outcome {
        board.records[decision.id] = decision
        if (decision.answer != nil && !decision.canOverturn) || decision.isGone { board.answeredHere.insert(decision.id) }
        if decision.isGone {
            board.items.removeAll { $0.id == item.id }
            board.settled.removeAll { $0.id == item.id }
            return .gone(LAADecisionCopy.gone(decision))
        }
        board.noteSettled(decision)
        switch decision.delivery?.state {
        case "failed", "pending":
            // Keep the row with its new delivery state; it stays on the board.
            let merged = LAADecision(kind: .board, id: decision.id, ref: decision.ref ?? item.ref, status: decision.status,
                                     title: decision.title, summary: decision.summary, options: decision.options,
                                     allowOther: decision.allowOther, impact: decision.impact, deadline: decision.deadline,
                                     source: decision.source, sourceRef: decision.sourceRef ?? item.sourceRef,
                                     createdAt: decision.createdAt ?? item.createdAt, answer: decision.answer,
                                     delivery: decision.delivery, category: decision.category,
                                     audience: decision.audience ?? item.audience,
                                     images: decision.images.isEmpty ? item.images : decision.images,
                                     overturned: decision.overturned, monetAnswer: decision.monetAnswer)
            if let index = board.items.firstIndex(where: { $0.id == item.id }) { board.items[index] = merged }
            else { board.items.append(merged) }
            board.items = LAADecisionOrder.sorted(board.items)
            return .notDelivered(decision.delivery?.state == "pending"
                                 ? LAADecisionCopy.pending(merged)
                                 : LAADecisionCopy.deliveryError(decision.delivery?.error))
        case "stored": return .done(stored: true)
        case "delivered": return .done(stored: false)
        default: return .failed("送信の結果を確認できません。読み直してください。")
        }
    }
}

@MainActor enum LAADecisionIconBadge {
    static let recordClosed = Notification.Name("laa.work.decision.closed")
    private static var pending: Task<Void, Never>?

    static func apply(_ count: Int) async {
        guard count >= 0 else { return }
        #if DEBUG
        guard !LAALabCaptureFixture.enabled,
              !ProcessInfo.processInfo.arguments.contains("-LAA_UI_TEST_ISOLATED_BRIDGE") else { return }
        #endif
        UserDefaults.standard.set(count, forKey: LAAWatchAmbientSource.decisionCountKey)
        // Finish the previous OS write first, even if the emitting view task was cancelled.
        let previous = pending
        let next = Task {
            await previous?.value
            #if targetEnvironment(macCatalyst)
            if let type = NSClassFromString("NSApplication") as? NSObject.Type,
               let app = type.perform(NSSelectorFromString("sharedApplication"))?.takeUnretainedValue() as? NSObject,
               let dock = app.perform(NSSelectorFromString("dockTile"))?.takeUnretainedValue() as? NSObject {
                dock.setValue(count == 0 ? nil : String(count), forKey: "badgeLabel")
                return
            }
            #endif
            try? await UNUserNotificationCenter.current().setBadgeCount(count)
        }
        pending = next
        await next.value
    }
}

/// Shell-owned so the badge and board share one read and the same local writes,
/// including when the Work tab is not visible.
struct LAADecisionBadgeSync: ViewModifier {
    static let activePollInterval: Duration = .seconds(15)
    static let offScreenPollInterval: Duration = .seconds(60)

    nonisolated static func pollInterval(onScreen: Bool) -> Duration {
        onScreen ? activePollInterval : offScreenPollInterval
    }

    @ObservedObject var bridge: LAABridgeSession
    let active: Bool
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @StateObject private var board = LAADecisionBoard()
    @StateObject private var drafts = LAAWorkDrafts.makeStore(asyncLoad: true)
    @State private var device: String?

    private var currentCount: Int? {
        guard active else { return nil }
        if bridge.status != .paired { return bridge.status == .keychainError ? nil : 0 }
        guard device == bridge.deviceID else { return nil }
        switch board.phase {
        case .loaded, .unsupported: return board.badgeCount
        case .idle, .failed: return board.items.isEmpty ? nil : board.badgeCount
        }
    }

    func body(content: Content) -> some View {
        content.environmentObject(board)
            .task(id: "\(bridge.revision)|\(active)|\(windowOnScreen)") {
                if device != bridge.deviceID {
                    device = bridge.deviceID
                    board.reset()
                    if let cached = LAAWorkSessionCache.read([LAADecision].self, store: drafts,
                                                              device: device, target: "decisions") {
                        let cachedTag = LAAWorkSessionCache.etag(store: drafts, device: device, target: "decisions")
                        board.restoreIfNeeded(cached, etag: cachedTag)
                    }
                }
                guard active, bridge.status == .paired else { return }
                let interval = Self.pollInterval(onScreen: windowOnScreen)
                // Avoid an immediate read burst when a Mac window is hidden or covered;
                // keep the Dock badge fresh at the slower off-screen cadence instead.
                if !windowOnScreen && board.phase != .idle {
                    do { try await Task.sleep(for: interval) } catch { return }
                }
                while !Task.isCancelled {
                    await board.load(bridge, quiet: true)
                    do { try await Task.sleep(for: interval) } catch { return }
                }
            }
            .onChange(of: board.snapshotRevision) { _, _ in
                guard board.phase == .loaded, device == bridge.deviceID else { return }
                LAAWorkSessionCache.save(board.cachedSnapshot, store: drafts, device: device, target: "decisions")
                LAAWorkSessionCache.saveETag(board.currentETag, store: drafts, device: device, target: "decisions")
            }
            .onChange(of: currentCount, initial: true) { _, count in
                if let count { Task { await LAADecisionIconBadge.apply(count) } }
            }
            .onReceive(NotificationCenter.default.publisher(for: LAADecisionIconBadge.recordClosed)) { notification in
                if let id = notification.object as? String { board.noteClosed(id) }
            }
    }
}
#endif
