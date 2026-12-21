#if LAA_BUILD
import SwiftUI
import XCTest
@testable import Conduit

@MainActor
final class LAABridgeRecoveryTests: XCTestCase {
    private let saved = LAABridgeCredentials(baseURL: URL(string: "https://mac.test.ts.net:8445")!,
                                             deviceID: "fixture-device", token: "fixture-token")

    func testPairingDefaultComesFromTheBundleOnlyWhenConfigured() {
        let url = "https://bridge.fixture.ts.net:8445"
        XCTAssertEqual(LAABridgeEndpoint.bundledAddress(info: ["LAABridgeURL": url]), url)
        XCTAssertEqual(LAABridgeEndpoint.bundledAddress(info: [:]), "")
        XCTAssertEqual(LAABridgeEndpoint.bundledAddress(info: ["LAABridgeURL": 42]), "")
    }

    func testLockedKeychainCanRecoverTheExistingDeviceWithoutReenrollment() {
        var reads = 0
        let bridge = LAABridgeSession(readCredentials: {
            reads += 1
            if reads == 1 { throw LAABridgeError.keychain }
            return self.saved
        })
        XCTAssertEqual(bridge.status, .keychainError)
        XCTAssertNil(bridge.deviceID)

        bridge.retryReadingCredentialsIfNeeded()
        XCTAssertEqual(bridge.status, .paired)
        XCTAssertEqual(bridge.deviceID, saved.deviceID)
        XCTAssertEqual(bridge.revision, 1)

        bridge.retryReadingCredentialsIfNeeded()
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(bridge.revision, 1)
    }

    func testUnreadableAndMissingItemsRemainDistinctAndCanRecover() {
        var reads = 0
        let bridge = LAABridgeSession(readCredentials: {
            reads += 1
            if reads < 3 { throw LAABridgeError.keychain }
            if reads == 3 { return nil }
            return self.saved
        })
        bridge.retryReadingCredentialsIfNeeded()
        XCTAssertEqual(bridge.status, .keychainError)
        XCTAssertEqual(bridge.revision, 0)
        bridge.retryReadingCredentialsIfNeeded()
        XCTAssertEqual(bridge.status, .unpaired)
        XCTAssertEqual(bridge.revision, 1)
        bridge.retryReadingCredentialsIfNeeded()
        XCTAssertEqual(bridge.status, .paired)
        XCTAssertEqual(bridge.deviceID, saved.deviceID)
        XCTAssertEqual(bridge.revision, 2)
    }

    func testExplicitAuthenticationFailuresAreNeverClearedByLocalRetry() {
        for status in [LAABridgeSession.Status.revoked, .unauthorized, .paired] {
            var reads = 0
            let bridge = LAABridgeSession(statusForTesting: status, readCredentials: {
                reads += 1
                return self.saved
            })
            bridge.retryReadingCredentialsIfNeeded()
            XCTAssertEqual(bridge.status, status)
            XCTAssertEqual(bridge.revision, 0)
            XCTAssertEqual(reads, 0)
        }
    }

    func testTimeoutErrorRemainsDistinctFromUnreachableAndIsInterrupted() {
        XCTAssertNotEqual(LAABridgeError.timeout, LAABridgeError.networkUnreachable)
        XCTAssertTrue(LAABridgeError.timeout.isConnectionInterrupted)
        XCTAssertTrue(LAABridgeError.networkUnreachable.isConnectionInterrupted)
        XCTAssertNotEqual(LAABridgeError.timeout.japaneseText, LAABridgeError.networkUnreachable.japaneseText)
        XCTAssertTrue(LAABridgeError.timeout.japaneseText.contains("時間切れ"))
        XCTAssertFalse(LAABridgeError.timeout.japaneseText.contains("Tailscale"))

        if case .timeout = LAAWorkSubmissionFailure.classify(LAABridgeError.timeout) {
            // Expected distinct timeout classification.
        } else {
            XCTFail("Expected LAABridgeError.timeout to classify as .timeout")
        }
        if case .networkUnreachable = LAAWorkSubmissionFailure.classify(LAABridgeError.networkUnreachable) {
            // Expected unreachable classification.
        } else {
            XCTFail("Expected LAABridgeError.networkUnreachable to classify as .networkUnreachable")
        }
    }

    func testEventGapRecoveryPrefersServerCursorThenDetailsOldestSeqThenFallback() {
        let withCursor = LAABridgeHTTPError(
            status: 410,
            code: "event_history_gap",
            message: "gap",
            retryable: false,
            details: .object([
                "oldestSeq": .number(17),
                "headSeq": .number(34),
                "cursor": .string("eyJ2IjoxLCJzIjoic2VzXzEiLCJxIjozNCwidCI6MX0"),
            ]),
            requestId: "req_1",
            currentETag: nil
        )
        let recoveredCursor = LAAWorkSessionDetail.eventGapRecovery(from: withCursor, fallbackOldestSeq: 1)
        XCTAssertEqual(recoveredCursor.cursor, "eyJ2IjoxLCJzIjoic2VzXzEiLCJxIjozNCwidCI6MX0")
        XCTAssertNil(recoveredCursor.afterSeq)

        let withOldestOnly = LAABridgeHTTPError(
            status: 410,
            code: "event_history_gap",
            message: "gap",
            retryable: false,
            details: .object(["oldestSeq": .number(17)]),
            requestId: "req_2",
            currentETag: nil
        )
        let recoveredSeq = LAAWorkSessionDetail.eventGapRecovery(from: withOldestOnly, fallbackOldestSeq: 1)
        XCTAssertNil(recoveredSeq.cursor)
        XCTAssertEqual(recoveredSeq.afterSeq, 16)

        let withoutDetails = LAABridgeHTTPError(
            status: 410,
            code: "event_history_gap",
            message: "gap",
            retryable: false,
            details: nil,
            requestId: "req_3",
            currentETag: nil
        )
        let fallback = LAAWorkSessionDetail.eventGapRecovery(from: withoutDetails, fallbackOldestSeq: 22)
        XCTAssertNil(fallback.cursor)
        XCTAssertEqual(fallback.afterSeq, 21)
    }

