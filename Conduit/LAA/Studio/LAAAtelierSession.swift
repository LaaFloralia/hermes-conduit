#if LAA_BUILD
import Foundation
import Observation

/// An ambiguous delivery is reconciled by ID, not replaced by a new job.
@MainActor @Observable
final class LAAAtelierSession {
    var prompt = ""
    var kind = "image"
    private(set) var provider = "google-ultra"
    private(set) var engineWasChosen = false
    private var choicesByKind: [String: EngineChoice] = [:]
    private struct EngineChoice { let id: String; let model: String? }
    var aspect: String?
    var stylePack: String?
    var model: String?
    var sourceAssetID: String?
    var target: String?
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
        prompt = ""; kind = "image"; provider = "google-ultra"; aspect = nil; stylePack = nil
        model = nil; sourceAssetID = nil; target = nil
        choicesByKind = [:]; engineWasChosen = false
        localRecords = [:]; firstSeen = [:]; recordsRevision += 1
        busy = false; knownMissing = false; clearNeeded = false; storageFailure = false; pending = nil; notice = nil
        if next != nil { recoverStorage() }
    }

    func records(in snapshot: LAAStudioSnapshot) -> [LAAStudioRecord] {
        snapshot.requests.filter { $0.request.fromAtelier && localRecords[$0.id] == nil } + localRecords.values
    }

    func observe(_ snapshot: LAAStudioSnapshot) {
        for record in snapshot.requests where record.request.fromAtelier {
            if record.active || localRecords[record.id] != nil || pendingID == record.id { accept(record) }
        }
    }

    func selectedMedia(in capability: LAAAtelierCapability) -> LAAAtelierCapability.Media? {
        capability.mediaOptions.first { $0.kind == kind }
    }

    func updateCapability(_ capability: LAAAtelierCapability) {
        if !engineWasChosen {
            if let media = selectedMedia(in: capability) {
                let current = media.engines.first { $0.id == provider }
                let hasReady = media.engines.contains { $0.readiness == "ready" }
                if current == nil
                    || (current?.selectable != true)
                    || (current?.readiness != "ready" && hasReady) {
                    selectDefault(in: media.engines)
                }
            } else if let first = capability.mediaOptions.first {
                chooseKind(first.kind, capability: capability)
            }
        }
        if let aspect, !capability.aspects.contains(aspect) { self.aspect = nil }
    }

    func chooseKind(_ kind: String, capability: LAAAtelierCapability) {
        self.kind = kind
        if !capability.stylePacks.contains(where: { $0.id == stylePack && $0.kinds.contains(kind) }) { stylePack = nil }
        if let choice = choicesByKind[kind] {
            provider = choice.id; model = choice.model; engineWasChosen = true
        } else { selectDefault(in: selectedMedia(in: capability)?.engines ?? []) }
    }

    private func selectDefault(in engines: [LAAAtelierCapability.Engine]) {
        engineWasChosen = false; model = nil
        if kind == "upscale" { provider = ""; return }
        if let readyGoogle = engines.first(where: { $0.id == "google-ultra" && $0.readiness == "ready" }) {
            provider = readyGoogle.id
        } else if let ready = engines.first(where: { $0.readiness == "ready" }) {
            provider = ready.id
        } else if let selectableGoogle = engines.first(where: { $0.id == "google-ultra" && $0.selectable }) {
            provider = selectableGoogle.id
        } else {
            provider = engines.first(where: \.selectable)?.id ?? engines.first?.id ?? ""
        }
    }

    func chooseEngine(_ id: String, model: String? = nil) {
        choicesByKind[kind] = .init(id: id, model: model)
        provider = id; self.model = model; engineWasChosen = true
    }

    func generation(in capability: LAAAtelierCapability) -> LAAAtelierGenerate {
        let visual = kind == "image" || kind == "video"
        // Pre-addendum executors require a ratio on the wire. Use their old
        // documented default only for those snapshots; current engines receive Auto as omission.
        let wireAspect = visual ? aspect ?? (capability.media == nil ? capability.aspects.first : nil) : nil
        return .init(kind: kind, provider: provider, aspect: wireAspect, stylePack: visual ? stylePack : nil,
                     model: visual ? model : nil, sourceAssetId: kind == "upscale" ? sourceAssetID : nil,
                     target: kind == "upscale" ? target : nil)
    }

    func canSubmit(_ snapshot: LAAStudioSnapshot) -> Bool {
        guard let capability = snapshot.atelier, scope != nil, !blocksStart, !snapshot.atelierChecksAreCached else { return false }
        let clean = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.utf16.count <= 6000 else { return false }
        if kind != "upscale", clean.isEmpty { return false }
        if let media = selectedMedia(in: capability), media.lane == "studio" {
            return media.engines.contains { $0.id == provider && $0.selectable }
        }
        return snapshot.permitsAtelier(generation(in: capability))
    }

    func submit(_ snapshot: LAAStudioSnapshot, retry: LAAStudioRecord? = nil, bridge: LAABridgeSession) async {
        guard let capability = snapshot.atelier, scope != nil, !blocksStart,
              !snapshot.atelierChecksAreCached, LAAStudioData.available(bridge) else { return }
        if let retry {
            guard retry.canRequestAgain, retry.revisionRoute(in: snapshot) == .atelier else { return }
        } else { guard canSubmit(snapshot) else { return } }
        let revision = bridge.revision, epoch = self.epoch
        let clean = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let media = selectedMedia(in: capability)
        let generate = generation(in: capability)
        busy = true; notice = nil
        defer { if epoch == self.epoch { busy = false } }
        do {
            let id = try await LAAStudioData.requestID(bridge)
            guard epoch == self.epoch, revision == bridge.revision, LAAStudioData.available(bridge) else { return }
            let request: LAAStudioRequest?
            if let retry { request = retry.atelierRevision(id: id, in: snapshot) }
            else if let media, media.lane == "studio" { request = snapshot.atelierCreation(id: id, prompt: clean, kind: media.kind) }
            else { request = snapshot.atelierRequest(id: id, prompt: clean.isEmpty && generate.kind == "upscale" ? "Upscale the selected work." : clean, generate: generate) }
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
            guard record.id == id, record.request.fromAtelier, !Task.isCancelled,
                  epoch == self.epoch, revision == bridge.revision, LAAStudioData.available(bridge) else { return nil }
            accept(record)
            return record
        } catch {
            guard !Task.isCancelled, epoch == self.epoch, revision == bridge.revision,
                  LAAStudioData.available(bridge), pendingID == id, pending?.key == checkedKey, !storageFailure else { return nil }
            if let failure = error as? LAABridgeHTTPError, failure.status == 404, failure.code == "studio_request_missing" {
                knownMissing = true
                notice = "依頼が届いていません。再送すると同じ依頼IDで送信します。"
            } else {
                knownMissing = false
                notice = LAACopy.Studio.uncertain
            }
            return nil
        }
    }

    func resend(_ snapshot: LAAStudioSnapshot, bridge: LAABridgeSession) async {
        guard !busy, !storageFailure, knownMissing, let pending, LAAStudioData.available(bridge) else { return }
        if let generate = pending.request.generate {
            guard snapshot.permitsAtelier(generate),
                  generate.kind != "upscale" || snapshot.atelier?.projectId == pending.request.projectId else { return }
        } else {
            guard snapshot.atelier?.mediaOptions.contains(where: {
                $0.kind == pending.request.create?.intent && $0.lane == "studio" && $0.engines.contains(where: \.selectable)
            }) == true else { return }
        }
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
            let clean = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            let template = record.request.create?.intent.flatMap(LAAAtelierCapability.Media.template(for:))
            let sentPrompt = template.map { "\($0)\n\n\(clean)" } ?? clean
            if clearPending(), sentPrompt == record.request.prompt { prompt = "" }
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
        notice = "Atelierの送信控えを読み書きできませんでした。次の依頼を始める前にMacのAstrantiaを確認してください。"
    }
}
#endif
