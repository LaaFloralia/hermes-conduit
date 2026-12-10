//
//  ConnectionTimelineTests.swift
//  ConduitTests
//
//  The Gateway Diagnostics launch timeline (#417). Extensions of existing
//  classes, so the CI planner gains no new class to schedule.
//

import XCTest
@testable import Conduit

extension ConnectionFailureTests {
    func testTimelinePersistenceOverwritesOneBoundedRedactedSnapshot() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let saved = expectation(description: "snapshots written")
        var first = ConnectionTimeline(trigger: "cold launch")
        first.record("Connecting")
        first.persist(to: directory, route: "offline")
        var last = ConnectionTimeline(trigger: "reconnect")
        last.record("Ticket", error: DashboardTicketBridgeError.http(status: 503, detail: "secret.example token"))
        last.record(String(repeating: "x", count: 30_000))
        last.persist(to: directory, route: "metered", completion: { saved.fulfill() })
        await fulfillment(of: [saved], timeout: 10)
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(files, ["latest.txt"])
        let data = try Data(contentsOf: directory.appendingPathComponent("latest.txt"))
        XCTAssertLessThanOrEqual(data.count, 16_384)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("Path: metered"))
        XCTAssertTrue(text.contains("reconnect"))
        XCTAssertTrue(text.contains("HTTP 503"))
        XCTAssertFalse(text.contains("secret.example"))
        XCTAssertFalse(text.contains("cold launch"))
    }

    func testTimelineRecordsStepDurationsAndOffsets() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var timeline = ConnectionTimeline(trigger: "cold launch, password sign-in", startedAt: start)
        timeline.record("Connecting", at: start.addingTimeInterval(0.1))
        timeline.record(
            "Socket open",
            since: start.addingTimeInterval(0.1),
            at: start.addingTimeInterval(0.6)
        )

        XCTAssertEqual(timeline.events.map(\.label), ["Connecting", "Socket open (0.50 s)"])
        XCTAssertEqual(timeline.events.count, 2)
        XCTAssertEqual(timeline.events.first?.offset ?? -1, 0.1, accuracy: 0.001)
        XCTAssertEqual(timeline.events.last?.offset ?? -1, 0.6, accuracy: 0.001)
        XCTAssertEqual(
            timeline.report,
            """
            \(LAAProductBrand.appName) connection timeline: cold launch, password sign-in
            +0.10 s   Connecting
            +0.60 s   Socket open (0.50 s)
            """
        )
    }

    func testTimelineFailureNamesTheKindNeverTheServerText() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var timeline = ConnectionTimeline(trigger: "reconnect", startedAt: start)
        timeline.record(
            "Chat history",
            since: start,
            error: DashboardTicketBridgeError.http(status: 503, detail: "upstream secret.example.ts.net down"),
            at: start.addingTimeInterval(1.25)
        )
        timeline.record(
            "Socket open",
            since: start,
            error: HermesError.timeout("WebSocket connection"),
            at: start.addingTimeInterval(15)
        )

        XCTAssertEqual(timeline.events.map(\.label), [
            "Chat history failed after 1.25 s: HTTP 503",
            "Socket open failed after 15.00 s: timed out"
        ])
        XCTAssertFalse(timeline.report.contains("secret"), "Server text and hosts must never reach a pasteable report")
    }

    func testTimelineSummariesCoverBridgeAndGatewayErrors() {
        XCTAssertEqual(ConnectionTimeline.summary(of: DashboardTicketBridgeError.notReady), "dashboard page not ready")
        XCTAssertEqual(ConnectionTimeline.summary(of: DashboardTicketBridgeError.signInRequired), "sign-in required")
        XCTAssertEqual(ConnectionTimeline.summary(of: RpcError(code: 4007, message: "session not found")), "gateway error 4007")
        XCTAssertEqual(ConnectionTimeline.summary(of: URLError(.timedOut)), "network error \(URLError.Code.timedOut.rawValue)")
        XCTAssertEqual(ConnectionTimeline.summary(of: CancellationError()), "cancelled")
    }

    func testTimelineStopsRecordingAfterItsWindow() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var timeline = ConnectionTimeline(trigger: "back in the app", startedAt: start)
        timeline.record("Connection check", at: start.addingTimeInterval(1))
        timeline.record(
            "Chat list, 40 rows",
            at: start.addingTimeInterval(ConnectionTimeline.recordingWindow + 1)
        )
        timeline.record(
            "Chat list, 41 rows",
            at: start.addingTimeInterval(ConnectionTimeline.recordingWindow + 3_600)
        )

        XCTAssertEqual(timeline.events.map(\.label), ["Connection check"])
        XCTAssertEqual(timeline.droppedEvents, 0, "Ordinary use after the window must not grow a count")
        XCTAssertTrue(timeline.stepsAfterWindow)
        XCTAssertTrue(timeline.report.hasSuffix("(recording stopped 120 s after the start)"))
        XCTAssertFalse(timeline.isRecording(at: start.addingTimeInterval(ConnectionTimeline.recordingWindow + 1)))
    }

    func testTimelineCapsItsEvents() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var timeline = ConnectionTimeline(trigger: "reconnect", startedAt: start)
        for index in 0..<(ConnectionTimeline.maximumEvents + 5) {
            timeline.record("Step \(index)", at: start.addingTimeInterval(Double(index) / 100))
        }

        XCTAssertEqual(timeline.events.count, ConnectionTimeline.maximumEvents)
        XCTAssertEqual(timeline.droppedEvents, 5)
        XCTAssertTrue(timeline.report.hasSuffix("(5 more steps not recorded)"))
        XCTAssertFalse(timeline.stepsAfterWindow)

        var oneOver = ConnectionTimeline(trigger: "reconnect", startedAt: start)
        for index in 0...ConnectionTimeline.maximumEvents {
            oneOver.record("Step \(index)", at: start.addingTimeInterval(Double(index) / 100))
        }
        XCTAssertTrue(oneOver.report.hasSuffix("(1 more step not recorded)"))
    }
}

