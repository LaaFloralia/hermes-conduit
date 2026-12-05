#if LAA_BUILD
import Foundation

/// A Google Drive destination inside Hortensia. Custom links can name an
/// account, item or path; Google web links are normalized to the item they
/// already identify, while their original address remains the safe external
/// fallback.
struct LAADriveDeepLink: Equatable, Hashable, Sendable {
    enum TargetKind: String, Equatable, Hashable, Sendable {
        case auto, folder, file
    }

    let account: LAADriveAccountID?
    let itemID: String?
    let path: String?
    let kind: TargetKind
    let externalURL: URL?

    init?(url: URL) {
        guard let scheme = url.scheme?.lowercased() else { return nil }
        if scheme == "hortensia" || scheme == "laa" {
            self.init(customURL: url, scheme: scheme)
            return
        }
        guard scheme == "https" || scheme == "http" else { return nil }
        self.init(googleURL: url)
    }

    private init?(customURL url: URL, scheme: String) {
        guard let host = url.host?.lowercased() else { return nil }
        if scheme == "hortensia" {
            guard host == "drive" else { return nil }
        } else {
            guard host == "drive" || host == "assets" else { return nil }
        }

        var account: LAADriveAccountID?
        var queryID: String?
        var path: String?
        var explicitKind: TargetKind?
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        for item in components?.queryItems ?? [] {
            switch item.name {
            case "account":
                guard let value = item.value, account == nil, let parsed = LAADriveAccountID(rawValue: value.lowercased()) else { return nil }
                account = parsed
            case "id":
                guard let value = item.value, queryID == nil, !value.isEmpty else { return nil }
                queryID = value
            case "path":
                guard let value = item.value, path == nil, !value.isEmpty, let sanitized = Self.sanitizedPath(value) else { return nil }
                path = sanitized
            case "kind":
                guard let value = item.value, explicitKind == nil, let parsed = TargetKind(rawValue: value.lowercased()), parsed != .auto else { return nil }
                explicitKind = parsed
            default:
                continue
            }
        }

        let parts = url.pathComponents.filter { $0 != "/" }
        var pathID: String?
        var pathKind: TargetKind?
        if parts.count == 2 && (parts[0] == "folders" || parts[0] == "files") {
            pathID = parts[1]
            pathKind = parts[0] == "folders" ? .folder : .file
        } else if !parts.isEmpty {
            return nil
        }
        if let pathID, let queryID, pathID != queryID { return nil }
        if let pathKind, let explicitKind, pathKind != explicitKind { return nil }

        let itemID = queryID ?? pathID
        if let itemID, !Self.validItemID(itemID) { return nil }
        let kind = explicitKind ?? pathKind ?? .auto
        self.account = account
        self.itemID = itemID
        self.path = path
        self.kind = kind
        self.externalURL = itemID.flatMap { Self.webURL(itemID: $0, kind: kind) }
    }

    private init?(googleURL url: URL) {
        guard let host = url.host?.lowercased(), ["drive.google.com", "docs.google.com"].contains(host),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        var itemID: String?
        var kind: TargetKind = .file
        if host == "drive.google.com" {
            if let folders = parts.firstIndex(of: "folders"), folders + 1 < parts.count {
                itemID = parts[folders + 1]
                kind = .folder
            } else if parts.first == "open" {
                itemID = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .first(where: { $0.name == "id" })?.value
                kind = .auto
            } else if let marker = parts.firstIndex(of: "d"), marker + 1 < parts.count {
                itemID = parts[marker + 1]
            }
        } else {
            guard let type = parts.first, ["document", "spreadsheets", "presentation"].contains(type),
                  let marker = parts.firstIndex(of: "d"), marker + 1 < parts.count else { return nil }
            itemID = parts[marker + 1]
        }
        guard let itemID, Self.validItemID(itemID), let external = Self.secureWebURL(url) else { return nil }
        self.account = nil
        self.itemID = itemID
        self.path = nil
        self.kind = kind
        self.externalURL = external
    }

    static func hortensiaURL(account: LAADriveAccountID? = nil, id: String? = nil,
                             kind: TargetKind = .auto, path: String? = nil) -> URL? {
        if let id, !validItemID(id) { return nil }
        let cleanPath = path.flatMap(Self.sanitizedPath)
        if path != nil && cleanPath == nil { return nil }
        var components = URLComponents()
        components.scheme = "hortensia"
        components.host = "drive"
        var query: [String] = []
        if let account { query.append("account=\(account.rawValue)") }
        if let id { query.append("id=\(id)") }
        if let cleanPath, let encoded = cleanPath.addingPercentEncoding(withAllowedCharacters: Self.strictQueryCharacters) {
            query.append("path=\(encoded)")
        }
        if kind != .auto { query.append("kind=\(kind.rawValue)") }
        if !query.isEmpty { components.percentEncodedQuery = query.joined(separator: "&") }
        return components.url
    }

