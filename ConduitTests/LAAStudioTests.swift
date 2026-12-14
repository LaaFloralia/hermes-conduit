#if LAA_BUILD
import Foundation
import SwiftUI
import XCTest
@testable import Conduit

final class LAAStudioTests: XCTestCase {
    private let requestID = "0f6b1c2e-6f1a-4c55-9d43-0d5f6f3b8a11"

    func testWorkKindUsesPagesAndNormalizesRelatedAssets() {
        func project(_ kinds: [String], pages: Bool = false) -> LAAStudioProject {
            .init(id: "test", title: "Fixture", revision: 1,
                  pages: pages ? [.init(id: "cover", name: "Cover", preview: nil)] : [],
                  assets: kinds.map { .init(id: $0, name: $0, kind: $0, url: nil, poster: nil, unavailable: nil, previewOnly: nil) },
                  syncedAt: nil, driveUrl: nil, deliveredRevision: nil)
        }
        XCTAssertEqual(LAAStudioWorkKind(project: project([], pages: true)), .documents)
        XCTAssertEqual(LAAStudioWorkKind(project: project(["deck", "html"])), .documents)
        XCTAssertEqual(LAAStudioWorkKind(project: project(["image", "photo", "svg", "icon"])), .images)
        XCTAssertEqual(LAAStudioWorkKind(project: project(["video", "clip"])), .videos)
        XCTAssertEqual(LAAStudioWorkKind(project: project(["motion"])), .motion)
        XCTAssertEqual(LAAStudioWorkKind(project: project(["usdz", "glb"])), .models)
        XCTAssertEqual(LAAStudioWorkKind(project: project(["music", "voice", "sfx"])), .audio)
        XCTAssertEqual(LAAStudioWorkKind(project: project(["image", "audio"])), .mixed)
        XCTAssertEqual(LAAStudioWorkKind(project: project(["unknown"])), .other)
    }

    func testWorkGroupAvailableKindsAndGroupedSorting() {
        func work(_ id: String, kind: String? = nil, pages: Bool = false, syncedAt: String? = nil) -> LAAStudioProject {
            .init(id: id, title: id, revision: 1,
                  pages: pages ? [.init(id: "cover", name: "Cover", preview: "/api/studio/media/\(id)/\(String(repeating: "a", count: 64)).png")] : [],
                  assets: kind.map { [.init(id: $0, name: $0, kind: $0, url: nil, poster: nil, unavailable: nil, previewOnly: nil)] } ?? [],
                  syncedAt: syncedAt, driveUrl: nil, deliveredRevision: nil)
        }
        let docOld = work("doc-b", pages: true, syncedAt: "2026-11-01T00:00:00Z")
        let docNew = work("doc-a", pages: true, syncedAt: "2026-11-03T00:00:00Z")
        let docTie1 = work("doc-c", pages: true, syncedAt: nil)
        let docTie2 = work("doc-d", pages: true, syncedAt: nil)
        let img = work("img-1", kind: "svg", syncedAt: "2026-11-02T00:00:00Z")
        let motion = work("motion-1", kind: "motion")
        let projects = [motion, docTie2, docOld, img, docTie1, docNew]

        XCTAssertEqual(LAAStudioWorkGroup.availableKinds(in: projects), [.documents, .images, .motion])

        let allGroups = LAAStudioWorkGroup.grouped(projects: projects, kind: nil)
        XCTAssertEqual(allGroups.map(\.kind), [.documents, .images, .motion])
        XCTAssertEqual(allGroups[0].projects.map(\.id), ["doc-a", "doc-b", "doc-c", "doc-d"])
        XCTAssertEqual(allGroups[1].projects.map(\.id), ["img-1"])
        XCTAssertEqual(allGroups[2].projects.map(\.id), ["motion-1"])

        let imagesOnly = LAAStudioWorkGroup.grouped(projects: projects, kind: .images)
        XCTAssertEqual(imagesOnly.map(\.kind), [.images])
        XCTAssertEqual(imagesOnly.first?.projects.map(\.id), ["img-1"])

        XCTAssertTrue(LAAStudioWorkGroup.grouped(projects: projects, kind: .audio).isEmpty)
        XCTAssertEqual(LAAStudioPresentation.thumbnail(docOld), "/api/studio/media/doc-b/\(String(repeating: "a", count: 64)).png")
        XCTAssertEqual(LAAStudioPresentation.symbol(motion), "play.rectangle.on.rectangle")
    }

    func testWorksPageFiltersThenSortsNewestFirstAndClamps() {
        let projects = (1...26).map { day in
            LAAStudioProject(id: String(day), title: "Work \(day)", revision: 1,
                pages: day.isMultiple(of: 2) ? [.init(id: "cover", name: "Cover", preview: nil)] : [],
                assets: [], syncedAt: String(format: "2026-11-%02dT00:00:00Z", day), driveUrl: nil, deliveredRevision: nil)
        }
        let first = LAAStudioWorksPage(projects: projects, kind: nil, requestedPage: 0)
        XCTAssertEqual(first.projects.map(\.id), (7...26).reversed().map(String.init))
        XCTAssertEqual(first.pageCount, 2)
        let last = LAAStudioWorksPage(projects: projects, kind: nil, requestedPage: 4)
        XCTAssertEqual(last.index, 1)
        XCTAssertEqual(last.projects.map(\.id), ["6", "5", "4", "3", "2", "1"])
        let filtered = LAAStudioWorksPage(projects: projects, kind: .documents, requestedPage: 1)
        XCTAssertEqual(filtered.index, 0)
        XCTAssertEqual(filtered.projects.map(\.id), stride(from: 26, through: 2, by: -2).map(String.init))
        XCTAssertEqual(projects.count, 26)
    }

    func testCachedSnapshotSurvivesRelaunchAndSeparatesPairings() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("studio-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try LAAStudioData.sample("normal")
        LAAStudioCache.saveSnapshot(original, scope: "mac-a/device-a", directory: directory)
        let restored = try XCTUnwrap(LAAStudioCache.loadSnapshot(scope: "mac-a/device-a", directory: directory))
        XCTAssertEqual(restored.projects.map(\.id), original.projects.map(\.id))
        XCTAssertEqual(restored.requests.map(\.id), original.requests.map(\.id))
        XCTAssertNil(LAAStudioCache.loadSnapshot(scope: "mac-b/device-a", directory: directory))
        XCTAssertNil(LAAStudioCache.loadSnapshot(scope: "mac-a/device-b", directory: directory))
        let file = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        try Data("invalid".utf8).write(to: file)
        XCTAssertNil(LAAStudioCache.loadSnapshot(scope: "mac-a/device-a", directory: directory))
    }

