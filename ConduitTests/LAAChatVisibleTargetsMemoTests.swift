#if LAA_BUILD
import XCTest
@testable import Conduit

/// ChatView's visible rows are filtered once per scroll-target revision and
/// open group (Mac 2612051452 hang: the per-body re-filter of the whole
/// transcript was 28 of 71 main-thread samples).
@MainActor
final class LAAChatVisibleTargetsMemoTests: XCTestCase {
    private func targets(_ messages: [ChatMessage]) -> ChatMessageScrollTargetCache {
        var cache = ChatMessageScrollTargetCache()
        cache.update(for: messages)
        return cache
    }

    private let owner = ChatMessage(id: "o1", role: .user, content: "資料をまとめて", timestamp: "1")
    private let reply = ChatMessage(id: "a1", role: .assistant, content: "まとめました。", timestamp: "2")
    private let internalNote = ChatMessage(id: "i1", role: .assistant, content: "[laa-internal] relay", timestamp: "3")
    private let system = ChatMessage(id: "s1", role: .system, content: "Model changed", timestamp: "4")

    private func group(_ kind: LAAGroup.Kind) -> LAAGroup {
        LAAGroup(id: kind.rawValue, kind: kind, name: "g", members: [LAAGroup.monet],
                 main: LAAGroup.monet, context: "", sessionID: "s-\(kind.rawValue)")
    }

    func testSameRevisionAndGroupReusesTheFilteredRows() {
        let cache = targets([owner, internalNote, reply])
        let memo = LAAChatVisibleTargetsMemo()
        var reads = 0
        let first = memo.visibleTargets(revision: cache.renderingRevision, group: nil) { reads += 1; return cache.targets }
        let second = memo.visibleTargets(revision: cache.renderingRevision, group: nil) { reads += 1; return cache.targets }
        XCTAssertEqual(first.map(\.id), ["o1", "a1"])
        XCTAssertEqual(second.map(\.id), first.map(\.id))
        XCTAssertEqual(reads, 1)
        XCTAssertEqual(memo.computations, 1)
    }

    func testMatchesTheUncachedFilter() {
        let cache = targets([owner, internalNote, system, reply])
        for g in [nil, group(.allStaff), group(.routines)] {
            let memo = LAAChatVisibleTargetsMemo()
            let expected = cache.targets.filter { LAAChatVisibility.shows($0.message, inGroup: g) }.map(\.id)
            XCTAssertEqual(memo.visibleTargets(revision: cache.renderingRevision, group: g) { cache.targets }.map(\.id), expected)
        }
    }

    func testANewRevisionRecomputes() {
        var cache = targets([owner])
        let memo = LAAChatVisibleTargetsMemo()
        XCTAssertEqual(memo.visibleTargets(revision: cache.renderingRevision, group: nil) { cache.targets }.map(\.id), ["o1"])
        cache.update(for: [owner, internalNote, reply])
        XCTAssertEqual(memo.visibleTargets(revision: cache.renderingRevision, group: nil) { cache.targets }.map(\.id), ["o1", "a1"])
        XCTAssertEqual(memo.computations, 2)
    }

    func testAnotherGroupRecomputes() {
        let cache = targets([owner, system, reply])
        let memo = LAAChatVisibleTargetsMemo()
        XCTAssertEqual(memo.visibleTargets(revision: cache.renderingRevision, group: nil) { cache.targets }.map(\.id), ["o1", "s1", "a1"])
        XCTAssertEqual(memo.visibleTargets(revision: cache.renderingRevision, group: group(.allStaff)) { cache.targets }.map(\.id), ["o1", "a1"])
        XCTAssertEqual(memo.computations, 2)
    }
}
#endif