    static func validItemID(_ id: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
        return (5...2048).contains(id.utf8.count) && id.unicodeScalars.allSatisfy(allowed.contains)
    }

    private static let strictQueryCharacters = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func sanitizedPath(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty, trimmed.utf8.count <= 2048,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !segments.isEmpty, segments.allSatisfy({ $0 != ".." }) else { return nil }
        return segments.joined(separator: "/")
    }

    private static func secureWebURL(_ url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = "https"
        components.user = nil
        components.password = nil
        components.port = nil
        return components.url
    }

    private static func webURL(itemID: String, kind: TargetKind) -> URL? {
        guard validItemID(itemID) else { return nil }
        if kind == .folder {
            return URL(string: "https://drive.google.com/drive/folders/\(itemID)")
        }
        if kind == .auto {
            return URL(string: "https://drive.google.com/open?id=\(itemID)")
        }
        return URL(string: "https://drive.google.com/file/d/\(itemID)/view")
    }
}

/// Bounded in-memory folder metadata cache so repeated Drive deep links and
/// folder breadcrumb walks skip redundant serial parent GETs. Only folder items
/// are cached; file permissions and versions are always read fresh.
@MainActor
final class LAADriveFolderMetadataCache {
    struct Key: Hashable, Sendable {
        let revision: Int
        let account: LAADriveAccountID
        let id: String
    }

    private struct Entry {
        let item: LAADriveListingItem
        let expiresAt: Date
        var lastUsed: UInt64
    }

    static let shared = LAADriveFolderMetadataCache()

    private let capacity: Int
    private let ttl: TimeInterval
    private var entries: [Key: Entry] = [:]
    private var tick: UInt64 = 0

    init(capacity: Int = 256, ttl: TimeInterval = 300) {
        self.capacity = max(1, capacity)
        self.ttl = max(1, ttl)
    }

    func folder(for key: Key, now: Date = Date()) -> LAADriveListingItem? {
        guard var entry = entries[key] else { return nil }
        guard entry.expiresAt > now else {
            entries.removeValue(forKey: key)
            return nil
        }
        tick &+= 1
        entry.lastUsed = tick
        entries[key] = entry
        return entry.item
    }

    func store(_ item: LAADriveListingItem, revision: Int, account: LAADriveAccountID, now: Date = Date()) {
        guard item.item.isFolder else { return }
        let key = Key(revision: revision, account: account, id: item.id)
        tick &+= 1
        entries[key] = Entry(item: item, expiresAt: now.addingTimeInterval(ttl), lastUsed: tick)
        while entries.count > capacity, let oldest = entries.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key {
            entries.removeValue(forKey: oldest)
        }
    }

    func store(_ items: [LAADriveListingItem], revision: Int, account: LAADriveAccountID, now: Date = Date()) {
        for item in items where item.item.isFolder {
            store(item, revision: revision, account: account, now: now)
        }
    }

    func removeAll() {
        entries.removeAll()
    }
}

@MainActor
enum LAADriveDeepLinkResolver {
    enum Resolution: Equatable {
        case root(account: LAADriveAccountID)
        case folder(account: LAADriveAccountID, trail: [LAADriveListingItem])
        case file(account: LAADriveAccountID, trail: [LAADriveListingItem], item: LAADriveListingItem)
    }

    static func resolve(
        _ link: LAADriveDeepLink,
        includeFileAncestors: Bool = true,
        fetchMetadata: (String, LAADriveAccountID) async throws -> LAADriveListingItem,
        fetchListing: (LAADriveBrowseQuery) async throws -> LAADriveListingPage
    ) async throws -> Resolution {
        if let itemID = link.itemID {
            let (item, account) = try await metadata(itemID, preferredAccount: link.account, fetchMetadata: fetchMetadata)
            return try await resolveItem(item, link: link, account: account, includeFileAncestors: includeFileAncestors, fetchMetadata: fetchMetadata)
        }
        if let path = link.path, !path.isEmpty {
            return try await resolvePath(path, account: link.account ?? .workspace, fetchListing: fetchListing)
        }
        return .root(account: link.account ?? .workspace)
    }

    private static func metadata(
        _ itemID: String,
        preferredAccount: LAADriveAccountID?,
        fetchMetadata: (String, LAADriveAccountID) async throws -> LAADriveListingItem
    ) async throws -> (LAADriveListingItem, LAADriveAccountID) {
        if let preferredAccount {
            return (try await fetchMetadata(itemID, preferredAccount), preferredAccount)
        }
        do {
            return (try await fetchMetadata(itemID, .workspace), .workspace)
        } catch {
            guard missingInAccount(error) else { throw error }
            return (try await fetchMetadata(itemID, .ultra), .ultra)
        }
    }

