#if LAA_BUILD
import XCTest
@testable import Conduit

@MainActor
final class LAAGroupsTests: XCTestCase {
    private func wire(_ groups: [[String: Any]], direct: [String: String] = ["laa-monet": "s-direct"]) -> AnyCodable {
        AnyCodable.from(["groups": groups, "direct": direct])
    }

    private var allStaff: [String: Any] {
        ["id": "all-staff", "kind": "all_staff", "name": "All Staff", "session_id": "s-main", "main": "laa-monet", "context": "",
         "members": ["laa-monet", "laa-argus", "laa-cfo", "laa-cio", "laa-cos", "laa-cso", "laa-cto"]]
    }

    private func store() -> LAAGroupsStore {
        LAAGroupsStore(defaults: UserDefaults(suiteName: "LAAGroupsTests.\(UUID().uuidString)")!)
    }

    func testDecodesListingAndKeepsUncensoredMonetOut() throws {
        let custom: [String: Any] = ["id": "0123456789ab", "kind": "custom", "name": "財務", "session_id": "s-c",
                                     "main": "laa-cfo", "context": "決算", "members": ["laa-cfo", "laa-monet-uncensored", "laa-monet"]]
        let listing = try XCTUnwrap(LAAGroupsDecoder.listing(wire([allStaff, custom])))
        XCTAssertEqual(listing.groups.map(\.id), ["all-staff", "0123456789ab"])
        XCTAssertEqual(listing.groups[1].members, ["laa-cfo", "laa-monet"], "the uncensored Monet is never a member")
        XCTAssertEqual(listing.groups[1].defaultAddressee, "laa-cfo")
        XCTAssertFalse(listing.groups[0].deletable)
        XCTAssertTrue(listing.groups[1].deletable)
        XCTAssertEqual(listing.direct["laa-monet"], "s-direct")
        XCTAssertFalse(listing.groups[0].callable.contains(.monetUncensored))
    }

    func testAddresseeDefaultsToMainAndResets() throws {
        let store = store()
        let listing = try XCTUnwrap(LAAGroupsDecoder.listing(wire([allStaff])))
        store.adopt(listing, dashboardID: UUID())
        let group = try XCTUnwrap(store.group(forSessionIDs: ["s-main"]))
        XCTAssertEqual(store.addressee(in: group), "laa-monet")
        store.pick("laa-cfo", in: group)
        XCTAssertEqual(store.addressee(in: group), "laa-cfo")
        store.pick("laa-monet-uncensored", in: group)
        XCTAssertEqual(store.addressee(in: group), "laa-cfo", "only members can be picked")
        store.resetAddressee(group)
        XCTAssertEqual(store.addressee(in: group), "laa-monet")
        XCTAssertNil(store.group(forSessionIDs: ["s-direct"]), "Monet's 1:1 is not a group")
    }

    func testSpeakerFollowsTheTurn() {
        let store = store()
        store.noteSpeaker("laa-cfo")
        store.turnStarted()
        XCTAssertEqual(store.liveSpeaker, "laa-cfo")
        XCTAssertEqual(store.turnSettled(), "laa-cfo")
        store.turnStarted()
        XCTAssertNil(store.liveSpeaker, "a turn with no speaker event is Monet's own")
        store.noteSpeaker("someone-else")
        store.turnStarted()
        XCTAssertNil(store.liveSpeaker)
    }

    func testDraftMembershipEdits() {
        var draft = LAAGroupDraft()
        XCTAssertEqual(draft.members, ["laa-monet"])
        XCTAssertFalse(draft.isValid, "needs a name")
        draft.name = "  財務  "
        draft.toggle(.cto)
        draft.toggle(.cfo)
        XCTAssertEqual(draft.members, ["laa-monet", "laa-cfo", "laa-cto"], "roster order")
        draft.setMain(.cfo)
        XCTAssertEqual(draft.main, "laa-cfo")
        draft.setMain(.cso)
        XCTAssertEqual(draft.main, "laa-cfo", "main must be a member")
        draft.toggle(.cfo)
        XCTAssertEqual(draft.main, "laa-monet", "a removed main hands over to Monet")
        draft.toggle(.monet)
        draft.toggle(.cto)
        XCTAssertEqual(draft.members, ["laa-cto"], "the last member stays")
        draft.toggle(.monetUncensored)
        XCTAssertEqual(draft.members, ["laa-cto"])
        XCTAssertTrue(draft.isValid)
        XCTAssertEqual(draft.trimmedName, "財務")
    }

    func testEmployeeChatLinkCarriesAGroupConversation() throws {
        let workspace = WidgetWorkspaceID(dashboardID: UUID(), profile: "laa-monet")
        let reference = WidgetConversationReference(kind: .dashboard, scopeProfile: "laa-monet", botName: nil, botLabel: nil,
                                                    sessionID: "s-group", isUnverified: false)
        let link = try XCTUnwrap(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: reference))
        let parsed = try XCTUnwrap(WidgetLaunchLink(url: link.url))
        XCTAssertEqual(parsed.reference?.sessionID, "s-group")
        let other = WidgetConversationReference(kind: .dashboard, scopeProfile: "laa-cfo", botName: nil, botLabel: nil,
                                                sessionID: "s-group", isUnverified: false)
        XCTAssertNil(WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: other))
    }

    func testGroupDeepLinks() throws {
        XCTAssertEqual(LAANotificationMeta.chatLinkGroup(try XCTUnwrap(URL(string: "laa://chat/all-staff"))), "all-staff")
        XCTAssertEqual(LAANotificationMeta.chatLinkGroup(try XCTUnwrap(URL(string: "laa://chat/routines"))), "routines")
        XCTAssertEqual(LAANotificationMeta.chatLinkGroup(try XCTUnwrap(URL(string: "laa://chat/0123456789ab"))), "0123456789ab")
        XCTAssertNil(LAANotificationMeta.chatLinkGroup(try XCTUnwrap(URL(string: "laa://chat/laa-cfo"))))
    }
}
#endif
