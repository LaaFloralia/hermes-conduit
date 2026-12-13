#if LAA_BUILD
import XCTest
@testable import Conduit

@MainActor
final class LAAGroupsTests: XCTestCase {
    func testDeletionProtectsBothBuiltInsEvenWithCustomKind() {
        for id in [LAAGroup.allStaffID, LAAGroup.routinesID] {
            let row = LAAGroup(id: id, kind: .custom, name: "Alias", members: ["laa-cfo"],
                               main: "laa-cfo", context: "", sessionID: "session")
            XCTAssertFalse(row.deletable)
        }
    }

    private func wire(_ groups: [[String: Any]], direct: [String: String] = ["laa-monet": "s-direct"]) -> AnyCodable {
        AnyCodable.from(["groups": groups, "direct": direct])
    }

    private var allStaff: [String: Any] {
        ["id": "all-staff", "kind": "all_staff", "name": "All Staff", "session_id": "s-main", "main": "laa-monet", "context": "",
         "members": ["laa-monet", "laa-cmo", "laa-cfo", "laa-cpo", "laa-cto", "laa-clo", "laa-cso", "laa-design", "laa-researcher", "laa-reviewer", "laa-argus", "laa-cro"]]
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

    func testGroupListIconsAndRoutineSpeakerResolution() throws {
        let allMembers = LAAGroup.eligible.map(LAAGroup.profile)
        let allStaffGroup = LAAGroup(id: LAAGroup.allStaffID, kind: .allStaff, name: "All Staff",
                                     members: allMembers, main: LAAGroup.monet, context: "", sessionID: "s-all")
        XCTAssertEqual(LAAGroupRowIconModel.resolve(for: allStaffGroup), .memberFaces(LAAGroup.eligible))

        let routinesGroup = LAAGroup(id: LAAGroup.routinesID, kind: .routines, name: "定期実行",
                                     members: allMembers, main: LAAGroup.monet, context: "", sessionID: "s-routines")
        XCTAssertEqual(LAAGroupRowIconModel.resolve(for: routinesGroup), .routinesIcon)

        let customMulti = LAAGroup(id: "abc123def456", kind: .custom, name: "財務",
                                   members: ["laa-monet", "laa-cfo", "laa-cto"], main: "laa-cfo", context: "", sessionID: "s-c1")
        XCTAssertEqual(LAAGroupRowIconModel.resolve(for: customMulti), .memberFaces([.cfo, .monet, .cto]))

        let customSolo = LAAGroup(id: "abc123def457", kind: .custom, name: "Solo",
                                  members: ["laa-cto"], main: "laa-cto", context: "", sessionID: "s-c2")
        XCTAssertEqual(LAAGroupRowIconModel.resolve(for: customSolo), .singleStaff(.cto))

        // Scheduled-run speaker resolution uses display_metadata.speaker first, then title prefix fallback.
        XCTAssertEqual(LAASender.reportStaff(speaker: "laa-cfo", title: "キャンペーン・助成金"), .cfo)
        XCTAssertEqual(LAASender.reportStaff(speaker: "laa-cto", title: "Conduitプラグイン更新の判定"), .cto)
        XCTAssertEqual(LAASender.reportStaff(speaker: nil, title: "Shannon｜相場チェック"), .cro)
        XCTAssertEqual(LAASender.reportStaff(speaker: nil, title: "Sherlock｜相場チェック"), .cro)
        XCTAssertEqual(LAASender.reportStaff(speaker: nil, title: "Ada｜進行整理"), .cto)
        XCTAssertNil(LAASender.reportStaff(speaker: nil, title: "Merlin｜進行整理"))
        XCTAssertNil(LAASender.reportStaff(speaker: nil, title: "一般チェック"))

        // Offline cache round-trips laaSpeaker and additive attribution fields.
        var msg = ChatMessage(id: "r1", role: .system,
                              content: "[Cron job \"キャンペーン・助成金\" report: shown in the chat, no reply asked for]\n\n確認済み",
                              timestamp: "2026-11-30T00:00:00Z")
        msg.laaSpeaker = "laa-cfo"
        msg.laaSourceKind = .routineReport
        msg.laaOwnerNote = true
        let cached = try XCTUnwrap(OfflineCachedMessage(msg))
        XCTAssertEqual(cached.laaSpeaker, "laa-cfo")
        XCTAssertEqual(cached.laaSourceKind, .routineReport)
        XCTAssertTrue(cached.laaOwnerNote)
        XCTAssertEqual(cached.chatMessage.laaSpeaker, "laa-cfo")
        XCTAssertEqual(cached.chatMessage.laaSourceKind, .routineReport)
        XCTAssertTrue(cached.chatMessage.laaOwnerNote)
        XCTAssertEqual(LAAChatsPreview.latestInRoutines([cached])?.id, "r1")
        XCTAssertEqual(LAAChatsPreview.groupExcerpt(role: .system, text: msg.content, speaker: "laa-cfo"),
                       "Morgan · キャンペーン・助成金")
    }
}
#endif

#if LAA_BUILD
extension LAAGroupsTests {
    func testGroupMentionPresentationLinksStaffAndLeavesUnsafeTokensPlain() throws {
        let group = LAAGroup(id: LAAGroup.allStaffID, kind: .allStaff, name: "All Staff",
                             members: LAAGroup.eligible.map(LAAGroup.profile), main: LAAGroup.monet,
                             context: "", sessionID: "s-all")
        let linked = LAAGroupChatMentions.linkingMarkdown(
            "@Monet please ask @CFO. @nobody stays plain, owner@example.com and a@all too. `echo @cto` `@all`",
            group: group
        )
        XCTAssertTrue(linked.contains("[@Monet](conduit-mention://agent?"))
        XCTAssertTrue(linked.contains("p=laa-monet)"))
        XCTAssertTrue(linked.contains("[@CFO](conduit-mention://agent?"))
        XCTAssertTrue(linked.contains("p=laa-cfo)"))
        XCTAssertTrue(linked.contains("@nobody stays plain"))
        XCTAssertTrue(linked.contains("owner@example.com"))
        XCTAssertTrue(linked.contains("a@all"))
        XCTAssertTrue(linked.contains("`echo @cto`"), "multi-token inline code is not a mention")
        XCTAssertTrue(linked.contains("`@all`"), "broadcast tag in inline code stays code")
        let cfoURL = try XCTUnwrap(URL(string: "conduit-mention://agent?c=0D7A5F&p=laa-cfo"))
        XCTAssertEqual(GroupRoomMentions.profile(ofLink: cfoURL), "laa-cfo")
        XCTAssertEqual(GroupRoomMentions.tint(ofLink: cfoURL)?.hex, "#0D7A5F")
        XCTAssertNotNil(LAAGroupChatMentions.staffTints["laa-monet"])
        XCTAssertNotNil(LAAGroupChatMentions.staffTints["laa-cso"])
        XCTAssertNotNil(LAAGroupChatMentions.staffTints["laa-researcher"])
        XCTAssertNotNil(LAAGroupChatMentions.staffTints["laa-design"])
    }

