#if LAA_BUILD
import XCTest
@testable import Conduit

@MainActor
final class LAAGroupStockTests: XCTestCase {
    private let groupID = LAAGroup.allStaffID
    private let clientItemID = UUID(uuidString: "550e8400-e29b-41d4-a716-446655440000")!
    private let itemID = "stk_a1b2c3d4e5f6"
    private let body = "次の議題です"
    private let sessionID = "session-stock-fixture"

    private var item: [String: Any] {
        ["id": itemID, "client_item_id": clientItemID.uuidString.lowercased(), "text": body,
         "laa_addressee": "laa-cto", "created_at": 1_796_295_590.123, "state": "queued", "attempts": 2]
    }

    private func payload(_ revision: Int = 3, state: String = "idle", speaker: String? = nil,
                         items: [[String: Any]] = [], hold: [String: Any]? = nil,
                         dispatch: [String: Any]? = nil) -> [String: Any] {
        ["group": groupID, "rev": revision, "activity": ["state": state, "speaker": speaker.map { $0 as Any } ?? NSNull()],
         "hold": hold.map { $0 as Any } ?? NSNull(), "items": items,
         "dispatch": dispatch.map { $0 as Any } ?? NSNull()]
    }

    private func decode(_ wire: [String: Any]) throws -> LAAGroupStockSnapshot {
        try XCTUnwrap(LAAGroupStockDecoder.snapshot(AnyCodable.from(wire)))
    }

    private func edge(_ phase: LAAGroupStockDispatch.Phase, rowID: Int? = nil) -> LAAGroupStockDispatch {
        LAAGroupStockDispatch(phase: phase, itemID: itemID, clientItemID: clientItemID.uuidString.lowercased(),
                              text: body, laaAddressee: "laa-cto", rowID: rowID,
                              error: phase == .failed ? "Test refusal" : nil)
    }

    private func edgeWire(_ phase: String, rowID: Int? = nil) -> [String: Any] {
        ["phase": phase, "item_id": itemID, "client_item_id": clientItemID.uuidString.lowercased(), "text": body,
         "laa_addressee": "laa-cto", "row_id": rowID.map { $0 as Any } ?? NSNull(),
         "error": phase == "failed" ? "Test refusal" as Any : NSNull()]
    }

    private func client() -> HermesClient {
        HermesClient(connection: HermesConnection(baseUrl: "https://stock.invalid", ticket: "fixture"), monitorsPath: false)
    }

    private func app(dashboardID: UUID? = nil, operations: ChatResumeLifecycleOperations = .live) -> AppState {
        let defaults = UserDefaults(suiteName: "LAAGroupStockTests.\(UUID().uuidString)")!
        let app = AppState(defaults: defaults, loadSavedConnection: false,
                           dashboardRegistry: SavedDashboardRegistry(activeDashboardID: dashboardID),
                           chatResumeLifecycleOperations: operations,
                           sessionPresentationCache: SessionPresentationCache(defaults: defaults))
        app.activeSessionId = sessionID
        return app
    }

    func testFullSnapshotDecodesWireKeysAndEpochSeconds() throws {
        let state = try decode(payload(state: "staff", speaker: "laa-cto", items: [item],
                                       hold: ["reason": "stopped", "at": 1_796_295_591.5],
                                       dispatch: edgeWire("dispatched", rowID: 44)))
        XCTAssertEqual(state.group, "all-staff")
        XCTAssertEqual(state.rev, 3)
        XCTAssertEqual(state.activity, LAAGroupStockActivity(state: .staff, speaker: "laa-cto"))
        XCTAssertEqual(state.hold?.reason, .stopped)
        XCTAssertEqual(state.hold?.at, Date(timeIntervalSince1970: 1_796_295_591.5))
        let decoded = try XCTUnwrap(state.items.first)
        XCTAssertEqual(decoded.id, itemID)
        XCTAssertEqual(decoded.clientItemID, clientItemID.uuidString.lowercased())
        XCTAssertEqual(decoded.text, body)
        XCTAssertEqual(decoded.laaAddressee, "laa-cto")
        XCTAssertEqual(decoded.createdAt.timeIntervalSince1970, 1_796_295_590.123, accuracy: 0.000_01)
        XCTAssertEqual(decoded.state, .queued)
        XCTAssertEqual(decoded.attempts, 2)
        XCTAssertEqual(state.dispatch, edge(.dispatched, rowID: 44))
    }

    func testAllActivityStatesDriveDiscussionIndicator() throws {
        let store = LAAGroupStockStore()
        XCTAssertEqual(store.activity(for: groupID), .idle)
        XCTAssertFalse(store.isDiscussionActive(for: groupID))
        for (rev, activity) in LAAGroupStockActivityState.allCases.enumerated() {
            let snapshot = try decode(payload(rev, state: activity.rawValue))
            XCTAssertNil(snapshot.activity.speaker)
            XCTAssertTrue(store.adopt(snapshot))
            XCTAssertEqual(store.activity(for: groupID).state, activity)
            XCTAssertEqual(store.isDiscussionActive(for: groupID), activity != .idle)
        }
    }

    func testAllHoldReasonsAndDispatchPhasesIncludingNullableFields() throws {
        for reason in LAAGroupStockHoldReason.allCases {
            let snapshot = try decode(payload(hold: ["reason": reason.rawValue, "at": 123.25]))
            XCTAssertEqual(snapshot.hold?.reason, reason)
            XCTAssertFalse(reason.displayText.isEmpty)
            XCTAssertNil(snapshot.dispatch)
        }
        for phase in LAAGroupStockDispatch.Phase.allCases {
            let snapshot = try decode(payload(items: [item.merging(["state": "dispatching"]) { _, new in new }],
                                              dispatch: edgeWire(phase.rawValue)))
            XCTAssertEqual(snapshot.items.first?.state, .dispatching)
            XCTAssertEqual(snapshot.dispatch, edge(phase))
            XCTAssertNil(snapshot.hold)
        }
    }

