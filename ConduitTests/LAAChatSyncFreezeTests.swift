#if LAA_BUILD
import XCTest
@testable import Conduit

@MainActor
final class LAAChatSyncFreezeTests: XCTestCase {
    private func makeIsolatedAppState() -> AppState {
        let suiteName = "com.laa.tests.sync-freeze.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return AppState(defaults: defaults, loadSavedConnection: false)
    }

    func testSynchronizingLeaseReleasesDeterministicallyToStaleIdleWhenConnected() {
        let appState = makeIsolatedAppState()
        appState.isConnected = true
        XCTAssertEqual(appState.turnState, .idle)

        let outer = appState.beginSynchronizingLease(reason: "test.outer")
        let inner = appState.beginSynchronizingLease(reason: "test.inner")
        XCTAssertEqual(appState.turnState, .synchronizing)

        // Ending inner lease while outer still holds keeps .synchronizing active.
        appState.endSynchronizingLease(inner)
        XCTAssertEqual(appState.turnState, .synchronizing)

        // Ending final lease without an explicit commit settles deterministically
        // to stale idle instead of latching "Macと会話を同期中…" forever.
        appState.endSynchronizingLease(outer)
        XCTAssertEqual(appState.turnState, .idle)
        XCTAssertTrue(appState.turnStateIsStale)
    }

    func testSynchronizingLeaseSettlesToReconnectingWhenDisconnectedWithConnection() {
        let appState = makeIsolatedAppState()
        appState.isConnected = false
        appState.showLogin = false
        appState.connection = HermesConnection(baseUrl: "https://example.invalid", ticket: "t")

        let lease = appState.beginSynchronizingLease(reason: "test.offline")
        XCTAssertEqual(appState.turnState, .synchronizing)

        appState.endSynchronizingLease(lease)
        XCTAssertEqual(appState.turnState, .reconnecting)
    }

    func testSynchronizingWatchdogSurfacesSlowRetryAndRecoversOnTimeout() async throws {
        let appState = makeIsolatedAppState()
        appState.isConnected = true
        appState.syncSlowRetryThresholdSeconds = 0.06
        appState.syncWatchdogTimeoutSeconds = 0.20

        let cached = ChatMessage(id: "cached-1", role: .assistant, content: "Cached reply stays visible", timestamp: "1")
        appState.messages = [cached]

        // Simulate a wedged .synchronizing state that never releases its lease.
        _ = appState.beginSynchronizingLease(reason: "test.wedged")
        XCTAssertEqual(appState.turnState, .synchronizing)
        XCTAssertFalse(appState.showsSlowSyncRetry)

        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(appState.turnState, .synchronizing)
        XCTAssertTrue(appState.showsSlowSyncRetry, "Slow sync should expose one-tap Retry before hard timeout")

        try await Task.sleep(for: .milliseconds(180))
        XCTAssertEqual(appState.turnState, .idle, "Watchdog must break wedged .synchronizing state")
        XCTAssertTrue(appState.turnStateIsStale)
        XCTAssertFalse(appState.showsSlowSyncRetry)
        XCTAssertTrue(appState.syncWatchdogTimedOut)
        XCTAssertTrue(appState.showsSyncRetryAction, "Retry action stays available after watchdog timeout")
        XCTAssertEqual(appState.messages.map(\.content), ["Cached reply stays visible"],
                       "Watchdog recovery must never blank cached transcript")
        XCTAssertNotNil(appState.errorMessage)
    }

    func testSynchronizingProgressResetsWatchdogDeadline() async throws {
        let appState = makeIsolatedAppState()
        appState.isConnected = true
        appState.syncSlowRetryThresholdSeconds = 0.08
        appState.syncWatchdogTimeoutSeconds = 0.22

        let lease = appState.beginSynchronizingLease(reason: "test.progressive")
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(appState.turnState, .synchronizing)
        // Live forward progress resets the hard timeout so a slow-but-live link is not killed.
        appState.noteSynchronizingProgress()
        try await Task.sleep(for: .milliseconds(140))
        XCTAssertEqual(appState.turnState, .synchronizing)

        appState.endSynchronizingLease(lease)
        XCTAssertEqual(appState.turnState, .idle)
    }

    func testDismissingEmployeePreviewClearsSynchronizingHandoff() {
        let appState = makeIsolatedAppState()
        appState.isConnected = true
        let lease = appState.beginSynchronizingLease(reason: "test.employee-handoff")
        XCTAssertEqual(appState.turnState, .synchronizing)
        appState.laaDismissEmployeeChatPreview()
        appState.endSynchronizingLease(lease)
        XCTAssertEqual(appState.turnState, .idle)
        XCTAssertNil(appState.laaOpeningEmployeeChat)
    }

    func testLAACompactSyncStepTimeoutIsBoundedBelowUpstreamDefault() {
        XCTAssertLessThan(AppState.laaCompactSyncStepTimeout, HermesClient.requestTimeout)
        XCTAssertLessThan(AppState.laaLegacyResumeStepTimeout, HermesClient.legacyResumeTimeout)
    }
}
#endif
