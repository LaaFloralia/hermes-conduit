#if LAA_BUILD
import Combine
import Foundation

enum LAAGroupStockActivityState: String, Codable, Equatable, CaseIterable {
    case idle, monet, staff
    case chairWrap = "chair_wrap"
    case dispatching
}

struct LAAGroupStockActivity: Codable, Equatable {
    let state: LAAGroupStockActivityState
    let speaker: String?

    static let idle = Self(state: .idle, speaker: nil)
}

enum LAAGroupStockHoldReason: String, Codable, Equatable, CaseIterable {
    case stopped, restart
    case turnFailed = "turn_failed"
    case dispatchFailed = "dispatch_failed"
    case invalidAddressee = "invalid_addressee"

    var displayText: String {
        switch self {
        case .stopped: "中断により停止"
        case .restart: "再起動により停止"
        case .turnFailed: "応答エラーにより停止"
        case .dispatchFailed: "送信エラーにより停止"
        case .invalidAddressee: "宛先を変更してください"
        }
    }
}

enum LAAGroupStockStatus {
    /// The tray header's second line: a hold (Stop, invalid addressee) waits
    /// for Resume; an automatic retry is not a pause and resumes by itself.
    static func subtitle(hold: LAAGroupStockHold?, retry: LAAGroupStockRetry?, activity: LAAGroupStockActivity,
                         now: Date = Date()) -> String? {
        if let hold { return hold.reason.displayText }
        if let retry, now < retry.until, activity.state == .idle { return retry.displayText }
        switch activity.state {
        case .idle: return nil
        case .chairWrap: return "Monet 統括後に自動送信"
        case .monet, .staff, .dispatching: return "整理完了後に自動送信"
        }
    }
}

struct LAAGroupStockHold: Codable, Equatable {
    let reason: LAAGroupStockHoldReason
    let at: Date
}

/// A transient failure (gateway restart, failed turn or send) never holds
/// the queue: the gateway retries on its own after `until` (2026-12-04).
/// Only Stop and an invalid addressee are holds. The reason stays a string
/// so a new gateway reason never makes the whole snapshot unreadable.
struct LAAGroupStockRetry: Codable, Equatable {
    let reason: String
    let until: Date
    var failures: Int? = nil

    var displayText: String {
        let cause: String
        switch reason {
        case "restart": cause = "再起動"
        case "dispatch_failed": cause = "送信エラー"
        default: cause = "応答エラー"
        }
        return "\(cause)・自動で再送します"
    }
}

struct LAAGroupStockItem: Codable, Equatable, Identifiable {
    enum State: String, Codable { case queued, dispatching }

    let id: String
    let clientItemID: String
    let text: String
    let laaAddressee: String
    let createdAt: Date
    let state: State
    let attempts: Int
    /// Stocked picture file names on the gateway (Monet only); nil from an older gateway.
    var images: [String]? = nil

    var imageCount: Int { images?.count ?? 0 }

    private enum CodingKeys: String, CodingKey {
        case id, text, state, attempts, images
        case clientItemID = "client_item_id"
        case laaAddressee = "laa_addressee"
        case createdAt = "created_at"
    }
}

struct LAAGroupStockDispatch: Codable, Equatable {
    enum Phase: String, Codable, CaseIterable { case dispatching, dispatched, failed }

    let phase: Phase
    let itemID: String
    let clientItemID: String
    let text: String
    let laaAddressee: String
    let rowID: Int?
    let error: String?
    var images: [String]? = nil

    private enum CodingKeys: String, CodingKey {
        case phase, text, error, images
        case itemID = "item_id"
        case clientItemID = "client_item_id"
        case laaAddressee = "laa_addressee"
        case rowID = "row_id"
    }
}

struct LAAGroupStockReceipt: Codable, Equatable {
    let clientItemID: String
    let id: String
    let rowID: Int?

    private enum CodingKeys: String, CodingKey {
        case id
        case clientItemID = "client_item_id"
        case rowID = "row_id"
    }
}

struct LAAGroupStockSnapshot: Codable, Equatable {
    let group: String
    let rev: Int
    let activity: LAAGroupStockActivity
    let hold: LAAGroupStockHold?
    let items: [LAAGroupStockItem]
    let dispatch: LAAGroupStockDispatch?
    let receipts: [LAAGroupStockReceipt]?
    var retry: LAAGroupStockRetry? = nil
}

