#if LAA_BUILD
import XCTest
@testable import Conduit

/// New Session closes itself after a confirmed start (owner, 2026-12-10).
final class LAAWorkLauncherClosingTests: XCTestCase {
    func testConfirmedStartClosesAtOnceAndOnlyOnce() {
        var closing = LAAWorkLauncherClosing()
        XCTAssertTrue(closing.requestClose())
        XCTAssertFalse(closing.requestClose())
        XCTAssertFalse(closing.editorDismissed())
    }

    func testStartFromFullEditorWaitsForEditorToFinishClosing() {
        var closing = LAAWorkLauncherClosing()
        closing.editorOpened()
        XCTAssertFalse(closing.requestClose(), "Closing mid-transition is dropped by UIKit")
        XCTAssertTrue(closing.waitingForEditor)
        XCTAssertTrue(closing.editorDismissed())
        XCTAssertTrue(closing.closed)
        XCTAssertFalse(closing.requestClose())
    }

    func testEditorClosedWithoutStartDoesNotCloseLauncher() {
        var closing = LAAWorkLauncherClosing()
        closing.editorOpened()
        XCTAssertFalse(closing.editorDismissed())
        XCTAssertFalse(closing.closed)
        XCTAssertTrue(closing.requestClose())
    }

    func testStartTitleFollowsPhase() {
        XCTAssertEqual(LAAWorkLaunchStartBar.title(for: nil), "開始")
        XCTAssertEqual(LAAWorkLaunchStartBar.title(for: .submitting), "開始しています…")
        XCTAssertEqual(LAAWorkLaunchStartBar.title(for: .reconciling), "Macの記録を確認しています…")
    }
}
#endif