    func testOpaqueClientItemIDDecodesInBothItemAndDispatch() throws {
        let opaque: [String: Any] = ["client_item_id": "cid-cli-1"]
        let snapshot = try decode(payload(items: [item.merging(opaque) { _, new in new }],
                                          dispatch: edgeWire("dispatching").merging(opaque) { _, new in new }))
        XCTAssertEqual(snapshot.items.first?.clientItemID, "cid-cli-1")
        XCTAssertEqual(snapshot.dispatch?.clientItemID, "cid-cli-1")
        XCTAssertEqual(snapshot.receipts ?? [], [])
    }

    func testMalformedSnapshotsAreRejectedAsAWhole() {
        let invalid: [[String: Any]] = [
            [:], payload(-1), payload(state: "future"), payload(items: [item, item]),
            payload(items: [item.merging(["client_item_id": ""]) { _, new in new }]),
            payload(dispatch: edgeWire("dispatching").merging(["client_item_id": ""]) { _, new in new }),
            payload(items: [item.merging(["created_at": "not-a-number"]) { _, new in new }]),
            payload(items: [item.merging(["state": "sent"]) { _, new in new }]),
            payload(hold: ["reason": "restart"]), payload(dispatch: edgeWire("future")),
            payload(dispatch: edgeWire("dispatched").merging(["row_id": 1.5]) { _, new in new })
        ]
        for wire in invalid { XCTAssertNil(LAAGroupStockDecoder.snapshot(AnyCodable.from(wire)), "\(wire)") }
        XCTAssertNil(LAAGroupStockDecoder.snapshot(.array([])))
    }

    func testMonotonicRevisionAndForcedListAfterServerRestart() async throws {
        let result = AnyCodable.from(payload(1, state: "idle"))
        let store = LAAGroupStockStore { _, method, params in
            XCTAssertEqual(method, "laa.groups.stock.list")
            XCTAssertEqual(params["group_id"] as? String, "all-staff")
            return result
        }
        let dashboard = UUID()
        store.useDashboard(dashboard)
        XCTAssertTrue(store.adopt(try decode(payload(9, state: "staff"))))
        XCTAssertFalse(store.adopt(try decode(payload(8, state: "idle"))))
        XCTAssertEqual(store.snapshots[groupID]?.rev, 9)
        XCTAssertTrue(store.adopt(try decode(payload(9, state: "chair_wrap"))))
        XCTAssertEqual(store.activity(for: groupID).state, .chairWrap)
        let refreshed = await store.refresh(groupID: groupID, using: client())
        XCTAssertEqual(refreshed?.rev, 1)
        XCTAssertFalse(store.isDiscussionActive(for: groupID))
        store.clear(dashboardID: UUID())
        XCTAssertNotNil(store.snapshots[groupID])
        store.clear(dashboardID: dashboard)
        XCTAssertTrue(store.snapshots.isEmpty)
    }

    func testDelayedListCannotOverrideEventOrCrossDashboardBoundary() async throws {
        let old = AnyCodable.from(payload(2))
        let event = try decode(payload(5, state: "staff"))
        var duringRead: (() -> Void)?
        let store = LAAGroupStockStore { _, _, _ in
            duringRead?()
            return old
        }
        duringRead = { [weak store] in store?.adopt(event) }
        let raced = await store.refresh(groupID: groupID, using: client())
        XCTAssertEqual(raced, event)
        duringRead = { [weak store] in store?.useDashboard(UUID()) }
        let disconnected = await store.refresh(groupID: groupID, using: client())
        XCTAssertNil(disconnected)
        XCTAssertTrue(store.snapshots.isEmpty)
        XCTAssertTrue(store.lastError.isEmpty)
    }

    func testMutationsSendContractParametersAndAdoptResult() async throws {
        let echoed = item.merging(["client_item_id": clientItemID.uuidString.uppercased()]) { _, new in new }
        let added = payload(1, items: [echoed]).merging(["duplicate": false, "item": echoed]) { _, new in new }
        let updated = item.merging(["text": "修正", "laa_addressee": "laa-monet"]) { _, new in new }
        let changed = payload(2, items: [updated])
        let promoted = payload(3, state: "dispatching", items: [updated])
        let held = payload(4, items: [updated], hold: ["reason": "restart", "at": 1000.0])
        let resumed = payload(5, items: [updated])
        let removed = payload(6).merging(["removed": [updated]]) { _, new in new }
        let store = LAAGroupStockStore { _, method, params in
            XCTAssertEqual(params["group_id"] as? String, self.groupID)
            switch method {
            case "laa.groups.stock.add":
                XCTAssertEqual(params["client_item_id"] as? String, self.clientItemID.uuidString.lowercased())
                XCTAssertEqual(params["text"] as? String, self.body)
                XCTAssertEqual(params["laa_addressee"] as? String, "laa-cto")
                return AnyCodable.from(added)
            case "laa.groups.stock.update":
                XCTAssertEqual(params["rev"] as? Int, 1)
                XCTAssertEqual(params["id"] as? String, self.itemID)
                XCTAssertEqual(params["text"] as? String, "修正")
                XCTAssertEqual(params["laa_addressee"] as? String, "laa-monet")
                return AnyCodable.from(changed)
            case "laa.groups.stock.promote":
                XCTAssertEqual(params["id"] as? String, self.itemID)
                XCTAssertEqual(params["immediate"] as? Bool, true)
                return AnyCodable.from(promoted)
            case "laa.groups.stock.resume":
                return AnyCodable.from(resumed)
            case "laa.groups.stock.remove":
                XCTAssertEqual(params["ids"] as? [String], [self.itemID])
                XCTAssertEqual(params["all"] as? Bool, false)
                return AnyCodable.from(removed)
            default: XCTFail("Unexpected method: \(method)"); return .null
            }
        }
        let client = client()
        let outcome = await store.add(groupID: groupID, clientItemID: clientItemID, text: body, addressee: "laa-cto", using: client)
        XCTAssertEqual(outcome, .succeeded)
        XCTAssertEqual(store.items(for: groupID).first?.id, itemID)
        try await store.update(groupID: groupID, id: itemID, text: "修正", addressee: "laa-monet", using: client)
        XCTAssertEqual(store.items(for: groupID).first?.text, "修正")
        try await store.promote(groupID: groupID, id: itemID, immediate: true, using: client)
        XCTAssertEqual(store.activity(for: groupID).state, .dispatching)
        store.adopt(try decode(held))
        XCTAssertEqual(store.hold(for: groupID)?.reason, .restart)
        try await store.resume(groupID: groupID, using: client)
        XCTAssertNil(store.hold(for: groupID))
        let result = try await store.remove(groupID: groupID, ids: [itemID], using: client)
        XCTAssertEqual(result.map(\.text), ["修正"])
        XCTAssertTrue(store.items(for: groupID).isEmpty)
        XCTAssertEqual(store.snapshots[groupID]?.rev, 6)
    }

