#if LAA_BUILD
import Foundation
import SwiftUI

/// One of the owner's stamps on a reply, as the Bridge keeps it.
struct LAAMessageStamp: Codable, Equatable, Hashable {
    let emoji: String
    let at: Double
}

/// The owner's stamps on chat replies: several emoji per reply, each turned on
/// and off on its own (owner, 2026-12-04: グッドマークはアイコンボタンの中に入れ、
/// いろんなアイコンをスタンプできるように).
///
/// Hermes keeps one reaction per author per row, so the full set lives on the
/// Bridge (`/v1/message-stamps`, keyed by profile and the row's `messages.id`).
/// A row the Bridge has no record for shows Hermes' own user reaction, so a 👍
/// from before this change still shows, and its first toggle carries it over
/// (`seed`). The newest stamp is mirrored into Hermes, so the agent still
/// hears about it on the next turn.
enum LAAStampSet {
    /// The palette's quick row: the good mark first, now that All Staff's bar
    /// has no good button.
    static let quick = LAAChatVisibility.reactionsQuick
    /// More stamps under the quick row, so the owner can stamp freely without
    /// typing; ＋ still takes any other emoji.
    static let more = LAAChatVisibility.reactionsMore
    /// The good mark the 1:1 bar's good button toggles.
    static var good: String { quick[0] }
    static var palette: [String] { quick + more }

    /// Names the Bridge accepts as a profile key (`message-stamps.mjs`).
    static func profileKey(_ profile: String) -> String? {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        guard (1...64).contains(profile.count), let first = profile.unicodeScalars.first,
              CharacterSet.alphanumerics.contains(first), first.isASCII,
              profile.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return profile
    }

    /// The owner's stamps on a reply: the Bridge's record, else Hermes' one
    /// user reaction (legacy, e.g. a 👍 from the old good button).
    static func userEmojis(_ reactions: [MessageReaction], record: [LAAMessageStamp]?) -> [String] {
        if let record { return unique(record.map(\.emoji)) }
        return unique(reactions.filter(\.isFromUser).map(\.emoji))
    }

    /// What the reply's stamp row draws: the agent's reactions as Hermes has
    /// them, then the owner's stamps.
    static func displayed(_ reactions: [MessageReaction], record: [LAAMessageStamp]?) -> [MessageReaction] {
        guard let record else { return reactions }
        return reactions.filter { !$0.isFromUser }
            + unique(record.map(\.emoji)).map { emoji in
                MessageReaction(emoji: emoji, author: MessageReaction.userAuthor,
                                at: record.first(where: { $0.emoji == emoji })?.at)
            }
    }

    /// The set after tapping `emoji`: on if it was off, off if it was on.
    static func toggled(_ current: [String], _ emoji: String) -> (on: Bool, next: [String]) {
        current.contains(emoji) ? (false, current.filter { $0 != emoji }) : (true, current + [emoji])
    }

    /// The single reaction Hermes should keep for the owner: the newest stamp.
    static func hermesMirror(_ next: [String]) -> String? { next.last }

    /// The buttons under a staff reply, in order (owner, 2026-12-05):
    /// Copy, Reply, and Like (👍 tap toggles 👍; long-press opens other reactions).
    /// All Staff omits read aloud; 1:1 chats keep read aloud.
    static func replyControls(isAllStaff: Bool, hasText: Bool, canReply: Bool,
                              canStamp: Bool, canRead: Bool) -> [String] {
        var ids: [String] = []
        if hasText { ids.append("copy") }
        if hasText, canReply { ids.append("reply") }
        if canStamp { ids.append("like") }
        if !isAllStaff, hasText, canRead { ids.append("read") }
        return ids
    }

    private static func unique(_ emojis: [String]) -> [String] {
        var seen = Set<String>()
        return emojis.filter { seen.insert($0).inserted }
    }
}

/// The device's copy of the owner's stamps, read from the Bridge and kept on
/// disk so an offline or freshly launched chat shows the same stamps.
@MainActor
final class LAAMessageStampStore: ObservableObject {
    static let shared = LAAMessageStampStore()

    /// profile → row id → stamps. A row with an empty list was emptied on
    /// purpose and must not fall back to the legacy Hermes reaction.
    @Published private(set) var rows: [String: [Int: [LAAMessageStamp]]] = [:]
    weak var bridge: LAABridgeSession?
    private var fileURL: URL?
    private var lastRefresh: [String: Date] = [:]
    private var lastFailure: [String: Date] = [:]
    private var inFlight: [String: Task<Void, Never>] = [:]
    private let now: () -> Date
    /// Rows with a toggle in flight: a refresh that started earlier must not
    /// paint over the optimistic set.
    private var pending: [String: Int] = [:]
    static let rowsPerProfile = 5000
    static let defaultMaxAge: TimeInterval = 30
    static let failureCooldown: TimeInterval = 10