    func testPollStampsAloneDoNotCountAsANewSnapshot() throws {
        let base = try LAAStudioData.sample("normal")
        var reread = base
        reread.fetchedAt = "2026-12-09T04:00:08.000Z"
        reread.lastSeen = "2026-12-09T04:00:07.000Z"
        XCTAssertNotEqual(reread, base)
        XCTAssertTrue(reread.sameContent(as: base))
        XCTAssertFalse(reread.sameContent(as: nil))
        var stale = reread
        stale.stale = true
        XCTAssertFalse(stale.sameContent(as: base), "a stale flag still changes what Studio shows")
        let fewer = LAAStudioSnapshot(online: base.online, accepting: base.accepting, lastSeen: base.lastSeen,
                                      projects: Array(base.projects.dropFirst()), principles: base.principles,
                                      requests: base.requests, contract: base.contract, atelier: base.atelier)
        XCTAssertFalse(fewer.sameContent(as: base))
        let offline = LAAStudioSnapshot(online: !base.online, accepting: base.accepting, lastSeen: base.lastSeen,
                                        projects: base.projects, principles: base.principles,
                                        requests: base.requests, contract: base.contract, atelier: base.atelier)
        XCTAssertFalse(offline.sameContent(as: base))

        // Atelier provider/engine checkedAt & cost.balanceAt heartbeats move on every poll
        // without changing rendered content, whereas readiness/balance changes must invalidate.
        func snapshotWithAtelier(checkedAt: String, balanceAt: String, readiness: String = "ready", balance: Double = 10) -> LAAStudioSnapshot {
            let atelier = LAAAtelierCapability(
                version: 1,
                projectId: "atelier-202612",
                providers: [.init(id: "google-ultra", label: "Google AI Ultra", kinds: ["image"], readiness: readiness, checkedAt: checkedAt)],
                aspects: ["1:1"],
                stylePacks: [],
                media: [.init(kind: "image", label: "Image", lane: "direct", engines: [
                    .init(id: "google-ultra", label: "Google AI Ultra", readiness: readiness, checkedAt: checkedAt,
                          cost: .init(unit: "credits", balance: balance, balanceSource: "live", balanceAt: balanceAt))
                ])]
            )
            return LAAStudioSnapshot(online: true, accepting: true, lastSeen: checkedAt, projects: base.projects,
                                     principles: base.principles, requests: base.requests, contract: 2, atelier: atelier, fetchedAt: checkedAt)
        }
        let at1 = snapshotWithAtelier(checkedAt: "2026-12-12T10:00:00Z", balanceAt: "2026-12-12T10:00:00Z")
        let at2 = snapshotWithAtelier(checkedAt: "2026-12-12T10:00:08Z", balanceAt: "2026-12-12T10:00:08Z")
        XCTAssertNotEqual(at1, at2)
        XCTAssertTrue(at2.sameContent(as: at1), "moving checkedAt/balanceAt alone must not trigger redraw or cache rewrite")
        let atBlocked = snapshotWithAtelier(checkedAt: "2026-12-12T10:00:08Z", balanceAt: "2026-12-12T10:00:08Z", readiness: "blocked")
        XCTAssertFalse(atBlocked.sameContent(as: at1))
        let atBalance = snapshotWithAtelier(checkedAt: "2026-12-12T10:00:08Z", balanceAt: "2026-12-12T10:00:08Z", balance: 9)
        XCTAssertFalse(atBalance.sameContent(as: at1))
    }

    func testKindAndReferencesTravelInTheExactRetryPayload() throws {
        var draft = LAAStudioDraft()
        draft.requestID = requestID; draft.title = "試験"; draft.prompt = "1枚作る"
        draft.kind = "画像"; draft.references = ["参考.png\nhttps://drive.google.com/file/d/example/view"]
        let first = try XCTUnwrap(draft.submission())
        XCTAssertTrue(first.request.prompt.contains("制作の種類: 画像"))
        XCTAssertTrue(first.request.prompt.contains("https://drive.google.com/file/d/example/view"))
        var restored = try JSONDecoder().decode(LAAStudioDraft.self, from: JSONEncoder().encode(draft))
        restored.pending = true; restored.workBusy = true
        let retry = try XCTUnwrap(restored.submission())
        XCTAssertEqual(first.body, retry.body); XCTAssertEqual(first.key, retry.key)
        var oversized = LAAStudioDraft(); oversized.requestID = requestID
        oversized.title = "試験"; oversized.prompt = String(repeating: "a", count: 9999); oversized.kind = "画像"
        XCTAssertNil(oversized.request())
    }

    func testConfirmationQueueUsesTheLatestRequestForEachWork() throws {
        let fixture = try LAAStudioData.sample("normal")
        let project = try XCTUnwrap(fixture.projects.first)
        let request = try XCTUnwrap(fixture.requests.first).request
        let completed = LAAStudioRecord(request: request, status: "completed", bootId: nil,
            updatedAt: "2026-11-11T01:00:00Z", report: nil)
        let revision = LAAStudioRecord(request: request, status: "queued", bootId: nil,
            updatedAt: "2026-11-11T02:00:00Z", report: nil)
        let snapshot = LAAStudioSnapshot(online: true, accepting: true, lastSeen: nil,
            projects: [project], principles: [], requests: [completed])
        XCTAssertEqual(LAAStudioPresentation.awaitingReview(snapshot).map(\.id), [project.id])
        let pending = LAAStudioSnapshot(online: true, accepting: true, lastSeen: nil,
            projects: [project], principles: [], requests: [revision, completed])
        XCTAssertTrue(LAAStudioPresentation.awaitingReview(pending).isEmpty)
        let now = ISO8601DateFormatter().date(from: "2026-11-11T03:00:00Z")!
        XCTAssertEqual(LAAStudioPresentation.relativeDate("2026-11-11T02:58:00Z", now: now), "2分前")
        XCTAssertEqual(LAAStudioPresentation.relativeDate("invalid", now: now), "")
    }

    func testDraftRoundTripKeepsAnUncertainRequestAndNewWorkIdentity() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("studio-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var draft = LAAStudioDraft()
        draft.requestID = requestID
        draft.title = " First work "
        draft.prompt = " Make a page "
        draft.pending = true
        XCTAssertTrue(LAAStudioDraftStore.save(draft, deviceID: "device-1", directory: directory))
        let saved = try XCTUnwrap(LAAStudioDraftStore.load(deviceID: "device-1", directory: directory))
        XCTAssertEqual(saved, draft)
        let request = try XCTUnwrap(saved.request())
        XCTAssertEqual(request.id, request.projectId)
        XCTAssertEqual(request.expectedRevision, 0)
        XCTAssertEqual(request.create?.title, "First work")
        XCTAssertEqual(request.prompt, "Make a page")
        XCTAssertFalse(LAAStudioDraftStore.save(draft, deviceID: "../other", directory: directory))
        XCTAssertTrue(LAAStudioDraftStore.clear(deviceID: "device-1", directory: directory))
        XCTAssertNil(LAAStudioDraftStore.load(deviceID: "device-1", directory: directory))
    }

    func testBusyRetryPersistsExactRequestBodyAndKey() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("studio-busy-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var draft = LAAStudioDraft()
        draft.requestID = requestID; draft.title = "Work"; draft.prompt = "日本語\nA"
        let first = try XCTUnwrap(draft.submission())
        draft.pending = true; draft.workBusy = true
        XCTAssertTrue(LAAStudioDraftStore.save(draft, deviceID: "device-1", directory: directory))
        var restored = try XCTUnwrap(LAAStudioDraftStore.load(deviceID: "device-1", directory: directory))
        let retry = try XCTUnwrap(restored.submission())
        XCTAssertEqual(retry.request.id, first.request.id)
        XCTAssertEqual(retry.body, first.body)
        XCTAssertEqual(retry.key, first.key)
        let afterMissing = try XCTUnwrap(restored.submission(rotateKey: true))
        XCTAssertEqual(afterMissing.body, first.body)
        XCTAssertNotEqual(afterMissing.key, first.key)
        restored.prompt = "changed"
        XCTAssertNil(try restored.submission())
        let old = Data("{\"expectedRevision\":0,\"title\":\"\",\"prompt\":\"\",\"pending\":false}".utf8)
        XCTAssertNil(try JSONDecoder().decode(LAAStudioDraft.self, from: old).workBusy)
        let error = LAABridgeHTTPError(status: 409, code: "studio_work_busy", message: nil, retryable: true, details: nil, requestId: nil, currentETag: nil)
        XCTAssertEqual(LAAStudioData.message(error), LAACopy.Studio.workBusy)
    }

