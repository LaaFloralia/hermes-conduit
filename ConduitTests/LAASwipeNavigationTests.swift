#if LAA_BUILD
import XCTest
#if canImport(UIKit)
import UIKit
#endif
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

    #if canImport(UIKit)
    @MainActor
    func testReadOnlyTranscriptTextViewDoesNotVetoEdgeBackSwipe() {
        let readOnly = UITextView(frame: CGRect(x: 16, y: 0, width: 400, height: 80))
        readOnly.isEditable = false
        readOnly.isSelectable = true
        readOnly.isScrollEnabled = false
        readOnly.text = "Assistant transcript message extending near the leading edge."
        XCTAssertFalse(
            LAASwipeNavigation.isInteractiveControl(readOnly),
            "Read-only transcript UITextView must never veto leading-edge back swipe"
        )

        readOnly.selectedRange = NSRange(location: 0, length: 9)
        XCTAssertTrue(
            LAASwipeNavigation.isInteractiveControl(readOnly),
            "Active text selection drag handles should remain protected"
        )

        let editable = UITextView(frame: CGRect(x: 16, y: 0, width: 400, height: 44))
        editable.isEditable = true
        XCTAssertTrue(
            LAASwipeNavigation.isInteractiveControl(editable),
            "Editable composer UITextView remains interactive"
        )

        // Read-only unselected UITextView pan recognizers (e.g. UITextRefinementPanGestureRecognizer)
        // must yield to BackPanGestureRecognizer / EdgeDelegate so leading-edge back swipes win.
        let nav = UINavigationController(rootViewController: UIViewController())
        nav.loadViewIfNeeded()
        let edgeDelegate = LAAInteractivePopEnabler.EdgeDelegate(navigationController: nav)
        let dummyPop = UIScreenEdgePanGestureRecognizer()
        let readOnlyUnselected = UITextView(frame: CGRect(x: 16, y: 0, width: 400, height: 80))
        readOnlyUnselected.isEditable = false
        let textPan = UIPanGestureRecognizer()
        readOnlyUnselected.addGestureRecognizer(textPan)
        XCTAssertTrue(
            edgeDelegate.gestureRecognizer(dummyPop, shouldBeRequiredToFailBy: textPan),
            "Read-only transcript UITextView pan recognizers must wait for leading-edge pop"
        )
        let editablePan = UIPanGestureRecognizer()
        editable.addGestureRecognizer(editablePan)
        XCTAssertFalse(
            edgeDelegate.gestureRecognizer(dummyPop, shouldBeRequiredToFailBy: editablePan),
            "Editable composer UITextView non-scroll pan recognizers stay untouched"
        )
    }

    @MainActor
    func testTrackStartPanGestureRecognizerUsesRecordedTouchDownCoordinate() {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 440, height: 956))
        let pan = LAAInteractivePopEnabler.BackPanGestureRecognizer()
        host.addGestureRecognizer(pan)

        pan.setInitialTouchLocationForTesting(CGPoint(x: 35, y: 400))
        XCTAssertEqual(pan.resolvedStartLocation(in: host), CGPoint(x: 35, y: 400))
        XCTAssertEqual(
            LAAEdgeSwipeNavigationLogic.edge(
                forStartX: pan.resolvedStartLocation(in: host).x,
                containerWidth: host.bounds.width
            ),
            .leading
        )

        pan.reset()
        XCTAssertNil(pan.initialTouchLocationInView)
    }

    @MainActor
    func testEdgeSwipeBackControllerGuardsOnlyWhenOnAttemptSetAndRestoresUnderlyingDelegate() {
        let root = UIViewController()
        let nav = UINavigationController(rootViewController: root)
        nav.loadViewIfNeeded()
        let baseDelegate = LAAInteractivePopEnabler.EdgeDelegate(navigationController: nav)
        nav.interactivePopGestureRecognizer?.delegate = baseDelegate
        let initialEdgePans = (nav.view.gestureRecognizers ?? []).filter { $0 is UIScreenEdgePanGestureRecognizer }.count

        let pushedA = UIViewController()
        let installerA = LAAEdgeSwipeBackController()
        pushedA.addChild(installerA)
        pushedA.view.addSubview(installerA.view)
        installerA.didMove(toParent: pushedA)

        nav.pushViewController(pushedA, animated: false)
        installerA.viewWillAppear(false)
        installerA.viewDidAppear(false)

        XCTAssertTrue(installerA.installed)
        XCTAssertTrue(nav.interactivePopGestureRecognizer?.delegate === installerA)
        let afterUnguardedEdgePans = (nav.view.gestureRecognizers ?? []).filter { $0 is UIScreenEdgePanGestureRecognizer }.count
        XCTAssertEqual(
            afterUnguardedEdgePans,
            initialEdgePans,
            "onAttempt == nil must not add a duplicate UIScreenEdgePanGestureRecognizer"
        )

        installerA.onAttempt = {}
        let afterGuardedEdgePans = (nav.view.gestureRecognizers ?? []).filter { $0 is UIScreenEdgePanGestureRecognizer }.count
        XCTAssertEqual(afterGuardedEdgePans, initialEdgePans + 1)

        installerA.onAttempt = nil
        XCTAssertEqual(
            (nav.view.gestureRecognizers ?? []).filter { $0 is UIScreenEdgePanGestureRecognizer }.count,
            initialEdgePans
        )

        // Pushing a second guarded controller over A must never form a delegate self-cycle.
        let pushedB = UIViewController()
        let installerB = LAAEdgeSwipeBackController()
        pushedB.addChild(installerB)
        pushedB.view.addSubview(installerB.view)
        installerB.didMove(toParent: pushedB)

        nav.pushViewController(pushedB, animated: false)
        installerB.viewWillAppear(false)
        installerB.viewDidAppear(false)
        installerA.viewDidDisappear(false)
        XCTAssertTrue(nav.interactivePopGestureRecognizer?.delegate === installerB)

        nav.popViewController(animated: false)
        installerB.viewDidDisappear(false)
        XCTAssertTrue(
            nav.interactivePopGestureRecognizer?.delegate === baseDelegate,
            "Unwrapping nested LAAEdgeSwipeBackController restores the base EdgeDelegate, never a stale controller"
        )

        installerA.viewWillAppear(false)
        installerA.viewDidAppear(false)
        XCTAssertTrue(nav.interactivePopGestureRecognizer?.delegate === installerA)

        nav.popViewController(animated: false)
        installerA.viewDidDisappear(false)
        XCTAssertTrue(nav.interactivePopGestureRecognizer?.delegate === baseDelegate)
    }
    #endif
}
#endif