    func testAllStaffBulletsAndStandaloneBacktickMentionsRenderAsTintedLinks() throws {
        let group = LAAGroup(id: LAAGroup.allStaffID, kind: .allStaff, name: "All Staff",
                             members: LAAGroup.eligible.map(LAAGroup.profile), main: LAAGroup.monet,
                             context: "", sessionID: "s-all")
        let incident = """
        この場で 2 人にも短く視点をもらいます！
        - `@Iris`：iPhone 画面で疲れにくい改行リズム・余白のコツ
        - `@CPO`：All Staff で複数人が答える時の重複カット・要点圧縮の肝
        ・@Fermi：出典チェック
        • @Ada：基盤確認
        -@Talos：権限監査
        「@Argus」と `@Shannon` と `@CMO` と [see `@Iris`](https://example.com) と `run @Iris check` と ``@Ada``
        ```
        - @Iris
        - `@CPO`
        ```
        """
        let linked = LAAGroupChatMentions.linkingMarkdown(incident, group: group)
        XCTAssertTrue(linked.contains("- [@Iris](conduit-mention://agent?c=BE185D&p=laa-design)：iPhone"), linked)
        XCTAssertTrue(linked.contains("- [@CPO](conduit-mention://agent?c=4338CA&p=laa-cpo)：All Staff"), linked)
        XCTAssertTrue(linked.contains("・[@Fermi](conduit-mention://agent?c=6D28D9&p=laa-researcher)：出典チェック"), linked)
        XCTAssertTrue(linked.contains("• [@Ada](conduit-mention://agent?c=2563EB&p=laa-cto)：基盤確認"), linked)
        XCTAssertTrue(linked.contains("-[@Talos](conduit-mention://agent?c=B91C1C&p=laa-cso)：権限監査"), linked)
        XCTAssertTrue(linked.contains("「[@Argus](conduit-mention://agent?c=0E7490&p=laa-argus)」"), linked)
        XCTAssertTrue(linked.contains("[@Shannon](conduit-mention://agent?c=B45309&p=laa-cro)"), linked)
        XCTAssertTrue(linked.contains("[@CMO](conduit-mention://agent?c=9D174D&p=laa-cmo)"), linked)
        // Safety exclusions must remain intact
        XCTAssertTrue(linked.contains("[see `@Iris`](https://example.com)"), linked)
        XCTAssertTrue(linked.contains("`run @Iris check`"), linked)
        XCTAssertTrue(linked.contains("``@Ada``"), linked)
        XCTAssertTrue(linked.contains("```\n- @Iris\n- `@CPO`\n```"), linked)

        // Bridged bullet line renders tinted mention + 3D icon attachment for Iris
        let bulletLine = "- [@Iris](conduit-mention://agent?c=BE185D&p=laa-design)：余白のコツ"
        let parsed = InlineMarkdownContent.parseInlineMarkdown(bulletLine)
        let bridged = SelectableTextView.bridge(parsed, defaultFont: .preferredFont(forTextStyle: .body),
                                                defaultColor: .label, linkColor: .link)
        var attachments: [NSTextAttachment] = []
        bridged.enumerateAttribute(.attachment, in: NSRange(location: 0, length: bridged.length)) { value, _, _ in
            if let attachment = value as? NSTextAttachment { attachments.append(attachment) }
        }
        XCTAssertEqual(attachments.count, 1)
        XCTAssertTrue(bridged.string.contains("@Iris"))
        XCTAssertFalse(bridged.string.contains("`"))
    }

