#if LAA_BUILD
import Foundation
import Observation

/// An ambiguous delivery is reconciled by ID, not replaced by a new job.
@MainActor @Observable
final class LAAAtelierSession {
    var prompt = ""
    var kind = "image"
    var provider = "google-ultra"
    var aspect = "1:1"
    var stylePack: String?
    private(set) var busy = false
    private(set) var notice: String?
    private(set) var knownMissing = false
    private(set) var localRecords: [String: LAAStudioRecord] = [:]
    private(set) var firstSeen: [String: Date] = [:]
    private(set) var recordsRevision = 0
    private(set) var storageFailure = false
    private var clearNeeded = false
    private var scope: String?
    private var epoch = 0
    private var pending: LAAAtelierReceipt?
    private let store: LAAAtelierReceiptStore
    var pendingID: String? { pending?.request.id }
    var blocksStart: Bool { busy || storageFailure || pending != nil }
    var canDiscardUnreadable: Bool { storageFailure && pending == nil && !clearNeeded }

    init(store: LAAAtelierReceiptStore = .init()) { self.store = store }

    func connect(_ next: String?) {
        guard scope != next else { return }
        scope = next; epoch += 1
        prompt = ""; kind = "image"; provider = "google-ultra"; aspect = "1:1"; stylePack = nil
        localRecords = [:]; firstSeen = [:]; recordsRevision += 1
        busy = false; knownMissing = false; clearNeeded = false; storageFailure = false; pending = nil; notice = nil
        if next != nil { recoverStorage() }
    }

    func records(in snapshot: LAAStudioSnapshot) -> [LAAStudioRecord] {
        snapshot.requests.filter { $0.request.generate != nil && localRecords[$0.id] == nil } + localRecords.values
    }

    func observe(_ snapshot: LAAStudioSnapshot) {
        for record in snapshot.requests where record.request.generate != nil {
            if record.active || localRecords[record.id] != nil || pendingID == record.id { accept(record) }
        }
    }

    func chooseKind(_ kind: String, capability: LAAAtelierCapability) {
        self.kind = kind
        if !capability.stylePacks.contains(where: { $0.id == stylePack && $0.kinds.contains(kind) }) { stylePack = nil }
    }

    func generation(in capability: LAAAtelierCapability) -> LAAAtelierGenerate {
        let resolvedAspect = capability.aspects.contains(aspect) ? aspect : capability.aspects.first ?? aspect
        return .init(kind: kind, provider: provider, aspect: resolvedAspect, stylePack: stylePack)
    }

    func canSubmit(_ snapshot: LAAStudioSnapshot) -> Bool {
        guard let capability = snapshot.atelier, scope != nil, !blocksStart else { return false }
        let clean = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return !clean.isEmpty && clean.utf16.count <= 6000 && capability.permits(generation(in: capability))
    }