    init(
        fileURL: URL? = LAAMessageStampStore.defaultFileURL,
        now: @escaping () -> Date = Date.init
    ) {
        self.fileURL = fileURL
        self.now = now
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([String: [String: [LAAMessageStamp]]].self, from: data) {
            rows = saved.mapValues { byRow in
                Dictionary(uniqueKeysWithValues: byRow.compactMap { key, value in Int(key).map { ($0, value) } })
            }
        }
    }

    nonisolated static var defaultFileURL: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent("LAA", isDirectory: true).appendingPathComponent("message-stamps.json")
    }

    /// Whether toggles can be saved now.
    var isAvailable: Bool {
        #if DEBUG
        if saverForTesting != nil { return true }
        #endif
        return bridge?.status == .paired
    }

    #if DEBUG
    /// Stands in for the Bridge's PUT in unit tests.
    var saverForTesting: ((_ profile: String, _ rowId: Int, _ emoji: String, _ on: Bool, _ seed: [String]) async throws -> [LAAMessageStamp])?
    /// Stands in for the Bridge's GET in unit tests.
    var loaderForTesting: ((_ profile: String) async throws -> [Int: [LAAMessageStamp]])?
    /// Overrides the clock on the shared singleton in unit tests.
    var nowForTesting: (() -> Date)?
    #endif

    private var currentDate: Date {
        #if DEBUG
        if let nowForTesting { return nowForTesting() }
        #endif
        return now()
    }

    func record(profile: String, rowId: Int?) -> [LAAMessageStamp]? {
        guard let rowId else { return nil }
        return rows[profile]?[rowId]
    }

    /// Sets one row's stamps (optimistic paint, a server answer, or a revert;
    /// nil drops the record so the legacy reaction shows again).
    func set(profile: String, rowId: Int, stamps: [LAAMessageStamp]?) {
        var byRow = rows[profile] ?? [:]
        byRow[rowId] = stamps
        rows[profile] = byRow
        save()
    }

    /// Adopts the Bridge's list for a profile, keeping rows a toggle is still saving.
    func replace(profile: String, with fetched: [Int: [LAAMessageStamp]]) {
        var next = fetched
        for (key, count) in pending where count > 0 {
            let parts = key.split(separator: "/", maxSplits: 1)
            guard parts.count == 2, String(parts[0]) == profile, let row = Int(parts[1]) else { continue }
            next[row] = rows[profile]?[row]
        }
        guard rows[profile] != next else { return }
        rows[profile] = next
        save()
    }

    /// Reads the profile's stamps from the Bridge, at most every `maxAge`
    /// seconds; a reconnect passes 0. Concurrent callers coalesce onto one
    /// store-owned single-flight task so SwiftUI row/view cancellation cannot
    /// drop `lastRefresh` or fire duplicate back-to-back GETs.
    func refresh(profile: String, maxAge: TimeInterval = defaultMaxAge) async {
        guard let key = LAAStampSet.profileKey(profile) else { return }
        #if DEBUG
        let hasCustomLoader = loaderForTesting != nil
        #else
        let hasCustomLoader = false
        #endif
        guard hasCustomLoader || bridge?.status == .paired else { return }

        if let existing = inFlight[key] {
            await existing.value
            return
        }

        let startedAt = currentDate
        if maxAge > 0 {
            if let last = lastRefresh[key], startedAt.timeIntervalSince(last) < maxAge { return }
            if let failedAt = lastFailure[key], startedAt.timeIntervalSince(failedAt) < Self.failureCooldown { return }
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.inFlight[key] = nil }
            do {
                let fetched: [Int: [LAAMessageStamp]]
                #if DEBUG
                if let loader = self.loaderForTesting {
                    fetched = try await loader(key)
                } else {
                    fetched = try await self.fetchFromBridge(profile: key)
                }
                #else
                fetched = try await self.fetchFromBridge(profile: key)
                #endif
                self.lastRefresh[key] = self.currentDate
                self.lastFailure[key] = nil
                self.replace(profile: key, with: fetched)
            } catch {
                self.lastFailure[key] = self.currentDate
                // Keep the device's copy: offline the last known stamps still show.
            }
        }
        inFlight[key] = task
        await task.value
    }

    private func fetchFromBridge(profile key: String) async throws -> [Int: [LAAMessageStamp]] {
        guard let bridge, bridge.status == .paired else { throw LAABridgeError.unauthorized }
        let query = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key
        let response: LAABridgeResponse<LAAMessageStampRows> = try await bridge.request(
            method: "GET", path: "/v1/message-stamps?profile=\(query)")
        return Dictionary(uniqueKeysWithValues: response.data.rows.compactMap { k, v in
            Int(k).map { ($0, v) }
        })
    }

    /// Saves one toggle on the Bridge and answers the row's whole list.
    func toggle(profile: String, rowId: Int, emoji: String, on: Bool, seed: [String]) async throws -> [LAAMessageStamp] {
        #if DEBUG
        if let saverForTesting { return try await saverForTesting(profile, rowId, emoji, on, seed) }
        #endif
        guard let bridge, bridge.status == .paired else { throw LAABridgeError.unauthorized }
        let body = try JSONSerialization.data(withJSONObject: ["emoji": emoji, "on": on, "seed": seed])
        let path = "/v1/message-stamps/\(profile)/\(rowId)"
        let response: LAABridgeResponse<LAAMessageStampToggle> = try await bridge.request(
            method: "PUT", path: path, jsonBody: body)
        return response.data.stamps
    }

    func beginPending(profile: String, rowId: Int) { pending["\(profile)/\(rowId)", default: 0] += 1 }
    func endPending(profile: String, rowId: Int) {
        let key = "\(profile)/\(rowId)"
        pending[key] = max(0, (pending[key] ?? 1) - 1)
        if pending[key] == 0 { pending[key] = nil }
    }

    private func save() {
        guard let fileURL else { return }
        var out: [String: [String: [LAAMessageStamp]]] = [:]
        for (profile, byRow) in rows {
            // Keep the newest rows; the Bridge holds the rest.
            let kept = byRow.count > Self.rowsPerProfile
                ? Dictionary(uniqueKeysWithValues: byRow.sorted { $0.key > $1.key }.prefix(Self.rowsPerProfile).map { ($0.key, $0.value) })
                : byRow
            out[profile] = Dictionary(uniqueKeysWithValues: kept.map { (String($0.key), $0.value) })
        }
        guard let data = try? JSONEncoder().encode(out) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    #if DEBUG
    func resetForTesting(fileURL: URL? = nil) {
        inFlight.values.forEach { $0.cancel() }
        inFlight = [:]
        rows = [:]; lastRefresh = [:]; lastFailure = [:]; pending = [:]; bridge = nil
        saverForTesting = nil; loaderForTesting = nil; nowForTesting = nil
        self.fileURL = fileURL
    }
    #endif
}