    func testPromotedResearcherAndDesignAreEligibleAndMentionLinked() throws {
        XCTAssertTrue(LAAGroup.eligible.contains(.researcher))
        XCTAssertTrue(LAAGroup.eligible.contains(.design))
        XCTAssertTrue(LAAGroup.eligible.contains(.reviewer))
        XCTAssertEqual(LAAGroup.validatedSpeaker("laa-researcher"), "laa-researcher")
        XCTAssertEqual(LAAGroup.validatedSpeaker("laa-design"), "laa-design")
        XCTAssertEqual(LAAGroup.validatedSpeaker("laa-reviewer"), "laa-reviewer")
        XCTAssertTrue(LAAStaff.reviewer.supportsCalls)
        XCTAssertNotNil(WidgetLaunchLink(
            action: .employeeChat,
            workspace: WidgetWorkspaceID(dashboardID: UUID(), profile: "laa-researcher"),
            reference: nil
        ))
        XCTAssertNotNil(WidgetLaunchLink(
            action: .employeeChat,
            workspace: WidgetWorkspaceID(dashboardID: UUID(), profile: "laa-design"),
            reference: nil
        ))

        let group = LAAGroup(id: LAAGroup.allStaffID, kind: .allStaff, name: "All Staff",
                             members: LAAGroup.eligible.map(LAAGroup.profile), main: LAAGroup.monet,
                             context: "", sessionID: "s-all")
        let linked = LAAGroupChatMentions.linkingMarkdown("@Iris and @Fermi please check @laa-design @laa-researcher", group: group)
        XCTAssertTrue(linked.contains("[@Iris](conduit-mention://agent?"))
        XCTAssertTrue(linked.contains("p=laa-design)"))
        XCTAssertTrue(linked.contains("[@Fermi](conduit-mention://agent?"))
        XCTAssertTrue(linked.contains("p=laa-researcher)"))
        XCTAssertTrue(linked.contains("[@laa-design](conduit-mention://agent?"))
        XCTAssertTrue(linked.contains("[@laa-researcher](conduit-mention://agent?"))

        let store = store()
        store.noteSpeaker("laa-design")
        store.turnStarted()
        XCTAssertEqual(store.liveSpeaker, "laa-design")
        _ = store.turnSettled()
        store.noteSpeaker("laa-researcher")
        store.promotePendingIfNeeded()
        XCTAssertEqual(store.liveSpeaker, "laa-researcher")
        _ = store.turnSettled()
    }

