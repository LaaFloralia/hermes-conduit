#if LAA_BUILD
import XCTest
@testable import Conduit

final class LAAJudgmentAutoRecommendTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "LAAJudgmentAutoRecommendTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        super.tearDown()
    }

    func testLocalPersistenceDefaultsOffAndRoundTrips() {
        XCTAssertFalse(LAAJudgmentAutoRecommendPersistence.load(from: defaults))
        LAAJudgmentAutoRecommendPersistence.save(true, to: defaults)
        XCTAssertTrue(LAAJudgmentAutoRecommendPersistence.load(from: defaults))
        LAAJudgmentAutoRecommendPersistence.save(false, to: defaults)
        XCTAssertFalse(LAAJudgmentAutoRecommendPersistence.load(from: defaults))
    }

    func testDecodesGetAndPutResponses() throws {
        let get = try JSONDecoder().decode(
            LAAJudgmentAutoRecommendState.self,
            from: Data(#"{"enabled":true,"updatedAt":"2026-12-19T04:00:00.000Z"}"#.utf8))
        XCTAssertTrue(get.enabled)
        XCTAssertEqual(get.updatedAt, "2026-12-19T04:00:00.000Z")
        XCTAssertNil(get.answered)

        let put = try JSONDecoder().decode(
            LAAJudgmentAutoRecommendState.self,
            from: Data(#"{"enabled":false,"updatedAt":"2026-12-19T04:01:00.000Z","answered":["dec_0000000000000001"]}"#.utf8))
        XCTAssertFalse(put.enabled)
        XCTAssertEqual(put.answered, ["dec_0000000000000001"])
    }

    func testCopyStatesTheExcludedOwnerClasses() {
        let footer = LAAJudgmentAutoRecommendCopy.footer
        for term in ["物理操作", "本人認証", "売買開始", "最終採用", "支払", "公開", "削除", "法務"] {
            XCTAssertTrue(footer.contains(term), "footer must name \(term)")
        }
        XCTAssertEqual(LAAJudgmentAutoRecommendCopy.toggleIdentifier, "laa.chats.autoRecommend.toggle")
    }
}
#endif