    private static func resolveItem(
        _ item: LAADriveListingItem,
        link: LAADriveDeepLink,
        account: LAADriveAccountID,
        includeFileAncestors: Bool,
        fetchMetadata: (String, LAADriveAccountID) async throws -> LAADriveListingItem
    ) async throws -> Resolution {
        var resolved = item
        if resolved.item.kind == "shortcut" {
            resolved = try await LAADriveShortcutResolver.resolve(resolved) { target in
                try await fetchMetadata(target, account)
            }
        }

        if resolved.item.isFolder || (link.kind == .folder && resolved.item.kind == "folder") {
            var trail = try await ancestorTrail(of: resolved, account: account, fetchMetadata: fetchMetadata)
            trail.append(resolved)
            return .folder(account: account, trail: trail)
        }
        if !includeFileAncestors {
            return .file(account: account, trail: [], item: resolved)
        }
        let trail = try await ancestorTrail(of: resolved, account: account, fetchMetadata: fetchMetadata)
        return .file(account: account, trail: trail, item: resolved)
    }

    /// Root-to-leaf ancestors. Permission gaps truncate the trail instead of
    /// failing the destination itself: the item was already readable.
    static func ancestorTrail(
        of item: LAADriveListingItem,
        account: LAADriveAccountID,
        fetchMetadata: (String, LAADriveAccountID) async throws -> LAADriveListingItem
    ) async throws -> [LAADriveListingItem] {
        var ancestors: [LAADriveListingItem] = []
        var visited: Set<String> = [item.id]
        var parentID = item.parents.first
        var hops = 0
        while let currentID = parentID, hops < 8, currentID != "root", LAADriveDeepLink.validItemID(currentID) {
            guard visited.insert(currentID).inserted else { break }
            hops += 1
            do {
                let parent = try await fetchMetadata(currentID, account)
                guard parent.item.isFolder else { break }
                ancestors.insert(parent, at: 0)
                parentID = parent.parents.first
            } catch let error as LAABridgeHTTPError where inaccessibleAncestor(error) {
                break
            }
        }
        return ancestors
    }

    private static func resolvePath(
        _ path: String,
        account: LAADriveAccountID,
        fetchListing: (LAADriveBrowseQuery) async throws -> LAADriveListingPage
    ) async throws -> Resolution {
        let segments = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard (1...8).contains(segments.count) else { throw missingError() }
        var trail: [LAADriveListingItem] = []
        var folderID: String?
        for (index, segment) in segments.enumerated() {
            guard let item = try await find(segment, folderID: folderID, account: account, fetchListing: fetchListing) else {
                throw missingError()
            }
            let last = index == segments.count - 1
            if !last {
                guard item.item.isFolder else { throw missingError() }
                trail.append(item)
                folderID = item.id
            } else if item.item.isFolder {
                trail.append(item)
                return .folder(account: account, trail: trail)
            } else {
                return .file(account: account, trail: trail, item: item)
            }
        }
        throw missingError()
    }

    private static func find(
        _ segment: String,
        folderID: String?,
        account: LAADriveAccountID,
        fetchListing: (LAADriveBrowseQuery) async throws -> LAADriveListingPage
    ) async throws -> LAADriveListingItem? {
        var cursor: String?
        var seenCursors: Set<String> = []
        var caseInsensitiveMatch: LAADriveListingItem?
        repeat {
            let page = try await fetchListing(LAADriveBrowseQuery(
                account: account, section: .my, folderID: folderID, cursor: cursor, pageSize: 200
            ))
            if let exact = page.items.first(where: { $0.item.name == segment }) { return exact }
            if caseInsensitiveMatch == nil {
                caseInsensitiveMatch = page.items.first(where: { $0.item.name.caseInsensitiveCompare(segment) == .orderedSame })
            }
            if let next = page.nextCursor, seenCursors.insert(next).inserted {
                cursor = next
            } else {
                cursor = nil
            }
        } while cursor != nil
        return caseInsensitiveMatch
    }

    private static func missingInAccount(_ error: Error) -> Bool {
        guard let error = error as? LAABridgeHTTPError else { return false }
        return error.status == 404 || error.code == "not_found" || error.code == "drive_not_found"
    }

    private static func inaccessibleAncestor(_ error: LAABridgeHTTPError) -> Bool {
        error.status == 403 || missingInAccount(error)
    }

    private static func missingError() -> LAABridgeHTTPError {
        LAABridgeHTTPError(status: 404, code: "drive_not_found", message: nil,
                           retryable: false, details: nil, requestId: nil, currentETag: nil)
    }
}
#endif