    func testConflictAndRefreshAllowRetryWithLatestRevisionAndSameEdit() async throws {
        let current = payload(5, items: [item])
        let server = payload(6, items: [item])
        let edited = "Preserved edit"
        var attempted: [Int] = []
        let store = LAAGroupStockStore { _, method, params in
            if method == "laa.groups.stock.list" { return AnyCodable.from(server) }
            XCTAssertEqual(method, "laa.groups.stock.update")
            XCTAssertEqual(params["text"] as? String, edited)
            let rev = try XCTUnwrap(params["rev"] as? Int)
            attempted.append(rev)
            guard rev == 6 else { throw RpcError(code: 4090, message: "Stale revision") }
            return AnyCodable.from(self.payload(7, items: [self.item.merging(["text": edited]) { _, new in new }]))
        }
        let client = client()
        store.adopt(try decode(current))
        do {
            try await store.update(groupID: groupID, id: itemID, text: edited, addressee: "laa-cto", using: client)
            XCTFail("Expected a stale revision conflict")
        } catch let error as RpcError {
            XCTAssertEqual(error.code, 4090)
        }
        XCTAssertEqual(store.snapshots[groupID]?.rev, 5)
        XCTAssertNotNil(store.lastError[groupID])
        await store.refresh(groupID: groupID, using: client)
        try await store.update(groupID: groupID, id: itemID, text: edited, addressee: "laa-cto", using: client)
        XCTAssertEqual(attempted, [5, 6])
        XCTAssertEqual(store.items(for: groupID).first?.text, edited)
    }

    func testAddDistinguishesAlreadyDispatchedRejectedAndUnknownDelivery() async throws {
        let known = payload().merging(["already_dispatched": ["id": itemID, "row_id": 44], "duplicate": true]) { _, new in new }
        let results: [Result<AnyCodable, Error>] = [.success(AnyCodable.from(known)),
                                                    .failure(RpcError(code: 4090, message: "Stock full")),
                                                    .failure(HermesError.timeout("list")), .success(.null)]
        var step = 0
        let store = LAAGroupStockStore { _, _, _ in
            defer { step += 1 }
            return try results[step].get()
        }
        let client = client()
        for expected in [LAAGroupStockAddOutcome.alreadyDispatched, .rejected("ストックが更新されたか、操作できない状態です。"),
                         .unknownDelivery, .unknownDelivery] {
            let actual = await store.add(groupID: groupID, clientItemID: clientItemID, text: body, addressee: nil, using: client)
            XCTAssertEqual(actual, expected)
        }
        XCTAssertNotNil(store.lastError[groupID])
    }

    func testStockListRecoversDispatchAndDeduplicatesLiveAndHydratedRows() async throws {
        let dashboardID = UUID()
        let list = payload(state: "dispatching", dispatch: edgeWire("dispatching"))
        let stock = LAAGroupStockStore { _, method, _ in
            XCTAssertEqual(method, "laa.groups.stock.list")
            return AnyCodable.from(list)
        }
        stock.useDashboard(dashboardID)
        let app = app(dashboardID: dashboardID)
        let client = client()
        app.client = client
        func refresh() async {
            await app.refreshLAAGroupStock(groupID: groupID, sessionID: sessionID, dashboardID: dashboardID,
                                           using: client, store: stock)
        }

        await refresh()
        XCTAssertEqual(app.messages.map(\.id), ["laa-stock-\(itemID)"])
        XCTAssertEqual(app.messages.first?.role, .user)
        app.handleStreamEvent(.laaGroupStockDispatch(sessionId: sessionID, revision: 3, dispatch: edge(.dispatching)))
        await refresh()
        XCTAssertEqual(app.messages.count, 1)

        // History can already have the row even though the list edge has no row ID.
        let rows = MessageNormalizer.normalizeMessages([AnyCodable.from([
            "role": "user", "content": body, "row_id": 44, "display_metadata": ["laa_stock_item": itemID]
        ])])
        let durable = try XCTUnwrap(rows.first)
        XCTAssertEqual(durable.laaStockItemID, itemID)
        app.messages.append(durable)
        await refresh()
        app.handleStreamEvent(.laaGroupStockDispatch(sessionId: sessionID, revision: 4, dispatch: edge(.dispatched, rowID: 44)))
        XCTAssertEqual(app.messages.map(\.id), [durable.id])
        XCTAssertEqual(app.messages.map(\.rowId), [44])
    }

    func testOfflineDispatchReceiptSettlesOnlyMatchingUnknownStockSubmission() async throws {
        let dashboardID = UUID()
        let app = app(dashboardID: dashboardID)
        let client = client()
        app.client = client
        let drafts = app.composerDraftStore
        let key = ComposerDraftKey(profile: "laa-monet", sessionID: sessionID, dashboardID: dashboardID)
        let otherID = UUID()
        for id in [clientItemID, otherID] {
            XCTAssertTrue(drafts.beginSubmission(.init(id: id, key: key, dashboardID: dashboardID,
                                                       draft: ComposerDraft(text: body, attachments: []), pendingSendID: nil,
                                                       groupEventID: LAAGroupStockDraft.journalGroup(groupID)), clearingDraft: false))
            drafts.markSubmissionUnknown(id)
        }
        let list = payload().merging(["receipts": [
            ["client_item_id": clientItemID.uuidString.uppercased(), "id": itemID, "row_id": 44],
            ["client_item_id": "opaque-legacy", "id": "stk_other"]
        ]]) { _, new in new }
        XCTAssertEqual(try decode(list).receipts, [.init(clientItemID: clientItemID.uuidString.uppercased(), id: itemID, rowID: 44),
                                                  .init(clientItemID: "opaque-legacy", id: "stk_other", rowID: nil)])
        let stock = LAAGroupStockStore { _, _, _ in AnyCodable.from(list) }
        stock.useDashboard(dashboardID)
        await app.refreshLAAGroupStock(groupID: groupID, sessionID: sessionID, dashboardID: dashboardID,
                                       using: client, store: stock)
        XCTAssertEqual(drafts.unknownSubmissions.map(\.id), [otherID])
        XCTAssertFalse(drafts.hasDraft(for: key))
        XCTAssertTrue(app.messages.isEmpty)
    }

