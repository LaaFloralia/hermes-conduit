#if LAA_BUILD
import Foundation
import Combine
import CryptoKit


/// The newest owner/AI turn kept separately from a page of history: enough
/// for the list and the first meaningful paint, never the whole transcript.
struct LAAWorkLastMessagePreview: Codable, Equatable, Sendable {
    let id: String
    let role: String
    let text: String
    let timestamp: String?
    let model: LAAWorkModel?

    var snippet: String {
        let collapsed = text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard collapsed.count > 120 else { return collapsed }
        return String(collapsed.prefix(119)) + "…"
    }
}

/// Snapshots of what Work last read (session lists, a session's detail and
/// history, decisions, project snapshots, skills), shown before the network
/// answers. They never authorize a mutation: decisions are fetched again
/// before an answer is sent.
@MainActor enum LAAWorkSessionCache {
    static let shared = LAAWorkSessionCacheStore(directory: LAAWorkSessionCacheStore.defaultDirectory)
    static func read<T: Decodable>(_ type: T.Type, store: ComposerDraftStore, device: String?, target: String) -> T? {
        shared.read(type, store: store, device: device, target: target)
    }
    static func readMemoryOnly<T: Decodable>(_ type: T.Type, device: String?, target: String) -> T? {
        shared.readMemoryOnly(type, device: device, target: target)
    }
    static func readAsync<T: Decodable & Sendable>(_ type: T.Type, store: ComposerDraftStore?, device: String?, target: String) async -> T? {
        await shared.readAsync(type, store: store, device: device, target: target)
    }
    static func save<T: Encodable>(_ value: T, store: ComposerDraftStore, device: String?, target: String) {
        shared.save(value, store: store, device: device, target: target)
    }
    static func etag(store: ComposerDraftStore?, device: String?, target: String) -> String? {
        shared.etag(store: store, device: device, target: target)
    }
    static func saveETag(_ etag: String?, store: ComposerDraftStore?, device: String?, target: String) {
        shared.saveETag(etag, store: store, device: device, target: target)
    }
}

/// Result of a conditional GET (`If-None-Match`) against Bridge.
enum LAAConditionalPageResult<Item> {
    case unchanged(etag: String?)
    case updated(items: [Item], engineDown: Bool, etag: String?)
}

/// Conditional GET result carrying page-level count metadata (`total` and
/// `archivedTotal`) without forcing callers to paginate historical rows.
enum LAAConditionalSessionPageResult<Item> {
    case unchanged(etag: String?)
    case updated(items: [Item], engineDown: Bool, etag: String?, total: Int?, archivedTotal: Int?, hasMore: Bool)
}

/// Pure SWR + ETag reconciliation helper shared across Work lists and unit tests
/// (req_3ac6c391f91f): a 304 Not Modified leaves cached state untouched with zero
/// JSON decoding or UI mutation; a 200 updates and persists both data and ETag;
/// offline errors keep the cached snapshot intact until reconnect merges cleanly.
@MainActor enum LAASWRReconciler {
    enum Outcome<Value: Equatable>: Equatable {
        case unchanged(Value)
        case updated(Value, etag: String?)
        case keptCachedOnError(Value)
    }

    static func apply<Value: Codable & Equatable>(
        current: Value,
        result: Result<LAAConditionalRead<Value>, Error>,
        cache: LAAWorkSessionCacheStore,
        store: ComposerDraftStore?,
        device: String?,
        target: String
    ) -> Outcome<Value> {
        switch result {
        case .success(.unchanged(let etag)):
            if let etag { cache.saveETag(etag, store: store, device: device, target: target) }
            return .unchanged(current)
        case .success(.updated(let value, let etag)):
            cache.save(value, store: store, device: device, target: target)
            cache.saveETag(etag, store: store, device: device, target: target)
            if value == current { return .unchanged(current) }
            return .updated(value, etag: etag)
        case .failure:
            return .keptCachedOnError(current)
        }
    }
}

enum LAAConditionalRead<Value> {
    case unchanged(etag: String?)
    case updated(Value, etag: String?)
}