extension DashboardTicketBridgeTests {
    func testBridgeReportsAnEndedPageProcessToTheTimeline() {
        let bridge = DashboardTicketBridge(baseURL: "https://example.com")
        var events: [String] = []
        bridge.onPageEvent = { events.append($0) }

        bridge.webViewWebContentProcessDidTerminate(bridge.webView)

        XCTAssertEqual(events, ["Dashboard page process ended"])
        bridge.invalidate()
    }
}

extension ConnectionFailureTests {
    /// fnd_2baf75665c790c92: the WS ring keeps the last 64 transport steps
    /// across instances (a relaunch), host-free and body-free.
    func testConnectionDiagnosticsRingIsBoundedPersistentAndHostFree() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ring = ConnectionDiagnosticsRing(directory: directory)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        ring.note(label: "Ticket", since: start, error: nil, path: "metered", lowPower: false,
                  at: start.addingTimeInterval(0.42))
        ring.note(label: "Chat list", since: nil, error: nil, path: "metered", lowPower: false)
        ring.note(label: "Socket open", since: start, error: HermesError.timeout("secret.example ticket=abc"),
                  path: "unmetered", lowPower: true, at: start.addingTimeInterval(8.5))
        ring.record(step: "socket_receive_failed", error: URLError(.networkConnectionLost), close: 1006)
        for index in 0..<70 { ring.record(step: "reconnect", close: index) }
        let rows = ring.snapshot()
        XCTAssertEqual(rows.count, ConnectionDiagnosticsRing.capacity)
        XCTAssertEqual(rows.last?.close, 69, "the newest step is kept, the oldest dropped")
        XCTAssertFalse(rows.contains { $0.step == "Chat list" || $0.step == "chat_list" }, "non-transport steps stay out")

        let reread = ConnectionDiagnosticsRing(directory: directory).snapshot()
        XCTAssertEqual(reread, rows, "a new instance (a relaunch) reads the same ring from disk")

        let early = ConnectionDiagnosticsRing(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        early.note(label: "Ticket", since: start, error: nil, path: "metered", lowPower: false, at: start.addingTimeInterval(0.42))
        early.note(label: "Socket open", since: start, error: HermesError.timeout("secret.example ticket=abc"),
                   path: "unmetered", lowPower: true, at: start.addingTimeInterval(8.5))
        let pair = early.snapshot()
        XCTAssertEqual(pair.map(\.step), ["ticket", "socket_open"])
        XCTAssertEqual(pair[0].ms, 420)
        XCTAssertTrue(pair[0].ok)
        XCTAssertEqual(pair[1].ms, 8500)
        XCTAssertEqual(pair[1].error, "timed out")
        XCTAssertEqual(pair[1].lowPower, true)
        let body = try XCTUnwrap(early.uploadBody())
        let text = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(text.contains("\"schema\":1"))
        XCTAssertFalse(text.contains("secret.example"))
        XCTAssertFalse(text.contains("ticket="))
    }
}
