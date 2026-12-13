#if LAA_BUILD
import AppIntents
import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

/// Defers initial Spotlight indexing past cold-launch startup and coalesces
/// foreground/focus-toggle and session-count bursts so CoreSpotlight XPC and
/// `/v1/search/spotlight` do not run on every activation on iPhone or Mac.
struct LAASpotlightSyncGate: Equatable, Sendable {
    struct Stamp: Equatable, Sendable {
        let bridgeRevision: Int
        let rosterCount: Int
        let sessionCount: Int
    }

    struct Plan: Equatable, Sendable {
        let delaySeconds: TimeInterval
    }

    static let initialLaunchDelay: TimeInterval = 3.0
    static let bridgeRevisionDebounce: TimeInterval = 0.5
    static let countChangeDebounce: TimeInterval = 1.0
    static let countChangeCooldown: TimeInterval = 30.0
    static let idleRefreshInterval: TimeInterval = 120.0

    private(set) var lastSyncedStamp: Stamp?
    private(set) var lastSyncedAt: Date?

    func plan(
        active: Bool,
        bridgeRevision: Int,
        rosterCount: Int,
        sessionCount: Int,
        now: Date = Date()
    ) -> Plan? {
        guard active else { return nil }
        let current = Stamp(bridgeRevision: bridgeRevision, rosterCount: rosterCount, sessionCount: sessionCount)
        guard let lastStamp = lastSyncedStamp, let lastAt = lastSyncedAt else {
            return Plan(delaySeconds: Self.initialLaunchDelay)
        }
        if current.bridgeRevision != lastStamp.bridgeRevision {
            return Plan(delaySeconds: Self.bridgeRevisionDebounce)
        }
        let elapsed = max(0, now.timeIntervalSince(lastAt))
        if current == lastStamp {
            return elapsed < Self.idleRefreshInterval ? nil : Plan(delaySeconds: Self.bridgeRevisionDebounce)
        }
        let remaining = Self.countChangeCooldown - elapsed
        return Plan(delaySeconds: remaining > Self.countChangeDebounce ? remaining : Self.countChangeDebounce)
    }

    mutating func markSynced(bridgeRevision: Int, rosterCount: Int, sessionCount: Int, now: Date = Date()) {
        lastSyncedStamp = Stamp(bridgeRevision: bridgeRevision, rosterCount: rosterCount, sessionCount: sessionCount)
        lastSyncedAt = now
    }
}

/// Tracks the last visible item list submitted to Core Spotlight per domain
/// within this process so unchanged refreshes skip rebuilding attributes,
/// `indexSearchableItems` XPC, and `indexAppEntities` calls.
struct LAASpotlightChangeTracker: Equatable, Sendable {
    private var snapshots: [String: [LAASearchResultItem]] = [:]

    mutating func changedDomains(for visibleByDomain: [(domain: String, items: [LAASearchResultItem])]) -> Set<String> {
        var changed: Set<String> = []
        for entry in visibleByDomain {
            if snapshots[entry.domain] != entry.items {
                snapshots[entry.domain] = entry.items
                changed.insert(entry.domain)
            }
        }
        return changed
    }

    mutating func reset() {
        snapshots.removeAll()
    }
}

/// Coalesces concurrent and short-interval `/v1/search/spotlight` fetches
/// across SwiftUI `.task(id:)` cancellations, foreground bounces, and shell
/// rebuilds so the Bridge never receives duplicate Spotlight bursts.
@MainActor
final class LAASpotlightRemoteFetchCoordinator {
    struct Key: Equatable, Sendable {
        let deviceID: String
        let bridgeRevision: Int
    }

    enum Outcome: Equatable, Sendable {
        case fetched([LAASearchResultItem])
        case joinedInFlight([LAASearchResultItem])
        case throttled
        case failed
    }

    static let successCooldown: TimeInterval = LAASpotlightSyncGate.countChangeCooldown
    static let failureCooldown: TimeInterval = 10.0

    private var inFlightKey: Key?
    private var inFlightTask: Task<[LAASearchResultItem]?, Never>?
    private var lastCompletedKey: Key?
    private var lastCompletedAt: Date?
    private var lastCompletedSucceeded = false

