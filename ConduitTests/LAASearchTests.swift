#if LAA_BUILD && DEBUG
import CoreSpotlight
import XCTest
@testable import Conduit

final class LAASearchTests: XCTestCase {
    func testJapaneseNormalizationAndTokenization() {
        XCTAssertEqual(LAASearchNormalizer.normalize(" ＳＥＲＶＥＲ　ぱすわーどー "), "server パスワードー")
        XCTAssertEqual(LAASearchNormalizer.normalize("パスワードー", stripProlonged: true), "パスワド")
        XCTAssertEqual(LAASearchNormalizer.tokenize("alpha \"two words\"　beta"), ["alpha", "two words", "beta"])
        XCTAssertTrue(LAASearchNormalizer.matches("すくりんしょっと", in: ["タイトル", "スクリーンショット手順"]))
    }

    func testShortRefsNormalizeCompatibilityCharacters() {
        XCTAssertEqual(LAASearchNormalizer.parseShortRef("Ｔ－０１２"), "T12")
        XCTAssertEqual(LAASearchNormalizer.parseShortRef("s4"), "S4")
        XCTAssertNil(LAASearchNormalizer.parseShortRef("X12"))
        XCTAssertTrue(LAASearchNormalizer.matches("ｔ１２", ref: "T12", in: "unrelated"))
    }

    func testInternalFilterMatchesBridgeRules() {
        XCTAssertTrue(LAASearchInternalFilter.isInternalText("[LAA-internal] secret"))
        XCTAssertTrue(LAASearchInternalFilter.isInternalText("Client request ID: laa-bridge-123"))
        XCTAssertTrue(LAASearchInternalFilter.isInternalText("Origin / owner: laa-bridge (session s)"))
        XCTAssertTrue(LAASearchInternalFilter.isInternalText("{\"schema\":\"laa.design.v1\"}"))
        XCTAssertTrue(LAASearchInternalFilter.isInternalText("RESULT: done\nREQUEST: x"))
        XCTAssertTrue(LAASearchInternalFilter.isInternalText("anything", displayKind: "monet_inbox"))
        XCTAssertTrue(LAASearchInternalFilter.isInternalText("anything", audience: "internal"))
        XCTAssertFalse(LAASearchInternalFilter.isInternalText("Request: デザイン案の確認メモ"))
        XCTAssertFalse(LAASearchInternalFilter.isInternalText("社長への通常の返答です"))
    }

    func testSnippetRemovesInternalLines() {
        let snippet = LAASearchNormalizer.snippet(in: "visible hit\nRESULT: done\nREQUEST: hidden", query: "visible")
        XCTAssertTrue(snippet.contains("visible"))
        XCTAssertFalse(snippet.contains("RESULT"))
    }

    func testDomainWireCodingSeparatesDriveAccounts() throws {
        XCTAssertEqual(LAASearchDomain.driveWorkspace.wireValue, "drive_workspace")
        XCTAssertEqual(LAASearchDomain.driveUltra.wireValue, "drive_ultra")
        let encoded = try JSONEncoder().encode(LAASearchDomain.driveUltra)
        XCTAssertEqual(String(data: encoded, encoding: .utf8), "\"drive_ultra\"")
        let decoded = try JSONDecoder().decode(LAASearchDomain.self, from: Data("\"drive_workspace\"".utf8))
        XCTAssertEqual(decoded, .driveWorkspace)
        XCTAssertNotEqual(LAASearchDomain.driveWorkspace, .driveUltra)
    }

    func testSearchPayloadDecodesBridgeEnvelope() throws {
        let json = """
        {"data":{"query":"検索","normalizedQuery":"検索","tookMs":4,"groups":[{"domain":"session","label":"Session","total":1,"items":[{"id":"session:s","domain":"session","title":"t","subtitle":"sub","snippet":"snip","ref":"S4","link":"laa://work/sessions/s","updatedAt":null,"localOnly":false,"restricted":false,"score":3.0}]}],"degradedDomains":["drive_ultra"],"alstroemeriaUrl":null}}
        """
        let envelope = try JSONDecoder().decode(LAASearchEnvelope.self, from: Data(json.utf8))
        XCTAssertEqual(envelope.data.groups.first?.items.first?.ref, "S4")
        XCTAssertEqual(envelope.data.degradedDomains, ["drive_ultra"])
    }

    func testSpotlightAttributesHideLocalOnlyBody() {
        let item = LAASearchResultItem(id: "doc:x", domain: .doc, title: "private", subtitle: "Memory/x.md", snippet: "secret", ref: nil, link: "laa://brain/x", updatedAt: nil, localOnly: true, restricted: false, score: 1)
        let attributes = LAASpotlightIndexer.searchableAttributes(for: item)
        XCTAssertEqual(attributes.title, "private")
        XCTAssertNil(attributes.contentDescription)
        XCTAssertNil(attributes.textContent)
    }

    func testSpotlightAttributesUseVisibleSnippetForSharedDocuments() {
        let item = LAASearchResultItem(id: "doc:x", domain: .doc, title: "shared", subtitle: "Memory/x.md", snippet: "summary", ref: nil, link: "laa://brain/x", updatedAt: nil, localOnly: false, restricted: false, score: 1)
        let attributes = LAASpotlightIndexer.searchableAttributes(for: item)
        XCTAssertEqual(attributes.contentDescription, "Memory/x.md\nsummary")
    }

    @MainActor
    func testRouterPresentsSearchAndStoresTaskTarget() {
        let router = LAASearchRouter()
        let fixture = LAABackgroundFixture(defaultsSuiteName: "LAASearchTests.router")
        var tabs: [LAATab] = []
        XCTAssertTrue(router.handle(url: URL(string: "laa://search?q=abc&domain=session")!, appState: fixture.state) { tabs.append($0) })
        XCTAssertTrue(router.isPresented)
        XCTAssertEqual(router.initialQuery, "abc")
        XCTAssertEqual(router.initialDomain, .session)
        XCTAssertTrue(router.handle(url: URL(string: "laa://work/tasks/task-1")!, appState: fixture.state) { tabs.append($0) })
        XCTAssertEqual(router.pendingTaskID, "task-1")
        XCTAssertEqual(tabs.last, .work)
        XCTAssertTrue(router.handle(url: URL(string: "laa://search/doc/bf_aHEvcmVhZG1lLm1k")!, appState: fixture.state) { tabs.append($0) })
        XCTAssertEqual(router.pendingHQDocID, "bf_aHEvcmVhZG1lLm1k")
        XCTAssertTrue(router.handle(url: URL(string: "laa://drive?account=ultra&id=d1&kind=file")!, appState: fixture.state) { tabs.append($0) })
        XCTAssertEqual(tabs.last, .source)
    }
}
#endif
