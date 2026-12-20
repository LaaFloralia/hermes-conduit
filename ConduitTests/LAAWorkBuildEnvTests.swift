#if LAA_BUILD
import Foundation
import XCTest
@testable import Conduit

private final class BuildEnvPollTestProtocol: URLProtocol {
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

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.paths.append("\(request.httpMethod ?? "GET") \(request.url?.path ?? "")")
        Self.ifNoneMatchValues.append(request.value(forHTTPHeaderField: "If-None-Match"))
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
final class LAAWorkBuildEnvTests: XCTestCase {
    private func makeBridge(deviceID: String = "dev-build-a", replies: [BuildEnvPollTestProtocol.Reply]) -> LAABridgeSession {
        BuildEnvPollTestProtocol.replies = replies
        BuildEnvPollTestProtocol.ifNoneMatchValues = []
        BuildEnvPollTestProtocol.paths = []
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BuildEnvPollTestProtocol.self]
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
        schema: String = "laa.build-env.v1",
        xccState: String = "idle",
        grokState: String = "idle",
        remainingMinutes: Double = 272.29
    ) -> Data {
        let json = """
        {
          "data": {
            "schema": "\(schema)",
            "observedAt": "2026-12-20T08:00:00.000Z",
            "parallelPolicy": {
              "releaseLane": "xcode_cloud",
              "simAndPublicDevLane": "grok_mac_vm",
              "privateDevLane": "mac_mini",
              "xcodeCloudReleaseOnlyDefault": true
            },
            "xcodeCloud": {
              "state": "\(xccState)",
              "reason": null,
              "sourceStatus": "ok",
              "parallelSupported": true,
              "releaseAvailable": true,
              "nonReleasePolicy": "release_only_default",
              "runningCount": 0,
              "queuedCount": 0,
              "stuckCount": 0,
              "activeRuns": [],
              "lastRun": { "app": "hortensia", "kind": "testflight", "status": "SUCCEEDED", "finishedAt": "2026-12-20T07:50:00.000Z" },
              "budget": {
                "freeMinutes": 1500,
                "measuredMinutes": 1227.71,
                "releaseMinutes": 662.8,
                "nonReleaseMinutes": 564.91,
                "remainingFreeMinutes": \(remainingMinutes),
                "effectiveRemainingFreeMinutes": \(remainingMinutes),
                "releaseReserveMinutes": 300,
                "captureReserveMinutes": 450,
                "fallbackThresholdMinutes": 60,
                "releaseOnlyDefault": true
              },
              "updatedAt": "2026-12-20T07:55:00.000Z"
            },
            "grokMacVm": {
              "state": "\(grokState)",
              "reason": null,
              "sourceStatus": "ok",
              "parallelSupported": true,
              "publicReposOnly": true,
              "githubAppAuthorized": false,
              "activeCount": 0,
              "activeJobs": [],
              "totalReceipts": 1,
              "lastReceipt": { "app": "public-fixture", "kind": "public-fixture", "status": "SUCCEEDED", "recordedAt": "2026-12-20T04:30:39.000Z" },
              "poolUsedPct": 1,
              "updatedAt": "2026-12-20T04:30:39.000Z"
            },
            "macMini": {
              "state": "idle",
              "reason": null,
              "sourceStatus": "ok",
              "holder": null
            }
          },
          "requestId": "req_build_1"
        }
        """
        return Data(json.utf8)
    }