    func testRerequestDraftDoesNotOverwriteAnotherDraft() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("studio-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var original = LAAStudioDraft(); original.prompt = "Different unsent draft"; original.pending = true
        var again = LAAStudioDraft(); again.prompt = "Previous prompt"; again.expectedRevision = 4
        XCTAssertTrue(LAAStudioDraftStore.save(original, deviceID: "device-1", directory: directory))
        XCTAssertTrue(LAAStudioDraftStore.save(again, deviceID: "device-1", draftID: requestID, directory: directory))
        XCTAssertEqual(LAAStudioDraftStore.load(deviceID: "device-1", draftID: requestID, directory: directory), again)
        XCTAssertTrue(LAAStudioDraftStore.clear(deviceID: "device-1", draftID: requestID, directory: directory))
        XCTAssertEqual(LAAStudioDraftStore.load(deviceID: "device-1", directory: directory), original)
        XCTAssertFalse(LAAStudioDraftStore.save(again, deviceID: "device-1", draftID: "../other", directory: directory))
    }

    func testUnknownActionRecoveryRequiresFreshChecksAndKeepsOriginalPayload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("studio-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let approvalID = UUID().uuidString
        let action = LAAStudioAction(action: "answer", id: requestID, approvalId: approvalID,
                                     accept: true, content: ["value": .integer(3)], persist: true)
        let marker = LAAStudioPendingAction(action: "answer", approvalId: approvalID, payload: action, attemptedAt: Date())
        XCTAssertTrue(LAAStudioActionGuard.save(marker, device: "device-1", id: requestID, directory: directory))
        let saved = try XCTUnwrap(LAAStudioActionGuard.load(device: "device-1", id: requestID, directory: directory))
        XCTAssertEqual(saved.payload?.content, action.content)
        XCTAssertEqual(saved.payload?.persist, true)
        XCTAssertNotNil(saved.attemptedAt)
        let request = LAAStudioRequest(id: requestID, projectId: "work-1", expectedRevision: 1, prompt: "test", create: nil, principle: nil)
        let approval = LAAStudioApproval(id: approvalID, message: "?", supported: true, allowSession: true, fields: [])
        let report = LAAStudioReport(id: requestID, bootId: requestID, sequence: 1, status: "approval", text: "", revision: nil, approvals: [approval], computerCalls: nil)
        let waiting = LAAStudioRecord(request: request, status: "approval", bootId: nil, updatedAt: "now", report: report)
        let running = LAAStudioRecord(request: request, status: "running", bootId: nil, updatedAt: "now", report: nil)
        XCTAssertFalse(LAAStudioActionGuard.mayRetry(saved, record: waiting, checks: 2))
        XCTAssertTrue(LAAStudioActionGuard.mayRetry(saved, record: waiting, checks: 3))
        XCTAssertEqual(LAAStudioActionGuard.nextChecks(previous: waiting, latest: waiting, count: 2), 3)
        XCTAssertEqual(LAAStudioActionGuard.nextChecks(previous: waiting, latest: running, count: 2), 0)
        XCTAssertTrue(LAAStudioActionGuard.resolved(saved, record: running))
        XCTAssertFalse(LAAStudioActionGuard.mayRetry(saved, record: running, checks: 3))
        let old = Data("{\"action\":\"answer\",\"approvalId\":\"\(approvalID)\"}".utf8)
        let legacy = try JSONDecoder().decode(LAAStudioPendingAction.self, from: old)
        XCTAssertNil(legacy.payload)
        XCTAssertTrue(LAAStudioActionGuard.mayRetry(legacy, record: waiting, checks: 3))
        let stopping = LAAStudioPendingAction(action: "stop", approvalId: nil, payload: .init(action: "stop", id: requestID), attemptedAt: Date())
        XCTAssertTrue(LAAStudioActionGuard.mayRetry(stopping, record: running, checks: 3))
        let stopped = LAAStudioRecord(request: request, status: "stopped", bootId: nil, updatedAt: "now", report: nil)
        XCTAssertTrue(LAAStudioActionGuard.resolved(stopping, record: stopped))
        XCTAssertTrue(LAAStudioActionGuard.clear(device: "device-1", id: requestID, directory: directory))
    }

    func testActionRetryPersistsExactlyTheOriginalKeyAndBody() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("studio-retry-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let approvalID = UUID().uuidString
        let action = LAAStudioAction(action: "answer", id: requestID, approvalId: approvalID, accept: true,
                                     content: ["text": .string("確認\nA"), "count": .integer(3)], persist: false)
        let original = try LAAStudioActionGuard.prepare(action)
        let first = try XCTUnwrap(original.retryMaterial())
        XCTAssertTrue(LAAStudioActionGuard.save(original, device: "device-1", id: requestID, directory: directory))
        let restored = try XCTUnwrap(LAAStudioActionGuard.load(device: "device-1", id: requestID, directory: directory))
        let retryMarker = try XCTUnwrap(LAAStudioActionGuard.prepareRetry(restored))
        let retry = try XCTUnwrap(retryMarker.retryMaterial())
        XCTAssertEqual(retry.key, first.key)
        XCTAssertEqual(retry.body, first.body)
        XCTAssertEqual(retry.action.content, action.content)
        var damaged = restored
        damaged.keyValue = "invalid key"
        XCTAssertNil(damaged.retryMaterial())
        damaged = restored
        damaged.body = Data("{}".utf8)
        XCTAssertNil(damaged.retryMaterial())
        damaged = restored
        damaged.body = try JSONEncoder().encode(LAAStudioAction(action: "answer", id: requestID, approvalId: approvalID,
                                                                 accept: false, content: action.content, persist: false))
        XCTAssertNil(damaged.retryMaterial())
        let legacy = LAAStudioPendingAction(action: "answer", approvalId: approvalID, payload: action)
        XCTAssertNil(legacy.retryMaterial())
        XCTAssertFalse(LAAStudioActionGuard.requiresReentry(code: "idempotency_key_in_flight"))
        XCTAssertTrue(LAAStudioActionGuard.requiresReentry(code: "idempotency_outcome_unknown"))
        XCTAssertTrue(LAAStudioActionGuard.requiresReentry(code: "idempotency_key_conflict"))
    }

    func testStopRetryUsesFreshKeysButPreservesBody() throws {
        let original = try LAAStudioActionGuard.prepare(.init(action: "stop", id: requestID))
        let first = try XCTUnwrap(original.retryMaterial())
        let retry = try XCTUnwrap(LAAStudioActionGuard.prepareRetry(original))
        let second = try XCTUnwrap(retry.retryMaterial())
        let another = try XCTUnwrap(LAAStudioActionGuard.prepareRetry(retry)?.retryMaterial())
        XCTAssertNotEqual(first.key, second.key)
        XCTAssertNotEqual(second.key, another.key)
        XCTAssertEqual(first.body, second.body)
        XCTAssertEqual(first.body, another.body)
        XCTAssertTrue(LAAStudioActionGuard.rejected(code: "studio_stopping", action: "stop"))
        XCTAssertTrue(LAAStudioActionGuard.rejected(code: "studio_request_finished", action: "stop"))
        XCTAssertFalse(LAAStudioActionGuard.rejected(code: "studio_stopping", action: "answer"))
    }

    func testRetryNormalizesWholeValuedNumbers() throws {
        let action = LAAStudioAction(action: "answer", id: requestID, approvalId: UUID().uuidString,
                                     accept: true, content: ["count": .number(1.0)], persist: false)
        let marker = try LAAStudioActionGuard.prepare(action)
        XCTAssertNotNil(marker.retryMaterial())
        XCTAssertNotNil(LAAStudioActionGuard.prepareRetry(marker))
    }