    func testDispatchInsertsOnceAndBindsReceiptWithoutDuplicate() throws {
        let app = app()
        app.handleLAAGroupStockDispatch(sessionID: "other", dispatch: edge(.dispatching))
        XCTAssertTrue(app.messages.isEmpty)
        for phase in [LAAGroupStockDispatch.Phase.dispatching, .dispatching, .dispatched, .dispatched, .dispatching] {
            app.handleLAAGroupStockDispatch(sessionID: sessionID, dispatch: edge(phase, rowID: phase == .dispatched ? 44 : nil))
            XCTAssertEqual(app.messages.count, 1)
        }
        let message = try XCTUnwrap(app.messages.first)
        XCTAssertEqual(message.id, "laa-stock-\(itemID)")
        XCTAssertEqual(message.role, .user)
        XCTAssertEqual(message.rowId, 44)
        XCTAssertEqual(message.content, body)
        XCTAssertEqual(message.laaAddressee, "laa-cto")
        XCTAssertTrue(app.turnState.isRunning)
    }

    func testReceiptHandlesMissedDispatchAndAConcurrentHydration() {
        let app = app()
        app.handleLAAGroupStockDispatch(sessionID: sessionID, dispatch: edge(.dispatched, rowID: 44))
        XCTAssertEqual(app.messages.map(\.rowId), [44])
        app.messages = [ChatMessage(id: "db:44", role: .user, content: body, timestamp: "", rowId: 44)]
        app.handleLAAGroupStockDispatch(sessionID: sessionID, dispatch: edge(.dispatching))
        XCTAssertEqual(app.messages.map(\.id), ["db:44"])

        let appWithPendingEdge = self.app()
        appWithPendingEdge.handleLAAGroupStockDispatch(sessionID: sessionID, dispatch: edge(.dispatching))
        XCTAssertEqual(appWithPendingEdge.messages.count, 1)
        appWithPendingEdge.messages.append(ChatMessage(id: "db:44", role: .user, content: body, timestamp: "", rowId: 44))
        appWithPendingEdge.handleLAAGroupStockDispatch(sessionID: sessionID, dispatch: edge(.dispatched, rowID: 44))
        XCTAssertEqual(appWithPendingEdge.messages.map(\.id), ["db:44"])
    }

    func testDispatchFailureOnlyRemovesUnpersistedProvisionalAndCanRetry() {
        let app = app()
        app.handleLAAGroupStockDispatch(sessionID: sessionID, dispatch: edge(.dispatching))
        XCTAssertTrue(app.turnState.isRunning)
        app.handleLAAGroupStockDispatch(sessionID: sessionID, dispatch: edge(.failed))
        XCTAssertTrue(app.messages.isEmpty)
        XCTAssertFalse(app.turnState.isRunning)
        app.handleLAAGroupStockDispatch(sessionID: sessionID, dispatch: edge(.dispatching))
        app.handleLAAGroupStockDispatch(sessionID: sessionID, dispatch: edge(.dispatched, rowID: 44))
        app.handleLAAGroupStockDispatch(sessionID: sessionID, dispatch: edge(.failed))
        XCTAssertEqual(app.messages.map(\.rowId), [44])
    }

    func testOlderFailureCannotRemoveANewerRetryBubble() {
        let app = app()
        app.handleLAAGroupStockDispatch(sessionID: sessionID, dispatch: edge(.dispatching), revision: 3)
        app.handleLAAGroupStockDispatch(sessionID: sessionID, dispatch: edge(.failed), revision: 4)
        app.handleLAAGroupStockDispatch(sessionID: sessionID, dispatch: edge(.dispatching), revision: 5)
        app.handleLAAGroupStockDispatch(sessionID: sessionID, dispatch: edge(.failed), revision: 4)
        XCTAssertEqual(app.messages.map(\.id), ["laa-stock-\(itemID)"])
    }

    func testIdleNativeRuntimeStillOffersStopAndRoutesInterruptForStaffAndChair() async throws {
        let dashboardID = UUID()
        let group = LAAGroup(id: groupID, kind: .allStaff, name: "All Staff", members: [LAAGroup.monet, "laa-cto"],
                             main: LAAGroup.monet, context: "", sessionID: sessionID)
        let groups = LAAGroupsStore.shared
        let priorDashboardID = groups.dashboardID
        let cacheKey = "laa.groups.listing.v1"
        let priorCache = UserDefaults.standard.object(forKey: cacheKey)
        let stock = LAAGroupStockStore.shared
        stock.useDashboard(dashboardID)
        defer {
            stock.clear(dashboardID: dashboardID)
            UserDefaults.standard.set(priorCache, forKey: cacheKey)
            groups.restore(dashboardID: priorDashboardID ?? UUID())
        }
        groups.adopt(LAAGroupsListing(groups: [group]), dashboardID: dashboardID)
        var interrupted: [String] = []
        let operations = ChatResumeLifecycleOperations(interrupt: { _, id in interrupted.append(id) })
        for (rev, activity) in [LAAGroupStockActivityState.staff, .chairWrap].enumerated() {
            let app = app(dashboardID: dashboardID, operations: operations)
            app.setActiveProfileForTesting(LAAGroup.monet)
            app.client = client()
            app.isConnected = true
            stock.adopt(try decode(payload(rev, state: activity.rawValue)))
            XCTAssertFalse(app.turnState.isRunning)
            XCTAssertTrue(ComposerInputs(app).laaGroupDiscussionActive)
            XCTAssertEqual(app.composerAction(hasText: false, hasAttachments: false), .stop)
            // The fixture never opens a network socket; skip the post-stop resume probe.
            app.isConnected = false
            let stopped = await app.cancelCurrent()
            XCTAssertTrue(stopped)
        }
        XCTAssertEqual(interrupted, [sessionID, sessionID])
        stock.adopt(try decode(payload(3)))
        let idle = app(dashboardID: dashboardID, operations: operations)
        idle.setActiveProfileForTesting(LAAGroup.monet)
        idle.client = client()
        let alreadyIdle = await idle.cancelCurrent()
        XCTAssertTrue(alreadyIdle)
        XCTAssertEqual(interrupted.count, 2)
    }