    func testConditionalPolling304AndFailureRecovery() async {
        let v1 = envelopeJSON(xccState: "idle", grokState: "idle")
        let v2 = envelopeJSON(xccState: "brand_new_state", grokState: "running")
        let bridge = makeBridge(replies: [
            .init(status: 200, headers: ["ETag": #"W/"env-1""#], body: v1),
            .init(status: 304, headers: ["ETag": #"W/"env-1""#]),
            .init(status: 503),
            .init(status: 200, headers: ["ETag": #"W/"env-2""#], body: v2),
            .init(status: 404),
            .init(error: URLError(.timedOut)),
        ])

        var state = LAAWorkBuildEnvPollState()
        state.syncPairing(status: .paired, deviceID: "dev-build-a")
        state.apply(await LAAWorkBuildEnvPoll.fetch(bridge, ifNoneMatch: state.requestETag))
        XCTAssertEqual(state.snapshot?.xcodeCloud.state, .idle)
        XCTAssertEqual(state.requestETag, #"W/"env-1""#)

        let before304 = state
        state.apply(await LAAWorkBuildEnvPoll.fetch(bridge, ifNoneMatch: state.requestETag))
        XCTAssertEqual(state, before304)

        state.apply(await LAAWorkBuildEnvPoll.fetch(bridge, ifNoneMatch: state.requestETag))
        XCTAssertNil(state.snapshot)
        XCTAssertEqual(state.failure, .unreachable)
        XCTAssertEqual(LAAWorkBuildEnvPresentation.display(laneID: .xcodeCloud, poll: state).statusLabel, "Unavailable")

        // Unknown future state fails closed to .unknown -> Unavailable, never Idle.
        state.apply(await LAAWorkBuildEnvPoll.fetch(bridge, ifNoneMatch: state.requestETag))
        XCTAssertEqual(state.snapshot?.xcodeCloud.state, .unknown)
        XCTAssertEqual(LAAWorkBuildEnvPresentation.display(laneID: .xcodeCloud, poll: state).statusLabel, "Unavailable")
        XCTAssertEqual(LAAWorkBuildEnvPresentation.display(laneID: .grokMacVm, poll: state).statusLabel, "Running")

        state.apply(await LAAWorkBuildEnvPoll.fetch(bridge, ifNoneMatch: state.requestETag))
        XCTAssertEqual(state.failure, .unsupported)
        XCTAssertEqual(LAAWorkBuildEnvPoll.nextDelaySeconds(after: state.failure), LAAWorkBuildEnvPoll.slowBackoffIntervalSeconds)

        state.apply(await LAAWorkBuildEnvPoll.fetch(bridge, ifNoneMatch: state.requestETag))
        XCTAssertEqual(state.failure, .unreachable)
        XCTAssertEqual(BuildEnvPollTestProtocol.paths, Array(repeating: "GET /v1/sessions/build-env", count: 6))
    }

    func testFixtureProjectionsForIdleParallelAndUnavailable() {
        let now = ISO8601DateFormatter().date(from: "2026-12-20T08:00:00Z")!

        var poll = LAAWorkBuildEnvPollState()
        poll.apply(.updated(LAAWorkBuildEnvFixture.snapshot(named: "idle", now: now)!, etag: nil))
        let idleXcc = LAAWorkBuildEnvPresentation.display(laneID: .xcodeCloud, poll: poll)
        let idleGrok = LAAWorkBuildEnvPresentation.display(laneID: .grokMacVm, poll: poll)
        XCTAssertEqual(idleXcc.statusLabel, "Idle")
        XCTAssertTrue(idleXcc.compactSubtitle.contains("残4.5h"))
        XCTAssertTrue(idleXcc.compactSubtitle.contains("リリース専用"))
        XCTAssertEqual(idleGrok.statusLabel, "Idle")
        XCTAssertTrue(idleGrok.compactSubtitle.contains("並列可"))

        poll.apply(.updated(LAAWorkBuildEnvFixture.snapshot(named: "parallel-running", now: now)!, etag: nil))
        let runXcc = LAAWorkBuildEnvPresentation.display(laneID: .xcodeCloud, poll: poll)
        let runGrok = LAAWorkBuildEnvPresentation.display(laneID: .grokMacVm, poll: poll)
        XCTAssertEqual(runXcc.statusLabel, "Running")
        XCTAssertTrue(runXcc.compactSubtitle.contains("hortensia"))
        XCTAssertTrue(runXcc.compactSubtitle.contains("待1"))
        XCTAssertEqual(runGrok.statusLabel, "Running")
        XCTAssertTrue(runGrok.compactSubtitle.contains("+1"))

        poll.apply(.updated(LAAWorkBuildEnvFixture.snapshot(named: "unavailable", now: now)!, etag: nil))
        let unavailXcc = LAAWorkBuildEnvPresentation.display(laneID: .xcodeCloud, poll: poll)
        let cappedGrok = LAAWorkBuildEnvPresentation.display(laneID: .grokMacVm, poll: poll)
        XCTAssertEqual(unavailXcc.statusLabel, "Unavailable")
        XCTAssertNotEqual(unavailXcc.statusLabel, "Idle")
        XCTAssertEqual(cappedGrok.statusLabel, "Capped")
    }
}
#endif