    func testStopIsDisabledDuringSendOrWhileStopIsUnresolved() {
        let answer = LAAStudioPendingAction(action: "answer", approvalId: UUID().uuidString)
        let stop = LAAStudioPendingAction(action: "stop", approvalId: nil)
        XCTAssertTrue(LAAStudioActionGuard.mayStop(busy: false, pending: nil))
        XCTAssertTrue(LAAStudioActionGuard.mayStop(busy: false, pending: answer))
        XCTAssertFalse(LAAStudioActionGuard.mayStop(busy: true, pending: answer))
        XCTAssertFalse(LAAStudioActionGuard.mayStop(busy: false, pending: stop))
    }

    func testExistingWorkRevisionAndPromptLimit() throws {
        var draft = LAAStudioDraft()
        draft.requestID = requestID
        draft.projectID = "work-1"
        draft.expectedRevision = 42
        draft.prompt = String(repeating: "a", count: 10000)
        XCTAssertEqual(try XCTUnwrap(draft.request()).expectedRevision, 42)
        XCTAssertNil(draft.request()?.create)
        draft.prompt.append("b")
        XCTAssertNil(draft.request())
        draft.prompt = "  \n "
        XCTAssertNil(draft.request())
    }

    func testApprovalAnswersKeepTypesAndRejectMissingOrInvalidValues() {
        let fields = [
            LAAStudioApproval.Field(name: "format", title: "Format", type: "string", required: true, options: ["PDF", "Slides"]),
            .init(name: "count", title: "Count", type: "integer", required: true, options: nil),
            .init(name: "scale", title: "Scale", type: "number", required: true, options: nil),
            .init(name: "approved", title: "Approved", type: "boolean", required: true, options: nil)
        ]
        let values = ["format": "PDF", "count": "4", "scale": "1.5", "approved": "false"]
        XCTAssertEqual(LAAStudioAnswers.content(fields: fields, raw: values),
                       ["format": .string("PDF"), "count": .integer(4), "scale": .number(1.5), "approved": .boolean(false)])
        XCTAssertNil(LAAStudioAnswers.content(fields: fields, raw: values.merging(["count": "1.5"]) { _, new in new }))
        XCTAssertNil(LAAStudioAnswers.content(fields: fields, raw: values.merging(["format": "Other"]) { _, new in new }))
        XCTAssertNil(LAAStudioAnswers.content(fields: fields, raw: values.merging(["approved": ""]) { _, new in new }))
    }

    func testOnlyContractMediaAndDriveURLsAreAccepted() {
        let sha = String(repeating: "a", count: 64)
        let input = "/api/studio/media/project-1/\(sha).mp4"
        let output = "/v1/studio/media/project-1/\(sha).mp4"
        XCTAssertEqual(LAAStudioMedia.bridgePath(input), output)
        XCTAssertTrue(LAAStudioMedia.bridgePathIsValid(output))
        XCTAssertNil(LAAStudioMedia.bridgePath("https://example.com" + input))
        XCTAssertNil(LAAStudioMedia.bridgePath("/api/studio/media/../\(sha).mp4"))
        XCTAssertNotNil(LAAStudioMedia.bridgePath("/api/studio/media/project-1/\(sha).pdf"))
        XCTAssertNotNil(LAAStudioMedia.bridgePath("/api/studio/media/project-1/\(sha).usdz"))
        XCTAssertNil(LAAStudioMedia.bridgePath("/api/studio/media/project-1/\(sha).html"))
        XCTAssertNotNil(LAAStudioMedia.bridgePath("/api/studio/media/project-1/\(sha).usdz", allowed: ["usdz"]))
        XCTAssertNil(LAAStudioMedia.bridgePath("/api/studio/media/project-1/\(sha).png", allowed: ["usdz"]))
        XCTAssertNotNil(LAAStudioMedia.driveURL("https://drive.google.com/file/d/1234567890/view"))
        XCTAssertNil(LAAStudioMedia.driveURL("https://drive.google.com.evil.example/file/d/1234567890/view"))
    }

    func testUnreceivedIsActiveButCannotBeStoppedOrResumed() {
        let request = LAAStudioRequest(id: requestID, projectId: "work-1", expectedRevision: 1, prompt: "test", create: nil, principle: nil)
        let unreceived = LAAStudioRecord(request: request, status: "unreceived", bootId: nil, updatedAt: "now", report: nil)
        XCTAssertTrue(unreceived.active)
        XCTAssertFalse(unreceived.canStop)
        XCTAssertFalse(unreceived.canRequestAgain)
        let finished = LAAStudioRecord(request: request, status: "interrupted", bootId: nil, updatedAt: "now", report: nil)
        XCTAssertFalse(finished.active)
        XCTAssertTrue(finished.canRequestAgain)
    }

    func testStatusNamesAndWorkTitle() {
        let statuses = ["queued": "Accepted", "unreceived": "Pending", "accepted": "Accepted", "running": "In Production",
                        "approval": "Awaiting Review", "completed": "Done", "failed": "Failed", "stopped": "Stopped", "interrupted": "Interrupted"]
        for (status, label) in statuses { XCTAssertEqual(LAAStudioPresentation.status(status), label) }
        XCTAssertEqual(LAAStudioPresentation.status("new-state"), "Unknown")
        let request = LAAStudioRequest(id: requestID, projectId: requestID, expectedRevision: 0, prompt: "test",
                                       create: .init(title: "New work title"), principle: nil)
        let record = LAAStudioRecord(request: request, status: "queued", bootId: nil, updatedAt: "now", report: nil)
        XCTAssertEqual(LAAStudioPresentation.title(for: record, project: nil), "New work title")
        XCTAssertEqual(LAAStudioPresentation.title(for: record, project: project()), "Work title")
    }

    func testDeliverablesRequireDriveRevisionOrValidMedia() {
        XCTAssertFalse(LAAStudioPresentation.hasDeliverables(project()))
        XCTAssertFalse(LAAStudioPresentation.hasDeliverables(project(driveURL: "https://example.com/file")))
        XCTAssertTrue(LAAStudioPresentation.hasDeliverables(project(driveURL: "https://drive.google.com/file/d/1234567890/view")))
        XCTAssertTrue(LAAStudioPresentation.hasDeliverables(project(deliveredRevision: 3)))
        let media = "/api/studio/media/work-1/\(String(repeating: "a", count: 64)).png"
        XCTAssertTrue(LAAStudioPresentation.hasDeliverables(project(pages: [.init(id: "page", name: "Page", preview: media)])))
        let asset = LAAStudioAsset(id: "asset", name: "Film", kind: "video", url: media, poster: nil, unavailable: nil, previewOnly: nil)
        XCTAssertTrue(LAAStudioPresentation.hasDeliverables(project(assets: [asset])))
    }

