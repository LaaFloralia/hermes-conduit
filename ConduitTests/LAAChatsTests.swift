#if LAA_BUILD
import XCTest
@testable import Conduit

final class LAAChatsTests: XCTestCase {
    private let person = LAAChatsPerson(profile: "laa-cfo", name: "Morgan", role: "CFO", available: true)
    private var room: GroupRoom {
        GroupRoom(roomID: "r", name: "Design team", members: [
            GroupMember(memberID: "laa-cto", profile: "laa-cto", handle: "ada", displayName: "Ada", target: nil, extra: [:])
        ], authorityGatewayID: "gateway", authorityEpoch: 1, revision: 1, createdAt: 1, updatedAt: 2,
                  disbandedAt: nil, latestSeq: nil)
    }
    func testSearchMatchesNamesRolesGroupsAndMembers() {
        XCTAssertTrue(LAAChatsSearch.person(person, matches: " mOrGaN "))
        XCTAssertTrue(LAAChatsSearch.person(person, matches: "cfo"))
        XCTAssertTrue(LAAChatsSearch.room(room, matches: "DESIGN"))
        XCTAssertTrue(LAAChatsSearch.room(room, matches: "ada"))
        XCTAssertFalse(LAAChatsSearch.room(room, matches: "nothing"))
        XCTAssertTrue(LAAChatsSearch.person(person, matches: "  "))
    }

    func testSearchDoesNotClaimNoResultsBeforeGroupsAreReady() {
        XCTAssertEqual(LAAChatsSearch.emptySearchState(groups: .ready), .ready)
        XCTAssertEqual(LAAChatsSearch.emptySearchState(groups: .loading), .loading)
        XCTAssertEqual(LAAChatsSearch.emptySearchState(groups: .failed("failure")), .failed(""))
        XCTAssertEqual(LAAChatsSearch.emptySearchState(groups: .unsupported), .failed(""))
        XCTAssertEqual(LAAChatsSearch.emptySearchState(groups: .offline), .offline)
    }

    // D-16: Chat → Monet → Back showed Hermes' no-reply token as Monet's preview.

    func testSentinelMatchesOnlyTheWholeTrimmedCaseSensitiveToken() {
        XCTAssertTrue(LAAChatsPreview.isNoReplySentinel("[SILENT]"))
        XCTAssertTrue(LAAChatsPreview.isNoReplySentinel("  [SILENT]\n"))
        XCTAssertFalse(LAAChatsPreview.isNoReplySentinel("[silent]"))
        XCTAssertFalse(LAAChatsPreview.isNoReplySentinel("[SILENT] done"))
        XCTAssertFalse(LAAChatsPreview.isNoReplySentinel("Runs that answer [SILENT] never notify."))
        XCTAssertFalse(LAAChatsPreview.isNoReplySentinel("> [SILENT]"))
        XCTAssertFalse(LAAChatsPreview.isNoReplySentinel("SILENT"))
        XCTAssertFalse(LAAChatsPreview.isNoReplySentinel(""))
    }

    func testLivePreviewSkipsAnAssistantSentinelAndKeepsThePreviousRowAndTime() {
        let rows = [
            ChatMessage(id: "u1", role: .user, content: "予定を見て", timestamp: "1"),
            ChatMessage(id: "a1", role: .assistant, content: "午前は空いています。", timestamp: "2"),
            ChatMessage(id: "a2", role: .assistant, content: " [SILENT]\n", timestamp: "3")
        ]
        let chosen = LAAChatsPreview.latest(rows)
        XCTAssertEqual(chosen?.id, "a1")
        let preview = LAAChatsPreview.choose(live: chosen, cached: nil, roster: "[SILENT]")
        XCTAssertEqual(preview?.text, "午前は空いています。")
        XCTAssertEqual(preview?.timestamp, "2")
    }

    func testLivePreviewKeepsUserInlineAndQuotedText() {
        let user = ChatMessage(id: "u", role: .user, content: "[SILENT]", timestamp: "1")
        XCTAssertEqual(LAAChatsPreview.latest([user])?.id, "u")
        let inline = ChatMessage(id: "a", role: .assistant, content: "Cron replies [SILENT] when idle.", timestamp: "2")
        XCTAssertEqual(LAAChatsPreview.latest([user, inline])?.id, "a")
        let quoted = ChatMessage(id: "q", role: .user,
                                 content: "\(ReplyQuoteEnvelope.marker)\n> [SILENT]\n\nWhy?", timestamp: "3")
        XCTAssertEqual(LAAChatsPreview.latest([inline, quoted])?.id, "q")
        let notice = ChatMessage(id: "s", role: .system, content: "Model switched", timestamp: "4")
        let empty = ChatMessage(id: "e", role: .assistant, content: "", timestamp: "5")
        XCTAssertEqual(LAAChatsPreview.latest([quoted, notice, empty])?.id, "q")
    }