    func shouldSkipFetch(for key: Key, now: Date) -> Bool {
        guard lastCompletedKey == key, let lastAt = lastCompletedAt else { return false }
        let cooldown = lastCompletedSucceeded ? Self.successCooldown : Self.failureCooldown
        let elapsed = now.timeIntervalSince(lastAt)
        return !(elapsed < 0) && elapsed < cooldown
    }

    func fetch(
        key: Key,
        now: @escaping @MainActor () -> Date = Date.init,
        load: @escaping @MainActor () async throws -> [LAASearchResultItem],
        onFetched: (@Sendable ([LAASearchResultItem]) async -> Void)? = nil
    ) async -> Outcome {
        if inFlightKey == key, let existing = inFlightTask {
            if let items = await existing.value {
                return .joinedInFlight(items)
            }
            return .failed
        }
        if let existing = inFlightTask, inFlightKey != key {
            existing.cancel()
            inFlightTask = nil
            inFlightKey = nil
        }
        if shouldSkipFetch(for: key, now: now()) {
            return .throttled
        }
        inFlightKey = key
        let task = Task<[LAASearchResultItem]?, Never> { [weak self] in
            let fetched: [LAASearchResultItem]?
            do {
                fetched = try await load()
            } catch {
                fetched = nil
            }
            guard !Task.isCancelled else { return nil }
            if let items = fetched, let onFetched {
                await onFetched(items)
            }
            guard !Task.isCancelled else { return nil }
            if let self, self.inFlightKey == key {
                self.inFlightKey = nil
                self.inFlightTask = nil
                self.lastCompletedKey = key
                self.lastCompletedAt = now()
                self.lastCompletedSucceeded = fetched != nil
            }
            return fetched
        }
        inFlightTask = task
        if let items = await task.value {
            return .fetched(items)
        }
        return .failed
    }

    func reset() {
        inFlightTask?.cancel()
        inFlightTask = nil
        inFlightKey = nil
        lastCompletedKey = nil
        lastCompletedAt = nil
        lastCompletedSucceeded = false
    }
}

/// Owner-controlled Core Spotlight registration. Brain notes marked local-only
/// contribute title and path only; their body never leaves the app database.
enum LAASpotlightIndexer {
    static let systemIndexingEnabledKey = "laa.search.systemIndexingEnabled"
    private static let indexedIDsKey = "laa.search.spotlight.ids.v1"
    private static let dateLock = NSLock()
    nonisolated(unsafe) private static let isoDateFormatter = ISO8601DateFormatter()
    private static let trackerLock = NSLock()
    nonisolated(unsafe) private static var changeTracker = LAASpotlightChangeTracker()
    @MainActor private static let remoteFetchCoordinator = LAASpotlightRemoteFetchCoordinator()

