#if LAA_BUILD
import Foundation

/// Warms the small amount of Work state needed for a useful first paint:
/// the session record, its cached history page, and its last renderable turn.
@MainActor
final class LAAWorkPrefetcher {
    static let shared = LAAWorkPrefetcher()

    nonisolated private static let runningTTL: TimeInterval = 10
    nonisolated private static let idleTTL: TimeInterval = 30
    private var inFlight: Set<String> = []
    /// When each session's latest page was last confirmed with the Bridge,
    /// changed or not. The cache only restamps bytes that changed, so its age
    /// alone made every unchanged session look stale on every list re-read.
    private var checkedAt: [String: Date] = [:]

    func prefetch(sessions: [LAAWorkSession], bridge: LAABridgeSession, drafts: ComposerDraftStore, archived: Bool = false) {
        LAAPerfSignpost.shared.attach(bridge: bridge)
        let conditions = DeviceConditionsMonitor.shared.current
        guard bridge.status == .paired, !archived, conditions.pathSatisfied,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        let count = conditions.expensivePath ? 3 : 6
        let top = Self.topSessions(from: sessions, count: count)
        guard !top.isEmpty else { return }
        let device = bridge.deviceID
        let cache = LAAWorkSessionCache.shared
        let targets = top.flatMap { [$0.id, $0.id + ":last", $0.id + ":messages"] }
        Task { @MainActor in
            await cache.warmMemoryAsync(device: device, targets: targets)
            let stale = top.filter { session in
                guard !inFlight.contains(session.id) else { return false }
                let checked = checkedAt[Self.checkKey(device: device, session: session.id)]
                return Self.isStale(cachedAge: cache.memoryAge(device: device, target: session.id + ":messages"),
                                    checkedAge: checked.map { max(0, Date().timeIntervalSince($0)) },
                                    ttl: Self.ttl(for: session))
            }
            guard !stale.isEmpty else { return }
            for session in stale { inFlight.insert(session.id) }
            defer { for session in stale { inFlight.remove(session.id) } }
            await fetch(stale, bridge: bridge, drafts: drafts, cache: cache)
        }
    }

    /// Pure top-N choice in the same order the list presents: active, pinned,
    /// then recent. Children stay in the position that ordering gives them.
    nonisolated static func topSessions(from sessions: [LAAWorkSession], count: Int) -> [LAAWorkSession] {
        guard count > 0 else { return [] }
        let sections = LAAWorkSessionOrder.sections(sessions.filter { !$0.isArchived })
        return Array((sections.active + sections.pinned + sections.recent).prefix(count))
    }

    nonisolated private static func ttl(for session: LAAWorkSession) -> TimeInterval {
        LAAWorkSessionOrder.isActive(session) ? runningTTL : idleTTL
    }

    /// A page with no remembered bytes is always read; otherwise the newer of
    /// its last change and its last confirmation must be older than the TTL.
    nonisolated static func isStale(cachedAge: TimeInterval?, checkedAge: TimeInterval?, ttl: TimeInterval) -> Bool {
        guard let cachedAge else { return true }
        return min(cachedAge, checkedAge ?? .infinity) > ttl
    }

    /// The validator sent with a re-read: only when the page it describes is
    /// still remembered here, so a 304 never leaves an empty row.
    nonisolated static func revalidationTag(cachedAge: TimeInterval?, storedTag: String?) -> String? {
        guard cachedAge != nil, let storedTag, !storedTag.isEmpty else { return nil }
        return storedTag
    }

    nonisolated private static func checkKey(device: String?, session: String) -> String {
        "\(device ?? "")|\(session)"
    }

    private func fetch(_ sessions: [LAAWorkSession], bridge: LAABridgeSession,
                       drafts: ComposerDraftStore, cache: LAAWorkSessionCacheStore) async {
        guard !sessions.isEmpty else { return }
        var iterator = sessions.makeIterator()
        await withTaskGroup(of: Void.self) { group in
            func addNext() {
                guard let session = iterator.next() else { return }
                group.addTask(priority: .utility) { [self, bridge, drafts, cache] in
                    await fetchOne(session, bridge: bridge, drafts: drafts, cache: cache)
                }
            }
            addNext()
            addNext()
            while await group.next() != nil {
                addNext()
            }
        }
    }

    private func fetchOne(_ session: LAAWorkSession, bridge: LAABridgeSession,
                          drafts: ComposerDraftStore, cache: LAAWorkSessionCacheStore) async {
        defer { inFlight.remove(session.id) }
        let device = bridge.deviceID
        let target = session.id + ":messages"
        // Same validator the open session sends, so an unchanged page costs
        // a 304 instead of the whole page (Mac 2612091715 re-read ~15 pages
        // once a minute each: 13,679 full 200s in 17 h, 2-6 GB a day).
        let tag = Self.revalidationTag(cachedAge: cache.memoryAge(device: device, target: target),
                                       storedTag: cache.etag(store: drafts, device: device, target: target))
        do {
            let response: LAABridgeResponse<LAAWorkConversationPage> = try await bridge.request(
                method: "GET", path: LAAWorkTranscriptPages.latestPath(session.id), ifNoneMatch: tag)
            let items = response.data.items.filter { $0.role != "tool" }
            await cache.saveAsync(items, store: drafts, device: device, target: target)
            cache.saveETag(response.etag, store: drafts, device: device, target: target)
            cache.saveLastMessage(from: items, store: drafts, device: device, sessionID: session.id)
            checkedAt[Self.checkKey(device: device, session: session.id)] = Date()
        } catch let error as LAABridgeHTTPError where error.status == 304 && tag != nil {
            if let fresh = error.currentETag { cache.saveETag(fresh, store: drafts, device: device, target: target) }
            checkedAt[Self.checkKey(device: device, session: session.id)] = Date()
        } catch {
            // A prefetch is an optimization; the row and detail surface the
            // authoritative error when the owner actually opens the session.
        }
    }
}
#endif