    func testRestoreUsesIdempotentOpIDAndSingleStoreAtomicDraftCommit() async throws {
        let dashboardID = UUID()
        let key = ComposerDraftKey(profile: LAAGroup.monet, sessionID: sessionID, dashboardID: dashboardID)
        let decodedItem = try XCTUnwrap(LAAGroupStockDecoder.decode(LAAGroupStockItem.self, from: AnyCodable.from(item)))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stock-restore-p5-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        // 1. Failing draftStore persistence aborts BEFORE calling stock.remove
        let blockedFile = directory.appendingPathComponent("not-a-dir")
        try Data().write(to: blockedFile)
        let blockedDrafts = ComposerDraftStore(fileURL: blockedFile.appendingPathComponent("drafts.json"))
        let blockedStock = LAAGroupStockStore { _, method, _ in
            XCTFail("No RPC allowed when single-store persistence fails: \(method)")
            return .null
        }
        do {
            _ = try await blockedStock.restoreToComposer(groupID: groupID, item: decodedItem,
                                                         dashboardID: dashboardID, draftKey: key,
                                                         draftStore: blockedDrafts, using: client())
            XCTFail("Expected local persistence error")
        } catch {}

        // 2. Empty `removed` (item already dispatched) discards pending restore and NEVER promotes a duplicate draft
        let drafts0 = ComposerDraftStore(fileURL: directory.appendingPathComponent("d0.json"))
        var capturedOpID: String?
        let emptyRemovedStock = LAAGroupStockStore { _, method, params in
            XCTAssertEqual(method, "laa.groups.stock.remove")
            capturedOpID = params["op_id"] as? String
            XCTAssertFalse(drafts0.hasDraft(for: key), "Draft must not be exposed before remove confirms")
            return AnyCodable.from(self.payload(4).merging(["removed": []]) { _, new in new })
        }
        let alreadyGone = try await emptyRemovedStock.restoreToComposer(groupID: groupID, item: decodedItem,
                                                                        dashboardID: dashboardID, draftKey: key,
                                                                        draftStore: drafts0, using: client())
        XCTAssertEqual(alreadyGone, .alreadyGone)
        XCTAssertNotNil(capturedOpID)
        XCTAssertFalse(drafts0.hasDraft(for: key))
        XCTAssertTrue(drafts0.pendingStockRestores(forDashboard: dashboardID, groupID: groupID).isEmpty)

        // 3. 4091 retryable leader refusal MUST keep pending restore intact; subsequent reconnect replay succeeds
        //    and commits draft + pending deletion + server ack atomically in ONE snapshot write!
        let singleStoreFile = directory.appendingPathComponent("atomic.json")
        let draftsAtomic = ComposerDraftStore(fileURL: singleStoreFile)
        var seenOpIDs: [String] = []
        var ackedOpIDs: [String] = []
        var attempt = 0
        let retryStock = LAAGroupStockStore { _, method, params in
            if method == "laa.groups.stock.list" {
                ackedOpIDs = (params["ack_op_ids"] as? [String]) ?? []
                return AnyCodable.from(self.payload(6))
            }
            XCTAssertEqual(method, "laa.groups.stock.remove")
            let op = try XCTUnwrap(params["op_id"] as? String)
            seenOpIDs.append(op)
            attempt += 1
            if attempt == 1 { throw HermesError.timeout("remove") }
            if attempt == 2 { throw RpcError(code: 4091, message: "Other gateway leader owns stock") }
            if attempt == 3 { throw RpcError(code: 4403, message: "Connection auth refused before lookup") }
            return AnyCodable.from(self.payload(5).merging(["removed": [self.item], "duplicate_op": true]) { _, new in new })
        }
        retryStock.useDashboard(dashboardID)
        do {
            _ = try await retryStock.restoreToComposer(groupID: groupID, item: decodedItem,
                                                       dashboardID: dashboardID, draftKey: key,
                                                       draftStore: draftsAtomic, using: client())
            XCTFail("Expected timeout")
        } catch {}
        XCTAssertFalse(draftsAtomic.hasDraft(for: key), "Draft must stay non-sendable while remove is ambiguous")
        XCTAssertEqual(draftsAtomic.pendingStockRestores(forDashboard: dashboardID, groupID: groupID).count, 1)

        // Stale-tray second tap on Restore MUST reuse the exact same opID (P1#12) and keep pending on 4091!
        do {
            _ = try await retryStock.restoreToComposer(groupID: groupID, item: decodedItem,
                                                       dashboardID: dashboardID, draftKey: key,
                                                       draftStore: draftsAtomic, using: client())
            XCTFail("Expected 4091 refusal")
        } catch {}
        XCTAssertEqual(draftsAtomic.pendingStockRestores(forDashboard: dashboardID, groupID: groupID).count, 1)

        // Reconnect receiving 4403 auth refusal MUST ALSO keep pending restore intact (P1#13)!
        let after4403 = await retryStock.reconcilePendingRestores(groupID: groupID, dashboardID: dashboardID,
                                                                  draftStore: draftsAtomic, using: client())
        XCTAssertTrue(after4403.isEmpty)
        XCTAssertEqual(draftsAtomic.pendingStockRestores(forDashboard: dashboardID, groupID: groupID).count, 1)
        XCTAssertFalse(draftsAtomic.hasDraft(for: key))

        // Next reconnect succeeds -> atomically writes draft + removes pending record + queues ack_op_id!
        let afterRetry = await retryStock.reconcilePendingRestores(groupID: groupID, dashboardID: dashboardID,
                                                                   draftStore: draftsAtomic, using: client())
        XCTAssertEqual(seenOpIDs.count, 4)
        XCTAssertEqual(Set(seenOpIDs).count, 1, "All stale-tray taps and reconnect replays MUST send identical op_id")
        XCTAssertEqual(afterRetry.count, 1)

        // Reload ComposerDraftStore from disk (simulates crash/relaunch right after commit!):
        // Draft exists ONCE, pending restore is ALREADY GONE in the exact same file write, ack is queued!
        let reloaded = ComposerDraftStore(fileURL: singleStoreFile)
        XCTAssertEqual(reloaded.draft(for: key).text, body)
        XCTAssertTrue(reloaded.pendingStockRestores(forDashboard: dashboardID, groupID: groupID).isEmpty)
        XCTAssertEqual(reloaded.stockRestoreAcks(for: groupID), [seenOpIDs[0]])

        // Refresh sends ack_op_ids to gateway and clears ack queue cleanly
        _ = await retryStock.refresh(groupID: groupID, using: client(), draftStore: reloaded)
        XCTAssertEqual(ackedOpIDs, [seenOpIDs[0]])
        XCTAssertTrue(reloaded.stockRestoreAcks(for: groupID).isEmpty)

        // Sign-out (removeDashboard & removeAll) clears pending stock restores so next sign-in cannot revive them (P1#14)!
        let pendingForSignOut = ComposerDraftStore.PendingStockRestore(
            opID: UUID(), dashboardID: dashboardID, groupID: groupID, itemID: "stk_signout",
            clientItemID: "cid-signout", draftKey: key, text: "サインアウト前に消える下書き", addressee: "laa-monet"
        )
        XCTAssertNotNil(reloaded.ensurePendingStockRestore(pendingForSignOut))
        reloaded.removeDashboard(dashboardID)
        XCTAssertTrue(reloaded.pendingStockRestores(forDashboard: dashboardID, groupID: groupID).isEmpty)
        XCTAssertTrue(ComposerDraftStore(fileURL: singleStoreFile).pendingStockRestores(forDashboard: dashboardID, groupID: groupID).isEmpty)
    }