    static func isEnabled() -> Bool {
        UserDefaults.standard.object(forKey: systemIndexingEnabledKey) as? Bool ?? true
    }

    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: systemIndexingEnabledKey)
        guard !enabled else { return }
        resetChangeTracker()
        Task { @MainActor in remoteFetchCoordinator.reset() }
        CSSearchableIndex.default().deleteAllSearchableItems { _ in }
        LAASearchEntityCache.clear()
    }

    private static func resetChangeTracker() {
        trackerLock.lock()
        changeTracker.reset()
        trackerLock.unlock()
    }

    private static func recordChangedDomains(_ visibleBatches: [(domain: String, items: [LAASearchResultItem])]) -> Set<String> {
        trackerLock.lock()
        defer { trackerLock.unlock() }
        return changeTracker.changedDomains(for: visibleBatches)
    }

    private static func parseUpdatedAt(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        dateLock.lock()
        defer { dateLock.unlock() }
        return isoDateFormatter.date(from: raw)
    }

    static func searchableAttributes(for item: LAASearchResultItem) -> CSSearchableItemAttributeSet {
        let attributes = CSSearchableItemAttributeSet(contentType: .text)
        attributes.title = item.title
        attributes.displayName = item.title
        attributes.identifier = item.link
        attributes.contentURL = URL(string: item.link)
        attributes.contentCreationDate = nil
        attributes.contentModificationDate = parseUpdatedAt(item.updatedAt)
        if item.localOnly {
            attributes.contentDescription = nil
            attributes.textContent = nil
        } else {
            let body = [item.subtitle, item.snippet].filter { !$0.isEmpty && !LAASearchInternalFilter.isInternalText($0) }.joined(separator: "\n")
            attributes.contentDescription = body.isEmpty ? nil : body
            attributes.textContent = body.isEmpty ? nil : body
        }
        attributes.keywords = [item.domain.displayTitle, item.ref].compactMap { $0 }
        return attributes
    }

    /// Register a batch and remove stale rows in the same domain. `activeDomain`
    /// scopes deletion to the caller's source, so a partial Drive refresh can
    /// never delete Brain or Work entries.
    static func syncItems(_ items: [LAASearchResultItem], activeDomain: String? = nil) {
        if let activeDomain {
            syncBatches([(domain: activeDomain, items: items)])
            return
        }
        guard isEnabled() else { return }
        let visible = items.filter { !LAASearchInternalFilter.isInternalText("\($0.title)\n\($0.subtitle)\n\($0.snippet)") }
        let searchable = visible.map { item in
            CSSearchableItem(
                uniqueIdentifier: item.link,
                domainIdentifier: item.domain.wireValue,
                attributeSet: searchableAttributes(for: item)
            )
        }
        CSSearchableIndex.default().indexSearchableItems(searchable) { _ in }
        LAASearchEntityCache.store(visible, replacingDomain: nil)
        if visible.count == 1 {
            let affected = visible[0].domain.wireValue
            deleteStale([affected: [visible[0].link]])
        }
    }

    /// Register multiple domain batches in one Spotlight index call and one cache pass.
    /// Returns the domain wire names whose visible items changed and were written.
    @discardableResult
    static func syncBatches(_ batches: [(domain: String, items: [LAASearchResultItem])], defaults: UserDefaults = .standard) -> Set<String> {
        guard isEnabled() else {
            if defaults === UserDefaults.standard { resetChangeTracker() }
            var cleared: [String: [String]] = [:]
            for batch in batches { cleared[batch.domain] = [] }
            deleteStale(cleared, defaults: defaults)
            return []
        }
        var visibleBatches: [(domain: String, items: [LAASearchResultItem])] = []
        visibleBatches.reserveCapacity(batches.count)
        for batch in batches {
            let visible = batch.items.filter { !LAASearchInternalFilter.isInternalText("\($0.title)\n\($0.subtitle)\n\($0.snippet)") }
            visibleBatches.append((domain: batch.domain, items: visible))
        }
        let changedDomains: Set<String> = defaults === UserDefaults.standard
            ? recordChangedDomains(visibleBatches)
            : Set(visibleBatches.map(\.domain))
        guard !changedDomains.isEmpty else { return [] }

        var visibleAll: [LAASearchResultItem] = []
        var liveIDsByDomain: [String: [String]] = [:]
        var replacedDomains: Set<LAASearchDomain> = []
        for batch in visibleBatches where changedDomains.contains(batch.domain) {
            if let domain = LAASearchDomain.allCases.first(where: { $0.wireValue == batch.domain }) {
                replacedDomains.insert(domain)
            }
            visibleAll.append(contentsOf: batch.items)
            liveIDsByDomain[batch.domain] = batch.items.map(\.link)
        }
        let searchable = visibleAll.map { item in
            CSSearchableItem(
                uniqueIdentifier: item.link,
                domainIdentifier: item.domain.wireValue,
                attributeSet: searchableAttributes(for: item)
            )
        }
        if !searchable.isEmpty {
            CSSearchableIndex.default().indexSearchableItems(searchable) { _ in }
        }
        LAASearchEntityCache.store(visibleAll, replacingDomains: replacedDomains, defaults: defaults)
        deleteStale(liveIDsByDomain, defaults: defaults)
        return changedDomains
    }

    private static func deleteStale(_ liveIDsByDomain: [String: [String]], defaults: UserDefaults = .standard) {
        var all = defaults.dictionary(forKey: indexedIDsKey) as? [String: [String]] ?? [:]
        var staleIDs: [String] = []
        var changed = false
        for (domain, liveIDs) in liveIDsByDomain {
            let old = all[domain] ?? []
            let liveSet = Set(liveIDs)
            staleIDs.append(contentsOf: old.filter { !liveSet.contains($0) })
            if old != liveIDs {
                all[domain] = liveIDs
                changed = true
            }
        }
        if !staleIDs.isEmpty { CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: staleIDs) { _ in } }
        if changed { defaults.set(all, forKey: indexedIDsKey) }
    }

    static func clearSyncedIdentifiers(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: indexedIDsKey)
        if defaults === UserDefaults.standard {
            resetChangeTracker()
            Task { @MainActor in remoteFetchCoordinator.reset() }
        }
    }

    @MainActor
    static func syncFromApp(appState: AppState, bridge: LAABridgeSession) async {
        guard isEnabled() else { return }
        let staffItems = appState.botRoster.filter { !$0.isHiddenByMeta && !LAAStaff.isHidden(profile: $0.name) }.compactMap { bot -> LAASearchResultItem? in
            let snippet = LAASearchNormalizer.snippet(in: bot.lastPreview ?? bot.profileDescription, query: "", maxLength: 140)
            guard !LAASearchInternalFilter.isInternalText("\(bot.displayLabel)\n\(bot.name)\n\(snippet)") else { return nil }
            return LAASearchResultItem(
                id: "staff:\(bot.name)", domain: .staff, title: bot.displayLabel,
                subtitle: bot.name, snippet: snippet, ref: nil, link: "laa://chat/\(bot.name)",
                updatedAt: nil, localOnly: false, restricted: false, score: 60
            )
        }

        let chatItems = appState.sessions.prefix(40).compactMap { session -> LAASearchResultItem? in
            let snippet = LAASearchNormalizer.snippet(in: session.preview ?? "", query: "", maxLength: 140)
            guard !LAASearchInternalFilter.isInternalText("\(session.title)\n\(snippet)") else { return nil }
            return LAASearchResultItem(
                id: "chat:\(session.id)", domain: .chat, title: session.title,
                subtitle: session.model, snippet: snippet, ref: nil, link: "laa://chat/\(session.id)",
                updatedAt: nil, localOnly: false, restricted: false, score: session.isActive ? 55 : 35
            )
        }
        await runOffMain {
            await indexLocalBatches(staffItems: staffItems, chatItems: chatItems)
        }

        guard !Task.isCancelled, bridge.status == .paired else { return }
        let fetchKey = LAASpotlightRemoteFetchCoordinator.Key(
            deviceID: bridge.deviceID ?? bridge.address,
            bridgeRevision: bridge.revision
        )
        _ = await remoteFetchCoordinator.fetch(
            key: fetchKey,
            load: {
                // `bridge.read` already unwraps the Bridge's `{data, requestId}` envelope.
                let payload: LAASpotlightSyncPayload = try await bridge.read("/v1/search/spotlight?limit=150")
                return payload.items
            },
            onFetched: { remoteItems in
                guard isEnabled() else { return }
                await runOffMain {
                    await indexRemoteItems(remoteItems)
                }
            }
        )
    }

    private static func runOffMain(_ work: @escaping @Sendable () async -> Void) async {
        let task = Task.detached(priority: .utility) { await work() }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static func isVisible(_ item: LAASearchResultItem) -> Bool {
        !LAASearchInternalFilter.isInternalText("\(item.title)\n\(item.subtitle)\n\(item.snippet)")
    }

    private static func indexLocalBatches(
        staffItems: [LAASearchResultItem],
        chatItems: [LAASearchResultItem]
    ) async {
        let changed = syncBatches([
            (domain: LAASearchDomain.staff.wireValue, items: staffItems),
            (domain: LAASearchDomain.chat.wireValue, items: chatItems),
        ])
        guard !Task.isCancelled, changed.contains(LAASearchDomain.staff.wireValue) else { return }
        if #available(iOS 18.0, macOS 15.0, *) {
            try? await CSSearchableIndex.default().indexAppEntities(staffItems.map {
                LAAIndexedStaffEntity(id: $0.id, title: $0.title, subtitle: $0.subtitle, link: $0.link)
            })
        }
    }

    private static func indexRemoteItems(_ items: [LAASearchResultItem]) async {
        let grouped = Dictionary(grouping: items.filter(isVisible), by: \.domain)
        let sessions = grouped[.session] ?? []
        let tasks = grouped[.task] ?? []
        let docs = grouped[.doc] ?? []
        let changed = syncBatches([
            (domain: LAASearchDomain.session.wireValue, items: sessions),
            (domain: LAASearchDomain.task.wireValue, items: tasks),
            (domain: LAASearchDomain.doc.wireValue, items: docs),
        ])
        guard !Task.isCancelled, !changed.isEmpty else { return }
        if #available(iOS 18.0, macOS 15.0, *) {
            if changed.contains(LAASearchDomain.session.wireValue) {
                try? await CSSearchableIndex.default().indexAppEntities(sessions.prefix(50).map {
                    LAAIndexedSessionEntity(id: $0.id, title: $0.title, subtitle: $0.subtitle, link: $0.link)
                })
            }
            if !Task.isCancelled, changed.contains(LAASearchDomain.task.wireValue) {
                try? await CSSearchableIndex.default().indexAppEntities(tasks.prefix(50).map {
                    LAAIndexedTaskEntity(id: $0.id, title: $0.title, subtitle: $0.subtitle, link: $0.link)
                })
            }
            if !Task.isCancelled, changed.contains(LAASearchDomain.doc.wireValue) {
                try? await CSSearchableIndex.default().indexAppEntities(docs.prefix(50).map {
                    LAAIndexedDocEntity(id: $0.id, title: $0.title, subtitle: $0.subtitle, link: $0.link, localOnly: $0.localOnly)
                })
            }
        }
    }
}

