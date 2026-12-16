import Combine
import Foundation

struct ComposerDraft: Codable, Equatable {
    var text: String
    var attachments: [Attachment]
    /// A whole reply attached with its Quote button (#385).
    var replyReference: ComposerReplyReference? = nil
    /// A group room's explicitly selected recipients, in selection order.
    /// Optional so drafts saved by older builds remain readable.
    var roomRecipients: [String]? = nil

    static let empty = ComposerDraft(text: "", attachments: [])

    var isEmpty: Bool {
        text.isEmpty && attachments.isEmpty && replyReference == nil && (roomRecipients?.isEmpty ?? true)
    }
}

struct ComposerDraftKey: Codable, Hashable {
    static let newConversationSessionID = "new-conversation"

    var profile: String
    var sessionID: String
    var dashboardID: UUID? = nil

    var isNewConversation: Bool {
        sessionID == Self.newConversationSessionID
    }
}

struct ComposerDraftSubmissionBucket: Equatable {
    let key: ComposerDraftKey
    fileprivate let generation: UUID?
}

@MainActor
final class ComposerDraftStore: ObservableObject {
    static let defaultDraftCapacity = 64

    struct Submission: Codable, Equatable, Identifiable {
        let id: UUID
        var key: ComposerDraftKey
        let dashboardID: UUID
        let draft: ComposerDraft
        let pendingSendID: UUID?
        var screenshotID: String? = nil
        var groupEventID: String? = nil
        var groupOutboundText: String? = nil
        // Work-only: the original device/viewer key stays bound to its ledger.
        var personalOrigin: ComposerDraftKey? = nil
        /// When the message was reserved; nil for reservations saved by older
        /// builds. Lets a restart tell the saved copy from an earlier one.
        var reservedAt: Date? = nil
    }

    struct PendingStockRestore: Codable, Equatable {
        let opID: UUID
        let dashboardID: UUID
        let groupID: String
        let itemID: String
        let clientItemID: String
        let draftKey: ComposerDraftKey
        let text: String
        let addressee: String
    }

    private struct Entry: Codable {
        let key: ComposerDraftKey
        let draft: ComposerDraft
    }

    private struct Snapshot: Codable, @unchecked Sendable {
        let version: Int
        let drafts: [Entry]
        let submissions: [Submission]
        let restoredPendingIDs: [UUID]?
        let pendingStockRestores: [PendingStockRestore]?
        let pendingStockRestoreAcks: [String: [String]]?
    }

    private enum LoadResult: @unchecked Sendable {
        case missing
        case loaded(Snapshot)
        case unreadable
    }

    private let capacity: Int
    private let fileURL: URL?
    private var drafts: [ComposerDraftKey: ComposerDraft] = [:]
    private var order: [ComposerDraftKey] = []
    private var generations: [ComposerDraftKey: UUID] = [:]
    @Published private(set) var submissions: [Submission] = []
    @Published private(set) var persistenceFailed = false
    private var activeSubmissions: Set<UUID> = []
    private var restoredPendingIDs: Set<UUID> = []
    private var pendingStockRestores: [PendingStockRestore] = []
    private var pendingStockRestoreAcks: [String: [String]] = [:]
    private var removedStockRestoreOpIDs: Set<UUID> = []
    private var unreadableSnapshot = false
    private var attachmentCopies: [String: URL] = [:]
    @Published private(set) var isLoaded = false
    private let asyncLoad: Bool
    private let onLoaded: (@MainActor (ComposerDraftStore) -> Void)?
    private var loadingTask: Task<LoadResult, Never>?
    private var loadContinuations: [CheckedContinuation<Void, Never>] = []
    private var mutatedKeys: Set<ComposerDraftKey> = []
    private var removedKeys: Set<ComposerDraftKey> = []
    private var mutatedSubmissionIDs: Set<UUID> = []
    private var removedSubmissionIDs: Set<UUID> = []
    private var preloadRemovalPredicates: [(ComposerDraftKey) -> Bool] = []
    private var clearedBeforeLoad = false
    private var dirtyWhileLoading = false
    private var writer: BackgroundSnapshotWriter?
    /// How many times `removeAll` ran: a composer loaded before a clear
    /// doesn't put its draft back after it.
    private(set) var clearCount: UInt64 = 0

