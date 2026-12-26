#if LAA_BUILD
import ImageIO
import LAAKit
import SwiftUI
import XCTest
@testable import Conduit

@MainActor
final class LAAWorkTests: XCTestCase {
    private func session(_ id: String, name: String, parent: String? = nil,
                         updated: String, phase: String = "running", requested: [String: String] = [:],
                         observed: [String: String]? = nil) throws -> LAAWorkSession {
        let json: [String: Any] = [
            "id": id, "name": name, "nameSource": "owner", "requestId": id,
            "parentId": parent as Any? ?? NSNull(), "workspaceId": "ws_test",
            "profile": "test", "requested": requested, "observed": observed as Any? ?? NSNull(),
            "phase": phase, "createdAt": updated, "updatedAt": updated,
            "events": ["lastSeq": 1, "oldestSeq": 1, "cursor": "cursor"]
        ]
        return try JSONDecoder().decode(LAAWorkSession.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testWorkListKeepsTheLAAProjectItsChildrenAndPinnedSessions() throws {
        func row(_ id: String, project: String?, cwd: String?, parent: String? = nil,
                 favorite: Bool? = nil) throws -> LAAWorkSession {
            var json: [String: Any] = [
                "id": id, "name": id, "nameSource": "owner", "requestId": id,
                "parentId": parent as Any? ?? NSNull(), "workspaceId": "ws_test",
                "profile": "test", "requested": [:], "observed": NSNull(),
                "phase": "running", "createdAt": "2026-11-03T00:00:00Z", "updatedAt": "2026-11-03T00:00:00Z",
                "events": ["lastSeq": 1, "oldestSeq": 1, "cursor": "cursor"]
            ]
            if let project { json["projectId"] = project }
            if let cwd { json["cwd"] = cwd }
            if let favorite { json["favorite"] = favorite }
            return try JSONDecoder().decode(LAAWorkSession.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let projects = try JSONDecoder().decode([LAAWorkProject].self, from: JSONSerialization.data(withJSONObject: [
            ["id": "proj_laa", "name": "LAA"], ["id": "proj_other", "name": "Hermes"],
        ]))
        let sessions = try [
            row("project", project: "proj_laa", cwd: "/Users/laa"),
            row("rootcwd", project: "proj_other", cwd: "/Users/laa"),
            row("child", project: "proj_other", cwd: "/Users/laa/.paseo/worktrees/x", parent: "project"),
            row("oldworktree", project: "proj_other", cwd: "/Users/laa/work/old-20261018"),
            row("pinned", project: "proj_other", cwd: "/Users/laa/dev/hp", favorite: true),
        ]
        XCTAssertEqual(LAAWorkSessionScope.default(sessions, projects: projects).map(\.id),
                       ["project", "rootcwd", "child", "pinned"])
    }

    func testRoutineReadsMissingObservationsAsUnknown() throws {
        let data = Data(#"{"items":[{"id":"job:a","name":"Daily","schedule":"daily","nextRunAt":null,"lastRunAt":null,"result":null}],"nextCursor":null}"#.utf8)
        let page = try JSONDecoder().decode(LAAWorkPage<LAAWorkRoutine>.self, from: data)
        XCTAssertEqual(page.items.first?.name, "Daily")
        XCTAssertNil(page.items.first?.nextRunAt)
        XCTAssertNil(page.items.first?.lastRunAt)
        XCTAssertNil(page.items.first?.result)
    }

    func testRoutinePageKeepsTheBridgeFetchTime() throws {
        let data = Data(#"{"items":[],"nextCursor":null,"fetchedAt":"2026-11-02T12:00:00.000Z"}"#.utf8)
        let page = try JSONDecoder().decode(LAAWorkPage<LAAWorkRoutine>.self, from: data)
        let fetched = try XCTUnwrap(LAAWorkFreshness.date(page.fetchedAt))
        XCTAssertEqual(fetched.timeIntervalSince1970, 1_793_620_800, accuracy: 0.001)
    }

    func testRoutineFreshnessUsesTheBridgeWindow() {
        let fetched = Date(timeIntervalSince1970: 1_793_620_800)
        XCTAssertFalse(LAAWorkFreshness.isStale(fetched, now: fetched.addingTimeInterval(59)))
        XCTAssertFalse(LAAWorkFreshness.isStale(fetched, now: fetched.addingTimeInterval(60)))
        XCTAssertTrue(LAAWorkFreshness.isStale(fetched, now: fetched.addingTimeInterval(61)))
        XCTAssertFalse(LAAWorkFreshness.isStale(nil))
        XCTAssertEqual(LAAWorkFreshness.date("2026-11-02T12:00:00Z"), fetched)
        XCTAssertNil(LAAWorkFreshness.date(nil))
        XCTAssertNil(LAAWorkFreshness.date(""))
    }

    func testFavouritesComeFirstAndArchivedOrWorktreeFieldsDecode() throws {
        let older = try session("o", name: "古い", updated: "2026-10-01T00:00:00Z")
        let newer = try session("n", name: "新しい", updated: "2026-10-03T00:00:00Z")
        let pinnedData = Data(#"{"id":"f","name":"ピン","requestId":"f","workspaceId":"home","profile":"opus-high","phase":"running","createdAt":"2026-09-01T00:00:00Z","updatedAt":"2026-09-01T00:00:00Z","events":{"lastSeq":1,"oldestSeq":1,"cursor":"c"},"favorite":true,"archivedAt":null,"mode":"bypass","fast":true,"worktree":false}"#.utf8)
        let pinned = try JSONDecoder().decode(LAAWorkSession.self, from: pinnedData)
        let rows = LAAWorkSessionOrder.rows([older, pinned, newer])
        XCTAssertEqual(rows.pinned.map(\.id), ["f"])
        XCTAssertEqual(rows.recent.map(\.id), ["n", "o"])
        XCTAssertTrue(pinned.isFavorite)
        XCTAssertFalse(pinned.isArchived)
        XCTAssertEqual(pinned.fast, true)
        XCTAssertFalse(older.isFavorite, "an older Bridge omits the field")
    }

    func testModelLabelsAndSavedFavouritesRoundTrip() throws {
        let data = Data(#"{"profiles":[{"id":"opus-high","label":"Claude Opus 5.5","provider":"claude","model":"claude-opus-5-5","effort":"high","fast":true},{"id":"sol-xhigh","label":"GPT-6.1 Terra","provider":"codex","model":"gpt-6.1-terra","effort":"xhigh","fast":true}],"defaultProfile":"opus-high","defaultMode":"bypass"}"#.utf8)
        let options = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: data)
        XCTAssertEqual(LAAWorkSessionStyle.profileLabel(options.profiles[0]), "Opus 5.5 High")
        XCTAssertEqual(LAAWorkSessionStyle.profileLabel(options.profiles[0], fast: true), "Opus 5.5 High · Fast")
        XCTAssertEqual(LAAWorkSessionStyle.profileLabel(options.profiles[1]), "GPT-6.1 Terra XHigh")
        XCTAssertEqual(LAAWorkSessionStyle.shortLabel("DeepSeek V4.1-Flash-1017"), "DeepSeek V4.1-Flash")
        let saved = [LAAWorkModelFavorite(profile: "opus-high", fast: true), LAAWorkModelFavorite(profile: "sol-xhigh", fast: false)]
        XCTAssertEqual(LAAWorkModelPreferences.decode(LAAWorkModelPreferences.encode(saved)), saved)
        XCTAssertEqual(LAAWorkModelPreferences.decode("not json"), [])
    }

    func testMissingObservationIsNotTreatedAsMatchOrMismatch() throws {
        let requested = ["provider": "dsh", "model": "expected", "effort": "high"]
        let missing = try session("a", name: "a", updated: "1", requested: requested)
        let mismatched = try session("b", name: "b", updated: "2", requested: requested,
                                     observed: ["provider": "dsh", "model": "different"])
        XCTAssertFalse(missing.modelMismatch)
        XCTAssertFalse(missing.runtimeVerified ?? false)
        XCTAssertTrue(mismatched.modelMismatch)
    }

    func testDecisionShortcutRequiresReportedPendingWorkOrDecisionPhase() throws {
        func decode(_ phase: String, pending: Int?) throws -> LAAWorkSession {
            var json: [String: Any] = ["id": "s", "name": "Session", "requestId": "s", "workspaceId": "ws",
                                       "profile": "test", "phase": phase, "createdAt": "1", "updatedAt": "1",
                                       "events": ["lastSeq": 1, "oldestSeq": 1, "cursor": "c"]]
            if let pending { json["pending"] = ["count": pending] }
            return try JSONDecoder().decode(LAAWorkSession.self, from: JSONSerialization.data(withJSONObject: json))
        }
        XCTAssertTrue(try decode("awaiting_decision", pending: nil).needsDecision)
        XCTAssertTrue(try decode("running", pending: 1).needsDecision)
        XCTAssertFalse(try decode("running", pending: 0).needsDecision)
        XCTAssertFalse(try decode("awaiting_review", pending: nil).needsDecision)
    }

    func testInstructionEditingRequiresBodyFromServer() throws {
        let old = try JSONDecoder().decode(LAAWorkProject.self, from: Data(#"{"id":"p","name":"旧","etag":"\"1\""}"#.utf8))
        let new = try JSONDecoder().decode(LAAWorkProject.self, from: Data(#"{"id":"p","name":"新","etag":"\"2\"","instructions":"共有"}"#.utf8))
        XCTAssertFalse(old.hasInstructionBody)
        XCTAssertTrue(new.hasInstructionBody)
        XCTAssertEqual(new.instructions, "共有")
    }

    func testLegacyProjectReferenceCanOnlyBeClearedExplicitly() throws {
        let encoder = JSONEncoder()
        let rename = LAAWorkProjectChanges(name: "名前", instructions: nil)
        let untouched = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(rename)) as? [String: Any])
        XCTAssertNil(untouched["instructionRef"])
        XCTAssertNil(untouched["instructions"])

        let remove = LAAWorkProjectChanges(name: "名前", instructions: "本文", clearInstructionRef: true)
        let cleared = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(remove)) as? [String: Any])
        XCTAssertTrue(cleared["instructionRef"] is NSNull)
        XCTAssertEqual(cleared["instructions"] as? String, "本文")
        let restored = try JSONDecoder().decode(LAAWorkProjectChanges.self, from: encoder.encode(remove))
        XCTAssertTrue(restored.clearInstructionRef)
    }

    func testInterruptedIntentRestoresExactRequestAndKeyWithoutResending() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("work-drafts.json")
        let key = LAAWorkDrafts.key(deviceID: "device-a", target: "new-session")
        let other = LAAWorkDrafts.key(deviceID: "device-b", target: "new-session")
        let payload = Data(#"{"prompt":"日本語","requestId":"request-1","workspaceId":"ws-1"}"#.utf8)
        let idempotency = try XCTUnwrap(LAABridgeIdempotencyKey(restoring: "intent-1"))
        let first = ComposerDraftStore(capacity: .max, fileURL: url)
        XCTAssertTrue(first.save(.init(text: "日本語", attachments: []), for: key))
        _ = try XCTUnwrap(LAAWorkDrafts.reserve(first, key: key, text: "日本語", body: payload, idempotency: idempotency))
        XCTAssertNil(LAAWorkDrafts.reserve(first, key: key, text: "重複", body: payload, idempotency: idempotency))

        let restored = ComposerDraftStore(capacity: .max, fileURL: url)
        let item = try XCTUnwrap(LAAWorkDrafts.pending(restored, key: key))
        let request = try XCTUnwrap(LAAWorkDrafts.request(item))
        XCTAssertEqual(restored.unknownSubmissions.count, 1)
        XCTAssertEqual(request.0, payload)
        XCTAssertEqual(request.1.value, "intent-1")
        XCTAssertNil(LAAWorkDrafts.pending(restored, key: other))
        XCTAssertEqual(item.draft.text, "日本語")
    }

    func testOldUnknownIntentCanBeReadButCannotBeRepeatedAfterRetentionWindow() throws {
        let store = ComposerDraftStore(capacity: .max)
        let key = LAAWorkDrafts.key(deviceID: "device-a", target: "message:session")
        let reserved = Date(timeIntervalSince1970: 1_800_000_000)
        let payload = Data(#"{"message":"continued"}"#.utf8)
        let idempotency = try XCTUnwrap(LAABridgeIdempotencyKey(restoring: "intent-2"))
        let item = try XCTUnwrap(LAAWorkDrafts.reserve(store, key: key, text: "continued", body: payload,
                                                       idempotency: idempotency, now: reserved))
        XCTAssertTrue(LAAWorkDrafts.canRepeat(item, now: reserved.addingTimeInterval(5 * 24 * 60 * 60)))
        XCTAssertFalse(LAAWorkDrafts.canRepeat(item, now: reserved.addingTimeInterval(6 * 24 * 60 * 60)))
        XCTAssertFalse(LAAWorkDrafts.canRepeat(item, now: reserved.addingTimeInterval(-1)))
        XCTAssertEqual(LAAWorkDrafts.request(item)?.0, payload)

        var oldItem = item
        oldItem.groupOutboundText = String(decoding: payload, as: UTF8.self)
        XCTAssertFalse(LAAWorkDrafts.canRepeat(oldItem, now: reserved))
        XCTAssertEqual(LAAWorkDrafts.request(oldItem)?.0, payload)
    }

    func testUnresolvedLaunchesKeepTheirIdentityWithoutBlockingIndependentNewWork() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("work-drafts.json")
        let key = LAAWorkDrafts.key(deviceID: "device-a", target: "launch-session")
        var store = ComposerDraftStore(capacity: .max, fileURL: url)
        var saved: [(UUID, Data, String)] = []
        for n in 0..<3 {
            let body = Data("{\"requestId\":\"failed-\(n)\",\"prompt\":\"saved \(n)\"}".utf8)
            let token = try XCTUnwrap(LAABridgeIdempotencyKey(restoring: "launch-\(n)"))
            let item = try XCTUnwrap(LAAWorkDrafts.reserve(store, key: key, text: "saved \(n)", body: body,
                                                        idempotency: token, independentLaunch: true))
            store.markSubmissionUnknown(item.id)
            XCTAssertNil(LAAWorkDrafts.reserve(store, key: key, text: "duplicate", body: body,
                                              idempotency: token, independentLaunch: true))
            saved.append((item.id, body, token.value))
        }
        let successBody = Data(#"{"requestId":"new-work","prompt":"new independent request"}"#.utf8)
        let success = try XCTUnwrap(LAAWorkDrafts.reserve(store, key: key, text: "new independent request", body: successBody,
            idempotency: LAABridgeIdempotencyKey(), independentLaunch: true))
        XCTAssertTrue(store.finishSubmission(success.id, restoring: false))
        XCTAssertTrue(store.save(.init(text: "next draft", attachments: []), for: key))
        store = ComposerDraftStore(capacity: .max, fileURL: url)
        XCTAssertEqual(store.submissions.count, 3)
        XCTAssertEqual(store.draft(for: key).text, "next draft")
        for (id, body, token) in saved {
            let item = try XCTUnwrap(store.submissions.first { $0.id == id })
            XCTAssertEqual(LAAWorkDrafts.request(item)?.0, body)
            XCTAssertEqual(LAAWorkDrafts.request(item)?.1.value, token)
        }
        let next = try XCTUnwrap(LAAWorkDrafts.reserve(store, key: key, text: "after restart", body: Data(#"{"requestId":"after-restart"}"#.utf8),
            idempotency: LAABridgeIdempotencyKey(), independentLaunch: true))
        XCTAssertTrue(store.finishSubmission(next.id, restoring: false))
        XCTAssertEqual(store.submissions.map(\.id), saved.map { $0.0 })
        // This exception applies only to new sessions, never another chat's send.
        XCTAssertNil(LAAWorkDrafts.reserve(store, key: LAAWorkDrafts.key(deviceID: "device-a", target: "message:existing"),
            text: "guard", body: successBody, idempotency: LAABridgeIdempotencyKey(), independentLaunch: true))
    }

    func testServerRefusalsAndUnknownOutcomesAreDistinguished() {
        func error(_ status: Int, _ code: String) -> LAABridgeHTTPError {
            LAABridgeHTTPError(status: status, code: code, message: nil, retryable: nil,
                               details: nil, requestId: nil, currentETag: nil)
        }
        XCTAssertFalse(LAAWorkHTTP.outcomeUnknown(error(409, "pending_decision_requires_reply")))
        XCTAssertFalse(LAAWorkHTTP.outcomeUnknown(error(409, "session_busy")))
        XCTAssertTrue(LAAWorkHTTP.outcomeUnknown(error(409, "idempotency_outcome_unknown")))
        XCTAssertTrue(LAAWorkHTTP.outcomeUnknown(error(409, "send_outcome_unknown")))
        XCTAssertTrue(LAAWorkHTTP.outcomeUnknown(error(409, "message_id_conflict")))
        XCTAssertFalse(LAAWorkHTTP.outcomeUnknown(error(409, "message_limit_reached")))
        XCTAssertTrue(LAAWorkHTTP.outcomeUnknown(error(503, "delegation_timeout")))
        XCTAssertTrue(LAAWorkHTTP.isVersionConflict(error(412, "version_mismatch")))
    }

    func testProjectConflictRecordSurvivesUntilTheOwnerChooses() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rejected = UUID()
        let unknown = UUID()
        XCTAssertFalse(LAAWorkConflictJournal.contains(rejected, in: folder))
        XCTAssertTrue(LAAWorkConflictJournal.mark(rejected, in: folder))
        XCTAssertTrue(LAAWorkConflictJournal.contains(rejected, in: folder))
        XCTAssertFalse(LAAWorkConflictJournal.contains(unknown, in: folder))
        LAAWorkConflictJournal.clear(rejected, in: folder)
        XCTAssertFalse(LAAWorkConflictJournal.contains(rejected, in: folder))
    }
    func testSessionTreesKeepChildrenUnderParentsAndHandleCycles() throws {
        let parent = try session("p", name: "親", updated: "1")
        let child = try session("c", name: "子", parent: "p", updated: "3")
        let sibling = try session("s", name: "別", updated: "2")
        XCTAssertEqual(LAAWorkSessionOrder.rows([child, sibling, parent]).recent.map(\.id), ["s", "p", "c"])
        XCTAssertEqual(LAAWorkSessionOrder.depth(child, in: [child, parent]), 1)
        let cycle = try session("p", name: "親", parent: "c", updated: "1")
        XCTAssertEqual(Set(LAAWorkSessionOrder.rows([cycle, child]).recent.map(\.id)), ["p", "c"])
    }

    func testChildrenFoldUnderTheirParentUntilOpened() throws {
        let parent = try session("p", name: "親", updated: "1")
        let child = try session("c", name: "子", parent: "p", updated: "2")
        let grandchild = try session("g", name: "孫", parent: "c", updated: "3")
        let other = try session("o", name: "別", updated: "0")
        let rows = [parent, child, grandchild, other]
        XCTAssertEqual(LAAWorkSessionOrder.visible(rows, expanded: []).map(\.id), ["p", "o"])
        XCTAssertEqual(LAAWorkSessionOrder.visible(rows, expanded: ["p"]).map(\.id), ["p", "c", "o"])
        XCTAssertEqual(LAAWorkSessionOrder.visible(rows, expanded: ["p", "c"]).map(\.id), ["p", "c", "g", "o"])
        XCTAssertEqual(LAAWorkSessionOrder.visible(rows, expanded: ["c"]).map(\.id), ["p", "o"], "A closed grandparent hides everything below it")
        let tree = LAAWorkSessionOrder.descendants(rows)
        XCTAssertEqual(tree["p"]?.map(\.id), ["c", "g"])
        XCTAssertEqual(tree["c"]?.map(\.id), ["g"])
        XCTAssertNil(tree["o"])
        let orphan = try session("x", name: "親なし", parent: "archived", updated: "1")
        XCTAssertEqual(LAAWorkSessionOrder.visible([orphan], expanded: []).map(\.id), ["x"], "A child whose parent is not listed stays visible")
        let cycle = try session("p", name: "親", parent: "c", updated: "1")
        XCTAssertEqual(LAAWorkSessionOrder.descendants([cycle, child])["p"]?.map(\.id), ["c"])
    }

    func testProjectArchiveFieldDecodes() throws {
        let older = try JSONDecoder().decode(LAAWorkProject.self, from: Data(#"{"id":"prj_1","name":"旧"}"#.utf8))
        XCTAssertFalse(older.isArchived, "an older Bridge omits the field")
        let archived = try JSONDecoder().decode(LAAWorkProject.self, from: Data(#"{"id":"prj_2","name":"済","archivedAt":"2026-11-05T00:00:00Z"}"#.utf8))
        XCTAssertTrue(archived.isArchived)
    }

    func testDeviceScopedSessionCacheRestoresBeforeAnyNetworkRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("drafts.json")
        let directory = folder.appendingPathComponent("session-cache-v2")
        let row = try session("p", name: "保存済み", updated: "1")
        let store = ComposerDraftStore(capacity: .max, fileURL: url)
        let cache = LAAWorkSessionCacheStore(directory: directory)
        cache.save([row], store: store, device: "a", target: "list")
        cache.flush()
        // A relaunch: a fresh cache and store read the snapshot from its own file.
        let restored = ComposerDraftStore(capacity: .max, fileURL: url)
        let relaunched = LAAWorkSessionCacheStore(directory: directory)
        let rows = relaunched.read([LAAWorkSession].self, store: restored, device: "a", target: "list")
        XCTAssertEqual(rows?.first?.name, "保存済み")
        XCTAssertNil(relaunched.read([LAAWorkSession].self, store: restored, device: "b", target: "list"))
        XCTAssertTrue(restored.keys.isEmpty, "snapshots are not drafts")
    }

    func testPhonePlanIdentitySurvivesLinksToOtherTabsBeforeAndAfterPlanNavigation() throws {
        let route = LAAWorkLinkRequest()
        let initial = route.planGeneration
        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "laa://work/decisions"))))
        XCTAssertEqual(route.planGeneration, initial)

        let event = try XCTUnwrap(URL(string: "hortensia://today/events/abc?calendar=primary"))
        XCTAssertTrue(route.open(event))
        let opened = route.planGeneration
        XCTAssertNotEqual(opened, initial)
        XCTAssertEqual(route.calendarEvent?.id, "abc")
        for link in ["laa://chat/all-staff", "laa://brain", "hortensia://drive", "laa://work/sessions"] {
            let previous = route.generation
            XCTAssertTrue(route.open(try XCTUnwrap(URL(string: link))))
            XCTAssertNotEqual(route.generation, previous)
            XCTAssertEqual(route.planGeneration, opened, link)
            XCTAssertNil(route.calendarEvent)
        }

        XCTAssertTrue(route.open(event))
        XCTAssertNotEqual(route.planGeneration, opened)
        let reopened = route.planGeneration
        XCTAssertTrue(route.open(event))
        XCTAssertNotEqual(route.planGeneration, reopened, "Consecutive taps on the same event must still reopen it")
        let lastEvent = route.planGeneration
        let initialFocus = route.focusGeneration
        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "laa://today/payments"))))
        XCTAssertNotEqual(route.planGeneration, lastEvent)
        XCTAssertEqual(route.focusGeneration, initialFocus)
        let payments = route.planGeneration
        // Legacy and canonical Focus links route to Focus without resetting Plan's root identity.
        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "laa://today/goals"))))
        XCTAssertEqual(route.planGeneration, payments)
        XCTAssertNotEqual(route.focusGeneration, initialFocus)
        let legacyFocus = route.focusGeneration
        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "laa://focus/goals"))))
        XCTAssertEqual(route.planGeneration, payments)
        XCTAssertNotEqual(route.focusGeneration, legacyFocus)
        XCTAssertFalse(route.open(try XCTUnwrap(URL(string: "https://today/events/abc"))))
        XCTAssertEqual(route.planGeneration, payments)
    }

    func testPhoneSessionLinkDoesNotReopenOnBackOrSectionReentry() async throws {
        let route = LAAWorkLinkRequest()
        let url = try XCTUnwrap(URL(string: "hortensia://work/sessions/ses_0123456789abcdef"))
        for _ in 0..<2 {
            XCTAssertTrue(route.open(url))
            XCTAssertNotNil(route.claim("work.hub"))
            for expected in [LAAWorkLinkRequest.PhoneSessionLink.open("ses_0123456789abcdef"), .ignored, .ignored] {
                let result = await route.resolvePhoneSessionLink(generation: route.generation) { _ in
                    XCTFail("Direct links must not fetch the session list")
                    return nil
                }
                XCTAssertEqual(result, expected)
            }
        }
    }

    func testPhoneSessionManualChoiceSupersedesDelegateLookupUntilNextTap() async throws {
        let route = LAAWorkLinkRequest()
        let url = try XCTUnwrap(URL(string: "hortensia://work/sessions/slow-agent"))
        for outcome in ["success", "missing", "failure"] {
            XCTAssertTrue(route.open(url))
            XCTAssertNotNil(route.claim("work.hub"))
            let result = await route.resolvePhoneSessionLink(generation: route.generation) { _ in
                route.dismissPhoneSessionLink()
                if outcome == "failure" { throw URLError(.timedOut) }
                return outcome == "missing" ? nil : "obsolete"
            }
            XCTAssertEqual(result, .ignored, outcome)
            let replay = await route.resolvePhoneSessionLink(generation: route.generation) { _ in
                XCTFail("Back must not retry a manually superseded link")
                return nil
            }
            XCTAssertEqual(replay, .ignored)
        }
        XCTAssertTrue(route.open(url))
        let fresh = await route.resolvePhoneSessionLink(generation: route.generation) { _ in "fresh" }
        XCTAssertEqual(fresh, .open("fresh"))
    }

    func testPhoneSessionManualChoiceDoesNotConsumeAnotherWidgetTapOrConsumer() throws {
        let route = LAAWorkLinkRequest()
        let url = try XCTUnwrap(URL(string: "laa://work/sessions"))
        XCTAssertTrue(route.open(url))
        let original = route.generation
        route.dismissPhoneSessionLink()
        XCTAssertFalse(route.claimPhoneSessionsList(generation: original))
        XCTAssertEqual(route.claim("work.hub"), url)
        XCTAssertTrue(route.open(url))
        XCTAssertFalse(route.claimPhoneSessionsList(generation: original))
        XCTAssertTrue(route.claimPhoneSessionsList(generation: route.generation))
        XCTAssertFalse(route.claimPhoneSessionsList(generation: route.generation))
    }

    func testPhoneSessionLinkRejectsStaleDelegateResultsAndResumesCancellation() async throws {
        let route = LAAWorkLinkRequest()
        let url = try XCTUnwrap(URL(string: "laa://work/sessions/agent-from-paseo"))
        XCTAssertTrue(route.open(url))
        let original = route.generation
        let stale = await route.resolvePhoneSessionLink(generation: original) { target in
            XCTAssertEqual(target, "agent-from-paseo")
            XCTAssertTrue(route.open(url))
            return "obsolete"
        }
        XCTAssertEqual(stale, .ignored)
        let cancelled = await route.resolvePhoneSessionLink(generation: route.generation) { _ in
            throw CancellationError()
        }
        XCTAssertEqual(cancelled, .ignored)
        let resumed = await route.resolvePhoneSessionLink(generation: route.generation) { _ in "resolved" }
        XCTAssertEqual(resumed, .open("resolved"))
        let replay = await route.resolvePhoneSessionLink(generation: route.generation) { _ in
            XCTFail("Returning to Sessions must not repeat the delegate lookup")
            return nil
        }
        XCTAssertEqual(replay, .ignored)
    }

    #if DEBUG && !targetEnvironment(macCatalyst)
    func testPhoneProjectManualChoiceSuppressesLateSuccessAndFailureAcrossReentry() async throws {
        let route = LAAWorkLinkRequest()
        let bridge = LAABridgeSession(statusForTesting: .paired)
        let url = try XCTUnwrap(URL(string: "hortensia://work/projects/prj_0123456789ab"))
        for fails in [false, true] {
            XCTAssertTrue(route.open(url))
            XCTAssertNotNil(route.claim("work.hub"))
            let stale = try await route.resolvePhoneProjectLink(generation: route.generation, bridge: bridge) { id in
                route.dismissPhoneProjectLink()
                if fails { throw URLError(.timedOut) }
                return LAAWorkProject(id: id, name: "Old link")
            }
            XCTAssertNil(stale)
            let replay = try await route.resolvePhoneProjectLink(generation: route.generation, bridge: bridge) { _ in
                XCTFail("Back or section re-entry must not retry a dismissed link")
                throw URLError(.badURL)
            }
            XCTAssertNil(replay)
        }
    }

    func testPhoneProjectRepeatedTapSurvivesStaleResultAndCancellationThenOpensOnce() async throws {
        let route = LAAWorkLinkRequest()
        let bridge = LAABridgeSession(statusForTesting: .paired)
        let url = try XCTUnwrap(URL(string: "laa://work/projects/prj_0123456789ab"))
        XCTAssertTrue(route.open(url))
        let stale = try await route.resolvePhoneProjectLink(generation: route.generation, bridge: bridge) { id in
            XCTAssertTrue(route.open(url))
            return LAAWorkProject(id: id, name: "First tap")
        }
        XCTAssertNil(stale)
        let cancelled = try await route.resolvePhoneProjectLink(generation: route.generation, bridge: bridge) { _ in
            throw CancellationError()
        }
        XCTAssertNil(cancelled)
        var reads = 0
        for expected in ["Second tap", nil] {
            let result = try await route.resolvePhoneProjectLink(generation: route.generation, bridge: bridge) { id in
                reads += 1
                XCTAssertEqual(id, "prj_0123456789ab")
                return LAAWorkProject(id: id, name: "Second tap")
            }
            XCTAssertEqual(result?.name, expected)
        }
        XCTAssertEqual(reads, 1)
    }
    #endif

    func testNotificationLinksPreserveCalendarIdentityAndValidateSessionRoute() throws {
        let route = LAAWorkLinkRequest()
        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "laa://today/events/same-id?calendar=team%40example.com"))))
        XCTAssertEqual(route.calendarEvent?.id, "same-id")
        XCTAssertEqual(route.calendarEvent?.calendarID, "team@example.com")
        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "laa://today/events/same-id"))))
        XCTAssertNil(route.calendarEvent)
        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "laa://work/sessions/ses_0123456789abcdef"))))
        XCTAssertEqual(route.sessionID, "ses_0123456789abcdef")
        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "laa://work/sessions/agent-from-paseo"))))
        XCTAssertEqual(route.sessionTarget, "agent-from-paseo")
        XCTAssertNil(route.sessionID)
        XCTAssertFalse(route.open(try XCTUnwrap(URL(string: "https://example.com/work"))))
    }

    func testCalendarDeepLinkRoundTripPreservesGoogleIdentifierCharacters() throws {
        let route = LAAWorkLinkRequest()
        let values = [
            ("invite_123@google.com", "owner@example.test"),
            ("holiday_123", "ja.japanese#holiday@group.v.calendar.google.com"),
            ("event+with_under_score@google.com", "team+calendar_123@group.calendar.google.com")
        ]
        let segmentCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_~."))
        for (event, calendar) in values {
            var link = URLComponents()
            link.scheme = "laa"; link.host = "today"
            link.percentEncodedPath = "/events/" + (try XCTUnwrap(event.addingPercentEncoding(withAllowedCharacters: segmentCharacters)))
            link.queryItems = [URLQueryItem(name: "calendar", value: calendar)]
            let url = try XCTUnwrap(link.url)
            XCTAssertTrue(route.open(url))
            XCTAssertEqual(route.calendarEvent?.id, event)
            XCTAssertEqual(route.calendarEvent?.calendarID, calendar)
        }
        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "laa://today/events/event%2B_uid%40google.com?calendar=team%2Bname%23holiday%40group.calendar.google.com"))))
        XCTAssertEqual(route.calendarEvent?.id, "event+_uid@google.com")
        XCTAssertEqual(route.calendarEvent?.calendarID, "team+name#holiday@group.calendar.google.com")
    }

    func testImageDraftAndExactRequestSurviveUncertainSubmission() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("draft.json")
        let key = LAAWorkDrafts.key(deviceID: "a", target: "message:p")
        let image = Attachment(id: "image-1", name: "画像", uri: "data:image/jpeg;base64,YWJj", mimeType: "image/jpeg", kind: .image)
        let store = ComposerDraftStore(capacity: .max, fileURL: url)
        let payload = Data(#"{"message":"確認","images":[{"data":"YWJj","mimeType":"image/jpeg"}]}"#.utf8)
        let item = try XCTUnwrap(LAAWorkDrafts.reserve(store, key: key, text: "確認", body: payload,
                                                      idempotency: LAABridgeIdempotencyKey(), attachments: [image]))
        store.markSubmissionUnknown(item.id)
        let restored = ComposerDraftStore(capacity: .max, fileURL: url)
        let pending = try XCTUnwrap(LAAWorkDrafts.pending(restored, key: key))
        XCTAssertEqual(LAAWorkDrafts.request(pending)?.0, payload)
        XCTAssertEqual(pending.draft.attachments.first?.uri, image.uri)
        XCTAssertTrue(restored.finishSubmission(pending.id, restoring: true))
        XCTAssertEqual(restored.draft(for: key).attachments.first?.id, "image-1")
    }

    func testChatScheduledSectionNeverCallsAnUnreadListEmpty() {
        XCTAssertEqual(LAAChatsCron.loadState(.ready, connected: true), .ready)
        XCTAssertEqual(LAAChatsCron.loadState(.loading, connected: true), .loading)
        XCTAssertEqual(LAAChatsCron.loadState(.idle, connected: true), .loading)
        XCTAssertEqual(LAAChatsCron.loadState(.loading, connected: false), .offline)
        XCTAssertEqual(LAAChatsCron.loadState(.failed("x"), connected: true), .failed(LAACopy.chatsCronUnavailable))
        XCTAssertTrue(LAACopy.chatsCronUnavailable.contains("読み込めません"))
        XCTAssertNotEqual(LAACopy.chatsCronUnavailable, LAACopy.chatsCronNone)
    }

    /// Stands in for a bridge or client instance: only its identity matters,
    /// and a re-created connection is a new object.
    private func cronConnection(_ object: NSObject, dashboard: UUID?,
                                profile: String = "laa-monet",
                                kind: CronJobsConnection.Kind = .dashboard) -> CronJobsConnection {
        CronJobsConnection(kind: kind,
                           owner: CronJobsOwner(dashboardID: dashboard, profile: profile),
                           object: object)
    }

    func testCronReadPublishesOnlyForTheConnectionItReadThrough() {
        let macA = UUID(uuidString: "11111111-1111-1111-1111-111111111111")
        let macB = UUID(uuidString: "22222222-2222-2222-2222-222222222222")
        let bridgeA = NSObject()
        let bridgeAReplaced = NSObject()
        let connection = cronConnection(bridgeA, dashboard: macA)
        let reconnected = cronConnection(bridgeAReplaced, dashboard: macA)
        let otherDashboard = cronConnection(bridgeA, dashboard: macB)

        // A read for this connection is not started twice...
        XCTAssertFalse(CronJobsReadDecision.mayStart(loadingConnection: connection, connection: connection))
        // ...but a re-created bridge for the same dashboard and profile, or
        // another dashboard, is a different connection and may start.
        XCTAssertTrue(CronJobsReadDecision.mayStart(loadingConnection: connection, connection: reconnected))
        XCTAssertTrue(CronJobsReadDecision.mayStart(loadingConnection: connection, connection: otherDashboard))
        XCTAssertTrue(CronJobsReadDecision.mayStart(loadingConnection: nil, connection: connection))

        XCTAssertTrue(CronJobsReadDecision.mayPublish(connection: connection, activeConnection: connection,
                                                      generation: 1, currentGeneration: 1))
        // The same profile and dashboard through a replaced bridge: the old
        // answer belongs to a connection that no longer exists.
        XCTAssertFalse(CronJobsReadDecision.mayPublish(connection: connection, activeConnection: reconnected,
                                                       generation: 1, currentGeneration: 1))
        XCTAssertFalse(CronJobsReadDecision.mayPublish(connection: connection, activeConnection: otherDashboard,
                                                       generation: 1, currentGeneration: 1))
        // No connection at all, and a job deleted while the read was in flight.
        XCTAssertFalse(CronJobsReadDecision.mayPublish(connection: connection, activeConnection: nil,
                                                       generation: 1, currentGeneration: 1))
        XCTAssertFalse(CronJobsReadDecision.mayPublish(connection: connection, activeConnection: connection,
                                                       generation: 1, currentGeneration: 2))
    }

    func testCronDropReloadsForAReplacedBridgeButNotForAChangedOwner() {
        let macA = UUID(uuidString: "11111111-1111-1111-1111-111111111111")
        let bridgeA = NSObject()
        let bridgeAReplaced = NSObject()
        let connection = cronConnection(bridgeA, dashboard: macA)
        let reconnected = cronConnection(bridgeAReplaced, dashboard: macA)
        // Same dashboard and profile after a reconnect: read again there.
        XCTAssertTrue(CronJobsReadDecision.shouldReloadAfterDrop(owner: connection.owner, activeOwner: reconnected.owner))
        // Switched away or offline: the owner now on screen has its own reader.
        XCTAssertFalse(CronJobsReadDecision.shouldReloadAfterDrop(owner: connection.owner,
                                                                 activeOwner: cronConnection(bridgeA, dashboard: UUID()).owner))
        XCTAssertFalse(CronJobsReadDecision.shouldReloadAfterDrop(owner: connection.owner, activeOwner: nil))
    }

    func testCronRowsShowOnlyForTheConnectionThatReadThem() {
        let macA = UUID(uuidString: "11111111-1111-1111-1111-111111111111")
        let bridgeA = NSObject()
        let bridgeAReplaced = NSObject()
        let connection = cronConnection(bridgeA, dashboard: macA)
        let reconnected = cronConnection(bridgeAReplaced, dashboard: macA)

        XCTAssertTrue(CronJobsReadDecision.showsRows(rowsConnection: connection, activeConnection: connection))
        // Same dashboard and profile through a re-created bridge: the old rows
        // are not this connection's, and the screen waits for its read.
        XCTAssertFalse(CronJobsReadDecision.showsRows(rowsConnection: connection, activeConnection: reconnected))
        XCTAssertFalse(CronJobsReadDecision.showsRows(rowsConnection: connection, activeConnection: nil))
        XCTAssertFalse(CronJobsReadDecision.showsRows(rowsConnection: nil, activeConnection: connection))
        // Hiding them while that read runs is a loading screen, not "no jobs".
        XCTAssertEqual(CronJobsReadDecision.phase(loadingConnection: reconnected, phaseConnection: reconnected,
                                                  phase: .loading, activeConnection: reconnected), .loading)
    }

    func testCronPhaseNeverBorrowsAnotherConnectionsRead() {
        let macA = UUID(uuidString: "11111111-1111-1111-1111-111111111111")
        let bridgeA = NSObject()
        let bridgeAReplaced = NSObject()
        let connection = cronConnection(bridgeA, dashboard: macA)
        let reconnected = cronConnection(bridgeAReplaced, dashboard: macA)

        XCTAssertEqual(CronJobsReadDecision.phase(loadingConnection: connection, phaseConnection: connection,
                                                  phase: .loading, activeConnection: connection), .loading)
        XCTAssertEqual(CronJobsReadDecision.phase(loadingConnection: nil, phaseConnection: connection,
                                                  phase: .failed("x"), activeConnection: connection), .failed("x"))
        XCTAssertEqual(CronJobsReadDecision.phase(loadingConnection: nil, phaseConnection: connection,
                                                  phase: .ready, activeConnection: connection), .ready)
        // A read still running for the replaced bridge must not spin the new one.
        XCTAssertEqual(CronJobsReadDecision.phase(loadingConnection: connection, phaseConnection: connection,
                                                  phase: .loading, activeConnection: reconnected), .idle)
        // An old connection's failure or readiness says nothing about the new one.
        XCTAssertEqual(CronJobsReadDecision.phase(loadingConnection: nil, phaseConnection: connection,
                                                  phase: .failed("x"), activeConnection: reconnected), .idle)
        XCTAssertEqual(CronJobsReadDecision.phase(loadingConnection: nil, phaseConnection: connection,
                                                  phase: .ready, activeConnection: reconnected), .idle)
        // A `loading` left behind by a read that no longer runs does not spin.
        XCTAssertEqual(CronJobsReadDecision.phase(loadingConnection: nil, phaseConnection: reconnected,
                                                  phase: .loading, activeConnection: reconnected), .idle)
        XCTAssertEqual(CronJobsReadDecision.phase(loadingConnection: nil, phaseConnection: connection,
                                                  phase: .failed("x"), activeConnection: nil), .idle)
    }

    func testChatCronPayloadOnlyCallsAnEmptyArrayEmpty() {
        func job(_ value: Any) -> CronJob? {
            guard let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
            return try? JSONDecoder().decode(CronJob.self, from: data)
        }
        var outcome = CronJobsPayload.decode(rows: [], decode: job)
        if case .jobs(let jobs, let skipped) = outcome {
            XCTAssertTrue(jobs.isEmpty)
            XCTAssertEqual(skipped, 0)
        } else { XCTFail("an empty array is the only empty schedule") }

        // No job array at all (a changed document) is a failed read.
        if case .jobs = CronJobsPayload.decode(rows: nil, decode: job) {
            XCTFail("a document without jobs is not an empty schedule")
        }
        // Every row undecodable is a changed shape, not an empty list.
        if case .jobs = CronJobsPayload.decode(rows: [["nope": 1], ["also": 2]], decode: job) {
            XCTFail("all rows failing must not read as no jobs")
        }
        // A mixed answer keeps the readable rows and says how many are missing.
        outcome = CronJobsPayload.decode(rows: [["id": "a", "enabled": true], ["id": 7]], decode: job)
        if case .jobs(let jobs, let skipped) = outcome {
            XCTAssertEqual(jobs.map(\.id), ["a"])
            XCTAssertEqual(skipped, 1)
        } else { XCTFail("a partial list stays a list") }
        XCTAssertTrue(LAACopy.chatsCronPartial(2).contains("2件"))
    }

    func testRoutinePageKeepsTheBridgesSkippedCount() throws {
        let partial = Data(#"{"items":[],"nextCursor":null,"skipped":3,"fetchedAt":"2026-11-02T12:00:00Z"}"#.utf8)
        let page = try JSONDecoder().decode(LAAWorkPage<LAAWorkRoutine>.self, from: partial)
        XCTAssertEqual(page.skipped, 3, "a partial list must not decode as a whole one")
        let whole = Data(#"{"items":[],"nextCursor":null}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(LAAWorkPage<LAAWorkRoutine>.self, from: whole).skipped)
    }

    func testAppliedModelAndFastComeFromTheDaemonNotTheRequest() throws {
        let data = Data(#"{"id":"s","name":"短い題名","nameSource":"agent","requestId":"s","workspaceId":"w","profile":"opus-xhigh","requested":{"provider":"claude","model":"claude-opus-5-5","effort":"xhigh"},"observed":{"provider":"claude","model":"claude-opus-5-5","effort":"xhigh"},"runtimeVerified":true,"observedFast":false,"capabilities":{"effort":true},"phase":"awaiting_review","createdAt":"2026-11-06T00:00:00Z","updatedAt":"2026-11-06T00:00:00Z","events":{"lastSeq":1,"oldestSeq":1,"cursor":"c"}}"#.utf8)
        let session = try JSONDecoder().decode(LAAWorkSession.self, from: data)
        let options = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(#"{"profiles":[{"id":"opus-xhigh","label":"Claude Opus 5.5","provider":"claude","model":"claude-opus-5-5","effort":"xhigh","fast":true},{"id":"opus-high","label":"Claude Opus 5.5","provider":"claude","model":"claude-opus-5-5","effort":"high","fast":true}],"defaultProfile":"opus-xhigh","defaultMode":"bypass"}"#.utf8))
        XCTAssertEqual(LAAWorkSessionStyle.appliedModel(session, options: options), "Opus 5.5 · XHigh")
        XCTAssertEqual(LAAWorkSessionStyle.effortChoices(session, options: options), ["high", "xhigh"])
        XCTAssertEqual(session.observedFast, false)
        XCTAssertEqual(session.capabilities?.effort, true)

        // No observation and no Fast value: the detail shows nothing rather
        // than presenting the request as the current setting.
        let unknown = try JSONDecoder().decode(LAAWorkSession.self, from: Data(#"{"id":"u","name":"u","requestId":"u","workspaceId":"w","profile":"opus-high","requested":{"provider":"claude","model":"claude-opus-5-5","effort":"high"},"observed":null,"observedFast":null,"capabilities":{"effort":false},"phase":"created","createdAt":"2026-11-06T00:00:00Z","updatedAt":"2026-11-06T00:00:00Z","events":{"lastSeq":1,"oldestSeq":1,"cursor":"c"}}"#.utf8))
        XCTAssertNil(LAAWorkSessionStyle.appliedModel(unknown, options: options))
        XCTAssertTrue(LAAWorkSessionStyle.effortChoices(unknown, options: options).isEmpty)
        XCTAssertNil(unknown.observedFast)
        XCTAssertEqual(unknown.capabilities?.effort, false)

        // Hide an incomplete applied model and keep the generic speaker name.
        let noEffort = try JSONDecoder().decode(LAAWorkSession.self, from: Data(#"{"id":"e","name":"e","requestId":"e","workspaceId":"w","profile":"opus-high","requested":{"provider":"claude","model":"claude-opus-5-5","effort":"high"},"observed":{"provider":"claude","model":"claude-opus-5-5"},"observedFast":true,"capabilities":{"effort":true},"phase":"running","createdAt":"2026-11-06T00:00:00Z","updatedAt":"2026-11-06T00:00:00Z","events":{"lastSeq":1,"oldestSeq":1,"cursor":"c"}}"#.utf8))
        XCTAssertNil(LAAWorkSessionStyle.appliedModel(noEffort, options: options))
        XCTAssertEqual(LAAWorkSpeaker.agentName(noEffort, options: options), "AI")
    }

    /// The Fast pill: hidden when the model has no Fast, pressable only when
    /// the Bridge advertises the toggle, read-only when the last read failed.
    func testFastPillVisibilityAndPressability() throws {
        // Observed, and the Bridge accepts a change.
        let on = try XCTUnwrap(LAAWorkFastControl.display(observing: true, observed: true, capable: true))
        XCTAssertEqual(on, LAAWorkFastControl.Display(value: true, current: true, canToggle: true))
        XCTAssertEqual(LAAWorkFastControl.valueText(on), "On")
        XCTAssertEqual(LAAWorkFastControl.hint(on), "Fastの切り替え")

        // No Fast at all for this model: nothing to show.
        XCTAssertNil(LAAWorkFastControl.display(observing: true, observed: nil, capable: true))
        XCTAssertNil(LAAWorkFastControl.display(observing: false, observed: nil, capable: true))

        // Fast exists, but this Bridge/session cannot change it.
        let readOnly = try XCTUnwrap(LAAWorkFastControl.display(observing: true, observed: false, capable: false))
        XCTAssertEqual(readOnly, LAAWorkFastControl.Display(value: false, current: true, canToggle: false))
        XCTAssertEqual(LAAWorkFastControl.valueText(readOnly), "Off")
        XCTAssertFalse(readOnly.canToggle)
        // An older Bridge that never sent `capabilities.fast` is the same.
        XCTAssertEqual(LAAWorkFastControl.display(observing: true, observed: false, capable: nil)?.canToggle, false)

        // The daemon is unreachable: the last value stays, unpressed, and its
        // freshness is in the value/hint rather than in the word on screen.
        let last = try XCTUnwrap(LAAWorkFastControl.display(observing: false, observed: true, capable: true))
        XCTAssertEqual(last, LAAWorkFastControl.Display(value: true, current: false, canToggle: false))
        XCTAssertEqual(LAAWorkFastControl.valueText(last), "Last Verified: On")
        XCTAssertEqual(LAAWorkFastControl.hint(last), "最後に確認した値です。現在値は未確認です。")
    }

    func testCapabilitiesFastIsOptional() throws {
        func session(_ capabilities: String) throws -> LAAWorkSession {
            try JSONDecoder().decode(LAAWorkSession.self, from: Data(#"{"id":"s","name":"s","requestId":"s","workspaceId":"w","profile":"p","observed":{"provider":"claude","model":"claude-opus-5-5","effort":"high"},"observedFast":true,\#(capabilities),"phase":"running","createdAt":"2026-11-06T00:00:00Z","updatedAt":"2026-11-06T00:00:00Z","events":{"lastSeq":1,"oldestSeq":1,"cursor":"c"}}"#.utf8))
        }
        XCTAssertEqual(try session(#""capabilities":{"effort":true,"fast":true}"#).capabilities?.fast, true)
        XCTAssertEqual(try session(#""capabilities":{"effort":true,"fast":false}"#).capabilities?.fast, false)
        // An older Bridge omits the field: read as unknown, not as false.
        XCTAssertNil(try session(#""capabilities":{"effort":true}"#).capabilities?.fast)
        // A session answer with no capabilities at all still decodes.
        XCTAssertNil(try session(#""capabilities":null"#).capabilities)
    }

    /// Projects comes first and Work opens on it (owner, 2026-11-23); the
    /// board stays a section beside Sessions, not a card above them.
    func testWorkSectionsInTheReadingOrder() {
        XCTAssertEqual(LAAWorkHub.Section.allCases.map(\.rawValue),
                       ["projects", "sessions", "decisions"])
        XCTAssertEqual(LAAWorkHub.Section.allCases.first, .projects)
        XCTAssertFalse(LAAWorkHub.Section.decisions.searchable)
    }

    func testWorkHubSubTabEdgeSwipeRequiresActiveIPhoneTabWithoutOverlays() {
        XCTAssertTrue(LAAWorkHub.allowsSubTabEdgeSwipe(
            tabActive: true, desktop: false, behindSettingsCard: false,
            paired: true, showPairing: false, hasUsagePresentation: false))
        XCTAssertFalse(LAAWorkHub.allowsSubTabEdgeSwipe(
            tabActive: false, desktop: false, behindSettingsCard: false,
            paired: true, showPairing: false, hasUsagePresentation: false))
        XCTAssertFalse(LAAWorkHub.allowsSubTabEdgeSwipe(
            tabActive: true, desktop: true, behindSettingsCard: false,
            paired: true, showPairing: false, hasUsagePresentation: false))
        XCTAssertFalse(LAAWorkHub.allowsSubTabEdgeSwipe(
            tabActive: true, desktop: false, behindSettingsCard: true,
            paired: true, showPairing: false, hasUsagePresentation: false))
        XCTAssertFalse(LAAWorkHub.allowsSubTabEdgeSwipe(
            tabActive: true, desktop: false, behindSettingsCard: false,
            paired: false, showPairing: false, hasUsagePresentation: false))
        XCTAssertFalse(LAAWorkHub.allowsSubTabEdgeSwipe(
            tabActive: true, desktop: false, behindSettingsCard: false,
            paired: true, showPairing: true, hasUsagePresentation: false))
        XCTAssertFalse(LAAWorkHub.allowsSubTabEdgeSwipe(
            tabActive: true, desktop: false, behindSettingsCard: false,
            paired: true, showPairing: false, hasUsagePresentation: true))
    }

    func testWorkHubAndProjectsSectionPausePollingOffTabOrWhenCoveredBySheets() {
        XCTAssertTrue(LAAWorkHub.shouldPollBoards(
            scenePhase: .active, isOnScreen: true, desktop: false,
            tabActive: true, behindSettingsCard: false, showPairing: false, hasUsagePresentation: false))
        XCTAssertFalse(LAAWorkHub.shouldPollBoards(
            scenePhase: .active, isOnScreen: true, desktop: false,
            tabActive: false, behindSettingsCard: false, showPairing: false, hasUsagePresentation: false))
        XCTAssertFalse(LAAWorkHub.shouldPollBoards(
            scenePhase: .active, isOnScreen: true, desktop: false,
            tabActive: true, behindSettingsCard: true, showPairing: false, hasUsagePresentation: false))
        XCTAssertFalse(LAAWorkHub.shouldPollBoards(
            scenePhase: .active, isOnScreen: true, desktop: false,
            tabActive: true, behindSettingsCard: false, showPairing: true, hasUsagePresentation: false))
        XCTAssertFalse(LAAWorkHub.shouldPollBoards(
            scenePhase: .active, isOnScreen: true, desktop: false,
            tabActive: true, behindSettingsCard: false, showPairing: false, hasUsagePresentation: true))
        XCTAssertFalse(LAAWorkHub.shouldPollBoards(
            scenePhase: .background, isOnScreen: true, desktop: false,
            tabActive: true, behindSettingsCard: false, showPairing: false, hasUsagePresentation: false))

        XCTAssertTrue(LAAWorkProjectsSection.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false,
            tabActive: true, behindSettingsCard: false, hasArchivePrompt: false,
            hasOpenedProject: false, showNew: false))
        XCTAssertFalse(LAAWorkProjectsSection.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false,
            tabActive: false, behindSettingsCard: false, hasArchivePrompt: false,
            hasOpenedProject: false, showNew: false))
        XCTAssertFalse(LAAWorkProjectsSection.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false,
            tabActive: true, behindSettingsCard: true, hasArchivePrompt: false,
            hasOpenedProject: false, showNew: false))
        XCTAssertFalse(LAAWorkProjectsSection.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false,
            tabActive: true, behindSettingsCard: false, hasArchivePrompt: true,
            hasOpenedProject: false, showNew: false))
        XCTAssertFalse(LAAWorkProjectsSection.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false,
            tabActive: true, behindSettingsCard: false, hasArchivePrompt: false,
            hasOpenedProject: true, showNew: false))
        XCTAssertFalse(LAAWorkProjectsSection.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false,
            tabActive: true, behindSettingsCard: false, hasArchivePrompt: false,
            hasOpenedProject: false, showNew: true))
        XCTAssertFalse(LAAWorkProjectsSection.shouldPoll(
            scenePhase: .inactive, isOnScreen: true, desktop: false,
            tabActive: true, behindSettingsCard: false, hasArchivePrompt: false,
            hasOpenedProject: false, showNew: false))

        XCTAssertTrue(LAAWorkProjectHome.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true,
            behindSettingsCard: false, covered: false))
        XCTAssertFalse(LAAWorkProjectHome.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true,
            behindSettingsCard: true, covered: false))
        XCTAssertFalse(LAAWorkProjectHome.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true,
            behindSettingsCard: false, covered: true))

        XCTAssertTrue(LAAWorkReviewer.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true,
            behindSettingsCard: false))
        XCTAssertFalse(LAAWorkReviewer.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true,
            behindSettingsCard: true))
        XCTAssertFalse(LAAWorkReviewer.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: false,
            behindSettingsCard: false))
        // Canonical LAAAppActivityState.shouldPoll requires tabActive == true on both iOS and desktop
        // (matching LAAMacCatalystTests and LAATodayCalendarTests); Mac Catalyst defaults laaTabActive to true.
        XCTAssertFalse(LAAWorkReviewer.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: true, tabActive: false,
            behindSettingsCard: false))
        XCTAssertTrue(LAAWorkReviewer.shouldPoll(
            scenePhase: .inactive, isOnScreen: true, desktop: true, tabActive: true,
            behindSettingsCard: false))
        XCTAssertFalse(LAAWorkReviewer.shouldPoll(
            scenePhase: .active, isOnScreen: false, desktop: true, tabActive: true,
            behindSettingsCard: false))
    }

    func testStatusMarksSeparateDoneFromError() {
        XCTAssertEqual(LAAWorkStatus.session("awaiting_review"), .waiting, "a finished turn waits (BUS-508)")
        XCTAssertEqual(LAAWorkStatus.session("idle"), .waiting)
        XCTAssertEqual(LAAWorkStatus.session("closed"), .done)
        XCTAssertEqual(LAAWorkStatus.session("error"), .error)
        XCTAssertEqual(LAAWorkStatus.session("stop_unconfirmed"), .error)
        XCTAssertEqual(LAAWorkStatus.session("awaiting_decision"), .decision)
        XCTAssertEqual(LAAWorkStatus.session("running"), .running)
        XCTAssertEqual(LAAWorkStatus.done.color, LAAColor.link)
        XCTAssertEqual(LAAWorkStatus.error.color, LAAColor.end)
    }

    func testActiveChildPromotesItsWholeTreeAheadOfPinnedCompletedWork() throws {
        let parent = try session("parent", name: "parent", updated: "2026-11-01T00:00:00Z", phase: "awaiting_review")
        let child = try session("child", name: "child", parent: "parent", updated: "2026-11-02T00:00:00Z", phase: "awaiting_decision")
        let finished = try session("finished", name: "finished", updated: "2026-11-03T00:00:00Z", phase: "awaiting_review")
        let groups = LAAWorkSessionOrder.sections([finished, child, parent])
        XCTAssertEqual(groups.active.map(\.id), ["parent", "child"])
        XCTAssertEqual(groups.recent.map(\.id), ["finished"])
        XCTAssertTrue(groups.pinned.isEmpty)
    }

    func testRawModelArrayUsesADisplayName() {
        XCTAssertEqual(LAAWorkSessionStyle.displayModel(#"["opencode-go","deepseek-v4.1-flash"]"#), "DeepSeek V4.1 Flash")
        XCTAssertEqual(LAAWorkSessionStyle.displayModel("gpt-6.1-sol"), "GPT 6.1 Sol")
        XCTAssertEqual(LAAWorkSessionStyle.displayModel(#"["private-provider","unknown"]"#), "AI")
    }

    // MARK: - Model and effort display (owner, 2026-11-12)

    private var tableOptions: LAAWorkSessionOptions {
        get throws {
            try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data("""
            {"profiles":[{"id":"fable-high","label":"Claude Fable 5.2","provider":"claude","model":"claude-fable-5-2","effort":"high","fast":false},
             {"id":"mythos-high","label":"Claude Mythos 5.2","provider":"claude","model":"claude-mythos-5-2","effort":"high","fast":false}]}
            """.utf8))
        }
    }

    /// A reply names the model the Bridge saw writing it, else the provider:
    /// the session's current model is never lent to it.
    func testEachReplyNamesItsOwnModelOrTheProvider() throws {
        let running = try session("s", name: "s", updated: "2026-11-11T07:00:00Z",
                                  requested: ["provider": "claude", "model": "claude-fable-5-2", "effort": "xhigh"],
                                  observed: ["provider": "claude", "model": "claude-opus-4-8", "effort": "xhigh"])
        let options = try tableOptions
        let fable = LAAWorkConversationMessage(id: "a1", role: "assistant", text: "1", timestamp: nil,
                                               model: LAAWorkModel(provider: "claude", model: "claude-fable-5-2", effort: nil, sources: nil))
        let unknown = LAAWorkConversationMessage(id: "a2", role: "assistant", text: "2", timestamp: nil)
        let opus = LAAWorkConversationMessage(id: "a3", role: "assistant", text: "3", timestamp: nil,
                                              model: LAAWorkModel(provider: "claude", model: "claude-opus-4-8", effort: nil, sources: nil))
        XCTAssertEqual(LAAWorkSpeaker.replyName(fable, session: running, options: options), "Fable 5.2")
        XCTAssertEqual(LAAWorkSpeaker.replyName(unknown, session: running, options: options), "Claude")
        XCTAssertEqual(LAAWorkSpeaker.replyName(opus, session: running, options: options), "Opus 4.8")
        XCTAssertNil(LAAWorkSpeaker.replyModel(unknown, session: running).model, "no model face is guessed")
        XCTAssertEqual(LAAModelFace.face(model: nil, provider: "claude"), .claude)
        let decoded = try JSONDecoder().decode(LAAWorkConversationPage.self, from: Data(
            #"{"items":[{"id":"a","role":"assistant","text":"x","timestamp":null,"model":{"provider":"claude","model":"claude-fable-5-2"}}]}"#.utf8))
        XCTAssertEqual(decoded.items.first?.model?.model, "claude-fable-5-2")
        XCTAssertNil(decoded.compacting, "an older Bridge omits compacting")
    }

    /// "依頼 Fable 5.2 → 実行 Opus 4.8", with when the Bridge saw the switch.
    func testMismatchNamesTheRequestAndWhatRuns() throws {
        let json = """
        {"id":"s","name":"s","requestId":"s","workspaceId":"w","profile":"fable-high",
         "requested":{"provider":"claude","model":"claude-fable-5-2","effort":"xhigh"},
         "observed":{"provider":"claude","model":"claude-opus-4-8","effort":"xhigh"},
         "modelChange":{"from":{"provider":"claude","model":"claude-fable-5-2"},"to":{"provider":"claude","model":"claude-opus-4-8"},
                        "seenAt":"2026-11-11T07:46:00Z","byOwner":false},
         "phase":"running","createdAt":"x","updatedAt":"x","events":{"lastSeq":1,"oldestSeq":1,"cursor":"c"}}
        """
        let switched = try JSONDecoder().decode(LAAWorkSession.self, from: Data(json.utf8))
        let mismatch = try XCTUnwrap(LAAWorkSessionStyle.mismatch(switched, options: try tableOptions))
        XCTAssertEqual(mismatch.requested, "Fable 5.2")
        XCTAssertEqual(mismatch.running, "Opus 4.8")
        XCTAssertTrue(mismatch.seen?.hasSuffix("に切替を確認") == true)
        // The owner's own switch is not reported as a provider's.
        let owned = try JSONDecoder().decode(LAAWorkSession.self, from: Data(
            json.replacingOccurrences(of: #""byOwner":false"#, with: #""byOwner":true"#).utf8))
        XCTAssertNil(LAAWorkSessionStyle.mismatch(owned, options: try tableOptions)?.seen)
        let agreeing = try session("a", name: "a", updated: "x",
                                   requested: ["provider": "claude", "model": "claude-fable-5-2", "effort": "high"],
                                   observed: ["provider": "claude", "model": "claude-fable-5-2", "effort": "high"])
        XCTAssertNil(LAAWorkSessionStyle.mismatch(agreeing, options: try tableOptions))
    }

    /// The session list names a model as the heading and the chip do; the id
    /// only when nothing readable is there.
    func testListNamesTheModelAsTheChipDoes() throws {
        let mythos = try session("m", name: "m", updated: "x",
                                 requested: ["provider": "claude", "model": "claude-mythos-5-2", "effort": "high"],
                                 observed: ["provider": "claude", "model": "claude-mythos-5-2", "effort": "high"])
        XCTAssertEqual(LAAWorkSessionStyle.model(mythos, options: nil), "Mythos 5.2 · High")
        let fable = try session("f", name: "f", updated: "x",
                                requested: ["provider": "claude", "model": "claude-fable-5", "effort": "xhigh"],
                                observed: ["provider": "claude", "model": "claude-fable-5", "effort": "xhigh"])
        XCTAssertEqual(LAAWorkSessionStyle.model(fable, options: nil), "Fable 5 · XHigh")
        XCTAssertEqual(LAAModelCapsule.displayName(model: "claude-fable-5", provider: "claude"), "Claude Fable 5")
        let unknown = try session("u", name: "u", updated: "x",
                                  requested: ["provider": "claude", "model": "kestrel-preview", "effort": "high"],
                                  observed: ["provider": "claude", "model": "kestrel-preview", "effort": "high"])
        XCTAssertEqual(LAAWorkSessionStyle.model(unknown, options: nil), "kestrel-preview · High")
    }

    /// Paseo's list for the running model is the menu; the table's profiles
    /// stand in only for a model Paseo did not list.
    func testARunningSessionOffersTheEffortsPaseoListsForItsModel() throws {
        var options = try tableOptions
        options.efforts = [
            .init(provider: "claude", model: "claude-fable-5-2", efforts: ["low", "medium", "high", "xhigh", "max"]),
            .init(provider: "claude", model: "claude-mythos-5-2", efforts: ["low", "medium", "high", "xhigh", "max"]),
        ]
        // Switched from Mythos to Fable 5.2: the table has High only for both.
        let fable = try session("f", name: "f", updated: "x",
                                requested: ["provider": "claude", "model": "claude-mythos-5-2", "effort": "high"],
                                observed: ["provider": "claude", "model": "claude-fable-5-2", "effort": "high"])
        XCTAssertEqual(LAAWorkSessionStyle.effortChoices(fable, options: options), ["low", "medium", "high", "xhigh"])
        XCTAssertEqual(LAAWorkSessionStyle.offeredEfforts(provider: "claude", model: "claude-mythos-5-2", options: options),
                       ["low", "medium", "high", "xhigh"])
        XCTAssertFalse(LAAWorkSessionStyle.effortChoices(fable, options: options).contains("max"))
        XCTAssertFalse(LAAWorkSessionStyle.offeredEfforts(provider: "claude", model: "claude-mythos-5-2", options: options).contains("max"))
        // Paseo listed the model for another provider only, or nothing at all:
        // the table's profiles.
        options.efforts = [.init(provider: "codex", model: "claude-fable-5-2", efforts: ["minimal"])]
        XCTAssertEqual(LAAWorkSessionStyle.effortChoices(fable, options: options), ["high"])
        options.efforts = []
        XCTAssertEqual(LAAWorkSessionStyle.offeredEfforts(provider: "claude", model: "claude-mythos-5-2", options: options), ["high"])
        XCTAssertTrue(LAAWorkSessionStyle.offeredEfforts(provider: "claude", model: "kestrel-preview", options: options).isEmpty)
        // An older Bridge sends no list.
        let decoded = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(#"{"profiles":[],"defaultProfile":null,"defaultMode":"bypass"}"#.utf8))
        XCTAssertNil(decoded.efforts)
    }

    /// The daemon's effort is listed even when the table does not offer it.
    func testCurrentEffortIsListedEvenOutsideTheTable() throws {
        let mythos = try session("m", name: "m", updated: "x",
                                 requested: ["provider": "claude", "model": "claude-mythos-5-2", "effort": "xhigh"],
                                 observed: ["provider": "claude", "model": "claude-mythos-5-2", "effort": "xhigh"])
        XCTAssertEqual(LAAWorkSessionStyle.effortChoices(mythos, options: try tableOptions), ["high", "xhigh"])
        XCTAssertTrue(LAAEffort.isDeep("xhigh") && LAAEffort.isDeep("max"))
        XCTAssertFalse(LAAEffort.isDeep("high"))
        XCTAssertEqual(LAAEffort.name("xhigh"), "XHigh")
    }

    func testSharedChipReadsNamesAndSpeaksUnknown() {
        XCTAssertEqual(LAAModelCapsule.displayName(model: "claude-opus-4-8", provider: "claude"), "Claude Opus 4.8")
        XCTAssertEqual(LAAModelCapsule.displayName(model: "gpt-6.1-sol", provider: "codex"), "GPT 6.1 Sol")
        XCTAssertEqual(LAAModelCapsule.displayName(model: "Claude Fable 5.2", provider: nil), "Claude Fable 5.2")
        XCTAssertEqual(LAAModelCapsule.displayName(model: #"["opencode-go","deepseek-v4.1-flash"]"#, provider: "dsh"),
                       "DeepSeek V4.1 Flash")
        XCTAssertNil(LAAModelCapsule.displayName(model: nil, provider: "claude"))
        XCTAssertEqual(LAAModelCapsule.unknown, "不明")
    }

    func testClaudeAPIHasItsOwnModelGroupAndProfile() throws {
        let json = #"{"profiles":[{"id":"fable-high","label":"Claude Fable 5.2","provider":"claude","model":"claude-fable-5-2","effort":"high","fast":false},{"id":"fable-api-high","label":"Claude Fable 5.2（API）","provider":"hermes-claude-api","model":"anthropic:claude-fable-5-2","effort":"high","fast":false}]}"#
        let options = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(json.utf8))
        let models = LAAWorkModelSelection.models(options)
        let groups = LAAWorkModelSelection.providers(models)
        XCTAssertEqual(groups.map(\.name), ["Claude", "Claude API"])
        XCTAssertEqual(Set(models.map(\.id)).count, 2)
        XCTAssertEqual(LAAWorkModelSelection.model(of: "fable-api-high", in: options)?.provider, "hermes-claude-api")
        XCTAssertEqual(LAAWorkModelSelection.model(of: "fable-api-high", in: options)?.model, "anthropic:claude-fable-5-2")
    }

    func testUnavailableMuseSurvivesCatalogDecodingWithoutBecomingRunnable() throws {
        let json = #"{"profiles":[{"id":"muse-high","label":"Muse（Muse Code未導入のため使えません）","provider":"muse","model":"muse","effort":"high","fast":false,"available":false,"unavailableReason":"Muse Code CLI is not installed","usageNote":"公開情報のみ・道具なし・直列・履歴分離未対応"}],"defaultProfile":null}"#
        let options = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(json.utf8))
        let muse = try XCTUnwrap(LAAWorkModelSelection.models(options).first)
        XCTAssertEqual(muse.provider, "muse")
        XCTAssertEqual(muse.model, "muse")
        XCTAssertFalse(muse.available)
        XCTAssertTrue(muse.label.contains("Muse Code未導入"))
        XCTAssertEqual(muse.usageNote, "公開情報のみ・道具なし・直列・履歴分離未対応")
    }

    func testWorkRecentHistoryStaysBoundedAndYieldsToExplicitPaging() throws {
        func rows(_ range: Range<Int>) -> [LAAWorkConversationMessage] {
            range.map { LAAWorkConversationMessage(id: "m\($0)", role: "user", text: "x", timestamp: nil) }
        }
        typealias Pages = LAAWorkTranscriptPages
        XCTAssertTrue(Pages.latestPath("s").hasSuffix("?limit=40"))
        XCTAssertTrue(Pages.olderPath("s", before: "m80", limit: 80).contains("limit=80"))
        let tail = Pages.Shown(messages: rows(80..<120), canLoadOlder: true, backfilled: false)
        let prefix = LAAWorkConversationPage(items: rows(0..<80), hasOlder: false)
        let landed = try XCTUnwrap(Pages.recent(prefix, before: "m80", onto: tail))
        XCTAssertEqual(landed.messages.count, 120)
        XCTAssertFalse(landed.canLoadOlder)
        let shifted = Pages.latest(rows(81..<121), hasOlder: true, onto: landed)
        XCTAssertEqual(shifted.messages.map(\.id), rows(1..<121).map(\.id))
        XCTAssertTrue(shifted.canLoadOlder)
        let manual = Pages.prepend(rows(0..<1), hasOlder: false, onto: shifted)
        XCTAssertFalse(manual.automatic)
        XCTAssertEqual(Pages.latest(rows(82..<122), hasOlder: true, onto: manual).messages.count, 122)
        XCTAssertNil(Pages.recent(prefix, before: "m79", onto: tail))
        XCTAssertNil(Pages.recent(prefix, before: "m0", onto: manual))
        XCTAssertNil(Pages.recent(.init(items: rows(0..<81), hasOlder: true), before: "m80", onto: tail))
        XCTAssertNil(Pages.recent(.init(items: rows(0..<10)), before: "m80", onto: tail))
        let huge = LAAWorkConversationMessage(id: "x", role: "user", text: String(repeating: "字", count: 180_000), timestamp: nil)
        XCTAssertNil(Pages.recent(.init(items: [huge], hasOlder: true), before: "m80", onto: tail))
    }

    /// Work opens on the latest page; older pages land above it and stay
    /// there while the latest page keeps refreshing.
    func testTranscriptPagesKeepLoadedOlderPagesUnderRefreshes() {
        func rows(_ ids: [String]) -> [LAAWorkConversationMessage] {
            ids.map { LAAWorkConversationMessage(id: $0, role: "user", text: $0, timestamp: nil) }
        }
        XCTAssertTrue(LAAWorkTranscriptPages.latestPath("ses_0123456789abcdef").hasSuffix("/conversation?limit=\(LAAWorkTranscriptPages.pageSize)"))
        XCTAssertTrue(LAAWorkTranscriptPages.olderPath("ses_0123456789abcdef", before: "m4").hasSuffix("before=m4"))
        let empty = LAAWorkTranscriptPages.Shown(messages: [], canLoadOlder: false, backfilled: false)
        var shown = LAAWorkTranscriptPages.latest(rows(["m4", "m5"]), hasOlder: true, onto: empty)
        XCTAssertTrue(shown.canLoadOlder)
        shown = LAAWorkTranscriptPages.prepend(rows(["m2", "m3", "m4"]), hasOlder: true, onto: shown)
        XCTAssertEqual(shown.messages.map(\.id), ["m2", "m3", "m4", "m5"], "a row already shown is not repeated")
        XCTAssertTrue(shown.backfilled)
        // A reply arrives: the latest page slides, the loaded rows stay above.
        shown = LAAWorkTranscriptPages.latest(rows(["m5", "m6"]), hasOlder: true, onto: shown)
        XCTAssertEqual(shown.messages.map(\.id), ["m2", "m3", "m4", "m5", "m6"])
        XCTAssertTrue(shown.canLoadOlder)
        shown = LAAWorkTranscriptPages.prepend(rows(["m1"]), hasOlder: false, onto: shown)
        XCTAssertFalse(shown.canLoadOlder, "the first page retires the control")
        // A rewritten history (no anchor) starts again at the latest page.
        shown = LAAWorkTranscriptPages.latest(rows(["x1", "x2"]), hasOlder: true, onto: shown)
        XCTAssertEqual(shown.messages.map(\.id), ["x1", "x2"])
        XCTAssertFalse(shown.backfilled)
        // An older Bridge sends the whole conversation and no paging.
        let whole = LAAWorkTranscriptPages.latest(rows(["a", "b"]), hasOlder: nil, onto: shown)
        XCTAssertEqual(whole.messages.map(\.id), ["a", "b"])
        XCTAssertFalse(whole.canLoadOlder)
    }

    /// A held follow-up stays in the transcript until the history has it.
    func testSentEchoLeavesOnceTheHistoryHasTheMessage() {
        let before = [LAAWorkConversationMessage(id: "u1", role: "user", text: "最初", timestamp: nil)]
        let echo = LAAWorkSentEcho(text: "この画像も", attachments: [], after: before.last?.id)
        XCTAssertEqual(LAAWorkSentEcho.pending([echo], in: before).count, 1)
        let reply = before + [LAAWorkConversationMessage(id: "a1", role: "assistant", text: "回答", timestamp: nil)]
        XCTAssertEqual(LAAWorkSentEcho.pending([echo], in: reply).count, 1, "an AI reply is not the owner's message")
        let delivered = reply + [LAAWorkConversationMessage(id: "u2", role: "user", text: " この画像も ", timestamp: nil)]
        XCTAssertTrue(LAAWorkSentEcho.pending([echo], in: delivered).isEmpty)
        // The latest page keeps its length as the conversation grows: the
        // message arriving at the end still settles the echo.
        let slid = Array(delivered.dropFirst())
        XCTAssertTrue(LAAWorkSentEcho.pending([echo], in: slid).isEmpty)
        let older = LAAWorkSentEcho(text: "最初", attachments: [], after: "u1")
        XCTAssertEqual(LAAWorkSentEcho.pending([older], in: before).count, 1, "the message it was sent after is not it")
    }

    /// A follow-up always delivers immediately ("now"), never queued;
    /// a resume carries no delivery at all.
    func testFollowUpDeliversNowByDefaultAndQueuesOnlyWhenChosen() throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        func body(_ mode: LAAWorkMessageForm.Mode, queue: Bool) throws -> [String: Any] {
            let payload = LAAWorkMessageForm.Payload(message: "次", requestId: nil,
                                                      delivery: LAAWorkMessageForm.delivery(mode: mode, queue: queue))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(payload)) as? [String: Any])
        }
        XCTAssertEqual(try body(.followUp, queue: false)["delivery"] as? String, "now")
        XCTAssertEqual(try body(.followUp, queue: true)["delivery"] as? String, "now")
        XCTAssertNil(try body(.resume, queue: false)["delivery"])
        XCTAssertFalse(LAACopy.WorkTab.heldQueued.contains("順番待ち"))
        XCTAssertFalse(LAACopy.WorkTab.heldQueued.contains("送信待ち"))
    }

    func testWorkSectionSelectorDividersAppearOnlyBetweenUnselectedNeighbors() {
        let sections = LAAWorkSectionSelector.sections
        XCTAssertEqual(sections, [.projects, .sessions, .decisions])
        XCTAssertFalse(LAAWorkSectionSelector.showsDivider(before: 0, in: sections, selection: .decisions))
        XCTAssertTrue(LAAWorkSectionSelector.showsDivider(before: 1, in: sections, selection: .decisions))
        XCTAssertFalse(LAAWorkSectionSelector.showsDivider(before: 2, in: sections, selection: .decisions))
        XCTAssertFalse(LAAWorkSectionSelector.showsDivider(before: 3, in: sections, selection: .decisions))
        XCTAssertTrue(LAAWorkSectionSelector.showsDivider(before: 2, in: sections, selection: .projects))
        XCTAssertFalse(LAAWorkSectionSelector.showsDivider(before: 3, in: sections, selection: .projects))
        // Two-row compact/accessibility split must never duplicate an item across rows.
        XCTAssertEqual(Array(sections.prefix(2)) + Array(sections.dropFirst(2)), sections)
    }

    func testWorkSectionSelectorContrastMeetsWCAGAAInLightAndDarkThemes() {
        func relativeLuminance(_ rgb: LAARGB) -> Double {
            func linear(_ c: Double) -> Double {
                c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(rgb.red) + 0.7152 * linear(rgb.green) + 0.0722 * linear(rgb.blue)
        }
        func contrast(_ a: LAARGB, _ b: LAARGB) -> Double {
            let l1 = max(relativeLuminance(a), relativeLuminance(b))
            let l2 = min(relativeLuminance(a), relativeLuminance(b))
            return (l1 + 0.05) / (l2 + 0.05)
        }
        for theme in LAAThemeSets.all {
            for dark in [false, true] {
                let c = theme.colors(dark: dark)
                let selectedRatio = contrast(c.accent, c.selection)
                let unselectedSurfaceRatio = contrast(c.text, c.surface)
                let unselectedBgRatio = contrast(c.text, c.bg)
                XCTAssertGreaterThanOrEqual(
                    selectedRatio, 4.5,
                    "Selected Work tab label contrast failed for \(theme.id) dark=\(dark): \(selectedRatio)"
                )
                XCTAssertGreaterThanOrEqual(
                    unselectedSurfaceRatio, 4.5,
                    "Unselected Work tab label contrast (surface) failed for \(theme.id) dark=\(dark): \(unselectedSurfaceRatio)"
                )
                XCTAssertGreaterThanOrEqual(
                    unselectedBgRatio, 4.5,
                    "Unselected Work tab label contrast (bg) failed for \(theme.id) dark=\(dark): \(unselectedBgRatio)"
                )
            }
        }
    }

    func testWorkTranscriptScrollFollowsStreamingGrowthWithoutFalseJump() {
        var scroll = LAAWorkTranscriptScrollState()
        // Short transcript stays at top and does not show jump button.
        let short = LAAWorkTranscriptGeometry(contentHeight: 400, containerHeight: 700, contentOffsetY: 0, bottomInset: 0)
        XCTAssertEqual(
            scroll.applyGeometry(short, openingReady: true, needsDecision: false, isUserScrolling: false, isScrollIdle: true),
            .top
        )
        XCTAssertFalse(scroll.showsJump)
        XCTAssertTrue(scroll.followsConversation)

        // Streaming expands transcript past viewport: automatically moves to bottom.
        let grown = LAAWorkTranscriptGeometry(contentHeight: 900, containerHeight: 700, contentOffsetY: 0, bottomInset: 0)
        XCTAssertEqual(
            scroll.applyGeometry(grown, openingReady: true, needsDecision: false, isUserScrolling: false, isScrollIdle: true),
            .bottom
        )
        XCTAssertTrue(scroll.followsConversation)
        XCTAssertFalse(scroll.showsJump)

        // Settled at bottom, then streaming adds 60pt of text before scroll catches up:
        // must keep following and return .bottom catch-up without flashing Jump.
        let streamingLag = LAAWorkTranscriptGeometry(contentHeight: 960, containerHeight: 700, contentOffsetY: 200, bottomInset: 0)
        XCTAssertTrue(scroll.newArrival(needsDecision: false))
        XCTAssertEqual(
            scroll.applyGeometry(streamingLag, openingReady: true, needsDecision: false, isUserScrolling: false, isScrollIdle: true),
            .bottom
        )
        // Repeated geometry callbacks at the same size must not re-fire .bottom in a loop.
        XCTAssertNil(
            scroll.applyGeometry(streamingLag, openingReady: true, needsDecision: false, isUserScrolling: false, isScrollIdle: true)
        )
        XCTAssertTrue(scroll.followsConversation)
        XCTAssertFalse(scroll.showsJump)
    }

    func testWorkTranscriptScrollRespectsUserDragAndRelatchesOnIdleAtBottom() {
        var scroll = LAAWorkTranscriptScrollState()
        let settledAtBottom = LAAWorkTranscriptGeometry(contentHeight: 1400, containerHeight: 700, contentOffsetY: 700, bottomInset: 0)
        XCTAssertEqual(
            scroll.applyGeometry(settledAtBottom, openingReady: true, needsDecision: false, isUserScrolling: false, isScrollIdle: true),
            nil
        )

        // User drags up 40pt: leaves bottom following and shows Jump button.
        scroll.userStartedDrag()
        let draggedUp = LAAWorkTranscriptGeometry(contentHeight: 1400, containerHeight: 700, contentOffsetY: 660, bottomInset: 0)
        XCTAssertNil(scroll.applyGeometry(draggedUp, openingReady: true, needsDecision: false, isUserScrolling: true, isScrollIdle: false))
        XCTAssertTrue(scroll.showsJump)
        XCTAssertFalse(scroll.followsConversation)
        XCTAssertFalse(scroll.newArrival(needsDecision: false))

        // Decelerating past bottom edge threshold must not relatch prematurely.
        let nearBottomMoving = LAAWorkTranscriptGeometry(contentHeight: 1400, containerHeight: 700, contentOffsetY: 690, bottomInset: 0)
        XCTAssertNil(scroll.applyGeometry(nearBottomMoving, openingReady: true, needsDecision: false, isUserScrolling: false, isScrollIdle: false))
        XCTAssertTrue(scroll.userDragged)

        // Once idle within tolerance, following re-engages and Jump hides.
        XCTAssertNil(scroll.applyGeometry(nearBottomMoving, openingReady: true, needsDecision: false, isUserScrolling: false, isScrollIdle: true))
        XCTAssertFalse(scroll.userDragged)
        XCTAssertTrue(scroll.followsConversation)
        XCTAssertFalse(scroll.showsJump)

        // Explicit jump/send also clears userDrag and resumes following.
        scroll.userStartedDrag()
        XCTAssertNil(scroll.applyGeometry(draggedUp, openingReady: true, needsDecision: false, isUserScrolling: false, isScrollIdle: true))
        XCTAssertTrue(scroll.showsJump)
        scroll.returnToEnd()
        XCTAssertFalse(scroll.userDragged)
        XCTAssertTrue(scroll.followsConversation)
        XCTAssertFalse(scroll.showsJump)
    }

    func testWorkTranscriptScrollParksOnDecisionAndResumesAfterAnswer() {
        var scroll = LAAWorkTranscriptScrollState()
        let tall = LAAWorkTranscriptGeometry(contentHeight: 1500, containerHeight: 700, contentOffsetY: 0, bottomInset: 0)
        XCTAssertEqual(
            scroll.applyGeometry(tall, openingReady: true, needsDecision: true, isUserScrolling: false, isScrollIdle: true),
            .decision
        )
        XCTAssertTrue(scroll.parkedOnDecision)
        XCTAssertTrue(scroll.showsJump)
        XCTAssertFalse(scroll.newArrival(needsDecision: true))

        // While parked on decision, late row measurements must not pull to bottom.
        let taller = LAAWorkTranscriptGeometry(contentHeight: 1620, containerHeight: 700, contentOffsetY: 100, bottomInset: 0)
        XCTAssertNil(scroll.applyGeometry(taller, openingReady: true, needsDecision: true, isUserScrolling: false, isScrollIdle: true))

        // Answering the decision clears the park and catches up to bottom if not dragged.
        scroll.clearDecisionParkIfNeeded(needsDecision: false)
        XCTAssertEqual(
            scroll.applyGeometry(taller, openingReady: true, needsDecision: false, isUserScrolling: false, isScrollIdle: true),
            .bottom
        )
        XCTAssertTrue(scroll.followsConversation)

        // Legacy iOS 17 sentinel disappearance only pauses following if user dragged.
        scroll.legacySentinelChanged(visible: false)
        XCTAssertTrue(scroll.followsConversation)
        scroll.userStartedDrag()
        scroll.legacySentinelChanged(visible: false)
        XCTAssertFalse(scroll.followsConversation)
    }

    func testWorkTranscriptScrollShortTranscriptCommitsInitialOnceAndFollowsGrowth() {
        var scroll = LAAWorkTranscriptScrollState()
        let short = LAAWorkTranscriptGeometry(contentHeight: 320, containerHeight: 700, contentOffsetY: 0, bottomInset: 0)
        XCTAssertEqual(
            scroll.applyGeometry(short, openingReady: true, needsDecision: false, isUserScrolling: false, isScrollIdle: true),
            .top
        )
        XCTAssertTrue(scroll.didInitialScroll)
        XCTAssertFalse(scroll.showsJump)
        // Subsequent geometry callbacks while short must return nil (no .top loop).
        XCTAssertNil(
            scroll.applyGeometry(short, openingReady: true, needsDecision: false, isUserScrolling: false, isScrollIdle: true)
        )
        // Once streaming grows past the viewport, follow mode engages without losing sync.
        XCTAssertTrue(scroll.newArrival(needsDecision: false))
        let grown = LAAWorkTranscriptGeometry(contentHeight: 820, containerHeight: 700, contentOffsetY: 0, bottomInset: 0)
        XCTAssertEqual(
            scroll.applyGeometry(grown, openingReady: true, needsDecision: false, isUserScrolling: false, isScrollIdle: true),
            .bottom
        )
    }

    func testWorkTranscriptScrollShortReviewerPageStaysParkedUntilJumpToEnd() {
        var scroll = LAAWorkTranscriptScrollState()
        let short = LAAWorkTranscriptGeometry(contentHeight: 300, containerHeight: 700, contentOffsetY: 0, bottomInset: 0)
        XCTAssertEqual(
            scroll.applyGeometry(short, openingReady: true, needsDecision: false, focusReviewer: true, isUserScrolling: false, isScrollIdle: true),
            .top
        )
        XCTAssertTrue(scroll.parkedOnReviewer)
        XCTAssertTrue(scroll.followsConversation)
        XCTAssertFalse(scroll.newArrival(needsDecision: false))

        // History lands and the page grows: still parked on the review, not sent to bottom.
        let tall = LAAWorkTranscriptGeometry(contentHeight: 2400, containerHeight: 700, contentOffsetY: 0, bottomInset: 0)
        XCTAssertNil(
            scroll.applyGeometry(tall, openingReady: true, needsDecision: false, focusReviewer: true, isUserScrolling: false, isScrollIdle: true)
        )
        XCTAssertTrue(scroll.parkedOnReviewer)
        XCTAssertFalse(scroll.newArrival(needsDecision: false))

        // Jumping to the end clears the park and resumes following without re-parking.
        scroll.returnToEnd()
        XCTAssertFalse(scroll.parkedOnReviewer)
        XCTAssertTrue(scroll.followsConversation)
        XCTAssertTrue(scroll.newArrival(needsDecision: false))
        let atBottom = LAAWorkTranscriptGeometry(contentHeight: 2400, containerHeight: 700, contentOffsetY: 1700, bottomInset: 0)
        XCTAssertNil(
            scroll.applyGeometry(atBottom, openingReady: true, needsDecision: false, focusReviewer: true, isUserScrolling: false, isScrollIdle: true)
        )
        XCTAssertTrue(scroll.followsConversation)
        XCTAssertFalse(scroll.parkedOnReviewer)

        // iOS 17 legacy path: a short reviewer page keeps following true but stays parked.
        var legacy = LAAWorkTranscriptScrollState()
        XCTAssertEqual(
            legacy.applyLegacyGeometry(contentHeight: 300, viewportHeight: 700, openingReady: true, needsDecision: false, focusReviewer: true),
            .top
        )
        XCTAssertTrue(legacy.parkedOnReviewer)
        XCTAssertTrue(legacy.followsConversation)
        XCTAssertFalse(legacy.showsJump)
        XCTAssertFalse(legacy.newArrival(needsDecision: false))

        // parkOnReviewer resets drag/follow state and returnToEnd clears the park.
        var parked = LAAWorkTranscriptScrollState()
        parked.userStartedDrag()
        parked.parkOnReviewer()
        XCTAssertTrue(parked.parkedOnReviewer)
        XCTAssertFalse(parked.userDragged)
        XCTAssertFalse(parked.followsConversation)
        parked.returnToEnd()
        XCTAssertFalse(parked.parkedOnReviewer)
        XCTAssertTrue(parked.followsConversation)
    }

    func testWorkTranscriptScrollMacReviewerFocusDoesNotRejumpAfterDrag() {
        // On the Mac `reviewFocusID` stays set while the reviewer session is
        // selected, so `focusReviewer` remains true across geometry passes.
        var scroll = LAAWorkTranscriptScrollState()
        let tall = LAAWorkTranscriptGeometry(contentHeight: 2400, containerHeight: 700, contentOffsetY: 0, bottomInset: 0)
        XCTAssertEqual(
            scroll.applyGeometry(tall, openingReady: true, needsDecision: false, focusReviewer: true, isUserScrolling: false, isScrollIdle: true),
            .top
        )
        XCTAssertTrue(scroll.parkedOnReviewer)

        // Dragging away from the top clears the park; the next pass with the
        // same focus must not send the page back to the top.
        scroll.userStartedDrag()
        let dragged = LAAWorkTranscriptGeometry(contentHeight: 2400, containerHeight: 700, contentOffsetY: 900, bottomInset: 0)
        XCTAssertNil(
            scroll.applyGeometry(dragged, openingReady: true, needsDecision: false, focusReviewer: true, isUserScrolling: false, isScrollIdle: true)
        )
        XCTAssertFalse(scroll.parkedOnReviewer)
        XCTAssertFalse(scroll.followsConversation)
        XCTAssertNil(
            scroll.applyGeometry(dragged, openingReady: true, needsDecision: false, focusReviewer: true, isUserScrolling: false, isScrollIdle: true)
        )
        XCTAssertFalse(scroll.parkedOnReviewer)

        // Selecting another session resets the state so the next reviewer jump works.
        scroll.resetForSession()
        XCTAssertEqual(
            scroll.applyGeometry(tall, openingReady: true, needsDecision: false, focusReviewer: true, isUserScrolling: false, isScrollIdle: true),
            .top
        )
        XCTAssertTrue(scroll.parkedOnReviewer)
    }

    /// A busy picture of `pixels` drawn as `tile`-pixel squares in a fixed pseudo-random order,
    /// held at `scale` (3 is an iPhone screenshot as UIKit hands it over).
    private func busyPicture(pixels: CGSize, tile: CGFloat, scale: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = scale
        let points = CGSize(width: pixels.width / scale, height: pixels.height / scale)
        var seed: UInt64 = 0x2545F4914F6CDD1D
        func next() -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((seed >> 33) & 0xFF) / 255
        }
        return UIGraphicsImageRenderer(size: points, format: format).image { context in
            let step = tile / scale
            var y: CGFloat = 0
            while y < points.height {
                var x: CGFloat = 0
                while x < points.width {
                    // laa-design:allow hard-colour Random pixel colours for the screenshot fixture.
                    UIColor(red: next(), green: next(), blue: next(), alpha: 1).setFill()
                    context.fill(CGRect(x: x, y: y, width: step, height: step))
                    x += step
                }
                y += step
            }
        }
    }

    func testWorkPicturesFitTheUploadWithoutAskingToShrink() throws {
        // An iPhone screenshot (1320 × 2868 px at scale 3) and a large busy photo both go up:
        // at most 900 000 bytes, longest side at most 1600 px, never refused.
        let screenshot = busyPicture(pixels: CGSize(width: 1320, height: 2868), tile: 6, scale: 3)
        let photo = busyPicture(pixels: CGSize(width: 4032, height: 3024), tile: 4, scale: 1)
        for picture in [screenshot, photo] {
            let data = try XCTUnwrap(LAAWorkMessageForm.attachmentJPEG(picture))
            XCTAssertLessThanOrEqual(data.count, 900_000)
            let sent = try XCTUnwrap(UIImage(data: data))
            XCTAssertLessThanOrEqual(max(sent.size.width * sent.scale, sent.size.height * sent.scale), 1600)
        }
        // A small picture keeps its own size rather than being enlarged.
        let small = busyPicture(pixels: CGSize(width: 300, height: 200), tile: 10, scale: 1)
        let kept = try XCTUnwrap(UIImage(data: XCTUnwrap(LAAWorkMessageForm.attachmentJPEG(small))))
        XCTAssertEqual(kept.size.width * kept.scale, 300)
        XCTAssertEqual(kept.size.height * kept.scale, 200)
    }

    func testSessionReviewerStateDecodesAndTalliesUnarchivedSessions() throws {
        let json = """
        [
          {
            "id": "ses_verifying",
            "name": "HP｜確認",
            "phase": "awaiting_review",
            "reviewer": {
              "reviewer": "Veritas",
              "profile": "laa-reviewer",
              "status": "verifying",
              "stage": "Veritas が実物・依頼面を検収中",
              "verifierBy": "reviewer",
              "reworkCount": 0,
              "updatedAt": "2026-12-13T06:20:00Z"
            }
          },
          {
            "id": "ses_rework",
            "name": "HP｜ハガキ",
            "phase": "running",
            "reviewer": {
              "reviewer": "Veritas",
              "profile": "laa-reviewer",
              "status": "rework",
              "stage": "差し戻し・手直し中",
              "note": "裏側だけ更新されており本番トップ画像の差し替えが未確認です",
              "evidence": "GET https://laa-inc.com/ は旧9/13画像のまま",
              "checkedItems": ["本番 `/` DOM確認", "実画像URL一致確認"],
              "surfaceTruth": {
                "ok": false,
                "required": ["live_hp_root"],
                "failedCodes": ["live_hp_root_unverified", "backend_only_proof"]
              },
              "verifierBy": "reviewer",
              "reworkCount": 1,
              "updatedAt": "2026-12-13T06:22:00Z"
            }
          },
          {
            "id": "ses_verified_archived",
            "name": "済｜アーカイブ済み",
            "phase": "closed",
            "archivedAt": "2026-12-13T06:25:00Z",
            "reviewer": {
              "status": "verified",
              "surfaceTruth": { "ok": true, "required": ["live_hp_root"], "failedCodes": [] }
            }
          },
          {
            "id": "ses_verified_open",
            "name": "済｜未アーカイブ",
            "phase": "awaiting_review",
            "reviewer": {
              "status": "verified",
              "verifierBy": "reviewer",
              "surfaceTruth": { "ok": true, "required": ["ios_testflight"] }
            }
          }
        ]
        """
        let decoded = try JSONDecoder().decode([LAAWorkSession].self, from: Data(json.utf8))
        XCTAssertEqual(decoded.count, 4)

        let verifying = try XCTUnwrap(decoded[0].reviewer)
        XCTAssertTrue(verifying.isActivelyVerifying)
        XCTAssertFalse(verifying.needsAttention)
        XCTAssertEqual(verifying.shortLabel, "Verifying")
        XCTAssertEqual(verifying.verifierDisplayName, "Veritas")

        let rework = try XCTUnwrap(decoded[1].reviewer)
        XCTAssertTrue(rework.needsAttention)
        XCTAssertEqual(rework.shortLabel, "Rework")
        XCTAssertEqual(rework.reworkCount, 1)
        XCTAssertEqual(rework.checkedItems?.count, 2)
        XCTAssertEqual(rework.surfaceTruth?.ok, false)
        XCTAssertEqual(rework.surfaceTruth?.failedCodes, ["live_hp_root_unverified", "backend_only_proof"])

        let tally = LAAWorkReviewerTally(sessions: decoded)
        XCTAssertEqual(tally.verifying, 1)
        XCTAssertEqual(tally.rework, 1)
        XCTAssertEqual(tally.verified, 1, "Archived sessions must not inflate active Veritas tally")
        XCTAssertEqual(tally.queued, 0)
        XCTAssertEqual(tally.needsOwner, 0)
        XCTAssertFalse(tally.isEmpty)
        XCTAssertTrue(tally.accessibilityText.contains("Verifying 1"))
        XCTAssertTrue(tally.accessibilityText.contains("Rework 1"))
    }

    func testWorkPageDecodesArchivedTotalAndRecentArchiveBoundsToTen() throws {
        let json = """
        {
          "items": [],
          "nextCursor": "abc",
          "total": 42,
          "archivedTotal": 3898
        }
        """.data(using: .utf8)!
        let page = try JSONDecoder().decode(LAAWorkPage<LAAWorkSession>.self, from: json)
        XCTAssertEqual(page.total, 42)
        XCTAssertEqual(page.archivedTotal, 3898)
        XCTAssertEqual(page.nextCursor, "abc")

        let legacyJson = """
        { "items": [], "nextCursor": null }
        """.data(using: .utf8)!
        let legacyPage = try JSONDecoder().decode(LAAWorkPage<LAAWorkSession>.self, from: legacyJson)
        XCTAssertNil(legacyPage.archivedTotal)

        XCTAssertEqual(LAAWorkRecentArchive.recentLimit, 10)
        XCTAssertEqual(LAAWorkRecentArchive.resolvedTotal(reported: 3898, loadedCount: 10), 3898)
        XCTAssertEqual(LAAWorkRecentArchive.resolvedTotal(reported: nil, loadedCount: 10), 10)
        XCTAssertNil(LAAWorkRecentArchive.resolvedTotal(reported: nil, loadedCount: 0))
        XCTAssertEqual(LAACopy.WorkTab.recentArchivedLimit(10), "Latest 10")
        XCTAssertEqual(LAACopy.WorkTab.archivedMenuLabel(0), "Archived")
        XCTAssertTrue(LAACopy.WorkTab.archivedMenuLabel(419).contains("419"))

        // Verify bounded() drops non-archived rows and caps archived rows at 10.
        let sampleRows: [LAAWorkSession] = (0..<14).map { index in
            let archivedField = index == 0 ? "null" : "\"2026-12-13T08:\(String(format: "%02d", index)):00Z\""
            let rowJson = """
            {
              "id": "ses_\(String(format: "%016x", index + 1))",
              "name": "Session \(index)",
              "phase": "closed",
              "updatedAt": "2026-12-13T08:00:00Z",
              "archivedAt": \(archivedField)
            }
            """.data(using: .utf8)!
            return try! JSONDecoder().decode(LAAWorkSession.self, from: rowJson)
        }
        let bounded = LAAWorkRecentArchive.bounded(sampleRows)
        XCTAssertEqual(bounded.count, 10)
        XCTAssertTrue(bounded.allSatisfy(\.isArchived))
        XCTAssertEqual(bounded.first?.name, "Session 1")
        XCTAssertEqual(bounded.last?.name, "Session 10")
    }

    func testWorkSessionsSectionPausesPollingOffTabOrWhenCoveredBySheetsOrPushedDetails() {
        XCTAssertTrue(LAAWorkSessionsSection.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true,
            behindSettingsCard: false, hasArchivePrompt: false,
            hasOpenedSession: false, hasLinkedSession: false, hasProjectHome: false,
            showLauncher: false, hasEditingProject: false))
        XCTAssertFalse(LAAWorkSessionsSection.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: false,
            behindSettingsCard: false, hasArchivePrompt: false,
            hasOpenedSession: false, hasLinkedSession: false, hasProjectHome: false,
            showLauncher: false, hasEditingProject: false))
        XCTAssertFalse(LAAWorkSessionsSection.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true,
            behindSettingsCard: true, hasArchivePrompt: false,
            hasOpenedSession: false, hasLinkedSession: false, hasProjectHome: false,
            showLauncher: false, hasEditingProject: false))
        XCTAssertFalse(LAAWorkSessionsSection.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true,
            behindSettingsCard: false, hasArchivePrompt: true,
            hasOpenedSession: false, hasLinkedSession: false, hasProjectHome: false,
            showLauncher: false, hasEditingProject: false))
        XCTAssertFalse(LAAWorkSessionsSection.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true,
            behindSettingsCard: false, hasArchivePrompt: false,
            hasOpenedSession: true, hasLinkedSession: false, hasProjectHome: false,
            showLauncher: false, hasEditingProject: false))
        XCTAssertFalse(LAAWorkSessionsSection.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true,
            behindSettingsCard: false, hasArchivePrompt: false,
            hasOpenedSession: false, hasLinkedSession: true, hasProjectHome: false,
            showLauncher: false, hasEditingProject: false))
        XCTAssertFalse(LAAWorkSessionsSection.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true,
            behindSettingsCard: false, hasArchivePrompt: false,
            hasOpenedSession: false, hasLinkedSession: false, hasProjectHome: true,
            showLauncher: false, hasEditingProject: false))
        XCTAssertFalse(LAAWorkSessionsSection.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true,
            behindSettingsCard: false, hasArchivePrompt: false,
            hasOpenedSession: false, hasLinkedSession: false, hasProjectHome: false,
            showLauncher: true, hasEditingProject: false))
        XCTAssertFalse(LAAWorkSessionsSection.shouldPoll(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true,
            behindSettingsCard: false, hasArchivePrompt: false,
            hasOpenedSession: false, hasLinkedSession: false, hasProjectHome: false,
            showLauncher: false, hasEditingProject: true))
        XCTAssertFalse(LAAWorkSessionsSection.shouldPoll(
            scenePhase: .background, isOnScreen: true, desktop: false, tabActive: true,
            behindSettingsCard: false, hasArchivePrompt: false,
            hasOpenedSession: false, hasLinkedSession: false, hasProjectHome: false,
            showLauncher: false, hasEditingProject: false))
    }

    func testWorkSessionsConditionalETagDropsTagAcrossScopeSwitchOrEmptyList() {
        XCTAssertEqual(
            LAAWorkSessionsSection.conditionalSessionsETag(
                restoredScope: "dev1|false", targetScope: "dev1|false",
                hasSessions: true, cachedETag: "\"etag-active\""),
            "\"etag-active\""
        )
        XCTAssertNil(
            LAAWorkSessionsSection.conditionalSessionsETag(
                restoredScope: "dev1|false", targetScope: "dev1|true",
                hasSessions: true, cachedETag: "\"etag-archived\""),
            "switching active -> archived must not send archived ETag while active rows are still displayed"
        )
        XCTAssertNil(
            LAAWorkSessionsSection.conditionalSessionsETag(
                restoredScope: nil, targetScope: "dev1|false",
                hasSessions: true, cachedETag: "\"etag-active\"")
        )
        XCTAssertNil(
            LAAWorkSessionsSection.conditionalSessionsETag(
                restoredScope: "dev1|false", targetScope: "dev1|false",
                hasSessions: false, cachedETag: "\"etag-active\"")
        )
        XCTAssertNil(
            LAAWorkSessionsSection.conditionalSessionsETag(
                restoredScope: "dev1|false", targetScope: "dev1|false",
                hasSessions: true, cachedETag: "")
        )
    }

    func testWorkSessionsRenderIndexMatchesSessionOrderInNewestProjectAndSearchModes() throws {
        func makeSession(
            _ id: String,
            name: String,
            parent: String? = nil,
            project: String? = nil,
            updated: String,
            phase: String = "idle",
            favorite: Bool = false
        ) throws -> LAAWorkSession {
            var json: [String: Any] = [
                "id": id, "name": name, "nameSource": "owner", "requestId": id,
                "parentId": parent as Any? ?? NSNull(), "workspaceId": "ws_test",
                "profile": "test", "requested": [:], "observed": NSNull(),
                "phase": phase, "createdAt": updated, "updatedAt": updated,
                "favorite": favorite,
                "events": ["lastSeq": 1, "oldestSeq": 1, "cursor": "c"]
            ]
            if let project { json["projectId"] = project }
            return try JSONDecoder().decode(LAAWorkSession.self, from: JSONSerialization.data(withJSONObject: json))
        }

        let projects = try JSONDecoder().decode([LAAWorkProject].self, from: JSONSerialization.data(withJSONObject: [
            ["id": "proj_a", "name": "Alpha"],
            ["id": "proj_b", "name": "Beta"],
            ["id": "proj_arch", "name": "ArchivedProj", "archivedAt": "2026-12-01T00:00:00Z"],
        ]))

        let sessions = try [
            makeSession("root_idle", name: "Idle Root", project: "proj_a", updated: "2026-12-14T01:00:00Z", phase: "idle"),
            makeSession("child_running", name: "Running Child", parent: "root_idle", updated: "2026-12-14T01:05:00Z", phase: "running"),
            makeSession("grandchild_hit", name: "Needle Grandchild", parent: "child_running", updated: "2026-12-14T01:06:00Z", phase: "idle"),
            makeSession("pinned_root", name: "Pinned Root", project: "proj_b", updated: "2026-12-14T00:30:00Z", phase: "idle"),
            makeSession("pinned_child", name: "Pinned Child", parent: "pinned_root", updated: "2026-12-14T00:35:00Z", phase: "idle", favorite: true),
            makeSession("archived_proj_ses", name: "Old Project Session", project: "proj_arch", updated: "2026-12-14T02:00:00Z", phase: "idle"),
            makeSession("self_cycle", name: "Cycle Session", parent: "self_cycle", updated: "2026-12-14T00:10:00Z", phase: "idle"),
        ]

        // 1. Newest mode parity with LAAWorkSessionOrder
        let newest = LAAWorkSessionsSection.RenderIndex.build(
            sessions: sessions, projects: projects, query: "", projectOrder: false)
        let expectedSections = LAAWorkSessionOrder.sections(sessions)
        XCTAssertEqual(newest.active.map(\.id), expectedSections.active.map(\.id))
        XCTAssertEqual(newest.pinned.map(\.id), expectedSections.pinned.map(\.id))
        XCTAssertEqual(newest.recent.map(\.id), expectedSections.recent.map(\.id))
        XCTAssertEqual(newest.active.map(\.id), ["root_idle", "child_running", "grandchild_hit"])
        XCTAssertEqual(newest.pinned.map(\.id), ["pinned_root", "pinned_child"])
        XCTAssertEqual(newest.recent.map(\.id), ["archived_proj_ses", "self_cycle"])
        for row in sessions {
            XCTAssertEqual(newest.depthsByID[row.id], LAAWorkSessionOrder.depth(row, in: sessions),
                           "depth mismatch for \(row.id)")
        }
        XCTAssertEqual(newest.depthsByID["root_idle"], 0)
        XCTAssertEqual(newest.depthsByID["child_running"], 1)
        XCTAssertEqual(newest.depthsByID["grandchild_hit"], 2)
        XCTAssertEqual(newest.depthsByID["self_cycle"], 0)
        XCTAssertEqual(newest.projectNamesByID["proj_a"], "Alpha")
        XCTAssertEqual(newest.projectNamesByID["proj_b"], "Beta")
        XCTAssertEqual(newest.descendants["root_idle"]?.count, 2)

        // 2. Project order parity (children inherit parent's project; archived/missing projects go to ungrouped)
        let byProject = LAAWorkSessionsSection.RenderIndex.build(
            sessions: sessions, projects: projects, query: "", projectOrder: true)
        XCTAssertEqual(byProject.activeProjects.map(\.id), ["proj_a", "proj_b"])
        XCTAssertEqual(byProject.rowsByProjectID["proj_a"]?.map(\.id), ["root_idle", "child_running", "grandchild_hit"])
        XCTAssertEqual(byProject.rowsByProjectID["proj_b"]?.map(\.id), ["pinned_root", "pinned_child"])
        XCTAssertEqual(byProject.ungroupedRows.map(\.id), ["archived_proj_ses", "self_cycle"])

        // 3. Search includes matched descendant's ancestor chain via O(1) dictionary lookup
        let searched = LAAWorkSessionsSection.RenderIndex.build(
            sessions: sessions, projects: projects, query: "Needle", projectOrder: false)
        XCTAssertEqual(searched.allOrdered.map(\.id), ["root_idle", "child_running", "grandchild_hit"])
        XCTAssertEqual(searched.depthsByID["grandchild_hit"], 2)
    }

    func testWorkSessionsRenderIndexCacheReusesIndexForIdenticalInputs() throws {
        func makeSession(_ id: String, name: String, parent: String? = nil, project: String? = nil,
                         updated: String, phase: String = "idle", favorite: Bool = false) throws -> LAAWorkSession {
            var json: [String: Any] = [
                "id": id, "name": name, "nameSource": "owner", "requestId": id,
                "parentId": parent as Any? ?? NSNull(), "workspaceId": "ws_test",
                "profile": "test", "requested": [:], "observed": NSNull(),
                "phase": phase, "createdAt": updated, "updatedAt": updated,
                "favorite": favorite,
                "events": ["lastSeq": 1, "oldestSeq": 1, "cursor": "c"]
            ]
            if let project { json["projectId"] = project }
            return try JSONDecoder().decode(LAAWorkSession.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let projects = try JSONDecoder().decode([LAAWorkProject].self, from: JSONSerialization.data(withJSONObject: [
            ["id": "proj_a", "name": "Alpha"],
            ["id": "proj_b", "name": "Beta"],
        ]))
        let sessions = try [
            makeSession("root", name: "Root", project: "proj_a", updated: "2026-12-14T01:00:00Z"),
            makeSession("child", name: "Child", parent: "root", updated: "2026-12-14T01:05:00Z", phase: "running"),
            makeSession("pinned", name: "Pinned", project: "proj_b", updated: "2026-12-14T00:30:00Z", favorite: true),
        ]

        let cache = LAAWorkSessionsSection.RenderIndexCache()
        XCTAssertEqual(cache.buildCount, 0)

        let first = cache.index(sessions: sessions, projects: projects, query: "", projectOrder: false)
        XCTAssertEqual(cache.buildCount, 1)
        // Repeated identical calls (as on unrelated SwiftUI body re-renders) hit the cache.
        for _ in 0..<5 {
            let again = cache.index(sessions: sessions, projects: projects, query: "", projectOrder: false)
            XCTAssertEqual(again.allOrdered.map(\.id), first.allOrdered.map(\.id))
            XCTAssertEqual(again.active.map(\.id), first.active.map(\.id))
            XCTAssertEqual(again.pinned.map(\.id), first.pinned.map(\.id))
            XCTAssertEqual(again.recent.map(\.id), first.recent.map(\.id))
        }
        XCTAssertEqual(cache.buildCount, 1, "identical inputs must not rebuild the index")
        XCTAssertEqual(first.active.map(\.id), ["root", "child"])
        XCTAssertEqual(first.pinned.map(\.id), ["pinned"])
    }

    func testWorkSessionsRenderIndexCacheInvalidatesOnEveryInputChange() throws {
        func makeSession(_ id: String, name: String, parent: String? = nil, project: String? = nil,
                         updated: String, phase: String = "idle", favorite: Bool = false) throws -> LAAWorkSession {
            var json: [String: Any] = [
                "id": id, "name": name, "nameSource": "owner", "requestId": id,
                "parentId": parent as Any? ?? NSNull(), "workspaceId": "ws_test",
                "profile": "test", "requested": [:], "observed": NSNull(),
                "phase": phase, "createdAt": updated, "updatedAt": updated,
                "favorite": favorite,
                "events": ["lastSeq": 1, "oldestSeq": 1, "cursor": "c"]
            ]
            if let project { json["projectId"] = project }
            return try JSONDecoder().decode(LAAWorkSession.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let projects = try JSONDecoder().decode([LAAWorkProject].self, from: JSONSerialization.data(withJSONObject: [
            ["id": "proj_a", "name": "Alpha"],
            ["id": "proj_b", "name": "Beta"],
        ]))
        let sessions = try [
            makeSession("root", name: "Root", project: "proj_a", updated: "2026-12-14T01:00:00Z"),
            makeSession("child", name: "Needle Child", parent: "root", updated: "2026-12-14T01:05:00Z", phase: "running"),
            makeSession("pinned", name: "Pinned", project: "proj_b", updated: "2026-12-14T00:30:00Z", favorite: true),
        ]

        let cache = LAAWorkSessionsSection.RenderIndexCache()
        let base = cache.index(sessions: sessions, projects: projects, query: "", projectOrder: false)
        XCTAssertEqual(cache.buildCount, 1)

        // 1. query change
        let searched = cache.index(sessions: sessions, projects: projects, query: "Needle", projectOrder: false)
        XCTAssertEqual(cache.buildCount, 2)
        let expectedSearched = LAAWorkSessionsSection.RenderIndex.build(
            sessions: sessions, projects: projects, query: "Needle", projectOrder: false)
        XCTAssertEqual(searched.allOrdered.map(\.id), expectedSearched.allOrdered.map(\.id))
        XCTAssertEqual(searched.allOrdered.map(\.id), ["root", "child"])
        XCTAssertNotEqual(searched.allOrdered.map(\.id), base.allOrdered.map(\.id))

        // 2. projectOrder change
        let byProject = cache.index(sessions: sessions, projects: projects, query: "", projectOrder: true)
        XCTAssertEqual(cache.buildCount, 3)
        let expectedByProject = LAAWorkSessionsSection.RenderIndex.build(
            sessions: sessions, projects: projects, query: "", projectOrder: true)
        XCTAssertEqual(byProject.activeProjects.map(\.id), expectedByProject.activeProjects.map(\.id))
        XCTAssertEqual(byProject.rowsByProjectID["proj_a"]?.map(\.id), expectedByProject.rowsByProjectID["proj_a"]?.map(\.id))
        XCTAssertEqual(byProject.rowsByProjectID["proj_b"]?.map(\.id), expectedByProject.rowsByProjectID["proj_b"]?.map(\.id))
        XCTAssertEqual(byProject.ungroupedRows.map(\.id), expectedByProject.ungroupedRows.map(\.id))

        // 3. sessions change (renamed row)
        var changedSessions = sessions
        changedSessions[0] = try makeSession("root", name: "Root Renamed", project: "proj_a", updated: "2026-12-14T01:00:00Z")
        let afterSessions = cache.index(sessions: changedSessions, projects: projects, query: "", projectOrder: false)
        XCTAssertEqual(cache.buildCount, 4)
        let expectedAfterSessions = LAAWorkSessionsSection.RenderIndex.build(
            sessions: changedSessions, projects: projects, query: "", projectOrder: false)
        XCTAssertEqual(afterSessions.allOrdered.map(\.id), expectedAfterSessions.allOrdered.map(\.id))
        XCTAssertEqual(afterSessions.allOrdered.map(\.name), expectedAfterSessions.allOrdered.map(\.name))
        XCTAssertTrue(afterSessions.allOrdered.contains { $0.name == "Root Renamed" })

        // 4. projects change (renamed project)
        let changedProjects = try JSONDecoder().decode([LAAWorkProject].self, from: JSONSerialization.data(withJSONObject: [
            ["id": "proj_a", "name": "Alpha Renamed"],
            ["id": "proj_b", "name": "Beta"],
        ]))
        let afterProjects = cache.index(sessions: sessions, projects: changedProjects, query: "", projectOrder: false)
        XCTAssertEqual(cache.buildCount, 5)
        let expectedAfterProjects = LAAWorkSessionsSection.RenderIndex.build(
            sessions: sessions, projects: changedProjects, query: "", projectOrder: false)
        XCTAssertEqual(afterProjects.projectNamesByID, expectedAfterProjects.projectNamesByID)
        XCTAssertEqual(afterProjects.projectNamesByID["proj_a"], "Alpha Renamed")

        // 5. returning to the original inputs rebuilds (cache holds only the last key)
        let back = cache.index(sessions: sessions, projects: projects, query: "", projectOrder: false)
        XCTAssertEqual(cache.buildCount, 6)
        XCTAssertEqual(back.allOrdered.map(\.id), base.allOrdered.map(\.id))
        XCTAssertEqual(back.projectNamesByID["proj_a"], "Alpha")
    }

    /// req_b6ad7b6d2864: a session detail preloads its subagent children at 0 ms from
    /// the per-session `<id>:children` cache, filtered strictly to that parent.
    func testSessionDetailChildrenCacheRoundTripsMemoryAndAsyncFilteredToParent() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let directory = folder.appendingPathComponent("session-cache-v2", isDirectory: true)
        let parent = try session("parent", name: "親", updated: "2026-12-23T01:00:00Z", phase: "running")
        let active = try session("child_active", name: "実行中の子", parent: "parent",
                                 updated: "2026-12-23T01:01:00Z", phase: "running")
        let completed = try session("child_done", name: "完了した子", parent: "parent",
                                    updated: "2026-12-23T01:02:00Z", phase: "closed")
        let other = try session("child_other", name: "別の子", parent: "other_parent",
                                updated: "2026-12-23T01:03:00Z", phase: "idle")
        let target = parent.id + ":children"
        let cache = LAAWorkSessionCacheStore(directory: directory)
        cache.save([active, completed, other], store: nil, device: "dev", target: target)
        // First paint reads the saved children synchronously from memory, with no disk or network wait.
        let memoryRows: [LAAWorkSession] = try XCTUnwrap(
            cache.readMemoryOnly([LAAWorkSession].self, device: "dev", target: target))
        XCTAssertEqual(memoryRows.map(\.id), [active.id, completed.id, other.id])
        XCTAssertEqual(memoryRows.filter { $0.parentId == parent.id }.map(\.id), [active.id, completed.id])
        cache.flush()
        // A fresh cache restores the same snapshot off the main actor and fills memory for the next sync read.
        let fresh = LAAWorkSessionCacheStore(directory: directory)
        XCTAssertNil(fresh.readMemoryOnly([LAAWorkSession].self, device: "dev", target: target))
        let loaded: [LAAWorkSession]? = await fresh.readAsync(
            [LAAWorkSession].self, store: nil, device: "dev", target: target)
        let asyncRows = try XCTUnwrap(loaded)
        XCTAssertEqual(asyncRows.map(\.id), [active.id, completed.id, other.id])
        XCTAssertEqual(asyncRows.filter { $0.parentId == parent.id }.map(\.id), [active.id, completed.id])
        let warmed: [LAAWorkSession] = try XCTUnwrap(
            fresh.readMemoryOnly([LAAWorkSession].self, device: "dev", target: target))
        XCTAssertEqual(warmed.map(\.id), [active.id, completed.id, other.id])
    }

    /// req_b6ad7b6d2864: the detail initializer takes preloaded children, including
    /// active and completed/archived children of an active parent, without waiting for the network.
    func testSessionDetailAcceptsActiveAndArchivedInitialChildren() throws {
        func makeSession(_ id: String, name: String, parent: String? = nil,
                         phase: String, archivedAt: String? = nil) throws -> LAAWorkSession {
            var json: [String: Any] = [
                "id": id, "name": name, "nameSource": "owner", "requestId": id,
                "parentId": parent as Any? ?? NSNull(), "workspaceId": "ws_test",
                "profile": "test", "requested": [:], "observed": NSNull(),
                "phase": phase, "createdAt": "2026-12-23T01:00:00Z", "updatedAt": "2026-12-23T01:00:00Z",
                "favorite": false,
                "events": ["lastSeq": 1, "oldestSeq": 1, "cursor": "c"]
            ]
            if let archivedAt { json["archivedAt"] = archivedAt }
            return try JSONDecoder().decode(LAAWorkSession.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let parent = try makeSession("parent", name: "実行中の親", phase: "running")
        let active = try makeSession("child_active", name: "実行中の子", parent: "parent", phase: "running")
        let completed = try makeSession("child_done", name: "完了した子", parent: "parent", phase: "closed")
        let archived = try makeSession("child_archived", name: "アーカイブ済みの子", parent: "parent",
                                       phase: "closed", archivedAt: "2026-12-22T00:00:00Z")
        let detail = LAAWorkSessionDetail(id: parent.id, projects: [], workspaces: [],
                                          drafts: ComposerDraftStore(capacity: .max),
                                          seed: parent, initialChildren: [active, completed, archived])
        XCTAssertEqual(detail.id, parent.id)
        XCTAssertEqual(detail.seed?.id, parent.id)
    }

    /// req_b6ad7b6d2864: archived children fold under their archived parent in the
    /// RenderIndex that the Recent Archived section now uses.
    func testArchivedRenderIndexFoldsChildrenUnderArchivedParent() throws {
        func makeSession(_ id: String, name: String, parent: String? = nil,
                         updated: String, phase: String = "closed") throws -> LAAWorkSession {
            let json: [String: Any] = [
                "id": id, "name": name, "nameSource": "owner", "requestId": id,
                "parentId": parent as Any? ?? NSNull(), "workspaceId": "ws_test",
                "profile": "test", "requested": [:], "observed": NSNull(),
                "phase": phase, "createdAt": updated, "updatedAt": updated,
                "favorite": false, "archivedAt": updated,
                "events": ["lastSeq": 1, "oldestSeq": 1, "cursor": "c"]
            ]
            return try JSONDecoder().decode(LAAWorkSession.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let projects = try JSONDecoder().decode([LAAWorkProject].self, from: JSONSerialization.data(withJSONObject: [
            ["id": "proj_a", "name": "Alpha"],
        ]))
        let parent = try makeSession("archived_parent", name: "Archived Parent",
                                     updated: "2026-12-20T01:00:00Z")
        let childNewer = try makeSession("archived_child_newer", name: "Newer Child", parent: "archived_parent",
                                         updated: "2026-12-20T03:00:00Z")
        let childOlder = try makeSession("archived_child_older", name: "Older Child", parent: "archived_parent",
                                         updated: "2026-12-20T02:00:00Z")
        let other = try makeSession("archived_other", name: "Other Archived",
                                    updated: "2026-12-20T00:00:00Z")
        let index = LAAWorkSessionsSection.RenderIndex.build(
            sessions: [parent, childNewer, childOlder, other], projects: projects, query: "", projectOrder: false)
        XCTAssertEqual(index.allOrdered.map(\.id),
                       ["archived_parent", "archived_child_newer", "archived_child_older", "archived_other"])
        XCTAssertEqual(index.descendants["archived_parent"]?.map(\.id),
                       ["archived_child_newer", "archived_child_older"])
        XCTAssertEqual(index.depthsByID["archived_parent"], 0)
        XCTAssertEqual(index.depthsByID["archived_child_newer"], 1)
        XCTAssertEqual(index.depthsByID["archived_child_older"], 1)
        XCTAssertEqual(LAAWorkSessionOrder.visible(index.allOrdered, expanded: []).map(\.id),
                       ["archived_parent", "archived_other"])
        XCTAssertEqual(LAAWorkSessionOrder.visible(index.allOrdered, expanded: ["archived_parent"]).map(\.id),
                       index.allOrdered.map(\.id))
    }

    /// A picked file's bytes as Photos hands them over: encoded at `pixels`, with an EXIF orientation.
    private func encodedPicture(pixels: CGSize, orientation: Int = 1, type: CFString = "public.jpeg" as CFString) throws -> Data {
        let picture = busyPicture(pixels: pixels, tile: 4, scale: 1)
        let cgImage = try XCTUnwrap(picture.cgImage)
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type, 1, nil))
        CGImageDestinationAddImage(destination, cgImage, [
            kCGImagePropertyOrientation: orientation,
            kCGImageDestinationLossyCompressionQuality: 0.95,
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testWorkPicturesFromPickedBytesFitTheUploadAndKeepTheirOrientation() throws {
        // req_4eeb67a53042: a picked photo or screenshot goes up decoded straight to the upload
        // size (never a full-size bitmap), within 900 000 bytes and 1600 px, upright.
        let large = try encodedPicture(pixels: CGSize(width: 4032, height: 3024))
        XCTAssertGreaterThan(large.count, LAAWorkImageAttachment.maxBytes, "the fixture is larger than one upload")
        let jpegLarge = try LAAWorkImageAttachment.jpeg(fromData: large).get()
        XCTAssertLessThanOrEqual(jpegLarge.count, LAAWorkImageAttachment.maxBytes)
        let sent = try XCTUnwrap(UIImage(data: jpegLarge))
        XCTAssertEqual(sent.size.width * sent.scale, 1600)
        XCTAssertEqual(sent.size.height * sent.scale, 1200)

        let screenshot = try encodedPicture(pixels: CGSize(width: 1320, height: 2868), type: "public.png" as CFString)
        let shot = try XCTUnwrap(UIImage(data: LAAWorkImageAttachment.jpeg(fromData: screenshot).get()))
        XCTAssertEqual(max(shot.size.width, shot.size.height) * shot.scale, 1600)

        // EXIF orientation 6 (taken in portrait): the upload is upright, 200 × 400.
        let rotated = try encodedPicture(pixels: CGSize(width: 400, height: 200), orientation: 6)
        let upright = try XCTUnwrap(UIImage(data: LAAWorkImageAttachment.jpeg(fromData: rotated).get()))
        XCTAssertEqual(upright.size.width * upright.scale, 200)
        XCTAssertEqual(upright.size.height * upright.scale, 400)

        // Bytes that aren't a picture say so, instead of a request to shrink it.
        XCTAssertEqual(LAAWorkImageAttachment.jpeg(fromData: Data("not a picture".utf8)), .failure(.unreadable))
        XCTAssertFalse(LAAWorkImageAttachment.message(.unreadable).contains("小さく"))
        XCTAssertFalse(LAAWorkImageAttachment.message(.tooLarge).contains("小さくして"))
        // Bridge payload_too_large maps to explicit 4 MB guidance.
        let tooLargeErr = LAABridgeHTTPError(status: 413, code: "payload_too_large", message: "too large", retryable: false, details: nil, requestId: nil, currentETag: nil)
        XCTAssertTrue(LAAWorkHTTP.message(tooLargeErr).contains("4MB"))
        // Bridge quota_exhausted distinguishes usage_limit from probe_unavailable and route_refused.
        let usageLimitErr = LAABridgeHTTPError(status: 409, code: "quota_exhausted", message: "exhausted", retryable: true, details: .object(["kind": .string("usage_limit")]), requestId: nil, currentETag: nil)
        XCTAssertTrue(LAAWorkHTTP.message(usageLimitErr).contains("利用枠が尽きています"))
        let probeErr = LAABridgeHTTPError(status: 409, code: "quota_exhausted", message: "unreadable", retryable: true, details: .object(["kind": .string("probe_unavailable")]), requestId: nil, currentETag: nil)
        XCTAssertTrue(LAAWorkHTTP.message(probeErr).contains("利用枠を読み取れませんでした"))
        let routeErr = LAABridgeHTTPError(status: 409, code: "quota_exhausted", message: "refused", retryable: true, details: .object(["kind": .string("route_refused")]), requestId: nil, currentETag: nil)
        XCTAssertTrue(LAAWorkHTTP.message(routeErr).contains("開始できません"))
        // Four fit the Bridge's 4 MiB image budget.
        XCTAssertLessThanOrEqual(LAAWorkImageAttachment.maxPictures * LAAWorkImageAttachment.maxBytes, 4 * 1024 * 1024)
    }
    // MARK: - Compute header & Google sheet (Iris spec)

    private func decodeSnapshot(_ json: String) throws -> LAAReviewerSnapshot {
        try JSONDecoder().decode(LAAReviewerSnapshot.self, from: Data(json.utf8))
    }

    private func isoDate(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private func computeSession(
        _ id: String,
        ref: String? = nil,
        name: String = "Session",
        phase: String = "running",
        account: String? = nil,
        updatedAt: String = "2026-12-14T04:00:00.000Z",
        requested: [String: String] = ["provider": "antigravity", "model": "gemini-4-neon", "effort": "high"],
        observed: [String: String]? = nil,
        reviewer: [String: Any]? = nil,
        colab: [String: Any]? = nil
    ) throws -> LAAWorkSession {
        var json: [String: Any] = [
            "id": id, "name": name, "phase": phase,
            "createdAt": updatedAt, "updatedAt": updatedAt,
            "requested": requested, "observed": observed ?? requested,
        ]
        if let ref { json["ref"] = ref }
        if let account { json["account"] = account }
        if let reviewer { json["reviewer"] = reviewer }
        if let colab { json["colab"] = colab }
        return try JSONDecoder().decode(LAAWorkSession.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func googleAccount(
        _ id: String,
        available: Bool? = true,
        weekly: Double? = 50,
        fiveHour: Double? = 50,
        fiveDisabled: Bool = false,
        weeklyDisabled: Bool = false,
        weeklyReset: String? = nil
    ) -> LAAReviewerSnapshot.Compute.Google.Account {
        .init(
            id: id, endsOn: nil, available: available, fresh: true, activeSessions: nil,
            fiveHour: .init(remaining: fiveHour, resetsAt: nil, disabled: fiveDisabled),
            weekly: .init(remaining: weekly, resetsAt: weeklyReset, disabled: weeklyDisabled)
        )
    }

    private func googleCompute(
        preferred: String?,
        active: String?,
        reason: String? = nil,
        accounts: [LAAReviewerSnapshot.Compute.Google.Account]
    ) -> LAAReviewerSnapshot.Compute.Google {
        .init(preferred: preferred, active: active, failoverActive: preferred != active,
              reason: reason, fresh: true, accounts: accounts)
    }

    func testReviewerSnapshotDecodesComputeResilientlyAndBackwardCompatible() throws {
        let json = """
        {
          "state": "running", "open": 2, "deferred": 1, "batchSize": 2,
          "checkedAt": "2026-12-14T04:00:00.000Z",
          "events": [{"at": "2026-12-14T03:58:00.000Z", "kind": "started", "count": 2}],
          "ultra2": {"active": 3, "limit": 5, "balance": 2342.71, "rate": 1.84, "observedAt": 1797933822840},
          "compute": {
            "schema": "1",
            "google": {
              "preferred": "ultra1", "active": "ultra2", "failoverActive": true, "reason": "weekly", "fresh": true,
              "accounts": [
                {"id": "ultra1", "endsOn": "2026-12-27", "available": true, "fresh": true, "activeSessions": 0,
                 "fiveHour": {"remaining": 100, "resetsAt": "2026-12-14T05:00:00.000Z", "disabled": true},
                 "weekly": {"remaining": 0, "resetsAt": "2026-12-16T07:03:00.000Z", "disabled": false}},
                {"id": "ultra2", "endsOn": null, "available": true, "fresh": true, "activeSessions": 15,
                 "fiveHour": {"remaining": 52, "resetsAt": "2026-12-14T05:00:00.000Z", "disabled": false},
                 "weekly": {"remaining": 44, "resetsAt": "2026-12-20T00:00:00.000Z", "disabled": false}}
              ]
            },
            "colab": {
              "preferred": "ultra1", "fresh": true,
              "accounts": [
                {"id": "ultra1", "active": 2, "limit": 5, "balance": 1799, "rate": 2.43, "fresh": true},
                {"id": "ultra2", "active": 3, "limit": 5, "balance": 2253, "rate": 1.84, "fresh": true}
              ],
              "llm": {"state": "running", "gpu": "A100", "account": "ultra1"}
            },
            "web": {
              "activeAccount": "ultra1", "fresh": true,
              "accounts": [
                {"id": "ultra1", "running": 0, "queued": 0, "submits24h": 4,
                 "lastSubmitAt": "2026-12-13T09:00:00.000Z", "lastModel": "carbon", "limited": false, "fresh": true}
              ]
            }
          }
        }
        """
        let snapshot = try decodeSnapshot(json)
        XCTAssertEqual(snapshot.state, "running")
        XCTAssertEqual(snapshot.ultra2?.active, 3)
        XCTAssertEqual(snapshot.compute?.schema, "1")
        XCTAssertEqual(snapshot.compute?.google?.preferred, "ultra1")
        XCTAssertEqual(snapshot.compute?.google?.active, "ultra2")
        XCTAssertEqual(snapshot.compute?.google?.failoverActive, true)
        XCTAssertEqual(snapshot.compute?.google?.reason, "weekly")
        XCTAssertEqual(snapshot.compute?.google?.accounts.first?.fiveHour?.disabled, true)
        XCTAssertEqual(snapshot.compute?.google?.accounts.first?.fiveHour?.remaining, 100)
        XCTAssertEqual(snapshot.compute?.google?.accounts.last?.fiveHour?.remaining, 52)
        XCTAssertEqual(snapshot.compute?.google?.accounts.last?.weekly?.remaining, 44)
        XCTAssertEqual(snapshot.compute?.google?.accounts.first?.endsOn, "2026-12-27")
        XCTAssertEqual(snapshot.compute?.colab?.llm?.gpu, "A100")
        XCTAssertEqual(snapshot.compute?.web?.accounts.first?.lastModel, "carbon")

        let legacy = try decodeSnapshot(#"{"state":"queued","open":2,"events":[]}"#)
        XCTAssertNil(legacy.compute)
        XCTAssertEqual(legacy.state, "queued")
        let malformed = try decodeSnapshot(#"{"state":"queued","events":[],"compute":"broken"}"#)
        XCTAssertNil(malformed.compute)

        let session = try computeSession(
            "ses_counts", ref: "S18",
            reviewer: ["status": "rework", "checkedCount": 4, "unmetCount": 2, "residualCount": 1],
            colab: ["state": "active", "scope": "session", "account": "ultra1",
                    "freshUntil": "2026-12-14T05:00:00.000Z"]
        )
        XCTAssertEqual(session.reviewer?.checkedCount, 4)
        XCTAssertEqual(session.reviewer?.unmetCount, 2)
        XCTAssertEqual(session.reviewer?.residualCount, 1)
        XCTAssertEqual(session.colab?.account, "ultra1")
    }

    func testComputeGoogleHeaderFormatsFailoverPriorityLimitedProAndAfter1228() {
        let failover = googleCompute(preferred: "ultra1", active: "ultra2", accounts: [
            googleAccount("ultra1", weekly: 0), googleAccount("ultra2"),
        ])
        let failoverHeader = LAAWorkComputePresentation.googleHeader(failover)
        XCTAssertEqual(failoverHeader.full.map(\.text).joined(), "Ultra 2")
        XCTAssertEqual(failoverHeader.narrow.map(\.text).joined(), "U2")
        XCTAssertEqual(failoverHeader.full.last?.tone, .text)

        let pro = googleCompute(preferred: "ultra1", active: "pro", accounts: [
            googleAccount("ultra1"), googleAccount("pro"),
        ])
        XCTAssertEqual(LAAWorkComputePresentation.googleHeader(pro).full.map(\.text).joined(), "AI Pro")
        XCTAssertEqual(LAAWorkComputePresentation.googleHeader(pro).narrow.map(\.text).joined(), "Pro")

        let priority = googleCompute(preferred: "ultra1", active: "ultra1", accounts: [
            googleAccount("ultra1"), googleAccount("ultra2"),
        ])
        XCTAssertEqual(LAAWorkComputePresentation.googleHeader(priority).full.map(\.text).joined(), "Ultra 1")
        XCTAssertEqual(LAAWorkComputePresentation.googleHeader(priority).narrow.map(\.text).joined(), "U1")

        let limited = googleCompute(preferred: "ultra1", active: nil, reason: "weekly", accounts: [
            googleAccount("ultra1", available: false, weekly: 0), googleAccount("ultra2", available: false, weekly: 0),
        ])
        XCTAssertTrue(LAAWorkComputePresentation.allExhausted(limited))
        XCTAssertEqual(LAAWorkComputePresentation.googleHeader(limited).full.map(\.text).joined(), "Ultra Limited")

        let unknownUse = googleCompute(preferred: "ultra1", active: nil, accounts: [googleAccount("ultra1")])
        XCTAssertEqual(LAAWorkComputePresentation.googleHeader(unknownUse).full.map(\.text).joined(), "Ultra 1")
        XCTAssertEqual(LAAWorkComputePresentation.googleHeader(unknownUse).full.first?.tone, .secondaryText)

        let after1228 = googleCompute(preferred: "ultra1", active: "ultra2", accounts: [googleAccount("ultra2")])
        let afterHeader = LAAWorkComputePresentation.googleHeader(after1228)
        XCTAssertEqual(afterHeader.full.map(\.text).joined(), "Ultra 2")
        XCTAssertEqual(afterHeader.narrow.map(\.text).joined(), "U2")
        XCTAssertFalse(afterHeader.full.map(\.text).joined().contains("Ultra 1"))
        XCTAssertFalse(afterHeader.narrow.map(\.text).joined().contains("U1"))

        XCTAssertEqual(LAAWorkComputePresentation.googleHeader(nil).full.map(\.text).joined(), "Ultra —")

        // Status words and eligible ordering: pro only while in use; Ultra 1 above Ultra 2.
        let withPro = googleCompute(preferred: "ultra1", active: "ultra1", accounts: [
            googleAccount("ultra2"), googleAccount("pro"), googleAccount("ultra1"),
        ])
        let visible = LAAWorkComputePresentation.googleAccounts(withPro, active: "ultra1")
        XCTAssertEqual(visible.map(\.id), ["ultra1", "ultra2"])
        let inUse = LAAWorkComputePresentation.googleStatusWords(
            accountId: "ultra1", active: "ultra1", preferred: "ultra1", account: visible[0])
        XCTAssertEqual(inUse.map(\.text), ["In Use"])
        XCTAssertEqual(inUse.first?.tone, .link)
        let limitedWords = LAAWorkComputePresentation.googleStatusWords(
            accountId: "ultra1", active: "ultra2", preferred: "ultra1",
            account: googleAccount("ultra1", available: true, weekly: 0))
        XCTAssertEqual(limitedWords.map(\.text), ["Priority", "Limited"])
    }

    func testComputeWebStatesAgesAndDetailFormatting() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func webAccount(
            id: String = "ultra1",
            running: Int? = 0,
            queued: Int? = 0,
            submits: Int? = 4,
            lastSubmitAt: Date? = nil,
            lastModel: String? = "carbon",
            limited: Bool? = false,
            fresh: Bool? = true
        ) -> LAAReviewerSnapshot.Compute.Web.Account {
            .init(id: id, running: running, queued: queued, submits24h: submits,
                  lastSubmitAt: lastSubmitAt.map(isoDate), lastModel: lastModel,
                  limited: limited, fresh: fresh)
        }
        func web(_ account: LAAReviewerSnapshot.Compute.Web.Account, fresh: Bool? = true) -> LAAReviewerSnapshot.Compute.Web {
            .init(activeAccount: "ultra1", fresh: fresh, accounts: [account])
        }

        let nowHeader = LAAWorkComputePresentation.webHeader(
            web(webAccount(running: 1, lastSubmitAt: now.addingTimeInterval(-600))), now: now)
        XCTAssertEqual(nowHeader.full, "Web Now")
        XCTAssertEqual(nowHeader.tone, .link)
        XCTAssertEqual(nowHeader.shape, "●")
        XCTAssertEqual(nowHeader.accessible, "実行中")

        let limitedHeader = LAAWorkComputePresentation.webHeader(
            web(webAccount(lastSubmitAt: now.addingTimeInterval(-19 * 3600), limited: true)), now: now)
        XCTAssertEqual(limitedHeader.full, "Web Limited")
        XCTAssertEqual(limitedHeader.tone, .text)

        let queuedHeader = LAAWorkComputePresentation.webHeader(web(webAccount(queued: 2)), now: now)
        XCTAssertEqual(queuedHeader.full, "Web Queued")

        let ageHeader = LAAWorkComputePresentation.webHeader(
            web(webAccount(lastSubmitAt: now.addingTimeInterval(-19 * 3600))), now: now)
        XCTAssertEqual(ageHeader.full, "Web 19h")
        XCTAssertEqual(ageHeader.accessible, "最後の使用は19時間前")
        XCTAssertEqual(ageHeader.shape, "○")

        let idleHeader = LAAWorkComputePresentation.webHeader(
            web(webAccount(submits: 1, lastSubmitAt: now.addingTimeInterval(-2 * 86_400))), now: now)
        XCTAssertEqual(idleHeader.full, "Web Idle")

        let unreadHeader = LAAWorkComputePresentation.webHeader(
            web(webAccount(running: 1, fresh: false)), now: now)
        XCTAssertEqual(unreadHeader.full, "Web —")
        XCTAssertEqual(unreadHeader.accessible, "未確認")
        XCTAssertEqual(LAAWorkComputePresentation.webHeader(nil, now: now).full, "Web —")

        XCTAssertEqual(LAAWorkComputePresentation.shortAge(180), "3m")
        XCTAssertEqual(LAAWorkComputePresentation.shortAge(19 * 3600), "19h")
        XCTAssertEqual(LAAWorkComputePresentation.shortAge(2 * 86_400), "2d")
        XCTAssertEqual(LAAWorkComputePresentation.japaneseAge(fromShort: "19h"), "19時間")
        XCTAssertEqual(LAAWorkComputePresentation.japaneseAge(fromShort: "3m"), "3分")
        XCTAssertEqual(LAAWorkComputePresentation.japaneseAge(fromShort: "2d"), "2日")

        XCTAssertEqual(LAAWorkComputePresentation.webDetail(webAccount()), "24h 4 · Carbon")
        XCTAssertEqual(LAAWorkComputePresentation.webDetail(webAccount(running: 1, queued: 2)), "Running 1 · Queued 2 · 24h 4 · Carbon")
        XCTAssertNil(LAAWorkComputePresentation.webDetail(webAccount(fresh: false)))
        XCTAssertNil(LAAWorkComputePresentation.webDetail(webAccount(submits: nil, lastModel: nil)))
        XCTAssertEqual(LAAWorkComputePresentation.webModelName("gemini-carbon"), "Carbon")
        XCTAssertEqual(LAAWorkComputePresentation.webModelName("neon-high"), "Neon")
        XCTAssertEqual(LAAWorkComputePresentation.webState(webAccount(fresh: false), now: now), .unreadable)
        XCTAssertEqual(LAAWorkComputePresentation.webState(webAccount(limited: true), now: now), .limited)
        XCTAssertEqual(LAAWorkComputePresentation.webState(webAccount(queued: 3), now: now), .queued)
        XCTAssertEqual(LAAWorkComputePresentation.webState(webAccount(lastSubmitAt: now.addingTimeInterval(-120)), now: now), .age("2m"))
        XCTAssertEqual(LAAWorkComputePresentation.webState(webAccount(), now: now), .idle)
    }

    func testComputeGoogleRemainingPercentConversionAndExhaustionThreshold() {
        XCTAssertEqual(LAAWorkComputePresentation.remainingFraction(40.5), 0.405)
        XCTAssertEqual(LAAWorkComputePresentation.remainingFraction(100), 1)
        XCTAssertEqual(LAAWorkComputePresentation.remainingFraction(0), 0)
        XCTAssertEqual(LAAWorkComputePresentation.remainingFraction(nil), nil)
        XCTAssertEqual(LAAWorkComputePresentation.remainingFraction(140), 1)
        XCTAssertEqual(LAAWorkComputePresentation.remainingFraction(-5), 0)
        XCTAssertEqual(LAAWorkComputePresentation.remainingPercentText(40.5), "41%")
        XCTAssertEqual(LAAWorkComputePresentation.remainingPercentText(98.3), "98%")
        XCTAssertEqual(LAAWorkComputePresentation.remainingPercentText(0), "0%")
        XCTAssertEqual(LAAWorkComputePresentation.remainingPercentText(100), "100%")
        XCTAssertEqual(LAAWorkComputePresentation.remainingPercentText(nil), "—")

        // Bridge treats <= 2% remaining as exhausted; available:false also exhausts.
        XCTAssertTrue(LAAWorkComputePresentation.isAccountExhausted(googleAccount("ultra1", available: true, weekly: 2)))
        XCTAssertTrue(LAAWorkComputePresentation.isAccountExhausted(googleAccount("ultra1", available: true, weekly: 0)))
        XCTAssertFalse(LAAWorkComputePresentation.isAccountExhausted(googleAccount("ultra1", available: true, weekly: 3)))
        XCTAssertTrue(LAAWorkComputePresentation.isAccountExhausted(googleAccount("ultra1", available: false, weekly: 50)))
        XCTAssertFalse(LAAWorkComputePresentation.isAccountExhausted(
            googleAccount("ultra1", available: true, weekly: 0, weeklyDisabled: true)))
    }

    func testComputeGoogleProSub4VisibilityAndNaming() {
        XCTAssertEqual(LAAWorkComputePresentation.normalizeAccount("sub4"), "pro")
        XCTAssertEqual(LAAWorkComputePresentation.accountName("sub4"), "AI Pro")
        XCTAssertEqual(LAAWorkComputePresentation.shortAccountName("sub4"), "Pro")

        let priority = googleCompute(preferred: "ultra1", active: "ultra1", accounts: [
            googleAccount("ultra1"), googleAccount("sub4"),
        ])
        let hidden = LAAWorkComputePresentation.googleAccounts(priority, active: "ultra1")
        XCTAssertEqual(hidden.map(\.id), ["ultra1"], "AI Pro stays hidden while not in use")

        let proActive = googleCompute(preferred: "ultra1", active: "sub4", accounts: [
            googleAccount("ultra1"), googleAccount("sub4"),
        ])
        let visible = LAAWorkComputePresentation.googleAccounts(proActive, active: "pro")
        XCTAssertEqual(visible.map(\.id), ["ultra1", "sub4"])
        XCTAssertEqual(visible.map { LAAWorkComputePresentation.accountName($0.id) }, ["Ultra 1", "AI Pro"])
        let header = LAAWorkComputePresentation.googleHeader(proActive)
        XCTAssertEqual(header.full.map(\.text).joined(), "AI Pro")
        XCTAssertEqual(header.narrow.map(\.text).joined(), "Pro")
        let words = LAAWorkComputePresentation.googleStatusWords(
            accountId: "pro", active: "pro", preferred: "ultra1", account: googleAccount("sub4"))
        XCTAssertEqual(words.map(\.text), ["In Use"])
    }

    func testComputeColabLineNarrowUnreadAndAtLimit() {
        let colab = LAAReviewerSnapshot.Compute.Colab(
            preferred: "ultra1", fresh: true,
            accounts: [
                .init(id: "ultra1", active: 2, limit: 5, balance: 1799, rate: 2.43, fresh: true),
                .init(id: "ultra2", active: 3, limit: 5, balance: 2253, rate: 1.84, fresh: true),
            ],
            llm: .init(state: "running", gpu: "A100", account: "ultra1")
        )
        XCTAssertEqual(
            LAAWorkComputePresentation.colabSegments(colab, narrow: false).map(\.text).joined(),
            "Colab U1 2/5 · U2 3/5")
        XCTAssertEqual(
            LAAWorkComputePresentation.colabSegments(colab, narrow: true).map(\.text).joined(),
            "Colab U1 2 · U2 3")
        XCTAssertEqual(LAAWorkComputePresentation.colabLLM(colab).text, "Running · A100 · Ultra 1")
        XCTAssertEqual(LAAWorkComputePresentation.colabLLM(colab).tone, .link)
        let activeLLM = LAAReviewerSnapshot.Compute.Colab(
            preferred: "ultra1", fresh: true, accounts: [],
            llm: .init(state: "active", gpu: "A100", account: "ultra1")
        )
        XCTAssertEqual(LAAWorkComputePresentation.colabLLM(activeLLM).text, "Running · A100 · Ultra 1")
        XCTAssertEqual(LAAWorkComputePresentation.colabLLM(activeLLM).tone, .link)
        let runningLLM = LAAReviewerSnapshot.Compute.Colab(
            preferred: "ultra1", fresh: true, accounts: [],
            llm: .init(state: "running", gpu: "A100", account: "ultra1")
        )
        XCTAssertEqual(LAAWorkComputePresentation.colabLLM(runningLLM).text, "Running · A100 · Ultra 1")
        XCTAssertEqual(LAAWorkComputePresentation.colabLLM(runningLLM).tone, .link)

        let unread = LAAReviewerSnapshot.Compute.Colab(
            preferred: "ultra1", fresh: true,
            accounts: [
                .init(id: "ultra1", active: 2, limit: 5, balance: 1799, rate: 2.43, fresh: false),
                .init(id: "ultra2", active: 3, limit: 5, balance: 2253, rate: 1.84, fresh: true),
            ],
            llm: .init(state: "stopped", gpu: nil, account: nil)
        )
        XCTAssertEqual(
            LAAWorkComputePresentation.colabSegments(unread, narrow: false).map(\.text).joined(),
            "Colab U1 — · U2 3/5")
        XCTAssertEqual(LAAWorkComputePresentation.colabLLM(unread).text, "Stopped")

        let full = LAAReviewerSnapshot.Compute.Colab(
            preferred: "ultra1", fresh: true,
            accounts: [
                .init(id: "ultra1", active: 5, limit: 5, balance: 812, rate: 2.43, fresh: true),
            ],
            llm: nil
        )
        let segments = LAAWorkComputePresentation.colabSegments(full, narrow: false)
        let accountSegment = segments.last
        XCTAssertEqual(accountSegment?.text, "U1 5/5")
        XCTAssertEqual(accountSegment?.medium, true)
        XCTAssertEqual(accountSegment?.tone, .text)

        XCTAssertEqual(
            LAAWorkComputePresentation.colabSegments(nil, narrow: false).map(\.text).joined(),
            "Colab —")
    }

    func testComputeGoogleLeadSentencesAndResetSecondLine() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = isoDate(now.addingTimeInterval(2 * 86_400))
        let failover = googleCompute(preferred: "ultra1", active: "ultra2", reason: "weekly", accounts: [
            googleAccount("ultra1", weekly: 0, weeklyReset: reset), googleAccount("ultra2"),
        ])
        let weeklyLead = LAAWorkComputePresentation.googleLead(failover, now: now)
        XCTAssertEqual(weeklyLead.sentence, "Ultra 1の週間枠を使い切ったため、Ultra 2で実行しています。")
        XCTAssertTrue(weeklyLead.second?.contains("Ultra 1は") == true)
        XCTAssertTrue(weeklyLead.second?.hasSuffix("に回復します。") == true)

        let fiveHour = googleCompute(preferred: "ultra1", active: "ultra2", reason: "five_hour", accounts: [
            googleAccount("ultra1", weekly: 50), googleAccount("ultra2"),
        ])
        XCTAssertEqual(
            LAAWorkComputePresentation.googleLead(fiveHour, now: now).sentence,
            "Ultra 1の5時間枠を使い切ったため、Ultra 2で実行しています。")
        let other = googleCompute(preferred: "ultra1", active: "ultra2", reason: "other", accounts: [
            googleAccount("ultra1"), googleAccount("ultra2"),
        ])
        XCTAssertEqual(
            LAAWorkComputePresentation.googleLead(other, now: now).sentence,
            "Ultra 1を使えないため、Ultra 2で実行しています。")

        let priority = googleCompute(preferred: "ultra1", active: "ultra1", accounts: [
            googleAccount("ultra1"), googleAccount("ultra2"),
        ])
        XCTAssertEqual(
            LAAWorkComputePresentation.googleLead(priority, now: now).sentence,
            "優先のUltra 1で実行しています。")
        XCTAssertNil(LAAWorkComputePresentation.googleLead(priority, now: now).second)

        let limited = googleCompute(preferred: "ultra1", active: nil, reason: "weekly", accounts: [
            googleAccount("ultra1", available: false, weekly: 0), googleAccount("ultra2", available: false, weekly: 0),
        ])
        XCTAssertEqual(
            LAAWorkComputePresentation.googleLead(limited, now: now).sentence,
            "使えるGoogleの枠がありません。")

        XCTAssertEqual(
            LAAWorkComputePresentation.googleLead(nil, now: now).sentence,
            "使用状況は確認できていません。")

        let unknown = LAAWorkComputePresentation.accessibilityValue(nil, now: now)
        XCTAssertTrue(unknown.contains("未確認"))
        XCTAssertFalse(unknown.contains("0"))
    }

    func testComputeHeaderCompositionAndAccessibilityValue() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let compute = LAAReviewerSnapshot.Compute(
            schema: "1",
            google: googleCompute(preferred: "ultra1", active: "ultra2", reason: "weekly", accounts: [
                googleAccount("ultra1", weekly: 0, fiveHour: 100, fiveDisabled: true),
                googleAccount("ultra2", weekly: 44, fiveHour: 52),
            ]),
            colab: .init(preferred: "ultra1", fresh: true, accounts: [
                .init(id: "ultra1", active: 2, limit: 5, balance: 1799, rate: 2.43, fresh: true),
                .init(id: "ultra2", active: 3, limit: 5, balance: 2253, rate: 1.84, fresh: true),
            ], llm: nil),
            web: .init(activeAccount: "ultra1", fresh: true, accounts: [
                .init(id: "ultra1", running: 0, queued: 0, submits24h: 4,
                      lastSubmitAt: isoDate(now.addingTimeInterval(-19 * 3600)), lastModel: "carbon",
                      limited: false, fresh: true),
            ])
        )
        let header = LAAWorkComputePresentation.header(compute: compute, now: now)
        XCTAssertEqual(header.googleFull.map(\.text).joined(), "Ultra 2")
        XCTAssertEqual(header.googleNarrow.map(\.text).joined(), "U2")
        XCTAssertEqual(header.webFull, "Web 19h")
        XCTAssertEqual(header.colabFull.map(\.text).joined(), "Colab U1 2/5 · U2 3/5")
        XCTAssertEqual(header.colabNarrow.map(\.text).joined(), "Colab U1 2 · U2 3")
        XCTAssertEqual(
            header.accessibilityValue,
            "優先はUltra 1、現在はUltra 2で実行中。Colab、Ultra 1は5枠中2枠、残り1,799 CU、Ultra 2は5枠中3枠、残り2,253 CU。Web Gemini、最後の使用は19時間前。")

        // Time helpers: reset labels and ends date.
        XCTAssertEqual(LAAWorkComputePresentation.endsLabel("2026-12-27"), "12/27")
        XCTAssertEqual(LAAWorkComputePresentation.endsLabel(nil), nil)
        XCTAssertNotNil(LAAWorkComputePresentation.resetLabel(isoDate(now.addingTimeInterval(3600)), now: now))
    }

    func testReviewerMergedHistoryDurationsAndFailureCopy() {
        let now = Date(timeIntervalSince1970: 1_800_043_200)
        let events: [LAAReviewerSnapshot.Event] = [
            .init(at: isoDate(now.addingTimeInterval(-120)), kind: "started", count: 2),
            .init(at: isoDate(now.addingTimeInterval(-1560)), kind: "finished", count: 1),
            .init(at: isoDate(now.addingTimeInterval(-1665)), kind: "started", count: 1),
            .init(at: isoDate(now.addingTimeInterval(-7200)), kind: "archived", count: 1),
            .init(at: isoDate(now.addingTimeInterval(-7280)), kind: "failed", count: 0),
        ]
        let rows = LAAWorkReviewerCopy.historyRows(events, now: now)
        XCTAssertEqual(rows.map(\.text), [
            "検収を開始（2件）",
            "検収を完了（1件・1分45秒）",
            "アーカイブしました（1件）",
            "検収が中断しました",
        ])
        XCTAssertEqual(rows.map(\.isError), [false, false, false, true])
        XCTAssertEqual(rows[1].time, LAADateText.string(now.addingTimeInterval(-1560), .time))

        let shortPair: [LAAReviewerSnapshot.Event] = [
            .init(at: isoDate(now), kind: "finished", count: 1),
            .init(at: isoDate(now.addingTimeInterval(-38)), kind: "started", count: 1),
        ]
        XCTAssertEqual(LAAWorkReviewerCopy.historyRows(shortPair, now: now).map(\.text), ["検収を完了（1件・38秒）"])
        XCTAssertEqual(LAAWorkReviewerCopy.durationLabel(105), "1分45秒")
        XCTAssertEqual(LAAWorkReviewerCopy.durationLabel(38), "38秒")
        XCTAssertEqual(LAAWorkReviewerCopy.durationLabel(3725), "1時間2分")

        let mismatchedCount: [LAAReviewerSnapshot.Event] = [
            .init(at: isoDate(now), kind: "finished", count: 2),
            .init(at: isoDate(now.addingTimeInterval(-38)), kind: "started", count: 1),
        ]
        XCTAssertEqual(LAAWorkReviewerCopy.historyRows(mismatchedCount, now: now).map(\.text), [
            "検収を完了（2件）", "検収を開始（1件）",
        ])

        XCTAssertEqual(LAAWorkReviewerCopy.failureMessage("surface_truth_ios_unverified"), "iPhone版を確認できていません")
        XCTAssertEqual(LAAWorkReviewerCopy.failureMessage("surface_truth_missing_proof"), "依頼された画面の証跡がありません")
        XCTAssertEqual(LAAWorkReviewerCopy.failureMessage("something_else"), "そのほかの未達 1件")
        let reviewer = LAAWorkSession.ReviewerState(
            status: "rework",
            surfaceTruth: .init(ok: false, required: ["ios_testflight"],
                                failedCodes: ["surface_truth_ios_unverified", "something_else"]),
            checkedCount: 4, unmetCount: 2, residualCount: 1
        )
        XCTAssertEqual(LAAWorkReviewerCopy.unmetMessages(reviewer), [
            "iPhone版を確認できていません", "そのほかの未達 1件",
        ])
        let countOnly = LAAWorkSession.ReviewerState(status: "rework", unmetCount: 3)
        XCTAssertEqual(LAAWorkReviewerCopy.unmetMessages(countOnly), ["そのほかの未達 3件"])
    }

    func testReviewerCountsHasDetailsAndRowCopy() {
        let minimal = LAAWorkSession.ReviewerState(
            status: "verified", verifierBy: "reviewer", updatedAt: "2026-12-14T04:00:00.000Z")
        XCTAssertFalse(LAAWorkReviewerCopy.hasDetails(minimal),
                       "verifier and date alone must not count as detail content")
        XCTAssertTrue(LAAWorkReviewerCopy.hasDetails(LAAWorkSession.ReviewerState(status: "rework", note: "直してください")))
        XCTAssertTrue(LAAWorkReviewerCopy.hasDetails(LAAWorkSession.ReviewerState(status: "verified", evidence: "ログ")))
        XCTAssertTrue(LAAWorkReviewerCopy.hasDetails(LAAWorkSession.ReviewerState(status: "verified", checkedItems: ["確認"])))
        XCTAssertTrue(LAAWorkReviewerCopy.hasDetails(LAAWorkSession.ReviewerState(status: "verified", surfaceTruth: .init(ok: true))))
        XCTAssertTrue(LAAWorkReviewerCopy.hasDetails(LAAWorkSession.ReviewerState(status: "rework", residualCount: 1)))
        XCTAssertTrue(LAAWorkReviewerCopy.hasDetails(LAAWorkSession.ReviewerState(status: "rework", unmetCount: 1)))

        let full = LAAWorkSession.ReviewerState(
            status: "rework", stage: "旧ステージ", note: "直してください",
            checkedCount: 4, unmetCount: 2, residualCount: 1)
        XCTAssertEqual(LAAWorkReviewerCopy.rowCount(full)?.english, "Unmet 2")
        XCTAssertEqual(LAAWorkReviewerCopy.collapsedCounts(full), "Checked 4 · Unmet 2 · Residual 1")
        XCTAssertEqual(LAAWorkReviewerCopy.reviewRowCounts(full), ["Unmet 2", "Residual 1", "Checked 4"])
        XCTAssertEqual(LAAWorkReviewerCopy.rowNote(full), "直してください")
        XCTAssertEqual(LAAWorkReviewerCopy.rowAccessibility(full), "Veritas、手直し、未達2件、直してください")

        let residualOnly = LAAWorkSession.ReviewerState(status: "rework", checkedCount: 4, unmetCount: 0, residualCount: 1)
        XCTAssertEqual(LAAWorkReviewerCopy.rowCount(residualOnly)?.english, "Residual 1")
        let checkedOnly = LAAWorkSession.ReviewerState(status: "verified", verifierBy: "reviewer", checkedCount: 4)
        XCTAssertEqual(LAAWorkReviewerCopy.rowCount(checkedOnly)?.english, "Passed 4")
        XCTAssertEqual(LAAWorkReviewerCopy.collapsedCounts(checkedOnly), "Passed 4")
        XCTAssertEqual(LAAWorkReviewerCopy.passedLabel(checkedOnly), "Passed")
        XCTAssertEqual(LAAWorkReviewerCopy.passedLabel(LAAWorkSession.ReviewerState(status: "verified", checkedCount: 4)), "Checked")

        // No stage fallback, and notes only for Rework & Decision.
        let staged = LAAWorkSession.ReviewerState(status: "rework", stage: "差し戻し・手直し中")
        XCTAssertNil(LAAWorkReviewerCopy.rowNote(staged))
        XCTAssertNil(LAAWorkReviewerCopy.rowNote(LAAWorkSession.ReviewerState(status: "verified", note: "確認済み")))
        XCTAssertEqual(LAAWorkReviewerCopy.rowNote(LAAWorkSession.ReviewerState(status: "needs_owner", note: "判断お願いします")), "判断お願いします")
        XCTAssertEqual(LAAWorkReviewerCopy.verdict("needs_owner").label, "Decision")
        XCTAssertTrue(LAAWorkReviewerCopy.verdict("rework").attention)
        XCTAssertEqual(LAAWorkReviewerCopy.verdict("verified").tone, .secondaryText)
    }

    func testReviewerReviewRowsOrderCountsAndVerifiedLimit() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let sessions = try [
            computeSession("v1", ref: "S1", name: "Verified old", phase: "awaiting_review",
                           updatedAt: isoDate(now.addingTimeInterval(-9000)),
                           reviewer: ["status": "verified", "verifierBy": "reviewer", "checkedCount": 3,
                                      "updatedAt": isoDate(now.addingTimeInterval(-9000))]),
            computeSession("q1", ref: "S2", name: "Queued", phase: "running",
                           updatedAt: isoDate(now.addingTimeInterval(-100)),
                           reviewer: ["status": "queued", "updatedAt": isoDate(now.addingTimeInterval(-100))]),
            computeSession("r1", ref: "S3", name: "Rework", phase: "awaiting_review",
                           updatedAt: isoDate(now.addingTimeInterval(-200)),
                           reviewer: ["status": "rework", "note": "直してください", "stage": "旧",
                                      "unmetCount": 2, "residualCount": 1,
                                      "updatedAt": isoDate(now.addingTimeInterval(-200))]),
            computeSession("d1", ref: "S4", name: "Decision", phase: "awaiting_decision",
                           updatedAt: isoDate(now.addingTimeInterval(-300)),
                           reviewer: ["status": "needs_owner", "note": "判断お願いします",
                                      "updatedAt": isoDate(now.addingTimeInterval(-300))]),
            computeSession("vf", ref: "S5", name: "Verifying", phase: "running",
                           updatedAt: isoDate(now.addingTimeInterval(-400)),
                           reviewer: ["status": "verifying", "updatedAt": isoDate(now.addingTimeInterval(-400))]),
        ]
        let rows = LAAWorkReviewerCopy.reviewRows(sessions, now: now)
        XCTAssertEqual(rows.map(\.id), ["d1", "r1", "vf", "q1", "v1"])
        XCTAssertEqual(rows[0].note, "判断お願いします")
        XCTAssertEqual(rows[1].counts, ["Unmet 2", "Residual 1"])
        XCTAssertEqual(rows[1].note, "直してください")
        XCTAssertNil(rows[2].note)
        XCTAssertNil(rows[3].note)
        XCTAssertEqual(rows[4].counts, ["Passed 3"])
        XCTAssertNotNil(rows[4].time)

        let verified: [LAAWorkSession] = try (0..<12).map { index in
            try computeSession("v\(index)", ref: "S\(index + 10)", name: "Verified \(index)",
                               phase: "awaiting_review",
                               updatedAt: isoDate(now.addingTimeInterval(-Double(index) * 60)),
                               reviewer: ["status": "verified", "checkedCount": 2,
                                          "updatedAt": isoDate(now.addingTimeInterval(-Double(index) * 60))])
        }
        let limited = LAAWorkReviewerCopy.reviewRows(verified, now: now)
        XCTAssertEqual(limited.count, 10)
        XCTAssertEqual(limited.map(\.id), (0..<10).map { "v\($0)" })
    }

    func testReviewerHeaderLine2HeroAndStateWords() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let verifying = try [
            computeSession("s12", ref: "S12", phase: "running",
                           updatedAt: isoDate(now), reviewer: ["status": "verifying"]),
            computeSession("s15", ref: "S15", phase: "running",
                           updatedAt: isoDate(now), reviewer: ["status": "verifying"]),
            computeSession("s18", ref: "S18", phase: "running",
                           updatedAt: isoDate(now), reviewer: ["status": "verifying"]),
        ]
        XCTAssertEqual(LAAWorkReviewerCopy.refsUnderReview(verifying), ["S12", "S15", "S18"])
        XCTAssertEqual(LAAWorkReviewerCopy.formatRefs(["S12", "S15"]), "S12, S15")
        XCTAssertEqual(LAAWorkReviewerCopy.formatRefs(["S12", "S15", "S18"]), "S12 +2")

        let running = LAAReviewerSnapshot(
            state: "running", open: 2, batchSize: 3, checkedAt: isoDate(now),
            events: [
                .init(at: isoDate(now.addingTimeInterval(-150)), kind: "started", count: 3),
                .init(at: isoDate(now.addingTimeInterval(-90)), kind: "started", count: 2),
            ]
        )
        let tally = LAAWorkReviewerTally(sessions: verifying)
        let line2 = LAAWorkReviewerCopy.headerLine2(snapshot: running, sessions: verifying, tally: tally, now: now)
        XCTAssertEqual(line2.full, "S12 +2 · 1m")
        XCTAssertEqual(LAAWorkReviewerCopy.stateWord(running).text, "Verifying 3")
        XCTAssertEqual(LAAWorkReviewerCopy.stateWord(running).tone, .link)
        XCTAssertEqual(LAAWorkReviewerCopy.hero(running, sessions: verifying, now: now).sentence,
                       "S12、S15、S18を検収しています。")
        XCTAssertEqual(LAAWorkReviewerCopy.hero(running, sessions: verifying, now: now).second,
                       "\(LAADateText.string(now.addingTimeInterval(-90), .time))に開始")

        let two = Array(verifying.prefix(2))
        XCTAssertEqual(LAAWorkReviewerCopy.hero(running, sessions: two, now: now).sentence, "S12とS15を検収しています。")
        XCTAssertEqual(LAAWorkReviewerCopy.hero(running, sessions: [], now: now).sentence, "3件を検収しています。")

        let attentionTally = LAAWorkReviewerTally(verifying: 0, queued: 0, rework: 1, verified: 0, needsOwner: 2)
        let idle = LAAReviewerSnapshot(state: "idle", open: 0, checkedAt: isoDate(now), events: [
            .init(at: isoDate(now.addingTimeInterval(-180)), kind: "finished", count: 1),
        ])
        let attentionLine = LAAWorkReviewerCopy.headerLine2(snapshot: idle, sessions: [], tally: attentionTally, now: now)
        XCTAssertEqual(attentionLine.full, "▲ Rework 1 · Decision 2")
        XCTAssertEqual(attentionLine.narrow, "▲ Decision 2")
        XCTAssertEqual(attentionLine.tone, .attention)
        XCTAssertEqual(
            LAAWorkReviewerCopy.headerAccessibilityValue(snapshot: running, sessions: two, tally: attentionTally, now: now),
            "検収中3件。S12、S15。手直し1件、判断待ち2件。")

        XCTAssertEqual(LAAWorkReviewerCopy.headerLine2(snapshot: idle, sessions: [], tally: LAAWorkReviewerTally(sessions: []), now: now).full, "Last 3m")
        XCTAssertEqual(LAAWorkReviewerCopy.hero(idle, sessions: [], now: now).sentence, "現在、検収処理は動いていません。")
        XCTAssertEqual(
            LAAWorkReviewerCopy.requiredSurfacesText(["ios_testflight", "mac_app", "custom_surface"]),
            "iPhone（TestFlight）、Macアプリ、その他の対象面 1件"
        )
        var reviewerScroll = LAAWorkTranscriptScrollState()
        let tall = LAAWorkTranscriptGeometry(contentHeight: 2400, containerHeight: 700, contentOffsetY: 0, bottomInset: 0)
        XCTAssertEqual(
            reviewerScroll.applyGeometry(tall, openingReady: true, needsDecision: false, focusReviewer: true, isUserScrolling: false, isScrollIdle: true),
            .top
        )
        XCTAssertTrue(reviewerScroll.parkedOnReviewer)
        XCTAssertNil(
            reviewerScroll.applyGeometry(tall, openingReady: true, needsDecision: false, focusReviewer: true, isUserScrolling: false, isScrollIdle: true)
        )
        XCTAssertEqual(LAAWorkReviewerCopy.hero(LAAReviewerSnapshot(state: "limited", open: 3), sessions: [], now: now).sentence,
                       "上限に達したため、検収の起動を止めています。")
        XCTAssertEqual(LAAWorkReviewerCopy.hero(LAAReviewerSnapshot(state: "limited", open: 3), sessions: [], now: now).second, "3件が待機中")
        XCTAssertEqual(LAAWorkReviewerCopy.hero(LAAReviewerSnapshot(state: "queued", open: 3), sessions: [], now: now).sentence,
                       "3件が検収の順番を待っています。")
        let legacyDeferred = LAAWorkReviewerCopy.hero(LAAReviewerSnapshot(state: "deferred", open: 2), sessions: [], now: now)
        XCTAssertEqual(legacyDeferred.sentence, "2件が保留中です。")
        XCTAssertEqual(legacyDeferred.second, "内訳未確認2件")
        XCTAssertEqual(LAAWorkReviewerCopy.hero(nil, sessions: [], now: now).sentence,
                       "検収の状態を確認できません。接続を確認してください。")
        XCTAssertEqual(LAAWorkReviewerCopy.stateWord(nil, loading: true).text, "Checking")
        XCTAssertEqual(LAAWorkReviewerCopy.stateWord(nil, loading: false).text, "Unavailable")
        XCTAssertEqual(LAAWorkReviewerCopy.stateWord(nil, loading: false).tone, .end)
        XCTAssertEqual(LAAWorkReviewerCopy.stateWord(LAAReviewerSnapshot(state: "stale")).tone, .attention)
        XCTAssertEqual(LAAWorkReviewerCopy.stateWord(LAAReviewerSnapshot(state: "disabled")).text, "Off")
        XCTAssertEqual(LAAWorkReviewerCopy.stateWord(LAAReviewerSnapshot(state: "deferred", open: 2)).text, "保留 2")
    }

    func testReviewerDeferredBreakdownCopyDistinguishesClosureRetryAndUnknown() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // Decoding: optional fields, legacy absence, and malformed values.
        let decoded = try decodeSnapshot("""
        {"state":"deferred","open":3,"deferred":3,"closurePending":2,"retryPending":1,"events":[]}
        """)
        XCTAssertEqual(decoded.closurePending, 2)
        XCTAssertEqual(decoded.retryPending, 1)
        let legacy = try decodeSnapshot(#"{"state":"deferred","open":2,"deferred":2,"events":[]}"#)
        XCTAssertNil(legacy.closurePending)
        XCTAssertNil(legacy.retryPending)
        let malformed = try decodeSnapshot(#"{"state":"deferred","open":2,"deferred":2,"closurePending":"2","retryPending":-1,"events":[]}"#)
        XCTAssertNil(malformed.closurePending)
        XCTAssertEqual(malformed.retryPending, -1)

        // Closure-only deferred: requirements/delivery evidence wait, not retry.
        let closureOnly = LAAReviewerSnapshot(
            state: "deferred", open: 2, deferred: 2, closurePending: 2, retryPending: 0
        )
        XCTAssertEqual(LAAWorkReviewerCopy.stateWord(closureOnly).text, "閉鎖保留 2")
        let closureHero = LAAWorkReviewerCopy.hero(closureOnly, sessions: [], now: now)
        XCTAssertEqual(closureHero.sentence, "2件が要件・配信証跡の完了待ち（閉鎖保留）です。")
        XCTAssertNil(closureHero.second)
        XCTAssertEqual(
            LAAWorkReviewerCopy.headerAccessibilityValue(snapshot: closureOnly, sessions: [], tally: LAAWorkReviewerTally(sessions: []), now: now),
            "保留2件の内訳: 要件・配信証跡の完了待ち（閉鎖保留）2件。"
        )

        // Retry-only deferred: error retry wait.
        let retryOnly = LAAReviewerSnapshot(
            state: "deferred", open: 2, deferred: 2, closurePending: 0, retryPending: 2
        )
        XCTAssertEqual(LAAWorkReviewerCopy.stateWord(retryOnly).text, "再試行待ち 2")
        let retryHero = LAAWorkReviewerCopy.hero(retryOnly, sessions: [], now: now)
        XCTAssertEqual(retryHero.sentence, "2件がエラー再試行待ちです。")
        XCTAssertNil(retryHero.second)
        XCTAssertEqual(
            LAAWorkReviewerCopy.headerAccessibilityValue(snapshot: retryOnly, sessions: [], tally: LAAWorkReviewerTally(sessions: []), now: now),
            "保留2件の内訳: エラー再試行待ち2件。"
        )

        // Mixed closure + retry on a queued snapshot (queued + deferred).
        let mixedQueued = LAAReviewerSnapshot(
            state: "queued", open: 5, deferred: 3, closurePending: 2, retryPending: 1
        )
        XCTAssertEqual(LAAWorkReviewerCopy.stateWord(mixedQueued).text, "Queued 2・閉鎖保留 2・再試行待ち 1")
        let mixedHero = LAAWorkReviewerCopy.hero(mixedQueued, sessions: [], now: now)
        XCTAssertEqual(mixedHero.sentence, "2件が検収の順番を待っています。")
        XCTAssertEqual(mixedHero.second, "保留3件の内訳: 要件・配信証跡の完了待ち（閉鎖保留）2件、エラー再試行待ち1件")
        XCTAssertEqual(
            LAAWorkReviewerCopy.headerAccessibilityValue(snapshot: mixedQueued, sessions: [], tally: LAAWorkReviewerTally(sessions: []), now: now),
            "待機2件、保留3件の内訳: 要件・配信証跡の完了待ち（閉鎖保留）2件、エラー再試行待ち1件。"
        )

        // Mixed known + unknown remainder stays neutral.
        let mixedUnknown = LAAReviewerSnapshot(
            state: "queued", open: 5, deferred: 3, closurePending: 2, retryPending: 0
        )
        XCTAssertEqual(LAAWorkReviewerCopy.stateWord(mixedUnknown).text, "Queued 2・閉鎖保留 2・未確認 1")
        let mixedUnknownHero = LAAWorkReviewerCopy.hero(mixedUnknown, sessions: [], now: now)
        XCTAssertEqual(mixedUnknownHero.second, "保留3件の内訳: 要件・配信証跡の完了待ち（閉鎖保留）2件、内訳未確認1件")
        XCTAssertEqual(
            LAAWorkReviewerCopy.headerAccessibilityValue(snapshot: mixedUnknown, sessions: [], tally: LAAWorkReviewerTally(sessions: []), now: now),
            "待機2件、保留3件の内訳: 要件・配信証跡の完了待ち（閉鎖保留）2件、内訳未確認1件。"
        )

        // Legacy/missing breakdown is neutral unknown, never retry.
        XCTAssertEqual(LAAWorkReviewerCopy.stateWord(legacy).text, "保留 2")
        let legacyHero = LAAWorkReviewerCopy.hero(legacy, sessions: [], now: now)
        XCTAssertEqual(legacyHero.sentence, "2件が保留中です。")
        XCTAssertEqual(legacyHero.second, "内訳未確認2件")
        let legacyAccessibility = LAAWorkReviewerCopy.headerAccessibilityValue(
            snapshot: legacy, sessions: [], tally: LAAWorkReviewerTally(sessions: []), now: now
        )
        XCTAssertEqual(legacyAccessibility, "保留2件（内訳未確認）。")
        XCTAssertFalse(legacyAccessibility.contains("再試行"))

        // Invalid sum > deferred drops both known counts and stays neutral.
        let inconsistent = LAAReviewerSnapshot(
            state: "queued", open: 5, deferred: 3, closurePending: 2, retryPending: 2
        )
        XCTAssertEqual(LAAWorkReviewerCopy.stateWord(inconsistent).text, "Queued 2・保留 3")
        let inconsistentHero = LAAWorkReviewerCopy.hero(inconsistent, sessions: [], now: now)
        XCTAssertEqual(inconsistentHero.second, "保留3件（内訳未確認）")
        XCTAssertFalse(inconsistentHero.second?.contains("再試行") ?? true)

        // Negative decoded value is ignored, not treated as retry.
        let negative = LAAReviewerSnapshot(
            state: "deferred", open: 2, deferred: 2, closurePending: 2, retryPending: -1
        )
        XCTAssertEqual(LAAWorkReviewerCopy.stateWord(negative).text, "閉鎖保留 2")
        let negativeHero = LAAWorkReviewerCopy.hero(negative, sessions: [], now: now)
        XCTAssertEqual(negativeHero.sentence, "2件が要件・配信証跡の完了待ち（閉鎖保留）です。")
        XCTAssertNil(negativeHero.second)
    }

    func testReviewerSurfaceLabelsCoverEveryBridgeSurfaceKey() {
        // Every surface key emitted by bridge/src/flow/surface-truth.mjs.
        let bridgeKeys = [
            "ios_testflight", "mac_app", "web_top_route", "web_explicit_route",
            "web_route", "web_visual_asset", "drive_video",
        ]
        for key in bridgeKeys {
            let label = LAAWorkReviewerCopy.surfaceLabel(key)
            XCTAssertNotNil(label, "Missing Japanese label for bridge surface key \(key)")
            XCTAssertNotEqual(label ?? "", "その他", "Bridge surface key \(key) fell back to その他")
        }
        let text = LAAWorkReviewerCopy.requiredSurfacesText(bridgeKeys)
        XCTAssertNotNil(text)
        XCTAssertFalse(text?.contains("その他") ?? true, "Bridge surface keys must not produce その他: \(text ?? "nil")")
        XCTAssertEqual(
            LAAWorkReviewerCopy.requiredSurfacesText(["ios_testflight", "mac_app", "web_top_route", "web_explicit_route", "web_visual_asset", "drive_video"]),
            "iPhone（TestFlight）、Macアプリ、Webトップ、Webページ、Webの画像・3D、動画（Drive）"
        )
    }

    func testReviewerFixturesCoverAllSixAcceptanceStates() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let failover = try XCTUnwrap(LAAWorkReviewerFixture.launch(named: "failover", now: now))
        XCTAssertEqual(failover.snapshot.state, "running")
        XCTAssertEqual(failover.snapshot.compute?.google?.active, "ultra2")
        XCTAssertEqual(LAAWorkReviewerCopy.refsUnderReview(failover.sessions), ["S12", "S15"])
        let failoverHeader = LAAWorkComputePresentation.header(compute: failover.snapshot.compute, now: now)
        XCTAssertEqual(failoverHeader.googleFull.map(\.text).joined(), "Ultra 2")
        XCTAssertEqual(failoverHeader.webFull, "Web 19h")
        XCTAssertEqual(failoverHeader.colabFull.map(\.text).joined(), "Colab U1 2/5 · U2 3/5")
        XCTAssertEqual(LAAWorkComputePresentation.sessionsRow(failover.sessions, account: "ultra2", listLoaded: true), "Sessions 12")
        XCTAssertNil(LAAWorkComputePresentation.sessionsRow(failover.sessions, account: "ultra1", listLoaded: true))
        XCTAssertEqual(LAAWorkReviewerCopy.historyRows(failover.snapshot.events, now: now).map(\.text), [
            "検収を開始（2件）",
            "検収を完了（1件・1分45秒）",
            "アーカイブしました（1件）",
            "検収を完了（1件・38秒）",
        ])

        let priority = try XCTUnwrap(LAAWorkReviewerFixture.launch(named: "priority", now: now))
        let priorityHeader = LAAWorkComputePresentation.header(compute: priority.snapshot.compute, now: now)
        XCTAssertEqual(priorityHeader.googleFull.map(\.text).joined(), "Ultra 1")
        XCTAssertEqual(priorityHeader.webFull, "Web Now")
        XCTAssertEqual(LAAWorkComputePresentation.colabLLM(priority.snapshot.compute?.colab).text, "Running · A100 · Ultra 1")
        XCTAssertEqual(LAAWorkReviewerCopy.stateWord(priority.snapshot).text, "Idle")
        let colabSession = try XCTUnwrap(priority.sessions.first { $0.id == "ses_fixture_colab" })
        XCTAssertEqual(LAAWorkSessionStyle.colabBadge(colabSession, now: now), "Colab U1")
        XCTAssertEqual(LAAWorkSessionStyle.accountText(colabSession, now: now), "Colab U1")
        let longModelSession = try XCTUnwrap(priority.sessions.first { $0.id == "ses_fixture_longmodel" })
        XCTAssertEqual(longModelSession.account, "ultra1")
        XCTAssertEqual(LAAWorkSessionStyle.accountText(longModelSession, now: now), "Ultra 1")
        XCTAssertTrue(LAAWorkSessionStyle.model(longModelSession, options: nil)?.contains("DeepSeek") == true)

        let attention = try XCTUnwrap(LAAWorkReviewerFixture.launch(named: "attention", now: now))
        let attentionTally = LAAWorkReviewerTally(sessions: attention.sessions)
        XCTAssertEqual(attentionTally.rework, 1)
        XCTAssertEqual(attentionTally.needsOwner, 2)
        XCTAssertEqual(
            LAAWorkReviewerCopy.headerLine2(snapshot: attention.snapshot, sessions: attention.sessions,
                                            tally: attentionTally, now: now).full,
            "▲ Rework 1 · Decision 2")
        let attentionRows = LAAWorkReviewerCopy.reviewRows(attention.sessions, now: now)
        XCTAssertEqual(attentionRows.map(\.id), [
            "ses_fixture_s19", "ses_fixture_s20", "ses_fixture_s18", "ses_fixture_s22", "ses_fixture_s21",
        ])
        let rework = try XCTUnwrap(attention.sessions.first { $0.id == "ses_fixture_s18" }?.reviewer)
        XCTAssertTrue(LAAWorkReviewerCopy.hasDetails(rework))
        XCTAssertEqual(LAAWorkReviewerCopy.rowCount(rework)?.english, "Unmet 2")
        XCTAssertTrue(rework.note?.isEmpty == false)
        XCTAssertTrue(rework.evidence?.isEmpty == false)

        let limited = try XCTUnwrap(LAAWorkReviewerFixture.launch(named: "limited", now: now))
        let limitedHeader = LAAWorkComputePresentation.header(compute: limited.snapshot.compute, now: now)
        XCTAssertEqual(limitedHeader.googleFull.map(\.text).joined(), "Ultra Limited")
        XCTAssertEqual(limitedHeader.webFull, "Web Limited")
        XCTAssertEqual(limitedHeader.colabFull.map(\.text).joined(), "Colab U1 5/5 · U2 5/5")
        XCTAssertTrue(limitedHeader.colabFull.filter { $0.medium }.count == 2)
        XCTAssertEqual(
            LAAWorkComputePresentation.googleLead(limited.snapshot.compute?.google, now: now).sentence,
            "使えるGoogleの枠がありません。")
        XCTAssertEqual(LAAWorkReviewerCopy.hero(limited.snapshot, sessions: limited.sessions, now: now).sentence,
                       "上限に達したため、検収の起動を止めています。")
        XCTAssertEqual(LAAWorkReviewerTally(sessions: limited.sessions).queued, 3)

        let unknown = try XCTUnwrap(LAAWorkReviewerFixture.launch(named: "unknown", now: now))
        XCTAssertNil(unknown.snapshot.compute)
        let unknownHeader = LAAWorkComputePresentation.header(compute: unknown.snapshot.compute, now: now)
        XCTAssertEqual(unknownHeader.googleFull.map(\.text).joined(), "Ultra —")
        XCTAssertEqual(unknownHeader.webFull, "Web —")
        XCTAssertEqual(unknownHeader.colabFull.map(\.text).joined(), "Colab —")
        XCTAssertTrue(unknownHeader.accessibilityValue.contains("未確認"))
        XCTAssertFalse(unknownHeader.accessibilityValue.contains("0"))
        XCTAssertEqual(LAAWorkReviewerCopy.stateWord(unknown.snapshot).text, "Unavailable")

        let after = try XCTUnwrap(LAAWorkReviewerFixture.launch(named: "after-1228", now: now))
        let afterHeader = LAAWorkComputePresentation.header(compute: after.snapshot.compute, now: now)
        XCTAssertEqual(afterHeader.googleFull.map(\.text).joined(), "Ultra 2")
        XCTAssertEqual(afterHeader.googleNarrow.map(\.text).joined(), "U2")
        XCTAssertEqual(afterHeader.colabFull.map(\.text).joined(), "Colab U2 3/5")
        XCTAssertEqual(afterHeader.webFull, "Web 4h")
        XCTAssertFalse(afterHeader.accessibilityValue.contains("Ultra 1"))
        XCTAssertFalse(afterHeader.accessibilityValue.contains("U1"))
        XCTAssertFalse(String(describing: after.snapshot.compute).contains("ultra1"))
        XCTAssertTrue(after.sessions.allSatisfy { $0.account == "ultra2" })

        XCTAssertNil(LAAWorkReviewerFixture.launch(named: "missing", now: now))
    }

    func testSessionRowAccountTextAndColabBadge() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let colabModel = ["provider": "pi-colab-llm", "model": "gemini-4-neon", "effort": "high"]
        let active = try computeSession(
            "ses_colab", phase: "running", account: "ultra2",
            updatedAt: isoDate(now), requested: colabModel, observed: colabModel,
            colab: ["state": "active", "scope": "session", "account": "ultra1",
                    "freshUntil": isoDate(now.addingTimeInterval(300))]
        )
        XCTAssertEqual(LAAWorkSessionStyle.colabBadge(active, now: now), "Colab U1")
        XCTAssertEqual(LAAWorkSessionStyle.accountText(active, now: now), "Colab U1")

        let active2 = try computeSession(
            "ses_colab2", phase: "running", account: "ultra2",
            updatedAt: isoDate(now), requested: colabModel, observed: colabModel,
            colab: ["state": "active", "scope": "session", "account": "ultra2",
                    "freshUntil": isoDate(now.addingTimeInterval(300))]
        )
        XCTAssertEqual(LAAWorkSessionStyle.accountText(active2, now: now), "Colab U2")

        let unknownSeat = try computeSession(
            "ses_colab3", phase: "running", account: "ultra2",
            updatedAt: isoDate(now), requested: colabModel, observed: colabModel,
            colab: ["state": "active", "scope": "session", "freshUntil": isoDate(now.addingTimeInterval(300))]
        )
        XCTAssertEqual(LAAWorkSessionStyle.accountText(unknownSeat, now: now), "Colab")

        let expired = try computeSession(
            "ses_colab4", phase: "running", account: "ultra2",
            updatedAt: isoDate(now), requested: colabModel, observed: colabModel,
            colab: ["state": "active", "scope": "session", "account": "ultra1",
                    "freshUntil": isoDate(now.addingTimeInterval(-10))]
        )
        XCTAssertNil(LAAWorkSessionStyle.colabBadge(expired, now: now))
        XCTAssertEqual(LAAWorkSessionStyle.accountText(expired, now: now), "Ultra 2")

        let accountScope = try computeSession(
            "ses_colab5", phase: "running", account: "ultra2",
            updatedAt: isoDate(now), requested: colabModel, observed: colabModel,
            colab: ["state": "active", "scope": "account", "account": "ultra2",
                    "activeCount": 2, "freshUntil": isoDate(now.addingTimeInterval(300))]
        )
        XCTAssertNil(LAAWorkSessionStyle.colabBadge(accountScope, now: now))
        XCTAssertEqual(LAAWorkSessionStyle.accountText(accountScope, now: now), "Ultra 2")

        let notColab = try computeSession(
            "ses_not_colab", phase: "running", account: "ultra2", updatedAt: isoDate(now),
            colab: ["state": "active", "scope": "session", "account": "ultra1",
                    "freshUntil": isoDate(now.addingTimeInterval(300))]
        )
        XCTAssertNil(LAAWorkSessionStyle.colabBadge(notColab, now: now))
        XCTAssertEqual(LAAWorkSessionStyle.accountText(notColab, now: now), "Ultra 2")

        let archived = try JSONDecoder().decode(LAAWorkSession.self, from: JSONSerialization.data(withJSONObject: [
            "id": "ses_archived_colab", "name": "Archived", "phase": "running", "account": "ultra2",
            "archivedAt": "2026-12-14T04:00:00.000Z", "updatedAt": isoDate(now),
            "requested": colabModel, "observed": colabModel,
            "colab": ["state": "active", "scope": "session", "account": "ultra1",
                      "freshUntil": isoDate(now.addingTimeInterval(300))],
        ]))
        XCTAssertNil(LAAWorkSessionStyle.colabBadge(archived, now: now))
        XCTAssertEqual(LAAWorkSessionStyle.accountText(archived, now: now), "Ultra 2")
    }

    func testChildDisclosurePhoneGutterAccommodatesMultiDigitCounts() throws {
        XCTAssertEqual(LAAWorkChildDisclosure.phoneGutter(maxCount: 0), 0)
        XCTAssertGreaterThan(LAAWorkChildDisclosure.minimumHitTarget, 44,
                             "disclosure hit target must stay above 44 pt on both axes")
        let counts = [1, 9, 11, 16, 20, 67, 103, 999, 1000]
        for count in counts {
            XCTAssertGreaterThanOrEqual(LAAWorkChildDisclosure.phoneGutter(maxCount: count), 44,
                                        "count \(count) must keep a 44 pt touch target")
        }
        // Strictly monotonic across digit boundaries.
        let oneDigit = LAAWorkChildDisclosure.phoneGutter(maxCount: 9)
        let twoDigit = LAAWorkChildDisclosure.phoneGutter(maxCount: 11)
        let threeDigit = LAAWorkChildDisclosure.phoneGutter(maxCount: 103)
        let fourDigit = LAAWorkChildDisclosure.phoneGutter(maxCount: 1000)
        XCTAssertLessThan(oneDigit, twoDigit)
        XCTAssertLessThan(twoDigit, threeDigit)
        XCTAssertLessThan(threeDigit, fourDigit)
        // 3-digit and 4-digit counts fit without wrapping.
        // phoneGutter(maxCount: 1000, digit: 8.2) = 78.8 pt at iOS LAAType.platformScale == 1.0 (93.38 pt on Catalyst).
        XCTAssertGreaterThanOrEqual(threeDigit, 68)
        XCTAssertGreaterThanOrEqual(fourDigit, 78)
        // Same digit count keeps the same gutter.
        XCTAssertEqual(LAAWorkChildDisclosure.phoneGutter(maxCount: 11), LAAWorkChildDisclosure.phoneGutter(maxCount: 67))
        XCTAssertEqual(LAAWorkChildDisclosure.phoneGutter(maxCount: 103), LAAWorkChildDisclosure.phoneGutter(maxCount: 999))
        // The capture fixture reproduces the owner's multi-digit child counts.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let multidigit = try XCTUnwrap(LAAWorkReviewerFixture.launch(named: "multidigit", now: now))
        let descendants = LAAWorkSessionOrder.descendants(multidigit.sessions)
        let fixtureCounts = ["S19", "S82", "S18", "S349"].compactMap { ref in
            multidigit.sessions.first { $0.ref == ref }.map { descendants[$0.id]?.count ?? 0 }
        }
        XCTAssertEqual(fixtureCounts, [11, 20, 67, 103])
    }

    func testRelativeCompactDropsWeekdayForMultiDayOldTimestamps() throws {
        let raw = "2026-11-03T00:00:00Z"
        let date = try XCTUnwrap(MessageTimestampFormatter.date(from: raw))
        let compact = try XCTUnwrap(LAAWorkSessionStyle.relativeCompact(raw))
        XCTAssertEqual(compact, LAADateText.string(date, .monthDay))
        XCTAssertFalse(compact.contains("（"), "compact time drops the weekday")
        XCTAssertTrue(compact.contains("月") && compact.contains("日"))
    }

}
#endif