    func testOptimisticEditUsesOpenedBaseRevAndPreservesUserEditOn4090Conflict() async throws {
        let serverItemWire = item.merging(["text": "別端末での更新"]) { _, new in new }
        let edited = "この端末での編集"
        var sentRevs: [Int] = []
        let store = LAAGroupStockStore { _, method, params in
            if method == "laa.groups.stock.list" {
                return AnyCodable.from(self.payload(6, items: [serverItemWire]))
            }
            XCTAssertEqual(method, "laa.groups.stock.update")
            let rev = try XCTUnwrap(params["rev"] as? Int)
            sentRevs.append(rev)
            guard rev == 6 else { throw RpcError(code: 4090, message: "Stale revision") }
            return AnyCodable.from(self.payload(7, items: [self.item.merging(["text": edited]) { _, new in new }]))
        }
        // Even if live snapshot already advanced to rev 6 while sheet was open from rev 5,
        // saveEdit MUST submit baseRev=5 so concurrent edit is surfaced instead of silently clobbered!
        store.adopt(try decode(payload(6, items: [serverItemWire])))
        let client = client()
        let first = await store.saveEdit(groupID: groupID, id: itemID, text: edited, addressee: "laa-cto",
                                         baseRev: 5, using: client)
        guard case .conflict(let latestRev, let latestItem) = first else {
            return XCTFail("Expected 4090 conflict surfacing server edit, got \(first)")
        }
        XCTAssertEqual(latestRev, 6)
        XCTAssertEqual(latestItem?.text, "別端末での更新")
        // User reviews server edit and deliberately saves again against latestRev=6
        let second = await store.saveEdit(groupID: groupID, id: itemID, text: edited, addressee: "laa-cto",
                                          baseRev: latestRev, using: client)
        XCTAssertEqual(second, .saved)
        XCTAssertEqual(sentRevs, [5, 6])
        XCTAssertEqual(store.items(for: groupID).first?.text, edited)
    }

    func testStockAddPinsDashboardIDAndMaps4091LeaderRefusal() async throws {
        let dashboardA = UUID()
        let dashboardB = UUID()
        var rpcCalls = 0
        let store = LAAGroupStockStore { _, _, _ in
            rpcCalls += 1
            throw RpcError(code: 4091, message: "Stock owned by another leader")
        }
        store.useDashboard(dashboardB)
        // Switching away from dashboardA before add MUST reject locally without firing an RPC
        let switched = await store.add(groupID: groupID, clientItemID: clientItemID, text: body, addressee: "laa-cto",
                                       dashboardID: dashboardA, using: client())
        XCTAssertEqual(rpcCalls, 0)
        guard case .rejected = switched else { return XCTFail("Expected local rejection on dashboard mismatch") }

        // Matching dashboard receiving 4091 maps to definite retryable rejection (NOT unknownDelivery)
        let leaderBusy = await store.add(groupID: groupID, clientItemID: clientItemID, text: body, addressee: "laa-cto",
                                         dashboardID: dashboardB, using: client())
        XCTAssertEqual(rpcCalls, 1)
        XCTAssertEqual(leaderBusy, .rejected("別の接続がストックを処理中です。少し待ってから再度お試しください。"))
    }

