#if LAA_BUILD && DEBUG
import XCTest
@testable import Conduit

/// The project detail's requirements (Bridge contract 2026-11-23): optional
/// new fields, a row the app cannot read, the order the page draws and the
/// marks the lists show.
final class LAAWorkProjectRequirementTests: XCTestCase {
    private func project(_ json: String) throws -> LAAWorkProject {
        try JSONDecoder().decode(LAAWorkProject.self, from: Data(json.utf8))
    }

    func testOlderBridgeOmitsEveryNewField() throws {
        let value = try project(#"{"id":"prj_000000000001","name":"LAA","etag":"\"p-1\""}"#)
        XCTAssertNil(value.requirementSummary)
        XCTAssertNil(value.progressNote)
        XCTAssertNil(value.requirements)
        XCTAssertNil(value.sessions)
        XCTAssertNil(value.sessionCounts)
        XCTAssertNil(value.nextSessionsCursor)
        XCTAssertNil(value.progress, "no summary and no rows reads as no requirements, not as 0 of 0 done")
    }

    func testListItemCarriesSummaryAndNote() throws {
        let value = try project(#"""
        {"id":"prj_000000000001","name":"LAA","requirementSummary":{"completed":3,"total":7},
         "progressNote":"次はTestFlight。"}
        """#)
        XCTAssertEqual(value.progress, LAAWorkRequirementSummary(completed: 3, total: 7))
        XCTAssertEqual(value.progressNote, "次はTestFlight。")
    }

    func testBlankNoteIsNoNote() throws {
        XCTAssertNil(try project(#"{"id":"prj_000000000001","name":"LAA","progressNote":"  \n"}"#).progressNote)
        XCTAssertNil(try project(#"{"id":"prj_000000000001","name":"LAA","progressNote":null}"#).progressNote)
    }

    func testDetailDecodesRequirementsAndSessions() throws {
        let value = try project(#"""
        {"id":"prj_000000000001","name":"LAA","instructions":"x","files":[],
         "requirementSummary":{"completed":1,"total":2},"progressNote":null,
         "requirements":[
          {"id":"req_0123456789ab","title":"一覧で分かる","details":null,"source":"owner","status":"in_progress",
           "sessionIds":["ses_0123456789abcdef"],"order":0,"updatedAt":"2026-11-23T00:00:00Z"},
          {"id":"req_0123456789ac","title":"既定のプロジェクト","details":"補足","source":"ai","status":"completed",
           "sessionIds":[],"order":1,"updatedAt":"2026-11-23T00:00:00Z"}],
         "sessions":[{"id":"ses_0123456789abcdef","name":"S","status":"waiting","model":null,
           "updatedAt":"2026-11-23T00:00:00Z","parentId":null,"archivedAt":null}]}
        """#)
        let requirements = try XCTUnwrap(value.requirements)
        XCTAssertEqual(requirements.map(\.status), [.inProgress, .completed])
        XCTAssertFalse(requirements[0].addedByAI)
        XCTAssertTrue(requirements[1].addedByAI)
        XCTAssertEqual(requirements[1].details, "補足")
        XCTAssertEqual(value.sessions?.first?.statusLabel, "Idle")
        XCTAssertEqual(value.sessions?.first?.mark, .waiting)
        // The detail's own rows win over the list's summary.
        XCTAssertEqual(value.progress, LAAWorkRequirementSummary(completed: 1, total: 2))
    }

    func testUnreadableRowIsLeftOutAndUnknownStatusStaysUnknown() throws {
        let value = try project(#"""
        {"id":"prj_000000000001","name":"LAA",
         "requirements":[{"id":"req_0123456789ab"},
          {"id":"req_0123456789ac","title":"新しい状態","source":"owner","status":"blocked","sessionIds":[],"order":0}],
         "sessions":[{"id":"x"}]}
        """#)
        XCTAssertEqual(value.requirements?.count, 1, "a row without a title is skipped, the project still opens")
        XCTAssertEqual(value.requirements?.first?.status, .unknown)
        XCTAssertEqual(value.sessions, [])
    }

    func testBoardOrdersByStateThenBridgeOrderAndFoldsDoneWork() {
        let rows: [LAAWorkRequirement] = [
            .init(id: "req_000000000001", title: "a", status: .completed, order: 0),
            .init(id: "req_000000000002", title: "b", status: .notStarted, order: 1),
            .init(id: "req_000000000003", title: "c", status: .inProgress, order: 3),
            .init(id: "req_000000000004", title: "d", status: .awaitingDecision, order: 2),
            .init(id: "req_000000000005", title: "e", status: .inProgress, order: 2),
        ]
        let board = LAAWorkRequirementBoard(rows)
        XCTAssertEqual(board.groups.map(\.status), [.inProgress, .awaitingDecision, .notStarted, .completed])
        XCTAssertEqual(board.groups[0].items.map(\.id), ["req_000000000005", "req_000000000003"])
        XCTAssertEqual(board.summary, LAAWorkRequirementSummary(completed: 1, total: 5))
        XCTAssertEqual(board.count(.inProgress), 2)
        XCTAssertTrue(board.foldsCompleted)
        XCTAssertFalse(LAAWorkRequirementBoard([rows[0]]).foldsCompleted, "all done opens the done group")
        XCTAssertTrue(LAAWorkRequirementBoard([]).groups.isEmpty)
    }

    /// The opened project leads with what needs the owner and what is moving;
    /// not started and done start folded (owner, 2026-11-26).
    func testOnlyGroupsThatNeedAttentionStartOpen() {
        func board(_ statuses: [LAAWorkRequirementStatus]) -> LAAWorkRequirementBoard {
            LAAWorkRequirementBoard(statuses.enumerated().map { .init(id: "req_\($0.offset)", title: "t", status: $0.element, order: $0.offset) })
        }
        XCTAssertEqual(board([.completed, .notStarted, .inProgress, .awaitingDecision]).openByDefault, [.inProgress, .awaitingDecision])
        XCTAssertEqual(board([.completed, .notStarted]).openByDefault, [.notStarted], "nothing open: the first group opens")
        XCTAssertEqual(board([.completed]).openByDefault, [.completed])
        XCTAssertEqual(board([]).openByDefault, [])
    }

    /// A requirement's line is one line: the title up to its first line
    /// break or sentence end; the full title is on its own page.
    func testRequirementNameIsOneLine() {
        XCTAssertEqual(LAAWorkRequirementName.short("Macの一覧も5秒ごとに読み直す"), "Macの一覧も5秒ごとに読み直す")
        XCTAssertEqual(LAAWorkRequirementName.short("要件を短くする。長い説明が続く場合でも一覧は1行"), "要件を短くする")
        XCTAssertEqual(LAAWorkRequirementName.short("1行目\n2行目"), "1行目")
        XCTAssertEqual(LAAWorkRequirementName.short("v2.1を出す"), "v2.1を出す", "an ASCII dot is not a sentence end")
        XCTAssertEqual(LAAWorkRequirementName.short("短い。続き"), "短い。続き", "too short a head keeps the line")
    }

    /// Status names and the disclosure controls follow DESIGN 「日本語と英語」
    /// (2026-11-26): short English words, no Japanese open/close labels.
    func testStatusNamesAndTogglesAreShortEnglish() {
        for status in LAAWorkRequirementStatus.allCases {
            let label = status.label
            XCTAssertLessThanOrEqual(label.split(separator: " ").count, 2, label)
            XCTAssertTrue(label.allSatisfy(\.isASCII), label)
        }
        for word in [LAACopy.WorkProject.readMore, LAACopy.WorkProject.showArchived, LAACopy.WorkProject.hideArchived,
                     LAACopy.WorkProject.archivedCount(3), LAACopy.WorkProject.done(1, of: 2)] {
            XCTAssertTrue(word.allSatisfy(\.isASCII), word)
        }
    }

    /// The paged detail (2026-11-23): unarchived sessions only, totals before
    /// paging and a cursor to the next page.
    func testDetailCarriesSessionTotalsAndCursor() throws {
        let value = try project(#"""
        {"id":"prj_000000000000","name":"未分類","requirements":[],"sessions":[],
         "sessionCounts":{"active":6,"archived":1584},"nextSessionsCursor":"eyJtb2RlIjoiYWN0aXZlIn0"}
        """#)
        XCTAssertEqual(value.sessionCounts, LAAWorkSessionCounts(active: 6, archived: 1584))
        XCTAssertEqual(value.nextSessionsCursor, "eyJtb2RlIjoiYWN0aXZlIn0")
        let malformed = try project(#"{"id":"prj_000000000000","name":"未分類","sessionCounts":{"active":"x"},"nextSessionsCursor":7}"#)
        XCTAssertNil(malformed.sessionCounts, "a malformed total is left out, the project still opens")
        XCTAssertNil(malformed.nextSessionsCursor)
        XCTAssertEqual(LAAWorkProjectSnapshot(value).sessionCounts, LAAWorkSessionCounts(active: 6, archived: 1584))
    }

    func testSessionPagesAskForTheirOwnList() {
        func names(_ items: [URLQueryItem]) -> [String] { items.map { "\($0.name)=\($0.value ?? "")" } }
        XCTAssertEqual(names(LAAWorkProjectSessionsAPI.query("prj_000000000001", archived: false, cursor: nil)),
                       ["projectId=prj_000000000001", "limit=100"])
        XCTAssertEqual(names(LAAWorkProjectSessionsAPI.query("prj_000000000001", archived: true, cursor: "c2")),
                       ["projectId=prj_000000000001", "limit=100", "archived=only", "cursor=c2"])
    }

    func testLinkedSessionOutsideThePageStillOpens() {
        let row = LAAWorkLinkedSession.unlisted("ses_00000000000000ff")
        XCTAssertEqual(row.id, "ses_00000000000000ff")
        XCTAssertEqual(row.name, "Unlisted Session")
        XCTAssertEqual(row.mark, .pending)
    }

    func testVerificationFieldsDoNotExposeEvidenceAndEmptyRateIsAbsent() throws {
        let data = Data(#"{"id":"r","title":"Title","status":"completed","verifiedAt":"2026-11-26T00:00:00Z","verifiedBy":"monet","requestId":"r1","note":"試験で確認","evidence":"Internal text"}"#.utf8)
        let row = try JSONDecoder().decode(LAAWorkRequirement.self, from: data)
        XCTAssertEqual(row.verifiedBy, "monet")
        XCTAssertEqual(row.requestId, "r1")
        XCTAssertEqual(row.note, "試験で確認")
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(row), as: UTF8.self).contains("Internal text"))
        XCTAssertNil(LAAWorkRequirementSummary([]).rate)
        XCTAssertEqual(LAAWorkRequirementSummary([row]).rate, 1)
    }

    func testSummaryFraction() {
        XCTAssertEqual(LAAWorkRequirementSummary(completed: 0, total: 0).fraction, 0)
        XCTAssertEqual(LAAWorkRequirementSummary(completed: 3, total: 4).fraction, 0.75)
        XCTAssertEqual(LAAWorkRequirementSummary(completed: 9, total: 4).fraction, 1)
    }

    func testActivityFromCompactSessions() {
        func row(_ status: String, archived: Bool = false) -> LAAWorkProjectSession {
            .init(id: UUID().uuidString, name: "s", status: status, model: nil, updatedAt: nil, parentId: nil,
                  archivedAt: archived ? "2026-11-23T00:00:00Z" : nil)
        }
        XCTAssertEqual(LAAWorkProjectActivity.of([row("waiting"), row("completed")]), .idle)
        XCTAssertEqual(LAAWorkProjectActivity.of([row("running"), row("running"), row("waiting")]), .running(2))
        XCTAssertEqual(LAAWorkProjectActivity.of([row("running"), row("awaiting_decision")]), .decision(1))
        XCTAssertEqual(LAAWorkProjectActivity.of([row("running", archived: true)]), .idle)
    }

    func testActivityFromSessionListFollowsParents() {
        let parent = LAAWorkProjectFixtureView.session("ses_00000000000000f1", ref: "S1", name: "p", phase: "awaiting_review",
                                                       model: "claude-opus-5-5", effort: "high", updated: "2026-11-23T00:00:00Z")
        let child = LAAWorkProjectFixtureView.session("ses_00000000000000f2", ref: "S2", name: "c", phase: "running",
                                                      model: "claude-opus-5-5", effort: "high", updated: "2026-11-23T00:00:00Z",
                                                      parent: "ses_00000000000000f1")
        XCTAssertEqual(LAAWorkProjectActivity.of("prj_00000000000a", sessions: [parent, child]), .running(1))
        XCTAssertEqual(LAAWorkProjectActivity.of("prj_00000000000b", sessions: [parent, child]), .idle)
    }

    func testLinkedSessionsPreferTheFullRow() {
        let compact = [LAAWorkProjectSession(id: "ses_00000000000000a1", name: "old", status: "waiting", model: nil,
                                             updatedAt: nil, parentId: nil, archivedAt: nil)]
        let full = [LAAWorkProjectFixtureView.session("ses_00000000000000a1", ref: "S4", name: "new", phase: "awaiting_decision",
                                                      model: "claude-opus-5-5", effort: "high", updated: "2026-11-23T00:00:00Z")]
        let only = LAAWorkLinkedSession.lookup(compact: compact, full: [])
        XCTAssertEqual(only["ses_00000000000000a1"]?.statusLabel, "Idle")
        let both = LAAWorkLinkedSession.lookup(compact: compact, full: full)
        XCTAssertEqual(both["ses_00000000000000a1"]?.name, "new")
        XCTAssertEqual(both["ses_00000000000000a1"]?.ref, "S4")
        XCTAssertEqual(both["ses_00000000000000a1"]?.mark, .decision)
    }

    func testRequestBodiesMatchTheContract() throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let add = String(decoding: try encoder.encode(LAAWorkRequirementAPI.Addition(title: "要件", details: nil)), as: UTF8.self)
        XCTAssertEqual(add, #"{"source":"owner","title":"要件"}"#)
        let withNote = String(decoding: try encoder.encode(LAAWorkRequirementAPI.Addition(title: "要件", details: "補足")), as: UTF8.self)
        XCTAssertEqual(withNote, #"{"details":"補足","source":"owner","title":"要件"}"#)
        let change = String(decoding: try encoder.encode(LAAWorkRequirementAPI.StatusChange(status: "completed")), as: UTF8.self)
        XCTAssertEqual(change, #"{"status":"completed"}"#)
        XCTAssertEqual(LAAWorkRequirementAPI.path("prj_000000000001"), "/v1/projects/prj_000000000001/requirements")
        XCTAssertEqual(LAAWorkRequirementAPI.path("prj_000000000001", "req_0123456789ab"),
                       "/v1/projects/prj_000000000001/requirements/req_0123456789ab")
        XCTAssertEqual(LAAWorkRequirementStatus.choices.map(\.rawValue),
                       ["in_progress", "awaiting_decision", "not_started", "completed"])
    }

    /// The row's percent (SPEC § B): only a finished project reads 100, and a
    /// started one never reads 0. No requirements read no percent at all.
    func testRowPercentAndSpokenProgress() {
        typealias Copy = LAACopy.WorkProject
        XCTAssertNil(Copy.percent(0, of: 0))
        XCTAssertEqual(Copy.percent(0, of: 5), 0)
        XCTAssertEqual(Copy.percent(3, of: 8), 38)
        XCTAssertEqual(Copy.percent(7, of: 12), 58)
        XCTAssertEqual(Copy.percent(131, of: 134), 98)
        XCTAssertEqual(Copy.percent(199, of: 200), 99)
        XCTAssertEqual(Copy.percent(1, of: 300), 1)
        XCTAssertEqual(Copy.percent(9, of: 9), 100)
        XCTAssertEqual(Copy.percent(10, of: 9), 100)
        XCTAssertEqual(Copy.rowProgressLabel(3, of: 8), "要件 8件中 3件完了、38%")
        XCTAssertEqual(Copy.rowProgressLabel(0, of: 0), Copy.noRequirementsShort)
        let rows = LAAWorkProjectFixtureView.projects.map { $0.progress.map { "\($0.completed)/\($0.total)" } ?? "-" }
        XCTAssertEqual(rows, ["3/8", "0/5", "9/9", "0/0", "-", "131/134"], "the fixture covers every meter state")
    }

    func testSnapshotRoundTripsAndComparesContentOnly() throws {
        let source = LAAWorkProjectFixtureView.projects[0]
        let first = LAAWorkProjectSnapshot(source, at: Date(timeIntervalSince1970: 1))
        let later = LAAWorkProjectSnapshot(source, at: Date(timeIntervalSince1970: 2))
        XCTAssertTrue(first.sameContent(as: later), "a re-read with the same rows is not rewritten")
        let data = try JSONEncoder().encode(first)
        XCTAssertEqual(try JSONDecoder().decode(LAAWorkProjectSnapshot.self, from: data), first)
        // A reading kept by an earlier build has no totals; it still opens.
        let kept = #"{"progressNote":null,"requirements":[],"sessions":[],"savedAt":0}"#
        XCTAssertNil(try JSONDecoder().decode(LAAWorkProjectSnapshot.self, from: Data(kept.utf8)).sessionCounts)
    }

    func testOwnerApprovalLockDecodesEncodesAndUsesNoEmoji() throws {
        let legacy = try JSONDecoder().decode(LAAWorkRequirement.self, from: Data(#"{"id":"req_000000000001","title":"旧要件","status":"not_started","order":0}"#.utf8))
        XCTAssertFalse(legacy.requiresOwnerApproval)
        XCTAssertFalse(legacy.isApprovalLocked)
        XCTAssertFalse(legacy.isOwnerApproved)

        let locked = try JSONDecoder().decode(LAAWorkRequirement.self, from: Data(#"""
        {"id":"req_000000000002","title":"Gazania","status":"not_started","order":1,
         "requiresOwnerApproval":true,"ownerApprovalState":"pending","ownerApprovedAt":null,
         "approvalReason":"他の残要件を先に完了してから着手する"}
        """#.utf8))
        XCTAssertTrue(locked.requiresOwnerApproval)
        XCTAssertTrue(locked.isApprovalLocked)
        XCTAssertFalse(locked.isOwnerApproved)
        XCTAssertEqual(locked.approvalReason, "他の残要件を先に完了してから着手する")

        let approved = try JSONDecoder().decode(LAAWorkRequirement.self, from: Data(#"""
        {"id":"req_000000000003","title":"承認済","status":"not_started","order":2,
         "requiresOwnerApproval":true,"ownerApprovalState":"approved","ownerApprovedAt":"2026-12-02T00:00:00Z",
         "ownerApprovedBy":"owner","ownerApprovalNote":"承認済み"}
        """#.utf8))
        XCTAssertTrue(approved.requiresOwnerApproval)
        XCTAssertFalse(approved.isApprovalLocked)
        XCTAssertTrue(approved.isOwnerApproved)
        XCTAssertEqual(approved.ownerApprovalNote, "承認済み")

        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let payload = String(decoding: try encoder.encode(LAAWorkRequirementAPI.ApprovalChange(action: "approve", reason: nil)), as: UTF8.self)
        XCTAssertEqual(payload, #"{"action":"approve"}"#)
        XCTAssertEqual(LAAWorkRequirementAPI.approvalPath("prj_000000000001", "req_0123456789ab"),
                       "/v1/projects/prj_000000000001/requirements/req_0123456789ab/approval")

        for label in [LAACopy.WorkProject.approvalLocked, LAACopy.WorkProject.approvalApproved,
                      LAACopy.WorkProject.approveStart, LAACopy.WorkProject.unlockApproval,
                      LAACopy.WorkProject.requireApproval, LAACopy.WorkProject.lockAgain] {
            XCTAssertTrue(label.allSatisfy(\.isASCII), label)
            XCTAssertFalse(label.unicodeScalars.contains { $0.properties.isEmojiPresentation }, label)
        }
    }

    func testSpecificationDecodesSynthesizesAndRendersMarkdown() throws {
        let decoded = try project(#"""
        {"id":"prj_000000000001","name":"Hortensia","etag":"\"5\"",
         "specificationSummary":{"hasBody":true,"version":2,"updatedAt":"2026-12-17T11:20:00Z","totalCount":2,"openCount":1,"completedCount":1},
         "specification":{
           "body":"Hortensiaの最新仕様概要。",
           "version":2,
           "hash":"sha256:abc",
           "updatedAt":"2026-12-17T11:20:00Z",
           "bodyUpdatedAt":"2026-12-17T11:00:00Z",
           "newRequirementsSinceBody":1,
           "overview":"Hortensiaの最新仕様概要。",
           "counts":{"total":2,"open":1,"completed":1,"owner":2,"ai":0,"inProgress":1,"awaitingDecision":0,"notStarted":0},
           "sections":[
             {"id":"open","kind":"open","title":"未消化・反映予定の仕様","count":1,"items":[
               {"requirementId":"req_1d2f48d1d2a8","area":"Projects","summary":"全Project内に仕様セクションを追加","detailExcerpt":"未消化も含めて最新仕様を表示","status":"in_progress","implemented":false,"source":"owner","order":2,"updatedAt":"2026-12-17T11:20:00Z"}
             ]},
             {"id":"implemented","kind":"implemented","title":"反映済みの仕様","count":1,"items":[
               {"requirementId":"req_000000000001","area":null,"summary":"福岡天気アイコン表示","detailExcerpt":null,"status":"completed","implemented":true,"source":"owner","order":1,"updatedAt":"2026-12-16T00:00:00Z"}
             ]}
           ]
         }}
        """#)
        let summary = try XCTUnwrap(decoded.specificationSummary)
        XCTAssertEqual(summary.totalCount, 2)
        XCTAssertEqual(summary.openCount, 1)
        XCTAssertTrue(summary.hasBody)
        let spec = try XCTUnwrap(decoded.specification)
        XCTAssertEqual(spec.version, 2)
        XCTAssertEqual(spec.newRequirementsSinceBody, 1)
        XCTAssertEqual(spec.openItems.count, 1)
        XCTAssertEqual(spec.openItems[0].area, "Projects")
        XCTAssertEqual(spec.implementedItems.count, 1)
        XCTAssertTrue(spec.renderedMarkdown(projectName: "Hortensia").contains("# Hortensia 仕様"))
        XCTAssertTrue(spec.renderedMarkdown(projectName: "Hortensia").contains("全Project内に仕様セクションを追加"))

        // Snapshot round-trip preserves specification
        let snap = LAAWorkProjectSnapshot(decoded, at: Date(timeIntervalSince1970: 10))
        let encoded = try JSONEncoder().encode(snap)
        XCTAssertEqual(try JSONDecoder().decode(LAAWorkProjectSnapshot.self, from: encoded), snap)

        // Fallback client-side synthesis works when Bridge predates specification
        let fallback = LAAWorkProjectSpecification.synthesized(
            projectName: "Freesia",
            instructions: "Freesiaは独立メモ・社長タスク管理アプリ。",
            requirements: [
                .init(id: "req_1", title: "Freesia｜旧Brain連携", status: .notStarted, order: 1),
                .init(id: "req_0", title: "Phase 1｜初期構築", source: "ai", status: .completed, order: 0),
            ]
        )
        XCTAssertEqual(fallback.counts.total, 2)
        XCTAssertEqual(fallback.counts.open, 1)
        XCTAssertEqual(fallback.counts.completed, 1)
        XCTAssertEqual(fallback.openItems.first?.summary, "旧Brain連携")
        XCTAssertNil(fallback.openItems.first?.area)
        XCTAssertEqual(fallback.implementedItems.first?.area, "Phase 1")
    }
}
#endif