    func testMacPollKeyPausesInBackgroundAndChangesOnActivation() {
        let active = LAAStudioPollKey(revision: 3, active: true)
        let inactive = LAAStudioPollKey(revision: 3, active: false)
        let nextRevision = LAAStudioPollKey(revision: 4, active: true)
        XCTAssertTrue(active.shouldPoll)
        XCTAssertFalse(inactive.shouldPoll)
        XCTAssertNotEqual(active, inactive)
        XCTAssertNotEqual(active, nextRevision)

        // Mac pauses when hidden/occluded or backgrounded, stays live unfocused-visible.
        XCTAssertTrue(LAAStudioPollKey.isForeground(isActive: true, desktop: true, scenePhase: .active, isOnScreen: true))
        XCTAssertTrue(LAAStudioPollKey.isForeground(isActive: true, desktop: true, scenePhase: .inactive, isOnScreen: true))
        XCTAssertFalse(LAAStudioPollKey.isForeground(isActive: true, desktop: true, scenePhase: .active, isOnScreen: false))
        XCTAssertFalse(LAAStudioPollKey.isForeground(isActive: true, desktop: true, scenePhase: .inactive, isOnScreen: false))
        XCTAssertFalse(LAAStudioPollKey.isForeground(isActive: true, desktop: true, scenePhase: .background, isOnScreen: true))
        XCTAssertFalse(LAAStudioPollKey.isForeground(isActive: false, desktop: true, scenePhase: .active, isOnScreen: true))
        // iOS requires scenePhase == .active unless fixtureActive is set.
        XCTAssertTrue(LAAStudioPollKey.isForeground(isActive: true, desktop: false, scenePhase: .active, isOnScreen: true))
        XCTAssertFalse(LAAStudioPollKey.isForeground(isActive: true, desktop: false, scenePhase: .inactive, isOnScreen: true))
        XCTAssertTrue(LAAStudioPollKey.isForeground(isActive: true, desktop: false, scenePhase: .inactive, isOnScreen: false, fixtureActive: true))

        // Astrantia › Drive pauses Studio snapshot polling unless a Quick Search Studio target is pending.
        XCTAssertTrue(LAAStudioPollKey.isForeground(isActive: true, desktop: true, scenePhase: .active, isOnScreen: true, section: .atelier))
        XCTAssertTrue(LAAStudioPollKey.isForeground(isActive: true, desktop: true, scenePhase: .active, isOnScreen: true, section: .works))
        XCTAssertFalse(LAAStudioPollKey.isForeground(isActive: true, desktop: true, scenePhase: .active, isOnScreen: true, section: .drive))
        XCTAssertFalse(LAAStudioPollKey.isForeground(isActive: true, desktop: false, scenePhase: .active, isOnScreen: true, section: .drive))
        XCTAssertTrue(LAAStudioPollKey.isForeground(isActive: true, desktop: true, scenePhase: .active, isOnScreen: true, section: .drive, hasPendingStudioTarget: true))
    }

    func testConditionalRequestETagAndQuietBackgroundPollLoadingState() {
        XCTAssertEqual(LAAStudioHomeView.conditionalRequestETag(hasSnapshot: true, etag: "W/\"abc123\""), "W/\"abc123\"")
        XCTAssertNil(LAAStudioHomeView.conditionalRequestETag(hasSnapshot: false, etag: "W/\"abc123\""))
        XCTAssertNil(LAAStudioHomeView.conditionalRequestETag(hasSnapshot: true, etag: nil))
        XCTAssertNil(LAAStudioHomeView.conditionalRequestETag(hasSnapshot: true, etag: ""))
        XCTAssertNil(LAAStudioHomeView.conditionalRequestETag(hasSnapshot: true, etag: "W/\"abc123\"", forceFresh: true))

        // Steady-state 8 s background poll stays quiet so Mac Reload / focusedSceneValue menu bar do not churn.
        XCTAssertFalse(LAAStudioHomeView.showsVisibleLoading(hasSnapshot: true, hasError: false, userInitiated: false))
        // Initial load, reconnect recovery, and explicit user reloads still surface loading state.
        XCTAssertTrue(LAAStudioHomeView.showsVisibleLoading(hasSnapshot: false, hasError: false, userInitiated: false))
        XCTAssertTrue(LAAStudioHomeView.showsVisibleLoading(hasSnapshot: true, hasError: true, userInitiated: false))
        XCTAssertTrue(LAAStudioHomeView.showsVisibleLoading(hasSnapshot: true, hasError: false, userInitiated: true))
    }

    func testMacCommandsEnableReloadOnlyWhenAvailableAndIdle() {
        var reloaded = 0
        let ready = LAAStudioHomeView.macCommands(available: true, loading: false) { reloaded += 1 }
        XCTAssertEqual(ready.newTitle, LAACopy.Studio.newRequest)
        XCTAssertFalse(ready.canCreate)
        XCTAssertFalse(ready.canSearch)
        XCTAssertTrue(ready.canReload)
        ready.reload()
        XCTAssertEqual(reloaded, 1)

        var focused = false
        let atelier = LAAStudioHomeView.macCommands(available: true, loading: false, supportsAtelier: true,
                                                    focusPrompt: { focused = true }, reload: {})
        XCTAssertTrue(atelier.canCreate)
        atelier.create()
        XCTAssertTrue(focused)

        let busy = LAAStudioHomeView.macCommands(available: true, loading: true) {}
        XCTAssertFalse(busy.canReload)

        let offline = LAAStudioHomeView.macCommands(available: false, loading: false) {}
        XCTAssertFalse(offline.canReload)
    }

    func testStudioCommandsYieldToDriveSectionAndUnpairedDriveNeverLeaksNewChat() {
        XCTAssertTrue(LAAStudioHomeView.publishesMacCommands(for: .atelier))
        XCTAssertTrue(LAAStudioHomeView.publishesMacCommands(for: .works))
        XCTAssertFalse(LAAStudioHomeView.publishesMacCommands(for: .drive))

        let unpaired = LAAAssetsView.unpairedDriveMacCommands()
        XCTAssertEqual(unpaired.newTitle, AppLocalization.string("Upload Files"))
        XCTAssertFalse(unpaired.canCreate)
        XCTAssertFalse(unpaired.canSearch)
        XCTAssertFalse(unpaired.canReload)
    }

    @MainActor
    func testAtelierSessionPrefersReadyEngineOverBlockedOrUnknownDefault() {
        let session = LAAAtelierSession()
        let capability = LAAAtelierCapability(
            version: 1,
            projectId: "atelier-202612",
            providers: [
                .init(id: "google-ultra", label: "Google AI Ultra", kinds: ["image", "video"], readiness: "blocked", checkedAt: "2026-12-04T00:00:00Z"),
                .init(id: "colab-ultra", label: "Colab Ultra", kinds: ["image", "video"], readiness: "ready", checkedAt: "2026-12-04T00:00:00Z"),
            ],
            aspects: ["1:1", "4:5", "16:9", "9:16"],
            stylePacks: [],
            media: [
                .init(kind: "image", label: "Image", lane: "direct", engines: [
                    .init(id: "google-ultra", label: "Google AI Ultra", readiness: "blocked", checkedAt: "2026-12-04T00:00:00Z"),
                    .init(id: "colab-ultra", label: "Colab Ultra", readiness: "ready", checkedAt: "2026-12-04T00:00:00Z"),
                ]),
                .init(kind: "video", label: "Video", lane: "direct", engines: [
                    .init(id: "google-ultra", label: "Google AI Ultra", readiness: "unknown", checkedAt: "2026-12-04T00:00:00Z"),
                    .init(id: "colab-ultra", label: "Colab Ultra", readiness: "ready", checkedAt: "2026-12-04T00:00:00Z"),
                ]),
            ]
        )

        session.updateCapability(capability)
        XCTAssertEqual(session.provider, "colab-ultra")
        XCTAssertFalse(session.engineWasChosen)

        // Switching kind also prefers the ready engine over an unknown google-ultra.
        session.chooseKind("video", capability: capability)
        XCTAssertEqual(session.provider, "colab-ultra")

        // Explicit user selection is never overwritten by subsequent capability polls.
        session.chooseEngine("google-ultra")
        XCTAssertTrue(session.engineWasChosen)
        session.updateCapability(capability)
        XCTAssertEqual(session.provider, "google-ultra")
    }

    // MARK: Atelier stage and Start (owner, 2026-12-04)