    func testDraftValidationAndQuoteFlattening() throws {
        for text in ["", "\n ", "  /reset", "/"] { XCTAssertNil(LAAGroupStockDraft.outboundText(text)) }
        XCTAssertNil(LAAGroupStockDraft.outboundText(body, hasAttachments: true))
        XCTAssertNil(LAAGroupStockDraft.outboundText(body, hasScreenshot: true))
        XCTAssertNil(LAAGroupStockDraft.outboundText(body, hasVoiceMessage: true))
        let reply = ComposerReplyReference(authorName: "Ada", text: "引用する前の話")
        let text = try XCTUnwrap(LAAGroupStockDraft.outboundText(" \(body)\n", reply: reply))
        XCTAssertEqual(text, ComposerReplyReference.outboundText(body, hasAttachments: false, replyingTo: reply))
        XCTAssertTrue(text.contains(reply.text))
        XCTAssertTrue(text.contains(body))
        let routines = LAAGroup(id: "routines", kind: .routines, name: "Routines", members: ["laa-monet"],
                                main: "laa-monet", context: "", sessionID: sessionID)
        XCTAssertFalse(LAAGroupStockDraft.isAvailable(in: routines))
        let stock = LAAGroup(id: "all-staff", kind: .allStaff, name: "All Staff", members: ["laa-monet"],
                             main: "laa-monet", context: "", sessionID: sessionID)
        XCTAssertTrue(LAAGroupStockDraft.isAvailable(in: stock))
    }

    func testStockJournalClearsAliasAndDoesNotReviveOnRelaunch() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("stock-test-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: file) }
        let journal = file.appendingPathComponent("journal.json")
        let store = ComposerDraftStore(fileURL: journal)
        let dashboard = UUID()
        let key = ComposerDraftKey(profile: "laa-monet", sessionID: sessionID, dashboardID: dashboard)
        let alias = ComposerDraftKey(profile: "laa-monet", sessionID: "durable", dashboardID: dashboard)
        let draft = ComposerDraft(text: body, attachments: [])
        XCTAssertTrue(store.save(draft, for: key))
        XCTAssertTrue(store.save(ComposerDraft(text: "stale", attachments: []), for: alias))
        func reserve(_ id: UUID) -> Bool {
            store.beginSubmission(.init(id: id, key: key, dashboardID: dashboard, draft: draft, pendingSendID: nil,
                                        groupEventID: LAAGroupStockDraft.journalGroup(groupID)),
                                  clearingDraft: true, additionalClearedKeys: [alias])
        }
        XCTAssertTrue(reserve(clientItemID))
        store.markSubmissionUnknown(clientItemID)
        let restarted = ComposerDraftStore(fileURL: journal)
        XCTAssertFalse(restarted.hasDraft(for: key))
        XCTAssertFalse(restarted.hasDraft(for: alias))
        XCTAssertEqual(restarted.unknownSubmissions.map(\.id), [clientItemID])
        XCTAssertNil(restarted.unknownSubmissions.first?.pendingSendID)
        XCTAssertTrue(store.finishSubmission(clientItemID, restoring: false))
        XCTAssertFalse(ComposerDraftStore(fileURL: journal).hasDraft(for: key))
        let rejected = UUID()
        XCTAssertTrue(reserve(rejected))
        XCTAssertTrue(store.finishSubmission(rejected, restoring: true))
        XCTAssertEqual(ComposerDraftStore(fileURL: journal).draft(for: key), draft)
    }

    // MARK: - 2026-12-04: only the owner's Stop holds; the Stock button only adds

    func testRetrySnapshotIsAnAutomaticRetryNotAHoldAndUnknownReasonsStillDecode() throws {
        let until = Date().addingTimeInterval(60).timeIntervalSince1970
        let pictured = item.merging(["images": ["stock_ab.png"], "laa_addressee": LAAGroup.monet]) { _, new in new }
        let snapshot = try decode(payload(items: [pictured]).merging(
            ["retry": ["reason": "turn_failed", "until": until, "failures": 2]]) { _, new in new })
        XCTAssertNil(snapshot.hold)
        XCTAssertEqual(snapshot.retry?.reason, "turn_failed")
        XCTAssertEqual(snapshot.retry?.failures, 2)
        XCTAssertEqual(snapshot.items.first?.imageCount, 1)
        let idle = LAAGroupStockActivity.idle
        let subtitle = try XCTUnwrap(LAAGroupStockStatus.subtitle(hold: nil, retry: snapshot.retry, activity: idle))
        XCTAssertTrue(subtitle.contains("自動"), subtitle)
        XCTAssertFalse(subtitle.contains("停止"), subtitle)
        XCTAssertNil(LAAGroupStockStatus.subtitle(hold: nil, retry: snapshot.retry, activity: idle,
                                                  now: Date(timeIntervalSince1970: until + 1)))
        let stopped = LAAGroupStockHold(reason: .stopped, at: Date())
        XCTAssertEqual(LAAGroupStockStatus.subtitle(hold: stopped, retry: snapshot.retry, activity: idle), "中断により停止")
        // A reason this build doesn't know never makes the queue unreadable.
        let future = try decode(payload().merging(["retry": ["reason": "gateway_moved", "until": until]]) { _, new in new })
        XCTAssertEqual(future.retry?.reason, "gateway_moved")
        // An older gateway sends neither key.
        XCTAssertNil(try decode(payload(items: [item])).retry)
        XCTAssertEqual(try decode(payload(items: [item])).items.first?.imageCount, 0)
    }

    private func attachment(_ kind: Attachment.Kind, _ name: String = "shot.png") -> Attachment {
        Attachment(id: UUID().uuidString, name: name, uri: "file:///tmp/\(name)", mimeType: nil, kind: kind)
    }

