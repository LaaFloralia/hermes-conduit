#if LAA_BUILD && DEBUG
import CoreSpotlight
import XCTest
@testable import Conduit

private final class SearchEnvelopeProtocol: URLProtocol {
    nonisolated(unsafe) static var replies: [String: Data] = [:]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let body = Self.replies[request.url?.path ?? ""]
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: body == nil ? 404 : 200, httpVersion: nil,
                                                              headerFields: ["Content-Type": "application/json"])!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body ?? Data()); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class LAASearchTests: XCTestCase {
    func testJapaneseNormalizationAndTokenization() {
        XCTAssertEqual(LAASearchNormalizer.normalize(" ＳＥＲＶＥＲ　ぱすわーどー "), "server パスワードー")
        XCTAssertEqual(LAASearchNormalizer.normalize("パスワードー", stripProlonged: true), "パスワド")
        XCTAssertEqual(LAASearchNormalizer.tokenize("alpha \"two words\"　beta"), ["alpha", "two words", "beta"])
        XCTAssertTrue(LAASearchNormalizer.matches("すくりんしょっと", in: ["タイトル", "スクリーンショット手順"]))
    }

    func testShortRefsNormalizeCompatibilityCharacters() {
        XCTAssertEqual(LAASearchNormalizer.parseShortRef("Ｔ－０１２"), "T12")
        XCTAssertEqual(LAASearchNormalizer.parseShortRef("s4"), "S4")
        XCTAssertNil(LAASearchNormalizer.parseShortRef("X12"))
        XCTAssertTrue(LAASearchNormalizer.matches("ｔ１２", ref: "T12", in: "unrelated"))
    }

    func testInternalFilterMatchesBridgeRules() {
        XCTAssertTrue(LAASearchInternalFilter.isInternalText("[LAA-internal] secret"))
        XCTAssertTrue(LAASearchInternalFilter.isInternalText("Client request ID: laa-bridge-123"))
        XCTAssertTrue(LAASearchInternalFilter.isInternalText("Origin / owner: laa-bridge (session s)"))
        XCTAssertTrue(LAASearchInternalFilter.isInternalText("{\"schema\":\"laa.design.v1\"}"))
        XCTAssertTrue(LAASearchInternalFilter.isInternalText("RESULT: done\nREQUEST: x"))
        XCTAssertTrue(LAASearchInternalFilter.isInternalText("anything", displayKind: "monet_inbox"))
        XCTAssertTrue(LAASearchInternalFilter.isInternalText("anything", audience: "internal"))
        XCTAssertFalse(LAASearchInternalFilter.isInternalText("Request: デザイン案の確認メモ"))
        XCTAssertFalse(LAASearchInternalFilter.isInternalText("社長への通常の返答です"))
    }

    func testSnippetRemovesInternalLines() {
        let snippet = LAASearchNormalizer.snippet(in: "visible hit\nRESULT: done\nREQUEST: hidden", query: "visible")
        XCTAssertTrue(snippet.contains("visible"))
        XCTAssertFalse(snippet.contains("RESULT"))
    }

    func testDomainWireCodingSeparatesDriveAccounts() throws {
        XCTAssertEqual(LAASearchDomain.driveWorkspace.wireValue, "drive_workspace")
        XCTAssertEqual(LAASearchDomain.driveUltra.wireValue, "drive_ultra")
        let encoded = try JSONEncoder().encode(LAASearchDomain.driveUltra)
        XCTAssertEqual(String(data: encoded, encoding: .utf8), "\"drive_ultra\"")
        let decoded = try JSONDecoder().decode(LAASearchDomain.self, from: Data("\"drive_workspace\"".utf8))
        XCTAssertEqual(decoded, .driveWorkspace)
        XCTAssertNotEqual(LAASearchDomain.driveWorkspace, .driveUltra)
    }

    /// The Bridge wraps every reply as `{data, requestId}` and `LAABridgeClient`
    /// unwraps it, so search, Spotlight and the HQ doc reader read their payloads directly. Before
    /// 2026-12-10 both expected a second `data` level, so every remote search
    /// silently fell back to local results and every Spotlight sync failed with
    /// `keyNotFound(data.data)`.
    func testSearchAndSpotlightPayloadsDecodeThroughBridgeClient() async throws {
        let search = #"{"data":{"query":"検索","normalizedQuery":"検索","tookMs":4,"groups":[{"domain":"session","label":"Session","total":1,"items":[{"id":"session:s","domain":"session","title":"t","subtitle":"sub","snippet":"snip","ref":"S4","link":"laa://work/sessions/s","updatedAt":null,"localOnly":false,"restricted":false,"score":3.0}]}],"degradedDomains":["drive_ultra"],"alstroemeriaUrl":null},"requestId":"req_1"}"#
        let spotlight = #"{"data":{"items":[{"id":"task:t","domain":"task","title":"task","subtitle":"Linear","snippet":"","ref":"T12","link":"laa://work/tasks/t","updatedAt":"2026-12-10T01:00:00.000Z","localOnly":false,"restricted":false,"score":0,"_mtimeMs":1,"_sizeBytes":2},{"id":"doc:d","domain":"doc","title":"doc","subtitle":"Memory/d.md","snippet":"","ref":null,"link":"laa://brain/d","updatedAt":null,"localOnly":true,"restricted":false,"score":0}],"updatedAt":"2026-12-10T01:00:00.000Z"},"requestId":"req_2"}"#
        let hqDoc = #"{"data":{"id":"bf_aHEvdG9vbHMvVVNFLm1k","path":"hq/tools/USE.md","title":"USE","text":"本文"},"requestId":"req_3"}"#
        SearchEnvelopeProtocol.replies = ["/v1/search": Data(search.utf8), "/v1/search/spotlight": Data(spotlight.utf8),
                                          "/v1/search/doc": Data(hqDoc.utf8)]
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SearchEnvelopeProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = LAABridgeClient(session: session)
        let credentials = LAABridgeCredentials(baseURL: URL(string: "http://127.0.0.1:9")!, deviceID: "test", token: "fixture")

        let payload: LAASearchPayload = try await client.get("/v1/search?q=%E6%A4%9C%E7%B4%A2&limit=5", credentials: credentials)
        XCTAssertEqual(payload.groups.first?.items.first?.ref, "S4")
        XCTAssertEqual(payload.degradedDomains, ["drive_ultra"])

        let sync: LAASpotlightSyncPayload = try await client.get("/v1/search/spotlight?limit=150", credentials: credentials)
        XCTAssertEqual(sync.items.map(\.domain), [.task, .doc])
        XCTAssertTrue(sync.items[1].localOnly)

        let doc: LAASearchHQDocPayload = try await client.get("/v1/search/doc?id=bf_aHEvdG9vbHMvVVNFLm1k", credentials: credentials)
        XCTAssertEqual(doc.path, "hq/tools/USE.md")
        XCTAssertEqual(doc.text, "本文")
    }

    func testSpotlightAttributesHideLocalOnlyBody() {
        let item = LAASearchResultItem(id: "doc:x", domain: .doc, title: "private", subtitle: "Memory/x.md", snippet: "secret", ref: nil, link: "laa://brain/x", updatedAt: nil, localOnly: true, restricted: false, score: 1)
        let attributes = LAASpotlightIndexer.searchableAttributes(for: item)
        XCTAssertEqual(attributes.title, "private")
        XCTAssertNil(attributes.contentDescription)
        XCTAssertNil(attributes.textContent)
    }

    func testSpotlightAttributesUseVisibleSnippetForSharedDocuments() {
        let item = LAASearchResultItem(id: "doc:x", domain: .doc, title: "shared", subtitle: "Memory/x.md", snippet: "summary", ref: nil, link: "laa://brain/x", updatedAt: nil, localOnly: false, restricted: false, score: 1)
        let attributes = LAASpotlightIndexer.searchableAttributes(for: item)
        XCTAssertEqual(attributes.contentDescription, "Memory/x.md\nsummary")
    }

    func testSpotlightAttributesParseUpdatedAtWithSharedFormatter() {
        let valid = LAASearchResultItem(id: "doc:t", domain: .doc, title: "dated", subtitle: "", snippet: "body", ref: nil, link: "laa://brain/t", updatedAt: "2026-12-08T01:00:00Z", localOnly: false, restricted: false, score: 1)
        let validAttrs = LAASpotlightIndexer.searchableAttributes(for: valid)
        XCTAssertEqual(validAttrs.contentModificationDate, ISO8601DateFormatter().date(from: "2026-12-08T01:00:00Z"))

        let invalid = LAASearchResultItem(id: "doc:bad", domain: .doc, title: "bad", subtitle: "", snippet: "body", ref: nil, link: "laa://brain/bad", updatedAt: "not-a-date", localOnly: false, restricted: false, score: 1)
        XCTAssertNil(LAASpotlightIndexer.searchableAttributes(for: invalid).contentModificationDate)
    }

    func testEntityCacheBatchStoreReplacesMultipleDomainsAndPreservesUnrelatedDomains() throws {
        let suiteName = "laa.search.cache.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let oldStaff = LAASearchResultItem(id: "staff:old", domain: .staff, title: "Old", subtitle: "", snippet: "s", ref: nil, link: "laa://chat/old", updatedAt: nil, localOnly: false, restricted: false, score: 1)
        let keptTask = LAASearchResultItem(id: "task:1", domain: .task, title: "Task 1", subtitle: "", snippet: "keep me", ref: "T1", link: "laa://work/tasks/1", updatedAt: nil, localOnly: false, restricted: false, score: 2)
        LAASearchEntityCache.store([oldStaff, keptTask], replacingDomains: [.staff, .task], defaults: defaults)

        let newStaff = LAASearchResultItem(id: "staff:monet", domain: .staff, title: "Monet", subtitle: "laa-monet", snippet: "ready", ref: nil, link: "laa://chat/laa-monet", updatedAt: nil, localOnly: false, restricted: false, score: 60)
        let chatShouldNotStore = LAASearchResultItem(id: "chat:c1", domain: .chat, title: "Chat", subtitle: "", snippet: "x", ref: nil, link: "laa://chat/c1", updatedAt: nil, localOnly: false, restricted: false, score: 50)
        let localDoc = LAASearchResultItem(id: "doc:priv", domain: .doc, title: "Private", subtitle: "Memory/p.md", snippet: "secret", ref: nil, link: "laa://brain/p", updatedAt: nil, localOnly: true, restricted: false, score: 10)

        LAASearchEntityCache.store([newStaff, chatShouldNotStore, localDoc], replacingDomains: [.staff, .chat, .doc], defaults: defaults)

        let stored = Dictionary(uniqueKeysWithValues: LAASearchEntityCache.all(defaults: defaults).map { ($0.id, $0) })
        XCTAssertNil(stored["staff:old"])
        XCTAssertNil(stored["chat:c1"])
        XCTAssertEqual(stored["staff:monet"]?.title, "Monet")
        XCTAssertEqual(stored["task:1"]?.title, "Task 1")
        XCTAssertEqual(stored["doc:priv"]?.snippet, "")
    }

    func testSpotlightSyncGateCoalescesIPhoneLaunchAndForegroundBursts() {
        var gate = LAASpotlightSyncGate()
        let t0 = Date(timeIntervalSince1970: 1_796_950_000)

        XCTAssertNil(gate.plan(active: false, bridgeRevision: 0, rosterCount: 0, sessionCount: 0, now: t0))
        XCTAssertEqual(
            gate.plan(active: true, bridgeRevision: 0, rosterCount: 0, sessionCount: 0, now: t0),
            .init(delaySeconds: LAASpotlightSyncGate.initialLaunchDelay)
        )
        // Roster/session counts arriving before the first sync finishes keep the launch defer instead of firing immediately.
        XCTAssertEqual(
            gate.plan(active: true, bridgeRevision: 1, rosterCount: 10, sessionCount: 38, now: t0.addingTimeInterval(0.6)),
            .init(delaySeconds: LAASpotlightSyncGate.initialLaunchDelay)
        )

        gate.markSynced(bridgeRevision: 1, rosterCount: 10, sessionCount: 38, now: t0.addingTimeInterval(3.6))

        // Rapid .inactive -> .active foreground returns (0.6 s, 4.5 s, 119 s) with unchanged stamp are suppressed.
        XCTAssertNil(gate.plan(active: true, bridgeRevision: 1, rosterCount: 10, sessionCount: 38, now: t0.addingTimeInterval(4.2)))
        XCTAssertNil(gate.plan(active: true, bridgeRevision: 1, rosterCount: 10, sessionCount: 38, now: t0.addingTimeInterval(8.1)))
        XCTAssertNil(gate.plan(active: true, bridgeRevision: 1, rosterCount: 10, sessionCount: 38, now: t0.addingTimeInterval(123.5)))
        // Once idleRefreshInterval (120 s) elapses, foregrounding schedules a debounced refresh.
        XCTAssertEqual(
            gate.plan(active: true, bridgeRevision: 1, rosterCount: 10, sessionCount: 38, now: t0.addingTimeInterval(123.6)),
            .init(delaySeconds: LAASpotlightSyncGate.bridgeRevisionDebounce)
        )

        // Session count change inside the 30 s cooldown waits for the remaining cooldown; after cooldown uses countChangeDebounce.
        XCTAssertEqual(
            gate.plan(active: true, bridgeRevision: 1, rosterCount: 10, sessionCount: 39, now: t0.addingTimeInterval(13.6)),
            .init(delaySeconds: 20.0)
        )
        XCTAssertEqual(
            gate.plan(active: true, bridgeRevision: 1, rosterCount: 10, sessionCount: 39, now: t0.addingTimeInterval(40.0)),
            .init(delaySeconds: LAASpotlightSyncGate.countChangeDebounce)
        )

        // Re-pairing (bridgeRevision change) bypasses cooldown with a short debounce.
        XCTAssertEqual(
            gate.plan(active: true, bridgeRevision: 2, rosterCount: 10, sessionCount: 38, now: t0.addingTimeInterval(5.0)),
            .init(delaySeconds: LAASpotlightSyncGate.bridgeRevisionDebounce)
        )
    }

    func testSpotlightChangeTrackerSkipsUnchangedDomainsAndResetsOnClear() {
        var tracker = LAASpotlightChangeTracker()
        let staff = [
            LAASearchResultItem(id: "staff:monet", domain: .staff, title: "Monet", subtitle: "laa-monet", snippet: "ready", ref: nil, link: "laa://chat/laa-monet", updatedAt: nil, localOnly: false, restricted: false, score: 60),
        ]
        let sessionA = LAASearchResultItem(id: "session:a", domain: .session, title: "Alpha", subtitle: "Work", snippet: "s1", ref: "S1", link: "laa://work/sessions/a", updatedAt: "2026-12-11T00:00:00Z", localOnly: false, restricted: false, score: 0)
        let sessionB = LAASearchResultItem(id: "session:b", domain: .session, title: "Beta", subtitle: "Work", snippet: "s2", ref: "S2", link: "laa://work/sessions/b", updatedAt: "2026-12-11T00:05:00Z", localOnly: false, restricted: false, score: 0)

        // First sync marks every provided domain dirty, including empty domains so persisted stale IDs can be pruned.
        XCTAssertEqual(
            tracker.changedDomains(for: [(domain: "staff", items: staff), (domain: "session", items: [sessionA]), (domain: "task", items: [])]),
            Set(["staff", "session", "task"])
        )
        // Identical refresh skips all domains.
        XCTAssertTrue(
            tracker.changedDomains(for: [(domain: "staff", items: staff), (domain: "session", items: [sessionA]), (domain: "task", items: [])]).isEmpty
        )
        // Updating only sessions leaves staff and task clean.
        XCTAssertEqual(
            tracker.changedDomains(for: [(domain: "staff", items: staff), (domain: "session", items: [sessionA, sessionB]), (domain: "task", items: [])]),
            Set(["session"])
        )
        // Resetting (disable/clear) forces full re-indexing on the next sync.
        tracker.reset()
        XCTAssertEqual(
            tracker.changedDomains(for: [(domain: "staff", items: staff), (domain: "session", items: [sessionA, sessionB])]),
            Set(["staff", "session"])
        )
    }

    @MainActor
    func testSpotlightRemoteFetchCoordinatorCoalescesConcurrentAndShortIntervalCalls() async {
        let coordinator = LAASpotlightRemoteFetchCoordinator()
        let key1 = LAASpotlightRemoteFetchCoordinator.Key(deviceID: "dev_iphone", bridgeRevision: 1)
        let key2 = LAASpotlightRemoteFetchCoordinator.Key(deviceID: "dev_iphone", bridgeRevision: 2)
        let sample = [
            LAASearchResultItem(id: "task:1", domain: .task, title: "Task", subtitle: "Linear", snippet: "", ref: "T1", link: "laa://work/tasks/1", updatedAt: nil, localOnly: false, restricted: false, score: 1)
        ]

        var clock = Date(timeIntervalSince1970: 1_797_100_000)
        var loadCount = 0
        var indexedCount = 0
        var releaseFirstLoad: CheckedContinuation<[LAASearchResultItem], Error>?

        let firstTask = Task { @MainActor in
            await coordinator.fetch(
                key: key1,
                now: { clock },
                load: {
                    loadCount += 1
                    return try await withCheckedThrowingContinuation { cont in
                        releaseFirstLoad = cont
                    }
                },
                onFetched: { _ in
                    await MainActor.run { indexedCount += 1 }
                }
            )
        }

        // Let the first request enter `load` before cancelling caller 1 and starting caller 2.
        while releaseFirstLoad == nil { await Task.yield() }
        XCTAssertEqual(loadCount, 1)

        // Simulates SwiftUI `.task(id:)` cancelling caller 1 mid-request and immediately re-triggering caller 2.
        firstTask.cancel()
        let secondTask = Task { @MainActor in
            await coordinator.fetch(
                key: key1,
                now: { clock },
                load: {
                    loadCount += 1
                    return sample
                }
            )
        }
        await Task.yield()
        XCTAssertEqual(loadCount, 1, "In-flight /v1/search/spotlight must not fire a duplicate request")

        releaseFirstLoad?.resume(returning: sample)
        let firstOutcome = await firstTask.value
        let secondOutcome = await secondTask.value
        XCTAssertEqual(firstOutcome, .fetched(sample))
        XCTAssertEqual(secondOutcome, .joinedInFlight(sample))
        XCTAssertEqual(loadCount, 1)
        XCTAssertEqual(indexedCount, 1)

        // Immediate follow-up calls within successCooldown (30 s) are throttled.
        clock = clock.addingTimeInterval(0.033)
        let burstOutcome = await coordinator.fetch(key: key1, now: { clock }, load: { loadCount += 1; return sample })
        XCTAssertEqual(burstOutcome, .throttled)
        XCTAssertEqual(loadCount, 1)

        clock = clock.addingTimeInterval(29.5)
        let stillCoolingOutcome = await coordinator.fetch(key: key1, now: { clock }, load: { loadCount += 1; return sample })
        XCTAssertEqual(stillCoolingOutcome, .throttled)
        XCTAssertEqual(loadCount, 1)

        // Once 30 s elapse, a fresh fetch runs.
        clock = clock.addingTimeInterval(1.0)
        let afterCooldownOutcome = await coordinator.fetch(key: key1, now: { clock }, load: { loadCount += 1; return sample })
        XCTAssertEqual(afterCooldownOutcome, .fetched(sample))
        XCTAssertEqual(loadCount, 2)

        // Bridge revision change bypasses cooldown immediately.
        clock = clock.addingTimeInterval(0.5)
        let newRevisionOutcome = await coordinator.fetch(key: key2, now: { clock }, load: { loadCount += 1; return sample })
        XCTAssertEqual(newRevisionOutcome, .fetched(sample))
        XCTAssertEqual(loadCount, 3)

        // Failed fetch applies failureCooldown (10 s) and allows retry afterward.
        let key3 = LAASpotlightRemoteFetchCoordinator.Key(deviceID: "dev_iphone", bridgeRevision: 3)
        struct TestError: Error {}
        let failedOutcome = await coordinator.fetch(key: key3, now: { clock }, load: { loadCount += 1; throw TestError() })
        XCTAssertEqual(failedOutcome, .failed)
        XCTAssertEqual(loadCount, 4)

        clock = clock.addingTimeInterval(5.0)
        let throttledAfterFail = await coordinator.fetch(key: key3, now: { clock }, load: { loadCount += 1; return sample })
        XCTAssertEqual(throttledAfterFail, .throttled)
        XCTAssertEqual(loadCount, 4)

        clock = clock.addingTimeInterval(5.5)
        let retryOutcome = await coordinator.fetch(key: key3, now: { clock }, load: { loadCount += 1; return sample })
        XCTAssertEqual(retryOutcome, .fetched(sample))
        XCTAssertEqual(loadCount, 5)

        // Resetting clears cooldown immediately.
        coordinator.reset()
        let resetOutcome = await coordinator.fetch(key: key3, now: { clock }, load: { loadCount += 1; return sample })
        XCTAssertEqual(resetOutcome, .fetched(sample))
        XCTAssertEqual(loadCount, 6)
    }

    @MainActor
    func testRouterPresentsSearchAndStoresTaskTarget() {
        let router = LAASearchRouter()
        var tabs: [LAATab] = []
        XCTAssertTrue(router.handle(url: URL(string: "laa://search?q=abc&domain=session")!, appState: nil) { tabs.append($0) })
        XCTAssertTrue(router.isPresented)
        XCTAssertEqual(router.initialQuery, "abc")
        XCTAssertEqual(router.initialDomain, .session)
        XCTAssertTrue(router.handle(url: URL(string: "laa://work/tasks/task-1")!, appState: nil) { tabs.append($0) })
        XCTAssertEqual(router.pendingTaskID, "task-1")
        XCTAssertEqual(tabs.last, .work)
        XCTAssertTrue(router.handle(url: URL(string: "laa://search/doc/bf_aHEvcmVhZG1lLm1k")!, appState: nil) { tabs.append($0) })
        XCTAssertEqual(router.pendingHQDocID, "bf_aHEvcmVhZG1lLm1k")
        XCTAssertTrue(router.handle(url: URL(string: "laa://drive?account=ultra&id=d1&kind=file")!, appState: nil) { tabs.append($0) })
        XCTAssertEqual(tabs.last, .source)
    }

    func testKeyboardSelectionAndOpenTarget() {
        let items = [
            LAASearchResultItem(id: "s1", domain: .session, title: "First", subtitle: "", snippet: "", ref: "S1", link: "laa://work/sessions/s1", updatedAt: nil, localOnly: false, restricted: false, score: 10),
            LAASearchResultItem(id: "t1", domain: .task, title: "Second", subtitle: "", snippet: "", ref: "T1", link: "laa://work/tasks/t1", updatedAt: nil, localOnly: false, restricted: false, score: 9),
        ]
        XCTAssertNil(LAASearchKeyboard.nextSelection(current: nil, in: [], delta: 1))
        XCTAssertEqual(LAASearchKeyboard.nextSelection(current: nil, in: items, delta: 1), "s1")
        XCTAssertEqual(LAASearchKeyboard.nextSelection(current: nil, in: items, delta: -1), "t1")
        XCTAssertEqual(LAASearchKeyboard.nextSelection(current: "s1", in: items, delta: 1), "t1")
        XCTAssertEqual(LAASearchKeyboard.nextSelection(current: "t1", in: items, delta: 1), "t1")
        XCTAssertEqual(LAASearchKeyboard.nextSelection(current: "s1", in: items, delta: -1), "s1")

        XCTAssertNil(LAASearchKeyboard.itemToOpen(selectedID: nil, in: items, allowFirstFallback: false))
        XCTAssertEqual(LAASearchKeyboard.itemToOpen(selectedID: nil, in: items, allowFirstFallback: true)?.id, "s1")
        XCTAssertEqual(LAASearchKeyboard.itemToOpen(selectedID: "t1", in: items, allowFirstFallback: true)?.id, "t1")
        XCTAssertNil(LAASearchKeyboard.itemToOpen(selectedID: "missing", in: items, allowFirstFallback: false))

        // Focus handoff between search field and results/recents + layered Escape.
        XCTAssertEqual(LAASearchKeyboard.escapeAction(hqDocPresented: true), .closeHQDoc)
        XCTAssertEqual(LAASearchKeyboard.escapeAction(hqDocPresented: false), .dismiss)

        let emptyDown = LAASearchKeyboard.downArrowFromField(current: nil, in: [])
        XCTAssertNil(emptyDown.selection)
        XCTAssertFalse(emptyDown.moveFocusToResults)

        let firstDown = LAASearchKeyboard.downArrowFromField(current: nil, in: items)
        XCTAssertEqual(firstDown.selection, "s1")
        XCTAssertTrue(firstDown.moveFocusToResults)

        let upFromSecond = LAASearchKeyboard.upArrowFromResults(current: "t1", in: items)
        XCTAssertEqual(upFromSecond.selection, "s1")
        XCTAssertFalse(upFromSecond.returnFocusToField)

        let upFromFirst = LAASearchKeyboard.upArrowFromResults(current: "s1", in: items)
        XCTAssertNil(upFromFirst.selection)
        XCTAssertTrue(upFromFirst.returnFocusToField)

        let recentStart = LAASearchKeyboard.nextRecentIndex(current: nil, count: 3, delta: 1)
        XCTAssertEqual(recentStart.index, 0)
        XCTAssertFalse(recentStart.returnFocusToField)
        let recentUp = LAASearchKeyboard.nextRecentIndex(current: 0, count: 3, delta: -1)
        XCTAssertNil(recentUp.index)
        XCTAssertTrue(recentUp.returnFocusToField)
    }

    @MainActor
    func testRouterToggleAndChatReveal() {
        let router = LAASearchRouter()
        var tabs: [LAATab] = []
        XCTAssertFalse(router.isPresented)
        router.toggle()
        XCTAssertTrue(router.isPresented)
        router.pendingHQDocID = "doc-1"
        router.toggle()
        XCTAssertFalse(router.isPresented)
        XCTAssertNil(router.pendingHQDocID)

        let beforeReveal = router.pendingChatReveal
        XCTAssertTrue(router.handle(url: URL(string: "laa://chat")!, appState: nil) { tabs.append($0) })
        XCTAssertEqual(router.pendingChatReveal, beforeReveal)
        XCTAssertTrue(router.handle(url: URL(string: "laa://chat/laa-monet")!, appState: nil) { tabs.append($0) })
        XCTAssertEqual(router.pendingChatReveal, beforeReveal + 1)
        XCTAssertEqual(tabs.last, .chats)
    }

    @MainActor
    func testWorkLinkRequestParsesTaskTarget() {
        let request = LAAWorkLinkRequest()
        XCTAssertNil(request.taskTarget)
        XCTAssertTrue(request.open(URL(string: "laa://work/tasks/LAA-42")!))
        XCTAssertEqual(request.taskTarget, "LAA-42")
        XCTAssertTrue(request.open(URL(string: "laa://work/sessions/ses_0123456789abcdef")!))
        XCTAssertNil(request.taskTarget)
    }

    func testTaskBoardMatchingTaskMatchesIDAndCaseInsensitiveIdentifier() {
        let tasks = [
            LAALinearTask(id: "uuid-1", identifier: "LAA-10", title: "Alpha", description: nil, dueDate: nil, priority: 2, status: "started", stateName: "In Progress", updatedAt: "2026-12-09T00:00:00Z"),
            LAALinearTask(id: "uuid-2", identifier: "LAA-20", title: "Beta", description: nil, dueDate: nil, priority: 3, status: "unstarted", stateName: "Todo", updatedAt: "2026-12-09T00:00:00Z"),
        ]
        XCTAssertEqual(LAATaskBoard.matchingTask(for: "uuid-2", in: tasks)?.id, "uuid-2")
        XCTAssertEqual(LAATaskBoard.matchingTask(for: "laa-10", in: tasks)?.id, "uuid-1")
        XCTAssertNil(LAATaskBoard.matchingTask(for: "missing", in: tasks))
        XCTAssertNil(LAATaskBoard.matchingTask(for: "   ", in: tasks))
    }

    @MainActor
    func testStudioTargetResolutionMatchesProjectsAndRequests() throws {
        let json = """
        {
          "online": true,
          "accepting": true,
          "projects": [
            {"id": "proj-1", "title": "Deck", "revision": 1, "pages": [], "assets": null, "syncedAt": null, "driveUrl": null, "deliveredRevision": null}
          ],
          "principles": [],
          "requests": [
            {"request": {"id": "req-1", "projectId": "proj-1", "expectedRevision": 1, "prompt": "Make deck", "create": null, "principle": null}, "status": "completed", "bootId": null, "updatedAt": "2026-12-09T00:00:00Z", "report": null}
          ]
        }
        """
        let snapshot = try JSONDecoder().decode(LAAStudioSnapshot.self, from: Data(json.utf8))
        let localRecord = LAAStudioRecord(
            request: .init(id: "req-local", projectId: "proj-1", expectedRevision: 1, prompt: "Local", create: nil, principle: nil),
            status: "queued", bootId: nil, updatedAt: "2026-12-09T00:00:00Z", report: nil
        )
        XCTAssertEqual(LAAStudioHomeView.resolveStudioTarget("proj-1", snapshot: snapshot, localRecords: [:]), .work("proj-1"))
        XCTAssertEqual(LAAStudioHomeView.resolveStudioTarget("req-1", snapshot: snapshot, localRecords: [:]), .request("req-1"))
        XCTAssertEqual(LAAStudioHomeView.resolveStudioTarget("req-local", snapshot: snapshot, localRecords: ["req-local": localRecord]), .request("req-local"))
        XCTAssertNil(LAAStudioHomeView.resolveStudioTarget("unknown", snapshot: snapshot, localRecords: [:]))
    }
}
#endif
