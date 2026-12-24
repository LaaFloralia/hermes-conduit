#if LAA_BUILD && DEBUG
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

/// The floating working control and the subagent cards (LAAWorkingCluster,
/// LAASubagentGroup): their states, and each drawn at 440 pt light and dark.
@MainActor
final class LAAChatWorkingTests: XCTestCase {
    private let width: CGFloat = 440
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func agent(_ id: String, _ status: DelegateAgentActivity.Status, gateway: Bool = true,
                       updated: Date? = nil, goal: String? = nil) -> DelegateAgentActivity {
        DelegateAgentActivity(id: id, goal: goal ?? "Read \(id)\nmore", model: "claude-opus-5-5", status: status,
                              taskCount: 1, taskIndex: 0, currentTool: status == .running ? "read_file" : nil,
                              summary: status == .failed ? "Timed out reading the folder." : nil, stream: [],
                              hasGatewayID: gateway, sessionId: gateway ? "s1" : "", updatedAt: updated ?? start)
    }

    // MARK: Production projection

    @MainActor private final class CallControl: LAAEmployeeCallControlling {
        var unavailableReason: String? { nil }
        var onUpdate: ((LAAEmployeeCallSnapshot) -> Void)?
        func start(_ context: LAAEmployeeCallContext) {
            onUpdate?(.init(context: context, phase: .connected))
        }
        func setMuted(_ muted: Bool) {}
        func setSpeaker(_ speaker: Bool) {}
        func end() {}
    }

    private let dashboardID = UUID()

    private func fixture() -> (AppState, LAAGroupsStore, LAAEmployeeCallCoordinator) {
        let defaults = makeScratchDefaults("HeaderTurn")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let app = AppState(defaults: defaults, loadSavedConnection: false, clearSessionPresentationCache: {},
                           sessionPresentationCache: SessionPresentationCache(defaults: defaults),
                           offlineChatCache: OfflineChatCacheStore(directory: directory))
        let groups = LAAGroupsStore(defaults: defaults)
        let all = LAAGroup(id: LAAGroup.allStaffID, kind: .allStaff, name: "All Staff", members: ["laa-monet", "laa-cto"],
                           main: LAAGroup.monet, context: "", sessionID: "s1")
        let custom = LAAGroup(id: "custom", kind: .custom, name: "Design", members: all.members,
                              main: "laa-cto", context: "", sessionID: "s2")
        groups.adopt(.init(groups: [all, custom]), dashboardID: dashboardID)
        app.setActiveProfileForTesting(LAAGroup.monet)
        app.activeSessionId = all.sessionID
        app.isConnected = true
        groups.noteSpeaker("laa-cto", sessionID: all.sessionID)
        groups.turnStarted(sessionID: all.sessionID, at: start)
        return (app, groups, LAAEmployeeCallCoordinator(control: CallControl()))
    }

    func testProductionTurnSuppressesStaleActivityAcrossConnectionAndPresentationChanges() throws {
        let (app, groups, calls) = fixture()
        @MainActor func check(_ motion: LAAStaffMotionState, line: UInt = #line) {
            let turn = LAAChatWorking.turn(in: app, groups: groups, headerCalls: calls)
            XCTAssertNil(turn.header, line: line)
            XCTAssertNil(turn.composer, line: line)
            XCTAssertEqual(turn.motion, motion, line: line)
        }
        // Keep a live group speaker throughout: none of these should pass by
        // accident simply because the platform's isBusy flag is false.
        XCTAssertNotNil(LAAChatWorking.turn(in: app, groups: groups, headerCalls: calls).header)
        app.isConnected = false
        check(.idle)
        app.isConnected = true
        app.setTurnStateForTesting(.reconnecting)
        check(.idle)
        app.setTurnStateForTesting(.running)
        defer { app.setTurnStateForTesting(.idle) }
        app.laaRecordTurnFailure("Turn failed", sessionIDs: ["s1"])
        XCTAssertNotNil(app.laaActiveTurnFailure)
        check(.error)
        app.laaClearTurnFailure()

        let saved = ChatMessage(id: "q", role: .user, content: "Hello", timestamp: "1")
        app.offlineChatCacheForTesting.record(dashboardID: dashboardID, profile: app.activeProfile, sessionID: "s1",
                                              title: "Saved", messages: [saved], sessions: [])
        app.presentOfflineChatIfAvailable(dashboardID: dashboardID)
        XCTAssertTrue(app.showsOfflineChatCopy)
        check(.idle)
        app.dismissOfflineChatPresentation()
        let workspace = WidgetWorkspaceID(dashboardID: dashboardID, profile: app.activeProfile)
        app.widgetLaunchPendingLinkChanged(try XCTUnwrap(WidgetLaunchLink(action: .newChat, workspace: workspace, reference: nil)))
        XCTAssertTrue(app.showsPendingNewChat)
        check(.idle)
        app.widgetLaunchPendingLinkChanged(nil)
        XCTAssertNotNil(LAAChatWorking.turn(in: app, groups: groups, headerCalls: calls).header)
    }

