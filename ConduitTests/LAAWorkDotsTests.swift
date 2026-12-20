#if LAA_BUILD
import Foundation
import LAAKit
import SwiftUI
import XCTest
@testable import Conduit

private final class DotsPollTestProtocol: URLProtocol {
    struct Reply {
        let status: Int
        let headers: [String: String]
        let body: Data
        let error: Error?

        init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
            self.status = status
            self.headers = headers
            self.body = body
            self.error = nil
        }

        init(error: Error) {
            self.status = 0
            self.headers = [:]
            self.body = Data()
            self.error = error
        }
    }

    nonisolated(unsafe) static var replies: [Reply] = []
    nonisolated(unsafe) static var ifNoneMatchValues: [String?] = []
    nonisolated(unsafe) static var paths: [String] = []
    nonisolated(unsafe) static var timeouts: [TimeInterval] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.paths.append("\(request.httpMethod ?? "GET") \(request.url?.path ?? "")")
        Self.ifNoneMatchValues.append(request.value(forHTTPHeaderField: "If-None-Match"))
        Self.timeouts.append(request.timeoutInterval)
        let reply = Self.replies.isEmpty ? Reply(status: 503) : Self.replies.removeFirst()
        if let error = reply.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        var headers = reply.headers
        if headers["Content-Type"] == nil { headers["Content-Type"] = "application/json" }
        if let url = request.url,
           let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil, headerFields: headers) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
