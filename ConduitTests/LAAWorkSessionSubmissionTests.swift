#if LAA_BUILD
import XCTest
@testable import Conduit

@MainActor
final class LAAWorkSessionSubmissionTests: XCTestCase {
    private static let productionCreateJSON = #"""
    {
      "id": "ses_1660cc6c59459e04",
      "name": "テスト",
      "nameSource": "default",
      "requestId": "efb6efc4-1396-4f53-b5a4-f0682a42dc7e",
      "parentId": null,
      "projectId": "prj_000000000000",
      "workspaceId": "home",
      "cwd": "/Users/laa",
      "profile": "pi-astra-high",
      "mode": "bypass",
      "fast": false,
      "favorite": false,
      "archivedAt": null,
      "worktree": false,
      "instructionVersion": null,
      "instructionHash": null,
      "instructionsApplied": false,
      "requested": { "profile": "pi-astra-high", "provider": "pi", "model": "gpt-6.2-astra", "effort": "high" },
      "observed": { "provider": "pi", "model": "gpt-6.2-astra", "effort": "high" },
      "ownerChanged": null,
      "modelCheck": { "observed": { "provider": "pi", "model": "gpt-6.2-astra", "effort": "high" }, "runtimeVerified": true },
      "modelChange": null,
      "runtimeVerified": true,
      "observedFast": null,
      "harness": "pi",
      "account": null,
      "capabilities": { "effort": true, "fast": false, "model": true, "providerSwitch": true },
      "modelSwitch": null,
      "phase": "running",
      "daemonStatus": "running",
      "version": 2,
      "delegateSessionId": "01a245e8-22c4-8006-8928-31238bc54fc7",
      "resumedFrom": null,
      "resumedTo": null,
      "pending": { "hash": "4f53cda18c2baa0c0354bb5f9a3ecbe5ed12ab4d8e11ba873c2f11161202b945", "count": 0, "kinds": [], "ids": [] },
      "queue": { "count": 0, "failed": 0, "items": [] },
      "recentSentMessageIds": [],
      "result": null,
      "stopRequestedAt": null,
      "createdAt": "2026-12-05T11:12:50.921Z",
      "updatedAt": "2026-12-05T11:12:50.909Z",
      "observedAt": "2026-12-05T11:12:51.029Z",
      "events": { "lastSeq": 3, "oldestSeq": 1, "cursor": "eyJ2IjoxLCJzIjoic2VzXzE2NjBjYzZjNTk0NTllMDQiLCJxIjozLCJ0IjoxNzk2NDY5MTcxMDk2fQ" },
      "ref": "S63"
    }
    """#

    private static let productionSendJSON = #"""
    {
      "id": "ses_2b67f08e4ff18731",
      "name": "テスト送信",
      "nameSource": "agent",
      "requestId": "12693f89-4462-449e-91e9-d83d68b2157f",
      "parentId": null,
      "projectId": "prj_45cfaeb0c038",
      "workspaceId": "home",
      "cwd": "/Users/laa",
      "profile": "neon-xhigh",
      "mode": "bypass",
      "fast": false,
      "favorite": false,
      "archivedAt": null,
      "worktree": false,
      "instructionVersion": 2,
      "instructionHash": "sha256:3ac7c5e87d34e3ef2d6c5a247b4685a0e166fe3b079e92090173d86b1f24aad7",
      "instructionsApplied": true,
      "requested": { "profile": "neon-xhigh", "provider": "antigravity", "model": "gemini-4-neon", "effort": "xhigh" },
      "observed": { "provider": "antigravity", "model": "gemini-4-neon", "effort": "high" },
      "ownerChanged": { "effort": "high" },
      "modelCheck": { "observed": { "provider": "antigravity", "model": "gemini-4-neon", "effort": "high" }, "runtimeVerified": true },
      "modelChange": null,
      "runtimeVerified": true,
      "observedFast": null,
      "harness": "antigravity",
      "account": "ultra",
      "capabilities": { "effort": true, "fast": false, "model": true, "providerSwitch": true },
      "modelSwitch": null,
      "phase": "running",
      "daemonStatus": "idle",
      "version": 6,
      "delegateSessionId": "01a243e3-0325-8e19-92d7-dbaed5f04f07",
      "resumedFrom": null,
      "resumedTo": null,
      "pending": { "hash": "4f53cda18c2baa0c0354bb5f9a3ecbe5ed12ab4d8e11ba873c2f11161202b945", "count": 0, "kinds": [], "ids": [] },
      "queue": { "count": 0, "failed": 0, "items": [] },
      "recentSentMessageIds": ["msg_e1a6de45-174b-416b-a8da-298585f00ef5"],
      "result": null,
      "stopRequestedAt": null,
      "createdAt": "2026-12-05T01:48:00.685Z",
      "updatedAt": "2026-12-05T06:41:03.718Z",
      "observedAt": "2026-12-05T06:41:11.838Z",
      "events": { "lastSeq": 8, "oldestSeq": 1, "cursor": "eyJ2IjoxLCJzIjoic2VzXzJiNjdmMDhlNGZmMTg3MzEiLCJxIjo4LCJ0IjoxNzk2NDUyODcyMDAzfQ" },
      "ref": "S36",
      "queued": false
    }
    """#

    private func makeSession(
        id: String = "ses_1660cc6c59459e04",
        requestId: String = "req-1",
        resumedFrom: String? = nil,
        queued: Bool? = nil,
        queueItems: [LAAWorkSession.Queue.Item]? = nil,
        recentSentMessageIds: [String]? = nil
    ) throws -> LAAWorkSession {
        var session = try JSONDecoder().decode(LAAWorkSession.self, from: Data(Self.productionCreateJSON.utf8))
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(session)) as! [String: Any]
        var copy = encoded
        copy["id"] = id
        copy["requestId"] = requestId
        copy["resumedFrom"] = resumedFrom ?? NSNull()
        copy["queued"] = queued ?? NSNull()
        if let recentSentMessageIds { copy["recentSentMessageIds"] = recentSentMessageIds }
        if let queueItems {
            copy["queue"] = [
                "count": queueItems.count,
                "failed": 0,
                "items": queueItems.map { item -> [String: Any] in
                    var dict: [String: Any] = ["id": item.id]
                    if let status = item.status { dict["status"] = status }
                    if let reason = item.reason { dict["reason"] = reason }
                    return dict
                },
            ]
        }
        session = try JSONDecoder().decode(LAAWorkSession.self, from: JSONSerialization.data(withJSONObject: copy))
        return session
    }

    // MARK: - Active vs Unknown Submission Separation (Root Cause #1)

    func testActiveInFlightLaunchIsExcludedFromUnknownPendingAndRecoversOnRestart() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fileURL = folder.appendingPathComponent("work-drafts.json")
        let store = ComposerDraftStore(capacity: .max, fileURL: fileURL)
        let key = LAAWorkDrafts.key(deviceID: "dev-1", target: "launch-session")
        let body = Data(#"{"requestId":"req-active-1","profile":"pi-astra-high","prompt":"テスト","projectId":"prj_000000000000","mode":"bypass","fast":false}"#.utf8)

        let item = try XCTUnwrap(LAAWorkDrafts.reserve(store, key: key, text: "テスト", body: body,
                                                       idempotency: LAABridgeIdempotencyKey(), independentLaunch: true))
        XCTAssertTrue(LAAWorkDrafts.unknownPendingAll(store, key: key).isEmpty,
                      "Active in-flight launch must never surface as '開始結果を確認できていません'")
        XCTAssertEqual(LAAWorkDrafts.activePendingAll(store, key: key).map(\.id), [item.id])

        store.markSubmissionUnknown(item.id)
        XCTAssertEqual(LAAWorkDrafts.unknownPendingAll(store, key: key).map(\.id), [item.id])
        XCTAssertTrue(LAAWorkDrafts.activePendingAll(store, key: key).isEmpty)

        store.markSubmissionActive(item.id)
        XCTAssertTrue(LAAWorkDrafts.unknownPendingAll(store, key: key).isEmpty)
        XCTAssertEqual(LAAWorkDrafts.activePendingAll(store, key: key).map(\.id), [item.id])

        // App restart clears in-memory activeSubmissions so truly interrupted writes surface as unknown.
        let restarted = ComposerDraftStore(capacity: .max, fileURL: fileURL)
        XCTAssertEqual(LAAWorkDrafts.unknownPendingAll(restarted, key: key).map(\.id), [item.id])
    }

    func testLaunchPicturesAndOriginalBodySurviveRestartAndDraftRestoration() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("launch.json")
        let store = ComposerDraftStore(capacity: .max, fileURL: file)
        let key = LAAWorkDrafts.key(deviceID: "fixture", target: "launch-session")
        let picture = Attachment(id: "one", name: "test", uri: "data:image/jpeg;base64,AQID", mimeType: "image/jpeg", kind: .image)
        let payload = try XCTUnwrap(LAAWorkImagePayload.picture(picture))
        XCTAssertEqual(payload.data, "AQID")
        let body = Data(#"{"requestId":"req-pic","prompt":"picture","images":[{"data":"AQID","mimeType":"image/jpeg"}]}"#.utf8)
        let reserved = try XCTUnwrap(LAAWorkDrafts.reserve(store, key: key, text: "picture", body: body,
            idempotency: LAABridgeIdempotencyKey(), attachments: [picture], independentLaunch: true))
        let restarted = ComposerDraftStore(capacity: .max, fileURL: file)
        let pending = try XCTUnwrap(LAAWorkDrafts.unknownPendingAll(restarted, key: key).first)
        XCTAssertEqual(pending.id, reserved.id)
        XCTAssertEqual(LAAWorkDrafts.request(pending)?.0, body)
        XCTAssertTrue(restarted.finishSubmission(pending.id, restoring: true))
        XCTAssertEqual(restarted.draft(for: key).attachments, [picture])
        XCTAssertTrue(restarted.draft(for: LAAWorkDrafts.key(deviceID: "another", target: "launch-session")).isEmpty)
    }

    func testActiveInFlightFollowUpBlocksDuplicateWhileHidingUnknownBanner() throws {
        let store = ComposerDraftStore(capacity: .max)
        let key = LAAWorkDrafts.key(deviceID: "dev-1", target: "message:ses_1660cc6c59459e04")
        let body = Data(#"{"delivery":"now","message":"追加指示","messageId":"msg_k1"}"#.utf8)

        let item = try XCTUnwrap(LAAWorkDrafts.reserve(store, key: key, text: "追加指示", body: body,
                                                       idempotency: try XCTUnwrap(LAABridgeIdempotencyKey(restoring: "k1"))))
        XCTAssertNotNil(LAAWorkDrafts.pending(store, key: key), "Must still guard against concurrent second send")
        XCTAssertEqual(LAAWorkDrafts.activePending(store, key: key)?.id, item.id)
        XCTAssertNil(LAAWorkDrafts.unknownPending(store, key: key),
                     "Active in-flight follow-up must never flash '送信結果は未確認'")

        store.markSubmissionUnknown(item.id)
        XCTAssertEqual(LAAWorkDrafts.unknownPending(store, key: key)?.id, item.id)
    }

    // MARK: - Raw Response Decoding & Schema Resilience (Root Cause #2)

    func testRawProductionCreateAndSendResponsesDecodeCleanly() throws {
        let created = try JSONDecoder().decode(LAAWorkSession.self, from: Data(Self.productionCreateJSON.utf8))
        XCTAssertEqual(created.id, "ses_1660cc6c59459e04")
        XCTAssertEqual(created.requestId, "efb6efc4-1396-4f53-b5a4-f0682a42dc7e")
        XCTAssertEqual(created.profile, "pi-astra-high")
        XCTAssertEqual(created.ref, "S63")
        XCTAssertEqual(created.events.lastSeq, 3)

        let sent = try JSONDecoder().decode(LAAWorkSession.self, from: Data(Self.productionSendJSON.utf8))
        XCTAssertEqual(sent.id, "ses_2b67f08e4ff18731")
        XCTAssertEqual(sent.queued, false)
        XCTAssertEqual(sent.recentSentMessageIds, ["msg_e1a6de45-174b-416b-a8da-298585f00ef5"])
        XCTAssertTrue(LAAWorkSessionSubmissionCoordinator.isMessageAccepted("msg_e1a6de45-174b-416b-a8da-298585f00ef5", in: sent).accepted)
    }

    func testResilientSessionDecodingSurvivesSchemaDriftOnAuxiliaryFields() throws {
        let drifted = #"""
        {
          "id": "ses_drift0000000001",
          "name": "Schema Drift",
          "requestId": "req-drift-1",
          "workspaceId": "home",
          "profile": "neon-xhigh",
          "phase": "running",
          "createdAt": "2026-12-05T11:12:50.921Z",
          "updatedAt": "2026-12-05T11:12:51.000Z",
          "events": null,
          "requested": { "provider": "antigravity", "model": "gemini-4-neon", "effort": "xhigh", "sources": { "ok": "table", "bad": 42, "nested": true } },
          "modelSwitch": { "phase": "switching", "target": null },
          "pending": { "count": "bad-type", "kinds": ["question", 123, null] },
          "queue": { "count": null, "items": [null, "primitive", { "broken": true }, { "id": "msg_valid", "status": "queued", "reason": "engine_unreachable" }] },
          "recentSentMessageIds": ["msg_ok", 999, null],
          "capabilities": "unexpected-string",
          "observation": 12345
        }
        """#
        let session = try JSONDecoder().decode(LAAWorkSession.self, from: Data(drifted.utf8))
        XCTAssertEqual(session.id, "ses_drift0000000001")
        XCTAssertEqual(session.requestId, "req-drift-1")
        XCTAssertEqual(session.events.lastSeq, 0)
        XCTAssertEqual(session.requested?.sources, ["ok": "table"])
        XCTAssertEqual(session.modelSwitch?.phase, "switching")
        XCTAssertEqual(session.pending?.count, 0)
        XCTAssertEqual(session.pending?.kinds, ["question"])
        XCTAssertEqual(session.queue?.items?.map(\.id), ["msg_valid"])
        XCTAssertEqual(session.queue?.count, 1)
        XCTAssertEqual(session.recentSentMessageIds, ["msg_ok"])
        XCTAssertNil(session.capabilities)
        XCTAssertNil(session.observation)
    }

    func testMissingCoreIDFailsDecodingAndFormatsStructuredDiagnostic() {
        let missingID = Data(#"{"name":"no id","phase":"running"}"#.utf8)
        do {
            _ = try JSONDecoder().decode(LAAWorkSession.self, from: missingID)
            XCTFail("Missing core id must throw DecodingError")
        } catch {
            let summary = LAABridgeClient.describeDecodingError(error)
            XCTAssertEqual(summary, "keyNotFound(id)")
        }
    }

    func testFailureClassificationDistinguishesDecodeTimeoutTransportCancelAndRefusal() {
        let decodeErr = LAABridgeDetailedError(bridgeError: .invalidResponse,
                                               kind: .decodeMismatch(status: 201, requestId: "r1", summary: "keyNotFound(id)"))
        let timeoutErr = LAABridgeDetailedError(bridgeError: .networkUnreachable, kind: .timeout(seconds: 90))
        let dropErr = LAABridgeDetailedError(bridgeError: .networkUnreachable, kind: .connectionLost(code: URLError.networkConnectionLost.rawValue))
        let refusalErr = LAABridgeHTTPError(status: 409, code: "quota_exhausted", message: nil, retryable: false,
                                            details: nil, requestId: nil, currentETag: nil)
        let inFlightErr = LAABridgeHTTPError(status: 409, code: "idempotency_key_in_flight", message: nil, retryable: true,
                                             details: nil, requestId: nil, currentETag: nil)

        XCTAssertEqual(LAAWorkSubmissionFailure.classify(decodeErr),
                       .decodeMismatch(status: 201, requestId: "r1", summary: "keyNotFound(id)"))
        XCTAssertTrue(LAAWorkSubmissionFailure.classify(decodeErr).shouldAutoReconcile)
        XCTAssertTrue(LAAWorkSubmissionFailure.classify(decodeErr).userMessage(for: .create).contains("応答形式"))

        XCTAssertEqual(LAAWorkSubmissionFailure.classify(timeoutErr), .timeout(seconds: 90))
        XCTAssertTrue(LAAWorkSubmissionFailure.classify(timeoutErr).shouldAutoReconcile)
        XCTAssertTrue(LAAWorkSubmissionFailure.classify(timeoutErr).userMessage(for: .create).contains("時間切れ"))

        XCTAssertEqual(LAAWorkSubmissionFailure.classify(dropErr), .connectionLost(code: URLError.networkConnectionLost.rawValue))
        XCTAssertTrue(LAAWorkSubmissionFailure.classify(dropErr).shouldAutoReconcile)
        XCTAssertTrue(LAAWorkSubmissionFailure.classify(dropErr).userMessage(for: .followUp).contains("通信が途中で切れました"))

        XCTAssertEqual(LAAWorkSubmissionFailure.classify(CancellationError()), .cancelled)
        XCTAssertTrue(LAAWorkSubmissionFailure.classify(CancellationError()).shouldAutoReconcile)

        XCTAssertEqual(LAAWorkSubmissionFailure.classify(refusalErr), .definiteRefusal(refusalErr))
        XCTAssertFalse(LAAWorkSubmissionFailure.classify(refusalErr).shouldAutoReconcile)

        XCTAssertEqual(LAAWorkSubmissionFailure.classify(inFlightErr), .serverError(inFlightErr))
        XCTAssertTrue(LAAWorkSubmissionFailure.classify(inFlightErr).shouldAutoReconcile)
    }

    // MARK: - Automatic Idempotent Reconciliation: Session Create

    func testCreatePostAcceptDisconnectAutoReconcilesWithoutDuplicatePost() async throws {
        let store = ComposerDraftStore(capacity: .max)
        let key = LAAWorkDrafts.key(deviceID: "dev-1", target: "launch-session")
        let body = Data(#"{"requestId":"req-create-drop","profile":"pi-astra-high","prompt":"テスト","projectId":"prj_000000000000","mode":"bypass","fast":false}"#.utf8)
        let item = try XCTUnwrap(LAAWorkDrafts.reserve(store, key: key, text: "テスト", body: body,
                                                       idempotency: LAABridgeIdempotencyKey(), independentLaunch: true))
        let createdSession = try makeSession(id: "ses_1660cc6c59459e04", requestId: "req-create-drop")

        var writeCalls = 0
        var lookupCalls = 0
        let transport = LAAWorkSessionSubmissionTransport(
            writeSession: { _, _, _ in
                writeCalls += 1
                throw LAABridgeDetailedError(bridgeError: .networkUnreachable,
                                             kind: .connectionLost(code: URLError.networkConnectionLost.rawValue))
            },
            findByRequestID: { reqID in
                lookupCalls += 1
                XCTAssertEqual(reqID, "req-create-drop")
                // Simulate Bridge finishing persistence on second read-only check.
                return lookupCalls >= 2 ? [createdSession] : []
            },
            readSession: { _ in XCTFail("Unexpected readSession"); throw LAABridgeError.invalidResponse },
            sleep: { _ in }
        )

        let coordinator = LAAWorkSessionSubmissionCoordinator()
        let outcome = await coordinator.submitCreate(item, drafts: store, transport: transport, reconcileDelaysMs: [0, 1, 1])

        guard case .confirmed(let session, let reconciled) = outcome else {
            return XCTFail("Expected reconciled confirmation, got \(outcome)")
        }
        XCTAssertEqual(session.id, createdSession.id)
        XCTAssertTrue(reconciled)
        XCTAssertEqual(writeCalls, 1, "Auto-reconciliation must never fire a duplicate POST")
        XCTAssertEqual(lookupCalls, 2)
        XCTAssertTrue(store.submissions.isEmpty)
        XCTAssertTrue(LAAWorkDrafts.unknownPendingAll(store, key: key).isEmpty)
    }

    func testCreateDefiniteRefusalRestoresDraftAndSkipsReconcile() async throws {
        let store = ComposerDraftStore(capacity: .max)
        let key = LAAWorkDrafts.key(deviceID: "dev-1", target: "launch-session")
        let body = Data(#"{"requestId":"req-refused","profile":"pi-astra-high","prompt":"復元したい文","projectId":"prj_000000000000","mode":"bypass","fast":false}"#.utf8)
        let item = try XCTUnwrap(LAAWorkDrafts.reserve(store, key: key, text: "復元したい文", body: body,
                                                       idempotency: LAABridgeIdempotencyKey(), independentLaunch: true))

        var lookupCalls = 0
        let transport = LAAWorkSessionSubmissionTransport(
            writeSession: { _, _, _ in
                throw LAABridgeHTTPError(status: 409, code: "quota_exhausted", message: nil, retryable: false,
                                         details: nil, requestId: nil, currentETag: nil)
            },
            findByRequestID: { _ in lookupCalls += 1; return [] },
            readSession: { _ in throw LAABridgeError.invalidResponse },
            sleep: { _ in }
        )

        let coordinator = LAAWorkSessionSubmissionCoordinator()
        let outcome = await coordinator.submitCreate(item, drafts: store, transport: transport, reconcileDelaysMs: [0])
        guard case .rejected(let http, _, let restoredDraft) = outcome else {
            return XCTFail("Expected definite rejection, got \(outcome)")
        }
        XCTAssertEqual(http.code, "quota_exhausted")
        XCTAssertTrue(restoredDraft)
        XCTAssertEqual(lookupCalls, 0)
        XCTAssertEqual(store.draft(for: key).text, "復元したい文")
        XCTAssertTrue(store.submissions.isEmpty)
    }

    func testPersistedUnknownLaunchClearsSilentlyWhenConfirmedOnBridge() async throws {
        let store = ComposerDraftStore(capacity: .max)
        let key = LAAWorkDrafts.key(deviceID: "dev-1", target: "launch-session")
        let body = Data(#"{"requestId":"req-persisted-1","profile":"pi-astra-high","prompt":"古い依頼","projectId":"prj_000000000000","mode":"bypass","fast":false}"#.utf8)
        let item = try XCTUnwrap(LAAWorkDrafts.reserve(store, key: key, text: "古い依頼", body: body,
                                                       idempotency: LAABridgeIdempotencyKey(), independentLaunch: true))
        store.markSubmissionUnknown(item.id)
        let createdSession = try makeSession(id: "ses_1660cc6c59459e04", requestId: "req-persisted-1")

        var writeCalls = 0
        let transport = LAAWorkSessionSubmissionTransport(
            writeSession: { _, _, _ in writeCalls += 1; return createdSession },
            findByRequestID: { reqID in reqID == "req-persisted-1" ? [createdSession] : [] },
            readSession: { _ in throw LAABridgeError.invalidResponse },
            sleep: { _ in }
        )

        let coordinator = LAAWorkSessionSubmissionCoordinator()
        let resolved = await coordinator.reconcilePersistedLaunches(key: key, drafts: store, transport: transport)
        XCTAssertEqual(resolved.map(\.id), [createdSession.id])
        XCTAssertEqual(writeCalls, 0)
        XCTAssertTrue(LAAWorkDrafts.unknownPendingAll(store, key: key).isEmpty)
    }

    // MARK: - Stuck "開始結果は未確認" cards (2026-12-07)

    private func reserveLaunch(_ store: ComposerDraftStore, key: ComposerDraftKey, requestId: String,
                               text: String, reservedAt: Date = Date()) throws -> ComposerDraftStore.Submission {
        let body = Data(#"{"requestId":"\#(requestId)","profile":"pi-colab-qwen4-high","prompt":"\#(text)","projectId":"prj_000000000000","mode":"bypass","fast":false}"#.utf8)
        let item = try XCTUnwrap(LAAWorkDrafts.reserve(store, key: key, text: text, body: body,
                                                       idempotency: LAABridgeIdempotencyKey(), now: reservedAt,
                                                       independentLaunch: true))
        store.markSubmissionUnknown(item.id)
        return item
    }

    private func lookupTransport(_ find: @escaping @MainActor (String) async throws -> [LAAWorkSession],
                                 writes: @escaping @MainActor () -> Void = {}) -> LAAWorkSessionSubmissionTransport {
        LAAWorkSessionSubmissionTransport(
            writeSession: { _, _, _ in writes(); throw LAABridgeError.invalidResponse },
            findByRequestID: find,
            readSession: { _ in throw LAABridgeError.invalidResponse },
            sleep: { _ in }
        )
    }

    func testPersistedLaunchVerdictTable() {
        typealias C = LAAWorkSessionSubmissionCoordinator
        XCTAssertEqual(C.persistedLaunchVerdict(.found, canRepeat: true), .finish)
        XCTAssertEqual(C.persistedLaunchVerdict(.found, canRepeat: false), .finish)
        XCTAssertEqual(C.persistedLaunchVerdict(.failed, canRepeat: false), .keep)
        XCTAssertEqual(C.persistedLaunchVerdict(.notFound, canRepeat: true), .keep)
        XCTAssertEqual(C.persistedLaunchVerdict(.notFound, canRepeat: false), .drop)
        XCTAssertEqual(C.persistedLaunchVerdict(nil, canRepeat: false), .drop)
    }

    func testDiscardRemovesOnlyThatUnconfirmedLaunchWithoutSending() throws {
        let store = ComposerDraftStore(capacity: .max)
        let key = LAAWorkDrafts.key(deviceID: "dev-1", target: "launch-session")
        let stuck = try reserveLaunch(store, key: key, requestId: "req-stuck", text: "無検閲でどれくらいできるかのテストです。")
        let other = try reserveLaunch(store, key: key, requestId: "req-other", text: "別の依頼")
        let coordinator = LAAWorkSessionSubmissionCoordinator()
        XCTAssertTrue(coordinator.discardLaunch(stuck, drafts: store))
        XCTAssertEqual(LAAWorkDrafts.unknownPendingAll(store, key: key).map(\.id), [other.id])
        XCTAssertFalse(store.hasDraft(for: key), "discarding does not put the text back into the composer")
        XCTAssertFalse(coordinator.discardLaunch(stuck, drafts: store), "a second discard finds nothing")
    }

    func testDiscardRefusesALaunchStillBeingSent() throws {
        let store = ComposerDraftStore(capacity: .max)
        let key = LAAWorkDrafts.key(deviceID: "dev-1", target: "launch-session")
        let item = try reserveLaunch(store, key: key, requestId: "req-active", text: "送信中")
        store.markSubmissionActive(item.id)
        XCTAssertFalse(LAAWorkSessionSubmissionCoordinator().discardLaunch(item, drafts: store))
        XCTAssertTrue(store.submissions.contains { $0.id == item.id })
    }

    func testSheetOpenClearsALaunchTheBridgeRecordedAndArchived() async throws {
        let store = ComposerDraftStore(capacity: .max)
        let key = LAAWorkDrafts.key(deviceID: "dev-1", target: "launch-session")
        _ = try reserveLaunch(store, key: key, requestId: "req-archived", text: "無検閲でどれくらいできるかのテストです。")
        var archived = try makeSession(id: "ses_e28f0357d04bcf18", requestId: "req-archived")
        var raw = try JSONSerialization.jsonObject(with: JSONEncoder().encode(archived)) as! [String: Any]
        raw["phase"] = "closed"; raw["daemonStatus"] = "closed"; raw["archivedAt"] = "2026-12-07T12:56:19.642Z"
        archived = try JSONDecoder().decode(LAAWorkSession.self, from: JSONSerialization.data(withJSONObject: raw))
        var writes = 0
        let transport = lookupTransport({ $0 == "req-archived" ? [archived] : [] }, writes: { writes += 1 })
        let resolved = await LAAWorkSessionSubmissionCoordinator().reconcilePersistedLaunches(key: key, drafts: store, transport: transport)
        XCTAssertEqual(resolved.map(\.id), ["ses_e28f0357d04bcf18"])
        XCTAssertTrue(LAAWorkDrafts.unknownPendingAll(store, key: key).isEmpty)
        XCTAssertEqual(writes, 0)
    }

    func testSheetOpenKeepsLaunchWhenLookupFailsAndDropsOnlyStaleUnrecorded() async throws {
        let store = ComposerDraftStore(capacity: .max)
        let key = LAAWorkDrafts.key(deviceID: "dev-1", target: "launch-session")
        let now = Date()
        let recent = try reserveLaunch(store, key: key, requestId: "req-recent", text: "最近", reservedAt: now.addingTimeInterval(-60))
        let stale = try reserveLaunch(store, key: key, requestId: "req-stale", text: "古い", reservedAt: now.addingTimeInterval(-7 * 24 * 60 * 60))
        let coordinator = LAAWorkSessionSubmissionCoordinator()

        // Offline: nothing is cleared, however old.
        _ = await coordinator.reconcilePersistedLaunches(key: key, drafts: store,
                                                         transport: lookupTransport({ _ in throw URLError(.notConnectedToInternet) }), now: now)
        XCTAssertEqual(Set(LAAWorkDrafts.unknownPendingAll(store, key: key).map(\.id)), [recent.id, stale.id])

        // Online and unrecorded: the retryable one stays, the expired one goes; nothing is sent.
        var writes = 0
        _ = await coordinator.reconcilePersistedLaunches(key: key, drafts: store,
                                                         transport: lookupTransport({ _ in [] }, writes: { writes += 1 }), now: now)
        XCTAssertEqual(LAAWorkDrafts.unknownPendingAll(store, key: key).map(\.id), [recent.id])
        XCTAssertEqual(writes, 0)
    }

    // 2026-12-08: a slow Bridge made the manual "確認・同じ依頼を再試行" fail on its
    // first read-only check and stay unconfirmed with 「Macに届きません」.
    func testManualCreateRetryRetriesTransientPreCheckThenPostsOnce() async throws {
        let store = ComposerDraftStore(capacity: .max)
        let key = LAAWorkDrafts.key(deviceID: "dev-1", target: "launch-session")
        let body = Data(#"{"requestId":"req-slow-check","profile":"neon-xhigh","prompt":"てすと","projectId":"prj_000000000000","mode":"bypass","fast":false}"#.utf8)
        let item = try XCTUnwrap(LAAWorkDrafts.reserve(store, key: key, text: "てすと", body: body,
                                                       idempotency: LAABridgeIdempotencyKey(), independentLaunch: true))
        store.markSubmissionUnknown(item.id)
        let createdSession = try makeSession(id: "ses_1660cc6c59459e04", requestId: "req-slow-check")

        var lookupCalls = 0
        var writeCalls = 0
        var slept: [UInt64] = []
        let transport = LAAWorkSessionSubmissionTransport(
            writeSession: { _, _, _ in writeCalls += 1; return createdSession },
            findByRequestID: { _ in
                lookupCalls += 1
                if lookupCalls < 3 {
                    throw LAABridgeDetailedError(bridgeError: .networkUnreachable, kind: .timeout(seconds: 35))
                }
                return []
            },
            readSession: { _ in throw LAABridgeError.invalidResponse },
            sleep: { slept.append($0) }
        )

        let coordinator = LAAWorkSessionSubmissionCoordinator()
        coordinator.preCheckRetryDelaysMs = [0, 5, 5]
        let outcome = await coordinator.reconcileCreate(item, drafts: store, transport: transport, reconcileDelaysMs: [0])
        guard case .confirmed(let session, let reconciled) = outcome else {
            return XCTFail("Expected confirmation after the retried check, got \(outcome)")
        }
        XCTAssertEqual(session.id, createdSession.id)
        XCTAssertFalse(reconciled)
        XCTAssertEqual(lookupCalls, 3)
        XCTAssertEqual(writeCalls, 1)
        XCTAssertEqual(slept, [0, 5, 5])
        XCTAssertTrue(LAAWorkDrafts.unknownPendingAll(store, key: key).isEmpty)
    }

    func testManualCreateRetryReportsTimeoutNotUnreachableWhenEveryCheckIsSlow() async throws {
        let store = ComposerDraftStore(capacity: .max)
        let key = LAAWorkDrafts.key(deviceID: "dev-1", target: "launch-session")
        let body = Data(#"{"requestId":"req-always-slow","profile":"neon-xhigh","prompt":"てすと","projectId":"prj_000000000000","mode":"bypass","fast":false}"#.utf8)
        let item = try XCTUnwrap(LAAWorkDrafts.reserve(store, key: key, text: "てすと", body: body,
                                                       idempotency: LAABridgeIdempotencyKey(), independentLaunch: true))
        store.markSubmissionUnknown(item.id)

        var lookupCalls = 0
        var writeCalls = 0
        let transport = LAAWorkSessionSubmissionTransport(
            writeSession: { _, _, _ in writeCalls += 1; throw LAABridgeError.invalidResponse },
            findByRequestID: { _ in
                lookupCalls += 1
                throw LAABridgeDetailedError(bridgeError: .networkUnreachable, kind: .timeout(seconds: 35))
            },
            readSession: { _ in throw LAABridgeError.invalidResponse },
            sleep: { _ in }
        )

        let coordinator = LAAWorkSessionSubmissionCoordinator()
        let outcome = await coordinator.reconcileCreate(item, drafts: store, transport: transport, reconcileDelaysMs: [0])
        guard case .unconfirmed(let failure, let message) = outcome else {
            return XCTFail("Expected unconfirmed, got \(outcome)")
        }
        XCTAssertEqual(failure, .timeout(seconds: 35))
        XCTAssertNotEqual(message, LAABridgeError.networkUnreachable.japaneseText)
        XCTAssertEqual(lookupCalls, LAAWorkSessionSubmissionCoordinator.defaultPreCheckRetryDelaysMs.count)
        XCTAssertEqual(writeCalls, 0, "No POST while the Bridge state is unknown")
        XCTAssertEqual(LAAWorkDrafts.unknownPendingAll(store, key: key).map(\.id), [item.id])
    }

    func testManualCreateRetryDoesNotRetryAuthFailure() async throws {
        let store = ComposerDraftStore(capacity: .max)
        let key = LAAWorkDrafts.key(deviceID: "dev-1", target: "launch-session")
        let body = Data(#"{"requestId":"req-auth","profile":"neon-xhigh","prompt":"てすと","projectId":"prj_000000000000","mode":"bypass","fast":false}"#.utf8)
        let item = try XCTUnwrap(LAAWorkDrafts.reserve(store, key: key, text: "てすと", body: body,
                                                       idempotency: LAABridgeIdempotencyKey(), independentLaunch: true))
        store.markSubmissionUnknown(item.id)
        var lookupCalls = 0
        let transport = LAAWorkSessionSubmissionTransport(
            writeSession: { _, _, _ in throw LAABridgeError.invalidResponse },
            findByRequestID: { _ in lookupCalls += 1; throw LAABridgeError.unauthorized },
            readSession: { _ in throw LAABridgeError.invalidResponse },
            sleep: { _ in }
        )
        let coordinator = LAAWorkSessionSubmissionCoordinator()
        _ = await coordinator.reconcileCreate(item, drafts: store, transport: transport, reconcileDelaysMs: [0])
        XCTAssertEqual(lookupCalls, 1)
    }

    // MARK: - Automatic Idempotent Reconciliation: In-Session Send & Resume

    func testFollowUpPostAcceptDisconnectAutoReconcilesViaRecentSentMessageIds() async throws {
        let store = ComposerDraftStore(capacity: .max)
        let sessionID = "ses_2b67f08e4ff18731"
        let key = LAAWorkDrafts.key(deviceID: "dev-1", target: "message:\(sessionID)")
        let idem = try XCTUnwrap(LAABridgeIdempotencyKey(restoring: "idem-followup-1"))
        let messageID = "msg_" + idem.value
        let body = Data(#"{"delivery":"now","message":"進めて","messageId":"msg_idem-followup-1"}"#.utf8)
        let item = try XCTUnwrap(LAAWorkDrafts.reserve(store, key: key, text: "進めて", body: body, idempotency: idem))
        let confirmedSession = try makeSession(id: sessionID, recentSentMessageIds: [messageID])

        var writeCalls = 0
        var readCalls = 0
        let transport = LAAWorkSessionSubmissionTransport(
            writeSession: { path, _, _ in
                writeCalls += 1
                XCTAssertEqual(path, "/v1/sessions/\(sessionID)/messages")
                throw LAABridgeDetailedError(bridgeError: .networkUnreachable, kind: .timeout(seconds: 90))
            },
            findByRequestID: { _ in [] },
            readSession: { id in
                readCalls += 1
                XCTAssertEqual(id, sessionID)
                return confirmedSession
            },
            sleep: { _ in }
        )

        let coordinator = LAAWorkSessionSubmissionCoordinator()
        let outcome = await coordinator.submitMessage(item, sessionID: sessionID, drafts: store,
                                                      transport: transport, reconcileDelaysMs: [0, 1])
        guard case .confirmed(let session, let mode, let heldEngineDown, let reconciled) = outcome else {
            return XCTFail("Expected auto-reconciled follow-up, got \(outcome)")
        }
        XCTAssertEqual(session.id, sessionID)
        XCTAssertEqual(mode, .followUp)
        XCTAssertFalse(heldEngineDown)
        XCTAssertTrue(reconciled)
        XCTAssertEqual(writeCalls, 1)
        XCTAssertEqual(readCalls, 1)
        XCTAssertTrue(store.submissions.isEmpty)
    }

    func testFollowUpPostAcceptDisconnectAutoReconcilesViaQueuedEngineDown() async throws {
        let store = ComposerDraftStore(capacity: .max)
        let sessionID = "ses_2b67f08e4ff18731"
        let key = LAAWorkDrafts.key(deviceID: "dev-1", target: "message:\(sessionID)")
        let idem = try XCTUnwrap(LAABridgeIdempotencyKey(restoring: "idem-queued-1"))
        let messageID = "msg_" + idem.value
        let body = Data(#"{"delivery":"now","message":"保留分","messageId":"msg_idem-queued-1"}"#.utf8)
        let item = try XCTUnwrap(LAAWorkDrafts.reserve(store, key: key, text: "保留分", body: body, idempotency: idem))
        let queuedSession = try makeSession(
            id: sessionID,
            queueItems: [.init(id: messageID, status: "queued", reason: "engine_unreachable")]
        )

        var writeCalls = 0
        let transport = LAAWorkSessionSubmissionTransport(
            writeSession: { _, _, _ in
                writeCalls += 1
                throw LAABridgeDetailedError(bridgeError: .invalidResponse,
                                             kind: .decodeMismatch(status: 202, requestId: "r2", summary: "dataCorrupted(<root>)"))
            },
            findByRequestID: { _ in [] },
            readSession: { _ in queuedSession },
            sleep: { _ in }
        )

        let coordinator = LAAWorkSessionSubmissionCoordinator()
        let outcome = await coordinator.submitMessage(item, sessionID: sessionID, drafts: store,
                                                      transport: transport, reconcileDelaysMs: [0])
        guard case .confirmed(_, let mode, let heldEngineDown, let reconciled) = outcome else {
            return XCTFail("Expected queued confirmation, got \(outcome)")
        }
        XCTAssertEqual(mode, .followUp)
        XCTAssertTrue(heldEngineDown)
        XCTAssertTrue(reconciled)
        XCTAssertEqual(writeCalls, 1)
        XCTAssertTrue(store.submissions.isEmpty)
    }

    func testFollowUpManualRetryConfirmsReadOnlyFirstWithoutDuplicatePost() async throws {
        let store = ComposerDraftStore(capacity: .max)
        let sessionID = "ses_2b67f08e4ff18731"
        let key = LAAWorkDrafts.key(deviceID: "dev-1", target: "message:\(sessionID)")
        let idem = try XCTUnwrap(LAABridgeIdempotencyKey(restoring: "idem-manual-1"))
        let body = Data(#"{"delivery":"now","message":"確認再送","messageId":"msg_idem-manual-1"}"#.utf8)
        let item = try XCTUnwrap(LAAWorkDrafts.reserve(store, key: key, text: "確認再送", body: body, idempotency: idem))
        store.markSubmissionUnknown(item.id)
        let confirmedSession = try makeSession(id: sessionID, recentSentMessageIds: ["msg_idem-manual-1"])

        var writeCalls = 0
        var readCalls = 0
        let transport = LAAWorkSessionSubmissionTransport(
            writeSession: { _, _, _ in writeCalls += 1; return confirmedSession },
            findByRequestID: { _ in [] },
            readSession: { _ in readCalls += 1; return confirmedSession },
            sleep: { _ in }
        )

        let coordinator = LAAWorkSessionSubmissionCoordinator()
        let outcome = await coordinator.reconcileOrRetryMessage(item, sessionID: sessionID, drafts: store,
                                                                transport: transport, allowResend: true, reconcileDelaysMs: [0])
        guard case .confirmed(_, .followUp, false, true) = outcome else {
            return XCTFail("Expected read-only confirmation on retry, got \(outcome)")
        }
        XCTAssertEqual(readCalls, 1)
        XCTAssertEqual(writeCalls, 0, "Already-accepted message must confirm read-only without re-POSTing")
        XCTAssertTrue(store.submissions.isEmpty)
    }

    func testResumePostAcceptDisconnectAutoReconcilesByRequestIdAndParent() async throws {
        let store = ComposerDraftStore(capacity: .max)
        let sessionID = "ses_old000000000001"
        let key = LAAWorkDrafts.key(deviceID: "dev-1", target: "message:\(sessionID)")
        let body = Data(#"{"message":"再開します","requestId":"req-resume-1"}"#.utf8)
        let item = try XCTUnwrap(LAAWorkDrafts.reserve(store, key: key, text: "再開します", body: body,
                                                       idempotency: LAABridgeIdempotencyKey()))
        let successor = try makeSession(id: "ses_new000000000002", requestId: "req-resume-1", resumedFrom: sessionID)

        var writeCalls = 0
        let transport = LAAWorkSessionSubmissionTransport(
            writeSession: { path, _, _ in
                writeCalls += 1
                XCTAssertEqual(path, "/v1/sessions/\(sessionID)/resume")
                throw CancellationError()
            },
            findByRequestID: { reqID in reqID == "req-resume-1" ? [successor] : [] },
            readSession: { _ in throw LAABridgeError.invalidResponse },
            sleep: { _ in }
        )

        let coordinator = LAAWorkSessionSubmissionCoordinator()
        let outcome = await coordinator.submitMessage(item, sessionID: sessionID, drafts: store,
                                                      transport: transport, reconcileDelaysMs: [0])
        guard case .confirmed(let session, .resume, false, true) = outcome else {
            return XCTFail("Expected reconciled resume confirmation, got \(outcome)")
        }
        XCTAssertEqual(session.id, successor.id)
        XCTAssertEqual(writeCalls, 1)
        XCTAssertTrue(store.submissions.isEmpty)
    }
}
#endif
