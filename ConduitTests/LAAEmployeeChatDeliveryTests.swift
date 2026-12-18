#if LAA_BUILD
import Foundation
import XCTest
@testable import Conduit

/// Acceptance coverage for direct employee Chat delivery:
/// isolated Ada (laa-cto) direct Chat delivery, strict session/profile scoping of
/// live failures, withheld replies, clearing stuck Sending checks, switching
/// employee while connecting without cross-chat leakage, and streaming-to-settled
/// deduplication.
@MainActor
final class LAAEmployeeChatDeliveryTests: XCTestCase {

    private func makeState(_ suffix: String) -> AppState {
        let defaults = makeScratchDefaults("LAAEmployeeChatDeliveryTests-\(suffix)")
        return AppState(
            defaults: defaults,
            loadSavedConnection: false,
            sessionPresentationCache: SessionPresentationCache(defaults: defaults)
        )
    }

    func testAdaLiveMessageErrorShowsWhenConnectedAndNeverLeaksAcrossEmployees() {
        let state = makeState("scope")
        state.isConnected = true
        state.setTurnStateForTesting(.idle)
        state.setActiveProfileForTesting("laa-cto")
        state.activeSessionId = "ada-session-1"
        state.sessions = [
            SessionSummary(
                id: "ada-session-1",
                alternateIds: ["20261213_000000_fixture"],
                title: "Ada",
                model: "gemini-4-hydrogen",
                updatedLabel: "now",
                profile: "laa-cto",
                source: .chat,
                isActive: true,
                isArchived: false,
                lineageRootId: nil
            )
        ]

        // Simulate a pending send check on Ada and one on an unrelated session.
        state.laaAppendComposerSendCheckForTesting(sessionID: "ada-session-1")
        state.laaAppendComposerSendCheckForTesting(sessionID: "iris-session-1")
        XCTAssertTrue(state.composerSendIsChecking)

        // Deliver explicit model_not_found error while composer remains enabled after setRunning(false).
        let failureText = "そのモデルは今使えません。\n理由：laa-agy offers gemini-4-hydrogen, not 'gpt-6.3-astra'"
        state.laaApplyStreamEventForTesting(.messageError(sessionId: "20261213_000000_fixture", message: failureText))

        XCTAssertEqual(state.turnState, .idle, "Error must exit running state")
        XCTAssertTrue(state.composerIsEnabled, "Connected chat keeps composer enabled after turn failure")
        XCTAssertFalse(state.composerSendIsChecking, "Matching Sending check must be cleared on messageError")
        XCTAssertEqual(state.composerSendChecks.map(\.sessionID), ["iris-session-1"],
                       "Unrelated session send check must remain untouched")
        XCTAssertEqual(state.laaActiveTurnFailure, failureText,
                       "Inline banner must surface live error even when ComposerBar is enabled")

        // Switching to Iris must never display Ada's failure banner.
        state.setActiveProfileForTesting("laa-design")
        state.activeSessionId = "iris-session-1"
        XCTAssertNil(state.laaActiveTurnFailure)

        // Switching back to Ada's same session shows it until dismissed; another Ada session does not.
        state.setActiveProfileForTesting("laa-cto")
        state.activeSessionId = "ada-other"
        XCTAssertNil(state.laaActiveTurnFailure)

        state.activeSessionId = "ada-session-1"
        XCTAssertEqual(state.laaActiveTurnFailure, failureText)

        // When composer is locked (disconnected), ComposerBar renders shownErrorMessage; avoid duplicating banner.
        state.setTurnStateForTesting(.reconnecting)
        XCTAssertNil(state.laaActiveTurnFailure)
        state.setTurnStateForTesting(.idle)
        XCTAssertEqual(state.laaActiveTurnFailure, failureText)

        // Dismiss clears both the banner and matching errorMessage.
        state.laaClearTurnFailure()
        XCTAssertNil(state.laaActiveTurnFailure)
        XCTAssertNil(state.errorMessage)
    }

    func testUnrelatedSessionErrorAndReplyAreIgnoredForActiveAdaChat() {
        let state = makeState("isolation")
        state.isConnected = true
        state.setTurnStateForTesting(.idle)
        state.setActiveProfileForTesting("laa-cto")
        state.activeSessionId = "ada-session-1"

        state.laaApplyStreamEventForTesting(.messageError(sessionId: "iris-session-9", message: "Iris error"))
        XCTAssertNil(state.laaActiveTurnFailure)
        XCTAssertNil(state.errorMessage)

        state.laaApplyStreamEventForTesting(.messageComplete(
            sessionId: "all-staff-session",
            messageId: "m-other",
            content: "Wrong chat reply",
            reasoning: nil,
            alreadyShown: false
        ))
        state.laaFinalizePendingStreamingCompletionForTesting()
        XCTAssertTrue(state.messages.isEmpty, "Events from another session must not cross into Ada's transcript")
    }