    func testAtelierStageHidesThePreviousPieceWhileGeneratingAndKeepsHistory() {
        let history = ["new-piece", "older-piece"]
        for (active, pending, sending) in [(true, nil, false), (false, "pending-id", false), (false, nil, true)] as [(Bool, String?, Bool)] {
            let generating = LAAStudioHomeView.atelierStageIsGenerating(activeJob: active, pendingID: pending, sending: sending)
            XCTAssertTrue(generating)
            XCTAssertNil(LAAStudioHomeView.atelierHeroPiece(latest: history.first, generating: generating))
        }
        let idle = LAAStudioHomeView.atelierStageIsGenerating(activeJob: false, pendingID: nil, sending: false)
        XCTAssertFalse(idle)
        XCTAssertEqual(LAAStudioHomeView.atelierHeroPiece(latest: history.first, generating: idle), "new-piece")
        // The stage decision never touches the history list itself.
        XCTAssertEqual(history, ["new-piece", "older-piece"])
    }

    @MainActor
    func testAtelierStartBlockerNamesEveryGuardWithAJapaneseReason() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = LAAAtelierSession(store: .init(directory: directory))
        let ready = atelierSnapshot()

        XCTAssertEqual(session.startBlocker(ready), .disconnected, "no pairing scope yet")
        session.connect("scope-a")
        XCTAssertEqual(session.startBlocker(ready, bridgeAvailable: false), .disconnected)
        XCTAssertEqual(session.startBlocker(ready), .emptyPrompt)
        XCTAssertNil(LAAAtelierStartBlocker.emptyPrompt.reason)

        session.prompt = "カワセミがみずをのむ"
        XCTAssertNil(session.startBlocker(ready))
        XCTAssertTrue(session.canSubmit(ready))

        session.prompt = String(repeating: "あ", count: 6001)
        XCTAssertEqual(session.startBlocker(ready), .promptTooLong)
        session.prompt = "カワセミがみずをのむ"

        XCTAssertEqual(session.startBlocker(atelierSnapshot(online: false)), .cachedChecks)
        XCTAssertEqual(session.startBlocker(atelierSnapshot(readiness: "blocked")), .engineUnavailable)
        XCTAssertEqual(session.startBlocker(atelierSnapshot(withAtelier: false)), .unsupported)

        // A piece in production blocks the next Start; a failed one does not.
        XCTAssertEqual(session.startBlocker(atelierSnapshot(jobStatus: "running")), .generating)
        XCTAssertEqual(session.startBlocker(atelierSnapshot(jobStatus: "approval")), .generating)
        XCTAssertNil(session.startBlocker(atelierSnapshot(jobStatus: "failed")))

        // An unconfirmed earlier send keeps the duplicate-submission guard and says why.
        let request = atelierRequest()
        let receipt = LAAAtelierReceipt(request: request, key: LAABridgeIdempotencyKey().value, body: try JSONEncoder().encode(request))
        XCTAssertTrue(LAAAtelierReceiptStore(directory: directory).save(receipt, scope: "scope-b"))
        session.connect("scope-b")
        session.prompt = "次の作品"
        XCTAssertEqual(session.pendingID, request.id)
        XCTAssertEqual(session.startBlocker(ready), .pendingReceipt)
        XCTAssertTrue(session.blocksStart)