    func testCachedPreviewUsesTheSameRoleAwarePredicate() throws {
        let rows = try [
            ChatMessage(id: "a1", role: .assistant, content: "まとめました。", timestamp: "1"),
            ChatMessage(id: "a2", role: .assistant, content: "[SILENT]", timestamp: "2")
        ].map { try XCTUnwrap(OfflineCachedMessage($0)) }
        XCTAssertEqual(LAAChatsPreview.latest(rows)?.id, "a1")
        let user = try XCTUnwrap(OfflineCachedMessage(ChatMessage(id: "u", role: .user, content: "[SILENT]", timestamp: "3")))
        XCTAssertEqual(LAAChatsPreview.latest(rows + [user])?.id, "u")
        XCTAssertNil(LAAChatsPreview.latest([rows[1]]))
    }

    func testFallbackOrderSkipsSentinelOnlySourcesAndHidesAnExactRosterToken() throws {
        let silentLive = ChatMessage(id: "a", role: .assistant, content: "[SILENT]", timestamp: "9")
        let cached = try XCTUnwrap(OfflineCachedMessage(
            ChatMessage(id: "c", role: .assistant, content: "前回の要点です。", timestamp: "5")))
        // Live has only the token: the cached row and its time stand.
        let fromCache = LAAChatsPreview.choose(live: LAAChatsPreview.latest([silentLive]), cached: cached, roster: "[SILENT]")
        XCTAssertEqual(fromCache?.text, "前回の要点です。")
        XCTAssertEqual(fromCache?.timestamp, "5")
        // The roster's role-less preview: an exact token shows nothing, other text stays as sent.
        XCTAssertNil(LAAChatsPreview.choose(live: nil, cached: nil, roster: " [SILENT] "))
        XCTAssertNil(LAAChatsPreview.choose(live: nil, cached: nil, roster: nil))
        let roster = LAAChatsPreview.choose(live: nil, cached: nil, roster: "[SILENT] は通知しません")
        XCTAssertEqual(roster?.text, "[SILENT] は通知しません")
        XCTAssertNil(roster?.timestamp)
        // A live row wins over older sources, as before.
        let live = ChatMessage(id: "l", role: .user, content: "ありがとう", timestamp: "10")
        XCTAssertEqual(LAAChatsPreview.choose(live: live, cached: cached, roster: "older")?.text, "ありがとう")
    }

    // BUS-558: the model-change notice became the list preview.

    func testInternalNoticesNeverBecomeThePreview() throws {
        let notice = "[System: The active model for this chat has changed to claude-opus-5-5 via provider claude-subscription-directsdk-experimental. From this point forward, respond as that model.]"
        XCTAssertNil(LAAChatsPreview.choose(live: nil, cached: nil, roster: notice))
        XCTAssertNil(LAAChatsPreview.choose(live: nil, cached: nil, roster: "[System: Something internal]"))
        let rows = try [
            ChatMessage(id: "a", role: .assistant, content: "承知しました。", timestamp: "1"),
            ChatMessage(id: "n", role: .user, content: notice, timestamp: "2")
        ].map { try XCTUnwrap(OfflineCachedMessage($0)) }
        XCTAssertEqual(LAAChatsPreview.latest(rows)?.id, "a")
        XCTAssertEqual(LAAChatsPreview.choose(live: nil, cached: nil, roster: "明日の予定です")?.text, "明日の予定です")
    }

