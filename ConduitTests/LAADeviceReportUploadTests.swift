#if LAA_BUILD
import XCTest
@testable import Conduit

/// Crash and hang diagnostics reach the paired Mac once each, without the
/// owner sharing anything, and a failed send is tried again later.
final class LAADeviceReportUploadTests: XCTestCase {
    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        var accept = true
        func record(_ name: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            names.append(name)
            return accept
        }
        var sent: [String] { lock.lock(); defer { lock.unlock() }; return names }
    }

    private func store() -> MetricKitReportStore {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("laa-device-reports-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        var store = MetricKitReportStore(directory: folder)
        store.exportDirectory = folder
        return store
    }

    private func crash(_ n: Int) -> Data {
        Data(#"{"crashDiagnostics":[{"callStackTree":{"n":\#(n)}}]}"#.utf8)
    }

    private func waitFor(_ condition: () -> Bool, timeout: TimeInterval = 5) {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    }

    func testEachDiagnosticIsSentOnceAndAFailureIsRetried() {
        let store = store()
        let day = Date(timeIntervalSince1970: 1_790_812_800)
        XCTAssertTrue(store.save(crash(1), kind: .diagnostics, begin: day, end: day.addingTimeInterval(60)))
        XCTAssertTrue(store.save(crash(2), kind: .diagnostics, begin: day.addingTimeInterval(120), end: day.addingTimeInterval(180)))
        let names = store.entries(.diagnostics).map(\.url.lastPathComponent)
        let reports = MetricKitReports(store: store)

        // Offline: the first fails, nothing is marked, the second waits.
        let recorder = Recorder()
        recorder.accept = false
        reports.sendDiagnostics { name, _ in recorder.record(name) }
        waitFor { recorder.sent.count == 1 }
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(recorder.sent, [names[0]])
        XCTAssertEqual(store.sentDiagnosticNames(), [])

        recorder.accept = true
        reports.sendDiagnostics { name, _ in recorder.record(name) }
        waitFor { store.sentDiagnosticNames().count == 2 }
        XCTAssertEqual(store.sentDiagnosticNames(), Set(names))
        XCTAssertEqual(recorder.sent, [names[0], names[0], names[1]])

        // Nothing new: nothing is sent again.
        reports.sendDiagnostics { name, _ in recorder.record(name) }
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(recorder.sent.count, 3)
        // The sent list is not a report.
        XCTAssertEqual(store.entries(.diagnostics).count, 2)
    }

    func testTheBodyCarriesThePayloadAsWritten() throws {
        let body = try XCTUnwrap(LAADeviceReportUpload.body(name: "diagnostics-1-2-abc.json", json: crash(7), appVersion: "1.0 (1)"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(object["kind"] as? String, "diagnostics")
        XCTAssertEqual(object["name"] as? String, "diagnostics-1-2-abc.json")
        XCTAssertEqual(object["appVersion"] as? String, "1.0 (1)")
        let payload = try XCTUnwrap(object["payload"] as? [String: Any])
        XCTAssertNotNil(payload["crashDiagnostics"])
        XCTAssertNil(LAADeviceReportUpload.body(name: "x.json", json: Data("[1]".utf8)))
        let metrics = try XCTUnwrap(LAADeviceReportUpload.body(name: "metrics-1-2-abc.json", json: crash(8), appVersion: "1.0 (1)"))
        XCTAssertEqual((try JSONSerialization.jsonObject(with: metrics) as? [String: Any])?["kind"] as? String, "metrics")
    }

    func testTurnMetricsProfileLabelRecognizesAllSeatedStaffAndHashesUnknown() {
        XCTAssertEqual(TurnMetrics.profileLabel("default"), "default")
        XCTAssertEqual(TurnMetrics.profileLabel("  Default "), "default")
        for staff in LAAStaff.allCases {
            let profile = "laa-\(staff.rawValue)"
            XCTAssertEqual(TurnMetrics.profileLabel(profile), profile)
            XCTAssertEqual(TurnMetrics.profileLabel(profile.uppercased()), profile)
        }
        XCTAssertEqual(TurnMetrics.profileLabel("laa-monet-uncensored"), "laa-monet-uncensored")
        XCTAssertEqual(TurnMetrics.profileLabel("laa-lavandula"), "laa-lavandula")
        let unknown = TurnMetrics.profileLabel("private-user-profile")
        XCTAssertEqual(unknown, TurnMetrics.opaque("private-user-profile"))
        XCTAssertNotEqual(unknown, "private-user-profile")
    }

    @MainActor
    func testConnectionRingPersistsIntervalSkipsEmptyAndUnchangedAndRetriesFailure() {
        let suite = "LAADeviceReportUploadTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return XCTFail("defaults") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ring-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let ring = ConnectionDiagnosticsRing(directory: dir)
        let recorder = Recorder()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // Empty ring does not upload and does not block immediate upload once an event arrives.
        LAADeviceReportUpload.sendConnectionRing(now: t0, defaults: defaults, ring: ring, sender: { name, _ in recorder.record(name) }, allowInTests: true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(recorder.sent.count, 0)
        XCTAssertNil(defaults.object(forKey: LAADeviceReportUpload.ringNextAttemptKey))

        let recorded = expectation(description: "ring event")
        ring.record(step: "ticket", at: t0) { recorded.fulfill() }
        wait(for: [recorded], timeout: 2)

        // Failed upload backs off for ringRetryInterval (300 s).
        recorder.accept = false
        LAADeviceReportUpload.sendConnectionRing(now: t0.addingTimeInterval(1), defaults: defaults, ring: ring, sender: { name, _ in recorder.record(name) }, allowInTests: true)
        waitFor { recorder.sent.count == 1 }
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        LAADeviceReportUpload.sendConnectionRing(now: t0.addingTimeInterval(100), defaults: defaults, ring: ring, sender: { name, _ in recorder.record(name) }, allowInTests: true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(recorder.sent.count, 1)

        // Retry after 300 s succeeds and persists 6 h cooldown + digest.
        recorder.accept = true
        LAADeviceReportUpload.sendConnectionRing(now: t0.addingTimeInterval(302), defaults: defaults, ring: ring, sender: { name, _ in recorder.record(name) }, allowInTests: true)
        waitFor { recorder.sent.count == 2 }
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))

        // Inside 6 h (even after a simulated restart reusing defaults): suppressed.
        LAADeviceReportUpload.sendConnectionRing(now: t0.addingTimeInterval(302 + 3600), defaults: defaults, ring: ring, sender: { name, _ in recorder.record(name) }, allowInTests: true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(recorder.sent.count, 2)

        // After 6 h with identical ring contents: digest matches, skipped.
        let tAfter6h = t0.addingTimeInterval(302 + LAADeviceReportUpload.ringInterval + 1)
        LAADeviceReportUpload.sendConnectionRing(now: tAfter6h, defaults: defaults, ring: ring, sender: { name, _ in recorder.record(name) }, allowInTests: true)
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(recorder.sent.count, 2)

        // After a new event + 6 h: uploads once.
        let recorded2 = expectation(description: "ring event 2")
        ring.record(step: "socket_open", at: tAfter6h) { recorded2.fulfill() }
        wait(for: [recorded2], timeout: 2)
        LAADeviceReportUpload.sendConnectionRing(now: tAfter6h.addingTimeInterval(LAADeviceReportUpload.ringInterval + 2), defaults: defaults, ring: ring, sender: { name, _ in recorder.record(name) }, allowInTests: true)
        waitFor { recorder.sent.count == 3 }
        XCTAssertEqual(recorder.sent.count, 3)
    }

    func testChatTurnMetricsPersistsCooldownDeduplicatesAndRetriesAcrossRestart() async throws {
        final class Clock: @unchecked Sendable {
            private let lock = NSLock()
            private var value: TimeInterval
            init(_ value: TimeInterval) { self.value = value }
            var now: Date { lock.lock(); defer { lock.unlock() }; return Date(timeIntervalSince1970: value) }
            func advance(_ seconds: TimeInterval) { lock.lock(); value += seconds; lock.unlock() }
        }
        final class BatchSink: @unchecked Sendable {
            private let lock = NSLock()
            var accept = true
            var batches: [[String]] = []
            func receive(_ data: Data) -> Bool {
                lock.lock(); defer { lock.unlock() }
                let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
                let turns = obj["turns"] as? [[String: Any]] ?? []
                batches.append(turns.compactMap { $0["turn_id"] as? String })
                return accept
            }
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("turns-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let clock = Clock(1_800_000_000)
        let sink = BatchSink()
        func makeStore() -> ChatTurnMetricsStore {
            ChatTurnMetricsStore(
                directory: dir,
                upload: true,
                uploadInterval: 6 * 3600,
                retryInterval: 60,
                now: { clock.now },
                sender: { _, data in sink.receive(data) },
                allowInTests: true
            )
        }
        func makeTurn(_ id: UUID) -> TurnMetrics {
            TurnMetrics(turn_id: id, conversation_id: "conv", profile: TurnMetrics.profileLabel("laa-cto"),
                        model: "m", effort: "high", client: .init(t_submit: 1))
        }

        let t1 = UUID()
        let t2 = UUID()
        let t3 = UUID()
        sink.accept = false
        let store1 = makeStore()
        await store1.append(makeTurn(t1))
        XCTAssertEqual(sink.batches, [[t1.uuidString]])

        // Retry blocked before 60 s across simulated restart.
        clock.advance(30)
        let store2 = makeStore()
        await store2.append(makeTurn(t2))
        XCTAssertEqual(sink.batches.count, 1)

        // Retry after 60 s succeeds and carries both t1 and t2.
        clock.advance(35)
        sink.accept = true
        await store2.uploadPendingIfDue()
        XCTAssertEqual(sink.batches.count, 2)
        XCTAssertEqual(sink.batches[1], [t1.uuidString, t2.uuidString])

        // Restart inside 6 h cooldown: t3 is appended locally but NOT uploaded yet.
        clock.advance(120)
        let store3 = makeStore()
        await store3.append(makeTurn(t3))
        // Duplicate t3 line appended should never be emitted twice.
        await store3.append(makeTurn(t3))
        XCTAssertEqual(sink.batches.count, 2)

        // After 6 h: ONLY new unique t3 is uploaded (no cumulative replay of t1/t2).
        clock.advance(6 * 3600)
        await store3.uploadPendingIfDue()
        XCTAssertEqual(sink.batches.count, 3)
        XCTAssertEqual(sink.batches[2], [t3.uuidString])

        // Subsequent window with zero new turns: zero uploads.
        clock.advance(6 * 3600 + 10)
        await store3.uploadPendingIfDue()
        XCTAssertEqual(sink.batches.count, 3)
    }
}
#endif
