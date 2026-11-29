#if LAA_BUILD
import AppIntents
import CoreSpotlight
import Foundation

@available(iOS 18.0, macOS 15.0, *)
private func cachedItems(_ domain: LAASearchDomain) -> [LAASearchResultItem] {
    LAASearchEntityCache.all().filter { $0.domain == domain }
}

@available(iOS 18.0, macOS 15.0, *)
private func attributes(for item: LAASearchResultItem) -> CSSearchableItemAttributeSet {
    LAASpotlightIndexer.searchableAttributes(for: item)
}

@available(iOS 18.0, macOS 15.0, *)
struct LAAIndexedStaffEntity: IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Staff")
    static let defaultQuery = LAAIndexedStaffEntityQuery()
    let id: String
    let title: String
    let subtitle: String
    let link: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)", subtitle: "\(subtitle)") }
    var attributeSet: CSSearchableItemAttributeSet { attributes(for: item) }
    private var item: LAASearchResultItem {
        LAASearchResultItem(id: id, domain: .staff, title: title, subtitle: subtitle, snippet: "", ref: nil, link: link, updatedAt: nil, localOnly: false, restricted: false, score: 0)
    }
}

@available(iOS 18.0, macOS 15.0, *)
struct LAAIndexedStaffEntityQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [LAAIndexedStaffEntity] {
        cachedItems(.staff).filter { identifiers.contains($0.id) }.map(entity)
    }
    func entities(matching string: String) async throws -> [LAAIndexedStaffEntity] {
        cachedItems(.staff).filter { LAASearchNormalizer.matches(string, ref: $0.ref, in: "\($0.title)\n\($0.subtitle)\n\($0.snippet)") }.map(entity)
    }
    func suggestedEntities() async throws -> [LAAIndexedStaffEntity] { cachedItems(.staff).prefix(8).map(entity) }
    private func entity(_ item: LAASearchResultItem) -> LAAIndexedStaffEntity {
        LAAIndexedStaffEntity(id: item.id, title: item.title, subtitle: item.subtitle, link: item.link)
    }
}

@available(iOS 18.0, macOS 15.0, *)
struct LAAIndexedSessionEntity: IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Session")
    static let defaultQuery = LAAIndexedSessionEntityQuery()
    let id: String
    let title: String
    let subtitle: String
    let link: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)", subtitle: "\(subtitle)") }
    var attributeSet: CSSearchableItemAttributeSet { attributes(for: item) }
    private var item: LAASearchResultItem {
        LAASearchResultItem(id: id, domain: .session, title: title, subtitle: subtitle, snippet: "", ref: nil, link: link, updatedAt: nil, localOnly: false, restricted: false, score: 0)
    }
}

@available(iOS 18.0, macOS 15.0, *)
struct LAAIndexedSessionEntityQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [LAAIndexedSessionEntity] {
        cachedItems(.session).filter { identifiers.contains($0.id) }.map(entity)
    }
    func entities(matching string: String) async throws -> [LAAIndexedSessionEntity] {
        cachedItems(.session).filter { LAASearchNormalizer.matches(string, ref: $0.ref, in: "\($0.title)\n\($0.subtitle)\n\($0.snippet)") }.map(entity)
    }
    func suggestedEntities() async throws -> [LAAIndexedSessionEntity] { cachedItems(.session).prefix(8).map(entity) }
    private func entity(_ item: LAASearchResultItem) -> LAAIndexedSessionEntity {
        LAAIndexedSessionEntity(id: item.id, title: item.title, subtitle: item.subtitle, link: item.link)
    }
}

@available(iOS 18.0, macOS 15.0, *)
struct LAAIndexedTaskEntity: IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Task")
    static let defaultQuery = LAAIndexedTaskEntityQuery()
    let id: String
    let title: String
    let subtitle: String
    let link: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)", subtitle: "\(subtitle)") }
    var attributeSet: CSSearchableItemAttributeSet { attributes(for: item) }
    private var item: LAASearchResultItem {
        LAASearchResultItem(id: id, domain: .task, title: title, subtitle: subtitle, snippet: "", ref: nil, link: link, updatedAt: nil, localOnly: false, restricted: false, score: 0)
    }
}

@available(iOS 18.0, macOS 15.0, *)
struct LAAIndexedTaskEntityQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [LAAIndexedTaskEntity] {
        cachedItems(.task).filter { identifiers.contains($0.id) }.map(entity)
    }
    func entities(matching string: String) async throws -> [LAAIndexedTaskEntity] {
        cachedItems(.task).filter { LAASearchNormalizer.matches(string, ref: $0.ref, in: "\($0.title)\n\($0.subtitle)\n\($0.snippet)") }.map(entity)
    }
    func suggestedEntities() async throws -> [LAAIndexedTaskEntity] { cachedItems(.task).prefix(8).map(entity) }
    private func entity(_ item: LAASearchResultItem) -> LAAIndexedTaskEntity {
        LAAIndexedTaskEntity(id: item.id, title: item.title, subtitle: item.subtitle, link: item.link)
    }
}

@available(iOS 18.0, macOS 15.0, *)
struct LAAIndexedDocEntity: IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Document")
    static let defaultQuery = LAAIndexedDocEntityQuery()
    let id: String
    let title: String
    let subtitle: String
    let link: String
    let localOnly: Bool
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)", subtitle: "\(subtitle)") }
    var attributeSet: CSSearchableItemAttributeSet { attributes(for: item) }
    private var item: LAASearchResultItem {
        LAASearchResultItem(id: id, domain: .doc, title: title, subtitle: subtitle, snippet: "", ref: nil, link: link, updatedAt: nil, localOnly: localOnly, restricted: false, score: 0)
    }
}

@available(iOS 18.0, macOS 15.0, *)
struct LAAIndexedDocEntityQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [LAAIndexedDocEntity] {
        cachedItems(.doc).filter { identifiers.contains($0.id) }.map(entity)
    }
    func entities(matching string: String) async throws -> [LAAIndexedDocEntity] {
        cachedItems(.doc).filter { LAASearchNormalizer.matches(string, ref: $0.ref, in: $0.localOnly ? "\($0.title)\n\($0.subtitle)" : "\($0.title)\n\($0.subtitle)\n\($0.snippet)") }.map(entity)
    }
    func suggestedEntities() async throws -> [LAAIndexedDocEntity] { cachedItems(.doc).prefix(8).map(entity) }
    private func entity(_ item: LAASearchResultItem) -> LAAIndexedDocEntity {
        LAAIndexedDocEntity(id: item.id, title: item.title, subtitle: item.subtitle, link: item.link, localOnly: item.localOnly)
    }
}

@available(iOS 16.0, macOS 13.0, *)
struct LAASearchAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Search LAA"
    static let description = IntentDescription("Open unified search in LAA.")
    @available(iOS, deprecated: 26.0, message: "Use supportedModes on iOS 26+; retained for iOS 18–25.")
    static let openAppWhenRun = true
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(title: "Query")
    var query: String?

    init() { query = nil }
    init(query: String?) { self.query = query }

    func perform() async throws -> some IntentResult {
        let text = query ?? ""
        await MainActor.run { LAASearchRouter.shared.present(query: text) }
        return .result()
    }
}
#endif
