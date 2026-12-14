#if LAA_BUILD
import XCTest
@testable import Conduit

/// The owner's stamps on chat replies (owner, 2026-12-04): All Staff's staff
/// replies drop the good and read-aloud buttons, 👍 lives in the palette, and
/// several stamps per reply are kept on the Bridge.
@MainActor
final class LAAMessageStampTests: XCTestCase {

    override func tearDown() {
        LAAMessageStampStore.shared.resetForTesting()
        super.tearDown()
    }

    private func scratchFile() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("laa-stamps-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.appendingPathComponent("message-stamps.json")
    }

    private func makeAppState() -> AppState {
        let defaults = makeScratchDefaults("LAAMessageStampTests")
        let appState = AppState(
            defaults: defaults,
            loadSavedConnection: false,
            clearSessionPresentationCache: {},
            sessionPresentationCache: SessionPresentationCache(defaults: defaults)
        )
        appState.activeSessionId = "sess-stamps"
        return appState
    }

    // MARK: (a) All Staff hides read aloud and good; 1:1 keeps them

    func testAllStaffReplyShowsOnlyCopyReplyAndStamp() {
        XCTAssertEqual(
            LAAStampSet.replyControls(isAllStaff: true, hasText: true, canReply: true, canStamp: true, canRead: true),
            ["copy", "reply", "like"])
        XCTAssertEqual(
            LAAStampSet.replyControls(isAllStaff: false, hasText: true, canReply: true, canStamp: true, canRead: true),
            ["copy", "reply", "like", "read"])
        // Offline: no reply, stamps or read aloud in either.
        XCTAssertEqual(
            LAAStampSet.replyControls(isAllStaff: true, hasText: true, canReply: false, canStamp: false, canRead: false),
            ["copy"])
    }

    func testPaletteHoldsThumbsUpAndMoreStamps() {
        XCTAssertEqual(LAAStampSet.quick.first, "👍")
        XCTAssertTrue(Set(LAAChatVisibility.reactions).isSubset(of: Set(LAAStampSet.quick)))
        XCTAssertGreaterThanOrEqual(LAAStampSet.palette.count, 18)
        XCTAssertEqual(Set(LAAStampSet.palette).count, LAAStampSet.palette.count, "no stamp twice")
    }

    // MARK: Stamp sets

    func testTogglingAddsAndRemovesOneStampAndKeepsTheOthers() {
        XCTAssertEqual(LAAStampSet.toggled([], "❤️").next, ["❤️"])
        XCTAssertEqual(LAAStampSet.toggled(["❤️"], "🎉").next, ["❤️", "🎉"])
        let off = LAAStampSet.toggled(["❤️", "🎉", "👍"], "🎉")
        XCTAssertFalse(off.on)
        XCTAssertEqual(off.next, ["❤️", "👍"])
        XCTAssertEqual(LAAStampSet.hermesMirror(["❤️", "👍"]), "👍")
        XCTAssertNil(LAAStampSet.hermesMirror([]))
    }

    // MARK: (c) Legacy 👍 shows, and re-tapping takes it off

    func testLegacyThumbsUpShowsAndRetappingRemovesIt() {
        let agent = MessageReaction(emoji: "✅", author: "agent", at: 1)
        let legacy = MessageReaction(emoji: "👍", author: "user", at: 2)
        let reactions = [agent, legacy]
        // No Bridge record: Hermes' single user reaction is the owner's stamp.
        XCTAssertEqual(LAAStampSet.userEmojis(reactions, record: nil), ["👍"])
        XCTAssertEqual(LAAStampSet.displayed(reactions, record: nil), reactions)
        let tapped = LAAStampSet.toggled(LAAStampSet.userEmojis(reactions, record: nil), "👍")
        XCTAssertFalse(tapped.on)
        XCTAssertEqual(tapped.next, [])
        // An emptied record hides the legacy 👍 but keeps the agent's reaction.
        XCTAssertEqual(LAAStampSet.displayed(reactions, record: []), [agent])
        // Several stamps from the record, after the agent's.
        let record = [LAAMessageStamp(emoji: "👍", at: 2), LAAMessageStamp(emoji: "🙏", at: 3)]
        XCTAssertEqual(LAAStampSet.displayed(reactions, record: record).map(\.emoji), ["✅", "👍", "🙏"])
        XCTAssertEqual(MessageReactionChips.groups(for: LAAStampSet.displayed(reactions, record: record))
            .filter(\.includesUser).map(\.emoji), ["👍", "🙏"])
    }

