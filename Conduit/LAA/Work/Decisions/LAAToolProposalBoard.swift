#if LAA_BUILD
import Foundation
import SwiftUI

/// Work › Decisions › Proposals board state (SPEC §4.2.3).
/// Zero notifications; sub-tab badge count is the owner's quiet notice.
@MainActor final class LAAToolProposalBoard: ObservableObject {
    enum Phase: Equatable { case idle, loaded, unsupported, failed(String) }

    @Published private(set) var items: [LAAToolProposal] = []
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var loading = false
    @Published private(set) var readIsStale = false
    @Published var failure: String?
    @Published private(set) var sendingIDs = Set<String>()
    @Published var linkedID: String?

    private var loadedAt: Date?
    private var loadsStarted = 0
    private var dismissedHere = Set<String>()
    private var writeRevision = 0
    private var visibleLoadCount = 0

    var openCount: Int {
        phase == .loaded ? items.filter(\.isOpen).count : 0
    }

    func items(matching filter: LAAToolProposalFilter) -> [LAAToolProposal] {
        items.filter { filter.matches($0) }
    }

    func reset() {
        items = []
        phase = .idle
        loadedAt = nil
        dismissedHere = []
        failure = nil
        readIsStale = false
    }

    func refreshIfStale(_ bridge: LAABridgeSession, quiet: Bool = false) async {
        if let loadedAt, Date().timeIntervalSince(loadedAt) < 5, phase == .loaded { return }
        await load(bridge, quiet: quiet)
    }

    func load(_ bridge: LAABridgeSession, quiet: Bool = false) async {
        guard bridge.status == .paired else {
            if !items.isEmpty { items = [] }
            if phase != .idle { phase = .idle }
            if readIsStale { readIsStale = false }
            return
        }
        let showLoading = LAADecisionDesktopSelection.showsVisibleLoading(
            isLoaded: phase == .loaded,
            hasItems: !items.isEmpty,
            quiet: quiet
        )
        if showLoading {
            visibleLoadCount += 1
            if !loading { loading = true }
        }
        defer {
            if showLoading {
                visibleLoadCount = max(0, visibleLoadCount - 1)
                if visibleLoadCount == 0 && loading { loading = false }
            }
        }
        loadsStarted += 1
        let start = loadsStarted
        let revision = writeRevision
        do {
            let page: LAAToolProposalPage = try await bridge.read("/v1/tool-proposals")
            guard start == loadsStarted, revision == writeRevision else { return }
            apply(page.items)
            loadedAt = Date()
            if readIsStale { readIsStale = false }
        } catch is CancellationError {
        } catch let error as LAABridgeHTTPError {
            guard start == loadsStarted, revision == writeRevision, !Task.isCancelled else { return }
            if error.status == 404 {
                if !items.isEmpty { items = [] }
                if phase != .unsupported { phase = .unsupported }
            } else {
                let nextPhase: Phase = .failed(LAAToolProposalCopy.actionError(error))
                if phase != nextPhase { phase = nextPhase }
            }
        } catch let error as LAABridgeError {
            guard start == loadsStarted, revision == writeRevision, !Task.isCancelled else { return }
            let stale = error.isConnectionInterrupted
            if readIsStale != stale { readIsStale = stale }
            if case .other(status: 404, code: _) = error {
                if !items.isEmpty { items = [] }
                if phase != .unsupported { phase = .unsupported }
            } else {
                let nextPhase: Phase = .failed(error.japaneseText)
                if phase != nextPhase { phase = nextPhase }
            }
        } catch {
            guard start == loadsStarted, revision == writeRevision, !Task.isCancelled else { return }
            if readIsStale { readIsStale = false }
            let nextPhase: Phase = .failed(LAABridgeError.invalidResponse.japaneseText)
            if phase != nextPhase { phase = nextPhase }
        }
    }

    private func apply(_ fresh: [LAAToolProposal]) {
        let next = Self.visible(fresh, dismissedHere: dismissedHere)
        if next != items { items = next }
        if phase != .loaded { phase = .loaded }
    }

    static func visible(_ items: [LAAToolProposal], dismissedHere: Set<String>) -> [LAAToolProposal] {
        LAAToolProposalOrder.sorted(items.filter { $0.listed && !dismissedHere.contains($0.id) })
    }

