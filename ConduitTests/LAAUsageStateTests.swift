#if LAA_BUILD
import Foundation
import XCTest
@testable import Conduit

@MainActor
final class LAAUsageStateTests: XCTestCase {
    func testHistoricalTokensKeepMissingUsageAndUnplacedSpansDistinct() throws {
        let payload = #"""
        {"status":"ready","asOf":1793491200,"providers":[{"id":"googlePro","usage":null}],
         "total":{"total":12345678901,"input":12345678000,"output":901,"cacheRead":500,
                  "first":"2026-05-17","display":"123.46億トークン"},
         "unplaced":{"week":100,"month":10,"year":0},"periods":{"week":[],"month":[],"year":[]}}
        """#
        let snapshot = try JSONDecoder().decode(LAATokenHistory.self, from: Data(payload.utf8))
        XCTAssertNil(snapshot.providers?.first?.usage)
        XCTAssertEqual(snapshot.providers?.first?.name, "Google AI Pro")
        XCTAssertEqual(snapshot.total?.number, "123.46億")
        XCTAssertEqual(snapshot.total?.total, 12_345_678_901)
        XCTAssertEqual(snapshot.unplaced?[.week], 100)
        XCTAssertEqual(snapshot.unplaced?[.month], 10)
        XCTAssertEqual(snapshot.unplaced?[.year], 0)
        XCTAssertEqual(LAATokenHistory.Interval.month.label("2026-12-01"), "2026/12")
        XCTAssertEqual(LAATokenHistory.Interval.year.label("2026-01-01"), "2026")
        let cold = try JSONDecoder().decode(LAATokenHistory.self, from: Data(#"{"status":"building"}"#.utf8))
        XCTAssertNil(cold.total)
    }

    private func item(_ json: String) throws -> LAAUsageItem {
        try JSONDecoder().decode(LAAUsageItem.self, from: Data(json.utf8))
    }

    private func quota(_ percentage: Int = 62) throws -> LAAUsageItem {
        try item("""
        {"id":"provider.google-ai-pro-ultra.quota","kind":"quota","label":"Claude","value":\(percentage),"unit":"percent",
         "source":"codexbar-usage-proxy","observedAt":"\(ISO8601DateFormatter().string(from: Date()))","availability":"available",
         "stale":false,"estimated":false,"expired":false,
         "detail":{"windows":[{"label":"Weekly","windowMinutes":10080,"remainingPercent":\(percentage),"resetsAt":"2099-11-02T00:00:00Z"}]}}
        """)
    }

    private func unavailable() throws -> LAAUsageItem {
        try item("""
        {"id":"provider.google-ai-pro-ultra.quota","kind":"quota","label":"Claude","value":null,"unit":"percent",
         "source":"codexbar-usage-proxy","observedAt":null,"availability":"unavailable","nullReason":"fetch_failed",
         "stale":false,"estimated":false,"expired":false}
        """)
    }

    func testWidgetWriteContentionDoesNotBlockTheUIExecutor() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let held = expectation(description: "widget writer holds lock")
        let gate = DispatchSemaphore(value: 0)
        let writer = WidgetSnapshotStore(directory: directory, writeObserver: {
            held.fulfill()
            _ = gate.wait(timeout: .now() + 3)
        })
        let state = LAAUsageState(widgetStore: WidgetSnapshotStore(directory: directory))
        DispatchQueue.global().async {
            _ = try? writer.write(WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: nil, workspaces: []))
        }
        await fulfillment(of: [held], timeout: 3)
        defer { gate.signal() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.8) { gate.signal() }
        let start = Date()
        let heartbeat = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(20))
            return Date().timeIntervalSince(start)
        }
        let reading = try quota()
        await state.refreshUsage { [reading] }
        let latency = try await heartbeat.value
        XCTAssertLessThan(latency, 0.3, "Widget file locking blocked UI for \(latency)s")
        XCTAssertGreaterThan(Date().timeIntervalSince(start), 0.6, "The write must actually wait for the competing writer")
        XCTAssertEqual(state.usage.value?.first?.value, 62)
        print("USAGE_CONTENTION ui_heartbeat_seconds=\(latency) refresh_seconds=\(Date().timeIntervalSince(start))")
    }

    func testScopeChangeWhileWidgetSaveWaitsDoesNotRestoreOldTimestamp() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let held = expectation(description: "widget writer holds lock")
        let gate = DispatchSemaphore(value: 0)
        let writer = WidgetSnapshotStore(directory: directory, writeObserver: {
            held.fulfill(); _ = gate.wait(timeout: .now() + 3)
        })
        let state = LAAUsageState(widgetStore: WidgetSnapshotStore(directory: directory))
        state.selectScope(bridgeRevision: 0)
        DispatchQueue.global().async {
            _ = try? writer.write(WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: nil, workspaces: []))
        }
        await fulfillment(of: [held], timeout: 3)
        defer { gate.signal() }
        let reading = try quota()
        let refresh = Task { await state.refreshUsage { [reading] } }
        while state.usage.value == nil { await Task.yield() }
        state.selectScope(bridgeRevision: 1)
        gate.signal()
        await refresh.value
        XCTAssertNil(state.usage.value)
        XCTAssertNil(state.updatedAt)
    }

    func testRefreshFailureAndMissingRowsRetainValuesAndObservationTimes() async throws {
        let state = LAAUsageState(widgetStore: nil)
        let first = try quota()
        let firstTime = Date(timeIntervalSince1970: 100)
        let later = Date(timeIntervalSince1970: 200)
        await state.refreshUsage({ [first] }, now: { firstTime })
        XCTAssertEqual(state.usage.value?.first?.value, 62)
        XCTAssertEqual(state.updatedAt, firstTime)
        await state.refreshUsage({ throw LAABridgeError.networkUnreachable }, now: { later })
        XCTAssertEqual(state.usage.value?.first?.value, 62)
        XCTAssertEqual(state.usage.fetchedAt, firstTime)
        XCTAssertEqual(state.updatedAt, firstTime)
        XCTAssertEqual(state.usage.error, .bridge(.networkUnreachable))
        await state.refreshUsage({ [try self.unavailable()] }, now: { later })
        XCTAssertEqual(state.usage.value?.first?.value, 62)
        XCTAssertEqual(state.usage.value?.first?.observedAt, first.observedAt)
        XCTAssertEqual(state.usage.value?.first?.retainedReason, "fetch_failed")
        XCTAssertEqual(state.usage.fetchedAt, later)
        XCTAssertEqual(state.updatedAt, later)
        await state.refreshUsage({ [] }, now: { later })
        XCTAssertEqual(state.usage.value?.count, 1)
        XCTAssertNil(state.usage.error)
        XCTAssertEqual(state.updatedAt, later)
    }

    func testStandaloneVisibleScreenFetchesAgainWithoutShellOrManualRefresh() async throws {
        enum Finished: Error { case done }
        let bridge = LAABridgeSession(statusForTesting: .paired)
        var calls = 0
        var ticks = 0
        let state = LAAUsageState(widgetStore: nil, loader: { _ in
            calls += 1
            return [try self.quota(calls == 1 ? 62 : 41)]
        })
        state.setPresented(true)
        await state.refreshWhileVisible(bridge: bridge, sleep: {
            ticks += 1
            if ticks > 1 { throw Finished.done }
        })
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(state.usage.value?.first?.value, 41)
    }

    func testRefreshUsageDeduplicatesAndOldScopeCannotPublish() async throws {
        let state = LAAUsageState(widgetStore: nil)
        let started = expectation(description: "first refresh started")
        var calls = 0
        let first = try quota()
        state.selectScope(bridgeRevision: 0)
        let inFlight = Task {
            await state.refreshUsage {
                calls += 1
                started.fulfill()
                try await Task.sleep(nanoseconds: 300_000_000)
                return [first]
            }
        }
        defer { inFlight.cancel() }
        await fulfillment(of: [started], timeout: 10)
        await state.refreshUsage { calls += 1; return [] }
        XCTAssertEqual(calls, 1)
        XCTAssertTrue(state.selectScope(bridgeRevision: 1))
        await inFlight.value
        await state.waitUntilIdle()
        XCTAssertNil(state.usage.value)
        await state.refreshUsage { [first] }
        XCTAssertEqual(state.usage.value?.first?.value, 62)
    }

    func testShellLifecycleRefreshesWidgetWithoutOpeningUsageAndClearsOnUnpair() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WidgetSnapshotStore(directory: directory)
        let reading = try quota()
        let bridge = LAABridgeSession(statusForTesting: .paired)
        var calls = 0
        var reloads = 0
        let state = LAAUsageState(widgetStore: store, reloadWidgets: { reloads += 1 }, loader: { _ in
            calls += 1
            return [reading]
        })
        await state.synchronize(bridge: bridge, active: false)
        XCTAssertEqual(calls, 0)
        await state.synchronize(bridge: bridge, active: true)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(store.read()?.usage?.meters.first?.remainingPercent, 62)
        XCTAssertEqual(reloads, 1)
        await state.synchronize(bridge: bridge, active: true)
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(reloads, 1) // The same snapshot does not reload WidgetKit twice.
        await state.synchronize(bridge: LAABridgeSession(statusForTesting: .unpaired), active: true)
        XCTAssertNil(store.read()?.usage)
        XCTAssertEqual(calls, 2)
    }

    func testPairingWhileUsageIsVisibleLoadsInitialSnapshot() async throws {
        let reading = try quota()
        var calls = 0
        let state = LAAUsageState(widgetStore: nil, loader: { _ in calls += 1; return [reading] })
        state.setPresented(true)
        await state.synchronize(bridge: LAABridgeSession(statusForTesting: .unpaired), active: true)
        XCTAssertEqual(calls, 0)
        await state.synchronize(bridge: LAABridgeSession(statusForTesting: .paired), active: true)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(state.usage.value?.first?.value, 62)
    }

    func testVisibleUsageRefreshesAutomaticallyAndAllowsManualRefresh() async throws {
        let bridge = LAABridgeSession(statusForTesting: .paired)
        let first = try quota(62)
        let next = try quota(25)
        var calls = 0
        let state = LAAUsageState(widgetStore: nil, loader: { _ in
            calls += 1
            return [calls == 1 ? first : next]
        })
        await state.synchronize(bridge: bridge, active: true)
        state.setPresented(true)
        let displayedAt = state.usage.fetchedAt
        await state.refreshAutomatically(bridge: bridge)
        await state.synchronize(bridge: bridge, active: true)
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(state.usage.value?.first?.value, 25)
        XCTAssertNotNil(state.usage.fetchedAt)
        XCTAssertNotNil(displayedAt)
        await state.refreshAndPublish(bridge: bridge)
        XCTAssertEqual(calls, 3)
        XCTAssertEqual(state.usage.value?.first?.value, 25)
        state.setPresented(false)
        await state.refreshAutomatically(bridge: bridge)
        XCTAssertEqual(calls, 4)
    }

    func testFailedRefreshKeepsWidgetObservationUntilUnpaired() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WidgetSnapshotStore(directory: directory)
        let reading = try quota()
        let bridge = LAABridgeSession(statusForTesting: .paired)
        var fail = false
        var reloads = 0
        let state = LAAUsageState(widgetStore: store, reloadWidgets: { reloads += 1 }, loader: { _ in
            if fail { throw LAABridgeError.networkUnreachable }
            return [reading]
        })
        await state.refreshAndPublish(bridge: bridge)
        XCTAssertEqual(store.read()?.usage?.meters.first?.remainingPercent, 62)
        let original = store.read()?.usage
        fail = true
        await state.refreshAndPublish(bridge: bridge)
        XCTAssertEqual(state.usage.value?.first?.value, 62)
        XCTAssertEqual(store.read()?.usage?.meters.first?.observedAt, original?.meters.first?.observedAt)
        XCTAssertFalse(try XCTUnwrap(store.read()?.usage?.meters.first).isPast(at: Date()))
        XCTAssertEqual(reloads, 1)
        let unavailableState = LAAUsageState(widgetStore: store, loader: { _ in [try self.unavailable()] })
        await unavailableState.refreshAndPublish(bridge: bridge)
        XCTAssertEqual(store.read()?.usage?.meters.first?.amount, 62)
        XCTAssertEqual(store.read()?.usage?.meters.first?.observedAt, original?.meters.first?.observedAt)
        XCTAssertEqual(store.read()?.usage?.meters.first?.retained, true)
        await unavailableState.refreshAndPublish(bridge: LAABridgeSession(statusForTesting: .unpaired))
        XCTAssertNil(store.read()?.usage)
    }

    func testAccessDeniedClearsHistoricalWidgetValues() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WidgetSnapshotStore(directory: directory)
        let reading = try quota()
        let bridge = LAABridgeSession(statusForTesting: .paired)
        for error in [LAABridgeError.revoked, .unauthorized, .forbidden] {
            try store.writeUsage(LAAWidgetUsageBuilder.make(items: [reading]))
            let state = LAAUsageState(widgetStore: store, loader: { _ in throw error })
            await state.refreshAndPublish(bridge: bridge)
            XCTAssertNil(store.read()?.usage)
        }
    }

    func testOpeningUsageThrottlesAttemptsButManualRefreshBypassesInterval() async {
        let bridge = LAABridgeSession(statusForTesting: .paired)
        var current = Date(timeIntervalSince1970: 1_000)
        var calls = 0
        var fail = false
        let state = LAAUsageState(widgetStore: nil, loader: { _ in
            calls += 1
            if fail { throw LAABridgeError.networkUnreachable }
            return []
        })
        await state.refreshOnTabOpen(bridge: bridge, now: { current })
        XCTAssertEqual(calls, 1)
        current.addTimeInterval(59)
        await state.refreshOnTabOpen(bridge: bridge, now: { current })
        XCTAssertEqual(calls, 1)
        current.addTimeInterval(1)
        await state.refreshOnTabOpen(bridge: bridge, now: { current })
        XCTAssertEqual(calls, 2)
        current.addTimeInterval(1)
        await state.refreshAndPublish(bridge: bridge, attemptedAt: current)
        XCTAssertEqual(calls, 3)
        current.addTimeInterval(59)
        await state.refreshOnTabOpen(bridge: bridge, now: { current })
        XCTAssertEqual(calls, 3)
        current.addTimeInterval(1)
        fail = true
        await state.refreshOnTabOpen(bridge: bridge, now: { current })
        XCTAssertEqual(calls, 4)
        current.addTimeInterval(1)
        await state.refreshOnTabOpen(bridge: bridge, now: { current })
        XCTAssertEqual(calls, 4)
        state.selectScope(bridgeRevision: 99)
        fail = false
        await state.refreshOnTabOpen(bridge: bridge, now: { current })
        XCTAssertEqual(calls, 5)
        await state.refreshOnTabOpen(bridge: LAABridgeSession(statusForTesting: .unpaired), now: { current })
        XCTAssertEqual(calls, 5)
        await state.refreshOnTabOpen(bridge: bridge, now: { current }, minimumInterval: 0)
        XCTAssertEqual(calls, 6)
    }

    func testTabRefreshAndShellStartupShareAnInFlightRequest() async {
        let bridge = LAABridgeSession(statusForTesting: .paired)
        let started = expectation(description: "tab refresh started")
        var calls = 0
        let state = LAAUsageState(widgetStore: nil, loader: { _ in
            calls += 1
            started.fulfill()
            try await Task.sleep(nanoseconds: 300_000_000)
            return []
        })
        let tabRefresh = Task { await state.refreshOnTabOpen(bridge: bridge) }
        await fulfillment(of: [started], timeout: 10)
        await state.synchronize(bridge: bridge, active: true)
        await tabRefresh.value
        XCTAssertEqual(calls, 1)
    }

    func testLegacyFreshnessAndVerifiedSources() throws {
        let reading = try quota()
        let base = try XCTUnwrap(LAAUsageItem.date(reading.observedAt))
        let at = base.addingTimeInterval(599)
        let deadline = base.addingTimeInterval(600)
        let later = base.addingTimeInterval(1200)
        XCTAssertFalse(LAAUsageFreshness.isStale(reading, at: at))
        XCTAssertTrue(LAAUsageFreshness.isStale(reading, at: deadline))
        XCTAssertTrue(LAAUsageFreshness.isStale(reading, at: later))
        let observed = try XCTUnwrap(LAAUsageItem.date(reading.observedAt))
        XCTAssertFalse(LAAUsageFreshness.isStale(reading, at: observed.addingTimeInterval(-120)))
        XCTAssertTrue(LAAUsageFreshness.isStale(reading, at: observed.addingTimeInterval(-121)))
        let verified = try item("""
        {"id":"provider.magnific.credits","kind":"balance","label":"Magnific","value":1,"unit":"usd",
         "source":"codexbar-usage-proxy","observedAt":"2026-10-31T00:00:00Z","availability":"available",
         "stale":false,"estimated":false,"expired":false,"detail":{"sourceKind":"verified"}}
        """)
        XCTAssertTrue(LAAUsageFreshness.isStale(verified, at: at))
        XCTAssertTrue(LAAUsageFreshness.isStale(verified, at: at.addingTimeInterval(-3600)))
    }

    func testRepeatedFutureDatedLegacyReadingDoesNotExtendDeadline() async throws {
        let reading = try quota()
        let observed = try XCTUnwrap(LAAUsageItem.date(reading.observedAt))
        let firstReceipt = observed.addingTimeInterval(-120)
        let secondReceipt = observed.addingTimeInterval(-60)
        let state = LAAUsageState(widgetStore: nil)
        await state.refreshUsage({ [reading] }, now: { firstReceipt })
        await state.refreshUsage({ [reading] }, now: { secondReceipt })
        let cached = try XCTUnwrap(state.usage.value?.first)
        XCTAssertEqual(cached.freshnessAnchor, firstReceipt)
        XCTAssertFalse(LAAUsageFreshness.isStale(cached, at: firstReceipt.addingTimeInterval(599)))
        XCTAssertTrue(LAAUsageFreshness.isStale(cached, at: firstReceipt.addingTimeInterval(600)))
        let widget = LAAWidgetUsageBuilder.make(items: [cached], receivedAt: secondReceipt)
        XCTAssertEqual(widget.meters.first?.freshUntil, firstReceipt.addingTimeInterval(600))
    }

    func testWindowExpirationAndExtraCreditFreshnessAreIndependent() throws {
        let reading = try item("""
        {"id":"provider.claude.quota","kind":"quota","label":"Claude","value":0,"unit":"percent",
         "source":"codexbar-usage-proxy","observedAt":"2026-10-31T00:00:00Z","availability":"available",
         "stale":false,"estimated":false,"expired":true,
         "detail":{"windows":[{"label":"Session","remainingPercent":0,"resetsAt":"2026-10-31T00:05:00Z"},
                               {"label":"Weekly","remainingPercent":80,"resetsAt":"2026-11-02T00:00:00Z"}],
                   "credits":{"remaining":10,"updatedAt":"2026-10-30T20:00:00Z"}}}
        """)
        let now = try XCTUnwrap(LAAUsageItem.date("2026-10-31T00:09:00Z"))
        let windows = try XCTUnwrap(reading.detail?.windows)
        XCTAssertTrue(LAAUsageFreshness.windowExpired(windows[0], at: now))
        XCTAssertFalse(LAAUsageFreshness.windowExpired(windows[1], at: now))
        XCTAssertFalse(LAAUsageFreshness.isStale(reading, at: now))
        XCTAssertTrue(LAAUsageFreshness.extraNeedsAttention(reading, at: now))
    }

    func testRefreshedGoogleGroupPrunesRetiredLegacyPoolSeatsWithoutLosingOfflineRetention() async throws {
        let nowIso = ISO8601DateFormatter().string(from: Date())
        func googleSeat(_ id: String, value: Int, active: Bool) throws -> LAAUsageItem {
            try item("""
            {"id":"provider.google-ai-pro-\(id).quota","kind":"quota","label":"Google \(id)","value":\(value),"unit":"percent",
             "source":"codexbar-usage-proxy","observedAt":"\(nowIso)","availability":"available",
             "stale":false,"estimated":false,"expired":false,"group":"google-ai-pro","active":\(active),
             "detail":{"windows":[{"label":"Weekly","windowMinutes":10080,"remainingPercent":\(value),"resetsAt":"2099-11-02T00:00:00Z"}]}}
            """)
        }
        let state = LAAUsageState(widgetStore: nil)
        let t0 = Date(timeIntervalSince1970: 100)
        let t1 = Date(timeIntervalSince1970: 200)
        let t2 = Date(timeIntervalSince1970: 300)
        let ultra = try googleSeat("ultra", value: 2, active: false)
        let sub2 = try googleSeat("sub2", value: 80, active: false)
        let sub3 = try googleSeat("sub3", value: 60, active: false)
        await state.refreshUsage({ [ultra, sub2, sub3] }, now: { t0 })
        XCTAssertEqual(state.usage.value?.count, 3)

        // Fresh response for google-ai-pro with active ultra + ultra2 retires omitted sub2/sub3.
        let ultra2 = try googleSeat("ultra2", value: 78, active: true)
        await state.refreshUsage({ [ultra, ultra2] }, now: { t1 })
        XCTAssertEqual(Set(state.usage.value?.map(\.id) ?? []),
                       Set(["provider.google-ai-pro-ultra.quota", "provider.google-ai-pro-ultra2.quota"]))

        // Full outage (empty feed) still retains both active Ultra seats.
        await state.refreshUsage({ [] }, now: { t2 })
        XCTAssertEqual(Set(state.usage.value?.map(\.id) ?? []),
                       Set(["provider.google-ai-pro-ultra.quota", "provider.google-ai-pro-ultra2.quota"]))
        XCTAssertTrue((state.usage.value ?? []).allSatisfy { $0.retainedReason == "fetch_failed" })
    }
}
#endif