    func testProductionTurnRoutesDirectAllStaffCustomAndActiveCall() throws {
        let (app, groups, calls) = fixture()
        @MainActor func turn() -> LAAChatTurn { LAAChatWorking.turn(in: app, groups: groups, headerCalls: calls) }
        XCTAssertEqual(turn().speaker, "laa-cto")
        XCTAssertNotNil(turn().header)
        XCTAssertNil(turn().composer)
        app.setTurnStateForTesting(.running)
        defer { app.setTurnStateForTesting(.idle) }
        app.activeSessionId = "s2"
        XCTAssertNil(turn().speaker)
        XCTAssertNil(turn().header)
        XCTAssertNotNil(turn().composer)
        app.activeSessionId = "direct"
        app.setActiveProfileForTesting("laa-cto")
        XCTAssertNil(turn().speaker)
        XCTAssertNotNil(turn().header)
        XCTAssertNil(turn().composer)
        calls.start(profile: app.conversationIdentityProfile, name: "Ada", conversationID: app.activeSessionId)
        let snapshot = try XCTUnwrap(calls.snapshot)
        XCTAssertEqual(snapshot.phase, .connected)
        XCTAssertNil(turn().header)
        XCTAssertNotNil(turn().composer)
        calls.receive(.init(context: snapshot.context, phase: .ended))
        XCTAssertNotNil(turn().header)
    }

    func testActiveDelegateKeepsBottomCenterControlVisibleWhenChatTurnIsIdle() throws {
        let (app, groups, calls) = fixture()
        let directID = "direct-with-delegate"
        app.activeSessionId = directID
        app.setActiveProfileForTesting("laa-cto")
        app.setTurnStateForTesting(.idle)
        XCTAssertFalse(app.isBusy)

        app.laaApplyStreamEventForTesting(.delegateAgent(sessionId: directID, activity: agent("d1", .running)))
        let turn = LAAChatWorking.turn(in: app, groups: groups, headerCalls: calls)
        let composer = try XCTUnwrap(turn.composer)
        XCTAssertTrue(composer.agentsOnly)
        XCTAssertEqual(composer.children.map(\.id), ["d1"])
        XCTAssertEqual(turn.header?.word, "Working with files", "agent helper sets currentTool read_file")
    }