    func testGroupMentionLegacyPrefixStrippingAndOwnerVerbatimInlineIcon() throws {
        let group = LAAGroup(id: LAAGroup.allStaffID, kind: .allStaff, name: "All Staff",
                             members: LAAGroup.eligible.map(LAAGroup.profile), main: LAAGroup.monet,
                             context: "", sessionID: "s-all")
        let raw = "[LAAグループ「All Staff」での発言です。宛先: Monet][議長ルール: 通常返信]\n\n@Monet *literal* check"
        let stripped = LAAGroupChatMentions.strippingLegacyPrefix(raw)
        XCTAssertEqual(stripped, "@Monet *literal* check")

        let ownerMessage = ChatMessage(id: "owner-1", role: .user, content: raw, timestamp: "2026-12-01T00:00:00Z")
        let presented = LAAGroupChatMentions.presenting(ownerMessage, group: group)
        XCTAssertTrue(presented.content.contains("[@Monet](conduit-mention://agent?"))
        XCTAssertTrue(presented.content.contains("*literal* check"))

        let attributed = OwnerVerbatimText.attributed(
            presented.content,
            font: .preferredFont(forTextStyle: .body),
            color: .label
        )
        XCTAssertFalse(attributed.string.contains("conduit-mention://"))
        XCTAssertTrue(attributed.string.contains("@Monet"))
        XCTAssertTrue(attributed.string.contains("*literal* check"), "Owner text keeps markdown syntax verbatim")
        var attachments: [NSTextAttachment] = []
        attributed.enumerateAttribute(.attachment, in: NSRange(location: 0, length: attributed.length)) { value, _, _ in
            if let attachment = value as? NSTextAttachment { attachments.append(attachment) }
        }
        XCTAssertEqual(attachments.count, 1)
    }