/// One protected file per (device, target), written off the main thread.
/// Until D-16 every snapshot was a draft in the Work draft store, so any changed
/// poll (and every keystroke beside it) rewrote that whole multi-MB file on the
/// main actor, and snapshots competed with the owner's drafts for its slots.
@MainActor final class LAAWorkSessionCacheStore: ObservableObject {
    static let legacyProfile = "laa-session-cache-v1"
    /// Files not written for this long belong to sessions no longer opened.
    static let retention: TimeInterval = 14 * 24 * 60 * 60

    nonisolated static var defaultDirectory: URL {
        LAAWorkDrafts.fileURL.deletingLastPathComponent().appendingPathComponent("session-cache-v2", isDirectory: true)
    }

    let directory: URL
    private let writer: Writer
    /// The last bytes per file name: unchanged saves skip disk, and a read
    /// right after a save sees it before the write lands.
    private var memory: [String: Data] = [:]
    private var memoryDates: [String: Date] = [:]
    /// Per-device map of `target -> ETag`, persisted in one small index file so
    /// cold launches can revalidate cached snapshots with `If-None-Match` (304).
    private var etagIndex: [String: [String: String]] = [:]
    private var started = false
    private let cleanedStores = NSHashTable<ComposerDraftStore>.weakObjects()
    @Published private(set) var lastMessages: [String: LAAWorkLastMessagePreview] = [:]

    init(directory: URL, queue: DispatchQueue = DispatchQueue(label: "laa.work.session-cache", qos: .utility),
         write: @escaping @Sendable (Data, URL) throws -> Void = { try LAAWorkSessionCacheStore.writeFile($0, to: $1) }) {
        self.directory = directory
        writer = Writer(directory: directory, queue: queue, write: write)
        #if DEBUG
        // UI tests start with no remembered Work state (`LAAWorkDrafts.makeStore`).
        if directory == Self.defaultDirectory,
           ProcessInfo.processInfo.arguments.contains("-LAA_UI_TEST_CLEAR_WORK_STORE") {
            try? FileManager.default.removeItem(at: directory)
        }
        #endif
    }

    func fileURL(device: String, target: String) -> URL {
        directory.appendingPathComponent(Self.fileName(device: device, target: target))
    }