    func testWorkSessionWorkingStatusKeepsBottomCenterSubagentControlWhenParentIdle() throws {
        let parent = try session("parent", created: "2026-11-25T01:00:00Z", phase: "idle")
        let running = try session("parent", created: "2026-11-25T01:00:00Z", phase: "running")
        let deciding = try session("parent", created: "2026-11-25T01:00:00Z", phase: "awaiting_decision")
        let closed = try session("parent", created: "2026-11-25T01:00:00Z", phase: "closed")
        let archived = try session("parent", created: "2026-11-25T01:00:00Z", phase: "idle",
                                   archivedAt: "2026-11-25T02:00:00Z")
        let runningChild = try session("child-running", created: "2026-11-25T01:00:10Z", phase: "running")
        let doneChild = try session("child-done", created: "2026-11-25T00:50:00Z", phase: "closed")
        let messages = [
            LAAWorkConversationMessage(id: "m1", role: "user", text: "Check", timestamp: "2026-11-25T01:00:00Z"),
        ]
        let expectedStart = try XCTUnwrap(LAAWorkChildren.turnStart(messages))

        // Idle parent with no children: both top header activity and bottom-center are absent.
        let idleSolo = LAAWorkSessionDetail.workingTurn(
            session: parent, canStop: false, compacting: false, messages: messages,
            workChildren: [], options: nil
        )
        XCTAssertNil(idleSolo.header)
        XCTAssertNil(idleSolo.composer)
        XCTAssertEqual(idleSolo.bottomRoom(typeSize: .large), 1)

        // Idle parent with a completed child: the pill stays until the parent ends.
        let idleWithDoneTurn = LAAWorkSessionDetail.workingTurn(
            session: parent, canStop: false, compacting: false, messages: messages,
            workChildren: [doneChild], options: nil
        )
        XCTAssertNil(idleWithDoneTurn.header)
        let idleWithDone = try XCTUnwrap(idleWithDoneTurn.composer)
        XCTAssertTrue(idleWithDone.agentsOnly)
        XCTAssertNil(idleWithDone.startedAt)
        XCTAssertEqual(idleWithDone.children.map(\.id), ["child-done"])
        XCTAssertEqual(idleWithDone.children.map(\.state), [.done])
        XCTAssertEqual(idleWithDone.children.map(\.word), ["Done"])
        XCTAssertEqual(idleWithDoneTurn.bottomRoom(typeSize: .large),
                       LAAWorkingControlMetrics.coverage(children: 1, typeSize: .large))
        XCTAssertNotNil(LAAWorkSessionDetail.workingStatus(
            session: parent, canStop: false, compacting: false, messages: messages,
            workChildren: [doneChild], options: nil
        ))

        // Closed or archived parent: the pill is gone even with completed children.
        for ended in [closed, archived] {
            let endedTurn = LAAWorkSessionDetail.workingTurn(
                session: ended, canStop: false, compacting: false, messages: messages,
                workChildren: [doneChild], options: nil
            )
            XCTAssertNil(endedTurn.header)
            XCTAssertNil(endedTurn.composer)
            XCTAssertEqual(endedTurn.bottomRoom(typeSize: .large), 1)
        }

        // Idle parent with active subagent: top header stays compact; subagent pill remains at bottom-center.
        let idleWithActiveTurn = LAAWorkSessionDetail.workingTurn(
            session: parent, canStop: false, compacting: false, messages: messages,
            workChildren: [doneChild, runningChild], options: nil
        )
        XCTAssertNil(idleWithActiveTurn.header)
        let idleWithActive = try XCTUnwrap(idleWithActiveTurn.composer)
        XCTAssertTrue(idleWithActive.agentsOnly)
        XCTAssertNil(idleWithActive.startedAt)
        XCTAssertEqual(idleWithActive.children.map(\.id), ["child-done", "child-running"])
        XCTAssertEqual(idleWithActiveTurn.bottomRoom(typeSize: .large),
                       LAAWorkingControlMetrics.coverage(children: 2, typeSize: .large))

        // Running parent with a completed child: the pill keeps the single turn clock.
        let runningWithDone = LAAWorkSessionDetail.workingTurn(
            session: running, canStop: true, compacting: false, messages: messages,
            workChildren: [doneChild], options: nil
        )
        let doneHeader = try XCTUnwrap(runningWithDone.header)
        XCTAssertEqual(doneHeader.word, "Running")
        XCTAssertNil(doneHeader.startedAt, "Single clock belongs beside the subagent count at bottom-center")
        let doneComposer = try XCTUnwrap(runningWithDone.composer)
        XCTAssertTrue(doneComposer.agentsOnly)
        XCTAssertEqual(doneComposer.startedAt, expectedStart)
        XCTAssertEqual(doneComposer.children.map(\.id), ["child-done"])

        // Running parent without subagents: thinking indicator lives in top header only; bottom-center is empty.
        let runningSolo = LAAWorkSessionDetail.workingTurn(
            session: running, canStop: true, compacting: false, messages: messages,
            workChildren: [], options: nil
        )
        let soloHeader = try XCTUnwrap(runningSolo.header)
        XCTAssertEqual(soloHeader.word, "Running")
        XCTAssertEqual(soloHeader.orb, .thinking)
        XCTAssertEqual(soloHeader.startedAt, expectedStart)
        XCTAssertTrue(soloHeader.children.isEmpty)
        XCTAssertNil(runningSolo.composer)
        XCTAssertEqual(runningSolo.bottomRoom(typeSize: .accessibility5), 1)

        // Compacting and awaiting_decision surface in top header without bottom-center thinking pill.
        let compactingTurn = LAAWorkSessionDetail.workingTurn(
            session: running, canStop: true, compacting: true, messages: messages,
            workChildren: [], options: nil
        )
        XCTAssertEqual(compactingTurn.header?.word, "Compacting")
        XCTAssertEqual(compactingTurn.header?.orb, .thinking)
        XCTAssertEqual(compactingTurn.header?.startedAt, expectedStart)
        XCTAssertNil(compactingTurn.composer)

        let decisionTurn = LAAWorkSessionDetail.workingTurn(
            session: deciding, canStop: true, compacting: false, messages: messages,
            workChildren: [], options: nil
        )
        XCTAssertEqual(decisionTurn.header?.word, "Decision")
        XCTAssertEqual(decisionTurn.header?.orb, .thinking)
        XCTAssertNil(decisionTurn.composer)

        // Running parent with active subagents: thinking in top header (no duplicate clock),
        // subagents-only pill at bottom-center with the single turn clock.
        let runningWithSubagents = LAAWorkSessionDetail.workingTurn(
            session: running, canStop: true, compacting: false, messages: messages,
            workChildren: [runningChild], options: nil
        )
        let fanoutHeader = try XCTUnwrap(runningWithSubagents.header)
        XCTAssertEqual(fanoutHeader.word, "Running")
        XCTAssertEqual(fanoutHeader.orb, .thinking)
        XCTAssertNil(fanoutHeader.startedAt, "Single clock belongs beside the subagent count at bottom-center")
        XCTAssertEqual(fanoutHeader.children.map(\.id), ["child-running"])

        let runningComposer = try XCTUnwrap(runningWithSubagents.composer)
        XCTAssertTrue(runningComposer.agentsOnly)
        XCTAssertEqual(runningComposer.startedAt, expectedStart)
        XCTAssertEqual(runningComposer.children.map(\.id), ["child-running"])
        XCTAssertEqual(runningWithSubagents.bottomRoom(typeSize: .accessibility3),
                       LAAWorkingControlMetrics.coverage(children: 1, typeSize: .accessibility3))
    }