    func testWorkSessionDetailObservationGatesOffTabAndCoveredChild() {
        XCTAssertTrue(LAAWorkSessionDetail.shouldObserve(
            transcriptVisible: true, scenePhase: .active, isOnScreen: true,
            desktop: false, tabActive: true, covered: false
        ))
        XCTAssertFalse(LAAWorkSessionDetail.shouldObserve(
            transcriptVisible: false, scenePhase: .active, isOnScreen: true,
            desktop: false, tabActive: true, covered: false
        ))
        // iPhone TabView keeps Work resident when switching tabs; observation must pause.
        XCTAssertFalse(LAAWorkSessionDetail.shouldObserve(
            transcriptVisible: true, scenePhase: .active, isOnScreen: true,
            desktop: false, tabActive: false, covered: false
        ))
        // Pushing a child subagent session covers the parent transcript; parent observation must pause.
        XCTAssertFalse(LAAWorkSessionDetail.shouldObserve(
            transcriptVisible: true, scenePhase: .active, isOnScreen: true,
            desktop: false, tabActive: true, covered: true
        ))
        XCTAssertFalse(LAAWorkSessionDetail.shouldObserve(
            transcriptVisible: true, scenePhase: .inactive, isOnScreen: true,
            desktop: false, tabActive: true, covered: false
        ))
        // Desktop side-by-side visible window still observes while unfocused, unless covered by a child.
        XCTAssertTrue(LAAWorkSessionDetail.shouldObserve(
            transcriptVisible: true, scenePhase: .inactive, isOnScreen: true,
            desktop: true, tabActive: true, covered: false
        ))
        XCTAssertFalse(LAAWorkSessionDetail.shouldObserve(
            transcriptVisible: true, scenePhase: .active, isOnScreen: true,
            desktop: true, tabActive: true, covered: true
        ))
    }

    func testWorkSessionDetailSheetsCoverObservation() {
        // Its own sheets (launcher, subagents, first prompt) cover the transcript
        // just like a pushed child, and so does the iPhone settings card.
        XCTAssertFalse(LAAWorkSessionDetail.isCovered(
            openedChildID: nil, behindSettingsCard: false,
            showingLauncher: false, showingChildren: false, showingInitialInstruction: false
        ))
        XCTAssertTrue(LAAWorkSessionDetail.isCovered(
            openedChildID: "ses_child", behindSettingsCard: false,
            showingLauncher: false, showingChildren: false, showingInitialInstruction: false
        ))
        XCTAssertTrue(LAAWorkSessionDetail.isCovered(
            openedChildID: nil, behindSettingsCard: true,
            showingLauncher: false, showingChildren: false, showingInitialInstruction: false
        ))
        XCTAssertTrue(LAAWorkSessionDetail.isCovered(
            openedChildID: nil, behindSettingsCard: false,
            showingLauncher: true, showingChildren: false, showingInitialInstruction: false
        ))
        XCTAssertTrue(LAAWorkSessionDetail.isCovered(
            openedChildID: nil, behindSettingsCard: false,
            showingLauncher: false, showingChildren: true, showingInitialInstruction: false
        ))
        XCTAssertTrue(LAAWorkSessionDetail.isCovered(
            openedChildID: nil, behindSettingsCard: false,
            showingLauncher: false, showingChildren: false, showingInitialInstruction: true
        ))
    }

    func testDecisionDetailSheetsAndSettingsCardCoverPolling() {
        XCTAssertFalse(LAADecisionDetailView.isCovered(
            behindSettingsCard: false, viewer: false, browser: false, drivePreview: false
        ))
        XCTAssertTrue(LAADecisionDetailView.isCovered(
            behindSettingsCard: true, viewer: false, browser: false, drivePreview: false
        ))
        XCTAssertTrue(LAADecisionDetailView.isCovered(
            behindSettingsCard: false, viewer: true, browser: false, drivePreview: false
        ))
        XCTAssertTrue(LAADecisionDetailView.isCovered(
            behindSettingsCard: false, viewer: false, browser: true, drivePreview: false
        ))
        XCTAssertTrue(LAADecisionDetailView.isCovered(
            behindSettingsCard: false, viewer: false, browser: false, drivePreview: true
        ))
    }

    func testWorkColabInlineBadgeRelaxesFixedWidthAtAccessibilitySizes() {
        XCTAssertTrue(LAAWorkColabInlineBadge.usesFixedHorizontalWidth(for: .large))
        XCTAssertTrue(LAAWorkColabInlineBadge.usesFixedHorizontalWidth(for: .xxxLarge))
        XCTAssertFalse(LAAWorkColabInlineBadge.usesFixedHorizontalWidth(for: .accessibility1))
        XCTAssertFalse(LAAWorkColabInlineBadge.usesFixedHorizontalWidth(for: .accessibility5))
    }
}
#endif
