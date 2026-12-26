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

    // MARK: - A message across a cancelled reconnect (2026-12-23)

    @MainActor
    private final class DeliveryRecorder {
        var retries: [@MainActor () async -> Void] = []
        var mints = 0
        var prompts: [String] = []
        var turnIDs: [UUID?] = []
        var opened: [String] = []
    }

    /// One disconnected chat, All Staff's or an employee's own, whose first
    /// ticket is cancelled and whose later ones connect.
    private struct DeliveryFixture {
        let state: AppState
        let recorder: DeliveryRecorder
        let dashboard: SavedDashboard
        let draftFile: URL
        let key: ComposerDraftKey
    }

    private func makeDeliveryFixture(
        profile: String,
        sessionID: String,
        directory: URL,
        advertisesClientTurnID: Bool = true,
        answer: @escaping @MainActor () throws -> PromptSubmissionOutcome
    ) -> DeliveryFixture {
        let recorder = DeliveryRecorder()
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://delivery.invalid")
        let row = SessionSummary(id: sessionID, alternateIds: [], title: "Fixture", model: "Fixture",
                                 updatedLabel: "now", profile: profile, source: .chat, isActive: true,
                                 isArchived: false, lineageRootId: nil)
        var operations = ChatResumeLifecycleOperations()
        operations.mintTicket = { _ in
            recorder.mints += 1
            if recorder.mints == 1 { throw CancellationError() }
            return "ticket-\(recorder.mints)"
        }
        operations.connectClient = { client in
            // A modern gateway advertises `client_turn_id`, so a message
            // queued while reconnecting may be replayed idempotently.
            client.setClientTurnIDCapabilityForTesting(advertisesClientTurnID)
        }
        operations.loadCatalog = { _, _ in [row] }
        operations.loadProfiles = {}
        operations.loadBotRoster = {}
        operations.refreshContext = { _, _ in }
        operations.verifyTransportHealth = { _ in }
        operations.openSession = { _, id, _ in
            recorder.opened.append(id)
            return SessionResumeResult(sessionId: id, storedSessionId: sessionID, messages: [],
                                       snapshot: SessionRuntimeSnapshot(object: ["running": .bool(false)]))
        }
        operations.persistedTranscript = { _, _, _ in
            .payload([
                "messages": [["id": "100", "role": "assistant", "content": "Earlier", "timestamp": "1"]],
                "pagination": ["limit": 120, "offset": 0, "order": "latest", "returned": 1]
            ])
        }
        operations.probeActiveSessions = { _ in
            [LiveSessionStatus(runtimeSessionId: sessionID, storedSessionId: sessionID, status: "idle")]
        }
        operations.sendPrompt = { _, _, text in
            recorder.prompts.append(text)
            recorder.turnIDs.append(LAAChatTurnIdentity.pendingID)
            return try answer()
        }
        let defaults = makeScratchDefaults("LAAEmployeeChatDeliveryTests-reconnect-\(profile)")
        let draftFile = directory.appendingPathComponent("drafts.json")
        let state = AppState(
            defaults: defaults,
            loadSavedConnection: false,
            dashboardRegistry: .init(activeDashboardID: dashboard.id, dashboards: [dashboard]),
            reconnectScheduler: { _, operation in
                recorder.retries.append(operation)
                return {}
            },
            chatResumeLifecycleOperations: operations,
            sessionPresentationCache: SessionPresentationCache(defaults: defaults),
            offlineChatCache: OfflineChatCacheStore(directory: directory.appendingPathComponent("cache")),
            composerDraftStore: ComposerDraftStore(fileURL: draftFile)
        )
        state.deviceConditionsChanged(.init(pathSatisfied: true))
        state.deviceConditions = { DeviceConditions() }
        state.gatewayReadinessProbe = nil
        state.showLogin = false
        state.setActiveProfileForTesting(profile)
        state.profiles = [profile]
        state.sessions = [row]
        state.connection = HermesConnection(baseUrl: dashboard.normalizedURL, ticket: "old-ticket")
        state.activeSessionId = sessionID
        return DeliveryFixture(
            state: state, recorder: recorder, dashboard: dashboard, draftFile: draftFile,
            key: ComposerDraftKey(profile: profile, sessionID: sessionID, dashboardID: dashboard.id)
        )
    }

    /// Runs `body` for All Staff (Monet's chat with the group's session)
    /// and for one employee's own chat.
    private func forAllStaffAndEmployee(
        advertisesClientTurnID: Bool = true,
        answer: @escaping @MainActor () throws -> PromptSubmissionOutcome,
        _ body: @MainActor (DeliveryFixture) async throws -> Void
    ) async throws {
        let groups = LAAGroupsStore.shared
        let priorDashboardID = groups.dashboardID
        let cacheKey = "laa.groups.listing.v1"
        let priorCache = UserDefaults.standard.object(forKey: cacheKey)
        defer {
            UserDefaults.standard.set(priorCache, forKey: cacheKey)
            groups.restore(dashboardID: priorDashboardID ?? UUID())
        }
        for (profile, sessionID, isAllStaff) in [
            (LAAGroup.monet, "all-staff-stored", true),
            ("laa-cto", "ada-stored", false),
        ] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let fixture = makeDeliveryFixture(profile: profile, sessionID: sessionID, directory: directory,
                                              advertisesClientTurnID: advertisesClientTurnID, answer: answer)
            defer {
                fixture.state.client?.disconnect()
                KeychainHelper.clearConnection(dashboardID: fixture.dashboard.id)
                try? FileManager.default.removeItem(at: directory)
            }
            let allStaff = LAAGroup(id: LAAGroup.allStaffID, kind: .allStaff, name: "All Staff",
                                    members: [LAAGroup.monet, "laa-cto"], main: LAAGroup.monet, context: "",
                                    sessionID: "all-staff-stored")
            groups.adopt(LAAGroupsListing(groups: [allStaff], direct: [:]), dashboardID: fixture.dashboard.id)
            XCTAssertEqual(fixture.state.laaActiveGroup != nil, isAllStaff)
            try await body(fixture)
        }
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        struct TimedOut: Error {}
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out: \(what)")
        throw TimedOut()
    }

    func testADraftOutlivesACancelledReconnectAndItsMessageGoesOnce() async throws {
        try await forAllStaffAndEmployee(answer: { .accepted }) { fixture in
            let state = fixture.state, recorder = fixture.recorder
            let draft = ComposerDraft(text: "fixture request", attachments: [])
            XCTAssertTrue(state.composerDraftStore.save(draft, for: fixture.key))
            state.laaAppendComposerSendCheckForTesting(sessionID: fixture.key.sessionID)

            await state.reconnectForRetry(purpose: .preserveCurrent)

            XCTAssertFalse(state.isConnecting)
            XCTAssertEqual(recorder.retries.count, 1, "The cancelled ticket is asked for again")
            XCTAssertTrue(state.composerSendChecks.isEmpty, "No check stays on Sending over a reconnect")
            XCTAssertTrue(state.composerWaitsForChat, "The chat still takes a message")
            XCTAssertEqual(state.durableComposerDraftKeyOnScreen, fixture.key)
            XCTAssertEqual(state.composerDraftStore.draft(for: fixture.key), draft)
            XCTAssertEqual(ComposerDraftStore(fileURL: fixture.draftFile).draft(for: fixture.key), draft)

            // Sent while reconnecting: it waits, on disk, and nothing goes.
            XCTAssertTrue(state.sendWhenConnected(draft.text, replyReference: nil, draftKey: fixture.key, composerDraft: draft))
            XCTAssertEqual(state.pendingComposerSendOnScreen?.draftText, draft.text)
            XCTAssertEqual(state.pendingComposerSendFiles(dashboardID: fixture.dashboard.id).map(\.draftText), [draft.text])
            XCTAssertTrue(recorder.prompts.isEmpty)

            // The retry connects: the message goes by itself.
            await recorder.retries.last?()
            XCTAssertTrue(state.isConnected)
            try await waitUntil("the waiting message goes") { !recorder.prompts.isEmpty }
            try await waitUntil("its reservation ends") { state.composerDraftStore.submissions.isEmpty }
            XCTAssertNil(state.pendingComposerSend)
            XCTAssertTrue(state.pendingComposerSendFiles(dashboardID: fixture.dashboard.id).isEmpty)
            XCTAssertTrue(state.composerDraftStore.draft(for: fixture.key).isEmpty)

            // Another drop and reconnect has nothing left to send.
            state.handleDisconnectForTesting()
            await recorder.retries.last?()
            XCTAssertTrue(state.isConnected)
            state.settlePendingComposerSend()
            state.restorePendingSendsLeftBehind(dashboardID: fixture.dashboard.id)
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertEqual(recorder.prompts.count, 1)
            XCTAssertTrue(recorder.prompts.first?.hasSuffix(draft.text) == true)
            XCTAssertTrue(state.composerRestoreRequests.isEmpty)
        }
    }

    /// Hermes may have taken a message whose answer was lost: it is kept for
    /// the owner to look at, and no reconnect sends it again.
    func testAMessageWhoseAnswerWasLostIsKeptAndNeverSentAgain() async throws {
        try await forAllStaffAndEmployee(answer: { throw HermesError.timeout("prompt.submit") }) { fixture in
            let state = fixture.state, recorder = fixture.recorder
            let draft = ComposerDraft(text: "fixture request", attachments: [])
            await state.reconnectForRetry(purpose: .preserveCurrent)
            XCTAssertTrue(state.sendWhenConnected(draft.text, replyReference: nil, draftKey: fixture.key, composerDraft: draft))
            await recorder.retries.last?()
            try await waitUntil("the lost answer is noted") { state.composerDraftStore.hasUnknownSubmissions }

            for _ in 0..<2 {
                state.handleDisconnectForTesting()
                await recorder.retries.last?()
                state.settlePendingComposerSend()
                state.restorePendingSendsLeftBehind(dashboardID: fixture.dashboard.id)
            }
            try await Task.sleep(for: .milliseconds(400))

            XCTAssertEqual(recorder.prompts.count, 1, "Never sent a second time on its own")
            XCTAssertEqual(state.composerDraftStore.unknownSubmissions.map(\.draft.text), [draft.text])
            XCTAssertEqual(ComposerDraftStore(fileURL: fixture.draftFile).unknownSubmissions.map(\.draft.text), [draft.text],
                           "Its words are on disk")
            XCTAssertTrue(state.composerRestoreRequests.isEmpty, "Nor offered as an ordinary draft beside it")
        }
    }

    // MARK: - client_turn_id idempotent replay (wp3)

    /// A message queued while reconnecting may already have reached Hermes
    /// before the socket dropped. A legacy gateway cannot deduplicate it by
    /// `client_turn_id`, so it must fail closed to the draft with a notice
    /// instead of being sent a second time.
    func testQueuedReconnectSendFailsClosedOnLegacyGateway() async throws {
        try await forAllStaffAndEmployee(advertisesClientTurnID: false, answer: { .accepted }) { fixture in
            let state = fixture.state, recorder = fixture.recorder
            let draft = ComposerDraft(text: "legacy request", attachments: [])
            await state.reconnectForRetry(purpose: .preserveCurrent)
            XCTAssertTrue(state.sendWhenConnected(draft.text, replyReference: nil, draftKey: fixture.key, composerDraft: draft))
            let queued = try XCTUnwrap(state.pendingComposerSend)
            XCTAssertTrue(queued.queuedDuringReconnect, "Queued while reconnecting")

            await recorder.retries.last?()
            XCTAssertTrue(state.isConnected)
            try await waitUntil("the legacy gateway hands the message back") {
                state.composerRestoreRequests.map(\.pending?.id) == [queued.id]
            }

            XCTAssertNil(state.pendingComposerSend)
            XCTAssertTrue(recorder.prompts.isEmpty, "A legacy gateway must never receive a replayed queued send")
            XCTAssertEqual(state.composerRestoreRequests.map(\.pending?.id), [queued.id],
                           "Its words go back to the draft")
            XCTAssertEqual(state.composerNotice, AppLocalization.string("Your message wasn't sent. It's back in the composer."))
            XCTAssertEqual(state.pendingComposerSendFiles(dashboardID: fixture.dashboard.id).map(\.id), [queued.id],
                           "The waiting file stays until the composer consumes the hand-back")

            // A second restore pass must not duplicate the hand-back or drop its file.
            state.restorePendingSendsLeftBehind(dashboardID: fixture.dashboard.id)
            XCTAssertEqual(state.composerRestoreRequests.map(\.pending?.id), [queued.id])
            XCTAssertEqual(state.pendingComposerSendFiles(dashboardID: fixture.dashboard.id).map(\.id), [queued.id])

            // Only the composer consuming this hand-back removes the file.
            let request = try XCTUnwrap(state.composerRestoreRequests.first)
            XCTAssertFalse(state.consumeComposerRestoreRequest(UUID()))
            XCTAssertEqual(state.pendingComposerSendFiles(dashboardID: fixture.dashboard.id).map(\.id), [queued.id],
                           "An unknown consumption leaves the waiting file alone")
            XCTAssertTrue(state.consumeComposerRestoreRequest(request.id))
            XCTAssertTrue(state.composerRestoreRequests.isEmpty)
            XCTAssertTrue(state.pendingComposerSendFiles(dashboardID: fixture.dashboard.id).isEmpty,
                          "The waiting file goes when the composer consumes the hand-back")
            state.restorePendingSendsLeftBehind(dashboardID: fixture.dashboard.id)
            XCTAssertTrue(state.composerRestoreRequests.isEmpty, "A consumed hand-back must not reappear")
            XCTAssertTrue(recorder.prompts.isEmpty)
        }
    }

    /// A modern gateway advertises `client_turn_id`: the replayed send
    /// carries the same id the message was queued with, so Hermes can
    /// deduplicate it.
    func testQueuedReconnectSendReplaysWithSameClientTurnID() async throws {
        try await forAllStaffAndEmployee(answer: { .accepted }) { fixture in
            let state = fixture.state, recorder = fixture.recorder
            let draft = ComposerDraft(text: "modern request", attachments: [])
            await state.reconnectForRetry(purpose: .preserveCurrent)
            XCTAssertTrue(state.sendWhenConnected(draft.text, replyReference: nil, draftKey: fixture.key, composerDraft: draft))
            let queued = try XCTUnwrap(state.pendingComposerSend)
            XCTAssertTrue(queued.queuedDuringReconnect)
            XCTAssertEqual(queued.clientTurnID, queued.id, "A fresh queue uses its own id as the turn id")

            await recorder.retries.last?()
            try await waitUntil("the waiting message goes") { !recorder.prompts.isEmpty }
            XCTAssertEqual(recorder.turnIDs.compactMap { $0 }, [queued.clientTurnID],
                           "The replayed send carries the queued client_turn_id")
            XCTAssertNil(state.pendingComposerSend)
        }
    }

    /// A message queued while reconnecting past the replay age bound is not
    /// sent on its own even on a modern gateway: the chat may have moved on.
    func testQueuedReconnectSendPastAgeBoundFailsClosed() async throws {
        try await forAllStaffAndEmployee(answer: { .accepted }) { fixture in
            let state = fixture.state, recorder = fixture.recorder
            await state.reconnectForRetry(purpose: .preserveCurrent)
            await recorder.retries.last?()
            XCTAssertTrue(state.isConnected)

            let stale = PendingComposerSend(
                queuedDuringReconnect: true,
                draftText: "stale request",
                replyReference: nil,
                dashboardID: fixture.dashboard.id,
                profile: fixture.key.profile,
                sessionIDs: [fixture.key.sessionID],
                draftSessionID: fixture.key.sessionID,
                isNewChat: false,
                title: "Fixture",
                queuedAt: Date().addingTimeInterval(-(AppState.pendingComposerSendReplayAgeLimit + 60))
            )
            state.pendingComposerSend = stale
            state.settlePendingComposerSend()

            XCTAssertTrue(recorder.prompts.isEmpty, "A stale queued send is never replayed")
            XCTAssertNil(state.pendingComposerSend)
            XCTAssertEqual(state.composerRestoreRequests.map(\.pending?.id), [stale.id])
        }
    }

    /// A message queued while merely connecting (a New Chat, a saved copy)
    /// was never sent, so it needs no `client_turn_id` gate and still goes
    /// on a legacy gateway.
    func testQueuedWhileConnectingNeedsNoClientTurnIDGate() async throws {
        try await forAllStaffAndEmployee(advertisesClientTurnID: false, answer: { .accepted }) { fixture in
            let state = fixture.state, recorder = fixture.recorder
            let draft = ComposerDraft(text: "connecting request", attachments: [])
            await state.reconnectForRetry(purpose: .preserveCurrent)

            // A saved copy on screen while its chat connects: the message was
            // never sent, so it is not a reconnect replay.
            state.offlineChatCacheForTesting.record(
                dashboardID: fixture.dashboard.id,
                profile: fixture.key.profile,
                sessionID: fixture.key.sessionID,
                title: "Fixture",
                messages: [ChatMessage(id: "100", role: .assistant, content: "Earlier", timestamp: "1")],
                sessions: state.sessions
            )
            state.presentOfflineChatIfAvailable(dashboardID: fixture.dashboard.id)
            XCTAssertTrue(state.showsOfflineChatCopy, "The saved copy is on screen while the chat connects")
            state.setTurnStateForTesting(.idle)
            state.isConnected = false
            state.isConnecting = true

            XCTAssertTrue(state.sendWhenConnected(draft.text, replyReference: nil, draftKey: fixture.key, composerDraft: draft))
            let queued = try XCTUnwrap(state.pendingComposerSend)
            XCTAssertFalse(queued.queuedDuringReconnect, "A saved copy was never sent")
            XCTAssertEqual(state.pendingComposerSendOnScreen?.id, queued.id)
            XCTAssertEqual(state.pendingComposerSendFiles(dashboardID: fixture.dashboard.id).map(\.id), [queued.id])
            XCTAssertTrue(recorder.prompts.isEmpty, "Nothing goes while the saved copy is still on screen")

            // Release the simulated attempt before the scheduled retry can own it.
            state.isConnecting = false
            let retry = try XCTUnwrap(recorder.retries.last)
            await retry()
            XCTAssertTrue(state.isConnected)
            try await waitUntil("the waiting message goes") { !recorder.prompts.isEmpty }
            try await waitUntil("its reservation ends") { state.composerDraftStore.submissions.isEmpty }
            XCTAssertEqual(recorder.prompts.count, 1, "A legacy gateway takes the never-sent message once")
            XCTAssertNil(state.pendingComposerSend)
            XCTAssertTrue(state.pendingComposerSendFiles(dashboardID: fixture.dashboard.id).isEmpty)
            XCTAssertTrue(state.composerRestoreRequests.isEmpty, "It is not handed back as a reconnect replay")
            XCTAssertEqual(recorder.turnIDs.compactMap { $0 }, [queued.clientTurnID])
        }
    }

    /// The queued send's idempotency key survives the on-disk round trip,
    /// and a file written before the field existed falls back to its id.
    func testPendingComposerSendPersistsClientTurnIDAndLegacyFallback() throws {
        let id = UUID()
        let turnID = UUID()
        let pending = PendingComposerSend(
            id: id,
            clientTurnID: turnID,
            queuedDuringReconnect: true,
            draftText: "hello",
            replyReference: nil,
            dashboardID: UUID(),
            profile: "default",
            sessionIDs: ["s1"],
            draftSessionID: "s1",
            isNewChat: false,
            title: "Chat"
        )
        let encoded = try JSONEncoder().encode(pending)
        let decoded = try JSONDecoder().decode(PendingComposerSend.self, from: encoded)
        XCTAssertEqual(decoded.clientTurnID, turnID)
        XCTAssertTrue(decoded.queuedDuringReconnect)

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "clientTurnID")
        object.removeValue(forKey: "queuedDuringReconnect")
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let legacy = try JSONDecoder().decode(PendingComposerSend.self, from: legacyData)
        XCTAssertEqual(legacy.clientTurnID, id, "A legacy file uses its id as the turn id")
        XCTAssertFalse(legacy.queuedDuringReconnect, "A legacy file was never gated on client_turn_id")
    }
}
#endif
