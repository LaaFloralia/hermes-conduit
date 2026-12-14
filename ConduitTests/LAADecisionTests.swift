#if LAA_BUILD
import Combine
import SwiftUI
import XCTest
@testable import Conduit

private final class DecisionPollProtocol: URLProtocol {
    struct Reply {
        let status: Int
        let headers: [String: String]
        let body: Data
    }
    nonisolated(unsafe) static var replies: [Reply] = []
    nonisolated(unsafe) static var ifNoneMatchValues: [String?] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.ifNoneMatchValues.append(request.value(forHTTPHeaderField: "If-None-Match"))
        let reply = Self.replies.isEmpty
            ? Reply(status: 503, headers: [:], body: Data())
            : Self.replies.removeFirst()
        var headers = reply.headers
        if headers["Content-Type"] == nil { headers["Content-Type"] = "application/json" }
        client?.urlProtocol(
            self,
            didReceive: HTTPURLResponse(
                url: request.url!,
                statusCode: reply.status,
                httpVersion: nil,
                headerFields: headers
            )!,
            cacheStoragePolicy: .notAllowed
        )
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

private final class DecisionAnswerProtocol: URLProtocol {
    nonisolated(unsafe) static var replies: [(Int, Data)] = []
    nonisolated(unsafe) static var paths: [String] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.paths.append("\(request.httpMethod ?? "GET") \(request.url!.path)")
        let reply = Self.replies.isEmpty ? (503, Data()) : Self.replies.removeFirst()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: reply.0, httpVersion: nil,
                                                              headerFields: ["Content-Type": "application/json"])!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.1); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// The decision board's client side: decoding the Bridge's two item kinds,
/// the order, the quiet meta line and the links.
@MainActor
final class LAADecisionTests: XCTestCase {
    private func page(_ json: String) throws -> LAADecisionPage {
        try JSONDecoder().decode(LAADecisionPage.self, from: Data(json.utf8))
    }

    func testIconBadgeCountsOnlyOpenOwnerQuestions() throws {
        let rows: [[String: String]] = [
            ["id": "owner", "category": "owner"],
            ["id": "delegate", "category": "delegable"],
            ["id": "unmarked", "category": "unmarked"], ["id": "legacy"],
            ["id": "future", "category": "future-category"],
            ["id": "gone", "category": "owner", "status": "withdrawn"],
            ["id": "closed", "category": "owner", "status": "answered"],
            ["kind": "session", "sessionId": "sess", "category": "owner"],
        ]
        let data = try JSONEncoder().encode(["items": rows.map { $0.merging(["title": "Question"], uniquingKeysWith: { old, _ in old }) }])
        let decoded = try JSONDecoder().decode(LAADecisionPage.self, from: data)
        let board = LAADecisionBoard()
        board.restoreIfNeeded(decoded.items)
        XCTAssertEqual(board.items.filter(\.countsTowardBadge).map(\.id), ["owner"])
        board.noteClosed("owner")
        XCTAssertEqual(board.badgeCount, 0)
    }

    /// A failed delivery is a board recovery action, not an unanswered question.
    func testOnlyOpenQuestionsAndFailedDeliveriesNeedTheOwner() throws {
        func item(_ id: String, answered: Bool, delivery: String?) -> String {
            """
            { "kind": "board", "id": "\(id)", "ref": null, "status": "\(answered ? "answered" : "open")", "title": "t", "summary": "s",
              "options": [ { "label": "A", "detail": null, "recommended": true } ], "allowOther": false, "impact": null, "deadline": null,
              "source": null, "sourceRef": null, "createdAt": "2026-11-26T00:00:00Z",
              "answer": \(answered ? "{ \"optionIndex\": 0, \"label\": \"A\", \"note\": null, \"answeredAt\": \"2026-11-26T00:01:00Z\" }" : "null"),
              "delivery": \(delivery ?? "null") }
            """
        }
        let decoded = try page("""
        { "items": [
          \(item("dec_000000000000000a", answered: false, delivery: nil)),
          \(item("dec_000000000000000b", answered: true, delivery: #"{ "state": "pending", "attempts": 1, "deliveredAt": null, "error": null, "waiting": true }"#)),
          \(item("dec_000000000000000c", answered: true, delivery: #"{ "state": "failed", "attempts": 1, "deliveredAt": null, "error": "agent_archived" }"#)),
          \(item("dec_000000000000000d", answered: true, delivery: #"{ "state": "delivered", "attempts": 1, "deliveredAt": "2026-11-26T00:02:00Z", "error": null }"#)),
          \(item("dec_000000000000000e", answered: true, delivery: #"{ "state": "gone", "attempts": 1, "deliveredAt": null, "error": "agent_archived" }"#))
        ], "fetchedAt": "2026-11-26T00:03:00Z" }
        """)
        XCTAssertEqual(decoded.items.map(\.needsOwner), [true, false, true, false, false])
        let board = LAADecisionBoard()
        board.restoreIfNeeded(decoded.items)
        XCTAssertEqual(board.count, 2)
    }

    /// A notification's board link opens the board once; building Work again
    /// later does not replay it (2026-11-26).
    func testAWorkLinkIsClaimedOncePerOpen() throws {
        let link = LAAWorkLinkRequest()
        XCTAssertNil(link.claim("work.hub"))
        link.open(URL(string: "laa://work/decisions/dec_0123456789abcdef")!)
        XCTAssertEqual(link.claim("work.hub")?.absoluteString, "laa://work/decisions/dec_0123456789abcdef")
        XCTAssertNil(link.claim("work.hub"))
        XCTAssertNotNil(link.claim("other"))
        XCTAssertTrue(link.decisionsLink)
        link.open(URL(string: "laa://work/decisions")!)
        XCTAssertNotNil(link.claim("work.hub"))
    }

    func testDecodesBoardAndSessionItemsWithNullRefs() throws {
        let decoded = try page("""
        { "items": [
          { "kind": "board", "id": "dec_0123456789abcdef", "ref": null, "status": "open",
            "title": "HPの公開日を決める", "summary": "公開できる状態です。",
            "options": [ { "label": "延期", "detail": null, "recommended": false },
                         { "label": "15日に公開", "detail": "準備は完了", "recommended": true } ],
            "allowOther": true, "impact": null, "deadline": "2026-11-08T12:00:00Z",
            "source": { "paseoAgentId": "a1", "sessionId": null, "name": "HP｜公開準備" }, "sourceRef": null,
            "createdAt": "2026-11-08T00:00:00Z", "updatedAt": "2026-11-08T00:00:00Z", "answer": null, "delivery": null },
          { "kind": "session", "sessionId": "ses_2222222222222222", "ref": null, "title": "判断待ち",
            "summary": "どちらにしますか？", "kinds": ["question"], "createdAt": "2026-11-07T00:00:00Z", "deadline": null },
          { "kind": "board", "id": "dec_00000000000000ff", "title": "未来の項目", "summary": "", "unknownField": 1 }
        ], "fetchedAt": "2026-11-08T00:00:00Z" }
        """)
        XCTAssertEqual(decoded.items.count, 3)
        let board = decoded.items[0]
        XCTAssertEqual(board.kind, .board)
        // Stored recommended-first; the client keeps that order even if not.
        XCTAssertEqual(board.options.map(\.label), ["15日に公開", "延期"])
        XCTAssertEqual(board.recommended?.label, "15日に公開")
        XCTAssertNil(board.ref)
        XCTAssertEqual(board.sourceLine, "HP · 公開準備")
        let session = decoded.items[1]
        XCTAssertEqual(session.kind, .session)
        XCTAssertEqual(session.id, "ses_2222222222222222")
        XCTAssertEqual(session.sessionId, "ses_2222222222222222")
        XCTAssertNil(session.sourceLine)
        XCTAssertTrue(decoded.items[2].options.isEmpty)
        XCTAssertTrue(decoded.items[2].allowOther)
    }

