#if LAA_BUILD
import AppIntents
import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

/// Owner-controlled Core Spotlight registration. Brain notes marked local-only
/// contribute title and path only; their body never leaves the app database.
enum LAASpotlightIndexer {
    static let systemIndexingEnabledKey = "laa.search.systemIndexingEnabled"
    private static let indexedIDsKey = "laa.search.spotlight.ids.v1"
    private static let dateLock = NSLock()
    nonisolated(unsafe) private static let isoDateFormatter = ISO8601DateFormatter()

    static func isEnabled() -> Bool {
        UserDefaults.standard.object(forKey: systemIndexingEnabledKey) as? Bool ?? true
    }

    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: systemIndexingEnabledKey)
        guard !enabled else { return }
        CSSearchableIndex.default().deleteAllSearchableItems { _ in }
        LAASearchEntityCache.clear()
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
    static func syncBatches(_ batches: [(domain: String, items: [LAASearchResultItem])], defaults: UserDefaults = .standard) {
        guard isEnabled() else {
            var cleared: [String: [String]] = [:]
            for batch in batches { cleared[batch.domain] = [] }
            deleteStale(cleared, defaults: defaults)
            return
        }
        var visibleAll: [LAASearchResultItem] = []
        var liveIDsByDomain: [String: [String]] = [:]
        var replacedDomains: Set<LAASearchDomain> = []
        for batch in batches {
            if let domain = LAASearchDomain.allCases.first(where: { $0.wireValue == batch.domain }) {
                replacedDomains.insert(domain)
            }
            let visible = batch.items.filter { !LAASearchInternalFilter.isInternalText("\($0.title)\n\($0.subtitle)\n\($0.snippet)") }
            visibleAll.append(contentsOf: visible)
            liveIDsByDomain[batch.domain] = visible.map(\.link)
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
        syncBatches([
            (domain: "staff", items: staffItems),
            (domain: "chat", items: chatItems),
        ])

        guard bridge.status == .paired else { return }
        guard let envelope: LAASpotlightSyncEnvelope = try? await bridge.read("/v1/search/spotlight?limit=150") else { return }
        let grouped = Dictionary(grouping: envelope.data.items, by: \.domain)
        syncBatches([
            (domain: LAASearchDomain.session.wireValue, items: grouped[.session] ?? []),
            (domain: LAASearchDomain.task.wireValue, items: grouped[.task] ?? []),
            (domain: LAASearchDomain.doc.wireValue, items: grouped[.doc] ?? []),
        ])
        if #available(iOS 18.0, macOS 15.0, *) {
            try? await CSSearchableIndex.default().indexAppEntities(staffItems.map {
                LAAIndexedStaffEntity(id: $0.id, title: $0.title, subtitle: $0.subtitle, link: $0.link)
            })
            let sessions = grouped[.session] ?? []
            try? await CSSearchableIndex.default().indexAppEntities(sessions.prefix(50).map {
                LAAIndexedSessionEntity(id: $0.id, title: $0.title, subtitle: $0.subtitle, link: $0.link)
            })
            let tasks = grouped[.task] ?? []
            try? await CSSearchableIndex.default().indexAppEntities(tasks.prefix(50).map {
                LAAIndexedTaskEntity(id: $0.id, title: $0.title, subtitle: $0.subtitle, link: $0.link)
            })
            let docs = grouped[.doc] ?? []
            try? await CSSearchableIndex.default().indexAppEntities(docs.prefix(50).map {
                LAAIndexedDocEntity(id: $0.id, title: $0.title, subtitle: $0.subtitle, link: $0.link, localOnly: $0.localOnly)
            })
        }
    }
}

private struct LAASpotlightSyncPayload: Decodable {
    let items: [LAASearchResultItem]
}

private struct LAASpotlightSyncEnvelope: Decodable {
    let data: LAASpotlightSyncPayload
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