    func testWithheldReplySurfacesExplicitlyAndClearsOnNextReply() throws {
        let state = makeState("withheld")
        state.isConnected = true
        state.setTurnStateForTesting(.idle)
        state.setActiveProfileForTesting("laa-cto")
        state.activeSessionId = "ada-session-1"

        let parsed = StreamEventParser.parse(params: AnyCodable.from([
            "type": "message.complete",
            "session_id": "ada-session-1",
            "payload": [
                "status": "error",
                "recoverable": false,
                "error_surface": ["layer": "runtime", "code": "owner_reply_withheld", "retryable": false],
            ],
        ]))
        let event = try XCTUnwrap(parsed)
        state.laaApplyStreamEventForTesting(event)

        let expected = ChatRuntimeFailure(.replyWithheld).localizedDescription
        XCTAssertEqual(state.laaActiveTurnFailure, expected)
        XCTAssertEqual(state.turnState, .idle)

        // Starting the next turn clears the previous failure banner.
        state.laaApplyStreamEventForTesting(.messageStart(sessionId: "ada-session-1"))
        XCTAssertNil(state.laaActiveTurnFailure)
    }

    func testSwitchingEmployeeWhileConnectingCancelsAdaAndPreservesDraft() async {
        let state = makeState("switch")
        let dashboard = state.activeDashboardID ?? UUID()
        let adaWorkspace = WidgetWorkspaceID(dashboardID: dashboard, profile: "laa-cto")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }

        state.laaSetOpeningEmployeeChatForTesting("laa-cto")
        state.laaEmployeeChatPreview.begin(workspace: adaWorkspace, directory: directory, preferredSessionID: "ada-s1")
        let draftKey = ComposerDraftKey(profile: "laa-cto", sessionID: "ada-s1", dashboardID: dashboard)
        state.composerDraftStore.save(ComposerDraft(text: "Adaへの下書き", attachments: []), for: draftKey)

        // Queue send once while Ada is opening.
        let queuedFirst = state.laaQueueEmployeeOpeningSend("Adaへの下書き", draftKey: draftKey)
        XCTAssertTrue(queuedFirst)
        // A second identical queue attempt must not duplicate the queued send.
        let queuedSecond = state.laaQueueEmployeeOpeningSend("Adaへの下書き", draftKey: draftKey)
        XCTAssertFalse(queuedSecond)

        // Dismiss/switch away from Ada's opening preview: queued send restores back to Ada's draft.
        state.laaRecordTurnFailure("Ada一時失敗", sessionIDs: ["ada-s1"], profile: "laa-cto", dashboardID: dashboard)
        state.laaDismissEmployeeChatPreview()

        XCTAssertNil(state.laaOpeningEmployeeChat)
        XCTAssertNil(state.laaEmployeeChatPreview.workspace)
        XCTAssertNil(state.laaEmployeeChatPreview.queuedSend)
        XCTAssertEqual(state.composerDraftStore.draft(for: draftKey).text, "Adaへの下書き",
                       "Switching away before admit must restore Ada's draft without sending")
        XCTAssertNil(state.laaTurnFailure, "Dismissing the opening employee workspace clears its stale failure")
    }

    func testStreamingCompletionFinalizesWithoutDuplicateRow() {
        let state = makeState("stream-dedup")
        state.isConnected = true
        state.setTurnStateForTesting(.idle)
        state.setActiveProfileForTesting("laa-cto")
        state.activeSessionId = "ada-session-1"

        let full = "結論です。\n\n- 要点A\n- 要点B"
        state.laaApplyStreamEventForTesting(.messageStart(sessionId: "ada-session-1"))
        state.laaApplyStreamEventForTesting(.messageDelta(sessionId: "ada-session-1", text: "結論です。"))
        state.laaApplyStreamEventForTesting(.messageComplete(
            sessionId: "ada-session-1",
            messageId: "srv-msg-1",
            content: full,
            reasoning: nil,
            alreadyShown: false
        ))
        state.laaFinalizePendingStreamingCompletionForTesting()
        // Re-delivering the identical completion ID/content must not append a twin row.
        state.laaApplyStreamEventForTesting(.messageComplete(
            sessionId: "ada-session-1",
            messageId: "srv-msg-1",
            content: full,
            reasoning: nil,
            alreadyShown: false
        ))
        state.laaFinalizePendingStreamingCompletionForTesting()

        let assistantRows = state.messages.filter { $0.role == .assistant }
        XCTAssertEqual(assistantRows.count, 1)
        XCTAssertEqual(assistantRows.first?.content, full)
        XCTAssertTrue(state.messages.filter { $0.role == .partial }.isEmpty)
        if let row = assistantRows.first, case .card(let model) = LAAChatDigest.presentation(for: row) {
            XCTAssertEqual(model.kind, .reply)
            XCTAssertEqual(model.rawMarkdown, full)
        } else {
            XCTFail("Expected settled structured reply to render as expandable reply card")
        }
    }

    func testDisconnectAfterSubmitClearsSendingAndAvoidsPermanentStuckState() {
        let state = makeState("disconnect")
        state.isConnected = true
        state.setTurnStateForTesting(.idle)
        state.setActiveProfileForTesting("laa-cto")
        state.activeSessionId = "ada-session-1"
        state.laaAppendComposerSendCheckForTesting(sessionID: "ada-session-1")
        XCTAssertTrue(state.composerSendIsChecking)

        // Transport drops while checking: Sending indicator must immediately release and never stick.
        state.handleDisconnectForTesting()
        XCTAssertFalse(state.isConnected)
        XCTAssertFalse(state.composerSendIsChecking)
        XCTAssertNil(state.laaActiveTurnFailure, "Disconnected state uses ComposerBar rather than duplicate banner")
    }
}
#endif
