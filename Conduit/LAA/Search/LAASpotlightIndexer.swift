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

    static func isEnabled() -> Bool {
        UserDefaults.standard.object(forKey: systemIndexingEnabledKey) as? Bool ?? true
    }

    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: systemIndexingEnabledKey)
        guard !enabled else { return }
        CSSearchableIndex.default().deleteAllSearchableItems { _ in }
        LAASearchEntityCache.clear()
    }

    static func searchableAttributes(for item: LAASearchResultItem) -> CSSearchableItemAttributeSet {
        let attributes = CSSearchableItemAttributeSet(contentType: .text)
        attributes.title = item.title
        attributes.displayName = item.title
        attributes.identifier = item.link
        attributes.contentURL = URL(string: item.link)
        attributes.contentCreationDate = nil
        attributes.contentModificationDate = item.updatedAt.flatMap { ISO8601DateFormatter().date(from: $0) }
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
        guard isEnabled() else {
            if let activeDomain { deleteStale([], domain: activeDomain) }
            return
        }
        let visible = items.filter { !LAASearchInternalFilter.isInternalText("\($0.title)\n\($0.subtitle)\n\($0.snippet)") }
        let searchable = visible.map { item in
            CSSearchableItem(
                uniqueIdentifier: item.link,
                domainIdentifier: item.domain.wireValue,
                attributeSet: searchableAttributes(for: item)
            )
        }
        CSSearchableIndex.default().indexSearchableItems(searchable) { _ in }
        LAASearchEntityCache.store(visible, replacingDomain: activeDomain.flatMap { wire in LAASearchDomain.allCases.first { $0.wireValue == wire } })
        let affected = activeDomain ?? (visible.count == 1 ? visible[0].domain.wireValue : nil)
        if let affected { deleteStale(visible.filter { $0.domain.wireValue == affected }.map(\.link), domain: affected) }
    }

    private static func deleteStale(_ liveIDs: [String], domain: String) {
        var all = UserDefaults.standard.dictionary(forKey: indexedIDsKey) as? [String: [String]] ?? [:]
        let old = all[domain] ?? []
        let stale = old.filter { !liveIDs.contains($0) }
        if !stale.isEmpty { CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: stale) { _ in } }
        all[domain] = liveIDs
        UserDefaults.standard.set(all, forKey: indexedIDsKey)
    }

    static func clearSyncedIdentifiers() {
        UserDefaults.standard.removeObject(forKey: indexedIDsKey)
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
        syncItems(staffItems, activeDomain: "staff")

        let chatItems = appState.sessions.prefix(40).compactMap { session -> LAASearchResultItem? in
            let snippet = LAASearchNormalizer.snippet(in: session.preview ?? "", query: "", maxLength: 140)
            guard !LAASearchInternalFilter.isInternalText("\(session.title)\n\(snippet)") else { return nil }
            return LAASearchResultItem(
                id: "chat:\(session.id)", domain: .chat, title: session.title,
                subtitle: session.model, snippet: snippet, ref: nil, link: "laa://chat/\(session.id)",
                updatedAt: nil, localOnly: false, restricted: false, score: session.isActive ? 55 : 35
            )
        }
        syncItems(chatItems, activeDomain: "chat")

        guard bridge.status == .paired else { return }
        guard let envelope: LAASpotlightSyncEnvelope = try? await bridge.read("/v1/search/spotlight?limit=150") else { return }
        let grouped = Dictionary(grouping: envelope.data.items, by: \.domain)
        for domain in [LAASearchDomain.session, .task, .doc] {
            syncItems(grouped[domain] ?? [], activeDomain: domain.wireValue)
        }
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

    static func store(_ items: [LAASearchResultItem], replacingDomain: LAASearchDomain? = nil) {
        var existing = Dictionary(uniqueKeysWithValues: all().map { ($0.id, $0) })
        let refreshedDomains = replacingDomain.map { Set([$0]) } ?? Set(items.map(\.domain))
        for key in existing.keys where refreshedDomains.contains(existing[key]?.domain ?? .doc) {
            existing.removeValue(forKey: key)
        }
        for item in items where [.staff, .session, .task, .doc].contains(item.domain) {
            existing[item.id] = item.localOnly
                ? LAASearchResultItem(id: item.id, domain: item.domain, title: item.title, subtitle: item.subtitle, snippet: "", ref: item.ref, link: item.link, updatedAt: item.updatedAt, localOnly: true, restricted: item.restricted, score: item.score)
                : item
        }
        save(Array(existing.values))
    }

    static func all() -> [LAASearchResultItem] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let items = try? JSONDecoder().decode([LAASearchResultItem].self, from: data) else { return [] }
        return items
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
        LAASpotlightIndexer.clearSyncedIdentifiers()
        if #available(iOS 18.0, macOS 15.0, *) {
            Task {
                try? await CSSearchableIndex.default().deleteAppEntities(ofType: LAAIndexedStaffEntity.self)
                try? await CSSearchableIndex.default().deleteAppEntities(ofType: LAAIndexedSessionEntity.self)
                try? await CSSearchableIndex.default().deleteAppEntities(ofType: LAAIndexedTaskEntity.self)
                try? await CSSearchableIndex.default().deleteAppEntities(ofType: LAAIndexedDocEntity.self)
            }
        }
    }

    private static func save(_ items: [LAASearchResultItem]) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
#endif
