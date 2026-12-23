#if LAA_BUILD
import SwiftUI
import XCTest
@testable import Conduit

final class LAAWorkDesktopTests: XCTestCase {
    private func decodeSession(
        _ id: String,
        name: String? = nil,
        projectId: String? = nil,
        parentId: String? = nil,
        delegateSessionId: String? = nil,
        phase: String = "idle",
        updatedAt: String = "2026-11-29T00:00:00Z",
        favorite: Bool = false,
        archivedAt: String? = nil,
        pendingCount: Int? = nil,
        supersededBy: String? = nil
    ) throws -> LAAWorkSession {
        var json: [String: Any] = [
            "id": id,
            "name": name ?? id,
            "nameSource": "owner",
            "requestId": id,
            "parentId": parentId as Any? ?? NSNull(),
            "workspaceId": "ws_test",
            "profile": "test",
            "requested": [:],
            "observed": NSNull(),
            "phase": phase,
            "createdAt": updatedAt,
            "updatedAt": updatedAt,
            "favorite": favorite,
            "events": ["lastSeq": 1, "oldestSeq": 1, "cursor": "c"]
        ]
        if let delegateSessionId { json["delegateSessionId"] = delegateSessionId }
        if let projectId { json["projectId"] = projectId }
        if let archivedAt { json["archivedAt"] = archivedAt }
        if let pendingCount { json["pending"] = ["count": pendingCount] }
        if let supersededBy { json["supersededBy"] = supersededBy }
        return try JSONDecoder().decode(LAAWorkSession.self, from: JSONSerialization.data(withJSONObject: json))
    }