    func testProfileKeyMatchesTheBridge() {
        XCTAssertEqual(LAAStampSet.profileKey("monet"), "monet")
        XCTAssertEqual(LAAStampSet.profileKey("laa-cfo_2.x"), "laa-cfo_2.x")
        XCTAssertNil(LAAStampSet.profileKey(""))
        XCTAssertNil(LAAStampSet.profileKey("-x"))
        XCTAssertNil(LAAStampSet.profileKey("a/b"))
        XCTAssertNil(LAAStampSet.profileKey("モネ"))
    }

    // MARK: (b) Several stamps persist across a reload and a reconnect

    func testStoreKeepsSeveralStampsAcrossReload() {
        let file = scratchFile()
        let store = LAAMessageStampStore(fileURL: file)
        store.set(profile: "monet", rowId: 42, stamps: [LAAMessageStamp(emoji: "❤️", at: 1), LAAMessageStamp(emoji: "🎉", at: 2)])
        store.set(profile: "monet", rowId: 43, stamps: [])
        let reloaded = LAAMessageStampStore(fileURL: file)
        XCTAssertEqual(reloaded.record(profile: "monet", rowId: 42)?.map(\.emoji), ["❤️", "🎉"])
        XCTAssertEqual(reloaded.record(profile: "monet", rowId: 43), [], "an emptied row stays emptied offline")
        XCTAssertNil(reloaded.record(profile: "monet", rowId: 44))
        XCTAssertNil(reloaded.record(profile: "ada", rowId: 42))
    }

    func testReconnectRefreshKeepsARowStillSaving() {
        let store = LAAMessageStampStore(fileURL: scratchFile())
        store.set(profile: "monet", rowId: 1, stamps: [LAAMessageStamp(emoji: "👍", at: 1)])
        store.beginPending(profile: "monet", rowId: 1)
        store.replace(profile: "monet", with: [1: [], 2: [LAAMessageStamp(emoji: "🔥", at: 5)]])
        XCTAssertEqual(store.record(profile: "monet", rowId: 1)?.map(\.emoji), ["👍"])
        XCTAssertEqual(store.record(profile: "monet", rowId: 2)?.map(\.emoji), ["🔥"])
        store.endPending(profile: "monet", rowId: 1)
        store.replace(profile: "monet", with: [1: [], 2: []])
        XCTAssertEqual(store.record(profile: "monet", rowId: 1), [])
    }

    // MARK: The toggle flow