    func testMacSelectionMatchesMonetVariantsEmployeesAndRoomsButNeverUnknownPrefixes() {
        let monetID = LAAChatsRowID.person("laa-monet")
        let variantID = LAAChatsRowID.person("laa-monet-uncensored")
        let employeeID = LAAChatsRowID.person("laa-cfo")
        let roomID = LAAChatsRowID.room("room-1")
        let unknownID = "unknown.11111111-2222-3333-4444-555555555555"

        let monetSelected = LAAChatsListSelection(profile: "laa-monet", roomID: nil)
        XCTAssertTrue(monetSelected.matches(rowID: monetID))
        XCTAssertFalse(monetSelected.matches(rowID: variantID))
        XCTAssertFalse(monetSelected.matches(rowID: employeeID))
        XCTAssertFalse(monetSelected.matches(rowID: roomID))
        XCTAssertFalse(monetSelected.matches(rowID: unknownID))

        let variantSelected = LAAChatsListSelection(profile: "laa-monet-uncensored", roomID: nil)
        XCTAssertTrue(variantSelected.matches(rowID: variantID))
        XCTAssertFalse(variantSelected.matches(rowID: monetID))

        let roomSelected = LAAChatsListSelection(profile: "laa-monet", roomID: "room-1")
        XCTAssertTrue(roomSelected.matches(rowID: roomID))
        XCTAssertFalse(roomSelected.matches(rowID: monetID))
        XCTAssertFalse(roomSelected.matches(rowID: unknownID))

        // Regression: slicing an unrelated prefix by "room.".count must never match.
        let slicedSuffix = String(unknownID.dropFirst("room.".count))
        let collidingRoomSelection = LAAChatsListSelection(profile: nil, roomID: slicedSuffix)
        XCTAssertFalse(collidingRoomSelection.matches(rowID: unknownID))
    }

    /// A group row lights while its conversation (one of Monet's) is open;
    /// Monet's own row does not light then.
    func testMacSelectionMatchesTheOpenGroupAndNotMonet() {
        let groupSelected = LAAChatsListSelection(profile: nil, roomID: nil, groupID: LAAGroup.allStaffID)
        XCTAssertFalse(groupSelected.isEmpty)
        XCTAssertTrue(groupSelected.matches(rowID: LAAChatsRowID.group(LAAGroup.allStaffID)))
        XCTAssertFalse(groupSelected.matches(rowID: LAAChatsRowID.group(LAAGroup.routinesID)))
        XCTAssertFalse(groupSelected.matches(rowID: LAAChatsRowID.person("laa-monet")))
        let stale = LAAChatsListSelection(profile: "laa-monet", roomID: nil, groupID: "team")
        XCTAssertFalse(stale.matches(rowID: LAAChatsRowID.person("laa-monet")))
        XCTAssertFalse(LAAChatsListSelection(profile: "laa-monet", roomID: nil).matches(rowID: LAAChatsRowID.group("team")))
    }

    func testGroupSearchMatchesNameAndMembers() {
        let group = LAAGroup(id: "team", kind: .custom, name: "Planning", members: ["laa-monet", "laa-cto"],
                             main: "laa-cto", context: "", sessionID: "s1")
        let row = LAAChatsGroupRow(group: group)
        XCTAssertTrue(LAAChatsSearch.group(row, matches: "plan"))
        XCTAssertTrue(LAAChatsSearch.group(row, matches: "ada"))
        XCTAssertFalse(LAAChatsSearch.group(row, matches: "morgan"))
        let allStaff = LAAChatsGroupRow(group: LAAGroup(id: LAAGroup.allStaffID, kind: .allStaff, name: "", members: ["laa-monet"],
                                                        main: "laa-monet", context: "", sessionID: "s2"))
        XCTAssertEqual(allStaff.name, LAACopy.Groups.allStaff)
        XCTAssertTrue(LAAChatsSearch.group(allStaff, matches: "all staff"))
    }

    func testMacKeyboardNavigationStepsFromSelectedRowWhenUnfocused() {
        let rows = [
            LAAChatsRowID.person("laa-monet"),
            LAAChatsRowID.person("laa-monet-uncensored"),
            LAAChatsRowID.person("laa-cfo"),
            LAAChatsRowID.room("room-1")
        ]
        // Clicking Monet selects it without always setting FocusState: Down advances past Monet.
        XCTAssertEqual(LAAChatsListNavigation.nextFocus(current: nil, selected: rows[0], in: rows, delta: 1), rows[1])
        XCTAssertEqual(LAAChatsListNavigation.nextFocus(current: nil, selected: rows[0], in: rows, delta: -1), rows[0])
        // Explicit keyboard focus takes precedence over selection and clamps at both ends.
        XCTAssertEqual(LAAChatsListNavigation.nextFocus(current: rows[2], selected: rows[0], in: rows, delta: 1), rows[3])
        XCTAssertEqual(LAAChatsListNavigation.nextFocus(current: rows[3], selected: rows[0], in: rows, delta: 1), rows[3])
        XCTAssertEqual(LAAChatsListNavigation.nextFocus(current: rows[2], selected: rows[0], in: rows, delta: -1), rows[1])
        // Without focus or selection, Down starts at first and Up starts at last.
        XCTAssertEqual(LAAChatsListNavigation.nextFocus(current: nil, selected: nil, in: rows, delta: 1), rows[0])
        XCTAssertEqual(LAAChatsListNavigation.nextFocus(current: nil, selected: nil, in: rows, delta: -1), rows[3])
        XCTAssertNil(LAAChatsListNavigation.nextFocus(current: nil, selected: nil, in: [], delta: 1))
        // Toggling search off clears query; Return falls back to first match while searching.
        let closed = LAAChatsListNavigation.toggledSearch(showSearch: true, query: "monet")
        XCTAssertFalse(closed.showSearch)
        XCTAssertEqual(closed.query, "")
        XCTAssertEqual(LAAChatsListNavigation.targetToOpen(focused: nil, selected: nil, in: rows, searching: true), rows[0])
        XCTAssertNil(LAAChatsListNavigation.reconciledFocus(current: LAAChatsRowID.person("absent"), in: rows))
    }