    func read<T: Decodable>(_ type: T.Type, store: ComposerDraftStore?, device: String?, target: String) -> T? {
        prepare(store)
        guard let device else { return nil }
        let name = Self.fileName(device: device, target: target)
        let data: Data
        if let held = memory[name] {
            data = held
        } else {
            let url = directory.appendingPathComponent(name)
            guard let stored = try? Data(contentsOf: url) else { return nil }
            memory[name] = stored
            memoryDates[name] = modificationDate(url) ?? Date()
            data = stored
        }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// RAM only: the O(1) read a first paint may make without any disk I/O.
    func readMemoryOnly<T: Decodable>(_ type: T.Type, device: String?, target: String) -> T? {
        guard let device, let data = memory[Self.fileName(device: device, target: target)] else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    /// Disk bytes and decoding stay off the main actor; the memory copy is
    /// then available to every later synchronous first paint.
    func readAsync<T: Decodable & Sendable>(_ type: T.Type, store: ComposerDraftStore?, device: String?, target: String) async -> T? {
        prepare(store)
        guard let device else { return nil }
        let name = Self.fileName(device: device, target: target)
        if let held = memory[name] { return try? JSONDecoder().decode(type, from: held) }
        let url = directory.appendingPathComponent(name)
        let loaded = await Task.detached(priority: .userInitiated) { () -> (Data, Date?, T?)? in
            guard let data = try? Data(contentsOf: url) else { return nil }
            let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            return (data, modified, try? JSONDecoder().decode(T.self, from: data))
        }.value
        guard let loaded, let decoded = loaded.2 else { return nil }
        memory[name] = loaded.0
        memoryDates[name] = loaded.1 ?? Date()
        noteLoadedPreview(device: device, target: target, data: loaded.0)
        return decoded
    }

    /// Preloads the files for the sessions most likely to be opened. Network
    /// prefetching writes them afterwards; this only removes disk latency.
    func warmMemoryAsync(device: String?, targets: [String]) async {
        guard let device, !targets.isEmpty else { return }
        let names = targets.map { Self.fileName(device: device, target: $0) }
        let missing = names.filter { memory[$0] == nil }
        guard !missing.isEmpty else { return }
        let folder = directory
        let loaded = await Task.detached(priority: .utility) { () -> [String: (Data, Date?)] in
            var result: [String: (Data, Date?)] = [:]
            for name in missing {
                let url = folder.appendingPathComponent(name)
                guard let data = try? Data(contentsOf: url) else { continue }
                let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
                result[name] = (data, modified)
            }
            return result
        }.value
        for (name, value) in loaded {
            memory[name] = value.0
            memoryDates[name] = value.1 ?? Date()
        }
        // Warming may have loaded a preview whose owner never opens the
        // session; the row needs it in the published index immediately.
        for target in targets where target.hasSuffix(":last") {
            let sessionID = String(target.dropLast(5))
            if let data = memory[Self.fileName(device: device, target: target)],
               let preview = try? JSONDecoder().decode(LAAWorkLastMessagePreview.self, from: data) {
                lastMessages[Self.lastMessageKey(device: device, sessionID: sessionID)] = preview
            }
        }
    }

    private func noteLoadedPreview(device: String, target: String, data: Data) {
        guard target.hasSuffix(":last"),
              let preview = try? JSONDecoder().decode(LAAWorkLastMessagePreview.self, from: data) else { return }
        lastMessages[Self.lastMessageKey(device: device, sessionID: String(target.dropLast(5)))] = preview
    }

    /// Age of the bytes in memory, from the file's modification time when one
    /// was read. Nil means this target has no remembered bytes here.
    func memoryAge(device: String?, target: String) -> TimeInterval? {
        guard let device, let written = memoryDates[Self.fileName(device: device, target: target)] else { return nil }
        return max(0, Date().timeIntervalSince(written))
    }

    private func modificationDate(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    func save<T: Encodable>(_ value: T, store: ComposerDraftStore?, device: String?, target: String) {
        prepare(store)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let device, let data = try? encoder.encode(value) else { return }
        let name = Self.fileName(device: device, target: target)
        // Long polls often return the same history; that costs no I/O.
        guard memory[name] != data || writer.failed(name) else { return }
        memory[name] = data
        memoryDates[name] = Date()
        writer.enqueue(data, name: name)
    }

    /// Same write path as `save`, with encoding outside the main actor. Use it
    /// for transcript-sized values a poll can produce while the owner scrolls.
    func saveAsync<T: Encodable & Sendable>(_ value: T, store: ComposerDraftStore?, device: String?, target: String) async {
        let data = await Task.detached(priority: .utility) { () -> Data? in
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return try? encoder.encode(value)
        }.value
        guard let data else { return }
        prepare(store)
        guard let device else { return }
        let name = Self.fileName(device: device, target: target)
        guard memory[name] != data || writer.failed(name) else { return }
        memory[name] = data
        memoryDates[name] = Date()
        writer.enqueue(data, name: name)
    }

    /// Stores the latest renderable turn under `<session>:last` and in the
    /// published list-row index. A malformed or absent device simply does not
    /// write; the in-memory row is still useful for the current device key.
    @discardableResult
    func saveLastMessage(from messages: [LAAWorkConversationMessage], store: ComposerDraftStore?, device: String?, sessionID: String) -> Task<Void, Never>? {
        guard let message = messages.last(where: { $0.role != "tool" }) else { return nil }
        let preview = LAAWorkLastMessagePreview(id: message.id, role: message.role, text: message.text,
                                                timestamp: message.timestamp, model: message.model)
        lastMessages[Self.lastMessageKey(device: device, sessionID: sessionID)] = preview
        return Task { @MainActor [weak self] in
            await self?.saveAsync(preview, store: store, device: device, target: sessionID + ":last")
        }
    }

    func lastMessage(device: String?, sessionID: String) -> LAAWorkLastMessagePreview? {
        lastMessages[Self.lastMessageKey(device: device, sessionID: sessionID)]
    }

    private static let etagIndexTarget = "__etag-index-v1"

    func etag(store: ComposerDraftStore?, device: String?, target: String) -> String? {
        guard let device else { return nil }
        return loadETagIndex(store: store, device: device)[target]
    }

    func saveETag(_ etag: String?, store: ComposerDraftStore?, device: String?, target: String) {
        guard let device else { return }
        var map = loadETagIndex(store: store, device: device)
        let normalized = etag?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = normalized?.isEmpty == false ? normalized : nil
        if map[target] == value { return }
        if let value { map[target] = value } else { map.removeValue(forKey: target) }
        etagIndex[device] = map
        save(map, store: store, device: device, target: Self.etagIndexTarget)
    }

    private func loadETagIndex(store: ComposerDraftStore?, device: String) -> [String: String] {
        if let existing = etagIndex[device] { return existing }
        let loaded = read([String: String].self, store: store, device: device, target: Self.etagIndexTarget) ?? [:]
        etagIndex[device] = loaded
        return loaded
    }

    private static func lastMessageKey(device: String?, sessionID: String) -> String {
        (device ?? "") + "\u{0}" + sessionID
    }

    /// Waits until every queued write and the eviction have finished (tests).
    func flush() { writer.flush() }

    nonisolated static func writeFile(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    nonisolated static func fileName(device: String, target: String) -> String {
        SHA256.hash(data: Data("\(device):\(target)".utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
    }

    private func prepare(_ store: ComposerDraftStore?) {
        if !started {
            started = true
            writer.evictStale(olderThan: Self.retention)
        }
        // Snapshots written by earlier builds are a cache: drop them from the
        // draft store in one write, without moving them; the next fetch refills.
        // A store that could not be read (or write) is left for a later use.
        guard let store, !cleanedStores.contains(store), !store.persistenceFailed else { return }
        if store.removeDrafts(where: { $0.profile == Self.legacyProfile }) { cleanedStores.add(store) }
    }

    /// Serial, coalescing file writes. A key's queued write always takes its
    /// latest bytes, and a later save queues behind any write in progress.
    private final class Writer: @unchecked Sendable {
        private let directory: URL
        private let queue: DispatchQueue
        private let write: @Sendable (Data, URL) throws -> Void
        private let lock = NSLock()
        private var pending: [String: Data] = [:]
        private var failures: Set<String> = []
        private var directoryReady = false

        init(directory: URL, queue: DispatchQueue, write: @escaping @Sendable (Data, URL) throws -> Void) {
            self.directory = directory
            self.queue = queue
            self.write = write
        }

        func failed(_ name: String) -> Bool {
            lock.lock(); defer { lock.unlock() }
            return failures.contains(name)
        }

        func enqueue(_ data: Data, name: String) {
            lock.lock()
            let scheduled = pending[name] != nil
            pending[name] = data
            lock.unlock()
            guard !scheduled else { return }
            queue.async { [self] in
                lock.lock()
                let latest = pending.removeValue(forKey: name)
                lock.unlock()
                guard let latest else { return }
                let succeeded: Bool
                do {
                    try prepareDirectory()
                    try write(latest, directory.appendingPathComponent(name))
                    succeeded = true
                } catch {
                    succeeded = false
                }
                lock.lock()
                if succeeded { failures.remove(name) } else { failures.insert(name) }
                lock.unlock()
            }
        }

        func evictStale(olderThan age: TimeInterval) {
            queue.async { [directory] in
                let cutoff = Date().addingTimeInterval(-age)
                let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
                guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
                for file in files {
                    guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                          let modified = values.contentModificationDate, modified.timeIntervalSince(cutoff) < 0 else { continue }
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }

        func flush() { queue.sync {} }

        /// Runs on `queue` only.
        private func prepareDirectory() throws {
            guard !directoryReady else { return }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var folder = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
            directoryReady = true
        }
    }
}

@MainActor final class LAAWorkLinkRequest: ObservableObject {
    static let shared = LAAWorkLinkRequest()
    @Published var url: URL?
    @Published private(set) var generation: UInt64 = 0
    /// Identity of the resident Plan root. Keep the last Plan generation
    /// even when another tab (including Focus) receives a link; the global generation publishes the change.
    private(set) var planGeneration: UInt64 = 0
    /// Generation of the latest Focus link (`focus://` or legacy `today/goals|alignment|...`).
    private(set) var focusGeneration: UInt64 = 0

    var driveLink: LAADriveDeepLink? {
        guard let url else { return nil }
        return LAADriveDeepLink(url: url)
    }
    @discardableResult func open(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        let isAppScheme = scheme == "laa" || scheme == "hortensia"
        let host = url.host?.lowercased() ?? ""
        let rootAlias = isAppScheme && ["assets", "drive"].contains(host) &&
            (url.path.isEmpty || url.path == "/") && url.query == nil
        let legacy = isAppScheme && ["work", "today", "focus", "brain", "doc", "tasks", "chat", "weather"].contains(host)
        guard rootAlias || legacy || LAADriveDeepLink(url: url) != nil else { return false }
        self.url = rootAlias ? URL(string: "laa://assets") : url
        let next = generation &+ 1
        if LAAFocusSection.section(for: url) != nil {
            focusGeneration = next
        } else if LAATodaySection.section(for: url) != nil {
            planGeneration = next
        }
        generation = next
        return true
    }
    /// Generations each view has already acted on. The link stays readable,
    /// but a view built again later (opening Work, switching back to it) must
    /// not replay an old notification's link: an answered decision reopened
    /// the board every time Work was opened (2026-11-26).
    private var handled: [String: UInt64] = [:]
    /// The pending link for `consumer`, once per `open`.
    func claim(_ consumer: String) -> URL? {
        guard generation != 0, handled[consumer] != generation, let url else { return nil }
        handled[consumer] = generation
        return url
    }
    var calendarEvent: (id: String, calendarID: String)? {
        guard url?.host?.lowercased() == "today", let url, url.pathComponents.count == 3, url.pathComponents[1] == "events",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let calendar = components.queryItems?.first(where: { $0.name == "calendar" })?.value, !calendar.isEmpty else { return nil }
        let id = url.pathComponents[2]
        return id.isEmpty ? nil : (id, calendar)
    }
    var sessionsListLink: Bool { url?.host == "work" && url?.path == "/sessions" }
    var isWeatherLink: Bool { url?.host?.lowercased() == "weather" }
    var sessionTarget: String? {
        guard url?.host == "work", let parts = url?.pathComponents, parts.count == 3, parts[1] == "sessions" else { return nil }
        let id = parts[2]
        guard id.range(of: "^[A-Za-z0-9_-]{1,200}$", options: .regularExpression) != nil else { return nil }
        return id
    }
    enum DesktopSessionLink: Equatable {
        case ignored, notFound, unavailable
        /// A direct ID can open immediately, before its archive status is known.
        case open(String, archived: Bool?)
    }

    /// The desktop section can disappear mid-lookup, or mount before pairing
    /// finishes. Leave the link pending in both cases, but never let an old
    /// lookup claim a newer tap (including a second tap on the same URL).
    func resolveDesktopSessionLink(
        generation expected: UInt64,
        bridge: LAABridgeSession,
        sessions: [LAAWorkSession],
        lookup: @MainActor () async throws -> [LAAWorkSession]
    ) async -> DesktopSessionLink {
        let consumer = "work.desktop.sessions"
        guard !Task.isCancelled, generation == expected, handled[consumer] != expected,
              let target = sessionTarget else { return .ignored }
        let revision = bridge.revision
        let result: DesktopSessionLink
        if let known = LAAWorkDesktopList.matchingSession(for: target, in: sessions) {
            result = .open(known.id, archived: known.isArchived)
        } else if let sessionID {
            result = .open(sessionID, archived: nil)
        } else {
            guard bridge.status == .paired else { return .ignored }
            do {
                let rows = try await lookup()
                let match = LAAWorkDesktopList.matchingSession(for: target, in: rows)
                result = match.map { .open($0.id, archived: $0.isArchived) } ?? .notFound
            } catch is CancellationError {
                return .ignored
            } catch {
                result = .unavailable
            }
        }
        guard !Task.isCancelled, generation == expected, bridge.revision == revision,
              claim(consumer) != nil else { return .ignored }
        return result
    }

    enum PhoneSessionLink: Equatable {
        case ignored, open(String), notFound, unavailable
    }

    private static let phoneSessionConsumer = "work.phone.sessions"

    /// A manual destination supersedes this tap, even if its lookup finishes
    /// before SwiftUI cancels the task or the list mounts again on Back.
    func dismissPhoneSessionLink() {
        if sessionTarget != nil || sessionsListLink { _ = claim(Self.phoneSessionConsumer) }
    }

    func claimPhoneSessionsList(generation expected: UInt64) -> Bool {
        !Task.isCancelled && generation == expected && sessionsListLink && claim(Self.phoneSessionConsumer) != nil
    }

    /// Returning from a detail or rebuilding the Sessions section restarts its task.
    /// Consume the link only after resolution: a cancelled lookup must be resumable,
    /// and a second tap on the same URL belongs to a different generation.
    func resolvePhoneSessionLink(
        generation expected: UInt64,
        lookup: @MainActor (String) async throws -> String?
    ) async -> PhoneSessionLink {
        let consumer = Self.phoneSessionConsumer
        guard !Task.isCancelled, generation == expected, handled[consumer] != expected,
              let target = sessionTarget else { return .ignored }
        let result: PhoneSessionLink
        if let sessionID {
            result = .open(sessionID)
        } else {
            do {
                result = try await lookup(target).map(PhoneSessionLink.open) ?? .notFound
            } catch is CancellationError {
                return .ignored
            } catch {
                result = .unavailable
            }
        }
        guard !Task.isCancelled, generation == expected, claim(consumer) != nil else { return .ignored }
        return result
    }

    private static let phoneProjectConsumer = "work.phone.projects"

    /// A manual choice wins immediately, even before SwiftUI cancels the lookup.
    /// Returning to Projects must not resurrect the superseded link.
    func dismissPhoneProjectLink() {
        if projectTarget != nil { _ = claim(Self.phoneProjectConsumer) }
    }

    func resolvePhoneProjectLink(
        generation expected: UInt64,
        bridge: LAABridgeSession,
        lookup: @MainActor (String) async throws -> LAAWorkProject
    ) async throws -> LAAWorkProject? {
        guard !Task.isCancelled, generation == expected, handled[Self.phoneProjectConsumer] != expected,
              bridge.status == .paired, let target = projectTarget else { return nil }
        let revision = bridge.revision
        let result: Result<LAAWorkProject, Error>
        do {
            result = .success(try await lookup(target))
        } catch is CancellationError {
            return nil
        } catch {
            result = .failure(error)
        }
        // Claim only a completed lookup. A new tap (even on the same URL) owns
        // a new generation, and stale failures must not replace the list either.
        guard !Task.isCancelled, generation == expected, bridge.revision == revision,
              claim(Self.phoneProjectConsumer) != nil else { return nil }
        return try result.get()
    }

    var projectTarget: String? {
        guard url?.host == "work", let parts = url?.pathComponents, parts.count == 3,
              parts[1] == "projects", parts[2].range(of: "^prj_[0-9a-f]{12}$", options: .regularExpression) != nil else { return nil }
        return parts[2]
    }
    /// `laa://work/decisions` (the board) or `laa://work/decisions/<id>`.
    var decisionsLink: Bool { url?.host == "work" && url?.pathComponents.dropFirst().first == "decisions" }
    var decisionTarget: String? {
        guard decisionsLink, let parts = url?.pathComponents, parts.count == 3,
              parts[2].range(of: "^dec_[0-9a-f]{16}$|^ses_[0-9a-f]{16}$", options: .regularExpression) != nil else { return nil }
        return parts[2]
    }
    /// `laa://work/decisions/proposals` or `laa://work/decisions/proposals/<id>`.
    var proposalsLink: Bool {
        guard decisionsLink, let parts = url?.pathComponents, parts.count >= 3 else { return false }
        return parts[2] == "proposals"
    }
    var proposalTarget: String? {
        guard proposalsLink, let parts = url?.pathComponents, parts.count == 4,
              parts[3].range(of: "^tpr_[0-9a-f]{16}$", options: .regularExpression) != nil else { return nil }
        return parts[3]
    }
    var sessionID: String? {
        guard let id = sessionTarget, id.range(of: "^ses_[0-9a-f]{16}$", options: .regularExpression) != nil else { return nil }
        return id
    }
    /// `laa://chat/<profile>` validated via `LAANotificationMeta.isStaffProfile`.
    var chatProfileTarget: String? {
        guard let url else { return nil }
        return LAANotificationMeta.chatLinkStaffProfile(url)
    }
    /// `laa://chat/all-staff|routines|<group id>`.
    var chatGroupTarget: String? {
        guard let url else { return nil }
        return LAANotificationMeta.chatLinkGroup(url)
    }
}
#endif