    init(capacity: Int = 12, fileURL: URL? = nil, asyncLoad: Bool = false,
         onLoaded: (@MainActor (ComposerDraftStore) -> Void)? = nil) {
        self.capacity = max(0, capacity)
        self.fileURL = fileURL
        self.asyncLoad = asyncLoad
        self.onLoaded = onLoaded
        writer = nil
        if asyncLoad, let fileURL {
            writer = BackgroundSnapshotWriter(fileURL: fileURL) { [weak self] succeeded in
                Task { @MainActor [weak self] in
                    self?.persistenceFailed = !succeeded
                }
            }
        }
        guard asyncLoad, let fileURL else {
            isLoaded = true
            loadSynchronously()
            return
        }
        let task = Task.detached(priority: .userInitiated) { () -> LoadResult in
            guard FileManager.default.fileExists(atPath: fileURL.path) else { return .missing }
            do {
                let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: fileURL))
                guard snapshot.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
                return .loaded(snapshot)
            } catch {
                return .unreadable
            }
        }
        loadingTask = task
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await task.value
            self.finishAsyncLoad(result)
        }
    }

    private func loadSynchronously() {
        guard let fileURL, FileManager.default.fileExists(atPath: fileURL.path) else { return }
        #if LAA_BUILD
        let loadInterval = LAALaunchSignpost.Interval("Drafts.load")
        defer { loadInterval.end() }
        #endif
        do {
            let snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: fileURL))
            guard snapshot.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
            applyInitial(snapshot)
            cleanupUnreferencedAttachments()
        } catch {
            // Never overwrite a file that could not be read (including while
            // protected data is unavailable); it may contain the only copy.
            unreadableSnapshot = true
            persistenceFailed = true
        }
    }

    private func applyInitial(_ snapshot: Snapshot) {
        for entry in snapshot.drafts where !entry.draft.isEmpty {
            drafts[entry.key] = entry.draft
            order.append(entry.key)
            refreshGeneration(for: entry.key)
        }
        submissions = snapshot.submissions
        restoredPendingIDs = Set(snapshot.restoredPendingIDs ?? [])
        pendingStockRestores = snapshot.pendingStockRestores ?? []
        pendingStockRestoreAcks = snapshot.pendingStockRestoreAcks ?? [:]
    }

    /// Awaits the background disk read exactly once (tests and callers whose
    /// next write must reconcile with a submission from the last launch).
    func waitUntilLoaded() async {
        guard !isLoaded else { return }
        await withCheckedContinuation { continuation in
            loadContinuations.append(continuation)
        }
    }

    /// Waits for the coalesced ordinary-draft writer (tests).
    func flushPendingWrites() {
        writer?.flush()
    }

    private func finishAsyncLoad(_ result: LoadResult) {
        var needsPersist = dirtyWhileLoading
        switch result {
        case .missing:
            break
        case .unreadable:
            unreadableSnapshot = true
            persistenceFailed = true
        case .loaded(let snapshot):
            guard !unreadableSnapshot else { break }
            if !clearedBeforeLoad { mergeLoadedSnapshot(snapshot) }
        }

        // The merged snapshot is normalized once: empty rows, the retired
        // session-cache draft profile and overflow beyond capacity leave.
        for key in Array(drafts.keys) where drafts[key]?.isEmpty == true {
            drafts.removeValue(forKey: key)
            generations.removeValue(forKey: key)
            order.removeAll { $0 == key }
            needsPersist = true
        }
        let legacy = Set(drafts.keys.filter { $0.profile == "laa-session-cache-v1" })
        if !legacy.isEmpty {
            for key in legacy {
                drafts.removeValue(forKey: key)
                generations.removeValue(forKey: key)
            }
            order.removeAll { legacy.contains($0) }
            needsPersist = true
        }
        if order.count > capacity { needsPersist = true }
        evictIfNeeded()
        cleanupUnreferencedAttachments()
        preloadRemovalPredicates.removeAll()
        mutatedKeys.removeAll(); removedKeys.removeAll()
        mutatedSubmissionIDs.removeAll(); removedSubmissionIDs.removeAll()
        removedStockRestoreOpIDs.removeAll()
        dirtyWhileLoading = false
        isLoaded = true
        if needsPersist, !unreadableSnapshot { _ = persistOrdinary() }
        let continuations = loadContinuations
        loadContinuations.removeAll()
        for continuation in continuations { continuation.resume() }
        onLoaded?(self)
        objectWillChange.send()
    }

    /// Adds disk entries not superseded by a pre-load edit. Used by the
    /// normal merge and, once, by a critical send write that must not erase
    /// what the background load has not reached yet.
    private func mergeLoadedSnapshot(_ snapshot: Snapshot) {
        var mergedOrder: [ComposerDraftKey] = []
        for entry in snapshot.drafts where !entry.draft.isEmpty {
            guard !mutatedKeys.contains(entry.key), !removedKeys.contains(entry.key),
                  !preloadRemovalPredicates.contains(where: { $0(entry.key) }) else { continue }
            if drafts[entry.key] == nil {
                drafts[entry.key] = entry.draft
                if generations[entry.key] == nil { refreshGeneration(for: entry.key) }
            }
            if !mergedOrder.contains(entry.key) { mergedOrder.append(entry.key) }
        }
        for key in order where !mergedOrder.contains(key) { mergedOrder.append(key) }
        order = mergedOrder

        let existing = Set(submissions.map(\.id))
        let loaded = snapshot.submissions.filter {
            !existing.contains($0.id) && !mutatedSubmissionIDs.contains($0.id) && !removedSubmissionIDs.contains($0.id)
        }
        submissions = loaded + submissions
        restoredPendingIDs.formUnion(snapshot.restoredPendingIDs ?? [])
        let existingRestoreOps = Set(pendingStockRestores.map(\.opID))
        let loadedRestores = (snapshot.pendingStockRestores ?? []).filter {
            !existingRestoreOps.contains($0.opID) && !removedStockRestoreOpIDs.contains($0.opID)
        }
        pendingStockRestores = loadedRestores + pendingStockRestores
        for (gid, ops) in snapshot.pendingStockRestoreAcks ?? [:] {
            var merged = pendingStockRestoreAcks[gid] ?? []
            for op in ops where !merged.contains(op) { merged.append(op) }
            if !merged.isEmpty { pendingStockRestoreAcks[gid] = merged }
        }
    }

    /// A send reservation is synchronous by contract. If typing beat the
    /// background load by a few milliseconds, fold the file into memory before
    /// that reservation's write; never overwrite the still-unread snapshot.
    private func catchUpSnapshotBeforeCriticalWrite() {
        guard asyncLoad, !isLoaded, !unreadableSnapshot, let fileURL,
              FileManager.default.fileExists(atPath: fileURL.path),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: fileURL)),
              snapshot.version == 1, !clearedBeforeLoad else { return }
        mergeLoadedSnapshot(snapshot)
    }

    private func notePreloadMutation() {
        guard asyncLoad, !isLoaded else { return }
        dirtyWhileLoading = true
    }

    private func noteDraftMutation(_ key: ComposerDraftKey, removed: Bool) {
        guard asyncLoad, !isLoaded else { return }
        dirtyWhileLoading = true
        if removed {
            removedKeys.insert(key)
            mutatedKeys.remove(key)
        } else {
            mutatedKeys.insert(key)
            removedKeys.remove(key)
        }
    }

    private func noteSubmissionMutation(_ id: UUID, removed: Bool) {
        guard asyncLoad, !isLoaded else { return }
        dirtyWhileLoading = true
        if removed {
            removedSubmissionIDs.insert(id)
            mutatedSubmissionIDs.remove(id)
        } else {
            mutatedSubmissionIDs.insert(id)
            removedSubmissionIDs.remove(id)
        }
    }

    private func noteWholeStoreMutation() {
        guard asyncLoad, !isLoaded else { return }
        dirtyWhileLoading = true
        clearedBeforeLoad = true
    }

    static var defaultFileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Composer", isDirectory: true)
            .appendingPathComponent("drafts-v1.json")
    }

    func draft(for key: ComposerDraftKey) -> ComposerDraft {
        guard let draft = drafts[key] else { return .empty }
        touch(key)
        return draft
    }

    @discardableResult
    func save(_ draft: ComposerDraft, for key: ComposerDraftKey, durably: Bool = false) -> Bool {
        // A transfer from server stock must not acknowledge a queued disk write.
        // Wait for the initial load so we never replace an unread prior draft.
        if durably, !isLoaded || capacity == 0 || fileURL == nil { return false }
        if !durably, draft.isEmpty || capacity == 0 { return removeDraft(for: key) }

        let previous = durably ? (drafts, order, generations) : nil
        if draft.isEmpty {
            drafts.removeValue(forKey: key)
            generations.removeValue(forKey: key)
            order.removeAll { $0 == key }
        } else {
            guard let durable = durableDraft(draft) else { persistenceFailed = true; return false }
            noteDraftMutation(key, removed: false)
            drafts[key] = durable
            refreshGeneration(for: key)
            touch(key)
            evictIfNeeded()
        }
        guard let previous else { return persistOrdinary() }
        guard persist() else {
            (drafts, order, generations) = previous
            return false
        }
        return true
    }

    func hasDraft(for key: ComposerDraftKey) -> Bool {
        drafts[key] != nil
    }

    /// The keys with a draft, most recently used first.
    var keys: [ComposerDraftKey] {
        order.reversed()
    }

    /// A submission that failed goes back into its chat's draft, above
    /// anything typed there since: neither is lost.
    func restoreFailedSubmission(_ draft: ComposerDraft, for key: ComposerDraftKey) {
        save(self.draft(for: key).restoring(draft), for: key)
    }

    func hasRestoredPending(_ id: UUID) -> Bool { restoredPendingIDs.contains(id) }

    func pendingStockRestores(forDashboard dashboardID: UUID, groupID: String) -> [PendingStockRestore] {
        pendingStockRestores.filter { $0.dashboardID == dashboardID && $0.groupID == groupID }
    }

    /// Persist a non-sendable pending restore record, reusing any existing opID for the
    /// same (dashboardID, groupID, itemID) so stale-tray retries never mint a second opID (P1#12).
    func ensurePendingStockRestore(_ record: PendingStockRestore) -> UUID? {
        guard isLoaded, !persistenceFailed, !unreadableSnapshot else { return nil }
        if let existing = pendingStockRestores.first(where: {
            $0.dashboardID == record.dashboardID && $0.groupID == record.groupID && $0.itemID == record.itemID
        }) {
            return existing.opID
        }
        let old = pendingStockRestores
        pendingStockRestores.append(record)
        guard persist() else {
            pendingStockRestores = old
            return nil
        }
        return record.opID
    }

    /// Atomically commit the restored draft, delete its pending restore record, and queue
    /// its server ack in ONE snapshot write so a crash can never prepend twice.
    /// Returns the committed draft along with the exact ComposerDraftKey it wrote to.
    func commitPendingStockRestore(opID: UUID, text: String) -> (draft: ComposerDraft, key: ComposerDraftKey)? {
        guard isLoaded, !persistenceFailed, !unreadableSnapshot,
              let index = pendingStockRestores.firstIndex(where: { $0.opID == opID }) else { return nil }
        let record = pendingStockRestores[index]
        let previous = draft(for: record.draftKey)
        var restored = previous
        restored.text = previous.text.isEmpty ? text : text + "\n\n" + previous.text
        guard let durable = durableDraft(restored) else { persistenceFailed = true; return nil }
        let oldDrafts = drafts, oldOrder = order, oldGenerations = generations
        let oldRestores = pendingStockRestores, oldAcks = pendingStockRestoreAcks
        pendingStockRestores.remove(at: index)
        removedStockRestoreOpIDs.insert(opID)
        noteDraftMutation(record.draftKey, removed: false)
        drafts[record.draftKey] = durable
        refreshGeneration(for: record.draftKey)
        touch(record.draftKey)
        let ack = opID.uuidString.lowercased()
        var groupAcks = pendingStockRestoreAcks[record.groupID] ?? []
        if !groupAcks.contains(ack) { groupAcks.append(ack) }
        pendingStockRestoreAcks[record.groupID] = groupAcks
        guard persist() else {
            drafts = oldDrafts
            order = oldOrder
            generations = oldGenerations
            pendingStockRestores = oldRestores
            pendingStockRestoreAcks = oldAcks
            removedStockRestoreOpIDs.remove(opID)
            return nil
        }
        return (durable, record.draftKey)
    }

    @discardableResult
    func discardPendingStockRestore(opID: UUID) -> Bool {
        guard let index = pendingStockRestores.firstIndex(where: { $0.opID == opID }) else { return true }
        let old = pendingStockRestores
        pendingStockRestores.remove(at: index)
        removedStockRestoreOpIDs.insert(opID)
        guard persist() else {
            pendingStockRestores = old
            removedStockRestoreOpIDs.remove(opID)
            return false
        }
        return true
    }

    func stockRestoreAcks(for groupID: String) -> [String] {
        pendingStockRestoreAcks[groupID] ?? []
    }

    func clearStockRestoreAcks(_ opIDs: [String], for groupID: String) {
        guard !opIDs.isEmpty, var existing = pendingStockRestoreAcks[groupID] else { return }
        let drop = Set(opIDs)
        existing.removeAll { drop.contains($0) }
        if existing.isEmpty { pendingStockRestoreAcks.removeValue(forKey: groupID) }
        else { pendingStockRestoreAcks[groupID] = existing }
        _ = persistOrdinary()
    }

    /// The pending file and the draft snapshot are separate. Record the
    /// transfer in the same atomic write as the draft so a crash before the
    /// pending file is removed cannot insert the same words a second time.
    func saveRestoredPending(_ id: UUID, draft: ComposerDraft, for key: ComposerDraftKey) -> Bool {
        guard !restoredPendingIDs.contains(id) else { return true }
        guard let durable = durableDraft(draft) else { persistenceFailed = true; return false }
        let oldDrafts = drafts, oldOrder = order, oldGenerations = generations
        noteDraftMutation(key, removed: false)
        drafts[key] = durable
        refreshGeneration(for: key)
        touch(key)
        restoredPendingIDs.insert(id)
        guard persist() else {
            drafts = oldDrafts
            order = oldOrder
            generations = oldGenerations
            restoredPendingIDs.remove(id)
            return false
        }
        return true
    }

    func forgetRestoredPending(_ id: UUID) {
        guard restoredPendingIDs.remove(id) != nil else { return }
        persist()
    }

    @discardableResult
    func migrateDraft(from source: ComposerDraftKey, to destination: ComposerDraftKey) -> Bool {
        guard source.profile == destination.profile,
              source.dashboardID == destination.dashboardID else { return false }
        return moveDraftIfVacant(from: source, to: destination)
    }

    /// Move an explicitly selected local draft without replacing another one.
    /// Both the old and new keys are committed in a single snapshot.
    @discardableResult
    func moveDraftIfVacant(from source: ComposerDraftKey, to destination: ComposerDraftKey) -> Bool {
        guard source != destination, let draft = drafts[source], drafts[destination] == nil,
              !submissions.contains(where: { $0.key == source || $0.key == destination }) else { return false }
        // Keep the draft with its durable send reservation until delivery is
        // resolved. Moving only the words would strand an unknown send on the
        // old key and allow the same message to be sent from the new chat.
        let oldDrafts = drafts, oldOrder = order, oldGenerations = generations
        noteDraftMutation(source, removed: true)
        noteDraftMutation(destination, removed: false)
        drafts.removeValue(forKey: source)
        generations.removeValue(forKey: source)
        order.removeAll { $0 == source }
        drafts[destination] = draft
        refreshGeneration(for: destination)
        touch(destination)
        guard persist() else {
            drafts = oldDrafts; order = oldOrder; generations = oldGenerations
            return false
        }
        return true
    }

    func submissionBucket(for key: ComposerDraftKey) -> ComposerDraftSubmissionBucket {
        ComposerDraftSubmissionBucket(key: key, generation: generations[key])
    }

    @discardableResult
    func removeDraft(for key: ComposerDraftKey) -> Bool {
        noteDraftMutation(key, removed: true)
        drafts.removeValue(forKey: key)
        generations.removeValue(forKey: key)
        order.removeAll { $0 == key }
        return persistOrdinary()
    }

    /// Remove every draft whose key matches in one snapshot write; the other
    /// drafts keep their order. Nothing is written when nothing matches, and
    /// an unreadable snapshot is left alone. True when no match remains on disk.
    @discardableResult
    func removeDrafts(where matches: @escaping (ComposerDraftKey) -> Bool) -> Bool {
        guard !unreadableSnapshot else { return false }
        if asyncLoad, !isLoaded { preloadRemovalPredicates.append(matches); dirtyWhileLoading = true }
        let removed = Set(drafts.keys.filter(matches))
        guard !removed.isEmpty else { return true }
        for key in removed { noteDraftMutation(key, removed: true) }
        let oldDrafts = drafts, oldOrder = order, oldGenerations = generations
        for key in removed {
            drafts.removeValue(forKey: key)
            generations.removeValue(forKey: key)
        }
        order.removeAll { removed.contains($0) }
        guard persistOrdinary() else {
            drafts = oldDrafts; order = oldOrder; generations = oldGenerations
            return false
        }
        return true
    }

    func removeDraft(for bucket: ComposerDraftSubmissionBucket) {
        guard let generation = bucket.generation,
              generations[bucket.key] == generation else { return }
        removeDraft(for: bucket.key)
    }

    func removeAll() {
        noteWholeStoreMutation()
        clearCount &+= 1
        drafts.removeAll()
        generations.removeAll()
        order.removeAll()
        submissions.removeAll()
        activeSubmissions.removeAll()
        restoredPendingIDs.removeAll()
        removedStockRestoreOpIDs.formUnion(pendingStockRestores.map(\.opID))
        pendingStockRestores.removeAll()
        pendingStockRestoreAcks.removeAll()
        persist()
    }

    /// A server switch invalidates the mounted composer's ownership without
    /// deleting drafts scoped to the outgoing dashboard.
    func detachComposer() {
        clearCount &+= 1
    }

    func removeDashboard(_ dashboardID: UUID) {
        // Fold unread disk records from OTHER dashboards before writing so signing out of
        // one dashboard during early launch never erases another dashboard's pending restores (P1#15).
        catchUpSnapshotBeforeCriticalWrite()
        notePreloadMutation()
        clearCount &+= 1
        // Legacy/unscoped drafts cannot safely be attributed to another
        // signed-in dashboard after this identity is removed.
        let removed = Set(drafts.keys.filter { $0.dashboardID == dashboardID || $0.dashboardID == nil })
        for key in removed {
            noteDraftMutation(key, removed: true)
            drafts.removeValue(forKey: key)
            generations.removeValue(forKey: key)
        }
        order.removeAll { removed.contains($0) }
        let removedSubmissions = submissions.filter { $0.dashboardID == dashboardID }
        for sub in removedSubmissions { noteSubmissionMutation(sub.id, removed: true) }
        submissions.removeAll { $0.dashboardID == dashboardID }
        activeSubmissions.subtract(removedSubmissions.map(\.id))
        let removedRestores = pendingStockRestores.filter { $0.dashboardID == dashboardID }
        removedStockRestoreOpIDs.formUnion(removedRestores.map(\.opID))
        pendingStockRestores.removeAll { $0.dashboardID == dashboardID }
        if pendingStockRestores.isEmpty { pendingStockRestoreAcks.removeAll() }
        persist()
    }

    /// Reserve the outgoing message on disk before invoking the network.
    /// On restart every surviving reservation has an unknown outcome.
    /// When `clearingDraft` is true, any `additionalClearedKeys` (e.g. runtime
    /// or durable aliases for the same chat) are cleared in the same atomic
    /// snapshot so an older pre-edit copy on an alias key cannot resurrect
    /// into the composer later.
    func beginSubmission(_ submission: Submission, clearingDraft: Bool, remainingDraft: ComposerDraft? = nil,
                         additionalClearedKeys: [ComposerDraftKey] = []) -> Bool {
        guard !unreadableSnapshot, !submissions.contains(where: { $0.id == submission.id }) else { return false }
        guard let durable = durableDraft(submission.draft) else { persistenceFailed = true; return false }
        let remaining: ComposerDraft?
        if let remainingDraft, !remainingDraft.isEmpty {
            guard let copy = durableDraft(remainingDraft) else { persistenceFailed = true; return false }
            remaining = copy
        } else {
            remaining = nil
        }
        let submission = Submission(id: submission.id, key: submission.key, dashboardID: submission.dashboardID,
                                    draft: durable, pendingSendID: submission.pendingSendID, screenshotID: submission.screenshotID,
                                    groupEventID: submission.groupEventID, groupOutboundText: submission.groupOutboundText,
                                    personalOrigin: submission.personalOrigin,
                                    reservedAt: submission.reservedAt ?? Date())
        let oldDrafts = drafts, oldOrder = order, oldGenerations = generations
        noteSubmissionMutation(submission.id, removed: false)
        let extraKeys = clearingDraft ? additionalClearedKeys.filter { $0 != submission.key } : []
        if clearingDraft {
            noteDraftMutation(submission.key, removed: remaining == nil)
            for key in extraKeys { noteDraftMutation(key, removed: true) }
        }
        submissions.append(submission)
        if clearingDraft {
            drafts.removeValue(forKey: submission.key)
            generations.removeValue(forKey: submission.key)
            order.removeAll { $0 == submission.key }
            for key in extraKeys {
                drafts.removeValue(forKey: key)
                generations.removeValue(forKey: key)
                order.removeAll { $0 == key }
            }
            if let remaining {
                drafts[submission.key] = remaining
                refreshGeneration(for: submission.key)
                touch(submission.key)
            }
        }
        guard persist() else {
            submissions.removeAll { $0.id == submission.id }
            drafts = oldDrafts
            order = oldOrder
            generations = oldGenerations
            return false
        }
        activeSubmissions.insert(submission.id)
        return true
    }

    var unknownSubmissions: [Submission] {
        submissions.filter { !activeSubmissions.contains($0.id) }
    }

    /// True when at least one reserved submission is not currently active in flight.
    /// Avoids allocating a filtered array on every SwiftUI composer update.
    var hasUnknownSubmissions: Bool {
        submissions.contains { !activeSubmissions.contains($0.id) }
    }

    /// Returns the first non-active submission matching `predicate` without allocating.
    func firstUnknownSubmission(where predicate: (Submission) -> Bool) -> Submission? {
        submissions.first { !activeSubmissions.contains($0.id) && predicate($0) }
    }

    func isSubmissionActive(_ id: UUID) -> Bool {
        activeSubmissions.contains(id)
    }

    func markSubmissionActive(_ id: UUID) {
        guard submissions.contains(where: { $0.id == id }) else { return }
        objectWillChange.send()
        activeSubmissions.insert(id)
    }

    /// Once a new conversation exists, persist its identity before any
    /// message is sent into it. The journal then remains discoverable even
    /// when a process dies before the network response.
    @discardableResult
    func rebindSubmission(_ id: UUID, to key: ComposerDraftKey, groupOutboundText: String? = nil) -> Bool {
        guard let index = submissions.firstIndex(where: { $0.id == id }),
              submissions[index].dashboardID == key.dashboardID else { return false }
        let oldKey = submissions[index].key
        let oldOutboundText = submissions[index].groupOutboundText
        noteSubmissionMutation(id, removed: false)
        submissions[index].key = key
        if let groupOutboundText { submissions[index].groupOutboundText = groupOutboundText }
        guard persist() else {
            submissions[index].key = oldKey
            submissions[index].groupOutboundText = oldOutboundText
            return false
        }
        return true
    }

    /// Move only the local protected envelope. Never change its request or key;
    /// the original device/viewer remains the authority for reconciliation.
    @discardableResult
    func movePersonalSubmission(_ id: UUID, to destination: ComposerDraftKey) -> Bool {
        guard let index = submissions.firstIndex(where: { $0.id == id }),
              submissions[index].dashboardID == destination.dashboardID,
              submissions[index].key != destination,
              !submissions.contains(where: { $0.id != id && $0.key == destination }),
              !hasDraft(for: destination) else { return false }
        let previous = submissions[index]
        noteSubmissionMutation(id, removed: false)
        submissions[index].personalOrigin = previous.personalOrigin ?? previous.key
        submissions[index].key = destination
        guard persist() else { submissions[index] = previous; return false }
        activeSubmissions.remove(id)
        return true
    }

    func markSubmissionUnknown(_ id: UUID) {
        objectWillChange.send()
        activeSubmissions.remove(id)
    }

    @discardableResult
    func finishSubmission(_ id: UUID, restoring: Bool, destination: ComposerDraftKey? = nil,
                          restoreDraft: ComposerDraft? = nil) -> Bool {
        guard let index = submissions.firstIndex(where: { $0.id == id }) else { return false }
        let item = submissions[index]
        let oldDrafts = drafts, oldOrder = order, oldGenerations = generations
        noteSubmissionMutation(id, removed: true)
        submissions.remove(at: index)
        if restoring {
            let key = destination ?? item.key
            noteDraftMutation(key, removed: false)
            drafts[key] = (drafts[key] ?? .empty).restoring(restoreDraft ?? item.draft)
            refreshGeneration(for: key)
            touch(key)
        }
        guard persist() else {
            submissions.insert(item, at: index)
            drafts = oldDrafts
            order = oldOrder
            generations = oldGenerations
            markSubmissionUnknown(id)
            return false
        }
        activeSubmissions.remove(id)
        return true
    }

    /// Attachments are staged in a temporary folder and can be deleted by
    /// the sender or iOS. The durable snapshot owns a separate local copy.
    private func durableDraft(_ draft: ComposerDraft) -> ComposerDraft? {
        guard let fileURL else { return draft }
        var durable = draft
        let folder = fileURL.deletingLastPathComponent().appendingPathComponent("attachments", isDirectory: true)
        for index in durable.attachments.indices {
            let attachment = durable.attachments[index]
            guard let source = URL(string: attachment.uri), source.isFileURL else { continue }
            if source.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL { continue }
            if let existing = attachmentCopies[attachment.uri], FileManager.default.fileExists(atPath: existing.path) {
                durable.attachments[index].uri = existing.absoluteString
                continue
            }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let target = folder.appendingPathComponent("\(UUID().uuidString)-\(source.lastPathComponent)")
                try FileManager.default.copyItem(at: source, to: target)
                try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: target.path)
                attachmentCopies[attachment.uri] = target
                durable.attachments[index].uri = target.absoluteString
            } catch {
                return nil
            }
        }
        return durable
    }

    /// Remove only old, unreferenced copies after a readable snapshot has
    /// been loaded. Never clean while protected or corrupted data is unreadable.
    private func cleanupUnreferencedAttachments() {
        guard let fileURL else { return }
        let folder = fileURL.deletingLastPathComponent().appendingPathComponent("attachments", isDirectory: true)
        let retained = Set((Array(drafts.values) + submissions.map(\.draft)).flatMap(\.attachments).compactMap { attachment in
            URL(string: attachment.uri)?.standardizedFileURL.path
        })
        let cutoff = Date().addingTimeInterval(-7 * 24 * 60 * 60)
        DispatchQueue.global(qos: .utility).async {
            guard let files = try? FileManager.default.contentsOfDirectory(at: folder,
                         includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]) else { return }
            for file in files where !retained.contains(file.standardizedFileURL.path) {
                guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey]),
                      values.isRegularFile == true, let modified = values.contentModificationDate,
                      modified.timeIntervalSince(cutoff) < 0 else { continue }
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// Ordinary draft edits coalesce in the background while async loading is
    /// on. Send reservations and their reconciliation below stay synchronous:
    /// their return value must mean the durable record exists.
    @discardableResult
    private func persistOrdinary() -> Bool {
        guard fileURL != nil else { return true }
        guard !unreadableSnapshot else { persistenceFailed = true; return false }
        guard asyncLoad, let writer else { return persist() }
        // Until the merge lands there is no complete in-memory snapshot;
        // writing it would erase drafts still only on disk. The mutation is
        // already tracked and the merge's one clean write persists it.
        guard isLoaded else { dirtyWhileLoading = true; return true }
        do {
            writer.enqueue(try snapshotData())
            return true
        } catch {
            persistenceFailed = true
            return false
        }
    }

    @discardableResult
    private func persist() -> Bool {
        guard let fileURL else { return true }
        guard !unreadableSnapshot else { persistenceFailed = true; return false }
        do {
            catchUpSnapshotBeforeCriticalWrite()
            let data = try snapshotData()
            let succeeded: Bool
            if asyncLoad, let writer {
                succeeded = writer.writeSync(data)
            } else {
                try Self.writeSnapshot(data, to: fileURL)
                succeeded = true
            }
            persistenceFailed = !succeeded
            return succeeded
        } catch {
            persistenceFailed = true
            return false
        }
    }

    private func snapshotData() throws -> Data {
        let snapshot = Snapshot(
            version: 1,
            drafts: order.compactMap { key in drafts[key].map { Entry(key: key, draft: $0) } },
            submissions: submissions,
            restoredPendingIDs: Array(restoredPendingIDs),
            pendingStockRestores: pendingStockRestores.isEmpty ? nil : pendingStockRestores,
            pendingStockRestoreAcks: pendingStockRestoreAcks.isEmpty ? nil : pendingStockRestoreAcks
        )
        return try JSONEncoder().encode(snapshot)
    }

    nonisolated private static func writeSnapshot(_ data: Data, to fileURL: URL) throws {
        var folder = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try folder.setResourceValues(resourceValues)
        try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Serial coalescing snapshot writes. A synchronous critical write joins
    /// the same queue, so a stale ordinary write can never land after it.
    private final class BackgroundSnapshotWriter: @unchecked Sendable {
        private let fileURL: URL
        private let queue = DispatchQueue(label: "laa.composer-drafts", qos: .utility)
        private let completion: @Sendable (Bool) -> Void
        private let lock = NSLock()
        private var pending: Data?
        private var running = false

        init(fileURL: URL, completion: @escaping @Sendable (Bool) -> Void) {
            self.fileURL = fileURL
            self.completion = completion
        }

        func enqueue(_ data: Data) {
            lock.lock()
            pending = data
            let start = !running
            running = true
            lock.unlock()
            guard start else { return }
            queue.async { [self] in drain() }
        }

        func writeSync(_ data: Data) -> Bool {
            lock.lock()
            // The critical snapshot includes every ordinary mutation before it,
            // so any still-queued older bytes are superseded by definition.
            pending = nil
            lock.unlock()
            var succeeded = false
            queue.sync {
                succeeded = (try? ComposerDraftStore.writeSnapshot(data, to: fileURL)) != nil
            }
            completion(succeeded)
            return succeeded
        }

        func flush() { queue.sync {} }

        private func drain() {
            while true {
                lock.lock()
                guard let data = pending else {
                    running = false
                    lock.unlock()
                    return
                }
                pending = nil
                lock.unlock()
                let succeeded = (try? ComposerDraftStore.writeSnapshot(data, to: fileURL)) != nil
                completion(succeeded)
            }
        }
    }

    private func touch(_ key: ComposerDraftKey) {
        order.removeAll { $0 == key }
        order.append(key)
    }

    private func evictIfNeeded() {
        while order.count > capacity {
            let oldest = order.removeFirst()
            drafts.removeValue(forKey: oldest)
            generations.removeValue(forKey: oldest)
        }
    }

    private func refreshGeneration(for key: ComposerDraftKey) {
        generations[key] = UUID()
    }
}