enum LAAGroupStockDecoder {
    static func snapshot(_ value: AnyCodable) -> LAAGroupStockSnapshot? {
        guard let snapshot = decode(LAAGroupStockSnapshot.self, from: value),
              !snapshot.group.isEmpty, snapshot.rev >= 0,
              snapshot.items.allSatisfy({ !$0.id.isEmpty && !$0.clientItemID.isEmpty && $0.attempts >= 0 }),
              Set(snapshot.items.map(\.id)).count == snapshot.items.count,
              snapshot.dispatch?.itemID.isEmpty != true,
              snapshot.dispatch?.clientItemID.isEmpty != true else { return nil }
        return snapshot
    }

    static func decode<T: Decodable>(_ type: T.Type, from value: AnyCodable) -> T? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(type, from: data)
    }
}

enum LAAGroupStockAddOutcome: Equatable {
    case succeeded, alreadyDispatched, rejected(String), unknownDelivery
}

enum LAAGroupStockRestoreOutcome: Equatable {
    case restored(LAAGroupStockItem)
    case alreadyGone
}

enum LAAGroupStockEditSaveResult: Equatable {
    case saved
    case conflict(latestRev: Int, latestItem: LAAGroupStockItem?)
    case failed(String)
}

struct LAAGroupStockReconciledRestore: Equatable {
    let id: UUID
    let record: ComposerDraftStore.PendingStockRestore
}

/// A stocked picture as `laa.groups.stock.add` sends it.
struct LAAGroupStockPicture: Equatable {
    let base64: String
    let filename: String
}

/// Whether the composer's draft can go into the stock, or why not. The
/// Stock button only ever adds; it never opens or closes the tray (owner,
/// 2026-12-04: an image request only toggled the tray). A refusal is shown.
enum LAAGroupStockComposerCheck: Equatable {
    case ready(text: String, imageCount: Int)
    case empty
    case blocked(String)
}

enum LAAGroupStockDraft {
    private static let journalPrefix = "laa-stock:"
    static let maxImages = 4

    static func check(_ text: String, attachments: [Attachment], hasScreenshot: Bool = false,
                      hasVoiceMessage: Bool = false, reply: ComposerReplyReference? = nil,
                      addressee: String?) -> LAAGroupStockComposerCheck {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty, attachments.isEmpty, !hasScreenshot, !hasVoiceMessage { return .empty }
        if trimmed.hasPrefix("/") { return .blocked("コマンドはストックできません。そのまま送信してください。") }
        if hasVoiceMessage { return .blocked("音声メッセージはストックできません。") }
        if hasScreenshot { return .blocked("撮影待ちの画面はストックできません。画像として添付してください。") }
        if attachments.contains(where: { $0.kind != .image }) {
            return .blocked("画像以外の添付（ファイル・動画）はストックできません。")
        }
        if attachments.count > maxImages { return .blocked("ストックに入れられる画像は\(maxImages)枚までです。") }
        if !attachments.isEmpty, addressee != LAAGroup.monet {
            return .blocked("画像付きはMonet宛てでストックできます。宛先をMonetにしてください。")
        }
        let outbound = trimmed.isEmpty ? "" : ComposerReplyReference.outboundText(trimmed, hasAttachments: false,
                                                                                    replyingTo: reply)
        return .ready(text: outbound, imageCount: attachments.count)
    }

    static func isAvailable(in group: LAAGroup) -> Bool {
        group.kind != .routines && group.id != LAAGroup.routinesID
    }

    static func outboundText(_ text: String, hasAttachments: Bool = false, hasScreenshot: Bool = false,
                             hasVoiceMessage: Bool = false, reply: ComposerReplyReference? = nil) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("/"), !hasAttachments, !hasScreenshot, !hasVoiceMessage else {
            return nil
        }
        return ComposerReplyReference.outboundText(trimmed, hasAttachments: false, replyingTo: reply)
    }

    /// Keep stock reservations out of normal prompt reconciliation. Only a
    /// server stock ID can prove that the add was accepted (not matching text).
    static func journalGroup(_ groupID: String) -> String { journalPrefix + groupID }
    static func isStockJournal(_ value: String?) -> Bool { value?.hasPrefix(journalPrefix) == true }
}

@MainActor
final class LAAGroupStockStore: ObservableObject {
    static let shared = LAAGroupStockStore()

    @Published private(set) var snapshots: [String: LAAGroupStockSnapshot] = [:]
    @Published private(set) var lastError: [String: String] = [:]
    @Published private(set) var lastReconciledRestore: LAAGroupStockReconciledRestore?

    typealias RPC = @MainActor (HermesClient, String, [String: Any]) async throws -> AnyCodable
    private let rpc: RPC
    private var dashboardID: UUID?
    private var generation = UUID()
    private var adoptions: [String: UUID] = [:]
    private var refreshes: [String: UUID] = [:]
    private var activeRestoreKeys: Set<String> = []