    func testArchivedChildrenAndDS1214ModelLabels() throws {
        for phase in ["running", "idle", "awaiting_review"] {
            let child = LAAWorkChildren.child(
                try session("archived-\(phase)", created: "2026-11-25T01:00:10Z", phase: phase,
                            archivedAt: "2026-11-25T02:00:00Z"),
                options: nil
            )
            XCTAssertEqual(child.state, .done, phase)
            XCTAssertEqual(child.word, "Done", phase)
            XCTAssertNil(child.startedAt, phase)
        }
        let failed = LAAWorkChildren.child(
            try session("archived-error", created: "2026-11-25T01:00:10Z", phase: "error",
                        archivedAt: "2026-11-25T02:00:00Z"),
            options: nil
        )
        XCTAssertEqual(failed.state, .failed)
        XCTAssertEqual(failed.word, "Failed")

        let models: [(String, String)] = [
            ("accounts/fireworks/routers/deepseek-v4p1-flash-1214-ultrafast", "DeepSeek V4.1 Flash UltraFast"),
            ("accounts/fireworks/models/deepseek-v4p1-flash-1214", "DeepSeek V4.1 Flash"),
            ("deepseek-ai/DeepSeek-V4.1-Flash-1214", "DeepSeek V4.1 Flash"),
            ("ds1214-ultrafast", "DeepSeek V4.1 Flash UltraFast"),
            ("DS1214 — DeepSeek V4.1 Flash 1214 (DeepInfra Direct ZDR)", "DeepSeek V4.1 Flash"),
            ("DS1214 Abliterated Fast — DeepSeek V4.1 Flash Abliterated Fast", "DeepSeek V4.1 Flash Abliterated Fast"),
        ]
        for (raw, expected) in models {
            let formatted = LAAWorkSessionStyle.displayModel(raw)
            XCTAssertEqual(formatted, expected, raw)
            XCTAssertFalse(formatted.contains("/"), raw)
            XCTAssertFalse(formatted.contains("accounts/"), raw)
            XCTAssertFalse(formatted.lowercased().contains("router"), raw)
        }

        // Observed model without observed effort still shows the model and the requested effort.
        let observedChild = LAAWorkChildren.child(
            try session("observed", created: "2026-11-25T01:00:10Z", phase: "running",
                        observedModel: "accounts/fireworks/routers/deepseek-v4p1-flash-1214-ultrafast"),
            options: nil
        )
        XCTAssertEqual(observedChild.meta, "DeepSeek V4.1 Flash UltraFast · High")
    }