    // Mac 2612091715: a group whose reply was a Drive link previewed as
    // `hortensia://drive?acc…`; links read as labels, files as their names.
    func testPreviewReadsLinksAsLabelsAndFilesAsNames() {
        let drive = "hortensia://drive?account=workspace&id=17wP4n2vwRPEfcX3eHG5rh86dLfaT7nTO&kind=file"
        XCTAssertEqual(LAAChatsPreview.excerpt("\(drive)\n[Atelier v2](\(drive))"), "Google Drive Atelier v2")
        XCTAssertEqual(LAAChatsPreview.excerpt("[](\(drive)) を確認"), "Google Drive を確認")
        XCTAssertEqual(LAAChatsPreview.excerpt("結果は /Users/laa/work/x/RESULT.md:12 です"), "結果は RESULT.md:12 です")
        XCTAssertEqual(LAAChatsPreview.excerpt("詳細: [手順書](https://example.com/a)"), "詳細: 手順書")
        // A code span stays as written, as in the transcript.
        XCTAssertEqual(LAAChatsPreview.excerpt("`Conduit/App.swift` を直しました"), "Conduit/App.swift を直しました")
        XCTAssertEqual(LAAChatsPreview.excerpt("比率は 1.2/3.4 です"), "比率は 1.2/3.4 です")
        let group = LAAChatsPreview.groupExcerpt(role: .assistant, text: drive, speaker: "laa-cto")
        XCTAssertTrue(group.hasSuffix("Google Drive"))
        XCTAssertFalse(group.contains("hortensia://"))
    }

    func testPreviewReadsOnlyTheHeadOfALongReply() {
        let long = String(repeating: "あ ", count: 400)
        let head = LAAChatsPreviewText.head(of: long)
        XCTAssertLessThan(head.count, LAAChatsPreviewText.headLimit + 1)
        XCTAssertFalse(head.hasSuffix(" "))
        XCTAssertEqual(LAAChatsPreviewText.head(of: "短い"), "短い")
    }

    func testPhoneSkipsSnapshotRecomputeWhileCoveredOnceCached() {
        // Initial render computes even if covered (e.g. cold deep link into a conversation).
        XCTAssertTrue(LAAChatsView.shouldRecomputeSnapshot(desktop: false, shown: false, hasCachedSnapshot: false))
        // Once cached, iPhone skips rebuilding the snapshot while covered or off-tab.
        XCTAssertFalse(LAAChatsView.shouldRecomputeSnapshot(desktop: false, shown: false, hasCachedSnapshot: true))
        // Returning to the Chat list recomputes immediately.
        XCTAssertTrue(LAAChatsView.shouldRecomputeSnapshot(desktop: false, shown: true, hasCachedSnapshot: true))
        // Mac split view keeps updating live alongside the open conversation.
        XCTAssertTrue(LAAChatsView.shouldRecomputeSnapshot(desktop: true, shown: false, hasCachedSnapshot: true))
        XCTAssertTrue(LAAChatsView.shouldRecomputeSnapshot(desktop: true, shown: true, hasCachedSnapshot: true))
    }