    @discardableResult
    func adopt(_ item: LAAToolProposal, purchaseApproved: Bool, bridge: LAABridgeSession) async -> Bool {
        guard item.isActionable, LAAToolProposal.validID(item.id), sendingIDs.insert(item.id).inserted else { return false }
        defer { sendingIDs.remove(item.id) }
        failure = nil
        writeRevision += 1
        do {
            let body = try LAAToolProposal.adoptRequestBody(for: item, purchaseApproved: purchaseApproved)
            let result: LAAToolProposalResult = try await LAAWorkHTTP.write(
                bridge,
                path: "/v1/tool-proposals/\(item.id)/adopt",
                body: body,
                key: LAABridgeIdempotencyKey()
            )
            replace(result.proposal)
            return true
        } catch let error as LAABridgeHTTPError where error.status == 409 && error.code == "proposal_cost_mismatch" {
            await load(bridge)
            failure = LAAToolProposalCopy.costMismatchReloaded
            return false
        } catch {
            failure = LAAToolProposalCopy.actionError(error)
            return false
        }
    }

    @discardableResult
    func deferProposal(_ item: LAAToolProposal, until: String?, bridge: LAABridgeSession) async -> Bool {
        guard item.isActionable, LAAToolProposal.validID(item.id), sendingIDs.insert(item.id).inserted else { return false }
        defer { sendingIDs.remove(item.id) }
        failure = nil
        writeRevision += 1
        do {
            var dict: [String: Any] = [:]
            if let until, !until.isEmpty { dict["until"] = until }
            let body = try JSONSerialization.data(withJSONObject: dict)
            let result: LAAToolProposalResult = try await LAAWorkHTTP.write(
                bridge,
                path: "/v1/tool-proposals/\(item.id)/defer",
                body: body,
                key: LAABridgeIdempotencyKey()
            )
            replace(result.proposal)
            return true
        } catch {
            failure = LAAToolProposalCopy.actionError(error)
            return false
        }
    }

    /// Optimistically removes the row and restores it in order if Bridge refuses.
    @discardableResult
    func dismiss(_ item: LAAToolProposal, bridge: LAABridgeSession) async -> Bool {
        guard item.isActionable, LAAToolProposal.validID(item.id), sendingIDs.insert(item.id).inserted else { return false }
        defer { sendingIDs.remove(item.id) }
        failure = nil
        writeRevision += 1
        let snapshot = items
        dismissedHere.insert(item.id)
        items.removeAll { $0.id == item.id }
        do {
            let _: LAAToolProposalResult = try await LAAWorkHTTP.write(
                bridge,
                path: "/v1/tool-proposals/\(item.id)/dismiss",
                body: Data("{}".utf8),
                key: LAABridgeIdempotencyKey()
            )
            return true
        } catch {
            dismissedHere.remove(item.id)
            items = Self.restored(snapshot, current: items, id: item.id)
            failure = LAAToolProposalCopy.actionError(error)
            return false
        }
    }

    static func restored(_ before: [LAAToolProposal], current: [LAAToolProposal], id: String) -> [LAAToolProposal] {
        guard let row = before.first(where: { $0.id == id }), !current.contains(where: { $0.id == id }) else { return current }
        return LAAToolProposalOrder.sorted(current + [row])
    }

    private func replace(_ record: LAAToolProposal) {
        if !record.listed {
            items.removeAll { $0.id == record.id }
            return
        }
        if let index = items.firstIndex(where: { $0.id == record.id }) {
            items[index] = record
        } else {
            items = LAAToolProposalOrder.sorted(items + [record])
        }
    }

    #if DEBUG
    func setForTesting(_ items: [LAAToolProposal], phase: Phase = .loaded) {
        self.items = Self.visible(items, dismissedHere: dismissedHere)
        self.phase = phase
    }

    func dismissLocallyForTesting(_ id: String) -> [LAAToolProposal] {
        let snapshot = items
        dismissedHere.insert(id)
        items.removeAll { $0.id == id }
        return snapshot
    }

    func refuseDismissForTesting(_ id: String, snapshot: [LAAToolProposal]) {
        dismissedHere.remove(id)
        items = Self.restored(snapshot, current: items, id: id)
    }
    #endif
}
#endif
