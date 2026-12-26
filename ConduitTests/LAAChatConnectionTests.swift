#if LAA_BUILD
import Combine
import Foundation
import XCTest
@testable import Conduit

@MainActor
final class LAAChatConnectionTests: XCTestCase {
    private let session = "fixture-live"
    private let stored = "fixture-stored"
    private let epoch = "epoch-a"

    func testCachedOpeningEnablesSendBeforeAttachAndKeepsOneEditableEcho() async throws {
        let dashboard = UUID()
        let profile = "laa-monet"
        let workspace = WidgetWorkspaceID(dashboardID: dashboard, profile: profile)
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            LAAEmployeeChatPreview.forgetWarmed()
            try? FileManager.default.removeItem(at: directory)
        }
        let seedCache = OfflineChatCacheStore(directory: directory)
        let row = SessionSummary(id: stored, alternateIds: [], title: "Fixture", model: "Fixture", updatedLabel: "now",
                                 profile: profile, source: .chat, isActive: false, isArchived: false, lineageRootId: nil)
        seedCache.record(dashboardID: dashboard, profile: profile, sessionID: stored, title: row.title,
                         messages: [.init(id: "saved", role: .assistant, content: "Fixture cached row", timestamp: "1")],
                         sessions: [row])
        for iteration in 1...5 {
            // Clear the static warm preview cache and use a fresh store so every iteration tests a genuine cold start from disk.
            LAAEmployeeChatPreview.forgetWarmed()
            let coldCache = OfflineChatCacheStore(directory: directory)
            let defaults = makeScratchDefaults("LAAChatConnectionTests-opening-cold-\(iteration)")
            let state = AppState(defaults: defaults, loadSavedConnection: false,
                                 sessionPresentationCache: SessionPresentationCache(defaults: defaults), offlineChatCache: coldCache)
            let start = ContinuousClock.now
            state.widgetLaunchPendingLinkChanged(link)
            let preview = state.laaEmployeeChatPreview
            XCTAssertFalse(preview.canQueue("fixture turn", isComposing: false))
            try await wait { preview.presentation?.displayedMessages.first?.id == "saved" }
            let firstCachedRow = start.duration(to: .now)
            XCTAssertTrue(preview.canQueue("fixture turn", isComposing: false))
            XCTAssertFalse(preview.canQueue("fixture turn", isComposing: true))
            let newCanSend = start.duration(to: .now)
            let key = ComposerDraftKey(profile: profile, sessionID: stored, dashboardID: dashboard)
            XCTAssertTrue(state.laaQueueEmployeeOpeningSend("fixture turn", draftKey: key))
            let echoID = try XCTUnwrap(preview.queuedSend?.id)
            XCTAssertFalse(state.laaQueueEmployeeOpeningSend("do not duplicate", draftKey: key))
            XCTAssertEqual(preview.queuedSend?.id, echoID)
            // Exercise the old rule against the same controlled timeline:
            // the enabled flag was false for the entire fixture attach delay.
            try await Task.sleep(for: .milliseconds(80))
            XCTAssertNotNil(state.laaOpeningEmployeeChat)
            state.laaEmployeeChatLaunchEnded(link, outcome: nil)
            XCTAssertNil(state.laaOpeningEmployeeChat)
            let oldAttachGate = start.duration(to: .now)
            XCTAssertNil(preview.queuedSend)
            XCTAssertEqual(state.composerDraftStore.draft(for: key).text, "fixture turn")
            print("LAA_PERF opening_run=\(iteration) old_send_gate=\(oldAttachGate) new_send_gate=\(newCanSend) cached_row_shared_path=\(firstCachedRow)")
        }
    }

    func testWarmCachedOpeningEnablesSendImmediatelyAndKeepsOneEditableEcho() async throws {
        let dashboard = UUID()
        let profile = "laa-monet"
        let workspace = WidgetWorkspaceID(dashboardID: dashboard, profile: profile)
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            LAAEmployeeChatPreview.forgetWarmed()
            try? FileManager.default.removeItem(at: directory)
        }
        LAAEmployeeChatPreview.forgetWarmed()
        let warmCache = OfflineChatCacheStore(directory: directory)
        let row = SessionSummary(id: stored, alternateIds: [], title: "Fixture", model: "Fixture", updatedLabel: "now",
                                 profile: profile, source: .chat, isActive: false, isArchived: false, lineageRootId: nil)
        warmCache.record(dashboardID: dashboard, profile: profile, sessionID: stored, title: row.title,
                         messages: [.init(id: "saved", role: .assistant, content: "Fixture cached row", timestamp: "1")],
                         sessions: [row])
        // Prime the static warm preview cache once before testing warm re-openings.
        let primeDefaults = makeScratchDefaults("LAAChatConnectionTests-warm-prime")
        let primeState = AppState(defaults: primeDefaults, loadSavedConnection: false,
                                  sessionPresentationCache: SessionPresentationCache(defaults: primeDefaults), offlineChatCache: warmCache)
        primeState.widgetLaunchPendingLinkChanged(link)
        try await wait { primeState.laaEmployeeChatPreview.presentation?.displayedMessages.first?.id == "saved" }
        primeState.laaEmployeeChatLaunchEnded(link, outcome: nil)

        for iteration in 1...3 {
            let defaults = makeScratchDefaults("LAAChatConnectionTests-opening-warm-\(iteration)")
            let state = AppState(defaults: defaults, loadSavedConnection: false,
                                 sessionPresentationCache: SessionPresentationCache(defaults: defaults), offlineChatCache: warmCache)
            state.widgetLaunchPendingLinkChanged(link)
            let preview = state.laaEmployeeChatPreview
            XCTAssertEqual(preview.presentation?.displayedMessages.first?.id, "saved")
            XCTAssertTrue(preview.canQueue("fixture turn", isComposing: false))
            XCTAssertFalse(preview.canQueue("fixture turn", isComposing: true))
            let key = ComposerDraftKey(profile: profile, sessionID: stored, dashboardID: dashboard)
            XCTAssertTrue(state.laaQueueEmployeeOpeningSend("fixture turn", draftKey: key))
            let echoID = try XCTUnwrap(preview.queuedSend?.id)
            XCTAssertFalse(state.laaQueueEmployeeOpeningSend("do not duplicate", draftKey: key))
            XCTAssertEqual(preview.queuedSend?.id, echoID)
            state.laaEmployeeChatLaunchEnded(link, outcome: nil)
            XCTAssertNil(preview.queuedSend)
            XCTAssertEqual(state.composerDraftStore.draft(for: key).text, "fixture turn")
        }
    }

    func testFailedOpeningKeepsDraftEditableButCannotQueueUntilRetry() throws {
        let dashboard = UUID()
        let profile = "laa-monet"
        let workspace = WidgetWorkspaceID(dashboardID: dashboard, profile: profile)
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
        let key = ComposerDraftKey(profile: profile, sessionID: stored, dashboardID: dashboard)
        let defaults = makeScratchDefaults("LAAChatConnectionTests-failed")
        let state = AppState(defaults: defaults, loadSavedConnection: false,
                             sessionPresentationCache: SessionPresentationCache(defaults: defaults))
        state.widgetLaunchPendingLinkChanged(link)
        state.laaEmployeeChatPreview.begin(workspace: workspace, directory: FileManager.default.temporaryDirectory, preferredSessionID: stored)
        state.laaEmployeeChatLaunchEnded(link, outcome: .failed("fixture unavailable"))
        XCTAssertFalse(state.laaEmployeeChatPreview.canQueue("draft", isComposing: false))
        XCTAssertFalse(state.laaQueueEmployeeOpeningSend("draft", draftKey: key))
        XCTAssertNil(state.laaEmployeeChatPreview.queuedSend)

        state.widgetLaunchPendingLinkChanged(link)
        state.laaEmployeeChatPreview.begin(workspace: workspace, directory: FileManager.default.temporaryDirectory, preferredSessionID: stored)
        XCTAssertTrue(state.laaEmployeeChatPreview.canQueue("draft", isComposing: false))
        state.laaDismissEmployeeChatPreview()
    }

    func testQueuedPreviewSubmitsOnceAfterItsOwnLiveAttach() async throws {
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let profile = "laa-monet"
        let workspace = WidgetWorkspaceID(dashboardID: dashboard.id, profile: profile)
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = makeScratchDefaults("LAAChatConnectionTests-attach")
        let cache = OfflineChatCacheStore(directory: directory.appendingPathComponent("cache"))
        let draftStore = ComposerDraftStore(fileURL: directory.appendingPathComponent("drafts.json"))
        let selected = employeeRow(profile: profile)
        cache.record(dashboardID: dashboard.id, profile: profile, sessionID: stored, title: "Fixture",
                     messages: [ChatMessage(id: "cached", role: .assistant, content: "Fixture", timestamp: "1")],
                     sessions: [selected])
        let state = AppState(defaults: defaults, loadSavedConnection: false,
                             dashboardRegistry: .init(activeDashboardID: dashboard.id, dashboards: [dashboard]),
                             sessionPresentationCache: SessionPresentationCache(defaults: defaults),
                             offlineChatCache: cache, composerDraftStore: draftStore)
        _ = state.handleScenePhase(.active)
        state.deviceConditionsChanged(.init(pathSatisfied: true))
        state.showLogin = false
        state.setActiveProfileForTesting(profile)
        let (previousClient, previousSocket) = try await connect(profile: profile, capabilities: ["client_turn_id": true])
        defer { previousClient.disconnect() }
        state.client = previousClient
        state.connection = previousClient.connection
        state.isConnected = true
        state.sessions = [selected]
        state.profiles = [profile]
        state.widgetSettledCatalogOwner = workspace
        XCTAssertTrue(state.routeWidgetLaunchURL(link.url))
        _ = try await request("session.resume", previousSocket)
        let key = ComposerDraftKey(profile: profile, sessionID: stored, dashboardID: dashboard.id)
        try await wait { state.laaEmployeeChatPreview.presentation?.composerSessionID == self.stored }
        XCTAssertTrue(draftStore.save(.init(text: "fixture turn", attachments: [], replyReference: nil), for: key))
        XCTAssertTrue(state.laaQueueEmployeeOpeningSend("fixture turn", draftKey: key))
        let id = try XCTUnwrap(state.laaEmployeeChatPreview.queuedSend?.id)
        // Disconnect the actual transport while the first resume is held.
        // Nothing has been sent, and there is no user retry in this test.
        previousClient.disconnect()
        state.isConnected = false
        try await wait { state.laaEmployeeChatPreview.recoversAfterTransportLoss }
        XCTAssertEqual(state.laaEmployeeChatPreview.queuedSend?.id, id)
        XCTAssertFalse(state.laaEmployeeChatPreview.canQueue("second turn", isComposing: false))
        XCTAssertFalse(previousSocket.methods.contains("prompt.submit"))
        let (client, socket) = try await connect(profile: profile, capabilities: ["client_turn_id": true])
        defer { client.disconnect() }
        state.client = client
        state.connection = client.connection
        state.isConnected = true
        let resume = try await request("session.resume", socket)
        XCTAssertEqual(state.laaEmployeeChatPreview.queuedSend?.id, id)
        XCTAssertFalse(socket.methods.contains("prompt.submit"))
        let rotatedRuntimeID = "rotated-runtime"
        try socket.reply(resume, ["session_id": rotatedRuntimeID, "stored_session_id": stored, "running": false])
        let prompt = try await request("prompt.submit", socket)
        let params = try XCTUnwrap(prompt["params"] as? [String: Any])
        XCTAssertEqual(params["session_id"] as? String, rotatedRuntimeID)
        XCTAssertEqual(params["client_turn_id"] as? String, id.uuidString)
        XCTAssertEqual(params["text"] as? String, "fixture turn")
        try socket.reply(prompt, ["status": "streaming"])
        state.settlePendingComposerSend()
        try await wait { state.deliveringPendingComposerSendIDs.isEmpty }
        XCTAssertEqual(socket.methods.filter { $0 == "prompt.submit" }.count, 1)
        XCTAssertEqual(state.messages.filter { $0.role == .user }.count, 1)
        XCTAssertFalse(previousSocket.methods.contains("prompt.submit"))
    }

    func testEmployeeGenericFailureDoesNotAutoRetryEvenWithOfflineBannerText() async throws {
        let profile = "laa-monet"
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let workspace = WidgetWorkspaceID(dashboardID: dashboard.id, profile: profile)
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
        let defaults = makeScratchDefaults("LAAChatConnectionTests-retry-required")
        let state = AppState(defaults: defaults, loadSavedConnection: false,
                             dashboardRegistry: .init(activeDashboardID: dashboard.id, dashboards: [dashboard]),
                             sessionPresentationCache: SessionPresentationCache(defaults: defaults), composerDraftStore: .init())
        _ = state.handleScenePhase(.active)
        state.deviceConditionsChanged(.init(pathSatisfied: true))
        state.showLogin = false
        state.setActiveProfileForTesting(profile)
        state.widgetLaunchPendingLinkChanged(link)
        state.laaEmployeeChatPreview.begin(workspace: workspace, directory: FileManager.default.temporaryDirectory, preferredSessionID: stored)
        let key = ComposerDraftKey(profile: profile, sessionID: stored, dashboardID: dashboard.id)
        state.laaEmployeeChatLaunchEnded(link, outcome: .failed(LAAEmployeeWidgetLinks.offlineMessage))
        XCTAssertFalse(state.laaEmployeeChatPreview.canQueue("fixture draft", isComposing: false))
        XCTAssertFalse(state.laaQueueEmployeeOpeningSend("fixture draft", draftKey: key))
        state.widgetLaunchPendingLinkChanged(link)
        state.laaEmployeeChatPreview.begin(workspace: workspace, directory: FileManager.default.temporaryDirectory, preferredSessionID: stored)
        XCTAssertTrue(state.laaQueueEmployeeOpeningSend("fixture draft", draftKey: key))
        let queued = try XCTUnwrap(state.laaEmployeeChatPreview.queuedSend)
        state.laaEmployeeChatLaunchEnded(link, outcome: .failed(LAAEmployeeWidgetLinks.offlineMessage))
        XCTAssertFalse(state.laaEmployeeChatPreview.recoversAfterTransportLoss)
        let (client, socket) = try await connect(profile: profile, capabilities: ["client_turn_id": true])
        defer { client.disconnect() }
        state.client = client
        state.connection = client.connection
        state.isConnected = true
        XCTAssertNil(state.widgetLaunchCoordinator.pendingLink)
        XCTAssertEqual(state.laaEmployeeChatPreview.queuedSend?.id, queued.id)
        XCTAssertFalse(socket.methods.contains("session.resume"))
        XCTAssertFalse(socket.methods.contains("prompt.submit"))
    }

    func testEmployeePreviewNeverSendsUnboundOrMismatchedDraftIntoLatestChat() async throws {
        let profile = "laa-monet"
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let workspace = WidgetWorkspaceID(dashboardID: dashboard.id, profile: profile)
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
        for cachedTarget in [nil, stored] as [String?] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: directory) }
            let file = directory.appendingPathComponent("drafts.json")
            let drafts = ComposerDraftStore(fileURL: file)
            let cache = OfflineChatCacheStore(directory: directory.appendingPathComponent("cache"))
            if let cachedTarget {
                cache.record(dashboardID: dashboard.id, profile: profile, sessionID: cachedTarget, title: "Original",
                             messages: [ChatMessage(id: "cached", role: .assistant, content: "Fixture", timestamp: "1")],
                             sessions: [employeeRow(profile: profile)])
            }
            let defaults = makeScratchDefaults("LAAChatConnectionTests-restore")
            let state = AppState(defaults: defaults, loadSavedConnection: false,
                                 dashboardRegistry: .init(activeDashboardID: dashboard.id, dashboards: [dashboard]),
                                 sessionPresentationCache: SessionPresentationCache(defaults: defaults),
                                 offlineChatCache: cache, composerDraftStore: drafts)
            state.setActiveProfileForTesting(profile)
            let (client, socket) = try await connect(profile: profile, capabilities: ["client_turn_id": true])
            defer { client.disconnect() }
            state.client = client
            state.connection = client.connection
            state.isConnected = true
            let differentID = "unrelated-durable"
            state.sessions = [employeeRow(profile: profile, durableID: differentID)]
            state.widgetSettledCatalogOwner = workspace
            state.widgetLaunchPendingLinkChanged(link)
            if let cachedTarget {
                try await wait { state.laaEmployeeChatPreview.presentation?.composerSessionID == cachedTarget }
            }
            let key = ComposerDraftKey(profile: profile, sessionID: cachedTarget ?? ComposerDraftKey.newConversationSessionID,
                                       dashboardID: dashboard.id)
            let unrelatedKey = ComposerDraftKey(profile: profile, sessionID: differentID, dashboardID: dashboard.id)
            let original = ComposerDraft(text: "original", attachments: [], replyReference: nil)
            let unrelated = ComposerDraft(text: "do not overwrite", attachments: [], replyReference: nil)
            XCTAssertTrue(drafts.save(original, for: key))
            XCTAssertTrue(drafts.save(unrelated, for: unrelatedKey))
            XCTAssertEqual(state.laaEmployeeChatPreview.canQueue(original.text, isComposing: false), cachedTarget != nil)
            XCTAssertEqual(state.laaQueueEmployeeOpeningSend(original.text, draftKey: key), cachedTarget != nil)
            let performing = Task { await state.performWidgetLaunch(link, lease: WidgetLaunchLease(isCurrent: { true })) }
            let resume = try await request("session.resume", socket)
            try socket.reply(resume, ["session_id": session, "stored_session_id": differentID, "running": false])
            let outcome = await performing.value
            XCTAssertEqual(outcome, .handled)
            state.laaEmployeeChatLaunchEnded(link, outcome: outcome)
            state.settlePendingComposerSend()
            XCTAssertNil(state.pendingComposerSend)
            XCTAssertFalse(socket.methods.contains("prompt.submit"))
            let reopened = ComposerDraftStore(fileURL: file)
            XCTAssertEqual(reopened.draft(for: key), original)
            XCTAssertEqual(reopened.draft(for: unrelatedKey), unrelated)
        }
    }

    func testEmployeeQueuePreservesNonTextDraftsAndRequiresAdmittedAttachment() async throws {
        let profile = "laa-monet"
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let workspace = WidgetWorkspaceID(dashboardID: dashboard.id, profile: profile)
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let draftFile = directory.appendingPathComponent("drafts.json")
        let drafts = ComposerDraftStore(fileURL: draftFile)
        let defaults = makeScratchDefaults("LAAChatConnectionTests-attachment-proof")
        let state = AppState(defaults: defaults, loadSavedConnection: false,
                             dashboardRegistry: .init(activeDashboardID: dashboard.id, dashboards: [dashboard]),
                             chatResumeLifecycleOperations: .init(refreshContext: { _, _ in }),
                             sessionPresentationCache: SessionPresentationCache(defaults: defaults), composerDraftStore: drafts)
        state.setActiveProfileForTesting(profile)
        let (client, socket) = try await connect(profile: profile, capabilities: ["client_turn_id": true])
        defer { client.disconnect() }
        state.client = client
        state.connection = client.connection
        state.isConnected = true
        state.activeSessionId = session
        state.sessions = [employeeRow(profile: profile)]
        state.widgetSettledCatalogOwner = workspace
        let key = ComposerDraftKey(profile: profile, sessionID: stored, dashboardID: dashboard.id)
        let quoted = ComposerDraft(text: "", attachments: [],
                                  replyReference: .init(authorName: "Fixture", text: "Quoted", isOwnMessage: false))
        let attachment = Attachment(id: "fixture-file", name: "Fixture.txt", uri: "https://r1.invalid/fixture.txt",
                                    mimeType: "text/plain", kind: .document)
        let withFile = ComposerDraft(text: "file draft", attachments: [attachment])
        state.widgetLaunchPendingLinkChanged(link)
        state.laaEmployeeChatPreview.begin(workspace: workspace, directory: directory, preferredSessionID: stored)
        for draft in [quoted, withFile] {
            XCTAssertTrue(drafts.save(draft, for: key))
            XCTAssertFalse(state.laaQueueEmployeeOpeningSend(draft.text.isEmpty ? "new words" : draft.text, draftKey: key))
            XCTAssertNil(state.laaEmployeeChatPreview.queuedSend)
            XCTAssertEqual(ComposerDraftStore(fileURL: draftFile).draft(for: key), draft)
        }

        let plain = ComposerDraft(text: "saved chat fixture", attachments: [])
        for attachOutsideAppState in [false, true] {
            // Even a raw attach for the runtime is not evidence that this
            // workspace adopted the durable chat into its current viewport.
            if attachOutsideAppState { try await attach(client, socket) }
            XCTAssertEqual(client.laaHasAttachment(session), attachOutsideAppState)
            state.widgetLaunchPendingLinkChanged(link)
            state.laaEmployeeChatPreview.begin(workspace: workspace, directory: directory, preferredSessionID: stored)
            XCTAssertTrue(drafts.save(plain, for: key))
            XCTAssertTrue(state.laaQueueEmployeeOpeningSend(plain.text, draftKey: key))
            state.laaEmployeeChatLaunchEnded(link, outcome: .handled)
            state.settlePendingComposerSend()
            XCTAssertNil(state.laaEmployeeChatPreview.queuedSend)
            XCTAssertNil(state.pendingComposerSend)
            XCTAssertFalse(socket.methods.contains("prompt.submit"))
            XCTAssertEqual(ComposerDraftStore(fileURL: draftFile).draft(for: key), plain)
        }
    }

    func testEmployeeOpenReusesOnlyTheSelectedChatAttachedOnTheCurrentSocket() async throws {
        let profile = "laa-monet"
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let workspace = WidgetWorkspaceID(dashboardID: dashboard.id, profile: profile)
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
        let defaults = makeScratchDefaults("LAAChatConnectionTests-reuse")
        let selected = employeeRow(profile: profile)
        let transport = LaneR1Transport()
        let socket = transport.socket
        var catalogReads = 0
        var ticketMints = 0
        let state = AppState(defaults: defaults, loadSavedConnection: false,
                             dashboardRegistry: .init(activeDashboardID: dashboard.id, dashboards: [dashboard]),
                             chatResumeLifecycleOperations: .init(loadCatalog: { _, _ in
                                 catalogReads += 1
                                 return [selected]
                             }, mintTicket: { _ in
                                 ticketMints += 1
                                 return "fresh-fixture-ticket"
                             }, refreshContext: { _, _ in }, pendingApprovals: { _, _ in [] },
                             loadBusyInputMode: { _ in }, loadProfileDisplayPreferences: {}, loadSlashCommands: {},
                             makeTransport: { transport }),
                             sessionPresentationCache: SessionPresentationCache(defaults: defaults))
        defer {
            state.client?.disconnect()
            KeychainHelper.clearConnection(dashboardID: dashboard.id)
        }
        _ = state.handleScenePhase(.active)
        state.showLogin = false
        state.setActiveProfileForTesting("default")
        state.connection = .init(baseUrl: dashboard.normalizedURL, ticket: "previous-fixture-ticket")
        state.isConnected = true
        state.profiles = ["default", profile]
        state.widgetLaunchPendingLinkChanged(link)
        let lease = WidgetLaunchLease(isCurrent: { true })
        XCTAssertFalse(state.laaReuseAttachedEmployeeChat(selected, workspace: workspace, lease: lease))

        // Exercise the actual cross-profile preparation: one scoped ticket and
        // catalog read (employee opening skips default-session syncSession so
        // performWidgetLaunch attaches the target chat once), then a subsequent
        // employee perform reuses that exact attachment on the current socket.
        let preparing = Task { await state.prepareWidgetLaunch(link, lease: lease) }
        try await wait { transport.open != nil }
        transport.open?(socket)
        try socket.event(["type": "gateway.ready", "payload": ["replay_epoch": epoch]])
        let handshake = try await request("client.capabilities", socket)
        try socket.reply(handshake, [:])
        let prepared = await preparing.value
        XCTAssertEqual(prepared, .handled)
        let client = try XCTUnwrap(state.client)
        defer { client.disconnect() }
        XCTAssertEqual(client.profile, profile)
        XCTAssertEqual(socket.methods.filter { $0 == "session.resume" }.count, 0,
                       "Cross-profile employee switch skips redundant default-session sync")

        let initialOpen = Task { await state.performWidgetLaunch(link, lease: lease) }
        let resume = try await request("session.resume", socket)
        try socket.reply(resume, ["session_id": session, "stored_session_id": stored, "running": false])
        let initialOutcome = await initialOpen.value
        XCTAssertEqual(initialOutcome, .handled)
        state.laaEmployeeChatLaunchEnded(link, outcome: .handled)
        // Employee open runs one fast page-1 catalog read plus one deferred
        // background backfill (`loadDeferredCatalogPages`); reuse must add none.
        try await wait { catalogReads == 2 }

        let moved = employeeRow(profile: profile, durableID: "different-durable")
        XCTAssertFalse(state.laaReuseAttachedEmployeeChat(moved, workspace: workspace, lease: lease),
                       "Sharing a historical runtime alias doesn't prove the selected chat is attached")
        XCTAssertFalse(state.laaReuseAttachedEmployeeChat(selected, workspace: workspace,
                                                         lease: WidgetLaunchLease(isCurrent: { false })))
        let outcome = await state.performWidgetLaunch(link, lease: lease)
        XCTAssertEqual(outcome, .handled)
        XCTAssertEqual(ticketMints, 1)
        XCTAssertEqual(catalogReads, 2)
        XCTAssertEqual(socket.methods.filter { $0 == "session.resume" }.count, 1)

        let (replacement, replacementSocket) = try await connect(profile: profile)
        defer { replacement.disconnect() }
        try await attach(replacement, replacementSocket)
        state.client = replacement
        state.connection = replacement.connection
        XCTAssertFalse(state.laaReuseAttachedEmployeeChat(selected, workspace: workspace, lease: lease),
                       "A raw attachment on a replacement client was not admitted into AppState's viewport")
        let fallback = Task { await state.performWidgetLaunch(link, lease: WidgetLaunchLease(isCurrent: { true })) }
        let fallbackResume = try await request("session.resume", replacementSocket, occurrence: 2)
        try replacementSocket.reply(fallbackResume, ["session_id": session, "stored_session_id": stored, "running": false])
        let fallbackOutcome = await fallback.value
        XCTAssertEqual(fallbackOutcome, .handled)
    }

    /// D-25: a Retry on a stalled open starts it over without dropping the
    /// copy on screen or the queued message, which is sent exactly once
    /// with its own turn id when the chat attaches.
    func testRetryOnAStalledOpenKeepsTheQueuedMessageAndSendsItOnce() async throws {
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let profile = "laa-monet"
        let workspace = WidgetWorkspaceID(dashboardID: dashboard.id, profile: profile)
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = makeScratchDefaults("LAAChatConnectionTests-stall-retry")
        let cache = OfflineChatCacheStore(directory: directory.appendingPathComponent("cache"))
        let draftStore = ComposerDraftStore(fileURL: directory.appendingPathComponent("drafts.json"))
        let selected = employeeRow(profile: profile)
        cache.record(dashboardID: dashboard.id, profile: profile, sessionID: stored, title: "Fixture",
                     messages: [ChatMessage(id: "cached", role: .assistant, content: "Fixture", timestamp: "1")],
                     sessions: [selected])
        let state = AppState(defaults: defaults, loadSavedConnection: false,
                             dashboardRegistry: .init(activeDashboardID: dashboard.id, dashboards: [dashboard]),
                             sessionPresentationCache: SessionPresentationCache(defaults: defaults),
                             offlineChatCache: cache, composerDraftStore: draftStore)
        _ = state.handleScenePhase(.active)
        state.deviceConditionsChanged(.init(pathSatisfied: true))
        state.showLogin = false
        state.setActiveProfileForTesting(profile)
        let (client, socket) = try await connect(profile: profile, capabilities: ["client_turn_id": true])
        defer { client.disconnect() }
        state.client = client
        state.connection = client.connection
        state.isConnected = true
        state.sessions = [selected]
        state.profiles = [profile]
        state.widgetSettledCatalogOwner = workspace
        XCTAssertTrue(state.routeWidgetLaunchURL(link.url))
        // The open stalls on its resume.
        _ = try await request("session.resume", socket)
        let key = ComposerDraftKey(profile: profile, sessionID: stored, dashboardID: dashboard.id)
        try await wait { state.laaEmployeeChatPreview.presentation?.composerSessionID == self.stored }
        XCTAssertTrue(draftStore.save(.init(text: "fixture turn", attachments: [], replyReference: nil), for: key))
        XCTAssertTrue(state.laaQueueEmployeeOpeningSend("fixture turn", draftKey: key))
        let id = try XCTUnwrap(state.laaEmployeeChatPreview.queuedSend?.id)

        state.laaRetryEmployeeChat()
        XCTAssertEqual(state.laaOpeningEmployeeChat, profile, "the opening screen stays")
        XCTAssertNotNil(state.laaEmployeeChatPreview.presentation, "with its copy")
        XCTAssertEqual(state.laaEmployeeChatPreview.queuedSend?.id, id, "and its queued message")
        XCTAssertNotNil(state.widgetLaunchCoordinator.pendingLink, "the open started over")
        XCTAssertFalse(socket.methods.contains("prompt.submit"))

        // The restarted open may ask again or reuse the held resume: answer
        // every resume asked for.
        for _ in 0..<250 where socket.requests.filter({ $0["method"] as? String == "session.resume" }).count < 2 {
            try await Task.sleep(for: .milliseconds(2))
        }
        for resume in socket.requests.filter({ $0["method"] as? String == "session.resume" }).reversed() {
            try socket.reply(resume, ["session_id": session, "stored_session_id": stored, "running": false])
        }
        let prompt = try await request("prompt.submit", socket)
        let params = try XCTUnwrap(prompt["params"] as? [String: Any])
        XCTAssertEqual(params["client_turn_id"] as? String, id.uuidString)
        XCTAssertEqual(params["text"] as? String, "fixture turn")
        try socket.reply(prompt, ["status": "streaming"])
        state.settlePendingComposerSend()
        try await wait { state.deliveringPendingComposerSendIDs.isEmpty }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(socket.methods.filter { $0 == "prompt.submit" }.count, 1, "sent exactly once")
    }

    func testEmployeeOfflinePreflightQueuesAfterFailureAndAutoSendsOnce() async throws {
        try await assertEmployeeOfflinePreflight(autoRecover: true)
    }

    func testEmployeeOfflineQueueRestoresOriginalDraftOnDismiss() async throws {
        try await assertEmployeeOfflinePreflight(autoRecover: false)
    }

    private func assertEmployeeOfflinePreflight(autoRecover: Bool) async throws {
        let profile = "laa-monet"
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let workspace = WidgetWorkspaceID(dashboardID: dashboard.id, profile: profile)
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = OfflineChatCacheStore(directory: directory.appendingPathComponent("cache"))
        let draftFile = directory.appendingPathComponent("drafts.json")
        let drafts = ComposerDraftStore(fileURL: draftFile)
        let selected = employeeRow(profile: profile)
        cache.record(dashboardID: dashboard.id, profile: profile, sessionID: stored, title: "Fixture",
                     messages: [ChatMessage(id: "cached", role: .assistant, content: "Fixture", timestamp: "1")],
                     sessions: [selected])
        let defaults = makeScratchDefaults("LAAChatConnectionTests-offline-preflight")
        let state = AppState(defaults: defaults, loadSavedConnection: false,
                             dashboardRegistry: .init(activeDashboardID: dashboard.id, dashboards: [dashboard]),
                             sessionPresentationCache: SessionPresentationCache(defaults: defaults),
                             offlineChatCache: cache, composerDraftStore: drafts,
                             deviceConditionsUpdates: Empty<DeviceConditions, Never>().eraseToAnyPublisher())
        _ = state.handleScenePhase(.active)
        state.showLogin = false
        state.setActiveProfileForTesting(profile)
        state.profiles = [profile]
        state.deviceConditionsChanged(.init(pathSatisfied: false))
        XCTAssertTrue(state.routeWidgetLaunchURL(link.url))
        try await wait {
            state.laaEmployeeChatPreview.recoversAfterTransportLoss && state.laaEmployeeChatPreview.queueTargetSessionID == self.stored
        }
        XCTAssertEqual(state.laaEmployeeChatPreview.failure, LAAEmployeeWidgetLinks.offlineMessage)
        XCTAssertFalse(state.laaIsEmployeeChatWaiting(for: workspace))
        XCTAssertNil(state.widgetLaunchCoordinator.pendingLink)
        let key = ComposerDraftKey(profile: profile, sessionID: stored, dashboardID: dashboard.id)
        let otherKey = ComposerDraftKey(profile: profile, sessionID: "other-chat", dashboardID: dashboard.id)
        let typed = ComposerDraft(text: "offline text", attachments: [], replyReference: nil)
        let other = ComposerDraft(text: "other draft", attachments: [], replyReference: nil)
        XCTAssertTrue(drafts.save(typed, for: key))
        XCTAssertTrue(drafts.save(other, for: otherKey))
        XCTAssertFalse(state.laaQueueEmployeeOpeningSend(other.text, draftKey: otherKey))
        XCTAssertTrue(state.laaEmployeeChatPreview.canQueue(typed.text, isComposing: false))
        XCTAssertTrue(state.laaQueueEmployeeOpeningSend(typed.text, draftKey: key))
        let queued = try XCTUnwrap(state.laaEmployeeChatPreview.queuedSend)
        XCTAssertEqual(queued.draftKey, key)
        XCTAssertNil(state.pendingComposerSend)
        XCTAssertEqual(ComposerDraftStore(fileURL: draftFile).draft(for: key), .empty)
        if !autoRecover {
            let newer = ComposerDraft(text: "new words", attachments: [],
                                      replyReference: .init(authorName: "Fixture", text: "Later quote", isOwnMessage: false))
            XCTAssertTrue(drafts.save(newer, for: key))
            state.laaDismissEmployeeChatPreview()
            let reopened = ComposerDraftStore(fileURL: draftFile)
            XCTAssertEqual(reopened.draft(for: key).text, "offline text\n\nnew words")
            XCTAssertEqual(reopened.draft(for: key).replyReference, newer.replyReference)
            XCTAssertEqual(reopened.draft(for: otherKey), other)
            return
        }

        let (client, socket) = try await connect(profile: profile, capabilities: ["client_turn_id": true])
        defer { client.disconnect() }
        state.client = client
        state.connection = client.connection
        state.sessions = [selected]
        state.widgetSettledCatalogOwner = workspace
        state.isConnected = true // The network path is still offline.
        XCTAssertNil(state.widgetLaunchCoordinator.pendingLink)
        XCTAssertFalse(socket.methods.contains("prompt.submit"))
        state.deviceConditionsChanged(.init(pathSatisfied: true))
        let resume = try await request("session.resume", socket)
        XCTAssertEqual(state.laaEmployeeChatPreview.queuedSend?.id, queued.id)
        XCTAssertFalse(socket.methods.contains("prompt.submit"))
        let live = "live-after-offline-preflight"
        try socket.reply(resume, ["session_id": live, "stored_session_id": stored, "running": false])
        let prompt = try await request("prompt.submit", socket)
        let params = try XCTUnwrap(prompt["params"] as? [String: Any])
        XCTAssertEqual(params["session_id"] as? String, live)
        XCTAssertEqual(params["client_turn_id"] as? String, queued.id.uuidString)
        XCTAssertEqual(params["text"] as? String, typed.text)
        try socket.reply(prompt, ["status": "streaming"])
        try await wait { state.deliveringPendingComposerSendIDs.isEmpty }
        state.settlePendingComposerSend()
        XCTAssertEqual(socket.methods.filter { $0 == "prompt.submit" }.count, 1)
        let reopened = ComposerDraftStore(fileURL: draftFile)
        XCTAssertEqual(reopened.draft(for: key), .empty)
        XCTAssertEqual(reopened.draft(for: otherKey), other)
    }

    func testEmployeeWaitingRequiresPendingOwnerAndEndsOnFailure() throws {
        let profile = "laa-monet"
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let workspace = WidgetWorkspaceID(dashboardID: dashboard.id, profile: profile)
        let otherWorkspace = WidgetWorkspaceID(dashboardID: UUID(), profile: profile)
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
        let defaults = makeScratchDefaults("LAAChatConnectionTests-waiting-owner")
        let state = AppState(defaults: defaults, loadSavedConnection: false,
                             dashboardRegistry: .init(activeDashboardID: dashboard.id, dashboards: [dashboard]),
                             sessionPresentationCache: SessionPresentationCache(defaults: defaults))
        _ = state.handleScenePhase(.active)
        state.setActiveProfileForTesting(profile)
        state.deviceConditionsChanged(.init(pathSatisfied: true))
        XCTAssertFalse(state.laaIsEmployeeChatWaiting(for: workspace))
        XCTAssertTrue(state.routeWidgetLaunchURL(link.url))
        XCTAssertTrue(state.laaIsEmployeeChatWaiting(for: workspace))
        XCTAssertFalse(state.laaIsEmployeeChatWaiting(for: otherWorkspace))
        state.deviceConditionsChanged(.init(pathSatisfied: false))
        XCTAssertFalse(state.laaIsEmployeeChatWaiting(for: workspace))
        state.deviceConditionsChanged(.init(pathSatisfied: true))
        state.laaEmployeeChatLaunchEnded(link, outcome: .failed(LAAEmployeeWidgetLinks.offlineMessage))
        XCTAssertFalse(state.laaIsEmployeeChatWaiting(for: workspace))
        state.laaDismissEmployeeChatPreview()
    }

    func testEmployeeCatalogFailureEndsTheWaitWithoutCreatingAChat() async throws {
        enum CatalogFailure: Error { case unavailable }
        let profile = "laa-monet"
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let workspace = WidgetWorkspaceID(dashboardID: dashboard.id, profile: profile)
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
        let defaults = makeScratchDefaults("LAAChatConnectionTests-catalog")
        var reads = 0
        let state = AppState(defaults: defaults, loadSavedConnection: false,
                             dashboardRegistry: .init(activeDashboardID: dashboard.id, dashboards: [dashboard]),
                             sessionCatalogLoader: { _ in reads += 1; throw CatalogFailure.unavailable },
                             sessionPresentationCache: SessionPresentationCache(defaults: defaults))
        _ = state.handleScenePhase(.active)
        state.setActiveProfileForTesting(profile)
        state.profiles = [profile]
        state.isConnected = true
        state.widgetLaunchPendingLinkChanged(link)
        let outcome = await state.prepareWidgetLaunch(link, lease: WidgetLaunchLease(isCurrent: { true }))
        guard case .failed = outcome else { return XCTFail("A known failed read is not a wait") }
        state.laaEmployeeChatLaunchEnded(link, outcome: outcome)
        XCTAssertNotNil(state.laaEmployeeChatPreview.failure)
        XCTAssertNil(state.activeSessionId)
        XCTAssertEqual(reads, 1)
    }

    func testReasoningOptsInOnlyOnCreateAndEveryResumeWhenAdvertised() async throws {
        let capability = ["reasoning_delta_optin": true]
        for (ready, reply, expected) in [([:], [:], false), (capability, [:], true), ([:], capability, true)] {
            let (client, socket) = try await connect(capabilities: ready, capabilityReply: reply)
            defer { client.disconnect() }
            let create = Task { try await client.createSession() }
            let createRequest = try await request("session.create", socket)
            XCTAssertEqual((createRequest["params"] as? [String: Any])?["include_reasoning_deltas"] as? Bool,
                           expected ? true : nil)
            try socket.reply(createRequest, ["session_id": session, "stored_session_id": stored])
            _ = try await create.value
            for occurrence in 1...2 {
                let id = stored
                let resume = Task { try await client.openSession(id) }
                let resumeRequest = try await request("session.resume", socket, occurrence: occurrence)
                XCTAssertEqual((resumeRequest["params"] as? [String: Any])?["include_reasoning_deltas"] as? Bool,
                               expected ? true : nil)
                try socket.reply(resumeRequest, ["session_id": session, "stored_session_id": stored])
                _ = try await resume.value
            }
            XCTAssertFalse(socket.methods.contains("config.set"))
        }
    }

    func testFirstWireEventImmediatelyPublishesReasoningOrWork() async throws {
        for (event, text) in [("reasoning.delta", "first thought"), ("thinking.delta", "working"),
                              ("status.update", "preparing fixture turn"), ("message.start", ""), ("tool.start", "")] {
            let defaults = makeScratchDefaults("LAAChatConnectionTests")
            let state = AppState(defaults: defaults, loadSavedConnection: false,
                                 sessionPresentationCache: SessionPresentationCache(defaults: defaults))
            state.activeSessionId = session
            let (client, socket) = try await connect()
            var observed = false
            var wireArrival = ContinuousClock.now
            client.onEvent = { streamEvent in
                let started = ContinuousClock.now
                state.handleStreamEvent(streamEvent)
                XCTAssertTrue(state.isBusy, event)
                if event == "reasoning.delta" { XCTAssertEqual(state.liveReasoningSegment?.content, text) }
                else { XCTAssertNil(state.liveReasoningSegment, "status must not render as thought") }
                if event == "thinking.delta" || event == "status.update" {
                    XCTAssertEqual(state.liveTurn.thinkingStatus, LAACopy.chatThinking)
                }
                let now = ContinuousClock.now
                let elapsed = wireArrival.duration(to: now)
                XCTAssertLessThan(elapsed, .milliseconds(50))
                print("LAA_PERF first_event=\(event) wire_to_projection=\(elapsed) reducer=\(started.duration(to: now))")
                observed = true
            }
            wireArrival = .now
            try socket.event(frame(event, at: 1, text: text))
            try await wait { observed }
            client.disconnect()
        }
    }

    func testReadyStatusDoesNotStartWorkAndProgressYieldsToThought() async throws {
        let defaults = makeScratchDefaults("LAAChatConnectionTests-status")
        let state = AppState(defaults: defaults, loadSavedConnection: false,
                             sessionPresentationCache: SessionPresentationCache(defaults: defaults))
        state.activeSessionId = session
        state.handleStreamEvent(.statusUpdate(sessionId: session, kind: .other("status"), text: "ready"))
        XCTAssertFalse(state.isBusy)
        state.handleStreamEvent(.statusUpdate(sessionId: "different-chat", kind: .other("lifecycle"), text: "working"))
        XCTAssertFalse(state.isBusy)
        state.handleStreamEvent(.statusUpdate(sessionId: session, kind: .other("lifecycle"), text: "working"))
        XCTAssertTrue(state.isBusy)
        XCTAssertNil(state.liveReasoningSegment)
        state.handleStreamEvent(.reasoningDelta(sessionId: session, text: "first private thought"))
        XCTAssertEqual(state.liveReasoningSegment?.content, "first private thought")
    }

    func testEmptyThinkingDeltaClearsStatusWithoutStartingTurnOrFlushingPendingCompletion() async throws {
        defer { LAAGroupsStore.shared.turnAbandoned() }
        LAAGroupsStore.shared.turnAbandoned()
        let defaults = makeScratchDefaults("LAAChatConnectionTests-empty-thinking")
        let state = AppState(defaults: defaults, loadSavedConnection: false,
                             sessionPresentationCache: SessionPresentationCache(defaults: defaults))
        state.activeSessionId = session

        // While idle, empty/whitespace thinking.delta must not start a turn, promote
        // pending speaker attribution, or release an active server compaction claim.
        state.handleStreamEvent(.statusUpdate(sessionId: session, kind: .compacting, text: "🗜️ compacting"))
        XCTAssertTrue(state.serverCompactingSessionIDs.contains(session))
        LAAGroupsStore.shared.noteSpeaker("laa-cto", sessionID: session)
        for clear in ["", "   \n"] {
            state.handleStreamEvent(.thinkingStatus(sessionId: session, text: clear))
            XCTAssertFalse(state.isBusy)
            XCTAssertEqual(state.turnState, .idle)
            XCTAssertNil(state.liveTurn.thinkingStatus)
            XCTAssertNil(LAAGroupsStore.shared.liveSpeaker)
            XCTAssertTrue(state.serverCompactingSessionIDs.contains(session))
        }

        // Non-empty thinking.delta activates Thinking, promotes attribution, and
        // releases compaction; a mid-turn empty clear drops only thinkingStatus
        // without prematurely marking the running turn idle.
        state.handleStreamEvent(.thinkingStatus(sessionId: session, text: "working"))
        XCTAssertTrue(state.isBusy)
        XCTAssertEqual(state.liveTurn.thinkingStatus, LAACopy.chatThinking)
        XCTAssertEqual(LAAGroupsStore.shared.liveSpeaker, "laa-cto")
        XCTAssertFalse(state.serverCompactingSessionIDs.contains(session))

        state.handleStreamEvent(.thinkingStatus(sessionId: session, text: ""))
        XCTAssertNil(state.liveTurn.thinkingStatus)
        XCTAssertTrue(state.isBusy)

        // Authoritative idle clears liveTurn.thinkingStatus.
        state.handleStreamEvent(.thinkingStatus(sessionId: session, text: "working"))
        state.handleStreamEvent(.sessionInfo(sessionId: session, snapshot: SessionRuntimeSnapshot(object: ["running": .bool(false)])))
        XCTAssertEqual(state.turnState, .idle)
        XCTAssertNil(state.liveTurn.thinkingStatus)

        // During completion drain, a late empty clear must neither flush the pending
        // completion early nor flip the turn back to running.
        state.handleStreamEvent(.messageComplete(sessionId: session, messageId: "m-drain", content: "Done", reasoning: nil))
        XCTAssertEqual(state.streamingText, "Done")
        XCTAssertFalse(state.messages.contains { $0.id == "m-drain" })
        state.handleStreamEvent(.thinkingStatus(sessionId: session, text: ""))
        XCTAssertFalse(state.isBusy)
        XCTAssertNil(state.liveTurn.thinkingStatus)
        XCTAssertFalse(state.messages.contains { $0.id == "m-drain" })
        try await wait { state.messages.contains { $0.id == "m-drain" && $0.content == "Done" } }
        XCTAssertEqual(state.streamingText, "")
    }

    func testLAAChatEventReplaySplitIndexAndResolvedRunningMatrix() {
        let events: [[String: AnyCodable]] = [
            ["session_id": .string(session), "seq": .number(2)],
            ["session_id": .string(session), "seq": .number(3)],
            ["session_id": .string(session), "seq": .number(4)],
        ]
        XCTAssertEqual(LAAChatEventReplay.splitIndex(in: events, firstLiveSequence: nil), 3)
        XCTAssertEqual(LAAChatEventReplay.splitIndex(in: events, firstLiveSequence: 1), 0)
        XCTAssertEqual(LAAChatEventReplay.splitIndex(in: events, firstLiveSequence: 3), 1)
        XCTAssertEqual(LAAChatEventReplay.splitIndex(in: events, firstLiveSequence: 5), 3)

        XCTAssertEqual(LAAChatEventReplay.resolvedRunningAfterReplay(snapshotRunning: false, phase: .running, settledIdleInReplay: false), false)
        XCTAssertEqual(LAAChatEventReplay.resolvedRunningAfterReplay(snapshotRunning: false, phase: .transitional, settledIdleInReplay: false), false)
        XCTAssertEqual(LAAChatEventReplay.resolvedRunningAfterReplay(snapshotRunning: false, phase: .idle, settledIdleInReplay: true), false)
        XCTAssertEqual(LAAChatEventReplay.resolvedRunningAfterReplay(snapshotRunning: true, phase: .transitional, settledIdleInReplay: false), true)
        XCTAssertEqual(LAAChatEventReplay.resolvedRunningAfterReplay(snapshotRunning: true, phase: .idle, settledIdleInReplay: false), true)
        XCTAssertNil(LAAChatEventReplay.resolvedRunningAfterReplay(snapshotRunning: true, phase: .idle, settledIdleInReplay: true))
        XCTAssertEqual(LAAChatEventReplay.resolvedRunningAfterReplay(snapshotRunning: nil, phase: .transitional, settledIdleInReplay: false), false)
        XCTAssertNil(LAAChatEventReplay.resolvedRunningAfterReplay(snapshotRunning: nil, phase: .running, settledIdleInReplay: false))
        XCTAssertNil(LAAChatEventReplay.resolvedRunningAfterReplay(snapshotRunning: false, phase: .unsupported, settledIdleInReplay: false))
    }

    func testReconnectReplayAppliesAuthoritativeIdleAndPreservesNewerLiveTurn() async throws {
        struct UnexpectedFallback: Error {}
        func runScenario(
            _ name: String,
            seedThinking: Bool = false,
            drive: @MainActor (LaneR1Socket, [String: Any]) async throws -> Void,
            verify: @MainActor (AppState) async throws -> Void
        ) async throws {
            let (old, first) = try await connect()
            try await attach(old, first)
            var sawFirst = false
            old.onEvent = { if case .messageDelta = $0 { sawFirst = true } }
            try first.event(frame("message.delta", at: 1, text: "1"))
            try await wait { sawFirst }
            first.drop()
            try await wait { !old.isConnected }

            let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
            let profile = "laa-monet"
            let defaults = makeScratchDefaults("LAAChatConnectionTests-replay-\(name)")
            let freshTransport = LaneR1Transport()
            var ops = ChatResumeLifecycleOperations()
            ops.mintTicket = { _ in "fresh-ticket" }
            ops.makeTransport = { freshTransport }
            ops.loadCatalog = { _, _ in [self.employeeRow(profile: profile)] }
            ops.loadProfiles = {}
            ops.loadBotRoster = {}
            ops.refreshContext = { _, _ in }
            ops.openSession = { _, _, _ in
                XCTFail("Expected delta replay without fallback openSession in \(name)")
                throw UnexpectedFallback()
            }
            let state = AppState(
                defaults: defaults,
                loadSavedConnection: false,
                dashboardRegistry: .init(activeDashboardID: dashboard.id, dashboards: [dashboard]),
                chatResumeLifecycleOperations: ops,
                sessionPresentationCache: SessionPresentationCache(defaults: defaults)
            )
            defer {
                state.client?.disconnect()
                old.disconnect()
                KeychainHelper.clearConnection(dashboardID: dashboard.id)
                LAAGroupsStore.shared.turnAbandoned()
            }
            _ = state.handleScenePhase(.active)
            state.deviceConditionsChanged(.init(pathSatisfied: true))
            state.showLogin = false
            state.setActiveProfileForTesting(profile)
            state.profiles = [profile]
            state.sessions = [employeeRow(profile: profile)]
            state.connection = old.connection
            state.client = old
            state.activeSessionId = session
            if seedThinking {
                state.handleStreamEvent(.thinkingStatus(sessionId: session, text: "working"))
            }

            let reconnecting = Task { @MainActor in
                await state.reconnectForRetry(purpose: .preserveCurrent)
            }
            try await self.wait { freshTransport.open != nil }
            freshTransport.open?(freshTransport.socket)
            try freshTransport.socket.event(["type": "gateway.ready", "payload": [
                "replay_epoch": self.epoch,
                "reasoning_delta_optin": false,
            ]])
            let activate = try await self.request("session.activate", freshTransport.socket)
            try await drive(freshTransport.socket, activate)
            await reconnecting.value
            try await verify(state)
        }

        // 1. Pre-activation thinking.delta + authoritative idle snapshot settles idle and clears stale.
        try await runScenario("pre-activation-thinking-idle", drive: { socket, activate in
            try socket.reply(activate, ["session_id": session, "running": false])
            let since = try await request("session.events.since", socket)
            try socket.reply(since, [
                "epoch": epoch, "latest_seq": 2, "truncated": false,
                "events": [frame("thinking.delta", at: 2, text: "working")],
            ])
        }, verify: { state in
            XCTAssertEqual(state.turnState, .idle)
            XCTAssertNil(state.liveTurn.thinkingStatus)
            XCTAssertFalse(state.turnStateIsStale)
        })

        // 2. Empty replay with pre-disconnect thinkingStatus + authoritative idle clears thinkingStatus.
        try await runScenario("empty-replay-clears-thinking", seedThinking: true, drive: { socket, activate in
            try socket.reply(activate, ["session_id": session, "running": false])
            let since = try await request("session.events.since", socket)
            try socket.reply(since, [
                "epoch": epoch, "latest_seq": 1, "truncated": false,
                "events": [],
            ])
        }, verify: { state in
            XCTAssertEqual(state.turnState, .idle)
            XCTAssertNil(state.liveTurn.thinkingStatus)
            XCTAssertFalse(state.turnStateIsStale)
        })

        // 3. Replayed completion + trailing empty thinking clear stays idle, clears stale, and drains reply.
        try await runScenario("completion-plus-empty-clear", drive: { socket, activate in
            try socket.reply(activate, ["session_id": session, "running": false])
            let since = try await request("session.events.since", socket)
            try socket.reply(since, [
                "epoch": epoch, "latest_seq": 4, "truncated": false,
                "events": [
                    frame("thinking.delta", at: 2, text: "working"),
                    ["type": "message.complete", "session_id": session, "seq": 3,
                     "payload": ["message_id": "m-rc", "content": "Hi"]],
                    frame("thinking.delta", at: 4, text: ""),
                ],
            ])
        }, verify: { state in
            XCTAssertEqual(state.turnState, .idle)
            XCTAssertNil(state.liveTurn.thinkingStatus)
            XCTAssertFalse(state.turnStateIsStale)
            try await wait { state.messages.contains { $0.id == "m-rc" && $0.content == "Hi" } }
        })

        // 4. Stale duplicate seq <= cursor arriving after activation must not push older replay past snapshot.
        try await runScenario("stale-dup-after-activation", drive: { socket, activate in
            try socket.reply(activate, ["session_id": session, "running": false])
            let since = try await request("session.events.since", socket)
            try socket.event(frame("message.delta", at: 1, text: "dup"))
            try socket.reply(since, [
                "epoch": epoch, "latest_seq": 2, "truncated": false,
                "events": [frame("thinking.delta", at: 2, text: "old")],
            ])
        }, verify: { state in
            XCTAssertEqual(state.turnState, .idle)
            XCTAssertNil(state.liveTurn.thinkingStatus)
            XCTAssertFalse(state.turnStateIsStale)
        })

        // 5. Newer live turn arriving immediately after activation(running: false) survives snapshot.
        try await runScenario("newer-live-turn-wins", drive: { socket, activate in
            try socket.reply(activate, ["session_id": session, "running": false])
            try socket.event(frame("message.start", at: 3, text: ""))
            let since = try await request("session.events.since", socket)
            try socket.event(frame("thinking.delta", at: 4, text: "new turn"))
            try socket.reply(since, [
                "epoch": epoch, "latest_seq": 3, "truncated": false,
                "events": [
                    frame("thinking.delta", at: 2, text: "old"),
                    frame("message.start", at: 3, text: ""),
                ],
            ])
        }, verify: { state in
            XCTAssertEqual(state.turnState, .running)
            XCTAssertEqual(state.liveTurn.thinkingStatus, LAACopy.chatThinking)
            XCTAssertFalse(state.turnStateIsStale)
        })

        // A new turn stamped after the snapshot may arrive before its RPC reply,
        // or only through the subsequent replay batch. Neither can be erased.
        for early in [true, false] {
            try await runScenario("snapshot-race-\(early)", drive: { socket, activate in
                let first = frame("message.start", at: 3, text: "")
                if early { try socket.event(first) }
                try socket.reply(activate, ["session_id": session, "running": false, "latest_seq": 2])
                let since = try await request("session.events.since", socket)
                try socket.reply(since, [
                    "epoch": epoch, "latest_seq": 3, "truncated": false,
                    "events": [frame("thinking.delta", at: 2, text: "old"), first],
                ])
            }, verify: { state in
                XCTAssertEqual(state.turnState, .running)
                XCTAssertNil(state.liveTurn.thinkingStatus)
                XCTAssertFalse(state.turnStateIsStale)
            })
        }

        // 6. Pre-activation terminal message.complete with activation(running: true) does not resurrect running.
        try await runScenario("terminal-replay-beats-running-snapshot", drive: { socket, activate in
            try socket.reply(activate, ["session_id": session, "running": true])
            let since = try await request("session.events.since", socket)
            try socket.reply(since, [
                "epoch": epoch, "latest_seq": 2, "truncated": false,
                "events": [[
                    "type": "message.complete", "session_id": session, "seq": 2,
                    "payload": ["message_id": "m-settled", "content": "Settled"],
                ]],
            ])
        }, verify: { state in
            XCTAssertEqual(state.turnState, .idle)
            XCTAssertNil(state.liveTurn.thinkingStatus)
            XCTAssertFalse(state.turnStateIsStale)
            try await wait { state.messages.contains { $0.id == "m-settled" && $0.content == "Settled" } }
        })

        // 7. Live message.complete arriving after activation(running: true) settles idle.
        try await runScenario("live-complete-after-running-snapshot", drive: { socket, activate in
            try socket.reply(activate, ["session_id": session, "running": true])
            let since = try await request("session.events.since", socket)
            try socket.event([
                "type": "message.complete", "session_id": session, "seq": 3,
                "payload": ["message_id": "m-live-done", "content": "Live"],
            ])
            try socket.reply(since, [
                "epoch": epoch, "latest_seq": 2, "truncated": false,
                "events": [frame("message.delta", at: 2, text: "Li")],
            ])
        }, verify: { state in
            XCTAssertEqual(state.turnState, .idle)
            XCTAssertNil(state.liveTurn.thinkingStatus)
            XCTAssertFalse(state.turnStateIsStale)
            try await wait { state.messages.contains { $0.id == "m-live-done" && $0.content == "Live" } }
        })
    }

    func testReconnectMergesBufferedAndReplayedDeltasAndOpenRequestsOnce() async throws {
        for cut in 1...3 {
            let (old, first) = try await connect()
            try await attach(old, first)
            var text = ""
            old.onEvent = { if case .messageDelta(_, let delta) = $0 { text += delta } }
            for sequence in 1...cut {
                try first.event(frame("message.delta", at: sequence, text: "\(sequence)"))
            }
            try await wait { text.count == cut }
            first.drop()
            try await wait { !old.isConnected }
            let cursor = try XCTUnwrap(old.laaReplayCursor(for: session))
            XCTAssertEqual(cursor.sequence, cut)

            let optedIn = cut == 2
            let (next, second) = try await connect(capabilities: optedIn ? ["reasoning_delta_optin": true] : [:])
            var clarify = 0
            next.onEvent = {
                if case .messageDelta(_, let delta) = $0 { text += delta }
                if case .clarify = $0 { clarify += 1 }
            }
            let runtimeID = session
            let durableID = stored
            let reattach = Task { await next.laaReplaySession(runtimeID, from: cursor, storedID: durableID,
                                                               profile: nil, isCurrent: { true }) }
            let activate = try await request(optedIn ? "session.resume" : "session.activate", second)
            let attachParams = try XCTUnwrap(activate["params"] as? [String: Any])
            XCTAssertEqual(attachParams["omit_messages"] as? Bool, true)
            XCTAssertEqual(attachParams["include_reasoning_deltas"] as? Bool, optedIn ? true : nil)
            XCTAssertEqual(attachParams["session_id"] as? String, optedIn ? stored : session)
            try second.reply(activate, ["session_id": session, "running": true])
            let since = try await request("session.events.since", second)
            XCTAssertEqual((since["params"] as? [String: Any])?["last_seen"] as? Int, cut)
            // Live 5 raced the snapshot, live 4 duplicates the last replay frame.
            try second.event(frame("message.delta", at: 5, text: "5"))
            try second.event(frame("message.delta", at: 4, text: "4"))
            let open: [String: Any] = ["jsonrpc": "2.0", "id": "srq-fixture", "method": "clarify",
                                      "params": ["session_id": session, "question": "Fixture question?"]]
            try second.deliver(open)
            try second.reply(since, ["epoch": epoch, "latest_seq": 5, "truncated": false,
                                    "events": ((cut + 1)...4).map { frame("message.delta", at: $0, text: "\($0)") },
                                    "open_requests": [open]])
            let result = await reattach.value
            XCTAssertEqual(result?.running, true)
            try second.event(frame("message.delta", at: 5, text: "duplicate"))
            try second.event(frame("message.delta", at: 6, text: "6"))
            try await wait { text.hasSuffix("6") }
            XCTAssertEqual(text, "123456", "disconnect after \(cut)")
            XCTAssertEqual(clarify, 1)
            XCTAssertFalse(second.methods.contains("prompt.submit"))
            XCTAssertFalse(second.methods.contains("config.set"))
            next.disconnect()
        }
    }

    func testTruncatedRingEpochChangeAndGapRefusePartialReplay() async throws {
        for variant in ["truncated", "changedEpoch", "gap"] {
            let (client, socket) = try await connect()
            var text = ""
            client.onEvent = { if case .messageDelta(_, let delta) = $0 { text += delta } }
            let runtimeID = session
            let cursor = LAAChatEventReplay.Cursor(epoch: epoch, sequence: 1)
            let reattach = Task { await client.laaReplaySession(runtimeID, from: cursor, storedID: nil,
                                                                 profile: nil, isCurrent: { true }) }
            try socket.reply(try await request("session.activate", socket), ["session_id": session, "running": true])
            try socket.reply(try await request("session.events.since", socket), [
                "epoch": variant == "changedEpoch" ? "epoch-b" : epoch,
                "latest_seq": 3, "truncated": variant == "truncated",
                "events": [frame("message.delta", at: variant == "gap" ? 3 : 2, text: "must not apply")],
            ])
            let result = await reattach.value
            XCTAssertNil(result, variant)
            XCTAssertEqual(text, "", variant)
            XCTAssertFalse(socket.methods.contains("prompt.submit"))
            client.disconnect()
        }
    }

    func testContextWaitsForAttachmentAndRetriesOnlyOnceAfterNotInMemory() async throws {
        let (client, socket) = try await connect()
        do { _ = try await client.contextBreakdown(session); XCTFail("only a live attachment may read context") }
        catch { XCTAssertFalse(socket.methods.contains("session.context_breakdown")) }
        try await attach(client, socket)
        let runtimeID = session
        let read = Task { try await client.contextBreakdown(runtimeID, canReattach: { true }, adoptReattached: { _ in true }) }
        let first = try await request("session.context_breakdown", socket)
        try socket.deliver(["id": try XCTUnwrap(first["id"]), "jsonrpc": "2.0",
                            "error": ["code": 4001, "message": "not in memory"]])
        let resume = try await request("session.resume", socket, occurrence: 2)
        XCTAssertEqual((resume["params"] as? [String: Any])?["session_id"] as? String, stored)
        try socket.reply(resume, ["session_id": "fixture-rebound", "stored_session_id": stored])
        let second = try await request("session.context_breakdown", socket, occurrence: 2)
        XCTAssertEqual((second["params"] as? [String: Any])?["session_id"] as? String, "fixture-rebound")
        try socket.reply(second, [:])
        _ = try await read.value
        XCTAssertEqual(socket.methods.filter { $0 == "session.context_breakdown" }.count, 2)
        client.disconnect()
    }

    func testHermesClientConnectCancellationAndBoundedTimeoutTearDownWedgedSocketImmediately() async throws {
        // 1. Cooperative task cancellation must abort a wedged handshake immediately.
        let cancelTransport = LaneR1Transport()
        let cancelClient = HermesClient(
            connection: .init(baseUrl: "https://r1.invalid", ticket: "fixture-cancel"),
            profile: "laa-monet",
            transportFactory: { cancelTransport },
            socketOpenTimeout: 10,
            monitorsPath: false
        )
        let startedCancel = ContinuousClock.now
        let connectTask = Task { try await cancelClient.connect() }
        try await wait { cancelTransport.open != nil }
        connectTask.cancel()
        do {
            try await connectTask.value
            XCTFail("Cancelling a wedged connect must throw CancellationError")
        } catch is CancellationError {
            // expected
        }
        XCTAssertLessThan(startedCancel.duration(to: .now), .seconds(2))
        XCTAssertTrue(cancelTransport.socket.cancelled, "Half-open socket must be torn down on cancel")
        XCTAssertFalse(cancelClient.isConnected)

        // 2. Bounded open timeout fails fast and tears down the half-open socket.
        let timeoutTransport = LaneR1Transport()
        let timeoutClient = HermesClient(
            connection: .init(baseUrl: "https://r1.invalid", ticket: "fixture-timeout"),
            profile: "laa-monet",
            transportFactory: { timeoutTransport },
            socketOpenTimeout: 0.15,
            monitorsPath: false
        )
        let startedTimeout = ContinuousClock.now
        do {
            try await timeoutClient.connect()
            XCTFail("An unanswered handshake must time out within socketOpenTimeout")
        } catch HermesError.timeout {
            // expected
        }
        XCTAssertLessThan(startedTimeout.duration(to: .now), .seconds(2))
        XCTAssertTrue(timeoutTransport.socket.cancelled)
        XCTAssertFalse(timeoutClient.isConnected)
    }

    func testManualReconnectInterruptsWedgedConnectingAttemptAndIgnoresLateStaleFailure() async throws {
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let defaults = makeScratchDefaults("LAAChatConnectionTests-manual-reconnect")
        var mintAttempt = 0
        var releaseWedgedMint: CheckedContinuation<String, Error>?
        var wedgedMintStarted = false
        var scheduledReconnects = 0
        var ops = ChatResumeLifecycleOperations()
        ops.connectClient = { _ in }
        ops.loadCatalog = { _, _ in [self.employeeRow(profile: "laa-monet")] }
        ops.mintTicket = { _ in
            mintAttempt += 1
            if mintAttempt == 1 {
                return try await withCheckedThrowingContinuation { continuation in
                    releaseWedgedMint = continuation
                    wedgedMintStarted = true
                }
            }
            return "fresh-ticket-\(mintAttempt)"
        }
        ops.openSession = { _, sessionID, _ in
            SessionResumeResult(
                sessionId: sessionID,
                storedSessionId: self.stored,
                messages: [],
                snapshot: SessionRuntimeSnapshot(object: ["running": .bool(false)])
            )
        }
        ops.refreshContext = { _, _ in }
        ops.loadProfiles = {}
        ops.loadBotRoster = {}
        let state = AppState(
            defaults: defaults,
            loadSavedConnection: false,
            dashboardRegistry: .init(activeDashboardID: dashboard.id, dashboards: [dashboard]),
            reconnectScheduler: { _, _ in
                scheduledReconnects += 1
                return {}
            },
            chatResumeLifecycleOperations: ops,
            sessionPresentationCache: SessionPresentationCache(defaults: defaults)
        )
        _ = state.handleScenePhase(.active)
        state.deviceConditionsChanged(.init(pathSatisfied: true))
        state.showLogin = false
        state.setActiveProfileForTesting("laa-monet")
        let wedgedClient = HermesClient(
            connection: .init(baseUrl: dashboard.normalizedURL, ticket: "stale-ticket"),
            profile: "laa-monet",
            transportFactory: { LaneR1Transport() },
            monitorsPath: false
        )
        state.connection = wedgedClient.connection
        state.client = wedgedClient
        state.activeSessionId = stored

        // Start a wedged reconnect stuck in "接続中…" during ticket minting.
        let wedgedTask = Task { @MainActor in
            await state.reconnectForRetry(purpose: .preserveCurrent)
        }
        try await wait { wedgedMintStarted }
        XCTAssertTrue(state.isConnecting)

        // User taps 再接続: must immediately supersede the wedged attempt and connect.
        await state.reconnect()
        XCTAssertTrue(state.isConnected)
        XCTAssertFalse(state.isConnecting)
        XCTAssertEqual(state.connection?.ticket, "fresh-ticket-2")
        XCTAssertEqual(scheduledReconnects, 0)

        // Late failure from the superseded wedged mint must be completely ignored.
        releaseWedgedMint?.resume(throwing: URLError(.timedOut))
        await wedgedTask.value
        XCTAssertTrue(state.isConnected, "Stale failure must not mark healthy connection disconnected")
        XCTAssertFalse(state.isConnecting)
        XCTAssertEqual(state.connection?.ticket, "fresh-ticket-2")
        XCTAssertEqual(scheduledReconnects, 0, "Stale failure must not arm rogue backoff")
    }

    func testLAARetryEmployeeChatForcesReconnectWhenWedgedInConnecting() async throws {
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let profile = "laa-monet"
        let workspace = WidgetWorkspaceID(dashboardID: dashboard.id, profile: profile)
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
        let defaults = makeScratchDefaults("LAAChatConnectionTests-retry-wedged")
        var mintAttempt = 0
        var releaseWedgedMint: CheckedContinuation<String, Error>?
        var wedgedMintStarted = false
        let freshTransport = LaneR1Transport()
        var ops = ChatResumeLifecycleOperations()
        ops.loadCatalog = { _, _ in [self.employeeRow(profile: profile)] }
        ops.mintTicket = { _ in
            mintAttempt += 1
            if mintAttempt == 1 {
                return try await withCheckedThrowingContinuation { continuation in
                    releaseWedgedMint = continuation
                    wedgedMintStarted = true
                }
            }
            return "recovered-ticket-\(mintAttempt)"
        }
        ops.openSession = { _, sessionID, _ in
            SessionResumeResult(
                sessionId: sessionID,
                storedSessionId: self.stored,
                messages: [],
                snapshot: SessionRuntimeSnapshot(object: ["running": .bool(false)])
            )
        }
        ops.refreshContext = { _, _ in }
        ops.makeTransport = { freshTransport }
        ops.loadProfiles = {}
        ops.loadBotRoster = {}
        let state = AppState(
            defaults: defaults,
            loadSavedConnection: false,
            dashboardRegistry: .init(activeDashboardID: dashboard.id, dashboards: [dashboard]),
            chatResumeLifecycleOperations: ops,
            sessionPresentationCache: SessionPresentationCache(defaults: defaults)
        )
        _ = state.handleScenePhase(.active)
        state.deviceConditionsChanged(.init(pathSatisfied: true))
        state.showLogin = false
        state.setActiveProfileForTesting(profile)
        state.profiles = [profile]
        state.connection = HermesConnection(baseUrl: dashboard.normalizedURL, ticket: "old-ticket")

        // Wedge transport inside reconnectForRetry (isConnecting == true).
        let wedgedTask = Task { @MainActor in
            await state.reconnectForRetry(purpose: .preserveCurrent)
        }
        try await wait { wedgedMintStarted }
        XCTAssertTrue(state.isConnecting)

        // Open All Staff while wedged: opening screen sits waiting.
        XCTAssertTrue(state.routeWidgetLaunchURL(link.url))
        XCTAssertEqual(state.laaOpeningEmployeeChat, profile)

        // Tap 接続を再試行: must tear down the wedged attempt and open a fresh socket.
        state.laaRetryEmployeeChat()
        try await wait { freshTransport.open != nil }
        freshTransport.open?(freshTransport.socket)
        try await wait { state.isConnected && state.laaOpeningEmployeeChat == nil }
        XCTAssertEqual(state.connection?.ticket, "recovered-ticket-2")

        releaseWedgedMint?.resume(throwing: URLError(.timedOut))
        await wedgedTask.value
        XCTAssertTrue(state.isConnected)
        state.client?.disconnect()
    }

    /// S8: an open that failed while the dashboard was restarting resumes on
    /// the next socket the automatic reconnect opens, with no tap and no
    /// third ticket (a third ticket would mean the resume dropped the new
    /// socket).
    func testAnOpenThatMissedARestartOpensOnTheNextSocketWithoutATap() async throws {
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let profile = "laa-monet"
        let workspace = WidgetWorkspaceID(dashboardID: dashboard.id, profile: profile)
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
        let defaults = makeScratchDefaults("LAAChatConnectionTests-open-missed-restart")
        var mints = 0
        let transport = LaneR1Transport()
        var timers: [@MainActor () async -> Void] = []
        var ops = ChatResumeLifecycleOperations()
        ops.loadCatalog = { _, _ in [self.employeeRow(profile: profile)] }
        ops.mintTicket = { _ in
            mints += 1
            if mints == 1 { throw URLError(.cannotConnectToHost) }
            return "ticket-\(mints)"
        }
        ops.openSession = { _, sessionID, _ in
            SessionResumeResult(
                sessionId: sessionID,
                storedSessionId: self.stored,
                messages: [],
                snapshot: SessionRuntimeSnapshot(object: ["running": .bool(false)])
            )
        }
        ops.refreshContext = { _, _ in }
        ops.makeTransport = { transport }
        ops.loadProfiles = {}
        ops.loadBotRoster = {}
        let state = AppState(
            defaults: defaults,
            loadSavedConnection: false,
            dashboardRegistry: .init(activeDashboardID: dashboard.id, dashboards: [dashboard]),
            reconnectScheduler: { _, operation in
                timers.append(operation)
                return {}
            },
            chatResumeLifecycleOperations: ops,
            sessionPresentationCache: SessionPresentationCache(defaults: defaults)
        )
        _ = state.handleScenePhase(.active)
        state.deviceConditionsChanged(.init(pathSatisfied: true))
        state.showLogin = false
        state.setActiveProfileForTesting(profile)
        state.profiles = [profile]
        state.connection = HermesConnection(baseUrl: dashboard.normalizedURL, ticket: "old-ticket")
        state.gatewayReadinessProbe = { _ in true }

        XCTAssertTrue(state.routeWidgetLaunchURL(link.url))
        try await wait { state.laaEmployeeChatPreview.failure != nil }
        XCTAssertNil(state.laaEmployeeChatPreview.queuedSend)
        XCTAssertTrue(state.laaEmployeeOpenAwaitsReconnect, "no Retry on screen")

        let retry = Task { @MainActor in await timers.last?() }
        try await wait { transport.open != nil }
        transport.open?(transport.socket)
        try await wait { state.isConnected && state.laaOpeningEmployeeChat == nil }
        await retry.value
        XCTAssertEqual(mints, 2, "a third ticket means the resume dropped the new socket (S8)")
        XCTAssertFalse(transport.socket.cancelled)
        state.client?.disconnect()
    }

    // MARK: - Employee open recovery after a transport loss (S3/S4)

    private func makeEmployeeOpenState(_ name: String, dashboard: SavedDashboard, profile: String) -> AppState {
        let defaults = makeScratchDefaults(name)
        let state = AppState(
            defaults: defaults,
            loadSavedConnection: false,
            dashboardRegistry: .init(activeDashboardID: dashboard.id, dashboards: [dashboard]),
            sessionPresentationCache: SessionPresentationCache(defaults: defaults)
        )
        state.showLogin = false
        state.setActiveProfileForTesting(profile)
        state.connection = HermesConnection(baseUrl: dashboard.normalizedURL, ticket: "old-ticket")
        return state
    }

    private func beginEmployeeOpen(_ state: AppState, link: WidgetLaunchLink, workspace: WidgetWorkspaceID) {
        state.widgetLaunchPendingLinkChanged(link)
        state.laaEmployeeChatPreview.begin(workspace: workspace, directory: FileManager.default.temporaryDirectory, preferredSessionID: stored)
    }

    /// S3: a failed open while the saved connection is down resumes by itself.
    func testAFailedEmployeeOpenWhileDisconnectedResumesAfterReconnect() throws {
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let profile = "laa-monet"
        let workspace = WidgetWorkspaceID(dashboardID: dashboard.id, profile: profile)
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
        let state = makeEmployeeOpenState("LAAChatConnectionTests-open-ended-1", dashboard: dashboard, profile: profile)
        state.isConnected = false
        beginEmployeeOpen(state, link: link, workspace: workspace)
        state.laaEmployeeChatLaunchEnded(link, outcome: .failed(LAAEmployeeChatPreview.unavailable))
        XCTAssertTrue(state.laaEmployeeChatPreview.recoversAfterTransportLoss)
    }

    /// The same failure while connected is not a transport loss: Retry shows.
    func testAFailedEmployeeOpenWhileConnectedOffersRetry() throws {
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let profile = "laa-monet"
        let workspace = WidgetWorkspaceID(dashboardID: dashboard.id, profile: profile)
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
        let state = makeEmployeeOpenState("LAAChatConnectionTests-open-ended-2", dashboard: dashboard, profile: profile)
        state.isConnected = true
        beginEmployeeOpen(state, link: link, workspace: workspace)
        state.laaEmployeeChatLaunchEnded(link, outcome: .failed(LAAEmployeeChatPreview.unavailable))
        XCTAssertFalse(state.laaEmployeeChatPreview.recoversAfterTransportLoss)
        XCTAssertFalse(state.laaEmployeeOpenAwaitsReconnect, "the Retry button shows")
    }

    /// S4: the socket dropping after that failed open lets it resume.
    func testASocketDropAfterAFailedEmployeeOpenLetsItResume() throws {
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let profile = "laa-monet"
        let workspace = WidgetWorkspaceID(dashboardID: dashboard.id, profile: profile)
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
        let state = makeEmployeeOpenState("LAAChatConnectionTests-open-ended-3", dashboard: dashboard, profile: profile)
        state.isConnected = true
        beginEmployeeOpen(state, link: link, workspace: workspace)
        state.laaEmployeeChatLaunchEnded(link, outcome: .failed(LAAEmployeeChatPreview.unavailable))
        XCTAssertFalse(state.laaEmployeeChatPreview.recoversAfterTransportLoss)
        state.handleDisconnectForTesting()
        XCTAssertTrue(state.laaEmployeeChatPreview.recoversAfterTransportLoss)
    }

    /// A sign-in failure never resumes an open by itself: the owner signs in.
    func testASignInFailureNeverResumesAnEmployeeOpen() throws {
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let profile = "laa-monet"
        let workspace = WidgetWorkspaceID(dashboardID: dashboard.id, profile: profile)
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
        let state = makeEmployeeOpenState("LAAChatConnectionTests-open-ended-4", dashboard: dashboard, profile: profile)
        state.isConnected = false
        state.lastConnectionFailure = .loginRequired
        beginEmployeeOpen(state, link: link, workspace: workspace)
        state.laaEmployeeChatLaunchEnded(link, outcome: .failed(LAAEmployeeChatPreview.unavailable))
        XCTAssertFalse(state.laaEmployeeChatPreview.recoversAfterTransportLoss)
        XCTAssertTrue(state.laaOffersManualReconnect)
    }

    /// A dismissed open is not reopened by the next reconnect.
    func testADismissedEmployeeOpenIsNotReopenedByAReconnect() throws {
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let profile = "laa-monet"
        let workspace = WidgetWorkspaceID(dashboardID: dashboard.id, profile: profile)
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil))
        let state = makeEmployeeOpenState("LAAChatConnectionTests-open-ended-5", dashboard: dashboard, profile: profile)
        state.isConnected = false
        beginEmployeeOpen(state, link: link, workspace: workspace)
        state.laaEmployeeChatLaunchEnded(link, outcome: .failed(LAAEmployeeChatPreview.unavailable))
        XCTAssertTrue(state.laaEmployeeChatPreview.recoversAfterTransportLoss)
        state.laaDismissEmployeeChatPreview()
        state.isConnected = true
        XCTAssertNil(state.laaEmployeeChatPreview.failure)
        XCTAssertNil(state.laaOpeningEmployeeChat)
    }

    /// Owner, 2026-12-04: a widget's Chat opens All Staff whichever
    /// employee it shows, never Monet's 1:1 or the employee's own chat, both
    /// with the groups list already read (warm) and read on demand (cold).
    func testWidgetChatOpensAllStaffWhicheverEmployeeIsShown() async throws {
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let groups = LAAGroupsStore.shared
        let priorDashboardID = groups.dashboardID
        let cacheKey = "laa.groups.listing.v1"
        let priorCache = UserDefaults.standard.object(forKey: cacheKey)
        defer {
            UserDefaults.standard.set(priorCache, forKey: cacheKey)
            groups.restore(dashboardID: priorDashboardID ?? UUID())
        }
        let allStaff = LAAGroup(id: LAAGroup.allStaffID, kind: .allStaff, name: "All Staff",
                                members: [LAAGroup.monet, "laa-argus"], main: LAAGroup.monet, context: "", sessionID: "all-staff-stored")
        let groupsReply: [String: Any] = [
            "groups": [["id": LAAGroup.allStaffID, "kind": "all_staff", "name": "All Staff", "members": [LAAGroup.monet, "laa-argus"],
                        "main": LAAGroup.monet, "context": "", "session_id": "all-staff-stored"]],
            "direct": [LAAGroup.monet: "direct-monet"],
        ]
        for (shown, cold) in [("laa-argus", false), ("laa-cto", true), ("laa-monet-uncensored", false)] {
            UserDefaults.standard.removeObject(forKey: cacheKey)
            if cold {
                groups.restore(dashboardID: UUID())
                XCTAssertNil(groups.listing)
            } else {
                groups.adopt(LAAGroupsListing(groups: [allStaff], direct: [LAAGroup.monet: "direct-monet"]), dashboardID: dashboard.id)
            }
            let snapshot = WidgetSnapshot(appLanguage: "ja", currentWorkspaceID: WidgetWorkspaceID(dashboardID: dashboard.id, profile: shown),
                                          workspaces: [])
            let link = try XCTUnwrap(WidgetLaunchLink(url: LAAEmployeeWidgetLinks.chat(snapshot: snapshot).url))
            let workspace = try XCTUnwrap(link.workspace)
            let defaults = makeScratchDefaults("LAAChatConnectionTests-widget-all-staff-\(shown)")
            let state = AppState(defaults: defaults, loadSavedConnection: false,
                                 dashboardRegistry: .init(activeDashboardID: dashboard.id, dashboards: [dashboard]),
                                 sessionPresentationCache: SessionPresentationCache(defaults: defaults))
            state.setActiveProfileForTesting(LAAGroup.monet)
            let (client, socket) = try await connect(profile: LAAGroup.monet, capabilities: ["laa_groups": true])
            state.client = client
            state.connection = client.connection
            state.isConnected = true
            // Monet's 1:1 is the newest chat: a fallback would pick it.
            state.sessions = [employeeRow(profile: LAAGroup.monet, durableID: "direct-monet")]
            state.widgetSettledCatalogOwner = workspace
            let result = OutcomeBox()
            let performing = Task { @MainActor in
                result.outcome = await state.performWidgetLaunch(link, lease: WidgetLaunchLease(isCurrent: { true }))
            }
            // Answer the gateway: the groups list, the All Staff resume, and
            // no optional reads (an older gateway's method-not-found).
            var answered = Set<Int>()
            var resumed: [String] = []
            let deadline = ContinuousClock.now + .seconds(20)
            while ContinuousClock.now < deadline {
                for request in socket.requests {
                    guard let id = request["id"] as? Int, !answered.contains(id), let method = request["method"] as? String else { continue }
                    switch method {
                    case "laa.groups.list":
                        answered.insert(id)
                        try socket.reply(request, groupsReply)
                    case "session.resume":
                        answered.insert(id)
                        resumed.append(((request["params"] as? [String: Any])?["session_id"] as? String) ?? "")
                        try socket.reply(request, ["session_id": session, "stored_session_id": "all-staff-stored", "running": false])
                    case "client.capabilities", "ping":
                        continue
                    default:
                        answered.insert(id)
                        try socket.deliver(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]])
                    }
                }
                if result.outcome != nil { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertEqual(result.outcome, .handled, shown)
            XCTAssertEqual(resumed, ["all-staff-stored"], "\(shown): Chat resumes All Staff only")
            XCTAssertEqual(socket.methods.contains("laa.groups.list"), cold, "\(shown): the list is read only when not known")
            XCTAssertFalse(socket.methods.contains("session.create"), shown)
            XCTAssertEqual(state.activeProfile, LAAGroup.monet, shown)
            performing.cancel()
            state.client = nil
            client.disconnect()
        }
    }

    /// A gateway with one configured route per profile, as Hermes keeps it: a
    /// pick changes the picking conversation's profile, and every conversation
    /// of that profile runs and reports it.
    @MainActor private final class RouteGateway {
        struct Route: Equatable { var model: String, provider: String }
        static let monet = LAAGroup.monet, uncensored = "laa-monet-uncensored", member = "laa-argus"
        let socket: LaneR1Socket
        var routes: [String: Route] = [
            RouteGateway.monet: Route(model: "gemini-4-neon", provider: "laa-pi"),
            RouteGateway.uncensored: Route(model: "laa-colab-open-llm", provider: RouteGateway.uncensored),
            RouteGateway.member: Route(model: "gemini-4-neon", provider: "laa-pi"),
        ]
        var profileOf: [String: String] = ["rt-direct": RouteGateway.monet, "rt-staff": RouteGateway.monet,
                                           "rt-uncensored": RouteGateway.uncensored]
        /// The route each submitted prompt ran on, by conversation.
        private(set) var ran: [(session: String, route: Route)] = []
        private(set) var created: [[String: Any]] = []
        private(set) var prompts: [[String: Any]] = []
        private var answered = Set<Int>()
        private var pump: Task<Void, Never>?

        init(_ socket: LaneR1Socket) { self.socket = socket }

        func start() {
            pump = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    do { try self?.answer() } catch { XCTFail("Fixture reply failed: \(error)") }
                    try? await Task.sleep(for: .milliseconds(2))
                }
            }
        }
        func stop() { pump?.cancel() }

        private func answer() throws {
            for request in socket.requests {
                guard let id = request["id"] as? Int, !answered.contains(id),
                      let method = request["method"] as? String, method != "client.capabilities" else { continue }
                answered.insert(id)
                let params = request["params"] as? [String: Any] ?? [:]
                let session = params["session_id"] as? String ?? ""
                let owner = profileOf[session]
                switch method {
                case "config.set" where params["key"] as? String == "model":
                    let words = (params["value"] as? String ?? "").components(separatedBy: " ")
                    guard let owner, words.count == 4, words[1] == "--provider", words[3] == "--global" else {
                        XCTFail("Unexpected switch: \(params)")
                        try refuse(id)
                        continue
                    }
                    routes[owner] = Route(model: words[0], provider: words[2])
                    try socket.reply(request, ["key": "model", "value": words[0], "scope": "global"])
                case "model.options":
                    guard let owner, let route = routes[owner] else { try refuse(id); continue }
                    try socket.reply(request, ["model": route.model, "provider": route.provider, "providers": [[String: Any]]()])
                case "laa.groups.set_runtime":
                    let profile = params["profile"] as? String ?? ""
                    routes[profile] = Route(model: params["model"] as? String ?? "", provider: params["provider"] as? String ?? "")
                    try socket.reply(request, params)
                case "laa.groups.member_options":
                    let profile = params["profile"] as? String ?? ""
                    guard let route = routes[profile] else { try refuse(id); continue }
                    try socket.reply(request, ["profile": profile, "model": route.model, "provider": route.provider,
                                               "providers": [[String: Any]]()])
                case "session.create":
                    created.append(params)
                    let runtime = "rt-new-\(created.count)", profile = params["profile"] as? String ?? ""
                    profileOf[runtime] = profile
                    try socket.reply(request, ["session_id": runtime, "stored_session_id": "stored-new-\(created.count)", "profile": profile])
                case "prompt.submit":
                    prompts.append(params)
                    if let owner, let route = routes[owner] { ran.append((session, route)) }
                    try socket.reply(request, ["status": "streaming"])
                default:
                    try refuse(id)
                }
            }
        }

        private func refuse(_ id: Int) throws {
            try socket.deliver(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Method not found"]])
        }
    }

    private func routedState(_ profile: String, _ client: HermesClient, name: String) -> AppState {
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let defaults = makeScratchDefaults("LAAChatConnectionTests-\(name)")
        let state = AppState(defaults: defaults, loadSavedConnection: false,
                             dashboardRegistry: .init(activeDashboardID: dashboard.id, dashboards: [dashboard]),
                             sessionCatalogLoader: { _ in [] },
                             sessionPresentationCache: SessionPresentationCache(defaults: defaults), composerDraftStore: .init())
        _ = state.handleScenePhase(.active)
        state.deviceConditionsChanged(.init(pathSatisfied: true))
        state.showLogin = false
        state.setActiveProfileForTesting(profile)
        state.connection = client.connection
        state.client = client
        state.isConnected = true
        state.profiles = [LAAGroup.monet, RouteGateway.uncensored]
        state.widgetSettledCatalogOwner = WidgetWorkspaceID(dashboardID: dashboard.id, profile: profile)
        return state
    }

    /// The picked model is the one written for the open chat's staff member,
    /// read back, and run by its next prompt: Monet's 1:1, All Staff (Monet
    /// and an addressed member) and the uncensored Monet, which stays apart.
    func testPickedModelIsTheModelRunInMonetAllStaffAndUncensoredChats() async throws {
        let picks: [(runtime: String, durable: String, profile: String, route: RouteGateway.Route)] = [
            ("rt-direct", "direct-monet", RouteGateway.monet, .init(model: "claude-opus-5-6", provider: "anthropic")),
            ("rt-staff", "all-staff-stored", RouteGateway.monet, .init(model: "gpt-6.3-astra", provider: "laa-pi")),
            ("rt-uncensored", "uncensored-stored", RouteGateway.uncensored,
             .init(model: "deepseek-v4.1-flash-abliterated", provider: RouteGateway.uncensored)),
        ]
        for pick in picks {
            let (client, socket) = try await connect(profile: pick.profile)
            let gateway = RouteGateway(socket)
            gateway.start()
            defer { gateway.stop(); client.disconnect() }
            let before = gateway.routes
            let state = routedState(pick.profile, client, name: "picked-\(pick.runtime)")
            defer { state.client = nil }
            state.sessions = [SessionSummary(id: pick.durable, storedSessionId: pick.durable, alternateIds: [pick.runtime],
                                             title: "Fixture", model: "Fixture", updatedLabel: "now", profile: pick.profile,
                                             source: .chat, isActive: true, isArchived: false, lineageRootId: nil)]
            state.activeSessionId = pick.runtime

            let operations = try XCTUnwrap(state.laaChatModelOperations, pick.runtime)
            let outcome = try await operations.setModel(pick.runtime, pick.route.model, pick.route.provider, false)
            XCTAssertEqual(outcome.model, pick.route.model, pick.runtime)
            XCTAssertFalse(outcome.confirmRequired, pick.runtime)
            let shown = try await operations.options(pick.runtime)
            XCTAssertEqual(shown.model, pick.route.model, pick.runtime)
            XCTAssertEqual(shown.provider, pick.route.provider, pick.runtime)

            _ = try await client.sendPrompt(pick.runtime, text: "fixture")
            XCTAssertEqual(gateway.ran.map { $0.session }, [pick.runtime])
            XCTAssertEqual(gateway.ran.map { $0.route }, [pick.route], pick.runtime)
            // The turn never names a model of its own, which could differ from the pick.
            XCTAssertNil(gateway.prompts.first?["model"], pick.runtime)
            XCTAssertNil(gateway.prompts.first?["provider"], pick.runtime)

            // Monet's two chats share one setting; nobody else's moves.
            for (profile, route) in before where profile != pick.profile {
                XCTAssertEqual(gateway.routes[profile], route, "\(pick.runtime) changed \(profile)")
            }
            if pick.profile == RouteGateway.monet {
                let sibling = pick.runtime == "rt-direct" ? "rt-staff" : "rt-direct"
                let other = try await client.modelOptions(sessionId: sibling)
                XCTAssertEqual(other.model, pick.route.model, sibling)
                XCTAssertEqual(other.provider, pick.route.provider, sibling)
            }
        }
    }

    func testAllStaffMemberPickIsWrittenAndReadBackForThatMemberOnly() async throws {
        let (client, socket) = try await connect(profile: LAAGroup.monet, capabilities: ["laa_groups": true])
        let gateway = RouteGateway(socket)
        gateway.start()
        defer { gateway.stop(); client.disconnect() }
        let monet = gateway.routes[RouteGateway.monet]
        let saved = try await client.laaGroupsSetRuntime(profile: RouteGateway.member, model: "gpt-6.3-astra", provider: "laa-pi")
        XCTAssertEqual(saved.model, "gpt-6.3-astra")
        XCTAssertEqual(saved.provider, "laa-pi")
        let shown = try await client.laaGroupsMemberOptions(profile: RouteGateway.member)
        XCTAssertEqual(shown.model, "gpt-6.3-astra")
        XCTAssertEqual(shown.provider, "laa-pi")
        XCTAssertEqual(gateway.routes[RouteGateway.monet], monet)
    }

    /// New Chat with the uncensored Monet: created in its own profile, on that
    /// profile's model, opened, and answering there.
    func testNewUncensoredChatIsCreatedInItsOwnProfileAndRunsItsModel() async throws {
        let (client, socket) = try await connect(profile: RouteGateway.uncensored)
        let gateway = RouteGateway(socket)
        gateway.start()
        defer { gateway.stop(); client.disconnect() }
        let state = routedState(RouteGateway.uncensored, client, name: "new-uncensored")
        defer { state.client = nil }

        state.startNewChat()
        try await wait { !gateway.created.isEmpty && !state.isStartingNewChat }
        XCTAssertEqual(gateway.created.count, 1)
        XCTAssertEqual(gateway.created.first?["profile"] as? String, RouteGateway.uncensored)
        XCTAssertNil(gateway.created.first?["model"], "A new chat runs on its profile's model")
        XCTAssertNil(state.errorMessage)
        XCTAssertEqual(state.activeProfile, RouteGateway.uncensored)
        let open = try XCTUnwrap(state.activeSessionId)
        XCTAssertTrue(["rt-new-1", "stored-new-1"].contains(open), open)

        _ = try await client.sendPrompt("rt-new-1", text: "fixture")
        XCTAssertEqual(gateway.ran.map { $0.route }, [.init(model: "laa-colab-open-llm", provider: RouteGateway.uncensored)])
    }

    @MainActor private final class OutcomeBox { var outcome: WidgetLaunchOutcome? }

    func testLAAGroupsStoreCoalescesConcurrentLoadsOnSameClient() async throws {
        let suite = "LAAChatConnectionTests-groups-coalesce-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LAAGroupsStore(defaults: defaults)
        let dashboardID = UUID()
        let (client, socket) = try await connect(profile: "laa-monet", capabilities: ["laa_groups": true])
        defer { client.disconnect() }

        let load1 = Task { await store.load(client, dashboardID: dashboardID) }
        let load2 = Task { await store.load(client, dashboardID: dashboardID) }
        let load3 = Task { await store.load(client, dashboardID: dashboardID) }

        let rpc = try await request("laa.groups.list", socket)
        // Give concurrent callers a moment to verify they coalesced rather than firing extras.
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(socket.methods.filter { $0 == "laa.groups.list" }.count, 1)

        try socket.reply(rpc, [
            "groups": [[
                "id": "all-staff",
                "kind": "all_staff",
                "name": "All Staff",
                "members": ["laa-monet", "laa-cto"],
                "main": "laa-monet",
                "context": "",
                "session_id": stored,
            ]],
            "direct": ["laa-monet": "direct-monet"],
        ])
        await load1.value
        await load2.value
        await load3.value

        XCTAssertEqual(store.listing?.allStaff?.sessionID, stored)
        XCTAssertEqual(socket.methods.filter { $0 == "laa.groups.list" }.count, 1)

        // Immediate non-forced load on same client reuses fresh listing without extra RPC.
        await store.load(client, dashboardID: dashboardID)
        XCTAssertEqual(socket.methods.filter { $0 == "laa.groups.list" }.count, 1)

        // Forced reload (e.g. session rotation recovery) still issues a fresh RPC.
        let forced = Task { await store.load(client, dashboardID: dashboardID, force: true) }
        let rpc2 = try await request("laa.groups.list", socket, occurrence: 2)
        try socket.reply(rpc2, [
            "groups": [[
                "id": "all-staff",
                "kind": "all_staff",
                "name": "All Staff",
                "members": ["laa-monet", "laa-cto"],
                "main": "laa-monet",
                "context": "",
                "session_id": "rotated-all-staff",
            ]],
        ])
        await forced.value
        XCTAssertEqual(store.listing?.allStaff?.sessionID, "rotated-all-staff")
        XCTAssertEqual(socket.methods.filter { $0 == "laa.groups.list" }.count, 2)
    }

    private func frame(_ type: String, at sequence: Int, text: String) -> [String: Any] {
        ["type": type, "session_id": session, "seq": sequence,
         "payload": ["text": text, "kind": "lifecycle", "tool": "fixture", "tool_use_id": "fixture-tool"]]
    }

    private func employeeRow(profile: String, durableID: String? = nil) -> SessionSummary {
        SessionSummary(id: durableID ?? stored, alternateIds: [session], title: "Fixture", model: "Fixture",
                       updatedLabel: "now", profile: profile, source: .chat, isActive: true,
                       isArchived: false, lineageRootId: nil)
    }

    private func connect(profile: String? = nil, capabilities: [String: Any] = [:], capabilityReply: [String: Any] = [:]) async throws -> (HermesClient, LaneR1Socket) {
        let transport = LaneR1Transport()
        let client = HermesClient(connection: .init(baseUrl: "https://r1.invalid", ticket: "fixture"), profile: profile,
                                  transportFactory: { transport }, monitorsPath: false)
        let connected = Task { try await client.connect() }
        try await wait { transport.open != nil }
        transport.open?(transport.socket)
        try await connected.value
        var payload = capabilities
        payload["replay_epoch"] = epoch
        try transport.socket.event(["type": "gateway.ready", "payload": payload])
        // Capabilities is the observable acknowledgement that ready was parsed.
        let handshake = try await request("client.capabilities", transport.socket)
        try transport.socket.reply(handshake, capabilityReply)
        return (client, transport.socket)
    }

    private func attach(_ client: HermesClient, _ socket: LaneR1Socket) async throws {
        let id = stored
        let attaching = Task { try await client.openSession(id) }
        try socket.reply(try await request("session.resume", socket), ["session_id": session, "stored_session_id": stored])
        _ = try await attaching.value
    }

    private func request(_ method: String, _ socket: LaneR1Socket, occurrence: Int = 1) async throws -> [String: Any] {
        try await wait { socket.requests.filter { $0["method"] as? String == method }.count >= occurrence }
        return socket.requests.filter { $0["method"] as? String == method }[occurrence - 1]
    }

    /// Iris N1: an open live chat keeps pending send unlocked when the network
    /// drops instead of locking the field under a false "syncing" spinner.
    func testOpenChatKeepsPendingSendAvailableWhileNetworkPathIsDown() {
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://n1-offline.invalid")
        let state = makeEmployeeOpenState("LAAChatConnectionTests-n1-offline", dashboard: dashboard, profile: "laa-monet")
        state.connection = HermesConnection(baseUrl: "https://n1-offline.invalid", ticket: "test")
        state.showLogin = false
        state.activeSessionId = "live-chat-n1"
        state.isConnected = true
        state.handleDisconnectForTesting()
        state.deviceConditionsChanged(DeviceConditions(pathSatisfied: false, pathGeneration: 1))

        XCTAssertFalse(state.isRecoveringConnection)
        XCTAssertTrue(state.composerWaitsForChat)
        XCTAssertTrue(state.composerTakesText)
        XCTAssertEqual(state.composerAction(hasText: true, hasAttachments: false), .send)
    }

    /// Iris N1: an open live chat keeps pending send unlocked past the 150 s
    /// recovery grace while retries continue in the background.
    func testOpenChatKeepsPendingSendAvailablePastRecoveryGrace() {
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://n1-grace.invalid")
        let state = makeEmployeeOpenState("LAAChatConnectionTests-n1-grace", dashboard: dashboard, profile: "laa-monet")
        state.connection = HermesConnection(baseUrl: "https://n1-grace.invalid", ticket: "test")
        state.showLogin = false
        state.activeSessionId = "live-chat-n1-grace"
        state.isConnected = true
        state.handleDisconnectForTesting()
        state.laaFixtureSetRecoveryStartedAt(ContinuousClock.now)
        state.recoveryNow = { ContinuousClock.now + .seconds(200) }

        XCTAssertTrue(state.laaOffersManualReconnect)
        XCTAssertFalse(state.isRecoveringConnection)
        XCTAssertTrue(state.composerWaitsForChat)
        XCTAssertTrue(state.composerTakesText)
        XCTAssertEqual(state.composerAction(hasText: true, hasAttachments: false), .send)
    }

    // MARK: - PendingComposerSendBubble status

    func testPendingComposerSendBubbleStatusPresentationMatrix() {
        typealias Bubble = PendingComposerSendBubble

        // Edit tap target inside the plain button label must meet the 44x44pt minimum on both axes.
        XCTAssertGreaterThanOrEqual(Bubble.editMinimumTapSize.width, 44)
        XCTAssertGreaterThanOrEqual(Bubble.editMinimumTapSize.height, 44)

        // Offline path: disconnected regardless of connecting/recovering flags.
        for (connecting, recovering) in [(false, false), (true, false), (false, true), (true, true)] {
            let status = Bubble.statusPresentation(
                isConnected: false, isConnecting: connecting, isRecoveringConnection: recovering,
                networkPathUsable: false, turnState: .reconnecting
            )
            XCTAssertEqual(status, .disconnected)
            XCTAssertEqual(status.label, "接続待ち")
            XCTAssertNotEqual(status.label, "送信中…")
        }

        // Disconnected past the recovery grace (path up, no recovery in progress).
        let pastGrace = Bubble.statusPresentation(
            isConnected: false, isConnecting: false, isRecoveringConnection: false,
            networkPathUsable: true, turnState: .reconnecting
        )
        XCTAssertEqual(pastGrace, .disconnected)
        XCTAssertEqual(pastGrace.label, "接続待ち")
        XCTAssertNotEqual(pastGrace.label, "送信中…")

        // Reconnecting: recovering or connecting while disconnected, or a
        // connected socket whose turn is still reconnecting.
        for (connecting, recovering) in [(false, true), (true, false), (true, true)] {
            let status = Bubble.statusPresentation(
                isConnected: false, isConnecting: connecting, isRecoveringConnection: recovering,
                networkPathUsable: true, turnState: .reconnecting
            )
            XCTAssertEqual(status, .reconnecting)
            XCTAssertEqual(status.label, "再接続待ち")
            XCTAssertNotEqual(status.label, "送信中…")
        }
        let connectedReconnecting = Bubble.statusPresentation(
            isConnected: true, isConnecting: false, isRecoveringConnection: false,
            networkPathUsable: true, turnState: .reconnecting
        )
        XCTAssertEqual(connectedReconnecting, .reconnecting)
        XCTAssertEqual(connectedReconnecting.label, "再接続待ち")
        XCTAssertNotEqual(connectedReconnecting.label, "送信中…")

        // Connected and ready: sending.
        for turnState in [TurnState.idle, .synchronizing, .running] {
            let status = Bubble.statusPresentation(
                isConnected: true, isConnecting: false, isRecoveringConnection: false,
                networkPathUsable: true, turnState: turnState
            )
            XCTAssertEqual(status, .sending)
            XCTAssertEqual(status.label, "送信中…")
        }
    }

    func testPendingComposerSendBubbleStatusFollowsRealAppStateTransitions() {
        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let state = makeEmployeeOpenState("LAAChatConnectionTests-pending-status", dashboard: dashboard, profile: "laa-monet")
        state.activeSessionId = "live-chat-status"
        state.setTurnStateForTesting(.reconnecting)
        state.laaFixtureSetNetworkPathUsable(false)
        state.isConnected = false
        state.isConnecting = false
        XCTAssertEqual(PendingComposerSendBubble.statusPresentation(for: state), .disconnected)
        XCTAssertEqual(PendingComposerSendBubble.statusPresentation(for: state).label, "接続待ち")

        // Path returns and the reconnect is under way.
        state.laaFixtureSetNetworkPathUsable(true)
        state.isConnecting = true
        XCTAssertEqual(PendingComposerSendBubble.statusPresentation(for: state), .reconnecting)
        XCTAssertEqual(PendingComposerSendBubble.statusPresentation(for: state).label, "再接続待ち")

        // Between retries: recovering while the grace is still open.
        state.isConnecting = false
        XCTAssertTrue(state.isRecoveringConnection)
        XCTAssertEqual(PendingComposerSendBubble.statusPresentation(for: state), .reconnecting)

        // Connected and idle: sending.
        state.isConnected = true
        state.isConnecting = false
        state.setTurnStateForTesting(.idle)
        XCTAssertEqual(PendingComposerSendBubble.statusPresentation(for: state), .sending)
        XCTAssertEqual(PendingComposerSendBubble.statusPresentation(for: state).label, "送信中…")
    }

    func testPendingComposerSendReplayAgeLimitAndUnsupportedGatewayReturnToDraft() async throws {
        XCTAssertEqual(AppState.pendingComposerSendReplayAgeLimit, 300)

        let dashboard = SavedDashboard(id: UUID(), label: "Fixture", normalizedURL: "https://r1.invalid")
        let profile = "laa-monet"

        // Unsupported gateway: the waiting message goes back to the draft.
        let unsupported = makeEmployeeOpenState("LAAChatConnectionTests-pending-unsupported", dashboard: dashboard, profile: profile)
        unsupported.activeSessionId = "live-chat-unsupported"
        unsupported.isConnected = true
        unsupported.setTurnStateForTesting(.unsupportedGateway)
        let unsupportedPending = PendingComposerSend(
            queuedDuringReconnect: false,
            draftText: "unsupported gateway draft",
            replyReference: nil,
            dashboardID: dashboard.id,
            profile: profile,
            sessionIDs: ["live-chat-unsupported"],
            draftSessionID: "live-chat-unsupported",
            isNewChat: false,
            title: "Fixture"
        )
        unsupported.pendingComposerSend = unsupportedPending
        XCTAssertEqual(unsupported.pendingComposerSendOnScreen?.id, unsupportedPending.id)
        unsupported.settlePendingComposerSend()
        XCTAssertNil(unsupported.pendingComposerSend)
        XCTAssertEqual(unsupported.composerRestoreRequests.map(\.pending?.id), [unsupportedPending.id])

        // A reconnect-queued message past the 5-minute bound returns to the
        // draft instead of replaying, even on a client_turn_id gateway.
        let staleState = makeEmployeeOpenState("LAAChatConnectionTests-pending-stale", dashboard: dashboard, profile: profile)
        staleState.activeSessionId = "live-chat-stale"
        let (client, _) = try await connect(profile: profile, capabilities: ["client_turn_id": true])
        defer { client.disconnect() }
        staleState.client = client
        staleState.connection = client.connection
        staleState.isConnected = true
        staleState.setTurnStateForTesting(.idle)
        let stale = PendingComposerSend(
            queuedDuringReconnect: true,
            draftText: "stale reconnect draft",
            replyReference: nil,
            dashboardID: dashboard.id,
            profile: profile,
            sessionIDs: ["live-chat-stale"],
            draftSessionID: "live-chat-stale",
            isNewChat: false,
            title: "Fixture",
            queuedAt: Date().addingTimeInterval(-(AppState.pendingComposerSendReplayAgeLimit + 60))
        )
        staleState.pendingComposerSend = stale
        XCTAssertEqual(staleState.pendingComposerSendOnScreen?.id, stale.id)
        staleState.settlePendingComposerSend()
        XCTAssertNil(staleState.pendingComposerSend)
        XCTAssertEqual(staleState.composerRestoreRequests.map(\.pending?.id), [stale.id])
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        struct FixtureTimeout: Error {}
        XCTFail("Fixture did not reach expected state")
        throw FixtureTimeout()
    }
}