    func submit(_ snapshot: LAAStudioSnapshot, retry: LAAStudioRecord? = nil, bridge: LAABridgeSession) async {
        guard let capability = snapshot.atelier, scope != nil, !blocksStart, LAAStudioData.available(bridge) else { return }
        if let retry {
            guard retry.canRequestAgain, retry.revisionRoute(in: snapshot) == .atelier else { return }
        } else { guard canSubmit(snapshot) else { return } }
        let revision = bridge.revision, epoch = self.epoch
        busy = true; notice = nil
        defer { if epoch == self.epoch { busy = false } }
        do {
            let id = try await LAAStudioData.requestID(bridge)
            guard epoch == self.epoch, revision == bridge.revision, LAAStudioData.available(bridge) else { return }
            let request: LAAStudioRequest?
            if let retry { request = retry.atelierRevision(id: id, in: snapshot) }
            else { request = snapshot.atelierRequest(id: id, prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines), generate: generation(in: capability)) }
            guard let request else { return }
            let receipt = LAAAtelierReceipt(request: request, key: LAABridgeIdempotencyKey().value, body: try JSONEncoder().encode(request))
            guard persist(receipt) else { return }
            await deliver(receipt, bridge: bridge)
        } catch {
            if epoch == self.epoch, revision == bridge.revision { notice = LAAStudioData.message(error) }
        }
    }

    func reconcile(_ id: String, bridge: LAABridgeSession) async -> LAAStudioRecord? {
        guard scope != nil, LAAStudioData.available(bridge), !busy else { return nil }
        let revision = bridge.revision, epoch = self.epoch
        let checkedKey = pending?.key
        do {
            let record = try await LAAStudioData.record(id, bridge: bridge)
            guard record.id == id, record.request.generate != nil, !Task.isCancelled,
                  epoch == self.epoch, revision == bridge.revision, LAAStudioData.available(bridge) else { return nil }
            accept(record)
            return record
        } catch {
            guard !Task.isCancelled, epoch == self.epoch, revision == bridge.revision,
                  LAAStudioData.available(bridge), pendingID == id, pending?.key == checkedKey, !storageFailure else { return nil }
            if let failure = error as? LAABridgeHTTPError, failure.status == 404, failure.code == "studio_request_missing" {
                knownMissing = true
                notice = "The request was not received. Resend will keep the same request ID."
            } else {
                knownMissing = false
                notice = LAACopy.Studio.uncertain
            }
            return nil
        }
    }

    func resend(_ capability: LAAAtelierCapability, bridge: LAABridgeSession) async {
        guard !busy, !storageFailure, knownMissing, let pending, LAAStudioData.available(bridge),
              let generate = pending.request.generate, capability.permits(generate) else { return }
        let epoch = self.epoch
        busy = true; knownMissing = false; notice = nil
        defer { if epoch == self.epoch { busy = false } }
        // The previous HTTP key can still be reserved by Bridge. Write the new
        // key first; the encoded request and its durable request ID never change.
        let rotated = pending.rotatingHTTPKey()
        guard persist(rotated) else { return }
        await deliver(rotated, bridge: bridge)
    }

    func stop(_ record: LAAStudioRecord, bridge: LAABridgeSession) async {
        guard record.canStop, !busy, LAAStudioData.available(bridge) else { return }
        let revision = bridge.revision, epoch = self.epoch
        busy = true
        defer { if epoch == self.epoch { busy = false } }
        do {
            let action = LAAStudioAction(action: "stop", id: record.id)
            let updated = try await LAAStudioData.action(action, body: JSONEncoder().encode(action), key: .init(), bridge: bridge)
            if epoch == self.epoch, revision == bridge.revision, updated.id == record.id { accept(updated) }
        } catch {
            if epoch == self.epoch, revision == bridge.revision, !storageFailure { notice = LAAStudioData.message(error) }
        }
    }

    private func deliver(_ receipt: LAAAtelierReceipt, bridge: LAABridgeSession) async {
        let revision = bridge.revision, epoch = self.epoch
        let request = receipt.request
        do {
            guard let key = LAABridgeIdempotencyKey(restoring: receipt.key) else { throw LAABridgeError.invalidResponse }
            let record = try await LAAStudioData.submit(request, body: receipt.body, key: key, bridge: bridge)
            guard epoch == self.epoch, revision == bridge.revision, LAAStudioData.available(bridge) else { return }
            guard record.id == request.id, record.request == request else { throw LAABridgeError.invalidResponse }
            accept(record)
        } catch {
            guard epoch == self.epoch, revision == bridge.revision, LAAStudioData.available(bridge), pending?.key == receipt.key else { return }
            if let failure = error as? LAABridgeHTTPError, [400, 413, 422, 429].contains(failure.status) {
                if clearPending() { notice = LAAStudioData.message(error) }
            } else { notice = LAACopy.Studio.uncertain }
        }
    }

    private func accept(_ record: LAAStudioRecord) {
        if let previous = localRecords[record.id] {
            if !previous.active && !previous.awaitingAtelierRecovery && record.active { return }
            if let old = MessageTimestampFormatter.date(from: previous.updatedAt),
               let new = MessageTimestampFormatter.date(from: record.updatedAt), new < old { return }
            if previous.bootId == record.bootId, let old = previous.report?.sequence,
               let new = record.report?.sequence, new < old { return }
        }
        if firstSeen[record.id] == nil { firstSeen[record.id] = MessageTimestampFormatter.date(from: record.updatedAt) ?? .now }
        if localRecords[record.id]?.updatedAt != record.updatedAt || localRecords[record.id]?.status != record.status ||
            localRecords[record.id]?.report?.sequence != record.report?.sequence {
            localRecords[record.id] = record
            recordsRevision += 1
        }
        if let pending, pending.request == record.request, !clearNeeded {
            if clearPending(), prompt.trimmingCharacters(in: .whitespacesAndNewlines) == record.request.prompt { prompt = "" }
        }
    }

    func recoverStorage(discardAfterCheckingMac: Bool = false) {
        guard let scope, !busy else { return }
        if clearNeeded || (discardAfterCheckingMac && canDiscardUnreadable) { _ = clearPending(); return }
        knownMissing = false
        #if DEBUG
        if LAAStudioData.fixture != nil { return }
        #endif
        switch store.load(scope: scope) {
        case .missing: pending = nil; storageFailure = false; notice = nil
        case .loaded(let receipt): pending = receipt; storageFailure = false; notice = LAACopy.Studio.uncertain
        case .unreadable: failStorage()
        }
    }

    private func persist(_ receipt: LAAAtelierReceipt) -> Bool {
        guard let scope else { return false }
        #if DEBUG
        if LAAStudioData.fixture != nil { pending = receipt; return true }
        #endif
        guard store.save(receipt, scope: scope) else { failStorage(); return false }
        pending = receipt
        return true
    }

    private func clearPending() -> Bool {
        guard let scope else { return false }
        #if DEBUG
        let cleared = LAAStudioData.fixture != nil || store.clear(scope: scope)
        #else
        let cleared = store.clear(scope: scope)
        #endif
        knownMissing = false
        guard cleared else { clearNeeded = true; failStorage(); return false }
        pending = nil; clearNeeded = false; storageFailure = false; notice = nil
        return true
    }

    private func failStorage() {
        storageFailure = true
        notice = "The Atelier submission receipt could not be read or updated. Check Astrantia on the Mac before starting another request."
    }
}
#endif