    func testAutonomousGroupClockAndSettledAgentCutoffNeverRewindWhenBusyArrives() {
        let (app, groups, calls) = fixture()
        @MainActor func turn() -> LAAChatTurn { LAAChatWorking.turn(in: app, groups: groups, headerCalls: calls) }
        func question(at date: Date) -> ChatMessage {
            ChatMessage(id: "q", role: .user, content: "Hello", timestamp: String(date.timeIntervalSince1970))
        }
        let old = start.addingTimeInterval(-600)
        app.messages = [question(at: old)]
        XCTAssertEqual(ChatView.turnStart(in: app.messages), old)
        XCTAssertEqual(turn().header?.startedAt, start)
        app.setTurnStateForTesting(.running)
        XCTAssertEqual(turn().header?.startedAt, start)
        defer { app.setTurnStateForTesting(.idle) }
        for child in [agent("old", .completed, updated: old.addingTimeInterval(10)),
                      agent("new", .completed, updated: start.addingTimeInterval(10))] {
            app.laaApplyStreamEventForTesting(.delegateAgent(sessionId: "s1", activity: child))
        }
        XCTAssertEqual(app.delegateAgents.count, 2)
        XCTAssertEqual(turn().composer?.startedAt, start)
        XCTAssertEqual(turn().composer?.children.map(\.id), ["new"])
        let newer = start.addingTimeInterval(20)
        app.messages = [question(at: newer)]
        XCTAssertEqual(turn().header?.startedAt, newer)
        XCTAssertNil(turn().composer)
    }

    // MARK: States

    func testStatusFollowsTheTurn() {
        XCTAssertNil(LAAChatWorking.status(isBusy: false, startedAt: start, toolRunning: false, agents: []), "Idle: no pill")
        let running = LAAChatWorking.status(isBusy: true, startedAt: start, toolRunning: false, agents: [])
        XCTAssertEqual(running?.word, "Thinking")
        XCTAssertEqual(running?.startedAt, start, "The timer runs from the turn's stable start")
        XCTAssertEqual(LAAChatWorking.status(isBusy: true, startedAt: start, toolRunning: true, agents: [])?.word, "Working")
    }

    func testChatAndAllStaffHaveOneReadoutAndNoPhantomComposerRoom() {
        for speaker: String? in [nil, "laa-cto"] {
            let idle = LAAChatTurn(status: nil, speaker: speaker, motion: .idle, hasHeader: true)
            XCTAssertNil(idle.header)
            XCTAssertNil(idle.composer)
            let status = LAAWorkingStatus(word: "Thinking", startedAt: start)
            let waiting = LAAChatTurn(status: status, speaker: speaker, motion: .thinking, hasHeader: true)
            XCTAssertEqual(waiting.header, status)
            XCTAssertEqual(waiting.speaker, speaker)
            XCTAssertNil(waiting.composer)
            XCTAssertEqual(waiting.bottomRoom(typeSize: .accessibility5), 1)
            XCTAssertEqual(LAAWorkingControlMetrics.floatingRowHeight(children: 0, showsPill: waiting.composer != nil,
                                                                     showsJump: true), LAAWorkingControlMetrics.hitHeight)
            for (tool, expected) in [("terminal", "Running a command"), ("web_search", "Searching the web"),
                                     ("unknown_tool", "Using a tool")] {
                let active = LAAChatTurn(status: status, speaker: speaker, motion: LAAChatWorking.classifyTool(tool),
                                         hasHeader: true, toolName: tool)
                XCTAssertEqual(active.header?.word, expected)
                XCTAssertEqual(active.header?.startedAt, start, "Tool changes don't restart the turn")
                XCTAssertNil(active.composer)
            }
            for fallback in [LAAChatTurn(status: status, motion: .thinking, hasHeader: false),
                             LAAChatTurn(status: status, motion: .thinking, hasHeader: true, onCall: true)] {
                XCTAssertNil(fallback.header)
                XCTAssertEqual(fallback.composer, status)
                XCTAssertEqual(fallback.bottomRoom(typeSize: .large), LAAWorkingControlMetrics.coverage(children: 0))
            }
        }
    }