    init(rpc: @escaping RPC = { client, method, params in
        try await client.laaGroupsRPC(method, params: params)
    }) {
        self.rpc = rpc
    }

    func items(for groupID: String) -> [LAAGroupStockItem] { snapshots[groupID]?.items ?? [] }
    func hold(for groupID: String) -> LAAGroupStockHold? { snapshots[groupID]?.hold }
    func activity(for groupID: String) -> LAAGroupStockActivity { snapshots[groupID]?.activity ?? .idle }
    func isDiscussionActive(for groupID: String) -> Bool { activity(for: groupID).state != .idle }

    @discardableResult
    func adopt(_ snapshot: LAAGroupStockSnapshot, force: Bool = false) -> Bool {
        guard snapshot.group != LAAGroup.routinesID,
              force || snapshot.rev >= (snapshots[snapshot.group]?.rev ?? 0) else { return false }
        adoptions[snapshot.group] = UUID()
        if snapshots[snapshot.group] != snapshot { snapshots[snapshot.group] = snapshot }
        return true
    }

    func useDashboard(_ id: UUID) {
        guard dashboardID != id else { return }
        reset()
        dashboardID = id
    }

    func ownsDashboard(_ id: UUID) -> Bool { dashboardID == id }

    func clear(dashboardID: UUID) {
        if ownsDashboard(dashboardID) { reset() }
    }

    func reset() {
        dashboardID = nil
        generation = UUID()
        adoptions.removeAll()
        refreshes.removeAll()
        if !snapshots.isEmpty { snapshots = [:] }
        if !lastError.isEmpty { lastError = [:] }
    }

    @discardableResult
    func refresh(groupID: String, using client: HermesClient,
                 draftStore: ComposerDraftStore? = nil) async -> LAAGroupStockSnapshot? {
        let request = UUID(), started = adoptions[groupID], scope = generation
        refreshes[groupID] = request
        defer { if refreshes[groupID] == request { refreshes[groupID] = nil } }
        let ackOpIDs = draftStore?.stockRestoreAcks(for: groupID) ?? []
        var params: [String: Any] = [:]
        if !ackOpIDs.isEmpty { params["ack_op_ids"] = ackOpIDs }
        do {
            let (snapshot, _) = try await send("list", groupID: groupID, params: params, using: client)
            if !ackOpIDs.isEmpty { draftStore?.clearStockRestoreAcks(ackOpIDs, for: groupID) }
            guard refreshes[groupID] == request else { return snapshots[groupID] }
            // A fresh list can reset the revision after a gateway restart.
            // Do not force an older list over events or writes that raced it.
            adopt(snapshot, force: adoptions[groupID] == started)
            setError(nil, groupID: groupID)
            return snapshots[groupID]
        } catch {
            if scope == generation, refreshes[groupID] == request { setError(Self.message(for: error), groupID: groupID) }
            return nil
        }
    }

    func add(groupID: String, clientItemID: UUID, text: String, addressee: String?,
             pictures: [LAAGroupStockPicture] = [],
             dashboardID expectedDashboardID: UUID? = nil,
             using client: HermesClient) async -> LAAGroupStockAddOutcome {
        let scope = generation
        let localID = clientItemID.uuidString.lowercased()
        do {
            if let expectedDashboardID, !ownsDashboard(expectedDashboardID) { throw Failure.unavailable }
            var params: [String: Any] = [
                "client_item_id": localID, "text": text,
                "laa_addressee": addressee.map { $0 as Any } ?? NSNull()
            ]
            if !pictures.isEmpty {
                params["images"] = pictures.map { ["content_base64": $0.base64, "filename": $0.filename] }
            }
            let (snapshot, wire) = try await send("add", groupID: groupID, params: params, using: client)
            adopt(snapshot)
            guard let result = wire.objectValue, result["duplicate"]?.boolValue != nil else { throw Failure.unreadable }
            if let existing = result["already_dispatched"]?.objectValue,
               let id = existing["id"]?.stringValue, !id.isEmpty {
                setError(nil, groupID: groupID)
                return .alreadyDispatched
            }
            guard let value = result["item"],
                  LAAGroupStockDecoder.decode(LAAGroupStockItem.self, from: value)?.clientItemID.lowercased() == localID else {
                throw Failure.unreadable
            }
            setError(nil, groupID: groupID)
            return .succeeded
        } catch {
            let definite = (error as? RpcError)?.code.map { (4000..<5000).contains($0) } == true
                || (error as? Failure) == .unavailable
            let message = definite ? Self.message(for: error) : "ストックに追加できたか確認できません。"
            if scope == generation { setError(message, groupID: groupID) }
            return definite ? .rejected(message) : .unknownDelivery
        }
    }