struct LAASpotlightSyncPayload: Decodable {
    let items: [LAASearchResultItem]
}

/// The small local mirror AppIntents queries read. Entity ids stay the item's
/// Bridge id; the deep link stays inside the value rather than becoming a new
/// identity for every sync.
enum LAASearchEntityCache {
    private static let key = "laa.search.entity-cache.v1"
    private static let cachedDomains: Set<LAASearchDomain> = [.staff, .session, .task, .doc]

    static func store(_ items: [LAASearchResultItem], replacingDomain: LAASearchDomain? = nil, defaults: UserDefaults = .standard) {
        let domains = replacingDomain.map { Set([$0]) } ?? Set(items.map(\.domain))
        store(items, replacingDomains: domains, defaults: defaults)
    }

    static func store(_ items: [LAASearchResultItem], replacingDomains: Set<LAASearchDomain>, defaults: UserDefaults = .standard) {
        let relevantReplacement = replacingDomains.intersection(cachedDomains)
        let storable = items.filter { cachedDomains.contains($0.domain) }
        guard !relevantReplacement.isEmpty || !storable.isEmpty else { return }

        let initial = Dictionary(uniqueKeysWithValues: all(defaults: defaults).map { ($0.id, $0) })
        var updated = initial
        for id in updated.keys where relevantReplacement.contains(updated[id]?.domain ?? .doc) {
            updated.removeValue(forKey: id)
        }
        for item in storable {
            updated[item.id] = item.localOnly
                ? LAASearchResultItem(id: item.id, domain: item.domain, title: item.title, subtitle: item.subtitle, snippet: "", ref: item.ref, link: item.link, updatedAt: item.updatedAt, localOnly: true, restricted: item.restricted, score: item.score)
                : item
        }
        guard updated != initial else { return }
        save(Array(updated.values), defaults: defaults)
    }

    static func all(defaults: UserDefaults = .standard) -> [LAASearchResultItem] {
        guard let data = defaults.data(forKey: key),
              let items = try? JSONDecoder().decode([LAASearchResultItem].self, from: data) else { return [] }
        return items
    }

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key)
        LAASpotlightIndexer.clearSyncedIdentifiers(defaults: defaults)
        if #available(iOS 18.0, macOS 15.0, *) {
            Task {
                try? await CSSearchableIndex.default().deleteAppEntities(ofType: LAAIndexedStaffEntity.self)
                try? await CSSearchableIndex.default().deleteAppEntities(ofType: LAAIndexedSessionEntity.self)
                try? await CSSearchableIndex.default().deleteAppEntities(ofType: LAAIndexedTaskEntity.self)
                try? await CSSearchableIndex.default().deleteAppEntities(ofType: LAAIndexedDocEntity.self)
            }
        }
    }

    private static func save(_ items: [LAASearchResultItem], defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        defaults.set(data, forKey: key)
    }
}
#endif