        let silent: Set<LAAAtelierStartBlocker> = [.sending, .emptyPrompt]
        for blocker in [LAAAtelierStartBlocker.unsupported, .disconnected, .receiptStorage, .sending, .pendingReceipt, .generating,
                        .cachedChecks, .emptyPrompt, .promptTooLong, .sourceMissing, .engineUnavailable, .studioUnavailable] {
            if silent.contains(blocker) { XCTAssertNil(blocker.reason) }
            else { XCTAssertFalse(blocker.reason?.isEmpty ?? true, "\(blocker) must explain itself") }
        }
    }

    @MainActor
    func testAtelierBlockedSubmitSendsNothingAndKeepsItsVisibleReason() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = LAAAtelierSession(store: .init(directory: directory))
        session.connect("scope-a")
        session.prompt = "カワセミがみずをのむ"
        let bridge = LAABridgeSession(statusForTesting: .paired)
        let running = atelierSnapshot(jobStatus: "running")
        await session.submit(running, bridge: bridge)
        await session.submit(running, bridge: bridge)
        XCTAssertNil(session.pendingID, "nothing was sent")
        XCTAssertFalse(session.busy)
        XCTAssertNotNil(session.startBlocker(running)?.reason, "the composer shows why Start is disabled")
    }

    private func atelierRequest(id: String = "0f6b1c2e-6f1a-4c55-9d43-0d5f6f3b8a12") -> LAAStudioRequest {
        LAAStudioRequest(id: id, projectId: "atelier-202612", expectedRevision: 0, prompt: "カワセミがみずをのむ",
                         create: nil, principle: nil, generate: .init(kind: "image", provider: "google-ultra", aspect: nil))
    }

    private func atelierSnapshot(online: Bool = true, readiness: String = "ready", withAtelier: Bool = true,
                                 jobStatus: String? = nil) -> LAAStudioSnapshot {
        let capability = LAAAtelierCapability(
            version: 1, projectId: "atelier-202612",
            providers: [.init(id: "google-ultra", label: "Google AI Ultra", kinds: ["image"], readiness: readiness, checkedAt: "2026-12-04T00:00:00Z")],
            aspects: ["1:1"], stylePacks: [],
            media: [.init(kind: "image", label: "Image", lane: "direct", engines: [
                .init(id: "google-ultra", label: "Google AI Ultra", readiness: readiness, checkedAt: "2026-12-04T00:00:00Z"),
            ])])
        let records = jobStatus.map { [LAAStudioRecord(request: atelierRequest(id: requestID), status: $0, bootId: "boot-1",
                                                        updatedAt: "2026-12-04T00:00:00Z", report: nil)] } ?? []
        return LAAStudioSnapshot(online: online, accepting: true, lastSeen: nil, projects: [], principles: [],
                                 requests: records, contract: 2, atelier: withAtelier ? capability : nil)
    }

    func testAtelierFailureMessageUsesCuratedJapaneseReportAndSafeFallback() {
        let req = LAAStudioRequest(
            id: requestID,
            projectId: "atelier-202612",
            expectedRevision: 0,
            prompt: "カワセミがみずをのむ",
            create: nil,
            principle: nil,
            generate: .init(kind: "image", provider: "google-ultra", aspect: nil)
        )
        let curated = "MacのAstrantiaにChrome・アクセシビリティ権限がありません。Colab Ultraを選ぶか、Macで権限を確認してください"
        let withCurated = LAAStudioRecord(
            request: req,
            status: "failed",
            bootId: "boot-1",
            updatedAt: "2026-12-04T00:00:00Z",
            report: .init(id: requestID, bootId: "boot-1", sequence: 2, status: "failed", text: curated, revision: nil, approvals: [], computerCalls: nil)
        )
        XCTAssertEqual(LAAStudioHomeView.atelierFailureMessage(for: withCurated), curated)

        let withLegacyEnglish = LAAStudioRecord(
            request: req,
            status: "failed",
            bootId: "boot-1",
            updatedAt: "2026-12-04T00:00:00Z",
            report: .init(id: requestID, bootId: "boot-1", sequence: 2, status: "failed",
                          text: "Check Astrantia on the Mac for a saved output before retrying.", revision: nil, approvals: [], computerCalls: nil)
        )
        XCTAssertTrue(LAAStudioHomeView.atelierFailureMessage(for: withLegacyEnglish).contains("制作を完了できませんでした"))
    }

    func testTransientGatewayAndStudioErrorsPreserveDisplayAndUseActionableJapaneseCopy() {
        let badGateway = LAABridgeHTTPError(status: 502, code: nil, message: nil, retryable: nil, details: nil, requestId: nil, currentETag: nil)
        let gatewayTimeout = LAABridgeHTTPError(status: 504, code: nil, message: nil, retryable: nil, details: nil, requestId: nil, currentETag: nil)
        let invalidSnapshot = LAABridgeHTTPError(status: 502, code: "studio_response_invalid", message: nil, retryable: false, details: nil, requestId: nil, currentETag: nil)
        let disconnected = LAABridgeHTTPError(status: 503, code: "studio_not_connected", message: nil, retryable: true, details: nil, requestId: nil, currentETag: nil)
        let forbidden = LAABridgeHTTPError(status: 403, code: "insufficient_scope", message: nil, retryable: false, details: nil, requestId: nil, currentETag: nil)
        let unauthorized = LAABridgeHTTPError(status: 401, code: "token_revoked", message: nil, retryable: false, details: nil, requestId: nil, currentETag: nil)

        XCTAssertTrue(LAAStudioData.isTransportInterruption(badGateway))
        XCTAssertTrue(LAAStudioData.isTransportInterruption(gatewayTimeout))
        XCTAssertTrue(LAAStudioData.isTransportInterruption(invalidSnapshot))
        XCTAssertTrue(LAAStudioData.isTransportInterruption(disconnected))
        XCTAssertTrue(LAAStudioData.isTransportInterruption(LAABridgeError.networkUnreachable))
        XCTAssertTrue(LAAStudioData.isTransportInterruption(LAABridgeError.unavailable))

        XCTAssertFalse(LAAStudioData.isTransportInterruption(forbidden))
        XCTAssertFalse(LAAStudioData.isTransportInterruption(unauthorized))
        XCTAssertTrue(LAAStudioData.isAuthorizationFailure(forbidden))
        XCTAssertTrue(LAAStudioData.isAuthorizationFailure(unauthorized))

        // Transient 502/504/studio_response_invalid must NEVER fall through to generic "Macが要求を受け付けませんでした".
        for error in [badGateway, gatewayTimeout, invalidSnapshot, disconnected] {
            let copy = LAAStudioData.message(error)
            XCTAssertFalse(copy.contains("Macが要求を受け付けませんでした"), "unexpected fallback copy: \(copy)")
            XCTAssertFalse(copy.isEmpty)
        }
        XCTAssertEqual(LAAStudioData.message(LAABridgeHTTPError(status: 400, code: "invalid_request", message: nil, retryable: false, details: nil, requestId: nil, currentETag: nil)),
                       LAACopy.Studio.invalid)
        XCTAssertEqual(LAAStudioData.message(LAABridgeHTTPError(status: 413, code: "payload_too_large", message: nil, retryable: false, details: nil, requestId: nil, currentETag: nil)),
                       LAACopy.Studio.tooLong)
    }

    @MainActor
    func testAstrantiaHeaderChromeHeightIsPixelIdenticalAcrossAtelierWorksAndDrive() throws {
        var heights: [LAAStudioHomeView.Section: CGFloat] = [:]
        for section in LAAStudioHomeView.Section.allCases {
            let view = LAAStudioTabChrome(
                section: .constant(section),
                canReload: true,
                driveIsGrid: true,
                showsDriveLayoutToggle: true,
                onToggleDriveLayout: {},
                reload: {}
            )
            .frame(width: 390)
            let renderer = ImageRenderer(content: view)
            renderer.render { size, _ in
                heights[section] = size.height
            }
        }
        let atelierHeight = try XCTUnwrap(heights[.atelier])
        let worksHeight = try XCTUnwrap(heights[.works])
        let driveHeight = try XCTUnwrap(heights[.drive])
        XCTAssertGreaterThan(atelierHeight, 60)
        XCTAssertEqual(atelierHeight, worksHeight, accuracy: 0.01, "Atelier and Works header chrome heights must match")
        XCTAssertEqual(atelierHeight, driveHeight, accuracy: 0.01, "Drive header chrome height must match Atelier pixel-for-pixel")
    }

    func testAtelierShowsIrisHeroWhenIdleAndTrimsRecentToTwoItems() {
        XCTAssertTrue(LAAStudioHomeView.atelierShowsIrisHero(generating: false))
        XCTAssertFalse(LAAStudioHomeView.atelierShowsIrisHero(generating: true))
        XCTAssertEqual(LAAStudioHomeView.atelierRecentLimit, 2)
        XCTAssertEqual(LAAStudioHomeView.atelierRecentItems(["a", "b", "c", "d"]), ["a", "b"])
        XCTAssertEqual(LAAStudioHomeView.atelierRecentItems(["a"]), ["a"])
        XCTAssertTrue(LAAStudioHomeView.atelierRecentItems([String]()).isEmpty)
    }

    func testAtelierIssueBannerRespectsDismissalAndNewerCompletedPiece() {
        let failed = LAAStudioRecord(
            request: atelierRequest(id: requestID),
            status: "failed",
            bootId: "boot-1",
            updatedAt: "2026-12-05T01:54:19Z",
            report: nil
        )
        XCTAssertTrue(LAAStudioHomeView.shouldDisplayAtelierIssue(failed, dismissedIDs: [], latestPieceStamp: nil))
        XCTAssertFalse(LAAStudioHomeView.shouldDisplayAtelierIssue(failed, dismissedIDs: [requestID], latestPieceStamp: nil))
        XCTAssertTrue(LAAStudioHomeView.shouldDisplayAtelierIssue(failed, dismissedIDs: [], latestPieceStamp: "2026-12-04T12:00:00Z"))
        XCTAssertFalse(LAAStudioHomeView.shouldDisplayAtelierIssue(failed, dismissedIDs: [], latestPieceStamp: "2026-12-05T02:00:00Z"))
    }

    func testAtelierModelCatalogProvidesHumanClearJapaneseLabelsAndSubtitles() {
        let chroma = LAAAtelierModelCatalog.modelDisplay(id: "chroma1-hd", rawLabel: "chroma1-hd", engineID: "colab-ultra", kind: "image")
        XCTAssertTrue(chroma.title.contains("Chroma1-HD"))
        XCTAssertTrue(chroma.subtitle.contains("Colab"))
        XCTAssertFalse(chroma.title == "chroma1-hd")

        let wan = LAAAtelierModelCatalog.modelDisplay(id: "wan2.2-ti2v-5b", rawLabel: "wan2.2-ti2v-5b", engineID: "colab-ultra", kind: "video")
        XCTAssertTrue(wan.title.contains("Wan 2.2"))
        XCTAssertTrue(wan.subtitle.contains("動画") || wan.subtitle.contains("映像"))
        XCTAssertFalse(wan.title == "wan2.2-ti2v-5b")

        let googleImage = LAAAtelierCapability.Engine(
            id: "google-ultra",
            label: "Google AI Ultra",
            readiness: "ready",
            checkedAt: "2026-12-05T00:00:00Z",
            models: [.init(id: "nano-banana", label: "Nano Banana", selectable: false)]
        )
        XCTAssertEqual(LAAAtelierModelCatalog.buttonLabel(engine: googleImage, modelID: nil, kind: "image"), "Nano Banana")
        XCTAssertNil(LAAAtelierModelCatalog.footerNote(for: googleImage))
    }

    func testStudioPhonePollingGatesOffTabAndCoveredStates() {
        XCTAssertTrue(LAAStudioPollKey.isForeground(
            isActive: true, tabActive: true, desktop: false, scenePhase: .active, isOnScreen: true, covered: false
        ))
        XCTAssertFalse(LAAStudioPollKey.isForeground(
            isActive: true, tabActive: false, desktop: false, scenePhase: .active, isOnScreen: true, covered: false
        ))
        XCTAssertFalse(LAAStudioPollKey.isForeground(
            isActive: true, tabActive: true, desktop: false, scenePhase: .active, isOnScreen: true, covered: true
        ))
        XCTAssertFalse(LAAStudioPollKey.isForeground(
            isActive: true, tabActive: false, desktop: false, scenePhase: .active, isOnScreen: true, fixtureActive: true
        ))
        // Mac split view does not use iPhone's covered flag.
        XCTAssertTrue(LAAStudioPollKey.isForeground(
            isActive: true, tabActive: true, desktop: true, scenePhase: .inactive, isOnScreen: true, covered: true
        ))
    }

    func testStudioIrisAnimationAndTabChromeGatePhoneCoveringStates() {
        XCTAssertTrue(LAAStudioHomeView.allowsIrisAnimation(
            isActive: true, tabActive: true, desktop: false, behindSettingsCard: false,
            hasPhoneDetail: false, hasLibraryPage: false, hasPreview: false, showingPairing: false
        ))
        XCTAssertFalse(LAAStudioHomeView.allowsIrisAnimation(
            isActive: true, tabActive: false, desktop: false, behindSettingsCard: false,
            hasPhoneDetail: false, hasLibraryPage: false, hasPreview: false, showingPairing: false
        ))
        XCTAssertFalse(LAAStudioHomeView.allowsIrisAnimation(
            isActive: true, tabActive: true, desktop: false, behindSettingsCard: true,
            hasPhoneDetail: false, hasLibraryPage: false, hasPreview: false, showingPairing: false
        ))
        XCTAssertFalse(LAAStudioHomeView.allowsIrisAnimation(
            isActive: true, tabActive: true, desktop: false, behindSettingsCard: false,
            hasPhoneDetail: true, hasLibraryPage: false, hasPreview: false, showingPairing: false
        ))
        XCTAssertFalse(LAAStudioHomeView.allowsIrisAnimation(
            isActive: true, tabActive: true, desktop: false, behindSettingsCard: false,
            hasPhoneDetail: false, hasLibraryPage: true, hasPreview: false, showingPairing: false
        ))
        XCTAssertFalse(LAAStudioHomeView.allowsIrisAnimation(
            isActive: true, tabActive: true, desktop: false, behindSettingsCard: false,
            hasPhoneDetail: false, hasLibraryPage: false, hasPreview: true, showingPairing: false
        ))
        XCTAssertFalse(LAAStudioHomeView.allowsIrisAnimation(
            isActive: true, tabActive: true, desktop: false, behindSettingsCard: false,
            hasPhoneDetail: false, hasLibraryPage: false, hasPreview: false, showingPairing: true
        ))
        XCTAssertTrue(LAAStudioTabChrome.showsHeaderActions(behindSettingsCard: false))
        XCTAssertFalse(LAAStudioTabChrome.showsHeaderActions(behindSettingsCard: true))
    }

    func testAtelierIrisMotionGatesClipAnimationAndElapsedTimer() {
        XCTAssertTrue(LAAAtelierIrisMotion.shouldPlayClip(
            allowsClip: true, tabActive: true, scenePhase: .active, isVisibleActive: true, reduceMotion: false, lowPower: false
        ))
        XCTAssertFalse(LAAAtelierIrisMotion.shouldPlayClip(
            allowsClip: true, tabActive: false, scenePhase: .active, isVisibleActive: true, reduceMotion: false, lowPower: false
        ))
        XCTAssertFalse(LAAAtelierIrisMotion.shouldPlayClip(
            allowsClip: true, tabActive: true, scenePhase: .active, isVisibleActive: false, reduceMotion: false, lowPower: false
        ))
        XCTAssertFalse(LAAAtelierIrisMotion.shouldPlayClip(
            allowsClip: true, tabActive: true, scenePhase: .active, isVisibleActive: true, reduceMotion: true, lowPower: false
        ))
        XCTAssertFalse(LAAAtelierIrisMotion.shouldPlayClip(
            allowsClip: true, tabActive: true, scenePhase: .active, isVisibleActive: true, reduceMotion: false, lowPower: true
        ))

        XCTAssertTrue(LAAAtelierIrisMotion.shouldAnimate(
            isActive: true, tabActive: true, scenePhase: .active, isVisibleActive: true, reduceMotion: false, lowPower: false
        ))
        XCTAssertFalse(LAAAtelierIrisMotion.shouldAnimate(
            isActive: true, tabActive: false, scenePhase: .active, isVisibleActive: true, reduceMotion: false, lowPower: false
        ))

        XCTAssertTrue(LAAAtelierIrisMotion.shouldTickElapsed(
            isActive: true, tabActive: true, scenePhase: .active, isOnScreen: true, desktop: false
        ))
        XCTAssertFalse(LAAAtelierIrisMotion.shouldTickElapsed(
            isActive: true, tabActive: false, scenePhase: .active, isOnScreen: true, desktop: false
        ))
        XCTAssertFalse(LAAAtelierIrisMotion.shouldTickElapsed(
            isActive: true, tabActive: true, scenePhase: .background, isOnScreen: true, desktop: false
        ))
        XCTAssertFalse(LAAAtelierIrisMotion.shouldTickElapsed(
            isActive: false, tabActive: true, scenePhase: .active, isOnScreen: true, desktop: false
        ))
        XCTAssertTrue(LAAAtelierIrisMotion.shouldTickElapsed(
            isActive: true, tabActive: true, scenePhase: .inactive, isOnScreen: true, desktop: true
        ))
        XCTAssertFalse(LAAAtelierIrisMotion.shouldTickElapsed(
            isActive: true, tabActive: true, scenePhase: .inactive, isOnScreen: false, desktop: true
        ))

        let start = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(LAAAtelierIrisMotion.formattedElapsed(since: start, now: start.addingTimeInterval(65)), "1:05")
        XCTAssertEqual(LAAAtelierIrisMotion.formattedElapsed(since: start, now: start.addingTimeInterval(-10)), "0:00")
    }

    func testStudioRequestViewGatesLoadAndActivePollingOnTabAndLifecycle() {
        XCTAssertTrue(LAAStudioRequestView.shouldLoad(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true
        ))
        XCTAssertFalse(LAAStudioRequestView.shouldLoad(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: false
        ))
        XCTAssertFalse(LAAStudioRequestView.shouldLoad(
            scenePhase: .background, isOnScreen: true, desktop: false, tabActive: true
        ))
        XCTAssertFalse(LAAStudioRequestView.shouldLoad(
            scenePhase: .inactive, isOnScreen: true, desktop: false, tabActive: true
        ))
        XCTAssertTrue(LAAStudioRequestView.shouldLoad(
            scenePhase: .inactive, isOnScreen: true, desktop: true, tabActive: true
        ))
        XCTAssertFalse(LAAStudioRequestView.shouldLoad(
            scenePhase: .inactive, isOnScreen: false, desktop: true, tabActive: true
        ))

        XCTAssertTrue(LAAStudioRequestView.shouldPoll(
            recordActive: true, scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true
        ))
        XCTAssertFalse(LAAStudioRequestView.shouldPoll(
            recordActive: false, scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true
        ))
        XCTAssertFalse(LAAStudioRequestView.shouldPoll(
            recordActive: true, scenePhase: .active, isOnScreen: true, desktop: false, tabActive: false
        ))
        XCTAssertFalse(LAAStudioRequestView.shouldPoll(
            recordActive: true, scenePhase: .background, isOnScreen: true, desktop: false, tabActive: true
        ))
    }

    private func project(driveURL: String? = nil, deliveredRevision: Int? = nil,
                         pages: [LAAStudioPage] = [], assets: [LAAStudioAsset]? = nil) -> LAAStudioProject {
        .init(id: "work-1", title: "Work title", revision: 1, pages: pages, assets: assets,
              syncedAt: nil, driveUrl: driveURL, deliveredRevision: deliveredRevision)
    }
}
#endif