    func update(groupID: String, id: String, text: String, addressee: String, rev: Int? = nil,
                using client: HermesClient) async throws {
        guard let revision = rev ?? snapshots[groupID]?.rev else { throw Failure.unavailable }
        _ = try await mutate("update", groupID: groupID, params: [
            "id": id, "rev": revision, "text": text, "laa_addressee": addressee
        ], using: client)
    }

    func saveEdit(groupID: String, id: String, text: String, addressee: String, baseRev: Int,
                  using client: HermesClient) async -> LAAGroupStockEditSaveResult {
        do {
            try await update(groupID: groupID, id: id, text: text, addressee: addressee, rev: baseRev, using: client)
            return .saved
        } catch {
            if (error as? RpcError)?.code == 4090 {
                let refreshed = await refresh(groupID: groupID, using: client)
                let latestRev = refreshed?.rev ?? snapshots[groupID]?.rev ?? baseRev
                let latestItem = refreshed?.items.first(where: { $0.id == id })
                    ?? snapshots[groupID]?.items.first(where: { $0.id == id })
                return .conflict(latestRev: latestRev, latestItem: latestItem)
            }
            return .failed(Self.message(for: error))
        }
    }

    @discardableResult
    func remove(groupID: String, ids: [String]? = nil, all: Bool = false, opID: UUID? = nil,
                using client: HermesClient) async throws -> [LAAGroupStockItem] {
        var params: [String: Any] = ["all": all]
        if let ids { params["ids"] = ids }
        if let opID { params["op_id"] = opID.uuidString.lowercased() }
        let wire = try await mutate("remove", groupID: groupID, params: params, using: client)
        guard let value = wire.objectValue?["removed"],
              let removed = LAAGroupStockDecoder.decode([LAAGroupStockItem].self, from: value) else { throw Failure.unreadable }
        return removed
    }

    private static func restoreKey(dashboardID: UUID, groupID: String, itemID: String) -> String {
        "\(dashboardID.uuidString.lowercased()):\(groupID):\(itemID)"
    }

    private static func isDefiniteItemRefusal(_ error: Error) -> Bool {
        guard let code = (error as? RpcError)?.code else { return false }
        // Only validation (4002) or active-dispatch conflict (4090) proves the item was not removed.
        // 4040 (archived custom group), 4403/4030 (auth), and 4091 (leader) keep pending restore intact!
        return code == 4002 || code == 4090
    }

    /// Persist a non-sendable recovery record (reusing any existing opID for the item)
    /// inside ComposerDraftStore before calling stock.remove, then atomically commit the
    /// draft and delete the pending record in ONE snapshot file write.
    @discardableResult
    func restoreToComposer(groupID: String, item: LAAGroupStockItem, dashboardID: UUID, draftKey: ComposerDraftKey,
                           draftStore: ComposerDraftStore, using client: HermesClient,
                           beforeCommit: () -> Void = {},
                           onPromoted: (LAAGroupStockItem, ComposerDraft, ComposerDraftKey) -> Void = { _, _, _ in }) async throws -> LAAGroupStockRestoreOutcome {
        let candidate = ComposerDraftStore.PendingStockRestore(
            opID: UUID(), dashboardID: dashboardID, groupID: groupID, itemID: item.id, clientItemID: item.clientItemID,
            draftKey: draftKey, text: item.text, addressee: item.laaAddressee
        )
        guard let opID = draftStore.ensurePendingStockRestore(candidate) else { throw Failure.draftNotSaved }
        let activeKey = Self.restoreKey(dashboardID: dashboardID, groupID: groupID, itemID: item.id)
        activeRestoreKeys.insert(activeKey)
        defer { activeRestoreKeys.remove(activeKey) }
        do {
            let removed = try await remove(groupID: groupID, ids: [item.id], opID: opID, using: client)
            guard let confirmed = removed.first(where: { $0.id == item.id }) else {
                // Already dispatched or removed elsewhere: discard without creating a duplicate sendable draft.
                _ = draftStore.discardPendingStockRestore(opID: opID)
                return .alreadyGone
            }
            beforeCommit()
            guard let committed = draftStore.commitPendingStockRestore(opID: opID, text: confirmed.text) else {
                throw Failure.draftNotSaved
            }
            onPromoted(confirmed, committed.draft, committed.key)
            return .restored(confirmed)
        } catch {
            if Self.isDefiniteItemRefusal(error) {
                _ = draftStore.discardPendingStockRestore(opID: opID)
            }
            throw error
        }
    }