    func testStockButtonOnlyAddsOrExplainsAndNeverTogglesTheTray() {
        // fup_3fa61f2f83e8: with stock waiting, an image request only opened/closed the tray.
        let monet = LAAGroup.monet
        let image = attachment(.image)
        XCTAssertEqual(LAAGroupStockDraft.check("次の議題", attachments: [], addressee: "laa-cto"),
                       .ready(text: "次の議題", imageCount: 0))
        XCTAssertEqual(LAAGroupStockDraft.check("この画面のように", attachments: [image], addressee: monet),
                       .ready(text: "この画面のように", imageCount: 1))
        XCTAssertEqual(LAAGroupStockDraft.check("", attachments: [image, image], addressee: monet),
                       .ready(text: "", imageCount: 2))
        let refusals: [LAAGroupStockComposerCheck] = [
            LAAGroupStockDraft.check("見て", attachments: [image], addressee: "laa-cto"),
            LAAGroupStockDraft.check("資料", attachments: [attachment(.document, "a.pdf")], addressee: monet),
            LAAGroupStockDraft.check("動画", attachments: [attachment(.video, "a.mov")], addressee: monet),
            LAAGroupStockDraft.check("多い", attachments: Array(repeating: image, count: 5), addressee: monet),
            LAAGroupStockDraft.check("/stop", attachments: [], addressee: monet),
            LAAGroupStockDraft.check("", attachments: [], hasVoiceMessage: true, addressee: monet),
            LAAGroupStockDraft.check("撮影", attachments: [], hasScreenshot: true, addressee: monet),
        ]
        for refusal in refusals {
            guard case .blocked(let reason) = refusal else { return XCTFail("expected a refusal, got \(refusal)") }
            XCTAssertFalse(reason.isEmpty)
            XCTAssertEqual(LAAGroupStockButton.action(for: refusal), .explain(reason))
        }
        XCTAssertEqual(LAAGroupStockDraft.check("  ", attachments: [], addressee: monet), .empty)
        // The button's action depends only on the draft, never on how many items wait in the tray.
        XCTAssertEqual(LAAGroupStockButton.action(for: .ready(text: "x", imageCount: 1)), .add)
        XCTAssertEqual(LAAGroupStockButton.action(for: .empty), .none)
        XCTAssertEqual(LAAGroupStockButton.action(for: nil), .none)
    }

    func testAddSendsStockedPicturesForMonet() async throws {
        let pictured = item.merging(["laa_addressee": LAAGroup.monet, "images": ["stock_1.png"]]) { _, new in new }
        let added = payload(1, items: [pictured]).merging(["duplicate": false, "item": pictured]) { _, new in new }
        var sent: [[String: String]] = []
        let store = LAAGroupStockStore { _, method, params in
            XCTAssertEqual(method, "laa.groups.stock.add")
            sent = params["images"] as? [[String: String]] ?? []
            XCTAssertEqual(params["laa_addressee"] as? String, LAAGroup.monet)
            return AnyCodable.from(added)
        }
        let outcome = await store.add(groupID: groupID, clientItemID: clientItemID, text: body, addressee: LAAGroup.monet,
                                      pictures: [LAAGroupStockPicture(base64: "iVBORw0K", filename: "shot.png")],
                                      using: client())
        XCTAssertEqual(outcome, .succeeded)
        XCTAssertEqual(sent, [["content_base64": "iVBORw0K", "filename": "shot.png"]])
        XCTAssertEqual(store.items(for: groupID).first?.imageCount, 1)
    }

    func testOnlyTheOwnersStopHoldsStockAReplacingOrVoiceInterruptDoesNot() async throws {
        // Owner bug 2026-12-04 22:03: an image sent while Monet answered went as interrupt-and-send, and the
        // gateway read that interrupt as Stop: two stocked items sat at 中断により停止.
        let keeps = client()
        XCTAssertNil(keeps.interruptParams("s", holdsGroupStock: false)["laa_stock_hold"],
                     "never send the key to a gateway that doesn't advertise it (it would refuse with 4000)")
        keeps.setLAAStockInterruptKeepForTesting(true)
        XCTAssertEqual(keeps.interruptParams("s", holdsGroupStock: false)["laa_stock_hold"] as? Bool, false)
        XCTAssertNil(keeps.interruptParams("s", holdsGroupStock: true)["laa_stock_hold"])

        let dashboardID = UUID()
        let group = LAAGroup(id: groupID, kind: .allStaff, name: "All Staff", members: [LAAGroup.monet, "laa-cto"],
                             main: LAAGroup.monet, context: "", sessionID: sessionID)
        let groups = LAAGroupsStore.shared
        let priorDashboardID = groups.dashboardID
        let cacheKey = "laa.groups.listing.v1"
        let priorCache = UserDefaults.standard.object(forKey: cacheKey)
        let stock = LAAGroupStockStore.shared
        stock.useDashboard(dashboardID)
        defer {
            stock.clear(dashboardID: dashboardID)
            UserDefaults.standard.set(priorCache, forKey: cacheKey)
            groups.restore(dashboardID: priorDashboardID ?? UUID())
        }
        groups.adopt(LAAGroupsListing(groups: [group]), dashboardID: dashboardID)
        var operations = ChatResumeLifecycleOperations()
        var holds: [Bool] = []
        operations.interruptHoldingStock = { _, _, holdsStock in holds.append(holdsStock) }
        for rev in 0..<2 {
            let app = app(dashboardID: dashboardID, operations: operations)
            app.setActiveProfileForTesting(LAAGroup.monet)
            app.client = client()
            app.isConnected = true
            stock.adopt(try decode(payload(rev, state: "staff")))
            XCTAssertTrue(ComposerInputs(app).laaGroupDiscussionActive)
            app.isConnected = false  // no post-stop resume probe over a socket
            let stopped = rev == 0 ? await app.cancelCurrent() : await app.interruptForVoice()
            XCTAssertTrue(stopped)
        }
        // The Stop button (cancelCurrent's default) holds; a voice barge-in only replaces the reply.
        XCTAssertEqual(holds, [true, false])
    }

    func testImageOnlyStockDispatchDecodesImagesAndRendersProvisionalPlaceholder() throws {
        var wire = edgeWire("dispatching")
        wire["text"] = ""
        wire["images"] = ["stock_img_1.png"]
        let snapshot = try decode(payload(state: "dispatching", dispatch: wire))
        let dispatch = try XCTUnwrap(snapshot.dispatch)
        XCTAssertEqual(dispatch.text, "")
        XCTAssertEqual(dispatch.images, ["stock_img_1.png"])

        let dashboardID = UUID()
        let app = app(dashboardID: dashboardID)
        app.handleLAAGroupStockDispatch(sessionID: sessionID, dispatch: dispatch, revision: 1)
        XCTAssertEqual(app.messages.count, 1)
        XCTAssertEqual(app.messages.first?.content, "（画像1枚）")
    }
}
#endif
