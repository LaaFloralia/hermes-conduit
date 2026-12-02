#if LAA_BUILD
import XCTest
@testable import Conduit

final class LAASwipeNavigationTests: XCTestCase {
    func testEdgeDetectionMatchesScreenEdgesAndIgnoresMidScreen() {
        let width: CGFloat = 393
        XCTAssertEqual(LAAEdgeSwipeNavigationLogic.edge(forStartX: 0, containerWidth: width), .leading)
        XCTAssertEqual(LAAEdgeSwipeNavigationLogic.edge(forStartX: 44, containerWidth: width), .leading)
        XCTAssertNil(LAAEdgeSwipeNavigationLogic.edge(forStartX: 45, containerWidth: width))
        XCTAssertNil(LAAEdgeSwipeNavigationLogic.edge(forStartX: 196, containerWidth: width))
        XCTAssertNil(LAAEdgeSwipeNavigationLogic.edge(forStartX: width - 45, containerWidth: width))
        XCTAssertEqual(LAAEdgeSwipeNavigationLogic.edge(forStartX: width - 44, containerWidth: width), .trailing)
        XCTAssertEqual(LAAEdgeSwipeNavigationLogic.edge(forStartX: width, containerWidth: width), .trailing)
        XCTAssertNil(LAAEdgeSwipeNavigationLogic.edge(forStartX: 10, containerWidth: 0))
    }

    func testWorkSubTabEdgeSwipesStepWithinTabAndClampAtEnds() {
        let sections = LAAWorkHub.Section.allCases
        XCTAssertEqual(sections, [.projects, .sessions, .decisions, .tasks])

        // Right-edge leftward swipe: Projects -> Sessions -> Decisions -> Tasks
        XCTAssertEqual(
            LAAEdgeSwipeNavigationLogic.resolve(
                edge: .trailing, translationX: -64, translationY: 0, velocityX: -120,
                stackDepth: 1, current: .projects, items: sections
            ),
            .select(.sessions)
        )
        XCTAssertEqual(
            LAAEdgeSwipeNavigationLogic.resolve(
                edge: .trailing, translationX: -30, translationY: 0, velocityX: -360,
                stackDepth: 1, current: .sessions, items: sections
            ),
            .select(.decisions)
        )
        XCTAssertNil(
            LAAEdgeSwipeNavigationLogic.resolve(
                edge: .trailing, translationX: -80, translationY: 0, velocityX: -400,
                stackDepth: 1, current: .tasks, items: sections
            )
        )

        // Left-edge rightward swipe at root: Sessions -> Projects; Projects clamps to nil
        XCTAssertEqual(
            LAAEdgeSwipeNavigationLogic.resolve(
                edge: .leading, translationX: 64, translationY: 0, velocityX: 120,
                stackDepth: 1, current: .sessions, items: sections
            ),
            .select(.projects)
        )
        XCTAssertNil(
            LAAEdgeSwipeNavigationLogic.resolve(
                edge: .leading, translationX: 80, translationY: 0, velocityX: 400,
                stackDepth: 1, current: .projects, items: sections
            )
        )
    }

    func testPushedDetailScreenPopsOnLeadingEdgeAndNeverSwitchesSubTabs() {
        let sections = LAAWorkHub.Section.allCases

        // Inside a pushed Session chat (stackDepth == 2): left-edge rightward swipe pops to Session list
        XCTAssertEqual(
            LAAEdgeSwipeNavigationLogic.resolve(
                edge: .leading, translationX: 64, translationY: 0, velocityX: 200,
                stackDepth: 2, current: .sessions, items: sections
            ),
            .pop
        )
        // Right-edge swipe inside a pushed screen NEVER switches sub-tabs
        XCTAssertNil(
            LAAEdgeSwipeNavigationLogic.resolve(
                edge: .trailing, translationX: -80, translationY: 0, velocityX: -500,
                stackDepth: 2, current: .sessions, items: sections
            )
        )
    }

    func testShouldCommitRejectsVerticalDominanceAndWrongDirection() {
        XCTAssertTrue(LAAEdgeSwipeNavigationLogic.shouldCommit(edge: .leading, translationX: 44, translationY: 0, velocityX: 0))
        XCTAssertTrue(LAAEdgeSwipeNavigationLogic.shouldCommit(edge: .trailing, translationX: -44, translationY: 0, velocityX: 0))
        XCTAssertTrue(LAAEdgeSwipeNavigationLogic.shouldCommit(edge: .leading, translationX: 18, translationY: 0, velocityX: 300))
        XCTAssertTrue(LAAEdgeSwipeNavigationLogic.shouldCommit(edge: .trailing, translationX: -18, translationY: 0, velocityX: -300))

        // Outward direction from edge is rejected
        XCTAssertFalse(LAAEdgeSwipeNavigationLogic.shouldCommit(edge: .leading, translationX: -80, translationY: 0, velocityX: -500))
        XCTAssertFalse(LAAEdgeSwipeNavigationLogic.shouldCommit(edge: .trailing, translationX: 80, translationY: 0, velocityX: 500))

        // Vertical dominance rejected
        XCTAssertFalse(LAAEdgeSwipeNavigationLogic.shouldCommit(edge: .leading, translationX: 60, translationY: 45, velocityX: 500))
        XCTAssertFalse(LAAEdgeSwipeNavigationLogic.shouldCommit(edge: .trailing, translationX: -60, translationY: -45, velocityX: -500))

        // Below both distance and velocity thresholds
        XCTAssertFalse(LAAEdgeSwipeNavigationLogic.shouldCommit(edge: .leading, translationX: 43, translationY: 0, velocityX: 299))
        XCTAssertFalse(LAAEdgeSwipeNavigationLogic.shouldCommit(edge: .trailing, translationX: -43, translationY: 0, velocityX: -299))
    }
}
#endif