    /// Reconcile ambiguous/interrupted restores on reconnect by replaying idempotent
    /// stock.remove(op_id:) and committing draft + pending deletion in ONE atomic write.
    @discardableResult
    func reconcilePendingRestores(groupID: String, dashboardID: UUID, draftStore: ComposerDraftStore,
                                  using client: HermesClient) async -> [ComposerDraftStore.PendingStockRestore] {
        await draftStore.waitUntilLoaded()
        guard !draftStore.persistenceFailed else { return [] }
        let records = draftStore.pendingStockRestores(forDashboard: dashboardID, groupID: groupID)
        guard !records.isEmpty else { return [] }
        var promoted: [ComposerDraftStore.PendingStockRestore] = []
        for record in records {
            guard ownsDashboard(dashboardID) else { break }
            let activeKey = Self.restoreKey(dashboardID: dashboardID, groupID: groupID, itemID: record.itemID)
            if activeRestoreKeys.contains(activeKey) { continue }
            activeRestoreKeys.insert(activeKey)
            defer { activeRestoreKeys.remove(activeKey) }
            do {
                let removed = try await remove(groupID: groupID, ids: [record.itemID], opID: record.opID, using: client)
                guard let confirmed = removed.first(where: { $0.id == record.itemID }) else {
                    // Server never evicts unacknowledged non-empty restore op_ids: empty removed proves
                    // item was already dispatched or deleted before our op_id arrived.
                    _ = draftStore.discardPendingStockRestore(opID: record.opID)
                    continue
                }
                guard draftStore.commitPendingStockRestore(opID: record.opID, text: confirmed.text) != nil else { continue }
                lastReconciledRestore = LAAGroupStockReconciledRestore(id: UUID(), record: record)
                promoted.append(record)
            } catch {
                if Self.isDefiniteItemRefusal(error) {
                    _ = draftStore.discardPendingStockRestore(opID: record.opID)
                }
            }
        }
        return promoted
    }

    func promote(groupID: String, id: String, immediate: Bool, using client: HermesClient) async throws {
        _ = try await mutate("promote", groupID: groupID, params: ["id": id, "immediate": immediate], using: client)
    }

    func resume(groupID: String, using client: HermesClient) async throws {
        _ = try await mutate("resume", groupID: groupID, using: client)
    }

    private func mutate(_ method: String, groupID: String, params: [String: Any] = [:],
                        using client: HermesClient) async throws -> AnyCodable {
        let scope = generation
        do {
            let (snapshot, wire) = try await send(method, groupID: groupID, params: params, using: client)
            adopt(snapshot)
            setError(nil, groupID: groupID)
            return wire
        } catch {
            if scope == generation { setError(Self.message(for: error), groupID: groupID) }
            throw error
        }
    }

    private func send(_ method: String, groupID: String, params: [String: Any] = [:],
                      using client: HermesClient) async throws -> (LAAGroupStockSnapshot, AnyCodable) {
        guard groupID != LAAGroup.routinesID else { throw Failure.unavailable }
        let scope = generation
        var payload = params
        payload["group_id"] = groupID
        let wire = try await rpc(client, "laa.groups.stock.\(method)", payload)
        guard scope == generation else { throw CancellationError() }
        guard let snapshot = LAAGroupStockDecoder.snapshot(wire), snapshot.group == groupID else { throw Failure.unreadable }
        return (snapshot, wire)
    }

    private func setError(_ message: String?, groupID: String) {
        if lastError[groupID] != message { lastError[groupID] = message }
    }

    static func message(for error: Error) -> String {
        switch (error as? RpcError)?.code {
        case 4002: return "本文または宛先を確認してください。"
        case 4030: return "このグループではストックを使えません。"
        case 4040: return "グループまたはストックが見つかりません。"
        case 4090: return "ストックが更新されたか、操作できない状態です。"
        case 4091: return "別の接続がストックを処理中です。少し待ってから再度お試しください。"
        case let code? where (4000..<5000).contains(code): return "ストックを操作できませんでした。"
        default:
            switch error as? Failure {
            case .unavailable: return "ストックを使えません。接続を確認してください。"
            case .draftNotSaved: return "下書きを保存できなかったため、ストックに残しました。"
            default: return "ストックの状態を確認できません。"
            }
        }
    }

    private enum Failure: Error { case unavailable, unreadable, draftNotSaved }
}
#endif