    func testMonetProxyAnswerDecodesFromTheBoardItems() throws {
        let decoded = try page(#"{"items":[{"kind":"board","id":"dec_a","title":"方法を選択","status":"answered","category":"delegable","answer":{"label":"案一","note":null,"optionIndex":0,"answeredBy":"monet","reason":"安全な範囲"}},{"kind":"board","id":"dec_b","title":"支払い","status":"open","category":"owner","options":[{"label":"払う","recommended":true}]}]}"#)
        XCTAssertTrue(decoded.items[0].answeredByMonet)
        XCTAssertEqual(decoded.items[0].answer?.reason, "安全な範囲")
        XCTAssertFalse(decoded.items[1].answeredByMonet)
    }

    // MARK: 回答済み (settled answers of the last 24 hours)

    private let settledNow = ISO8601DateFormatter().date(from: "2026-11-28T12:00:00Z")!

    private func answeredItem(_ id: String, at stamp: String?, by: String? = nil, reason: String? = nil,
                              delivery: String = "delivered", waiting: Bool? = nil, overturned: Bool = false,
                              category: String = "owner", audience: String? = nil) -> LAADecision {
        var answer = LAADecision.Answer(optionIndex: 0, label: "案\(id)", note: nil, answeredAt: stamp)
        answer.answeredBy = by; answer.reason = reason
        var state = LAADecision.Delivery(state: delivery, attempts: 1, deliveredAt: nil, error: nil)
        state.waiting = waiting
        return LAADecision(id: id, status: "answered", title: "判断\(id)", summary: "",
                           options: [.init(label: "案\(id)", recommended: true)],
                           answer: answer, delivery: state, category: category, audience: audience, overturned: overturned)
    }

    func testSettledAnswersOfTheLastDayGoUnderAnsweredAndTheRestStay() {
        let monet = answeredItem("dec_monet", at: "2026-11-28T11:00:00Z", by: "monet", reason: "安全な範囲", category: "delegable")
        let owner = answeredItem("dec_owner", at: "2026-11-28T09:00:00Z", by: "owner")
        let legacy = answeredItem("dec_legacy", at: "2026-11-28T10:00:00Z")
        let old = answeredItem("dec_old", at: "2026-11-27T11:59:00Z", by: "owner")
        let undated = answeredItem("dec_undated", at: nil, by: "owner")
        let failed = answeredItem("dec_failed", at: "2026-11-28T11:30:00Z", delivery: "failed")
        let waiting = answeredItem("dec_waiting", at: "2026-11-28T11:40:00Z", delivery: "pending", waiting: true)
        let open = LAADecision(id: "dec_open", title: "未回答", summary: "", options: [.init(label: "A", recommended: true)],
                               category: "owner")
        let board = LAADecisionBoard()
        board.setForTesting([old, owner, failed, monet, open, undated, waiting, legacy], now: settledNow)
        // Newest answer first; 24 hours and older, or without a time, are not shown.
        XCTAssertEqual(board.settled.map(\.id), ["dec_monet", "dec_legacy", "dec_owner"])
        // A failed or still-pending delivery keeps its place on the board.
        XCTAssertEqual(Set(board.items.map(\.id)), ["dec_failed", "dec_waiting", "dec_open"])
        XCTAssertEqual(board.count, 2, "the open question and the failed delivery need the owner")
        // A settled record past the window is still known, so a stale card cannot answer it again.
        XCTAssertEqual(board.records["dec_old"]?.answer?.label, "案dec_old")
        XCTAssertTrue(owner.answered(now: settledNow))
        XCTAssertFalse(owner.answered(now: settledNow.addingTimeInterval(LAADecisionSettled.window)))
        // A read that crossed this device's overturn does not put Monet's answer back.
        let crossed = LAADecisionBoard.split([monet], answeredHere: [monet.id], now: settledNow)
        XCTAssertTrue(crossed.settled.isEmpty)
        XCTAssertTrue(crossed.board.isEmpty)
    }

    func testMonetAndOwnerAnswersReadDifferentlyUnderAnswered() {
        let monet = answeredItem("dec_monet", at: "2026-11-28T11:00:00Z", by: "monet", reason: "安全な範囲", category: "delegable")
        let owner = answeredItem("dec_owner", at: "2026-11-28T09:00:00Z", by: "owner")
        let changed = answeredItem("dec_changed", at: "2026-11-28T10:00:00Z", by: "owner", overturned: true,
                                   category: "delegable")
        XCTAssertEqual(LAADecisionSettled.mark(monet), "Monetの回答")
        XCTAssertNil(LAADecisionSettled.mark(owner))
        XCTAssertEqual(LAADecisionSettled.mark(changed), "社長が変更")
        XCTAssertEqual(String(LAADecisionBoardView.settledLine(monet, answer: monet.answer!).characters), "Monetの回答 · 案dec_monet")
        XCTAssertEqual(String(LAADecisionBoardView.settledLine(owner, answer: owner.answer!).characters), "案dec_owner")
        XCTAssertEqual(String(LAADecisionBoardView.settledLine(changed, answer: changed.answer!).characters), "社長が変更 · 案dec_changed")
        XCTAssertTrue(LAADecisionCopy.accessibilityLabel(monet).contains("Monetの回答、回答 案dec_monet、安全な範囲"))
        // Monet's answer can be overturned from its detail; the owner's own opens read-only.
        XCTAssertTrue(monet.canOverturn)
        XCTAssertFalse(owner.canOverturn)
        XCTAssertFalse(changed.canOverturn)
        XCTAssertTrue(owner.answeredByOwner)
        XCTAssertFalse(LAADecisionBoardView.needsAttention(monet))
        XCTAssertFalse(LAADecisionBoardView.needsAttention(owner))
        // Choosing again over Monet records an overturn locally too.
        let overturn = LAADecisionDetailView.answered(monet, optionIndex: 0, label: "案B", note: nil)
        XCTAssertTrue(overturn.overturned)
        XCTAssertEqual(overturn.monetAnswer?.label, "案dec_monet")
        XCTAssertEqual(LAADecisionSettled.mark(overturn), "社長が変更")
    }

    func testAnsweredStartsClosedAndMergesThisDevicesAnswers() {
        XCTAssertFalse(LAADecisionSettled.expandedByDefault)
        let fromBridge = answeredItem("dec_a", at: "2026-11-28T08:00:00Z", by: "owner")
        let justSent = answeredItem("dec_b", at: "2026-11-28T11:59:00Z")
        let sameAsBridge = answeredItem("dec_a", at: "2026-11-28T08:00:00Z")
        let linkedOld = answeredItem("dec_link", at: "2026-11-20T08:00:00Z", by: "owner")
        let stillOnBoard = answeredItem("dec_c", at: "2026-11-28T11:00:00Z")
        let rows = LAADecisionSettled.rows(board: [fromBridge], local: [justSent, sameAsBridge, linkedOld, stillOnBoard],
                                           linkedOnly: ["dec_link"], onBoard: ["dec_c"], now: settledNow)
        // One 回答済み area: no duplicates, nothing still on the board, a link's record kept while opened.
        XCTAssertEqual(rows.map(\.id), ["dec_b", "dec_a", "dec_link"])
        XCTAssertTrue(LAADecisionSettled.rows(board: [], local: [linkedOld], linkedOnly: [], onBoard: [],
                                              now: settledNow).isEmpty)
    }

    func testAnsweredFieldsDecodeAndOlderPayloadsStillRead() throws {
        let decoded = try page(#"{"items":[{"kind":"board","id":"dec_a","title":"方法","status":"answered","category":"delegable","answer":{"optionIndex":1,"label":"案二","note":null,"answeredAt":"2026-11-28T11:00:00Z","answeredBy":"owner"},"overturned":true,"monetAnswer":{"optionIndex":0,"label":"案一","answeredAt":"2026-11-28T10:00:00Z","answeredBy":"monet","reason":"安全"},"delivery":{"state":"delivered"}},{"kind":"board","id":"dec_b","title":"古い","status":"answered","answer":{"optionIndex":0,"label":"A"},"overturned":"yes"}]}"#)
        let current = decoded.items[0]
        XCTAssertEqual(current.answer?.answeredAt, "2026-11-28T11:00:00Z")
        XCTAssertTrue(current.overturned)
        XCTAssertEqual(current.monetAnswer?.label, "案一")
        XCTAssertTrue(current.isSettled)
        XCTAssertTrue(current.answered(now: settledNow))
        let older = decoded.items[1]
        XCTAssertNil(older.answer?.answeredAt)
        XCTAssertFalse(older.overturned)
        XCTAssertNil(older.monetAnswer)
        XCTAssertFalse(older.answered(now: settledNow), "no time, so not under 回答済み")
        let roundTrip = try JSONDecoder().decode(LAADecision.self, from: JSONEncoder().encode(current))
        XCTAssertEqual(roundTrip, current)
    }

    func testReportLinkResolvesProjectWithoutTreatingItAsADecisionOrSession() throws {
        let request = LAAWorkLinkRequest()
        XCTAssertTrue(request.open(try XCTUnwrap(URL(string: "laa://work/projects/prj_0123456789ab"))))
        XCTAssertEqual(request.projectTarget, "prj_0123456789ab")
        XCTAssertNil(request.sessionTarget)
        XCTAssertFalse(request.decisionsLink)
        XCTAssertTrue(request.open(try XCTUnwrap(URL(string: "laa://work/projects/invalid"))))
        XCTAssertNil(request.projectTarget)
    }

    func testSourceLineUsesRefWhenTheBridgeAssignsOne() {
        let item = LAADecision(id: "dec_1", title: "t", summary: "s",
                               source: .init(paseoAgentId: nil, sessionId: nil, name: "会話"), sourceRef: "S5")
        XCTAssertEqual(item.sourceLine, "S5 · 会話")
        let session = LAADecision(kind: .session, id: "ses_1", ref: "S7", title: "名前", summary: "", sessionId: "ses_1")
        XCTAssertEqual(session.sourceLine, "S7")
    }

    func testOrderFailedFirstThenDeadlineThenNewest() {
        let failed = LAADecision(id: "failed", status: "answered", title: "f", summary: "",
                                 createdAt: "2026-11-01T00:00:00Z",
                                 delivery: .init(state: "failed", attempts: 1, deliveredAt: nil, error: "agent_archived"))
        let soon = LAADecision(id: "soon", title: "s", summary: "", deadline: "2026-11-08T03:00:00Z", createdAt: "2026-11-01T00:00:00Z")
        let later = LAADecision(id: "later", title: "l", summary: "", deadline: "2026-11-10T00:00:00Z", createdAt: "2026-11-07T00:00:00Z")
        let newest = LAADecision(id: "newest", title: "n", summary: "", createdAt: "2026-11-08T00:00:00Z")
        let older = LAADecision(id: "older", title: "o", summary: "", createdAt: "2026-11-02T00:00:00Z")
        let sorted = LAADecisionOrder.sorted([older, newest, later, soon, failed])
        XCTAssertEqual(sorted.map(\.id), ["failed", "soon", "later", "newest", "older"])
    }

    func testDeadlineIsRelativeAndUrgentWithinADay() throws {
        let now = try XCTUnwrap(LAAWorkFreshness.date("2026-11-08T00:00:00Z"))
        XCTAssertEqual(LAADecisionDeadline.describe("2026-11-08T00:30:00Z", now: now)?.text, "あと30分")
        XCTAssertEqual(LAADecisionDeadline.describe("2026-11-08T05:00:00Z", now: now)?.urgent, true)
        XCTAssertEqual(LAADecisionDeadline.describe("2026-11-08T05:00:00Z", now: now)?.text, "あと5時間")
        XCTAssertEqual(LAADecisionDeadline.describe("2026-11-10T00:00:00Z", now: now)?.text, "あと2日")
        XCTAssertEqual(LAADecisionDeadline.describe("2026-11-10T00:00:00Z", now: now)?.urgent, false)
        XCTAssertEqual(LAADecisionDeadline.describe("2026-11-07T00:00:00Z", now: now)?.text, "期限を過ぎています")
        XCTAssertEqual(LAADecisionDeadline.describe("2026-11-07T00:00:00Z", now: now)?.urgent, true)
        XCTAssertNil(LAADecisionDeadline.describe(nil, now: now))
        XCTAssertNil(LAADecisionDeadline.describe("not a date", now: now))
    }

    func testMetaLineAndVoiceOverLabel() throws {
        let now = try XCTUnwrap(LAAWorkFreshness.date("2026-11-08T00:00:00Z"))
        let item = LAADecision(id: "dec_1", title: "HPの公開日を決める", summary: "",
                               options: [.init(label: "15日に公開", recommended: true), .init(label: "延期")],
                               deadline: "2026-11-08T05:00:00Z",
                               source: .init(paseoAgentId: "a", sessionId: nil, name: "HP｜公開準備"))
        let meta = try XCTUnwrap(LAADecisionBoardView.meta(item, now: now))
        XCTAssertEqual(String(meta.characters), "HP · 公開準備 · あと5時間 · 推奨 15日に公開")
        XCTAssertEqual(LAADecisionCopy.accessibilityLabel(item, now: now),
                       "判断、HPの公開日を決める、推奨 15日に公開、あと5時間、HP · 公開準備")
        // An answer that did not arrive shows the choice instead of the advice.
        let failed = LAADecision(id: "dec_2", status: "answered", title: "週報の送り先を決める", summary: "",
                                 options: [.init(label: "Driveに保存", recommended: true)],
                                 source: .init(paseoAgentId: "a", sessionId: nil, name: "週報｜作成"),
                                 answer: .init(optionIndex: 0, label: "Driveに保存", note: nil, answeredAt: nil),
                                 delivery: .init(state: "failed", attempts: 1, deliveredAt: nil, error: "agent_archived"))
        XCTAssertEqual(String(try XCTUnwrap(LAADecisionBoardView.meta(failed, now: now)).characters), "週報 · 作成 · 回答 Driveに保存")
        XCTAssertEqual(LAADecisionCopy.accessibilityLabel(failed, now: now), "判断、週報の送り先を決める、回答 Driveに保存、届いていません、週報 · 作成")
        // With numbers: the decision's J leads VoiceOver, the source's S leads the source line.
        let numbered = LAADecision(id: "dec_3", ref: "J3", title: "名刺の紙を選ぶ", summary: "",
                                   options: [.init(label: "マットな白", recommended: true)],
                                   source: .init(paseoAgentId: "a", sessionId: "ses_0000000000000001", name: "Studio｜名刺"), sourceRef: "S5")
        XCTAssertEqual(String(try XCTUnwrap(LAADecisionBoardView.meta(numbered, now: now)).characters), "S5 · Studio · 名刺 · 推奨 マットな白")
        XCTAssertEqual(LAADecisionCopy.accessibilityLabel(numbered, now: now), "判断、J3、名刺の紙を選ぶ、推奨 マットな白、S5 · Studio · 名刺")
        // A bare record still reads: no empty separators.
        XCTAssertNil(LAADecisionBoardView.meta(LAADecision(id: "x", title: "t", summary: ""), now: now))
    }

    func testAccessibilityLabelOmitsRecommendationWhenAnswered() throws {
        let now = try XCTUnwrap(LAAWorkFreshness.date("2026-11-08T00:00:00Z"))
        let ownerSettled = answeredItem("dec_os", at: "2026-11-08T00:00:00Z", by: "owner", delivery: "delivered")
        let ownerLabel = LAADecisionCopy.accessibilityLabel(ownerSettled, now: now)
        XCTAssertTrue(ownerLabel.contains("回答 案dec_os"), ownerLabel)
        XCTAssertFalse(ownerLabel.contains("推奨"), ownerLabel)

        let monetNoReason = answeredItem("dec_mnr", at: "2026-11-08T00:00:00Z", by: "monet", reason: nil, delivery: "delivered", category: "delegable")
        let monetNoReasonLabel = LAADecisionCopy.accessibilityLabel(monetNoReason, now: now)
        XCTAssertTrue(monetNoReasonLabel.contains("Monetの回答、回答 案dec_mnr"), monetNoReasonLabel)
        XCTAssertFalse(monetNoReasonLabel.contains("推奨"), monetNoReasonLabel)

        let monetWithReason = answeredItem("dec_mwr", at: "2026-11-08T00:00:00Z", by: "monet", reason: "規則に一致", delivery: "delivered", category: "delegable")
        let monetWithReasonLabel = LAADecisionCopy.accessibilityLabel(monetWithReason, now: now)
        XCTAssertTrue(monetWithReasonLabel.contains("Monetの回答、回答 案dec_mwr、規則に一致"), monetWithReasonLabel)
        XCTAssertFalse(monetWithReasonLabel.contains("推奨"), monetWithReasonLabel)
    }

    /// A busy conversation holds the answer; the board says the Bridge will
    /// deliver it and offers nothing to resend (2026-11-13).
    func testHeldAnswerReadsAsWaitingNotAsFailure() throws {
        let json = #"{"kind":"board","id":"dec_9","status":"answered","title":"公開日を決める","summary":"","options":[{"label":"来週","recommended":true}],"source":{"paseoAgentId":"a","sessionId":null,"name":"HP｜公開"},"answer":{"optionIndex":0,"label":"来週","note":null,"answeredAt":"2026-11-13T11:00:00Z"},"delivery":{"state":"pending","attempts":1,"messageId":"dec_9:answer:1","deliveredAt":null,"error":null,"waiting":true,"waitingSince":"2026-11-13T11:00:00Z","holds":1}}"#
        let held = try JSONDecoder().decode(LAADecision.self, from: Data(json.utf8))
        XCTAssertTrue(held.deliveryWaiting)
        XCTAssertFalse(held.deliveryFailed)
        XCTAssertFalse(LAADecisionBoardView.needsAttention(held))
        XCTAssertEqual(LAADecisionCopy.pending(held), LAADecisionCopy.waitingDetail)
        let line = String(LAADecisionBoardView.answeredLine(held, answer: try XCTUnwrap(held.answer)).characters)
        XCTAssertTrue(line.hasSuffix(LAADecisionCopy.waiting), line)
        XCTAssertFalse(line.contains(LAADecisionCopy.replied))
        XCTAssertTrue(LAADecisionCopy.accessibilityLabel(held).contains(LAADecisionCopy.waiting))
        XCTAssertFalse(LAADecisionCopy.accessibilityLabel(held).contains(LAADecisionCopy.notDelivered))
        // An interrupted send keeps the older wording; a delivery an older Bridge wrote has no flag.
        let plain = LAADecision(id: "dec_8", title: "t", summary: "", delivery: .init(state: "pending", attempts: 1, deliveredAt: nil, error: nil))
        XCTAssertFalse(plain.deliveryWaiting)
        XCTAssertEqual(LAADecisionCopy.pending(plain), LAADecisionCopy.pendingDetail)
    }

    func testDeliveryErrorsReadAsSentences() {
        for code in ["agent_archived", "pending_decision_requires_reply", "paseo_unavailable", "delivery_unconfirmed", "not_found", "delivery_wait_expired", nil, "new_code"] {
            XCTAssertFalse(LAADecisionCopy.deliveryError(code).isEmpty)
        }
        let closed = LAABridgeHTTPError(status: 409, code: "decision_closed", message: nil, retryable: false,
                                        details: nil, requestId: nil, currentETag: nil)
        XCTAssertEqual(LAADecisionCopy.answerError(closed), "この判断はすでに回答済みか、取り下げられています。")
    }

    func testDecisionLinks() throws {
        let route = LAAWorkLinkRequest()
        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "laa://work/decisions"))))
        XCTAssertTrue(route.decisionsLink)
        XCTAssertNil(route.decisionTarget)
        XCTAssertNil(route.sessionTarget)
        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "laa://work/decisions/dec_0123456789abcdef"))))
        XCTAssertTrue(route.decisionsLink)
        XCTAssertEqual(route.decisionTarget, "dec_0123456789abcdef")
        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "laa://work/decisions/../etc"))))
        XCTAssertNil(route.decisionTarget)
        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "laa://work/sessions/ses_0123456789abcdef"))))
        XCTAssertFalse(route.decisionsLink)
    }

    /// The free answer is an answer, not a supplement: optionIndex stays on
    /// the wire as null and the words travel in note. Choosing an option may
    /// still add a note beside it.
    func testFreeAnswerKeepsOptionIndexNullAndCarriesTheNote() throws {
        let free = try JSONEncoder().encode(LAADecisionBoard.answerBody(
            optionIndex: nil, note: "  制作を優先し、公開は11月28日にします。 ", requestId: "req-1"))
        let fields = try XCTUnwrap(try JSONSerialization.jsonObject(with: free) as? [String: Any])
        XCTAssertTrue(fields["optionIndex"] is NSNull)
        XCTAssertEqual(fields["note"] as? String, "制作を優先し、公開は11月28日にします。")
        XCTAssertEqual(fields["requestId"] as? String, "req-1")

        let chosen = try JSONEncoder().encode(LAADecisionBoard.answerBody(
            optionIndex: 1, note: "  ", requestId: "req-2"))
        let chosenFields = try XCTUnwrap(try JSONSerialization.jsonObject(with: chosen) as? [String: Any])
        XCTAssertEqual(chosenFields["optionIndex"] as? Int, 1)
        XCTAssertTrue(chosenFields["note"] is NSNull)
    }

    func testBoardStateTreatsAnOlderBridgeAsUnsupported() async {
        let board = LAADecisionBoard()
        board.setForTesting([], phase: .unsupported)
        XCTAssertEqual(board.phase, .unsupported)
        XCTAssertEqual(board.count, 0)
        board.setForTesting([LAADecision(id: "a", title: "t", summary: "")])
        XCTAssertEqual(board.count, 1)
        board.remove("a")
        XCTAssertEqual(board.count, 0)
        // Unpaired: nothing is read and nothing is chosen for the hub.
        let unpaired = LAABridgeSession(statusForTesting: .unpaired)
        let chose = await board.loadForDefaultSection(unpaired)
        XCTAssertFalse(chose)
        XCTAssertEqual(board.phase, .idle)
    }
    func testOwnerCanReplaceDeliveredMonetAnswer() async throws {
        let id = "dec_0000000000000d02"
        let proxyJSON = #"{"id":"dec_0000000000000d02","status":"answered","title":"試験用の判断","category":"delegable","answer":{"optionIndex":0,"label":"A","answeredBy":"monet","reason":"確認時間を取る"},"delivery":{"state":"delivered"}}"#
        let proxy = try JSONDecoder().decode(LAADecision.self, from: Data(proxyJSON.utf8))
        XCTAssertTrue(proxy.canOverturn)
        XCTAssertTrue(proxy.isMonetQueue)
        XCTAssertEqual(proxy.answer?.reason, "確認時間を取る")
        XCTAssertFalse(LAADecisionBoardView.needsAttention(proxy))
        DecisionAnswerProtocol.paths = []
        DecisionAnswerProtocol.replies = [(200, Data(#"{"data":{"decision":{"id":"dec_0000000000000d02","status":"answered","title":"試験用の判断","category":"delegable","answer":{"optionIndex":1,"label":"B","answeredBy":"owner"},"overturned":true,"delivery":{"state":"delivered"}}},"requestId":"req_1"}"#.utf8))]
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [DecisionAnswerProtocol.self]
        let credentials = LAABridgeCredentials(baseURL: URL(string: "http://127.0.0.1:9")!, deviceID: UUID().uuidString, token: "fixture")
        let bridge = LAABridgeSession(client: LAABridgeClient(session: URLSession(configuration: config)),
                                      readCredentials: { credentials })
        let board = LAADecisionBoard()
        board.setForTesting([proxy])
        XCTAssertEqual(board.count, 0)
        let outcome = await board.answer(proxy, optionIndex: 1, note: nil, bridge: bridge)
        XCTAssertEqual(outcome, .done(stored: false))
        XCTAssertEqual(DecisionAnswerProtocol.paths, ["POST /v1/decisions/\(id)/answer"])
        XCTAssertEqual(board.records[id]?.answer?.label, "B")
        XCTAssertFalse(board.records[id]?.canOverturn ?? true)
        board.finishLoadForTesting([proxy])
        XCTAssertTrue(board.items.isEmpty)
    }

    func testKnownDeliveredAnswerCannotBeSentAgainFromStaleCard() async {
        let old = LAADecision(id: "dec_0000000000000b04", title: "試験用の判断", summary: "",
                              options: [.init(label: "作業を進める", recommended: true)])
        let delivered = LAADecision(id: old.id, status: "answered", title: old.title, summary: old.summary,
                                    options: old.options,
                                    answer: .init(optionIndex: 0, label: "作業を進める", note: nil,
                                                  answeredAt: "2026-11-13T03:57:56.476Z"),
                                    delivery: .init(state: "delivered", attempts: 3,
                                                    deliveredAt: "2026-11-13T04:02:28.067Z", error: nil))
        let board = LAADecisionBoard()
        board.setForTesting([delivered])
        // No connection exists: the result can only come from the known saved
        // record, never a second write of the old option card.
        let outcome = await board.answer(old, optionIndex: 0, note: nil,
                                         bridge: LAABridgeSession(statusForTesting: .unpaired))
        XCTAssertEqual(outcome, .done(stored: false))
        XCTAssertEqual(board.records[old.id]?.delivery?.attempts, 3)
        XCTAssertEqual(board.records[old.id]?.answer, delivered.answer)
    }

    /// An asker that is gone (owner, 2026-11-14): the Bridge retires the
    /// answer, the row leaves the board and offers nothing to resend.
    func testAnswerWhoseAskerIsGoneLeavesTheBoard() async throws {
        let json = #"{"kind":"board","id":"dec_7eb15a42de31c331","status":"answered","title":"公開日を決める","summary":"","options":[{"label":"来週","recommended":true}],"source":{"paseoAgentId":"a","sessionId":null,"name":"HP｜公開"},"answer":{"optionIndex":0,"label":"来週","note":null,"answeredAt":"2026-11-14T05:30:00Z"},"delivery":{"state":"gone","attempts":1,"messageId":"dec_7eb15a42de31c331:answer:1","deliveredAt":null,"error":"not_found"}}"#
        let gone = try JSONDecoder().decode(LAADecision.self, from: Data(json.utf8))
        XCTAssertTrue(gone.isGone)
        XCTAssertFalse(gone.deliveryFailed)
        XCTAssertFalse(LAADecisionBoardView.needsAttention(gone))
        let open = LAADecision(id: "dec_0000000000000c01", title: "残る判断", summary: "",
                               options: [.init(label: "進める", recommended: true)])
        let board = LAADecisionBoard()
        board.setForTesting([gone, open])
        let outcome = await board.answer(gone, optionIndex: 0, note: nil,
                                         bridge: LAABridgeSession(statusForTesting: .unpaired))
        XCTAssertEqual(outcome, .gone(LAADecisionCopy.gone(gone)))
        XCTAssertEqual(board.items.map(\.id), [open.id])
        let withdrawn = LAADecision(id: "dec_0000000000000c02", status: "withdrawn", title: "取り下げ", summary: "")
        XCTAssertTrue(withdrawn.isGone)
        XCTAssertNotEqual(LAADecisionCopy.gone(withdrawn), LAADecisionCopy.gone(gone))
    }

    func testBoardCacheRetainsNativeQuestionsAndFailedDelivery() throws {
        let values = [
            LAADecision(kind: .session, id: "ses_native", title: "判断", summary: "どちら", sessionId: "ses_native"),
            LAADecision(id: "dec_failed", title: "保存先", summary: "", options: [.init(label: "Drive", recommended: true)],
                        answer: .init(optionIndex: 0, label: "Drive", note: nil, answeredAt: nil),
                        delivery: .init(state: "failed", attempts: 1, deliveredAt: nil, error: "not_found"))
        ]
        let restored = try JSONDecoder().decode([LAADecision].self, from: JSONEncoder().encode(values))
        XCTAssertEqual(restored, values)
        let board = LAADecisionBoard(); board.restoreIfNeeded(restored)
        XCTAssertEqual(board.items.map(\.id), ["dec_failed", "ses_native"])
        board.reset()
        XCTAssertTrue(board.items.isEmpty)
        XCTAssertEqual(board.phase, .idle)
    }


    // MARK: A refused answer (owner, 2026-11-23)

    private func error(_ status: Int, _ code: String?, _ message: String?) -> LAABridgeHTTPError {
        LAABridgeHTTPError(status: status, code: code, message: message, retryable: false,
                           details: nil, requestId: nil, currentETag: nil)
    }

    /// A 1,000-character answer read as "Macからデータを取得できませんでした":
    /// a refusal says what is wrong with the answer, never the connection.
    func testARefusedAnswerSaysWhyNotThatTheMacIsUnreachable() {
        let connection = LAAWorkHTTP.message(error(400, "decision_invalid", "note must be at most 600 characters"))
        XCTAssertEqual(LAADecisionCopy.answerError(error(400, "decision_note_too_long", "回答は8000文字以内で入力してください。")),
                       "回答は8000文字以内で入力してください。")
        XCTAssertEqual(LAADecisionCopy.answerError(error(400, "decision_note_too_long", nil)), "回答は8000文字以内で入力してください。")
        XCTAssertEqual(LAADecisionCopy.answerError(error(400, "decision_invalid", "回答に使用できない制御文字があります。")),
                       "回答に使用できない制御文字があります。")
        let older = LAADecisionCopy.answerError(error(400, "decision_invalid", "note must be at most 600 characters"))
        XCTAssertEqual(older, "回答が長すぎるか、使えない文字が含まれています。短くしてから送ってください。")
        XCTAssertNotEqual(older, connection)
        XCTAssertEqual(LAADecisionCopy.answerError(error(422, "payload_invalid", "bad body")),
                       "回答を受け付けられませんでした。内容を確認して送り直してください。")
        XCTAssertEqual(LAADecisionCopy.answerError(error(409, "decision_closed", nil)), "この判断はすでに回答済みか、取り下げられています。")
        XCTAssertEqual(LAADecisionCopy.answerError(error(503, "unavailable", nil)), LAAWorkHTTP.message(error(503, "unavailable", nil)))
    }

    /// The field takes what the Bridge takes (8000 code points) and counts
    /// only near the end.
    func testTheFreeAnswerCountsOnlyNearTheLimit() {
        XCTAssertNil(LAADecisionCopy.noteCount(String(repeating: "あ", count: 1000)))
        XCTAssertNil(LAADecisionCopy.noteCount(String(repeating: "あ", count: 7599)))
        XCTAssertEqual(LAADecisionCopy.noteCount(String(repeating: "あ", count: 7600))?.text, "残り400字")
        XCTAssertEqual(LAADecisionCopy.noteCount(String(repeating: "あ", count: 8000))?.over, false)
        let over = LAADecisionCopy.noteCount(String(repeating: "あ", count: 8010))
        XCTAssertEqual(over?.text, "10字多すぎます（8000字まで）")
        XCTAssertEqual(over?.over, true)
        let multiScalar = String(String.UnicodeScalarView([Unicode.Scalar(0x1F44D)!, Unicode.Scalar(0x1F3FD)!]))
        XCTAssertEqual(LAADecisionCopy.noteLength(multiScalar), 2, "counted as the Bridge counts: code points")
    }

    /// The typed answer survives a refused send: the board keeps it, the
    /// reopened detail finds it, and nothing reads as a connection failure.
    func testARefusedSendKeepsTheDraft() async throws {
        DecisionAnswerProtocol.paths = []
        DecisionAnswerProtocol.replies = [
            (400, Data(#"{"error":{"code":"decision_note_too_long","message":"回答は8000文字以内で入力してください。","retryable":false},"requestId":"req_1"}"#.utf8)),
            (200, Data(#"{"data":{"kind":"board","id":"dec_0000000000000d01","status":"open","title":"公開日を決める","summary":"","options":[{"label":"来週","recommended":true}],"answer":null},"requestId":"req_2"}"#.utf8)),
        ]
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [DecisionAnswerProtocol.self]
        let credentials = LAABridgeCredentials(baseURL: URL(string: "http://127.0.0.1:9")!, deviceID: UUID().uuidString, token: "fixture")
        let bridge = LAABridgeSession(client: LAABridgeClient(session: URLSession(configuration: config)),
                                      readCredentials: { credentials })
        let item = LAADecision(id: "dec_0000000000000d01", title: "公開日を決める", summary: "",
                               options: [.init(label: "来週", recommended: true)])
        let board = LAADecisionBoard()
        board.setForTesting([item])
        let long = String(repeating: "長い回答。", count: 200)
        let outcome = await board.answer(item, optionIndex: nil, note: long, bridge: bridge)
        XCTAssertEqual(outcome, .failed("回答は8000文字以内で入力してください。"))
        XCTAssertEqual(DecisionAnswerProtocol.paths.first, "POST /v1/decisions/dec_0000000000000d01/answer")
        XCTAssertEqual(board.noteDrafts[item.id], long, "the answer stays to send again")
        XCTAssertNil(board.records[item.id]?.answer)
    }

    func testMacReloadCommandRequiresPairedAndIdle() {
        XCTAssertTrue(LAADecisionBoardView.macReloadEnabled(paired: true, loading: false))
        XCTAssertFalse(LAADecisionBoardView.macReloadEnabled(paired: true, loading: true))
        XCTAssertFalse(LAADecisionBoardView.macReloadEnabled(paired: false, loading: false))
        XCTAssertFalse(LAADecisionBoardView.macReloadEnabled(paired: false, loading: true))
    }

    func testDecisionCardStatesAndFormatting() throws {
        let now = try XCTUnwrap(LAAWorkFreshness.date("2026-12-06T00:00:00Z"))
        let urgentOwner = LAADecision(
            id: "dec_u1", ref: "J31", title: "最終確認の端末", summary: "確認が\n必要です。",
            options: [.init(label: "同時確認", recommended: true)],
            deadline: "2026-12-06T03:00:00Z", category: "owner"
        )
        XCTAssertEqual(LAADecisionBoardView.cardTitleWeight(urgentOwner), .strong)
        XCTAssertEqual(LAADecisionBoardView.cardTrailingStatus(urgentOwner, now: now), .init(kind: .urgent, text: "あと3時間"))
        XCTAssertEqual(LAADecisionBoardView.cardKeyLine(urgentOwner), .init(checked: false, key: "推奨", value: "同時確認"))
        XCTAssertEqual(LAADecisionCardMetrics.compactPreview(urgentOwner.summary), "確認が 必要です。")

        // Open Monet-lane items hide from the owner board and never draw attention.
        let urgentMonet = LAADecision(
            id: "dec_m1", ref: "J30", title: "撮影順", summary: "",
            options: [.init(label: "ライトから", recommended: true)],
            deadline: "2026-12-06T03:00:00Z", category: "delegable"
        )
        XCTAssertTrue(urgentMonet.hidesFromOwnerBoard)
        XCTAssertFalse(LAADecisionBoardView.needsAttention(urgentMonet))

        // Failed delivery omits deadline on row 1 right and shows answer in key line.
        let failed = answeredItem("dec_f1", at: "2026-12-06T00:00:00Z", delivery: "failed")
        XCTAssertNil(LAADecisionBoardView.cardTrailingStatus(failed, now: now))
        XCTAssertEqual(LAADecisionBoardView.cardKeyLine(failed), .init(checked: false, key: "回答", value: "案dec_f1"))

        // Waiting in-flight shows ○ Waiting on row 1 right.
        let waiting = answeredItem("dec_w1", at: "2026-12-06T00:00:00Z", delivery: "pending", waiting: true)
        XCTAssertEqual(LAADecisionBoardView.cardTrailingStatus(waiting, now: now), .init(kind: .waiting, text: "Waiting"))
        XCTAssertEqual(LAADecisionBoardView.cardKeyLine(waiting), .init(checked: false, key: "回答", value: "案dec_w1"))

        // Settled owner, Monet, stored, and overturned states.
        let monetSettled = answeredItem("dec_ms", at: "2026-12-06T00:00:00Z", by: "monet", reason: "規則に合う", category: "delegable", audience: "monet")
        XCTAssertFalse(monetSettled.hidesFromOwnerBoard)
        XCTAssertEqual(LAADecisionBoardView.cardTitleWeight(monetSettled), .regular)
        XCTAssertEqual(LAADecisionBoardView.cardTrailingStatus(monetSettled, now: now)?.kind, .settled)
        XCTAssertEqual(LAADecisionBoardView.cardKeyLine(monetSettled), .init(checked: true, key: "Monetの回答", value: "案dec_ms"))

        let stored = answeredItem("dec_st", at: "2026-12-06T00:00:00Z", by: "owner", delivery: "stored")
        XCTAssertTrue(LAADecisionBoardView.cardTrailingStatus(stored, now: now)?.text.hasPrefix("記録済み") == true)
        XCTAssertEqual(LAADecisionBoardView.cardKeyLine(stored), .init(checked: true, key: "回答", value: "案dec_st"))
    }

    func testHidesFromOwnerBoardDropsUnsettledMonetLaneAndKeepsOwnerAndSettledMonet() {
        let ownerOpen = LAADecision(id: "dec_o1", ref: "J1", title: "本人確認", summary: "", category: "owner", audience: "owner")
        let escalated = LAADecision(id: "dec_esc", ref: "J2", title: "課金承認", summary: "",
                                    impact: "【必ず社長：課金】月額契約の承認", category: "owner", audience: "owner")
        let ownerFailed = answeredItem("dec_f1", at: "2026-11-28T11:30:00Z", by: "owner", delivery: "failed", category: "owner", audience: "owner")
        let delegableOpen = LAADecision(id: "dec_d1", ref: "J47", title: "手直しが収束しません", summary: "",
                                        impact: "【任せられる】手直しの上限に達しました", category: "delegable")
        let unmarkedOpen = LAADecision(id: "dec_u1", ref: "J48", title: "未分類", summary: "", category: "unmarked")
        let delegableFailed = answeredItem("dec_df", at: "2026-11-28T11:20:00Z", by: "monet", reason: "安全",
                                           delivery: "failed", category: "delegable", audience: "monet")
        let delegableWaiting = answeredItem("dec_dw", at: "2026-11-28T11:25:00Z", by: "monet", reason: "停止",
                                            delivery: "pending", waiting: true, category: "delegable", audience: "monet")
        let monetDelivered = answeredItem("dec_md", at: "2026-11-28T11:10:00Z", by: "monet", reason: "規則に合う",
                                          delivery: "delivered", category: "delegable", audience: "monet")
        let monetStored = answeredItem("dec_ms", at: "2026-11-28T11:05:00Z", by: "monet", reason: "停止",
                                       delivery: "stored", category: "delegable", audience: "monet")

        XCTAssertFalse(ownerOpen.hidesFromOwnerBoard)
        XCTAssertFalse(escalated.hidesFromOwnerBoard)
        XCTAssertFalse(ownerFailed.hidesFromOwnerBoard)
        XCTAssertTrue(delegableOpen.hidesFromOwnerBoard)
        XCTAssertTrue(unmarkedOpen.hidesFromOwnerBoard)
        XCTAssertTrue(delegableFailed.hidesFromOwnerBoard)
        XCTAssertTrue(delegableWaiting.hidesFromOwnerBoard)
        XCTAssertFalse(monetDelivered.hidesFromOwnerBoard)
        XCTAssertFalse(monetStored.hidesFromOwnerBoard)

        let pageItems = [ownerOpen, escalated, ownerFailed, delegableOpen, unmarkedOpen,
                         delegableFailed, delegableWaiting, monetDelivered, monetStored]
        let board = LAADecisionBoard()
        board.setForTesting(pageItems, now: settledNow)

        XCTAssertEqual(Set(board.items.map(\.id)), ["dec_o1", "dec_esc", "dec_f1"])
        XCTAssertEqual(board.settled.map(\.id), ["dec_md", "dec_ms"])
        XCTAssertEqual(LAADecisionSettled.mark(monetDelivered), "Monetの回答")
        XCTAssertEqual(LAADecisionSettled.mark(monetStored), "Monetの回答")
        XCTAssertEqual(board.count, 3, "owner open + escalated + owner failed")
        XCTAssertEqual(board.badgeCount, 2, "only open owner board items")

        // Cached snapshot restore applies the exact same drop guard.
        let cachedBoard = LAADecisionBoard()
        cachedBoard.restoreIfNeeded(pageItems)
        XCTAssertEqual(Set(cachedBoard.items.map(\.id)), ["dec_o1", "dec_esc", "dec_f1"])
        XCTAssertFalse(cachedBoard.items.contains { $0.hidesFromOwnerBoard })
    }

    func testExplicitAudienceWinsOverCategoryAndDecodesRoundTrip() throws {
        let decoded = try page("""
        { "items": [
          { "kind": "board", "id": "dec_cat_owner_aud_monet", "status": "open", "title": "Monet扱い", "summary": "",
            "category": "owner", "audience": "monet" },
          { "kind": "board", "id": "dec_cat_deleg_aud_owner", "status": "open", "title": "社長扱い", "summary": "",
            "category": "delegable", "audience": "owner" },
          { "kind": "board", "id": "dec_cat_unmark_aud_owner", "status": "open", "title": "社長扱い2", "summary": "",
            "category": "unmarked", "audience": "owner" },
          { "kind": "board", "id": "dec_legacy_delegable", "status": "open", "title": "旧Bridge", "summary": "",
            "category": "delegable" },
          { "kind": "session", "sessionId": "ses_monet_1", "title": "会話質問", "summary": "確認",
            "category": "unmarked", "audience": "monet" }
        ], "fetchedAt": "2026-12-07T00:00:00Z" }
        """)
        let catOwnerAudMonet = decoded.items[0]
        let catDelegAudOwner = decoded.items[1]
        let catUnmarkAudOwner = decoded.items[2]
        let legacyDelegable = decoded.items[3]
        let nativeMonet = decoded.items[4]

        XCTAssertEqual(catOwnerAudMonet.audience, "monet")
        XCTAssertTrue(catOwnerAudMonet.hidesFromOwnerBoard)
        XCTAssertTrue(catOwnerAudMonet.countsTowardBadge, "countsTowardBadge keeps its meaning")
        XCTAssertEqual(catDelegAudOwner.audience, "owner")
        XCTAssertFalse(catDelegAudOwner.hidesFromOwnerBoard)
        XCTAssertEqual(catUnmarkAudOwner.audience, "owner")
        XCTAssertFalse(catUnmarkAudOwner.hidesFromOwnerBoard)
        XCTAssertNil(legacyDelegable.audience)
        XCTAssertTrue(legacyDelegable.hidesFromOwnerBoard)
        XCTAssertTrue(nativeMonet.hidesFromOwnerBoard)

        let board = LAADecisionBoard()
        board.restoreIfNeeded(decoded.items)
        XCTAssertEqual(Set(board.items.map(\.id)), ["dec_cat_deleg_aud_owner", "dec_cat_unmark_aud_owner"])
        XCTAssertEqual(board.badgeCount, 0, "dropped monet-audience item cannot enter badgeCount")
        XCTAssertEqual(decoded.items.filter { !$0.hidesFromOwnerBoard && $0.countsTowardBadge }.count, 0)

        let roundTrip = try JSONDecoder().decode(LAADecision.self, from: JSONEncoder().encode(catOwnerAudMonet))
        XCTAssertEqual(roundTrip, catOwnerAudMonet)
        XCTAssertEqual(roundTrip.audience, "monet")
    }

    func testMetaOmitsMonetTagAndRefreshRecordReadsHiddenDecisionForDirectLink() async throws {
        let now = try XCTUnwrap(LAAWorkFreshness.date("2026-12-07T00:00:00Z"))
        let delegable = LAADecision(
            id: "dec_0000000000000m99", ref: "J99", title: "リンク経由の確認", summary: "",
            options: [.init(label: "案A", recommended: true)],
            source: .init(paseoAgentId: "a", sessionId: nil, name: "検証"),
            category: "delegable", audience: "monet"
        )
        let meta = String(try XCTUnwrap(LAADecisionBoardView.meta(delegable, now: now)).characters)
        XCTAssertFalse(meta.contains("Monet担当"), meta)

        DecisionAnswerProtocol.paths = []
        DecisionAnswerProtocol.replies = [
            (200, Data(#"{"data":{"kind":"board","id":"dec_0000000000000m99","status":"open","title":"リンク経由の確認","summary":"","category":"delegable","audience":"monet"},"requestId":"req_1"}"#.utf8)),
        ]
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [DecisionAnswerProtocol.self]
        let credentials = LAABridgeCredentials(baseURL: URL(string: "http://127.0.0.1:9")!, deviceID: UUID().uuidString, token: "fixture")
        let bridge = LAABridgeSession(client: LAABridgeClient(session: URLSession(configuration: config)),
                                      readCredentials: { credentials })
        let board = LAADecisionBoard()
        let record = await board.refreshRecord("dec_0000000000000m99", bridge: bridge)
        XCTAssertEqual(record?.id, "dec_0000000000000m99")
        XCTAssertEqual(record?.audience, "monet")
        XCTAssertTrue(board.items.isEmpty, "direct GET does not list a hidden Monet decision on the board")
        XCTAssertEqual(DecisionAnswerProtocol.paths, ["GET /v1/decisions/dec_0000000000000m99"])
    }

    func testDismissRetiresFailedDeliveryAndUpdatesCopy() async throws {
        let failed = LAADecision(
            id: "dec_0000000000000f01", ref: "J1", status: "answered", title: "サインイン確認", summary: "",
            options: [.init(label: "サインインする", recommended: true)],
            answer: .init(optionIndex: 0, label: "サインインする", note: nil, answeredAt: "2026-12-09T10:45:42Z"),
            delivery: .init(state: "failed", attempts: 5, deliveredAt: nil, error: "paseo_unavailable"),
            category: "owner", audience: "owner"
        )
        XCTAssertEqual(LAADecisionCopy.deliveryError("invalid_target"), "依頼元の宛先IDが無効なため、届けられませんでした。")
        XCTAssertEqual(LAADecisionCopy.deliveryError("owner_dismissed"), "一覧から外しました。回答は記録に残っています。")

        DecisionAnswerProtocol.paths = []
        DecisionAnswerProtocol.replies = [
            (200, Data(#"{"data":{"kind":"board","id":"dec_0000000000000f01","ref":"J1","status":"answered","title":"サインイン確認","summary":"","options":[{"label":"サインインする","recommended":true}],"answer":{"optionIndex":0,"label":"サインインする","note":null,"answeredAt":"2026-12-09T10:45:42Z"},"delivery":{"state":"failed","attempts":5,"deliveredAt":null,"error":"paseo_unavailable"},"category":"owner","audience":"owner"},"requestId":"req_1"}"#.utf8)),
            (200, Data(#"{"data":{"decision":{"kind":"board","id":"dec_0000000000000f01","ref":"J1","status":"answered","title":"サインイン確認","summary":"","options":[{"label":"サインインする","recommended":true}],"answer":{"optionIndex":0,"label":"サインインする","note":null,"answeredAt":"2026-12-09T10:45:42Z"},"delivery":{"state":"gone","attempts":5,"deliveredAt":null,"error":"owner_dismissed"},"category":"owner","audience":"owner"},"ownerBadgeCount":0},"requestId":"req_2"}"#.utf8)),
        ]
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [DecisionAnswerProtocol.self]
        let credentials = LAABridgeCredentials(baseURL: URL(string: "http://127.0.0.1:9")!, deviceID: UUID().uuidString, token: "fixture")
        let bridge = LAABridgeSession(client: LAABridgeClient(session: URLSession(configuration: config)),
                                      readCredentials: { credentials })
        let board = LAADecisionBoard()
        board.setForTesting([failed])
        XCTAssertEqual(board.items.map(\.id), [failed.id])

        let outcome = await board.dismiss(failed, bridge: bridge)
        XCTAssertEqual(outcome, .gone("この判断を一覧から外しました。回答は記録に残っています。"))
        XCTAssertEqual(DecisionAnswerProtocol.paths, [
            "GET /v1/decisions/dec_0000000000000f01",
            "POST /v1/decisions/dec_0000000000000f01/dismiss",
        ])
        XCTAssertTrue(board.items.isEmpty)
        XCTAssertTrue(board.settled.isEmpty)
        XCTAssertEqual(board.records[failed.id]?.delivery?.state, "gone")
        XCTAssertEqual(board.records[failed.id]?.answer?.label, "サインインする")
    }

    func testQuiet304PollEmitsZeroObjectWillChangeAndSkipsSnapshotRevisionBump() async throws {
        let pageV1 = Data(#"{"data":{"items":[{"kind":"board","id":"dec_0000000000000101","status":"open","title":"案を確認","summary":"","category":"owner","audience":"owner"}]},"requestId":"req_1"}"#.utf8)
        let pageV2 = Data(#"{"data":{"items":[{"kind":"board","id":"dec_0000000000000101","status":"open","title":"案を確認","summary":"","category":"owner","audience":"owner"},{"kind":"board","id":"dec_0000000000000102","status":"open","title":"追加の確認","summary":"","category":"owner","audience":"owner"}]},"requestId":"req_2"}"#.utf8)
        DecisionPollProtocol.ifNoneMatchValues = []
        DecisionPollProtocol.replies = [
            .init(status: 200, headers: ["ETag": #"W/"dec-v1""#], body: pageV1),
            .init(status: 304, headers: ["ETag": #"W/"dec-v1""#], body: Data()),
            .init(status: 200, headers: ["ETag": #"W/"dec-v1""#], body: pageV1),
            .init(status: 304, headers: ["ETag": #"W/"dec-v1""#], body: Data()),
            .init(status: 304, headers: ["ETag": #"W/"dec-v1""#], body: Data()),
            .init(status: 200, headers: ["ETag": #"W/"dec-v2""#], body: pageV2),
        ]
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DecisionPollProtocol.self]
        let credentials = LAABridgeCredentials(baseURL: URL(string: "http://127.0.0.1:9")!, deviceID: UUID().uuidString, token: "fixture")
        let bridge = LAABridgeSession(client: LAABridgeClient(session: URLSession(configuration: config)),
                                      readCredentials: { credentials })
        let board = LAADecisionBoard()

        // Initial load populates items and bumps snapshotRevision once.
        await board.load(bridge, quiet: true)
        XCTAssertEqual(board.phase, .loaded)
        XCTAssertFalse(board.loading)
        XCTAssertEqual(board.items.map(\.id), ["dec_0000000000000101"])
        XCTAssertEqual(board.snapshotRevision, 1)
        let initialLoadStart = board.lastLoadStart

        var changes = 0
        let cancellable = board.objectWillChange.sink { _ in changes += 1 }
        defer { cancellable.cancel() }

        // Steady-state 304 poll: zero objectWillChange, no loading flicker, no snapshotRevision bump.
        await board.load(bridge, quiet: true)
        XCTAssertEqual(changes, 0, "steady-state 304 must not emit objectWillChange")
        XCTAssertEqual(board.snapshotRevision, 1)
        XCTAssertEqual(board.lastLoadStart, initialLoadStart)
        XCTAssertEqual(DecisionPollProtocol.ifNoneMatchValues[1], #"W/"dec-v1""#)

        // Unchanged 200 with same ETag also emits zero objectWillChange.
        await board.load(bridge, quiet: true)
        XCTAssertEqual(changes, 0, "unchanged quiet 200 must not emit objectWillChange")
        XCTAssertEqual(board.snapshotRevision, 1)

        // After a local answer/link insert requests prune, the next 304 advances lastLoadStart once
        // (without bumping snapshotRevision), and the following 304 returns to zero emissions.
        board.markNeedsAnsweredPrune()
        await board.load(bridge, quiet: true)
        XCTAssertGreaterThan(board.lastLoadStart, initialLoadStart)
        XCTAssertEqual(board.snapshotRevision, 1)

        changes = 0
        await board.load(bridge, quiet: true)
        XCTAssertEqual(changes, 0, "subsequent 304 after prune must emit zero objectWillChange")

        // Real change on 200 updates items and bumps snapshotRevision.
        await board.load(bridge, quiet: true)
        XCTAssertEqual(board.items.count, 2)
        XCTAssertEqual(board.snapshotRevision, 2)
        XCTAssertGreaterThan(changes, 0)
    }

    func testCampaignAndProposalBoardsQuietPollEmitsZeroObjectWillChangeWhenUnchanged() async throws {
        let campaignsJSON = Data(#"{"data":{"count":1,"items":[{"key":"k1","eligible":true,"kind":"site","status":"needs_owner","title":"応募A","url":"https://example.invalid/a"}]},"requestId":"req_c1"}"#.utf8)
        let proposalsJSON = Data(#"{"data":{"items":[{"id":"tpr_0000000000000099","status":"open","title":"提案A","targetApp":"hortensia","targetAppLabel":"Hortensia","tool":{"name":"ToolA"},"pricingType":"free","requiresOwnerPurchaseApproval":false,"expectedOutcome":"効果","rationale":"根拠"}]},"requestId":"req_p1"}"#.utf8)
        DecisionPollProtocol.ifNoneMatchValues = []
        DecisionPollProtocol.replies = [
            .init(status: 200, headers: [:], body: campaignsJSON),
            .init(status: 200, headers: [:], body: campaignsJSON),
            .init(status: 200, headers: [:], body: campaignsJSON),
            .init(status: 200, headers: [:], body: proposalsJSON),
            .init(status: 200, headers: [:], body: proposalsJSON),
            .init(status: 200, headers: [:], body: proposalsJSON),
        ]
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DecisionPollProtocol.self]
        let credentials = LAABridgeCredentials(baseURL: URL(string: "http://127.0.0.1:9")!, deviceID: UUID().uuidString, token: "fixture")
        let bridge = LAABridgeSession(client: LAABridgeClient(session: URLSession(configuration: config)),
                                      readCredentials: { credentials })

        let campaigns = LAACampaignBoard()
        await campaigns.load(bridge, quiet: true)
        XCTAssertEqual(campaigns.phase, .loaded)
        XCTAssertEqual(campaigns.items.count, 1)

        var campaignChanges = 0
        let c1 = campaigns.objectWillChange.sink { _ in campaignChanges += 1 }
        await campaigns.load(bridge, quiet: true)
        XCTAssertEqual(campaignChanges, 0, "unchanged quiet campaign poll must not emit objectWillChange")
        await campaigns.load(bridge, quiet: false)
        XCTAssertGreaterThan(campaignChanges, 0, "explicit campaign reload still signals loading state")
        c1.cancel()

        let proposals = LAAToolProposalBoard()
        await proposals.load(bridge, quiet: true)
        XCTAssertEqual(proposals.phase, .loaded)
        XCTAssertEqual(proposals.items.count, 1)

        var proposalChanges = 0
        let c2 = proposals.objectWillChange.sink { _ in proposalChanges += 1 }
        await proposals.load(bridge, quiet: true)
        XCTAssertEqual(proposalChanges, 0, "unchanged quiet proposal poll must not emit objectWillChange")
        await proposals.load(bridge, quiet: false)
        XCTAssertGreaterThan(proposalChanges, 0, "explicit proposal reload still signals loading state")
        c2.cancel()
    }
}
#endif