    #if DEBUG && targetEnvironment(macCatalyst)
    @MainActor
    func testDesktopLinkSurvivesPairingAndCancelledLookupThenOpensArchivedPaneOnce() async throws {
        let route = LAAWorkLinkRequest()
        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "laa://work/sessions/delegate-1"))))
        let generation = route.generation
        let row = try decodeSession("ses_0123456789abcdef", delegateSessionId: "delegate-1",
                                    archivedAt: "2026-12-12T10:00:00Z")
        let unpaired = LAABridgeSession(statusForTesting: .unpaired)
        let paired = LAABridgeSession(statusForTesting: .paired)
        let waiting = await route.resolveDesktopSessionLink(generation: generation, bridge: unpaired, sessions: []) {
            XCTFail("No list read before pairing"); return []
        }
        XCTAssertEqual(waiting, .ignored)
        let cancelled = await route.resolveDesktopSessionLink(generation: generation, bridge: paired, sessions: []) {
            throw CancellationError()
        }
        XCTAssertEqual(cancelled, .ignored)
        let resumed = await route.resolveDesktopSessionLink(generation: generation, bridge: paired, sessions: []) { [row] }
        XCTAssertEqual(resumed, .open(row.id, archived: true))
        let replay = await route.resolveDesktopSessionLink(generation: generation, bridge: paired, sessions: []) {
            XCTFail("Rebuilding the section must not fetch a consumed link"); return []
        }
        XCTAssertEqual(replay, .ignored)
    }

    @MainActor
    func testDesktopLinkRejectsSupersededLookupAndKeepsNewTapPending() async throws {
        let route = LAAWorkLinkRequest()
        let bridge = LAABridgeSession(statusForTesting: .paired)
        let url = try XCTUnwrap(URL(string: "hortensia://work/sessions/delegate-2"))
        let row = try decodeSession("ses_0123456789abcdef", delegateSessionId: "delegate-2")
        XCTAssertTrue(route.open(url))
        let first = route.generation
        let stale = await route.resolveDesktopSessionLink(generation: first, bridge: bridge, sessions: []) {
            XCTAssertTrue(route.open(url))
            return [row]
        }
        XCTAssertEqual(stale, .ignored)
        let cached = await route.resolveDesktopSessionLink(generation: route.generation, bridge: bridge, sessions: [row]) {
            XCTFail("A known delegate needs no list read"); return []
        }
        XCTAssertEqual(cached, .open(row.id, archived: false))
        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "laa://work/sessions/\(row.id)"))))
        let direct = await route.resolveDesktopSessionLink(generation: route.generation, bridge: bridge, sessions: []) {
            XCTFail("A direct ID must not wait for the list"); return []
        }
        XCTAssertEqual(direct, .open(row.id, archived: nil))
    }

    @MainActor
    func testDesktopLinkIgnoresResultWhenTaskCancelledEvenIfReadSucceeds() async throws {
        let route = LAAWorkLinkRequest()
        let bridge = LAABridgeSession(statusForTesting: .paired)
        XCTAssertTrue(route.open(try XCTUnwrap(URL(string: "laa://work/sessions/missing"))))
        let task = Task { @MainActor in
            await route.resolveDesktopSessionLink(generation: route.generation, bridge: bridge, sessions: []) {
                withUnsafeCurrentTask { $0?.cancel() }
                return []
            }
        }
        let stale = await task.value
        XCTAssertEqual(stale, .ignored)
        let missing = await route.resolveDesktopSessionLink(generation: route.generation, bridge: bridge, sessions: []) { [] }
        XCTAssertEqual(missing, .notFound)
        let replay = await route.resolveDesktopSessionLink(generation: route.generation, bridge: bridge, sessions: []) { [] }
        XCTAssertEqual(replay, .ignored)
    }
    #endif

    func testDesktopProjectLinkSurvivesStaleArchiveCacheAndFirstLiveList() throws {
        let target = try JSONDecoder().decode(LAAWorkProject.self, from: Data(
            #"{"id":"target","name":"Target","archivedAt":"2026-12-01"}"#.utf8))
        let other = try JSONDecoder().decode(LAAWorkProject.self, from: Data(
            #"{"id":"other","name":"Other","archivedAt":"2026-11-30"}"#.utf8))
        var snapshot = LAAWorkDesktopList.ProjectSnapshot()
        snapshot.restoreIfNeeded(archived: false) { [LAAWorkProject(id: "active", name: "Active")] }
        snapshot.open(target) { [other] }
        XCTAssertEqual(snapshot.archived, true)
        XCTAssertFalse(snapshot.hasLoaded, "The next list fetch must not validate a partial list with a cached ETag")
        snapshot.restoreIfNeeded(archived: true) { XCTFail("Polling must not restore over the link"); return [other] }
        XCTAssertEqual(snapshot.rows.map(\.id), [target.id, other.id])
        var selection: String? = target.id
        for rows in [snapshot.rows, [other, target]] {
            selection = LAAWorkDesktopList.reconciledSelection(
                current: selection, availableIDs: rows.map(\.id), userCleared: false)
            XCTAssertEqual(selection, target.id)
        }
    }

    func testDesktopProjectLinkBeforeCacheAndRepeatInSameScope() {
        var snapshot = LAAWorkDesktopList.ProjectSnapshot()
        let target = LAAWorkProject(id: "target", name: "First")
        snapshot.open(target) { nil }
        snapshot.restoreIfNeeded(archived: false) { XCTFail("Cold start must keep the target"); return nil }
        XCTAssertEqual(snapshot.rows, [target])
        let updated = LAAWorkProject(id: target.id, name: "Renamed")
        snapshot.open(updated) { XCTFail("Do not re-read the same cache"); return nil }
        XCTAssertEqual(snapshot.rows, [updated])
        snapshot.restoreIfNeeded(archived: true) { [] }
        XCTAssertTrue(snapshot.hasLoaded)
        XCTAssertTrue(snapshot.rows.isEmpty, "A manual archive switch must still discard active rows")
    }

    func testKeyboardSelectionStopsAtBothEnds() {
        XCTAssertEqual(LAAWorkDesktopList.next(current: nil, count: 3, delta: 1), 0)
        XCTAssertEqual(LAAWorkDesktopList.next(current: nil, count: 3, delta: -1), 2)
        XCTAssertEqual(LAAWorkDesktopList.next(current: 1, count: 3, delta: 1), 2)
        XCTAssertEqual(LAAWorkDesktopList.next(current: 2, count: 3, delta: 1), 2)
        XCTAssertEqual(LAAWorkDesktopList.next(current: 0, count: 3, delta: -1), 0)
        XCTAssertNil(LAAWorkDesktopList.next(current: nil, count: 0, delta: 1))
    }

    func testSearchMatchesTitlesAndIgnoresBlankQueries() {
        XCTAssertTrue(LAAWorkDesktopList.matches("Review the launch brief", query: ""))
        XCTAssertTrue(LAAWorkDesktopList.matches("Review the launch brief", query: "LAUNCH"))
        XCTAssertTrue(LAAWorkDesktopList.matches("日本語の題名", query: "題名"))
        XCTAssertFalse(LAAWorkDesktopList.matches("Review the launch brief", query: "invoice"))
    }

    func testProjectOrderFollowsProjectListAndCollapsesUnknownProjectsIntoSingleNoProjectGroup() throws {
        let projects = [
            LAAWorkProject(id: "prj_z", name: "Alpha First"),
            LAAWorkProject(id: "prj_a", name: "Beta Second")
        ]
        let sessions = try [
            decodeSession("s_unknown", projectId: "prj_deleted", updatedAt: "2026-11-29T05:00:00Z"),
            decodeSession("s_none", projectId: nil, updatedAt: "2026-11-29T04:00:00Z"),
            decodeSession("s_beta", projectId: "prj_a", updatedAt: "2026-11-29T03:00:00Z"),
            decodeSession("s_alpha_parent", projectId: "prj_z", updatedAt: "2026-11-29T02:00:00Z"),
            decodeSession("s_alpha_child", projectId: nil, parentId: "s_alpha_parent", updatedAt: "2026-11-29T01:00:00Z")
        ]

        let index = LAAWorkDesktopList.SessionIndex.build(
            sessions: sessions,
            projects: projects,
            search: "",
            projectOrder: true,
            expanded: ["s_alpha_parent"]
        )

        XCTAssertEqual(
            index.ordered.map(\.id),
            ["s_alpha_parent", "s_alpha_child", "s_beta", "s_unknown", "s_none"]
        )
        XCTAssertEqual(index.depthsByID["s_alpha_parent"], 0)
        XCTAssertEqual(index.depthsByID["s_alpha_child"], 1)
        XCTAssertEqual(index.groupProjectIDBySessionID["s_alpha_child"], "prj_z")
        XCTAssertEqual(index.projectsByID["prj_z"]?.name, "Alpha First")
        XCTAssertNil(index.groupProjectIDBySessionID["s_unknown"])
        XCTAssertNil(index.groupProjectIDBySessionID["s_none"])

        let projectsByID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        let headers = index.ordered.indices.compactMap { rowIndex -> String? in
            let header = index.projectHeader(at: rowIndex, projectsByID: projectsByID)
            guard header.show else { return nil }
            return header.project?.name ?? "No Project"
        }
        XCTAssertEqual(headers, ["Alpha First", "Beta Second", "No Project"])
    }

    func testSessionRevealWaitsForRowsAndOpensOnlyTheLinkedBranchOnce() throws {
        let root = try decodeSession("root", projectId: "prj_z")
        let branch = try decodeSession("branch", parentId: root.id)
        let leaf = try decodeSession("leaf", parentId: branch.id)
        let sibling = try decodeSession("sibling", parentId: root.id)
        let hidden = try decodeSession("hidden", parentId: sibling.id)
        let other = try decodeSession("other")
        let visible = try decodeSession("visible", parentId: other.id)
        let rows = [root, branch, leaf, sibling, hidden, other, visible]
        var expanded: Set<String> = [other.id]
        func index(_ sessions: [LAAWorkSession], target: String?) -> LAAWorkDesktopList.SessionIndex {
            .build(sessions: sessions, projects: [LAAWorkProject(id: "prj_z", name: "Z")],
                   search: "", projectOrder: true, expanded: expanded, revealID: target)
        }
        XCTAssertNil(index([other], target: leaf.id).reveal)
        XCTAssertFalse(index(rows, target: nil).ordered.contains { $0.id == leaf.id })
        let loaded = index(rows, target: leaf.id)
        let reveal = try XCTUnwrap(loaded.reveal)
        XCTAssertEqual(reveal.id, leaf.id)
        XCTAssertEqual(reveal.ancestors, [root.id, branch.id])
        XCTAssertEqual(loaded.depthsByID[leaf.id], 2)
        XCTAssertNotNil(loaded.depthsByID[visible.id])
        XCTAssertNil(loaded.depthsByID[hidden.id])
        expanded.formUnion(reveal.ancestors)
        let nextPoll = index(rows, target: nil)
        XCTAssertNil(nextPoll.reveal)
        XCTAssertEqual(nextPoll.ordered.map(\.id), loaded.ordered.map(\.id))
        expanded.remove(root.id)
        XCTAssertNil(index(rows, target: nil).depthsByID[leaf.id])
    }

    func testSessionRevealRespectsSearchAndStopsAtMissingOrCyclicParents() throws {
        let a = try decodeSession("a", name: "First", parentId: "b")
        let b = try decodeSession("b", name: "Second", parentId: "a")
        func index(_ rows: [LAAWorkSession], search: String = "") -> LAAWorkDesktopList.SessionIndex {
            .build(sessions: rows, projects: [], search: search, projectOrder: false, expanded: [], revealID: a.id)
        }
        XCTAssertEqual(index([a, b]).reveal?.ancestors, [b.id])
        XCTAssertEqual(index([a, b]).ordered.map(\.id), [a.id])
        XCTAssertEqual(index([a]).reveal?.ancestors, [])
        XCTAssertNil(index([a, b], search: "Second").reveal)
        XCTAssertEqual(index([a, b], search: "First").reveal?.ancestors, [])
    }

    func testSessionIndexCapsNestedDepthAndBreaksCycles() throws {
        let sessions = try [
            decodeSession("a", parentId: "b", updatedAt: "2026-11-29T02:00:00Z"),
            decodeSession("b", parentId: "a", updatedAt: "2026-11-29T01:00:00Z")
        ]
        let index = LAAWorkDesktopList.SessionIndex.build(
            sessions: sessions,
            projects: [],
            search: "",
            projectOrder: false,
            expanded: ["a", "b"]
        )
        XCTAssertEqual(index.ordered.count, 2)
        XCTAssertLessThanOrEqual(index.depthsByID["a"] ?? 99, 4)
        XCTAssertLessThanOrEqual(index.depthsByID["b"] ?? 99, 4)
    }

    func testDesktopPollingPausesOnlyInBackgroundAndTargetsDistinctCaches() {
        XCTAssertTrue(LAAWorkDesktopList.shouldPoll(scenePhase: .active))
        XCTAssertTrue(LAAWorkDesktopList.shouldPoll(scenePhase: .inactive))
        XCTAssertFalse(LAAWorkDesktopList.shouldPoll(scenePhase: .background))
        XCTAssertTrue(LAAWorkDesktopList.shouldPoll(scenePhase: .active, isOnScreen: true))
        XCTAssertTrue(LAAWorkDesktopList.shouldPoll(scenePhase: .inactive, isOnScreen: true))
        XCTAssertFalse(LAAWorkDesktopList.shouldPoll(scenePhase: .active, isOnScreen: false))
        XCTAssertFalse(LAAWorkDesktopList.shouldPoll(scenePhase: .inactive, isOnScreen: false))
        XCTAssertFalse(LAAWorkDesktopList.shouldPoll(scenePhase: .background, isOnScreen: false))
        XCTAssertEqual(LAAWorkDesktopList.sessionsCacheTarget(archived: false), "list")
        XCTAssertEqual(LAAWorkDesktopList.sessionsCacheTarget(archived: true), "archived")
    }

    func testMatchingSessionFindsDirectIDAndDelegateSessionID() throws {
        let firstJSON: [String: Any] = [
            "id": "ses_0123456789abcdef",
            "name": "First",
            "nameSource": "owner",
            "requestId": "req-1",
            "delegateSessionId": "del_abc",
            "workspaceId": "ws_test",
            "profile": "test",
            "requested": [:],
            "observed": NSNull(),
            "phase": "idle",
            "createdAt": "2026-11-29T00:00:00Z",
            "updatedAt": "2026-11-29T00:00:00Z",
            "favorite": false,
            "events": ["lastSeq": 1, "oldestSeq": 1, "cursor": "c"]
        ]
        let second = try decodeSession("ses_fedcba9876543210", name: "Second")
        let first = try JSONDecoder().decode(LAAWorkSession.self, from: JSONSerialization.data(withJSONObject: firstJSON))
        let sessions = [first, second]

        XCTAssertEqual(LAAWorkDesktopList.matchingSession(for: "ses_fedcba9876543210", in: sessions)?.id, "ses_fedcba9876543210")
        XCTAssertEqual(LAAWorkDesktopList.matchingSession(for: "del_abc", in: sessions)?.id, "ses_0123456789abcdef")
        XCTAssertNil(LAAWorkDesktopList.matchingSession(for: "missing", in: sessions))
    }

    func testShowsVisibleLoadingOnlyForInitialEmptyFailureOrUserInitiated() {
        XCTAssertTrue(LAAWorkDesktopList.showsVisibleLoading(hasLoaded: false, hasItems: false, hasFailure: false, userInitiated: false))
        XCTAssertTrue(LAAWorkDesktopList.showsVisibleLoading(hasLoaded: false, hasItems: true, hasFailure: false, userInitiated: false))
        XCTAssertTrue(LAAWorkDesktopList.showsVisibleLoading(hasLoaded: true, hasItems: false, hasFailure: false, userInitiated: false))
        XCTAssertFalse(LAAWorkDesktopList.showsVisibleLoading(hasLoaded: true, hasItems: true, hasFailure: false, userInitiated: false))
        XCTAssertTrue(LAAWorkDesktopList.showsVisibleLoading(hasLoaded: true, hasItems: true, hasFailure: true, userInitiated: false))
        XCTAssertTrue(LAAWorkDesktopList.showsVisibleLoading(hasLoaded: true, hasItems: true, hasFailure: false, userInitiated: true))
    }

    func testProjectActivitiesMatchesPerProjectLookupAcrossInheritanceCyclesAndArchive() throws {
        let sessions = try [
            // Project A: archived decision ignored; running child + awaiting_decision grandchild inherit prj_a -> .decision(1)
            decodeSession("a_archived", projectId: "prj_a", phase: "awaiting_decision", archivedAt: "2026-12-12T00:00:00Z"),
            decodeSession("a_root", projectId: "prj_a", phase: "idle"),
            decodeSession("a_child", projectId: nil, parentId: "a_root", phase: "running"),
            decodeSession("a_grandchild", projectId: nil, parentId: "a_child", phase: "idle", pendingCount: 1),
            // Project B: running + created -> .running(2)
            decodeSession("b_run", projectId: "prj_b", phase: "running"),
            decodeSession("b_created", projectId: "prj_b", phase: "created"),
            // Project C: idle only -> .idle
            decodeSession("c_idle", projectId: "prj_c", phase: "idle"),
            // Project D: cycle terminates and counts both running rows -> .running(2)
            decodeSession("d_1", projectId: "prj_d", parentId: "d_2", phase: "running"),
            decodeSession("d_2", projectId: "prj_d", parentId: "d_1", phase: "running"),
            // Project E: active child whose archived parent carries prj_e -> .running(1)
            decodeSession("e_parent", projectId: "prj_e", phase: "idle", archivedAt: "2026-12-12T00:00:00Z"),
            decodeSession("e_child", projectId: nil, parentId: "e_parent", phase: "running")
        ]

        let activities = LAAWorkDesktopList.projectActivities(sessions: sessions)
        XCTAssertEqual(activities["prj_a"], .decision(1))
        XCTAssertEqual(activities["prj_b"], .running(2))
        XCTAssertNil(activities["prj_c"])
        XCTAssertEqual(activities["prj_d"], .running(2))
        XCTAssertEqual(activities["prj_e"], .running(1))

        for projectID in ["prj_a", "prj_b", "prj_c", "prj_d", "prj_e", "prj_missing"] {
            XCTAssertEqual(
                activities[projectID] ?? .idle,
                LAAWorkProjectActivity.of(projectID, sessions: sessions),
                "Parity mismatch for \(projectID)"
            )
        }
    }

    func testSelectionReconciliationPreservesExplicitClearAcrossPolls() {
        XCTAssertEqual(
            LAAWorkDesktopList.autoSelectSessionID(allPanesEmpty: true, userCleared: false, firstSessionID: "s1"),
            "s1"
        )
        XCTAssertNil(
            LAAWorkDesktopList.autoSelectSessionID(allPanesEmpty: true, userCleared: true, firstSessionID: "s1")
        )
        XCTAssertNil(
            LAAWorkDesktopList.autoSelectSessionID(allPanesEmpty: false, userCleared: false, firstSessionID: "s1")
        )
        XCTAssertNil(
            LAAWorkDesktopList.autoSelectSessionID(allPanesEmpty: true, userCleared: false, firstSessionID: nil)
        )

        XCTAssertEqual(
            LAAWorkDesktopList.reconciledSelection(current: nil, availableIDs: ["p1", "p2"], userCleared: false),
            "p1"
        )
        XCTAssertEqual(
            LAAWorkDesktopList.reconciledSelection(current: "p2", availableIDs: ["p1", "p2"], userCleared: false),
            "p2"
        )
        XCTAssertNil(
            LAAWorkDesktopList.reconciledSelection(current: nil, availableIDs: ["p1", "p2"], userCleared: true)
        )
        XCTAssertEqual(
            LAAWorkDesktopList.reconciledSelection(current: "p_deleted", availableIDs: ["p1", "p2"], userCleared: false),
            "p1"
        )
        XCTAssertNil(
            LAAWorkDesktopList.reconciledSelection(current: "p1", availableIDs: [], userCleared: false)
        )
    }

    func testLayeredEscapeAndSearchHandoffForSessionsAndProjects() {
        // Active or non-empty search takes precedence over clearing the open detail pane.
        XCTAssertEqual(LAAWorkDesktopList.escapeAction(searchFocused: true, query: "", hasSelection: true), .clearSearch)
        XCTAssertEqual(LAAWorkDesktopList.escapeAction(searchFocused: false, query: "S12", hasSelection: true), .clearSearch)
        // Whitespace-only query when unfocused falls through to clearing selection.
        XCTAssertEqual(LAAWorkDesktopList.escapeAction(searchFocused: false, query: "   ", hasSelection: true), .clearSelection)
        XCTAssertEqual(LAAWorkDesktopList.escapeAction(searchFocused: false, query: "", hasSelection: true), .clearSelection)
        // Nothing active -> return .none so SwiftUI passes Escape through.
        XCTAssertEqual(LAAWorkDesktopList.escapeAction(searchFocused: false, query: "", hasSelection: false), .none)

        // Search -> list handoff keeps a visible selection or falls back to the first match.
        XCTAssertEqual(LAAWorkDesktopList.searchHandoffTarget(current: "s2", orderedIDs: ["s1", "s2", "s3"]), "s2")
        XCTAssertEqual(LAAWorkDesktopList.searchHandoffTarget(current: "s_hidden", orderedIDs: ["s1", "s2"]), "s1")
        XCTAssertEqual(LAAWorkDesktopList.searchHandoffTarget(current: nil, orderedIDs: ["s1", "s2"]), "s1")
        XCTAssertNil(LAAWorkDesktopList.searchHandoffTarget(current: nil, orderedIDs: []))
    }

    func testSessionsAndProjectsMacCommandsGatePairingLoadingAndModals() {
        let sessionsReady = LAAWorkDesktopList.sessionsMacCommands(
            paired: true, loading: false, modalPresented: false, create: {}, focusSearch: {}, reload: {}
        )
        XCTAssertEqual(sessionsReady.newTitle, "New Session")
        XCTAssertTrue(sessionsReady.canCreate)
        XCTAssertTrue(sessionsReady.canSearch)
        XCTAssertTrue(sessionsReady.canReload)

        let sessionsLoading = LAAWorkDesktopList.sessionsMacCommands(
            paired: true, loading: true, modalPresented: false, create: {}, focusSearch: {}, reload: {}
        )
        XCTAssertTrue(sessionsLoading.canCreate)
        XCTAssertTrue(sessionsLoading.canSearch)
        XCTAssertFalse(sessionsLoading.canReload)

        let sessionsModal = LAAWorkDesktopList.sessionsMacCommands(
            paired: true, loading: false, modalPresented: true, create: {}, focusSearch: {}, reload: {}
        )
        XCTAssertFalse(sessionsModal.canCreate)
        XCTAssertFalse(sessionsModal.canSearch)
        XCTAssertFalse(sessionsModal.canReload)

        let projectsUnpaired = LAAWorkDesktopList.projectsMacCommands(
            paired: false, loading: false, modalPresented: false, create: {}, focusSearch: {}, reload: {}
        )
        XCTAssertEqual(projectsUnpaired.newTitle, "New Project")
        XCTAssertFalse(projectsUnpaired.canCreate)
        XCTAssertTrue(projectsUnpaired.canSearch)
        XCTAssertFalse(projectsUnpaired.canReload)

        let projectsModal = LAAWorkDesktopList.projectsMacCommands(
            paired: true, loading: false, modalPresented: true, create: {}, focusSearch: {}, reload: {}
        )
        XCTAssertFalse(projectsModal.canCreate)
        XCTAssertFalse(projectsModal.canSearch)
        XCTAssertFalse(projectsModal.canReload)
    }

    #if targetEnvironment(macCatalyst)
    func testSessionIndexCacheHitsAndInvalidatesOnEachInput() throws {
        var projects = [LAAWorkProject(id: "prj_a", name: "Alpha"), LAAWorkProject(id: "prj_b", name: "Beta")]
        var sessions = try [
            decodeSession("root", name: "Root", projectId: "prj_a", updatedAt: "2026-12-14T01:00:00Z"),
            decodeSession("child", name: "Child", parentId: "root", updatedAt: "2026-12-14T01:05:00Z"),
            decodeSession("leaf", name: "Leaf", parentId: "child", updatedAt: "2026-12-14T01:06:00Z"),
            decodeSession("pinned", name: "Pinned", projectId: "prj_b", updatedAt: "2026-12-14T00:30:00Z", favorite: true),
            decodeSession("other", name: "Other", updatedAt: "2026-12-14T00:10:00Z")
        ]
        var search = ""
        var projectOrder = false
        var expanded: Set<String> = []
        var revealID: String? = nil
        let cache = LAAWorkDesktopList.SessionIndexCache()
        func index() -> LAAWorkDesktopList.SessionIndex {
            cache.index(sessions: sessions, projects: projects, search: search,
                        projectOrder: projectOrder, expanded: expanded, revealID: revealID)
        }
        XCTAssertEqual(index().ordered.map(\.id), ["pinned", "root", "other"])
        for _ in 0..<20 { XCTAssertEqual(index().ordered.map(\.id), ["pinned", "root", "other"]) }
        XCTAssertEqual(cache.buildCount, 1, "stable inputs must hit the cache")
        revealID = "leaf"
        let revealed = index()
        XCTAssertEqual(cache.buildCount, 2)
        XCTAssertEqual(revealed.reveal?.ancestors, ["root", "child"])
        XCTAssertEqual(revealed.ordered.map(\.id), ["pinned", "root", "child", "leaf", "other"])
        XCTAssertEqual(revealed.depthsByID["leaf"], 2)
        revealID = nil
        XCTAssertNil(index().reveal)
        XCTAssertEqual(index().ordered.map(\.id), ["pinned", "root", "other"])
        XCTAssertEqual(cache.buildCount, 3)
        expanded = ["root"]
        let expanding = index()
        XCTAssertEqual(cache.buildCount, 4)
        XCTAssertEqual(expanding.ordered.map(\.id), ["pinned", "root", "child", "other"])
        XCTAssertEqual(expanding.depthsByID["child"], 1)
        search = "Leaf"
        XCTAssertEqual(index().ordered.map(\.id), ["leaf"])
        XCTAssertEqual(cache.buildCount, 5)
        search = ""
        XCTAssertEqual(index().ordered.map(\.id), ["pinned", "root", "child", "other"])
        XCTAssertEqual(cache.buildCount, 6)
        projectOrder = true
        XCTAssertEqual(index().ordered.map(\.id), ["root", "child", "pinned", "other"])
        XCTAssertEqual(cache.buildCount, 7)
        sessions[0] = try decodeSession("root", name: "Root Renamed", projectId: "prj_a", updatedAt: "2026-12-14T01:00:00Z")
        XCTAssertEqual(index().ordered.map(\.name), ["Root Renamed", "Child", "Pinned", "Other"])
        XCTAssertEqual(cache.buildCount, 8)
        projects[0] = LAAWorkProject(id: "prj_a", name: "Alpha Renamed")
        let renamedProject = index()
        XCTAssertEqual(cache.buildCount, 9)
        XCTAssertEqual(renamedProject.projectsByID["prj_a"]?.name, "Alpha Renamed")
        XCTAssertEqual(renamedProject.projectBySessionID["root"]?.name, "Alpha Renamed")
    }
    #endif

    func testSessionListFilterRetainsCompletedSubagentsOfActiveRootAndHidesSupersededErrorRoots() throws {
        let activeRoot = try decodeSession("root_active", phase: "running")
        let completedChild = try decodeSession("child_done", parentId: "root_active", phase: "idle",
                                               archivedAt: "2026-12-24T00:10:00Z")
        let archivedRoot = try decodeSession("root_archived", phase: "idle", archivedAt: "2026-12-23T20:00:00Z")
        let childOfArchived = try decodeSession("child_of_archived", parentId: "root_archived", phase: "idle",
                                                archivedAt: "2026-12-23T20:05:00Z")
        let supersededError = try decodeSession("root_meter_err", phase: "error", supersededBy: "root_successor")
        let childOfSuperseded = try decodeSession("child_of_meter_err", parentId: "root_meter_err", phase: "idle",
                                                  archivedAt: "2026-12-24T00:01:00Z")
        let successorRoot = try decodeSession("root_successor", phase: "running")
        let standaloneError = try decodeSession("root_standalone_err", phase: "error")

        let all = [
            activeRoot, completedChild, archivedRoot, childOfArchived,
            supersededError, childOfSuperseded, successorRoot, standaloneError,
        ]
        let visibleActive = LAAWorkSessionListFilter.filter(all, archived: false)
        XCTAssertEqual(visibleActive.map(\.id), ["root_active", "child_done", "root_successor", "root_standalone_err"])

        let tally = LAAWorkSessionTally(sessions: visibleActive)
        XCTAssertEqual(tally.running, 2, "Retained archived subagents must not inflate active session tallies")
        XCTAssertEqual(tally.waiting, 0)
    }
}
#endif