struct LAAMessageStampRows: Decodable {
    let profile: String
    let rows: [String: [LAAMessageStamp]]
}

struct LAAMessageStampToggle: Decodable {
    let profile: String
    let rowId: Int
    let stamps: [LAAMessageStamp]
}

extension AppState {
    /// The profile key the open chat's stamps are kept under, or nil when the
    /// Bridge cannot keep them (then Hermes' single reaction is used).
    var laaStampProfile: String? {
        LAAStampSet.profileKey(conversationIdentityProfile)
    }

    /// Whether the open chat is All Staff: its staff replies show only Copy,
    /// Reply and the stamp button (owner, 2026-12-04).
    var laaIsAllStaffChat: Bool { laaActiveGroup?.isAllStaff == true }

    /// Turns one stamp on or off on a reply, keeping the others. Returns false
    /// when the Bridge cannot keep stamps here; the caller then uses Hermes'
    /// one-reaction Tapback.
    func laaToggleStamp(on messageId: String, emoji: String) async -> Bool {
        let store = LAAMessageStampStore.shared
        guard let profile = laaStampProfile, store.isAvailable,
              let sessionId = activeSessionId,
              let index = messages.firstIndex(where: { $0.id == messageId }),
              canReact(to: messages[index]),
              let target = reactionTarget(for: messages[index]) else { return false }
        let message = messages[index]
        let hermesUser = message.reactions.first(where: \.isFromUser)?.emoji
        let legacy = message.reactions.filter(\.isFromUser).map(\.emoji)
        let record = store.record(profile: profile, rowId: message.rowId)
        let current = LAAStampSet.userEmojis(message.reactions, record: record)
        let (on, next) = LAAStampSet.toggled(current, emoji)
        let mirror = LAAStampSet.hermesMirror(next)
        let now = Date().timeIntervalSince1970
        let optimistic = next.map { e in record?.first(where: { $0.emoji == e }) ?? LAAMessageStamp(emoji: e, at: now) }
        Haptics.light()

        var rowId = message.rowId
        // A refresh landing mid-save keeps this row's optimistic set.
        var pendingRow: Int?
        defer { if let pendingRow { store.endPending(profile: profile, rowId: pendingRow) } }
        if let rowId {
            store.beginPending(profile: profile, rowId: rowId)
            pendingRow = rowId
            store.set(profile: profile, rowId: rowId, stamps: optimistic)
        } else {
            messages[index].reactions = LAAStampSet.displayed(message.reactions, record: optimistic)
        }

        func sendHermes(_ emoji: String?) async throws -> MessageReactionResult {
            if let sender = messageReactionSender { return try await sender(sessionId, target, emoji) }
            if let client { return try await client.reactToMessage(sessionId: sessionId, target: target, emoji: emoji) }
            throw HermesError.notConnected
        }

        do {
            if rowId == nil {
                // A live reply learns its row from Hermes first.
                let result = try await sendHermes(mirror)
                rowId = result.rowId
                if let current = messages.firstIndex(where: { $0.id == messageId }) {
                    messages[current].rowId = result.rowId
                    messages[current].reactions = result.reactions
                }
                store.beginPending(profile: profile, rowId: result.rowId)
                pendingRow = result.rowId
                store.set(profile: profile, rowId: result.rowId, stamps: optimistic)
            }
            guard let rowId else { return true }
            let saved = try await store.toggle(profile: profile, rowId: rowId, emoji: emoji, on: on, seed: legacy)
            store.set(profile: profile, rowId: rowId, stamps: saved)
            if message.rowId != nil, hermesUser != mirror {
                // Best effort: the agent's notice and older clients follow the
                // newest stamp; the Bridge already holds the owner's set.
                if let result = try? await sendHermes(mirror),
                   let current = messages.firstIndex(where: { $0.id == messageId }) {
                    messages[current].reactions = result.reactions
                }
            }
        } catch {
            if let rowId { store.set(profile: profile, rowId: rowId, stamps: record) }
            if message.rowId == nil, let current = messages.firstIndex(where: { $0.id == messageId }),
               messages[current].rowId == nil {
                messages[current].reactions = message.reactions
            }
            errorMessage = AppLocalization.string("Your reaction wasn't saved. \(UserFacingError.message(for: error))")
        }
        return true
    }
}