final class LAAWorkDotsTests: XCTestCase {
    private func makeBridge(deviceID: String = "dev-dots-a", replies: [DotsPollTestProtocol.Reply]) -> LAABridgeSession {
        DotsPollTestProtocol.replies = replies
        DotsPollTestProtocol.ifNoneMatchValues = []
        DotsPollTestProtocol.paths = []
        DotsPollTestProtocol.timeouts = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DotsPollTestProtocol.self]
        let credentials = LAABridgeCredentials(
            baseURL: URL(string: "http://127.0.0.1:9")!,
            deviceID: deviceID,
            token: "fixture-token"
        )
        return LAABridgeSession(
            client: LAABridgeClient(session: URLSession(configuration: config)),
            readCredentials: { credentials }
        )
    }

    private func envelopeJSON(
        schema: String = "laa.dots-activity.v1",
        proState: String = "running",
        plusState: String = "idle",
        proUpdatedAt: String? = "2026-12-18T01:00:00.000Z",
        plusUpdatedAt: String? = "2026-12-18T01:00:00.000Z"
    ) -> Data {
        let proStamp = proUpdatedAt.map { #""\#($0)""# } ?? "null"
        let plusStamp = plusUpdatedAt.map { #""\#($0)""# } ?? "null"
        let json = """
        {
          "data": {
            "schema": "\(schema)",
            "observedAt": "2026-12-18T01:00:05.000Z",
            "freshWindowMs": { "pro": 420000, "plus": 600000 },
            "seats": [
              {
                "seat": "pro",
                "name": "Dots1",
                "state": "\(proState)",
                "lastKnownState": null,
                "reason": null,
                "workKind": "session",
                "evidence": "linked_session",
                "submissionUncertain": false,
                "startedAt": "2026-12-18T00:59:00.000Z",
                "subagents": 6,
                "waveId": "dots-auto-1",
                "caller": { "kind": "employee", "profile": "laa-cto", "name": "Ada", "verified": true },
                "target": {
                  "session": { "id": "ses_1111111111111111", "ref": "S1", "title": "Hortensia｜Dots表示", "verified": true },
                  "project": { "id": "prj_111111111111", "ref": "P1", "name": "Hortensia" },
                  "requirementId": null,
                  "routine": null
                },
                "queue": { "status": "ok", "pending": 3, "blocked": 0, "adviserPending": null },
                "source": { "status": "ok", "stale": false, "updatedAt": \(proStamp), "lastTickAt": \(proStamp), "staleAfterMs": 420000 }
              },
              {
                "seat": "plus",
                "name": "Dots2",
                "state": "\(plusState)",
                "lastKnownState": null,
                "reason": null,
                "workKind": null,
                "evidence": "none",
                "submissionUncertain": false,
                "startedAt": null,
                "subagents": null,
                "waveId": null,
                "caller": { "kind": "unassigned", "profile": null, "name": null, "verified": true },
                "target": { "session": null, "project": null, "requirementId": null, "routine": null },
                "queue": { "status": "ok", "pending": 0, "blocked": 0, "adviserPending": 0 },
                "source": { "status": "ok", "stale": false, "updatedAt": \(plusStamp), "lastTickAt": \(plusStamp), "staleAfterMs": 600000 }
              }
            ]
          },
          "requestId": "req_dots_1"
        }
        """
        return Data(json.utf8)
    }

    func testConditionalPollingPreserves304AndHandlesUnreachablePermissionDenialCorruptAndRecovery() async {
        let v1 = envelopeJSON(proState: "running", plusState: "idle")
        let v2 = envelopeJSON(proState: "stale", plusState: "running")
        let wrongSchema = envelopeJSON(schema: "laa.wrong.v99")
        let bridge = makeBridge(replies: [
            .init(status: 200, headers: ["ETag": #"W/"dots-1""#], body: v1),
            .init(status: 304, headers: ["ETag": #"W/"dots-1""#]),
            .init(status: 503),
            .init(status: 200, headers: ["ETag": #"W/"dots-2""#], body: v2),
            .init(status: 403),
            .init(status: 200, headers: ["ETag": #"W/"dots-bad""#], body: wrongSchema),
            .init(status: 404),
            .init(error: URLError(.timedOut)),
            .init(status: 200, headers: ["ETag": #"W/"dots-3""#], body: v1),
        ])

        var state = LAAWorkDotsPollState()
        state.syncPairing(status: .paired, deviceID: "dev-dots-a")
        XCTAssertNil(state.requestETag)

        // Initial 200 populates snapshot, ETag, and lastObservedAt.
        state.apply(await LAAWorkDotsPoll.fetch(bridge, ifNoneMatch: state.requestETag))
        XCTAssertEqual(state.snapshot?.seat(for: .pro).state, .running)
        XCTAssertEqual(state.snapshot?.seat(for: .plus).state, .idle)
        XCTAssertEqual(state.requestETag, #"W/"dots-1""#)
        XCTAssertNil(state.failure)
        XCTAssertEqual(state.lastObservedAt[.pro], "2026-12-18T01:00:00.000Z")

        // Steady-state 304 leaves state bit-for-bit equal (zero SwiftUI write).
        let before304 = state
        state.apply(await LAAWorkDotsPoll.fetch(bridge, ifNoneMatch: state.requestETag))
        XCTAssertEqual(state, before304)

        // 503 clears snapshot and ETag (never displays old idle/running as live) but retains lastObservedAt.
        state.apply(await LAAWorkDotsPoll.fetch(bridge, ifNoneMatch: state.requestETag))
        XCTAssertNil(state.snapshot)
        XCTAssertNil(state.requestETag)
        XCTAssertEqual(state.failure, .unreachable)
        XCTAssertEqual(state.lastObservedAt[.pro], "2026-12-18T01:00:00.000Z")

        let now = ISO8601DateFormatter().date(from: "2026-12-18T01:02:00Z")!
        let unreachablePro = LAAWorkDotsPresentation.display(seatID: .pro, poll: state, now: now)
        XCTAssertEqual(unreachablePro.statusLabel, "Unavailable")
        XCTAssertEqual(unreachablePro.ageLabel, "2分前")

        // Reconnection recovers unconditionally and clears failure.
        state.apply(await LAAWorkDotsPoll.fetch(bridge, ifNoneMatch: state.requestETag))
        XCTAssertEqual(state.snapshot?.seat(for: .pro).state, .stale)
        XCTAssertEqual(state.snapshot?.seat(for: .plus).state, .running)
        XCTAssertNil(state.failure)
        XCTAssertEqual(state.requestETag, #"W/"dots-2""#)

        // 403 permission denial clears cached snapshot and timestamps, slowing backoff.
        state.apply(await LAAWorkDotsPoll.fetch(bridge, ifNoneMatch: state.requestETag))
        XCTAssertEqual(state.failure, .permissionDenied)
        XCTAssertNil(state.snapshot)
        XCTAssertTrue(state.lastObservedAt.isEmpty)
        XCTAssertEqual(LAAWorkDotsPoll.nextDelaySeconds(after: state.failure), LAAWorkDotsPoll.slowBackoffIntervalSeconds)

        // Unexpected schema is rejected as invalidResponse.
        state.apply(await LAAWorkDotsPoll.fetch(bridge, ifNoneMatch: state.requestETag))
        XCTAssertEqual(state.failure, .invalidResponse)
        XCTAssertNil(state.snapshot)

        // 404 older Bridge uses slow backoff without crashing.
        state.apply(await LAAWorkDotsPoll.fetch(bridge, ifNoneMatch: state.requestETag))
        XCTAssertEqual(state.failure, .unsupported)

        // Timeout maps to unreachable with 5 s recovery cadence.
        state.apply(await LAAWorkDotsPoll.fetch(bridge, ifNoneMatch: state.requestETag))
        XCTAssertEqual(state.failure, .unreachable)
        XCTAssertEqual(LAAWorkDotsPoll.nextDelaySeconds(after: state.failure), LAAWorkDotsPoll.healthyIntervalSeconds)

        // Recovery succeeds.
        state.apply(await LAAWorkDotsPoll.fetch(bridge, ifNoneMatch: state.requestETag))
        XCTAssertNil(state.failure)
        XCTAssertEqual(state.snapshot?.seat(for: .pro).state, .running)

        XCTAssertEqual(DotsPollTestProtocol.paths, Array(repeating: "GET /v1/sessions/dots", count: 9))
        XCTAssertEqual(DotsPollTestProtocol.ifNoneMatchValues[0], nil)
        XCTAssertEqual(DotsPollTestProtocol.ifNoneMatchValues[1], #"W/"dots-1""#)
        XCTAssertEqual(DotsPollTestProtocol.ifNoneMatchValues[2], #"W/"dots-1""#)
        XCTAssertEqual(DotsPollTestProtocol.ifNoneMatchValues[3], nil)
        XCTAssertTrue(DotsPollTestProtocol.timeouts.allSatisfy { $0 == LAAWorkDotsPoll.requestTimeoutSeconds })
    }

    func testPairingSwitchAndUnauthorizedStopPollingAndClearState() {
        var state = LAAWorkDotsPollState()
        state.syncPairing(status: .paired, deviceID: "dev-1")
        if let snap = LAAWorkDotsFixture.snapshot(named: "dual-active", now: Date()) {
            state.apply(.updated(snap, etag: #"W/"t1""#))
        }
        XCTAssertNotNil(state.snapshot)

        state.syncPairing(status: .paired, deviceID: "dev-2")
        XCTAssertNil(state.snapshot)
        XCTAssertNil(state.etag)
        XCTAssertEqual(state.deviceID, "dev-2")
        XCTAssertFalse(state.hasResolved)

        state.syncPairing(status: .unauthorized, deviceID: "dev-2")
        XCTAssertEqual(state.failure, .unauthorized)
        XCTAssertNil(LAAWorkDotsPoll.nextDelaySeconds(after: state.failure))

        state.syncPairing(status: .unpaired, deviceID: nil)
        XCTAssertEqual(state.failure, .unpaired)
        let display = LAAWorkDotsPresentation.display(seatID: .plus, poll: state, now: Date())
        XCTAssertEqual(display.statusLabel, "Unavailable")
        XCTAssertNotEqual(display.statusLabel, "Idle")
    }

    func testUnknownStateAndMissingSeatNeverRenderAsIdle() throws {
        let data = envelopeJSON(proState: "brand_new_future_state", plusState: "submission_uncertain")
        struct Env: Decodable { let data: LAAWorkDotsSnapshot }
        let decoded = try JSONDecoder().decode(Env.self, from: data).data
        XCTAssertEqual(decoded.seat(for: .pro).state, .unknown)
        XCTAssertEqual(decoded.seat(for: .plus).state, .submissionUncertain)

        var poll = LAAWorkDotsPollState()
        poll.apply(.updated(decoded, etag: nil))
        let now = ISO8601DateFormatter().date(from: "2026-12-18T01:00:30Z")!
        XCTAssertEqual(LAAWorkDotsPresentation.display(seatID: .pro, poll: poll, now: now).statusLabel, "Unavailable")
        XCTAssertEqual(LAAWorkDotsPresentation.display(seatID: .plus, poll: poll, now: now).statusLabel, "Unconfirmed")

        let partial = LAAWorkDotsSnapshot(schema: LAAWorkDotsSnapshot.expectedSchema, observedAt: nil, freshWindowMs: nil, seats: [])
        XCTAssertEqual(partial.seat(for: .pro).state, .unavailable)
        XCTAssertEqual(partial.seat(for: .plus).state, .unavailable)
    }

    func testFixtureAttributionDisplayAndPollingGating() {
        let now = ISO8601DateFormatter().date(from: "2026-12-18T01:00:00Z")!
        let dual = LAAWorkDotsFixture.snapshot(named: "dual-active", now: now)!
        var poll = LAAWorkDotsPollState()
        poll.apply(.updated(dual, etag: nil))

        let pro = LAAWorkDotsPresentation.display(seatID: .pro, poll: poll, now: now)
        let plus = LAAWorkDotsPresentation.display(seatID: .plus, poll: poll, now: now)
        XCTAssertEqual(pro.seatName, "Dots1")
        XCTAssertEqual(pro.statusLabel, "Running")
        XCTAssertEqual(pro.compactStatusLabel, "稼働")
        XCTAssertEqual(pro.callerLabel, "Ada")
        XCTAssertTrue(pro.subtitle.contains("Ada"))
        XCTAssertTrue(pro.subtitle.contains("S1"))
        XCTAssertTrue(pro.compactSubtitle.contains("Ada"))
        XCTAssertEqual(pro.openableSessionID, "ses_1111111111111111")

        XCTAssertEqual(plus.seatName, "Dots2")
        XCTAssertEqual(plus.statusLabel, "Running")
        XCTAssertEqual(plus.compactStatusLabel, "稼働")
        XCTAssertTrue(plus.subtitle.contains("Adviser"))
        XCTAssertTrue(plus.subtitle.contains("S2"))
        XCTAssertTrue(plus.compactSubtitle.contains("Adv"))

        // Legacy Bridge names normalize cleanly to Dots1 / Dots2.
        XCTAssertEqual(LAAWorkDotsPresentation.displaySeatName(raw: "Monet", seatID: .pro), "Dots1")
        XCTAssertEqual(LAAWorkDotsPresentation.displaySeatName(raw: "Monet Plus", seatID: .plus), "Dots2")
        XCTAssertEqual(LAAWorkDotsPresentation.displaySeatName(raw: "Monetプラス", seatID: .plus), "Dots2")
        XCTAssertEqual(LAAWorkDotsPresentation.displaySeatName(raw: "Custom", seatID: .pro), "Custom")

        // Initial loading state before first response is Checking, never Idle.
        var initial = LAAWorkDotsPollState()
        initial.syncPairing(status: .paired, deviceID: "dev-1")
        XCTAssertEqual(LAAWorkDotsPresentation.display(seatID: .pro, poll: initial, now: now).statusLabel, "Checking…")

        // Mixed states: submission uncertain + stale.
        let mixed = LAAWorkDotsFixture.snapshot(named: "mixed-states", now: now)!
        poll.apply(.updated(mixed, etag: nil))
        let mixedPro = LAAWorkDotsPresentation.display(seatID: .pro, poll: poll, now: now)
        let mixedPlus = LAAWorkDotsPresentation.display(seatID: .plus, poll: poll, now: now)
        XCTAssertEqual(mixedPro.statusLabel, "Unconfirmed")
        XCTAssertTrue(mixedPro.subtitle.contains("Mail check"))
        XCTAssertFalse(mixedPro.accessibilityValue.lowercased().contains("gmail"))
        XCTAssertEqual(mixedPlus.statusLabel, "Stale")
        XCTAssertEqual(mixedPlus.ageLabel, "12分前")

        // Polling stops whenever hidden, unpaired, or driven by a fixture.
        XCTAssertTrue(LAAWorkDotsPresentation.shouldPoll(paired: true, isVisible: true, hasFixture: false))
        XCTAssertFalse(LAAWorkDotsPresentation.shouldPoll(paired: true, isVisible: false, hasFixture: false))
        XCTAssertFalse(LAAWorkDotsPresentation.shouldPoll(paired: false, isVisible: true, hasFixture: false))
        XCTAssertFalse(LAAWorkDotsPresentation.shouldPoll(paired: true, isVisible: true, hasFixture: true))

        // Age signature stays stable within the same minute and changes on minute rollover.
        let sig1 = LAAWorkDotsPresentation.ageSignature(for: poll, now: now)
        let sig2 = LAAWorkDotsPresentation.ageSignature(for: poll, now: now.addingTimeInterval(5))
        let sig3 = LAAWorkDotsPresentation.ageSignature(for: poll, now: now.addingTimeInterval(120))
        XCTAssertEqual(sig1, sig2)
        XCTAssertNotEqual(sig1, sig3)
    }
}
#endif
