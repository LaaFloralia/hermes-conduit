#if LAA_BUILD
import XCTest
@testable import Conduit

final class LAASwipeNavigationTests: XCTestCase {
    func testAdjacentTabClampsAtEndsAndMovesInDestinationOrder() {
        let tabs = LAATab.destinations
        XCTAssertEqual(tabs, [.chats, .work, .today, .brain, .studio])

        XCTAssertNil(LAATabSwipeLogic.adjacentTab(from: .chats, direction: -1))
        XCTAssertEqual(LAATabSwipeLogic.adjacentTab(from: .chats, direction: 1), .work)
        XCTAssertEqual(LAATabSwipeLogic.adjacentTab(from: .work, direction: 1), .today)
        XCTAssertEqual(LAATabSwipeLogic.adjacentTab(from: .work, direction: -1), .chats)
        XCTAssertEqual(LAATabSwipeLogic.adjacentTab(from: .today, direction: 1), .brain)
        XCTAssertEqual(LAATabSwipeLogic.adjacentTab(from: .brain, direction: 1), .studio)
        XCTAssertNil(LAATabSwipeLogic.adjacentTab(from: .studio, direction: 1))
        XCTAssertEqual(LAATabSwipeLogic.adjacentTab(from: .studio, direction: -1), .brain)

        XCTAssertNil(LAATabSwipeLogic.adjacentTab(from: .chats, direction: 0))
        XCTAssertNil(LAATabSwipeLogic.adjacentTab(from: .chats, direction: 2))
        XCTAssertNil(LAATabSwipeLogic.adjacentTab(from: .usage, direction: 1))
    }

    func testShouldCommitRequiresHorizontalDominanceAndDistanceOrVelocity() {
        // Left swipe -> +1 (next tab)
        XCTAssertEqual(LAATabSwipeLogic.shouldCommit(translationX: -56, translationY: 0, velocityX: 0), 1)
        XCTAssertEqual(LAATabSwipeLogic.shouldCommit(translationX: -80, translationY: 20, velocityX: -100), 1)
        XCTAssertEqual(LAATabSwipeLogic.shouldCommit(translationX: -24, translationY: 0, velocityX: -380), 1)

        // Right swipe -> -1 (previous tab / pop)
        XCTAssertEqual(LAATabSwipeLogic.shouldCommit(translationX: 56, translationY: 0, velocityX: 0), -1)
        XCTAssertEqual(LAATabSwipeLogic.shouldCommit(translationX: 80, translationY: -20, velocityX: 100), -1)
        XCTAssertEqual(LAATabSwipeLogic.shouldCommit(translationX: 24, translationY: 0, velocityX: 380), -1)

        // Vertical dominance rejected even with large horizontal travel
        XCTAssertNil(LAATabSwipeLogic.shouldCommit(translationX: -60, translationY: 45, velocityX: -500))
        XCTAssertNil(LAATabSwipeLogic.shouldCommit(translationX: 60, translationY: -40, velocityX: 500))

        // Below both distance and velocity thresholds
        XCTAssertNil(LAATabSwipeLogic.shouldCommit(translationX: -55, translationY: 0, velocityX: -379))
        XCTAssertNil(LAATabSwipeLogic.shouldCommit(translationX: 55, translationY: 0, velocityX: 379))

        // Opposing flick direction below distance threshold does not trigger
        XCTAssertNil(LAATabSwipeLogic.shouldCommit(translationX: 20, translationY: 0, velocityX: -500))
    }
}
#endif