    func testDelegatesKeepOneClockAndTheirOpenTargetsWithoutASecondWord() throws {
        let agents = [agent("a", .running), agent("b", .queued), agent("c", .running), agent("d", .running)]
        for count in [1, 4] {
            let status = try XCTUnwrap(LAAChatWorking.status(isBusy: true, startedAt: start, toolRunning: false,
                                                             agents: Array(agents.prefix(count))))
            let turn = LAAChatTurn(status: status, speaker: "laa-cto", motion: .researching,
                                   hasHeader: true, toolName: "read_file")
            XCTAssertEqual(turn.header?.word, "Working with files")
            XCTAssertNil(turn.header?.startedAt)
            let controls = try XCTUnwrap(turn.composer)
            XCTAssertTrue(controls.agentsOnly)
            XCTAssertEqual(controls.startedAt, start)
            XCTAssertEqual(controls.children, status.children)
            XCTAssertTrue(controls.children.allSatisfy(\.resolvable))
            XCTAssertEqual(turn.bottomRoom(typeSize: .accessibility3),
                           LAAWorkingControlMetrics.coverage(children: count, typeSize: .accessibility3))
            let delegated = LAAChatTurn(status: status, motion: .tool, hasHeader: true)
            XCTAssertEqual(delegated.header?.word, "Working with subagents")
        }
    }

    func testChildrenOfTheTurn() {
        let old = agent("old", .completed, updated: start.addingTimeInterval(-60))
        let one = LAAChatWorking.status(isBusy: true, startedAt: start, toolRunning: false,
                                        agents: [old, agent("a", .running)])
        XCTAssertEqual(one?.children.map(\.id), ["a"], "A child settled before this turn is not this turn's")
        let three = LAAChatWorking.children([agent("a", .running), agent("b", .queued), agent("c", .failed, updated: start.addingTimeInterval(5))],
                                            since: start)
        XCTAssertEqual(three.map(\.state), [.running, .waiting, .failed])
        XCTAssertEqual(three[0].title, "Read a", "The goal's first line")
        XCTAssertEqual(LAAChatWorking.child(agent("untitled", .running, goal: "")).title, "Agent")
        XCTAssertEqual(three[0].meta, "Opus 5.5")
        XCTAssertEqual(three[2].preview, "Timed out reading the folder.")
        XCTAssertFalse(LAAChatWorking.child(agent("x", .running, gateway: false)).resolvable,
                       "An agent Hermes did not name cannot be opened")
    }

    func testRowShapesWordsAndColours() {
        let rows: [LAAWorkingChild] = [
            .init(id: "1", title: "Running", state: .running),
            .init(id: "2", title: "Attention", state: .attention),
            .init(id: "3", title: "Waiting", state: .waiting),
            .init(id: "4", title: "Failed", state: .failed),
        ]
        XCTAssertEqual(rows.map(\.shape), ["●", "▲", "○", "▲"])
        XCTAssertEqual(rows.map(\.word), ["Running", "Decision", "Waiting", "Failed"])
        XCTAssertEqual(LAAWorkingChild(id: "5", title: "Work", state: .waiting, label: "確認待ち").word, "確認待ち")
    }

    func testMetricsFollowTheControlContract() {
        #if !targetEnvironment(macCatalyst)
        XCTAssertEqual(LAAWorkingControlMetrics.pillHeight, 42)
        XCTAssertEqual(LAAWorkingControlMetrics.jumpDiameter, LAAButtonMetrics.chromeIcon.visual)
        XCTAssertEqual(LAAWorkingControlMetrics.jumpIcon, 20)
        XCTAssertEqual(LAAWorkingControlMetrics.orb, 24)
        XCTAssertEqual(LAAWorkingControlMetrics.labelSize, 14)
        XCTAssertEqual(LAATranscriptMetrics.thoughtOrb, 24)
        XCTAssertEqual(LAATranscriptMetrics.thoughtTextSize, 14)
        #else
        XCTAssertEqual(LAAWorkingControlMetrics.pillHeight, 34 / 0.77, accuracy: 0.5)
        XCTAssertEqual(LAAWorkingControlMetrics.orb, 24 / 0.77, accuracy: 0.5)
        XCTAssertEqual(LAAWorkingControlMetrics.labelSize, 14 / 0.77, accuracy: 0.5)
        #endif
        XCTAssertGreaterThanOrEqual(LAAWorkingControlMetrics.hitHeight, 44)
        XCTAssertEqual(LAAWorkingControlMetrics.mergeSpacing, 12)
        XCTAssertEqual(LAAWorkingControlMetrics.enter, 0.22)
        XCTAssertEqual(LAAWorkingControlMetrics.exit, 0.12)
    }

