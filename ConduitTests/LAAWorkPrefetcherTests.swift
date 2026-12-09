#if LAA_BUILD
import XCTest
@testable import Conduit

final class LAAWorkPrefetcherTests: XCTestCase {
    private func session(_ id: String, updated: String, phase: String = "completed", favorite: Bool = false) throws -> LAAWorkSession {
        var json: [String: Any] = [
            "id": id, "name": id, "requestId": id, "workspaceId": "ws", "profile": "test",
            "phase": phase, "createdAt": updated, "updatedAt": updated,
            "events": ["lastSeq": 1, "oldestSeq": 1, "cursor": "c"],
        ]
        if favorite { json["favorite"] = true }
        return try JSONDecoder().decode(LAAWorkSession.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testTopSessionsUseActiveThenPinnedThenRecentOrder() throws {
        let active = try session("active", updated: "2026-11-01T00:00:00Z", phase: "running")
        let pinned = try session("pinned", updated: "2026-11-03T00:00:00Z", favorite: true)
        let recent = try session("recent", updated: "2026-11-04T00:00:00Z")
        let older = try session("older", updated: "2026-11-02T00:00:00Z")

        XCTAssertEqual(LAAWorkPrefetcher.topSessions(from: [older, recent, pinned, active], count: 4).map(\.id),
                       ["active", "pinned", "recent", "older"])
        XCTAssertEqual(LAAWorkPrefetcher.topSessions(from: [older, recent, pinned, active], count: 2).map(\.id),
                       ["active", "pinned"])
        XCTAssertTrue(LAAWorkPrefetcher.topSessions(from: [active], count: 0).isEmpty)
    }

    func testLastMessageSnippetExtractionCollapsesWhitespace() {
        let preview = LAAWorkLastMessagePreview(
            id: "m", role: "assistant", text: "  one\n\n two   three  ", timestamp: nil, model: nil)
        XCTAssertEqual(preview.snippet, "one two three")
    }

    func testUnchangedPagesConfirmedRecentlyAreNotReadAgain() {
        // Unchanged bytes keep their old write time; a recent 304 keeps them fresh.
        XCTAssertFalse(LAAWorkPrefetcher.isStale(cachedAge: 3_600, checkedAge: 5, ttl: 30))
        XCTAssertTrue(LAAWorkPrefetcher.isStale(cachedAge: 3_600, checkedAge: 31, ttl: 30))
        XCTAssertTrue(LAAWorkPrefetcher.isStale(cachedAge: 3_600, checkedAge: nil, ttl: 30))
        XCTAssertFalse(LAAWorkPrefetcher.isStale(cachedAge: 4, checkedAge: nil, ttl: 10))
        // Nothing remembered is always read, whatever was confirmed before.
        XCTAssertTrue(LAAWorkPrefetcher.isStale(cachedAge: nil, checkedAge: 1, ttl: 30))
    }

    func testRevalidationTagIsSentOnlyForARememberedPage() {
        XCTAssertEqual(LAAWorkPrefetcher.revalidationTag(cachedAge: 12, storedTag: "W/\"abc\""), "W/\"abc\"")
        XCTAssertNil(LAAWorkPrefetcher.revalidationTag(cachedAge: nil, storedTag: "W/\"abc\""))
        XCTAssertNil(LAAWorkPrefetcher.revalidationTag(cachedAge: 12, storedTag: nil))
        XCTAssertNil(LAAWorkPrefetcher.revalidationTag(cachedAge: 12, storedTag: ""))
    }
}
#endif