    @MainActor func testGroupsDecoderParsesMemberRuntimeAndBackwardCompatListing() throws {
        let payloadJSON = """
        {
          "groups": [
            {
              "id": "all_staff",
              "kind": "all_staff",
              "name": "All Staff",
              "members": ["laa-monet", "laa-cto"],
              "main": "laa-monet",
              "context": "",
              "session_id": "s-all"
            }
          ],
          "direct": { "laa-monet": "s-direct" },
          "runtime": {
            "laa-cto": {
              "provider": "claude",
              "model": "claude-opus-5-5",
              "effort": "high"
            }
          }
        }
        """
        let payload = try JSONDecoder().decode(AnyCodable.self, from: Data(payloadJSON.utf8))
        let decoded = try XCTUnwrap(LAAGroupsDecoder.listing(payload))
        XCTAssertEqual(decoded.direct["laa-monet"], "s-direct")
        XCTAssertEqual(decoded.runtime["laa-cto"], LAAGroupMemberRuntime(provider: "claude", model: "claude-opus-5-5", effort: "high"))

        let suite = "LAAGroupMemberRuntimeTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LAAGroupsStore(defaults: defaults)
        let dashboardID = UUID()
        store.adopt(decoded, dashboardID: dashboardID)
        let seeded = try XCTUnwrap(LAAChatRuntimeCache.last(dashboardID: dashboardID, profile: "laa-cto", defaults: defaults))
        XCTAssertEqual(seeded.model, "claude-opus-5-5")
        XCTAssertEqual(seeded.provider, "claude")
        XCTAssertEqual(seeded.effort, "high")

        store.updateMemberRuntime(profile: "laa-cto", model: "gemini-4-neon", provider: "antigravity", effort: "xhigh")
        XCTAssertEqual(store.listing?.runtime["laa-cto"]?.model, "gemini-4-neon")
        let updated = try XCTUnwrap(LAAChatRuntimeCache.last(dashboardID: dashboardID, profile: "laa-cto", defaults: defaults))
        XCTAssertEqual(updated.model, "gemini-4-neon")
        XCTAssertEqual(updated.effort, "xhigh")

        // Backward-compatible cache decode without `runtime` or `direct`.
        let legacyJSON = #"{"groups":[{"id":"all_staff","kind":"all_staff","name":"All Staff","members":["laa-monet"],"main":"laa-monet","context":"","sessionID":"s-all"}]}"#
        let legacy = try JSONDecoder().decode(LAAGroupsListing.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(legacy.direct.isEmpty)
        XCTAssertTrue(legacy.runtime.isEmpty)
    }

    @MainActor func testGroupsDecoderParsesCanonicalStaffArrayRuntime() throws {
        let payloadJSON = """
        {
          "groups": [
            {
              "id": "all-staff",
              "kind": "all_staff",
              "name": "All Staff",
              "members": ["laa-monet", "laa-cto", "laa-cfo"],
              "main": "laa-monet",
              "context": "",
              "session_id": "s-all"
            }
          ],
          "direct": { "laa-monet": "s-direct" },
          "staff": [
            {
              "profile": "laa-monet",
              "name": "Monet",
              "role": "秘書",
              "runtime": {
                "provider": "laa-agy",
                "model": "gemini-4-neon",
                "effort": "high"
              }
            },
            {
              "profile": "laa-cto",
              "name": "Ada",
              "role": "CTO",
              "runtime": {
                "provider": "claude-subscription-directsdk-experimental",
                "model": "claude-opus-5-5",
                "effort": "medium"
              }
            },
            {
              "profile": "laa-cfo",
              "name": "Morgan",
              "role": "CFO",
              "runtime": {
                "provider": "",
                "model": " ",
                "effort": ""
              }
            }
          ],
          "caps": { "staff_turns": 3, "depth": 2 }
        }
        """
        let payload = try JSONDecoder().decode(AnyCodable.self, from: Data(payloadJSON.utf8))
        let decoded = try XCTUnwrap(LAAGroupsDecoder.listing(payload))
        XCTAssertEqual(decoded.direct["laa-monet"], "s-direct")
        XCTAssertEqual(decoded.runtime["laa-monet"], LAAGroupMemberRuntime(provider: "laa-agy", model: "gemini-4-neon", effort: "high"))
        XCTAssertEqual(decoded.runtime["laa-cto"], LAAGroupMemberRuntime(provider: "claude-subscription-directsdk-experimental", model: "claude-opus-5-5", effort: "medium"))
        XCTAssertNil(decoded.runtime["laa-cfo"], "all-empty staff runtime entry is dropped")

        let suite = "LAAGroupsCanonicalStaffTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LAAGroupsStore(defaults: defaults)
        let dashboardID = UUID()
        store.adopt(decoded, dashboardID: dashboardID)

        let monetSeed = try XCTUnwrap(LAAChatRuntimeCache.last(dashboardID: dashboardID, profile: "laa-monet", defaults: defaults))
        XCTAssertEqual(monetSeed.provider, "laa-agy")
        XCTAssertEqual(monetSeed.model, "gemini-4-neon")
        XCTAssertEqual(monetSeed.effort, "high")

        let ctoSeed = try XCTUnwrap(LAAChatRuntimeCache.last(dashboardID: dashboardID, profile: "laa-cto", defaults: defaults))
        XCTAssertEqual(ctoSeed.provider, "claude-subscription-directsdk-experimental")
        XCTAssertEqual(ctoSeed.model, "claude-opus-5-5")
        XCTAssertEqual(ctoSeed.effort, "medium")

        XCTAssertNil(LAAChatRuntimeCache.last(dashboardID: dashboardID, profile: "laa-cfo", defaults: defaults))
    }

    func testMemberOptionsDecodesNestedRuntimePayload() throws {
        let nestedJSON = """
        {
          "profile": "laa-cto",
          "runtime": {
            "provider": "laa-agy",
            "model": "gemini-4-neon",
            "effort": "xhigh"
          },
          "providers": [
            {
              "slug": "laa-agy",
              "name": "Gemini",
              "models": ["gemini-4-neon", "gemini-4-hydrogen"],
              "capabilities": {
                "gemini-4-neon": { "reasoning": true }
              }
            }
          ]
        }
        """
        let nestedPayload = try JSONDecoder().decode(AnyCodable.self, from: Data(nestedJSON.utf8))
        let nested = HermesClient.decodeLAAGroupsMemberOptions(nestedPayload, fallbackProfile: "laa-monet")
        XCTAssertEqual(nested.profile, "laa-cto")
        XCTAssertEqual(nested.provider, "laa-agy")
        XCTAssertEqual(nested.model, "gemini-4-neon")
        XCTAssertEqual(nested.effort, "xhigh")
        XCTAssertEqual(nested.providers.map(\.name), ["laa-agy"])
        XCTAssertEqual(nested.providers.first?.models.map(\.id), ["gemini-4-neon", "gemini-4-hydrogen"])

        let flatJSON = """
        {
          "profile": " ",
          "provider": "claude",
          "model": "claude-opus-5-5",
          "effort": "high",
          "providers": []
        }
        """
        let flatPayload = try JSONDecoder().decode(AnyCodable.self, from: Data(flatJSON.utf8))
        let flat = HermesClient.decodeLAAGroupsMemberOptions(flatPayload, fallbackProfile: "laa-cfo")
        XCTAssertEqual(flat.profile, "laa-cfo")
        XCTAssertEqual(flat.provider, "claude")
        XCTAssertEqual(flat.model, "claude-opus-5-5")
        XCTAssertEqual(flat.effort, "high")
    }

    func testGroupAddresseeSwipeSelectionWrapsInStaffOrder() {
        let group = LAAGroup(id: LAAGroup.allStaffID, kind: .allStaff, name: "All Staff",
                             members: LAAGroup.eligible.map(LAAGroup.profile), main: LAAGroup.monet,
                             context: "", sessionID: "s-all")
        let order = LAAGroup.eligible.map(LAAGroup.profile)
        XCTAssertEqual(LAAGroupAddresseeSelection.profile(movingFrom: "laa-monet", offset: 1, in: group), order[1])
        XCTAssertEqual(LAAGroupAddresseeSelection.profile(movingFrom: "laa-monet", offset: -1, in: group), order.last)
        XCTAssertEqual(LAAGroupAddresseeSelection.profile(movingFrom: order.last!, offset: 1, in: group), "laa-monet")
        let solo = LAAGroup(id: "0123456789ab", kind: .custom, name: "Solo", members: ["laa-cfo"], main: "laa-cfo",
                            context: "", sessionID: "s-solo")
        XCTAssertNil(LAAGroupAddresseeSelection.profile(movingFrom: "laa-cfo", offset: 1, in: solo))
    }

    func testGroupEmployeeModelEffortReadoutUsesIndividualChatConfirmedValues() throws {
        let suite = "LAAGroupRuntimeTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var runtime = LAAChatRuntime()
        runtime.apply(sessionID: "employee-session", model: "claude-opus-5-5", provider: "claude-subscription-directsdk", effort: "high")
        let dashboardID = UUID()
        LAAChatRuntimeCache.record(runtime.shown(for: ["employee-session"]), dashboardID: dashboardID,
                                   profile: "laa-cfo", defaults: defaults)
        let record = try XCTUnwrap(LAAChatRuntimeCache.last(dashboardID: dashboardID, profile: "laa-cfo", defaults: defaults))
        XCTAssertEqual(record.model, "claude-opus-5-5")
        XCTAssertEqual(record.provider, "claude-subscription-directsdk")
        XCTAssertEqual(record.effort, "high")
    }

    func testRecognizedStaffMentionBridgingAddsAnInlineFaceAfterTheName() throws {
        var attributed = AttributedString("@Monet")
        attributed.link = try XCTUnwrap(URL(string: "conduit-mention://agent?p=laa-monet"))
        let bridged = SelectableTextView.bridge(attributed, defaultFont: .preferredFont(forTextStyle: .body),
                                                defaultColor: .label, linkColor: .link)
        var attachments: [(NSTextAttachment, NSRange)] = []
        bridged.enumerateAttribute(.attachment, in: NSRange(location: 0, length: bridged.length)) { value, range, _ in
            if let attachment = value as? NSTextAttachment { attachments.append((attachment, range)) }
        }
        XCTAssertEqual(attachments.count, 1)
        XCTAssertEqual(attachments.first?.1.location, "@Monet".count)
        XCTAssertNotNil(attachments.first?.0.image)
        let objectIndex = try XCTUnwrap(bridged.string.firstIndex(of: "\u{fffc}"))
        XCTAssertEqual(objectIndex, bridged.string.index(bridged.string.startIndex, offsetBy: "@Monet".count))
    }
}
#endif