    func testTogglingKeepsEveryStampAndMirrorsTheNewestIntoHermes() async {
        let store = LAAMessageStampStore.shared
        store.resetForTesting(fileURL: scratchFile())
        var server: [String] = ["👍"]
        var bridgeCalls: [(String, Bool, [String])] = []
        store.saverForTesting = { profile, rowId, emoji, on, seed in
            XCTAssertEqual(profile, "default")
            XCTAssertEqual(rowId, 2)
            bridgeCalls.append((emoji, on, seed))
            if on { if !server.contains(emoji) { server.append(emoji) } } else { server.removeAll { $0 == emoji } }
            return server.enumerated().map { LAAMessageStamp(emoji: $0.element, at: Double($0.offset)) }
        }
        let appState = makeAppState()
        appState.messages = [ChatMessage(id: "a1", role: .assistant, content: "Done", timestamp: "2", rowId: 2,
                                         reactions: [MessageReaction(emoji: "👍", author: "user", at: 1)])]
        var hermes: [String?] = []
        appState.messageReactionSender = { _, target, emoji in
            XCTAssertEqual(target, .row(2))
            hermes.append(emoji)
            return MessageReactionResult(rowId: 2, reactions: emoji.map { [MessageReaction(emoji: $0, author: "user", at: 9)] } ?? [])
        }

        await appState.react(to: "a1", with: "🎉")
        XCTAssertEqual(store.record(profile: "default", rowId: 2)?.map(\.emoji), ["👍", "🎉"])
        XCTAssertEqual(bridgeCalls.first?.2, ["👍"], "the legacy 👍 is passed as the seed")
        XCTAssertEqual(hermes, ["🎉"], "Hermes keeps the newest stamp for the agent")

        await appState.react(to: "a1", with: "❤️")
        XCTAssertEqual(store.record(profile: "default", rowId: 2)?.map(\.emoji), ["👍", "🎉", "❤️"])

        // Taking off an older stamp leaves Hermes' newest alone.
        await appState.react(to: "a1", with: "👍")
        XCTAssertEqual(store.record(profile: "default", rowId: 2)?.map(\.emoji), ["🎉", "❤️"])
        XCTAssertEqual(hermes, ["🎉", "❤️"])
        XCTAssertEqual(bridgeCalls.last.map { [$0.0, String($0.1)] }, ["👍", "false"])
        XCTAssertEqual(LAAStampSet.displayed(appState.messages[0].reactions,
                                             record: store.record(profile: "default", rowId: 2)).map(\.emoji), ["🎉", "❤️"])
        XCTAssertNil(appState.errorMessage)
    }

    func testAFailedSavePutsTheStampsBack() async {
        let store = LAAMessageStampStore.shared
        store.resetForTesting(fileURL: scratchFile())
        store.set(profile: "default", rowId: 2, stamps: [LAAMessageStamp(emoji: "❤️", at: 1)])
        store.saverForTesting = { _, _, _, _, _ in throw HermesError.notConnected }
        let appState = makeAppState()
        appState.messages = [ChatMessage(id: "a1", role: .assistant, content: "Done", timestamp: "2", rowId: 2)]
        var hermesCalls = 0
        appState.messageReactionSender = { _, _, _ in hermesCalls += 1; return MessageReactionResult(rowId: 2, reactions: []) }

        await appState.react(to: "a1", with: "🎉")

        XCTAssertEqual(store.record(profile: "default", rowId: 2)?.map(\.emoji), ["❤️"])
        XCTAssertEqual(hermesCalls, 0, "nothing is mirrored when the Bridge did not save")
        XCTAssertNotNil(appState.errorMessage)
    }

    func testWithoutTheBridgeHermesTapbackStillWorks() async {
        LAAMessageStampStore.shared.resetForTesting(fileURL: scratchFile())
        let appState = makeAppState()
        appState.messages = [ChatMessage(id: "a1", role: .assistant, content: "Done", timestamp: "2", rowId: 2)]
        var sent: [String?] = []
        appState.messageReactionSender = { _, _, emoji in
            sent.append(emoji)
            return MessageReactionResult(rowId: 2, reactions: [MessageReaction(emoji: "👍", author: "user", at: 1)])
        }
        await appState.react(to: "a1", with: "👍")
        XCTAssertEqual(sent, ["👍"])
        XCTAssertEqual(appState.messages[0].reactions.map(\.emoji), ["👍"])
    }

    // MARK: Refresh single-flight, cancellation resilience, and cooldowns

