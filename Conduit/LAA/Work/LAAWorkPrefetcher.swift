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
                guard let age = cache.memoryAge(device: device, target: session.id + ":messages") else { return true }
                return age > Self.ttl(for: session)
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
        let sections = LAAWorkSessionOrder.sections(sessions)
        return Array((sections.active + sections.pinned + sections.recent).prefix(count))
    }

    nonisolated private static func ttl(for session: LAAWorkSession) -> TimeInterval {
        LAAWorkSessionOrder.isActive(session) ? runningTTL : idleTTL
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
        do {
            let page: LAAWorkConversationPage = try await bridge.read(LAAWorkTranscriptPages.latestPath(session.id))
            let items = page.items.filter { $0.role != "tool" }
            await cache.saveAsync(items, store: drafts, device: bridge.deviceID, target: session.id + ":messages")
            cache.saveLastMessage(from: items, store: drafts, device: bridge.deviceID, sessionID: session.id)
        } catch {
            // A prefetch is an optimization; the row and detail surface the
            // authoritative error when the owner actually opens the session.
        }
    }
}
#endif