private final class LaneR1Transport: HermesWebSocketTransport {
    let socket = LaneR1Socket()
    var open: ((any HermesWebSocket) -> Void)?
    func makeSocket(request: URLRequest, onOpen: @escaping (any HermesWebSocket) -> Void,
                    onCloseBeforeOpen: @escaping (any HermesWebSocket) -> Void) -> any HermesWebSocket {
        open = onOpen
        return socket
    }
    func invalidate() {}
}

private final class LaneR1Socket: HermesWebSocket, @unchecked Sendable {
    private struct Disconnected: Error {}
    private let lock = NSLock()
    private var _requests: [[String: Any]] = []
    private var _cancelled = false
    private let stream = AsyncThrowingStream<URLSessionWebSocketTask.Message, Error>.makeStream()
    // HermesClient has one receiver per socket; its iterator is never used concurrently.
    private lazy var iterator = stream.stream.makeAsyncIterator()
    var requests: [[String: Any]] { lock.withLock { _requests } }
    var cancelled: Bool { lock.withLock { _cancelled } }
    var methods: [String] { requests.compactMap { $0["method"] as? String } }
    var closeCode: URLSessionWebSocketTask.CloseCode { .invalid }
    func resume() {}
    func cancel(with closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        lock.withLock { _cancelled = true }
        drop()
    }
    func send(_ message: URLSessionWebSocketTask.Message, completionHandler: @escaping @Sendable (Error?) -> Void) {
        do {
            if case .string(let text) = message,
               let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
                lock.withLock { _requests.append(object) }
            }
            completionHandler(nil)
        } catch { completionHandler(error) }
    }
    func receive() async throws -> URLSessionWebSocketTask.Message {
        guard let message = try await iterator.next() else { throw Disconnected() }
        return message
    }
    func drop() { stream.continuation.finish(throwing: Disconnected()) }
    func deliver(_ payload: [String: Any]) throws {
        let bytes = try JSONSerialization.data(withJSONObject: payload)
        stream.continuation.yield(.string(String(decoding: bytes, as: UTF8.self)))
    }
    func event(_ body: [String: Any]) throws { try deliver(["jsonrpc": "2.0", "method": "event", "params": body]) }
    func reply(_ request: [String: Any], _ result: [String: Any]) throws {
        try deliver(["jsonrpc": "2.0", "id": try XCTUnwrap(request["id"]), "result": result])
    }
}
#endif