    func testRefreshCoalescesConcurrentCallersAndSurvivesCallerCancellation() async {
        var now = Date(timeIntervalSince1970: 1_700_000_000)
        let store = LAAMessageStampStore(fileURL: scratchFile(), now: { now })
        var fetches: [String] = []
        var resumeFirst: CheckedContinuation<[Int: [LAAMessageStamp]], Error>?
        let entered = expectation(description: "first stamp fetch started")

        store.loaderForTesting = { profile in
            fetches.append(profile)
            if fetches.count == 1 {
                return try await withCheckedThrowingContinuation { continuation in
                    resumeFirst = continuation
                    entered.fulfill()
                }
            }
            return [7: [LAAMessageStamp(emoji: "🔥", at: 20)]]
        }

        let caller1 = Task { await store.refresh(profile: "laa-monet") }
        await fulfillment(of: [entered], timeout: 2)

        // Concurrent caller coalesces onto the single in-flight fetch.
        let caller2 = Task { await store.refresh(profile: "laa-monet") }
        await Task.yield()
        XCTAssertEqual(fetches, ["laa-monet"])

        // Cancelling caller1 mid-flight must NOT cancel the store-owned fetch or allow a duplicate GET.
        caller1.cancel()
        let caller3 = Task { await store.refresh(profile: "laa-monet") }
        await Task.yield()
        XCTAssertEqual(fetches, ["laa-monet"])

        resumeFirst?.resume(returning: [7: [LAAMessageStamp(emoji: "👍", at: 10)]])
        await caller1.value
        await caller2.value
        await caller3.value

        XCTAssertEqual(fetches, ["laa-monet"], "all callers share one GET")
        XCTAssertEqual(store.record(profile: "laa-monet", rowId: 7)?.map(\.emoji), ["👍"])

        // Immediate follow-up (~11ms later) is suppressed by maxAge because lastRefresh was stamped.
        now = now.addingTimeInterval(0.011)
        await store.refresh(profile: "laa-monet")
        XCTAssertEqual(fetches, ["laa-monet"])

        // Once maxAge elapses, refresh fetches again.
        now = now.addingTimeInterval(LAAMessageStampStore.defaultMaxAge + 1)
        await store.refresh(profile: "laa-monet")
        XCTAssertEqual(fetches, ["laa-monet", "laa-monet"])
        XCTAssertEqual(store.record(profile: "laa-monet", rowId: 7)?.map(\.emoji), ["🔥"])
    }

    func testRefreshAppliesFailureCooldownAndIsolatesProfiles() async {
        var now = Date(timeIntervalSince1970: 1_700_000_000)
        let store = LAAMessageStampStore(fileURL: scratchFile(), now: { now })
        var attempts: [String: Int] = [:]
        var failMonet = true

        store.loaderForTesting = { profile in
            attempts[profile, default: 0] += 1
            if profile == "laa-monet" && failMonet {
                throw HermesError.notConnected
            }
            return [9: [LAAMessageStamp(emoji: "✨", at: 1)]]
        }

        await store.refresh(profile: "laa-monet")
        XCTAssertEqual(attempts["laa-monet"], 1)

        // Repeated calls during failure cooldown do not hammer the Bridge.
        now = now.addingTimeInterval(0.011)
        await store.refresh(profile: "laa-monet")
        XCTAssertEqual(attempts["laa-monet"], 1)

        // Another profile is unaffected by laa-monet's cooldown.
        await store.refresh(profile: "laa-cto")
        XCTAssertEqual(attempts["laa-cto"], 1)
        XCTAssertEqual(store.record(profile: "laa-cto", rowId: 9)?.map(\.emoji), ["✨"])

        // Once failureCooldown elapses, retry proceeds and succeeds.
        failMonet = false
        now = now.addingTimeInterval(LAAMessageStampStore.failureCooldown + 1)
        await store.refresh(profile: "laa-monet")
        XCTAssertEqual(attempts["laa-monet"], 2)
        XCTAssertEqual(store.record(profile: "laa-monet", rowId: 9)?.map(\.emoji), ["✨"])

        // Explicit reconnect refresh (maxAge: 0) bypasses TTL.
        await store.refresh(profile: "laa-monet", maxAge: 0)
        XCTAssertEqual(attempts["laa-monet"], 3)
    }
}
#endif