    // MARK: Work children

    private func session(_ id: String, created: String, phase: String = "running",
                         archivedAt: String? = nil,
                         observedModel: String? = nil, observedEffort: String? = nil) throws -> LAAWorkSession {
        var observed: Any = NSNull()
        if observedModel != nil || observedEffort != nil {
            var dict: [String: Any] = [:]
            if let observedModel { dict["model"] = observedModel }
            if let observedEffort { dict["effort"] = observedEffort }
            observed = dict
        }
        var json: [String: Any] = [
            "id": id, "name": "Child \(id)", "nameSource": "owner", "requestId": id, "parentId": "parent",
            "workspaceId": "ws_test", "profile": "test", "requested": ["model": "claude-opus-5-5", "effort": "high"],
            "observed": observed, "phase": phase, "createdAt": created, "updatedAt": created,
            "events": ["lastSeq": 1, "oldestSeq": 1, "cursor": "cursor"],
        ]
        if let archivedAt { json["archivedAt"] = archivedAt }
        return try JSONDecoder().decode(LAAWorkSession.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testWorkChildrenGroupByBatchAfterTheirMessage() throws {
        let children = [
            try session("a", created: "2026-11-25T01:00:10Z"),
            try session("b", created: "2026-11-25T01:00:40Z", phase: "awaiting_decision"),
            try session("c", created: "2026-11-25T01:30:00Z", phase: "error"),
        ]
        let messages = [
            LAAWorkConversationMessage(id: "m1", role: "user", text: "Go", timestamp: "2026-11-25T01:00:00Z"),
            LAAWorkConversationMessage(id: "m2", role: "assistant", text: "Spawned", timestamp: "2026-11-25T01:20:00Z"),
        ]
        let placements = LAAWorkChildren.placements(children, messages: messages)
        XCTAssertEqual(placements.map { $0.children.map(\.id) }, [["a", "b"], ["c"]])
        XCTAssertEqual(placements.map(\.afterMessageID), ["m1", "m2"])
        let rows = children.map { LAAWorkChildren.child($0, options: nil) }
        XCTAssertEqual(rows.map(\.state), [.running, .attention, .failed])
        XCTAssertEqual(rows.map(\.word), ["Running", "Decision", "Failed"])
        XCTAssertEqual(rows[0].meta, "Opus 5.5 · High")
    }

    func testWorkChildLabelsMatchTheWorkingControlVocabulary() throws {
        let cases: [(String, LAAWorkingChild.State, String)] = [
            ("running", .running, "Running"),
            ("awaiting_decision", .attention, "Decision"),
            ("stop_unconfirmed", .attention, "Decision"),
            ("created", .waiting, "Waiting"),
            ("awaiting_review", .waiting, "Waiting"),
            ("idle", .waiting, "Waiting"),
            ("error", .failed, "Failed"),
            ("closed", .done, "Done"),
            ("stopped", .done, "Done"),
        ]
        for (phase, state, word) in cases {
            let child = LAAWorkChildren.child(try session(phase, created: "2026-11-25T01:00:10Z", phase: phase), options: nil)
            XCTAssertEqual(child.state, state, phase)
            XCTAssertEqual(child.word, word, phase)
        }
        XCTAssertEqual(LAAWorkPresentation.compacting, "Compacting")
    }

    // MARK: Drawn

    func testWorkingControlStatesAreDrawn() throws {
        let one = [LAAWorkingChild(id: "a", title: "Read the folder", state: .running, meta: "Opus 5.5 · High", startedAt: start)]
        let three = one + [
            LAAWorkingChild(id: "b", title: "Check the build", state: .attention, meta: "GPT 6.2 Sol · High"),
            LAAWorkingChild(id: "c", title: "Write the notes", state: .waiting),
        ]
        let five = three + [
            LAAWorkingChild(id: "d", title: "子｜Render the page", state: .failed, meta: "Opus 5.5 · High"),
            LAAWorkingChild(id: "e", title: "Sort the tokens", state: .done, meta: "DeepSeek V4.1 Flash"),
        ]
        let states: [(String, LAAWorkingStatus?, Bool)] = [
            ("idle", nil, false),
            ("running", LAAWorkingStatus(word: "Thinking", startedAt: Date().addingTimeInterval(-42)), false),
            ("one-child", LAAWorkingStatus(word: "作業中", startedAt: Date().addingTimeInterval(-42), orb: .tool, children: one), false),
            ("three-children", LAAWorkingStatus(word: "作業中", startedAt: Date().addingTimeInterval(-42), orb: .tool, children: three), false),
            ("five-children", LAAWorkingStatus(word: "作業中", startedAt: Date().addingTimeInterval(-42), orb: .tool, children: five), true),
            ("scrolled-up", LAAWorkingStatus(word: "Thinking", startedAt: Date().addingTimeInterval(-42)), true),
        ]
        for style in [UIUserInterfaceStyle.light, .dark] {
            for (name, status, jump) in states {
                let image = try render(style: style, height: 300) {
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        LAAWorkingCluster(status: status, showsJump: jump, jump: {}, openChildren: {}) {
                            RoundedRectangle(cornerRadius: 22).fill(LAAColor.surface).frame(height: 52)
                                .padding(.horizontal, 20)
                        }
                        .padding(.bottom, 12)
                    }
                }
                let ink = differs(image, fromRowsAbove: 232, paper: color(LAAColor.background, style))
                XCTAssertEqual(ink, status != nil || jump, "\(name): the floating row draws only while it has something to say")
                attach(image, name: "working-\(name)-\(style == .dark ? "dark" : "light")")
            }
        }
    }

    func testSubagentGroupRowsAreDrawn() throws {
        let rows: [LAAWorkingChild] = [
            .init(id: "1", title: "Read the folder", state: .running, meta: "Opus 5.5 · High", startedAt: Date().addingTimeInterval(-95)),
            .init(id: "2", title: "Check the build", state: .attention, meta: "GPT 6.2 Sol · High"),
            .init(id: "3", title: "Write the notes", state: .waiting, meta: "Gemini 4 Neon"),
            .init(id: "4", title: "Render the page", state: .failed, meta: "Opus 5.5 · High",
                  preview: "Timed out after 10 minutes while rendering the page."),
            .init(id: "5", title: "An agent the app cannot open", state: .running, resolvable: false),
        ]
        for style in [UIUserInterfaceStyle.light, .dark] {
            let image = try render(style: style, height: 460) {
                LAASubagentGroup(children: rows, open: { _ in }).padding(.horizontal, 20).padding(.top, 20)
            }
            attach(image, name: "subagents-\(style == .dark ? "dark" : "light")")
        }
    }

    // MARK: Rendering

    private func render<V: View>(style: UIUserInterfaceStyle, height: CGFloat, @ViewBuilder _ content: () -> V) throws -> UIImage {
        let root = content()
            .frame(width: width, height: height, alignment: .top)
            .background(LAAColor.background)
            .environment(\.colorScheme, style == .dark ? .dark : .light)
        let host = UIHostingController(rootView: root)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: height)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        for _ in 0..<8 {
            host.view.setNeedsLayout(); host.view.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
    }

    private func color(_ color: Color, _ style: UIUserInterfaceStyle) -> [Int] {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).getRed(&r, green: &g, blue: &b, alpha: &a)
        return [r, g, b].map { Int(($0 * 255).rounded()) }
    }

    /// Whether anything but the paper is drawn above `limit` points (the
    /// floating row's band above the composer).
    private func differs(_ image: UIImage, fromRowsAbove limit: CGFloat, paper: [Int]) -> Bool {
        let cg = image.cgImage!
        let w = cg.width, h = cg.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            context?.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        let scale = CGFloat(w) / width
        let bottom = Int(limit * scale)
        var count = 0
        for y in 0..<min(bottom, h) {
            for x in 0..<w {
                let o = (y * w + x) * 4
                if (0..<3).contains(where: { abs(Int(bytes[o + $0]) - paper[$0]) > 12 }) { count += 1 }
            }
        }
        return count > 40
    }

    private func attach(_ image: UIImage, name: String) {
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