    func testListTasksGateOnScenePhaseVisibilityAndModalCoverage() {
        XCTAssertTrue(LAAChatsView.shouldRunListTasks(
            scenePhase: .active, isOnScreen: true, desktop: false, shown: true, modalPresented: false
        ))
        XCTAssertFalse(LAAChatsView.shouldRunListTasks(
            scenePhase: .inactive, isOnScreen: true, desktop: false, shown: true, modalPresented: false
        ))
        XCTAssertFalse(LAAChatsView.shouldRunListTasks(
            scenePhase: .background, isOnScreen: true, desktop: false, shown: true, modalPresented: false
        ))
        XCTAssertFalse(LAAChatsView.shouldRunListTasks(
            scenePhase: .active, isOnScreen: true, desktop: false, shown: false, modalPresented: false
        ))
        XCTAssertFalse(LAAChatsView.shouldRunListTasks(
            scenePhase: .active, isOnScreen: true, desktop: false, shown: true, modalPresented: true
        ))
        // Mac unfocused-but-visible window stays active; off-screen or modal pauses.
        XCTAssertTrue(LAAChatsView.shouldRunListTasks(
            scenePhase: .inactive, isOnScreen: true, desktop: true, shown: true, modalPresented: false
        ))
        XCTAssertFalse(LAAChatsView.shouldRunListTasks(
            scenePhase: .active, isOnScreen: false, desktop: true, shown: true, modalPresented: false
        ))
        XCTAssertFalse(LAAChatsView.shouldRunListTasks(
            scenePhase: .active, isOnScreen: true, desktop: true, shown: true, modalPresented: true
        ))
    }

    func testModelAllowListRefreshGatesOnForegroundAndChatTab() {
        // Active Chat tab (list or pushed conversation) refreshes model lineup.
        XCTAssertTrue(LAAChatsView.shouldRefreshModelAllowList(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: true
        ))
        XCTAssertFalse(LAAChatsView.shouldRefreshModelAllowList(
            scenePhase: .active, isOnScreen: true, desktop: false, tabActive: false
        ))
        XCTAssertFalse(LAAChatsView.shouldRefreshModelAllowList(
            scenePhase: .background, isOnScreen: true, desktop: false, tabActive: true
        ))
        XCTAssertFalse(LAAChatsView.shouldRefreshModelAllowList(
            scenePhase: .inactive, isOnScreen: true, desktop: false, tabActive: true
        ))
        XCTAssertFalse(LAAChatsView.shouldRefreshModelAllowList(
            scenePhase: .active, isOnScreen: false, desktop: true, tabActive: true
        ))
    }

    func testAllProfilesPollingPausesDuringModalSheet() {
        XCTAssertTrue(LAAChatsView.shouldPollAllProfiles(
            scenePhase: .active, isOnScreen: true, desktop: false, shown: true,
            connected: true, allProfilesOn: true, modalPresented: false
        ))
        XCTAssertFalse(LAAChatsView.shouldPollAllProfiles(
            scenePhase: .active, isOnScreen: true, desktop: false, shown: true,
            connected: true, allProfilesOn: true, modalPresented: true
        ))
    }

    @MainActor
    func testChatsContentEquatableShortCircuitsWhenVisualInputsMatch() {
        let snap1 = LAAChatsSnapshot(
            people: [person],
            rooms: [],
            groupsState: .ready,
            canCreateChat: true,
            canCreateGroup: true,
            unreadByProfile: ["laa-cfo": 1],
            groups: []
        )
        let snap2 = LAAChatsSnapshot(
            people: [person],
            rooms: [],
            groupsState: .ready,
            canCreateChat: true,
            canCreateGroup: true,
            unreadByProfile: ["laa-cfo": 2],
            groups: []
        )
        let a = LAAChatsContent(
            snapshot: snap1, settingsAvailable: true, isListActive: false,
            openStaffModels: {}, openPerson: { _ in }, newChat: {}, newGroup: {},
            openSettings: {}, retry: {}, searchChanged: {}
        )
        let b = LAAChatsContent(
            snapshot: snap1, settingsAvailable: true, isListActive: false,
            openStaffModels: {}, openPerson: { _ in }, newChat: {}, newGroup: {},
            openSettings: {}, retry: {}, searchChanged: {}
        )
        let c = LAAChatsContent(
            snapshot: snap2, settingsAvailable: true, isListActive: false,
            openStaffModels: {}, openPerson: { _ in }, newChat: {}, newGroup: {},
            openSettings: {}, retry: {}, searchChanged: {}
        )
        let d = LAAChatsContent(
            snapshot: snap1, settingsAvailable: true, isListActive: true,
            openStaffModels: {}, openPerson: { _ in }, newChat: {}, newGroup: {},
            openSettings: {}, retry: {}, searchChanged: {}
        )
        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, c)
        XCTAssertNotEqual(a, d)
    }
}
#endif