/// The stamps under a reply. The only part of a reply that observes the stamp
/// store, so a stamp toggle redraws this row and not the reply's Markdown.
struct LAAReplyStampRow: View {
    let message: ChatMessage
    let agentName: String
    let profile: String?
    let canStamp: Bool
    let onToggle: (String) -> Void
    @ObservedObject private var store = LAAMessageStampStore.shared

    var body: some View {
        let record = profile.flatMap { store.record(profile: $0, rowId: message.rowId) }
        let shown = LAAStampSet.displayed(message.reactions, record: record)
        if !shown.isEmpty {
            MessageReactionChips(reactions: shown, agentName: agentName,
                                 onToggle: canStamp ? onToggle : nil)
        }
    }
}

/// The action bar under a staff reply, with the owner's current stamps for
/// the palette. In All Staff it is Copy, Reply and the stamp button only.
struct LAAReplyActionBar: View {
    let message: ChatMessage
    let text: String
    let profile: String?
    let isAllStaff: Bool
    let onReply: (() -> Void)?
    let onToggle: ((String) -> Void)?
    let onRead: (() -> Void)?
    var online = true
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var store = LAAMessageStampStore.shared
    @ObservedObject private var handoffStore = LAAAllStaffHandoffStore.shared

    var body: some View {
        let record = profile.flatMap { store.record(profile: $0, rowId: message.rowId) }
        let mine = LAAStampSet.userEmojis(message.reactions, record: record)
        let controls = Set(LAAStampSet.replyControls(
            isAllStaff: isAllStaff, hasText: true, canReply: onReply != nil,
            canStamp: onToggle != nil, canRead: onRead != nil))
        let canHandoff = LAAAllStaffHandoffEligibility.canHandoff(
            profile: profile, isAllStaff: isAllStaff, online: online)
        LAAMessageActionBar(
            text: text,
            onQuote: nil,
            onReply: onReply,
            onReact: onToggle,
            liked: controls.contains("like") ? mine.contains(LAAStampSet.good) : nil,
            onLike: controls.contains("like") ? onToggle.map { toggle in { toggle(LAAStampSet.good) } } : nil,
            onRead: controls.contains("read") ? onRead : nil,
            handoffState: canHandoff ? profile.map { handoffStore.state(profile: $0, messageID: message.id) } : nil,
            onHandoff: canHandoff ? profile.map { staffProfile in
                {
                    _ = Task { @MainActor in
                        _ = await handoffStore.handoff(
                            profile: staffProfile,
                            messageID: message.id,
                            text: text,
                            bridge: store.bridge,
                            appState: appState
                        )
                    }
                }
            } : nil,
            selectedStamps: mine,
            multiStamp: true,
            wideTargets: isAllStaff,
            identifierPrefix: "chat.message")
    }
}
#endif
