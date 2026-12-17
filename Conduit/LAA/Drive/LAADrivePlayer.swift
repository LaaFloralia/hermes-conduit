#if LAA_BUILD
import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

/// Dedicated serial-queue `AVAssetResourceLoaderDelegate` so AVFoundation byte-range
/// callbacks, chunk delivery (`dataRequest.respond`), and seek cancellation never touch
/// the main thread. All `AVAssetResourceLoadingRequest` mutations stay strictly confined
/// to `queue`, guaranteeing at-most-once terminal completion and zero respond-after-cancel.
private final class LAADriveResourceLoaderBridge: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    struct DataRequestSnapshot: Sendable {
        let requestedOffset: Int64
        let requestedLength: Int
        let requestsAllDataToEndOfResource: Bool
    }

    struct RequestSnapshot: Sendable {
        let hasContentInformationRequest: Bool
        let dataRequest: DataRequestSnapshot?
    }

    final class Handle: @unchecked Sendable {
        private let id: ObjectIdentifier
        private let request: AVAssetResourceLoadingRequest
        private weak var bridge: LAADriveResourceLoaderBridge?

        init(id: ObjectIdentifier, request: AVAssetResourceLoadingRequest, bridge: LAADriveResourceLoaderBridge) {
            self.id = id
            self.request = request
            self.bridge = bridge
        }

        func setContentInfo(contentType: String, contentLength: Int64) {
            guard let bridge else { return }
            let id = self.id
            let request = self.request
            bridge.queue.async {
                guard bridge.activeIDs.contains(id), !request.isCancelled,
                      let info = request.contentInformationRequest else { return }
                info.contentType = contentType
                info.contentLength = contentLength
                info.isByteRangeAccessSupported = true
            }
        }

        func respond(_ data: Data) {
            guard !data.isEmpty, let bridge else { return }
            let id = self.id
            let request = self.request
            bridge.queue.async {
                guard bridge.activeIDs.contains(id), !request.isCancelled,
                      let dataRequest = request.dataRequest else { return }
                dataRequest.respond(with: data)
            }
        }

        func isCancelledOnLoaderQueue() async -> Bool {
            guard let bridge else { return true }
            let id = self.id
            let request = self.request
            return await withCheckedContinuation { continuation in
                bridge.queue.async {
                    continuation.resume(returning: !bridge.activeIDs.contains(id) || request.isCancelled)
                }
            }
        }

        func finish() {
            guard let bridge else { return }
            let id = self.id
            let request = self.request
            bridge.queue.async {
                guard bridge.activeIDs.remove(id) != nil else { return }
                bridge.tasks.removeValue(forKey: id)
                if !request.isCancelled {
                    request.finishLoading()
                }
            }
        }

        func finish(with error: Error) {
            guard let bridge else { return }
            let id = self.id
            let request = self.request
            bridge.queue.async {
                guard bridge.activeIDs.remove(id) != nil else { return }
                bridge.tasks.removeValue(forKey: id)
                if !request.isCancelled {
                    request.finishLoading(with: error)
                }
            }
        }
    }

    let queue = DispatchQueue(label: "com.laa.drive.resource-loader", qos: .userInitiated)
    private let handler: @Sendable (RequestSnapshot, Handle) async throws -> Void
    private let onError: @Sendable (Error) -> Void
    // Strictly confined to `queue`.
    fileprivate var activeIDs: Set<ObjectIdentifier> = []
    fileprivate var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(
        handler: @escaping @Sendable (RequestSnapshot, Handle) async throws -> Void,
        onError: @escaping @Sendable (Error) -> Void
    ) {
        self.handler = handler
        self.onError = onError
        super.init()
    }

    func cancelAll() {
        queue.async { [weak self] in
            guard let self else { return }
            let running = Array(self.tasks.values)
            self.tasks.removeAll()
            self.activeIDs.removeAll()
            for task in running { task.cancel() }
        }
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
    ) -> Bool {
        let id = ObjectIdentifier(request)
        let snapshot = RequestSnapshot(
            hasContentInformationRequest: request.contentInformationRequest != nil,
            dataRequest: request.dataRequest.map { dataReq in
                let start = max(dataReq.requestedOffset, dataReq.currentOffset)
                let remainingLength: Int
                if dataReq.requestsAllDataToEndOfResource {
                    remainingLength = dataReq.requestedLength
                } else {
                    let (originalEnd, overflow) = dataReq.requestedOffset.addingReportingOverflow(Int64(max(0, dataReq.requestedLength)))
                    if overflow {
                        remainingLength = max(0, dataReq.requestedLength)
                    } else {
                        remainingLength = Int(min(Int64(Int.max), max(Int64(0), originalEnd - start)))
                    }
                }
                return DataRequestSnapshot(
                    requestedOffset: start,
                    requestedLength: remainingLength,
                    requestsAllDataToEndOfResource: dataReq.requestsAllDataToEndOfResource
                )
            }
        )
        activeIDs.insert(id)
        let handle = Handle(id: id, request: request, bridge: self)
        let handler = self.handler
        let onError = self.onError
        tasks[id] = Task(priority: .userInitiated) {
            do {
                try await handler(snapshot, handle)
                try Task.checkCancellation()
                handle.finish()
            } catch is CancellationError {
                handle.finish()
            } catch let urlError as URLError where urlError.code == .cancelled {
                handle.finish()
            } catch {
                onError(error)
                handle.finish(with: error)
            }
        }
        return true
    }

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        didCancel request: AVAssetResourceLoadingRequest
    ) {
        let id = ObjectIdentifier(request)
        activeIDs.remove(id)
        tasks.removeValue(forKey: id)?.cancel()
    }
}

/// Off-main-thread streaming engine shared by `LAADrivePlayer` and its serial resource loader.
/// Manages grant fetching, head + non-faststart MP4 tail `moov` prefetch deduplication,
/// time-decayed direct-stream circuit breaking, and Bridge fallback range streaming.
private final class LAADriveStreamEngine: @unchecked Sendable {
    private let item: LAADriveItem
    private let account: LAADriveAccountID
    private let bridge: LAABridgeSession
    private let studioPath: String?
    private let sessionCacheNonce = UUID().uuidString

    private let lock = NSLock()
    private var resolvedVersion: String?
    private var directGrant: LAADriveStreamGrant?
    private var directGrantRevision: Int?
    private var directGrantExpiry = Date.distantPast
    private var directPermanentRefusal = false
    private var directBlockedUntil: Date?
    private var directFailures = 0

    private var headPrefetchTask: Task<Void, Never>?
    private var headPrefetchActive = false
    private var headPrefetchEnd: Int64 = LAADriveDirectStream.initialWarmupBytes
    private var headPrefetchGeneration: UInt64 = 0
    private var headWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    private var tailPrefetchTask: Task<Void, Never>?
    private var tailPrefetchActive = false
    private var tailPrefetchRange: Range<Int64>?
    private var tailPrefetchGeneration: UInt64 = 0
    private var tailWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    private var continuationPrefetchTask: Task<Void, Never>?
    private var continuationPrefetchActive = false
    private var continuationPrefetchRange: Range<Int64>?
    private var continuationPrefetchGeneration: UInt64 = 0
    private var continuationWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    private var demandGeneration: UInt64 = 0
    private var lastSequentialEnd: Int64?
    private var closed = false

    init(item: LAADriveItem, account: LAADriveAccountID, bridge: LAABridgeSession, studioPath: String?) {
        self.item = item
        self.account = account
        self.bridge = bridge
        self.studioPath = studioPath
        self.resolvedVersion = item.version.flatMap { LAADrivePaths.validVersion($0) ? $0 : nil }
    }

    private func byteCacheKey(version: String?) -> LAADriveByteRangeCache.Key {
        LAADriveByteRangeCache.Key(account: account, id: item.id, version: version ?? "session:\(sessionCacheNonce)")
    }

    func cancelWarmup(closing: Bool = true) {
        let (headTask, headConts, tailTask, tailConts, contTask, contWaiters): (
            Task<Void, Never>?, [CheckedContinuation<Void, Never>],
            Task<Void, Never>?, [CheckedContinuation<Void, Never>],
            Task<Void, Never>?, [CheckedContinuation<Void, Never>]
        ) = lock.withLock {
            if closing { closed = true }
            demandGeneration &+= 1
            lastSequentialEnd = nil
            headPrefetchGeneration &+= 1
            headPrefetchActive = false
            let ht = headPrefetchTask
            headPrefetchTask = nil
            let hc = Array(headWaiters.values)
            headWaiters.removeAll()

            tailPrefetchGeneration &+= 1
            tailPrefetchActive = false
            tailPrefetchRange = nil
            let tt = tailPrefetchTask
            tailPrefetchTask = nil
            let tc = Array(tailWaiters.values)
            tailWaiters.removeAll()

            continuationPrefetchGeneration &+= 1
            continuationPrefetchActive = false
            continuationPrefetchRange = nil
            let ct = continuationPrefetchTask
            continuationPrefetchTask = nil
            let cw = Array(continuationWaiters.values)
            continuationWaiters.removeAll()
            return (ht, hc, tt, tc, ct, cw)
        }
        headTask?.cancel()
        tailTask?.cancel()
        contTask?.cancel()
        for cont in headConts { cont.resume() }
        for cont in tailConts { cont.resume() }
        for cont in contWaiters { cont.resume() }
    }

    /// Signals an explicit seek or scrub so stale continuation prefetch is aborted
    /// and any cancelled in-flight read does not launch speculative continuation traffic.
    func noteSeek() {
        let (contTask, contWaiters): (Task<Void, Never>?, [CheckedContinuation<Void, Never>]) = lock.withLock {
            demandGeneration &+= 1
            lastSequentialEnd = nil
            continuationPrefetchGeneration &+= 1
            continuationPrefetchActive = false
            continuationPrefetchRange = nil
            let ct = continuationPrefetchTask
            continuationPrefetchTask = nil
            let cw = Array(continuationWaiters.values)
            continuationWaiters.removeAll()
            return (ct, cw)
        }
        contTask?.cancel()
        for cont in contWaiters { cont.resume() }
    }

    /// Resets sticky refusal/circuit-breaker latches and stale cached grant on explicit Retry.
    func resetForRetry(bridgeRevision: Int) {
        cancelWarmup(closing: false)
        let cacheKey = LAADriveStreamGrantCache.Key(revision: bridgeRevision, account: account, id: item.id)
        LAADriveStreamGrantCache.shared.invalidate(cacheKey)
        lock.withLock {
            closed = false
            directPermanentRefusal = false
            directBlockedUntil = nil
            directFailures = 0
            directGrant = nil
            directGrantRevision = nil
            directGrantExpiry = Date.distantPast
        }
    }

    func startDirectWarmup() {
        guard studioPath == nil else { return }
        let (oldHead, gen): (Task<Void, Never>?, UInt64) = lock.withLock {
            closed = false
            let old = headPrefetchTask
            headPrefetchGeneration &+= 1
            headPrefetchActive = true
            headPrefetchEnd = LAADriveDirectStream.initialWarmupBytes
            return (old, headPrefetchGeneration)
        }
        oldHead?.cancel()
        let task = Task(priority: .userInitiated) { [weak self] in
            defer { self?.finishHeadPrefetch(generation: gen) }
            guard let self, let grant = try? await self.directPlaybackGrant(), !Task.isCancelled else { return }
            let version = grant.version ?? self.lock.withLock { self.resolvedVersion }
            let key = self.byteCacheKey(version: version)
            let headEnd = min(grant.size, LAADriveDirectStream.initialWarmupBytes)
            guard headEnd > 0 else { return }
            self.lock.withLock {
                if self.headPrefetchGeneration == gen { self.headPrefetchEnd = headEnd }
            }

            guard let missingStart = LAADriveByteRangeCache.shared.firstMissingOffset(key: key, in: 0..<headEnd) else {
                if let cachedHead = LAADriveByteRangeCache.shared.read(key: key, offset: 0, maxLength: Int(min(headEnd, 64 * 1024))) {
                    self.maybeStartTailMoovPrefetch(headData: cachedHead, grant: grant, cacheKey: key)
                }
                return
            }

            var headSample = missingStart > 0
                ? (LAADriveByteRangeCache.shared.read(key: key, offset: 0, maxLength: Int(min(missingStart, 64 * 1024))) ?? Data())
                : Data()
            if headSample.count < min(Int(headEnd), 64 * 1024) {
                headSample.reserveCapacity(min(Int(headEnd), 64 * 1024))
            }
            var inspectedTail = false
            if headSample.count >= 32 {
                let layout = LAAMP4BoxScanner.inspect(headData: headSample, fileSize: grant.size)
                if layout != .unknown {
                    inspectedTail = true
                    self.maybeStartTailMoovPrefetch(layout: layout, grant: grant, cacheKey: key)
                }
            }
            // Warm missing portion of `0..<4 MiB` with a single progressive request
            // (zero second-slot contention) and a single cache writer.
            try? await LAADriveDirectStream.stream(
                grant: grant,
                from: missingStart,
                to: headEnd,
                onSegmentChunk: { [weak self] segStart, segChunk in
                    LAADriveByteRangeCache.shared.store(key: key, start: segStart, data: segChunk, fileSize: grant.size)
                    self?.notifyHeadProgress()
                }
            ) { [weak self] chunk in
                guard let self else { return }
                if !inspectedTail, missingStart == 0 || headSample.count < 64 * 1024 {
                    let room = (64 * 1024) - headSample.count
                    if room > 0 { headSample.append(chunk.prefix(room)) }
                    if headSample.count >= 32 {
                        let layout = LAAMP4BoxScanner.inspect(headData: headSample, fileSize: grant.size)
                        if layout != .unknown {
                            inspectedTail = true
                            self.maybeStartTailMoovPrefetch(layout: layout, grant: grant, cacheKey: key)
                        }
                    }
                }
            }
            if !inspectedTail, !headSample.isEmpty, !Task.isCancelled {
                self.maybeStartTailMoovPrefetch(headData: headSample, grant: grant, cacheKey: key)
            }
        }
        lock.withLock {
            if headPrefetchGeneration == gen { headPrefetchTask = task } else { task.cancel() }
        }
    }

    private func maybeStartTailMoovPrefetch(headData: Data, grant: LAADriveStreamGrant, cacheKey: LAADriveByteRangeCache.Key) {
        let layout = LAAMP4BoxScanner.inspect(headData: headData, fileSize: grant.size)
        maybeStartTailMoovPrefetch(layout: layout, grant: grant, cacheKey: cacheKey)
    }

    private func maybeStartTailMoovPrefetch(layout: LAAMP4Layout, grant: LAADriveStreamGrant, cacheKey: LAADriveByteRangeCache.Key) {
        guard case .tailMoov(let moovOffset, let moovLength) = layout, moovLength > 0 else { return }
        // AVFoundation aligns tail reads down to 4 KiB/8 KiB boundaries before `moov`
        // (e.g. requesting 8,323,072 when `moov` starts at 8,330,009). Aligning down
        // to at least 64 KiB before EOF turns the tail probe into a 0 ms cache hit.
        let alignedStart = max(0, min(moovOffset, grant.size - 64 * 1024) & ~Int64(4095))
        let tailEnd = min(grant.size, max(moovOffset + moovLength, alignedStart + LAADriveDirectStream.probeWindowBytes))
        guard alignedStart < tailEnd else { return }
        if LAADriveByteRangeCache.shared.read(key: cacheKey, offset: alignedStart, maxLength: 1) != nil { return }

        let (oldTail, gen): (Task<Void, Never>?, UInt64) = lock.withLock {
            guard !closed else { return (nil, 0) }
            let old = tailPrefetchTask
            tailPrefetchGeneration &+= 1
            tailPrefetchActive = true
            tailPrefetchRange = alignedStart..<tailEnd
            return (old, tailPrefetchGeneration)
        }
        oldTail?.cancel()
        guard gen != 0 else { return }
        let task = Task(priority: .userInitiated) { [weak self] in
            defer { self?.finishTailPrefetch(generation: gen) }
            guard let self, !Task.isCancelled else { return }
            try? await LAADriveDirectStream.stream(
                grant: grant,
                from: alignedStart,
                to: tailEnd,
                onSegmentChunk: { [weak self] segStart, segChunk in
                    LAADriveByteRangeCache.shared.store(key: cacheKey, start: segStart, data: segChunk, fileSize: grant.size)
                    self?.notifyTailProgress()
                }
            ) { _ in }
        }
        lock.withLock {
            if !closed && tailPrefetchGeneration == gen { tailPrefetchTask = task } else { task.cancel() }
        }
    }

    /// Keeps a bounded 4 MiB continuation window warming when AVFoundation cancels a
    /// `toEnd` request after filling its forward buffer, eliminating the ~1s Google
    /// Drive TTFB stall when AVFoundation opens its next sequential read.
    private func startContinuationPrefetch(
        from startOffset: Int64,
        grant: LAADriveStreamGrant,
        cacheKey: LAADriveByteRangeCache.Key,
        expectedDemandGeneration: UInt64
    ) {
        let prefetchEnd = min(grant.size, startOffset + LAADriveDirectStream.continuationReadAheadBytes)
        guard startOffset > 0, startOffset < prefetchEnd else { return }
        if LAADriveByteRangeCache.shared.read(key: cacheKey, offset: startOffset, maxLength: 64 * 1024) != nil { return }
        let (shouldStart, oldTask, gen): (Bool, Task<Void, Never>?, UInt64) = lock.withLock {
            guard !closed, demandGeneration == expectedDemandGeneration else { return (false, nil, 0) }
            if continuationPrefetchActive, let existing = continuationPrefetchRange,
               startOffset >= existing.lowerBound && startOffset < existing.upperBound {
                return (false, nil, 0)
            }
            let old = continuationPrefetchTask
            continuationPrefetchGeneration &+= 1
            continuationPrefetchActive = true
            continuationPrefetchRange = startOffset..<prefetchEnd
            return (true, old, continuationPrefetchGeneration)
        }
        guard shouldStart else { return }
        oldTask?.cancel()
        let task = Task(priority: .utility) { [weak self] in
            defer { self?.finishContinuationPrefetch(generation: gen) }
            guard let self, !Task.isCancelled else { return }
            try? await LAADriveDirectStream.stream(
                grant: grant,
                from: startOffset,
                to: prefetchEnd,
                onSegmentChunk: { [weak self] segStart, segChunk in
                    LAADriveByteRangeCache.shared.store(key: cacheKey, start: segStart, data: segChunk, fileSize: grant.size)
                    self?.notifyContinuationProgress()
                }
            ) { _ in }
        }
        lock.withLock {
            if !closed && continuationPrefetchGeneration == gen { continuationPrefetchTask = task } else { task.cancel() }
        }
    }

    private func finishContinuationPrefetch(generation: UInt64) {
        let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
            guard continuationPrefetchGeneration == generation else { return [] }
            continuationPrefetchActive = false
            continuationPrefetchRange = nil
            let pending = Array(continuationWaiters.values)
            continuationWaiters.removeAll()
            return pending
        }
        for cont in waiters { cont.resume() }
    }

    private func notifyContinuationProgress() {
        let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
            guard !continuationWaiters.isEmpty else { return [] }
            let pending = Array(continuationWaiters.values)
            continuationWaiters.removeAll()
            return pending
        }
        for cont in waiters { cont.resume() }
    }

    private func waitForContinuationProgress() async throws {
        try Task.checkCancellation()
        let active = lock.withLock { continuationPrefetchActive }
        guard active else { return }
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                let shouldResumeNow: Bool = lock.withLock {
                    if !continuationPrefetchActive || Task.isCancelled { return true }
                    continuationWaiters[waiterID] = cont
                    return false
                }
                if shouldResumeNow { cont.resume() }
            }
        } onCancel: {
            let cont: CheckedContinuation<Void, Never>? = lock.withLock {
                continuationWaiters.removeValue(forKey: waiterID)
            }
            cont?.resume()
        }
        try Task.checkCancellation()
    }

    private func finishHeadPrefetch(generation: UInt64) {
        let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
            guard headPrefetchGeneration == generation else { return [] }
            headPrefetchActive = false
            let pending = Array(headWaiters.values)
            headWaiters.removeAll()
            return pending
        }
        for cont in waiters { cont.resume() }
    }

    private func notifyHeadProgress() {
        let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
            guard !headWaiters.isEmpty else { return [] }
            let pending = Array(headWaiters.values)
            headWaiters.removeAll()
            return pending
        }
        for cont in waiters { cont.resume() }
    }

    private func waitForHeadProgress() async throws {
        try Task.checkCancellation()
        let active = lock.withLock { headPrefetchActive }
        guard active else { return }
        let waiterID = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let shouldWait = lock.withLock { () -> Bool in
                    guard headPrefetchActive, !Task.isCancelled else { return false }
                    headWaiters[waiterID] = continuation
                    return true
                }
                if !shouldWait { continuation.resume() }
            }
        } onCancel: { [weak self] in
            let cont = self?.lock.withLock { self?.headWaiters.removeValue(forKey: waiterID) }
            cont?.resume()
        }
        try Task.checkCancellation()
    }

    private func finishTailPrefetch(generation: UInt64) {
        let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
            guard tailPrefetchGeneration == generation else { return [] }
            tailPrefetchActive = false
            let pending = Array(tailWaiters.values)
            tailWaiters.removeAll()
            return pending
        }
        for cont in waiters { cont.resume() }
    }

    private func notifyTailProgress() {
        let waiters: [CheckedContinuation<Void, Never>] = lock.withLock {
            guard !tailWaiters.isEmpty else { return [] }
            let pending = Array(tailWaiters.values)
            tailWaiters.removeAll()
            return pending
        }
        for cont in waiters { cont.resume() }
    }

    private func waitForTailProgress() async throws {
        try Task.checkCancellation()
        let active = lock.withLock { tailPrefetchActive }
        guard active else { return }
        let waiterID = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let shouldWait = lock.withLock { () -> Bool in
                    guard tailPrefetchActive, !Task.isCancelled else { return false }
                    tailWaiters[waiterID] = continuation
                    return true
                }
                if !shouldWait { continuation.resume() }
            }
        } onCancel: { [weak self] in
            let cont = self?.lock.withLock { self?.tailWaiters.removeValue(forKey: waiterID) }
            cont?.resume()
        }
        try Task.checkCancellation()
    }

    private func directPlaybackGrant(refresh: Bool = false) async throws -> LAADriveStreamGrant? {
        guard studioPath == nil else { return nil }
        let revision = await MainActor.run { bridge.revision }
        let (permanentlyRefused, blockedUntil, existingGrant, existingRev, existingExpiry, expectedVersion) = lock.withLock {
            (directPermanentRefusal, directBlockedUntil, directGrant, directGrantRevision, directGrantExpiry, resolvedVersion)
        }
        if permanentlyRefused { return nil }
        if let blockedUntil, Date() < blockedUntil { return nil }
        if !refresh, let existingGrant, existingRev == revision, existingExpiry.timeIntervalSinceNow > 120 {
            if let expectedVersion, existingGrant.version != expectedVersion {
                // Fall through to refresh and validate against server version.
            } else {
                return existingGrant
            }
        }

        let cacheKey = LAADriveStreamGrantCache.Key(revision: revision, account: account, id: item.id)
        if !refresh, let cachedEntry = LAADriveStreamGrantCache.shared.grantEntry(for: cacheKey) {
            let versionMatches: Bool = {
                guard let expectedVersion else { return true }
                return cachedEntry.grant.version == expectedVersion
            }()
            if versionMatches {
                lock.withLock {
                    directGrant = cachedEntry.grant
                    directGrantRevision = revision
                    directGrantExpiry = cachedEntry.expiresAt
                    if resolvedVersion == nil, let version = cachedEntry.grant.version, LAADrivePaths.validVersion(version) {
                        resolvedVersion = version
                    }
                }
                return cachedEntry.grant
            }
            // Cached grant does not match expected version: invalidate and ask Bridge explicitly.
            LAADriveStreamGrantCache.shared.invalidate(cacheKey)
        }

        let itemID = item.id
        let driveAccount = account
        let session = bridge
        do {
            let entry = try await LAADriveStreamGrantCache.shared.grantOrFetchEntry(for: cacheKey, refresh: refresh) {
                try await session.driveStreamGrant(id: itemID, account: driveAccount, expectedVersion: expectedVersion)
            }
            // Validate grant version against any established version BEFORE mutating local state.
            try lock.withLock {
                if let expected = resolvedVersion {
                    guard entry.grant.version == expected else {
                        LAADriveStreamGrantCache.shared.invalidate(cacheKey)
                        directGrant = nil
                        directGrantRevision = nil
                        directGrantExpiry = Date.distantPast
                        throw LAADriveRangeError.versionChanged
                    }
                } else if let version = entry.grant.version, LAADrivePaths.validVersion(version) {
                    resolvedVersion = version
                }
                directGrant = entry.grant
                directGrantRevision = revision
                directGrantExpiry = entry.expiresAt
                directBlockedUntil = nil
                directFailures = 0
            }
            return entry.grant
        } catch LAADriveRangeError.versionChanged {
            throw LAADriveRangeError.versionChanged
        } catch let http as LAABridgeHTTPError {
            if http.status == 409 && http.code == "version_changed" {
                LAADriveStreamGrantCache.shared.invalidate(cacheKey)
                lock.withLock {
                    directGrant = nil
                    directGrantRevision = nil
                    directGrantExpiry = Date.distantPast
                }
                throw LAADriveRangeError.versionChanged
            }
            let retryable = http.status == 408 || http.status == 429 || (500...599).contains(http.status)
            lock.withLock {
                if retryable {
                    directFailures += 1
                    directBlockedUntil = Date().addingTimeInterval(min(30, TimeInterval(directFailures * 5)))
                } else {
                    directPermanentRefusal = true
                }
                directGrant = nil
                directGrantRevision = nil
                directGrantExpiry = Date.distantPast
            }
            return nil
        } catch LAABridgeError.invalidResponse {
            lock.withLock { directPermanentRefusal = true }
            return nil
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if let existingGrant, existingRev == revision, existingExpiry.timeIntervalSinceNow > 0 {
                if expectedVersion == nil || existingGrant.version == expectedVersion { return existingGrant }
            }
            return nil
        }
    }

    func fill(_ snapshot: LAADriveResourceLoaderBridge.RequestSnapshot, handle: LAADriveResourceLoaderBridge.Handle) async throws {
        let dataRequest = snapshot.dataRequest
        let knownVersion = lock.withLock { resolvedVersion }
        if dataRequest == nil, studioPath == nil, knownVersion != nil, snapshot.hasContentInformationRequest,
           let size = item.size, size > 0 {
            let uti = UTType(mimeType: item.mimeType)?.identifier ?? UTType.data.identifier
            handle.setContentInfo(contentType: uti, contentLength: size)
            return
        }
        var currentOffset = dataRequest?.requestedOffset ?? 0
        if let grant = try await directPlaybackGrant() {
            do {
                try await fillDirect(snapshot, handle: handle, grant: grant, offset: &currentOffset)
                lock.withLock {
                    directFailures = 0
                    directBlockedUntil = nil
                }
                return
            } catch is CancellationError { throw CancellationError() }
            catch let urlError as URLError where urlError.code == .cancelled { throw CancellationError() }
            catch LAADriveRangeError.versionChanged { throw LAADriveRangeError.versionChanged }
            catch {
                lock.withLock {
                    directFailures += 1
                    if directFailures >= 3 {
                        directFailures = 0
                        directBlockedUntil = Date().addingTimeInterval(30)
                    }
                }
            }
            try Task.checkCancellation()
        }
        try await fillBridge(snapshot, handle: handle, startingOffset: currentOffset)
    }

    private func fillDirect(
        _ snapshot: LAADriveResourceLoaderBridge.RequestSnapshot,
        handle: LAADriveResourceLoaderBridge.Handle,
        grant first: LAADriveStreamGrant,
        offset: inout Int64
    ) async throws {
        var grant = first
        try lock.withLock {
            if let expected = resolvedVersion {
                guard grant.version == expected else { throw LAADriveRangeError.versionChanged }
            } else if let version = grant.version, LAADrivePaths.validVersion(version) {
                resolvedVersion = version
            }
        }
        if snapshot.hasContentInformationRequest {
            let uti = UTType(mimeType: grant.mimeType)?.identifier ?? UTType.data.identifier
            handle.setContentInfo(contentType: uti, contentLength: grant.size)
        }
        guard let dataRequest = snapshot.dataRequest else { return }
        let end: Int64
        if dataRequest.requestsAllDataToEndOfResource {
            end = grant.size
        } else {
            let (value, overflow) = dataRequest.requestedOffset.addingReportingOverflow(Int64(dataRequest.requestedLength))
            guard !overflow else { throw LAADriveRangeError.invalidRange }
            end = min(value, grant.size)
        }
        let versionForCache = grant.version ?? lock.withLock { resolvedVersion }
        let cacheKey = byteCacheKey(version: versionForCache)
        var refreshed = false
        var stalls = 0

        while offset < end {
            try Task.checkCancellation()
            var servedFromCache = false

            // 1. Serve immediately from O(1) in-memory range cache (0 ms, off main thread).
            while offset < end {
                let remaining = Int(min(Int64(512 * 1024), end - offset))
                guard let hit = LAADriveByteRangeCache.shared.read(key: cacheKey, offset: offset, maxLength: remaining) else { break }
                handle.respond(hit)
                offset += Int64(hit.count)
                servedFromCache = true
            }
            guard offset < end else { return }

            // 2. Join in-flight head warmup (`0..<4 MiB`) without duplicate downloads.
            while lock.withLock({ headPrefetchActive && offset < headPrefetchEnd }) {
                let remaining = Int(min(Int64(512 * 1024), end - offset))
                if let hit = LAADriveByteRangeCache.shared.read(key: cacheKey, offset: offset, maxLength: remaining) {
                    handle.respond(hit)
                    offset += Int64(hit.count)
                    servedFromCache = true
                    if offset >= end { return }
                    continue
                }
                try await waitForHeadProgress()
            }

            // 3. Join in-flight non-faststart tail `moov` prefetch without duplicate downloads.
            while let tailRange = lock.withLock({ tailPrefetchActive ? tailPrefetchRange : nil }),
                  offset >= tailRange.lowerBound && offset < tailRange.upperBound {
                let remaining = Int(min(Int64(512 * 1024), end - offset))
                if let hit = LAADriveByteRangeCache.shared.read(key: cacheKey, offset: offset, maxLength: remaining) {
                    handle.respond(hit)
                    offset += Int64(hit.count)
                    servedFromCache = true
                    if offset >= end { return }
                    continue
                }
                try await waitForTailProgress()
            }

            // 4. Join in-flight continuation read-ahead without duplicate downloads.
            while let contRange = lock.withLock({ continuationPrefetchActive ? continuationPrefetchRange : nil }),
                  offset >= contRange.lowerBound && offset < contRange.upperBound {
                let remaining = Int(min(Int64(512 * 1024), end - offset))
                if let hit = LAADriveByteRangeCache.shared.read(key: cacheKey, offset: offset, maxLength: remaining) {
                    handle.respond(hit)
                    offset += Int64(hit.count)
                    servedFromCache = true
                    if offset >= end { return }
                    continue
                }
                try await waitForContinuationProgress()
            }

            while offset < end {
                let remaining = Int(min(Int64(512 * 1024), end - offset))
                guard let hit = LAADriveByteRangeCache.shared.read(key: cacheKey, offset: offset, maxLength: remaining) else { break }
                handle.respond(hit)
                offset += Int64(hit.count)
                servedFromCache = true
            }
            guard offset < end else { return }

            // Yield once after serving cached MP4 header bytes on a to-end request so
            // AVFoundation can parse `moov` and cancel obsolete probe requests before
            // opening a full-file body connection to Google.
            if servedFromCache, dataRequest.requestsAllDataToEndOfResource {
                await Task.yield()
                try Task.checkCancellation()
                if await handle.isCancelledOnLoaderQueue() { return }
            }

            let requestDemandGen: UInt64 = lock.withLock {
                if let prevEnd = lastSequentialEnd, abs(offset - prevEnd) > 256 * 1024, offset > LAADriveDirectStream.initialWarmupBytes {
                    demandGeneration &+= 1
                }
                return demandGeneration
            }
            // Fetch the exact finite probe interval without speculative tail blocking
            // so AVFoundation probes complete immediately with zero byte duplication risk.
            let startOffset = offset
            var deliveredInPass: Int64 = 0

            do {
                var cursor = startOffset
                try await LAADriveDirectStream.stream(
                    grant: grant,
                    from: startOffset,
                    to: end,
                    onSegmentChunk: { segStart, segChunk in
                        LAADriveByteRangeCache.shared.store(key: cacheKey, start: segStart, data: segChunk, fileSize: grant.size)
                    }
                ) { chunk in
                    let chunkStart = cursor
                    cursor += Int64(chunk.count)
                    if chunkStart < end {
                        let room = Int(end - chunkStart)
                        let slice = chunk.count > room ? Data(chunk.prefix(room)) : chunk
                        if !slice.isEmpty {
                            handle.respond(slice)
                            deliveredInPass += Int64(slice.count)
                        }
                    }
                }
                offset = startOffset + deliveredInPass
                lock.withLock { lastSequentialEnd = offset }
                if Task.isCancelled, dataRequest.requestsAllDataToEndOfResource,
                   deliveredInPass > 0, offset > 0, offset < grant.size {
                    startContinuationPrefetch(from: offset, grant: grant, cacheKey: cacheKey, expectedDemandGeneration: requestDemandGen)
                }
            } catch LAADriveDirectError.unauthorized where !refreshed {
                offset = startOffset + deliveredInPass
                refreshed = true
                guard let next = try await directPlaybackGrant(refresh: true), next.size == grant.size else {
                    throw LAADriveDirectError.unavailable
                }
                let expectedVersion = lock.withLock { resolvedVersion }
                if let expectedVersion, next.version != expectedVersion {
                    throw LAADriveRangeError.versionChanged
                }
                grant = next
                continue
            } catch LAADriveDirectError.transient where stalls < 3 {
                offset = startOffset + deliveredInPass
                stalls += 1
                let backoffMs = stalls == 1 ? 150 : (stalls == 2 ? 400 : 800)
                try await Task.sleep(for: .milliseconds(backoffMs))
                continue
            } catch is CancellationError {
                offset = startOffset + deliveredInPass
                if dataRequest.requestsAllDataToEndOfResource, deliveredInPass > 0, offset > 0, offset < grant.size {
                    startContinuationPrefetch(from: offset, grant: grant, cacheKey: cacheKey, expectedDemandGeneration: requestDemandGen)
                }
                throw CancellationError()
            } catch {
                offset = startOffset + deliveredInPass
                throw error
            }

            if deliveredInPass == 0 {
                stalls += 1
                guard stalls <= 3 else { throw LAADriveDirectError.unavailable }
                try await Task.sleep(for: .milliseconds(150))
            } else {
                stalls = 0
            }
        }
    }

    private func fillBridge(
        _ snapshot: LAADriveResourceLoaderBridge.RequestSnapshot,
        handle: LAADriveResourceLoaderBridge.Handle,
        startingOffset: Int64
    ) async throws {
        let dataRequest = snapshot.dataRequest
        var offset = startingOffset
        let requestedEnd: Int64
        if let dataRequest, !dataRequest.requestsAllDataToEndOfResource {
            let (end, overflow) = dataRequest.requestedOffset.addingReportingOverflow(Int64(dataRequest.requestedLength))
            guard !overflow else { throw LAADriveRangeError.invalidRange }
            requestedEnd = end
            if !snapshot.hasContentInformationRequest && offset >= requestedEnd { return }
        } else {
            requestedEnd = Int64.max
        }
        var expectedTotal: Int64?
        var pending: [Int64: Task<LAADriveRangeResponse, Error>] = [:]
        defer { pending.values.forEach { $0.cancel() } }

        let item = self.item
        let account = self.account
        let bridge = self.bridge
        let studioPath = self.studioPath
        func fetch(_ start: Int64, _ length: Int, _ version: String?) async throws -> LAADriveRangeResponse {
            if let studioPath { return try await bridge.driveRange(path: studioPath, offset: start, length: length) }
            return try await LAADriveContent.range(item, offset: start, length: length, account: account, bridge: bridge, expectedVersion: version)
        }

        repeat {
            try Task.checkCancellation()
            let needsData = dataRequest != nil && offset < requestedEnd
            let probeOnly = !needsData
            let fetchOffset: Int64 = probeOnly ? 0 : offset
            let maximumPart = expectedTotal == nil ? min(256 * 1024, LAADriveContent.chunkSize) : LAADriveContent.chunkSize
            let remaining = probeOnly ? 1 : (requestedEnd == Int64.max ? maximumPart :
                Int(min(Int64(maximumPart), max(1, requestedEnd - offset))))
            let result: LAADriveRangeResponse
            if !probeOnly, let task = pending[offset] {
                result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                pending.removeValue(forKey: offset)
            } else {
                let currentVersion = lock.withLock { resolvedVersion }
                result = try await fetch(fetchOffset, remaining, currentVersion)
            }
            try Task.checkCancellation()
            if studioPath == nil {
                try lock.withLock {
                    if let version = result.version {
                        guard resolvedVersion == nil || resolvedVersion == version else { throw LAADriveRangeError.versionChanged }
                        resolvedVersion = version
                    } else if resolvedVersion != nil {
                        throw LAADriveRangeError.versionChanged
                    }
                }
            }
            guard expectedTotal == nil || expectedTotal == result.total else { throw LAADriveRangeError.invalidRange }
            expectedTotal = result.total
            if snapshot.hasContentInformationRequest {
                let uti = UTType(mimeType: result.mimeType ?? item.mimeType)?.identifier ?? UTType.data.identifier
                handle.setContentInfo(contentType: uti, contentLength: result.total)
            }
            guard dataRequest != nil, offset < requestedEnd else { return }
            handle.respond(result.data)
            offset += Int64(result.data.count)
            let end = min(requestedEnd, result.total)
            var next = offset
            let pinnedVersion = lock.withLock { resolvedVersion }
            while pending.count < 8 && next < end {
                let length = Int(min(Int64(LAADriveContent.chunkSize), end - next))
                if pending[next] == nil {
                    let start = next
                    pending[start] = Task { try await fetch(start, length, pinnedVersion) }
                }
                next += Int64(length)
            }
        } while offset < min(requestedEnd, expectedTotal ?? 0)
    }
}

/// AVFoundation asks for byte ranges on a private URL. Drive files stream from
/// Google with a read-only token the Bridge grants; Studio media and any file
/// the Bridge will not grant use the Bridge session. No bearer is placed in a URL.
@MainActor
final class LAADrivePlayer: NSObject, ObservableObject {
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var playing = false
    @Published var error: String?
    let player = AVPlayer()
    private let item: LAADriveItem
    private let account: LAADriveAccountID
    private let bridge: LAABridgeSession
    private let studioPath: String?
    private let localURL: URL?
    private let engine: LAADriveStreamEngine
    private var loaderBridge: LAADriveResourceLoaderBridge?
    private var observer: Any?
    private var statusObservation: NSKeyValueObservation?
    private var seekGeneration: UInt64 = 0

    init(item: LAADriveItem, account: LAADriveAccountID = .workspace, bridge: LAABridgeSession, studioPath: String? = nil, localURL: URL? = nil) {
        self.item = item; self.account = account; self.bridge = bridge; self.studioPath = studioPath; self.localURL = localURL
        self.engine = LAADriveStreamEngine(item: item, account: account, bridge: bridge, studioPath: studioPath)
        super.init()
        open()
    }

    func open() {
        guard player.currentItem == nil else { return }
        error = nil
        let url: URL
        if let localURL, localURL.isFileURL {
            url = localURL
        } else {
            guard localURL == nil,
                  (studioPath.map(LAAStudioMedia.bridgePathIsValid) ?? ((try? LAADrivePaths.content(item.id, account: account)) != nil)),
                  let remoteURL = URL(string: "laa-drive://asset/\(account.rawValue)/\(item.id)") else {
                error = LAABridgeError.invalidResponse.japaneseText
                return
            }
            url = remoteURL
        }
        let asset = AVURLAsset(url: url)
        if localURL == nil {
            let streamEngine = self.engine
            let loader = LAADriveResourceLoaderBridge(
                handler: { snapshot, handle in
                    try await streamEngine.fill(snapshot, handle: handle)
                },
                onError: { [weak self] failure in
                    let message = LAADrivePresentation.message(failure)
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.error = message
                        self.playing = false
                    }
                }
            )
            loaderBridge = loader
            asset.resourceLoader.setDelegate(loader, queue: loader.queue)
        }
        let playerItem = AVPlayerItem(asset: asset)
        playerItem.preferredForwardBufferDuration = localURL == nil ? 3 : 15
        statusObservation = playerItem.observe(\.status, options: [.new]) { [weak self] value, _ in
            guard value.status == .failed else { return }
            Task { @MainActor in
                guard let self, self.error == nil else { return }
                self.error = LAACopy.Drive.invalidPreview
                self.playing = false
            }
        }
        player.replaceCurrentItem(with: playerItem)
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                let seconds = time.seconds
                if seconds.isFinite { self.position = max(0, seconds) }
                let total = self.player.currentItem?.duration.seconds ?? 0
                if total.isFinite && total > 0 { self.duration = total }
            }
        }
        // Warm the direct Google grant, 512 KiB head, and (for non-faststart MP4s)
        // exact tail `moov` atom completely off the main thread.
        if studioPath == nil, localURL == nil {
            engine.startDirectWarmup()
        }
    }

    func toggle() {
        guard error == nil else { return }
        if playing { player.pause() } else { player.play() }
        playing.toggle()
    }

    func seek(_ seconds: Double) {
        guard seconds.isFinite else { return }
        let clamped = max(0, seconds)
        seekGeneration &+= 1
        let expected = seekGeneration
        engine.noteSeek()
        player.currentItem?.cancelPendingSeeks()
        if localURL == nil {
            player.currentItem?.preferredForwardBufferDuration = 3
        }
        position = clamped
        player.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        ) { [weak self] finished in
            guard finished else { return }
            Task { @MainActor [weak self] in
                guard let self, self.seekGeneration == expected else { return }
                self.position = clamped
            }
        }
    }

    /// Resets sticky direct-stream circuit breaker and cached grant before reopening.
    func resetForRetry() {
        error = nil
        engine.resetForRetry(bridgeRevision: bridge.revision)
    }

    func close() {
        player.pause(); playing = false
        seekGeneration &+= 1
        engine.cancelWarmup()
        loaderBridge?.cancelAll()
        loaderBridge = nil
        if let observer { player.removeTimeObserver(observer); self.observer = nil }
        player.replaceCurrentItem(with: nil)
        statusObservation = nil
        duration = 0; position = 0
    }
}

struct LAADrivePlayerView: View {
    @StateObject private var owner: LAADrivePlayerOwner
    let item: LAADriveItem
    let poster: UIImage?
    let showsDetails: Bool
    let onStateChange: (LAADrivePlaybackState) -> Void
    let onVideoDimensions: (CGSize) -> Void
    let allowsPictureInPicture: Bool

    /// Studio paths are validated content-addressed Bridge paths. Drive does
    /// not autoplay by default; callers can opt in and observe player state.
    init(item: LAADriveItem, account: LAADriveAccountID = .workspace, bridge: LAABridgeSession, studioPath: String? = nil,
         autoPlay: Bool = false, poster: UIImage? = nil, showsDetails: Bool = false,
         onVideoDimensions: @escaping (CGSize) -> Void = { _ in }, onStateChange: @escaping (LAADrivePlaybackState) -> Void = { _ in }) {
        self.item = item
        self.poster = poster
        self.showsDetails = showsDetails
        self.onStateChange = onStateChange
        self.onVideoDimensions = onVideoDimensions
        allowsPictureInPicture = studioPath == nil
        _owner = StateObject(wrappedValue: LAADrivePlayerOwner(item: item, account: account, bridge: bridge,
                                                                studioPath: studioPath, autoPlay: autoPlay))
    }
    var body: some View {
        LAADrivePlayerContent(owner: owner, poster: poster, presentationItem: showsDetails ? item : nil,
                             allowsPictureInPicture: allowsPictureInPicture, onVideoDimensions: onVideoDimensions, onStateChange: onStateChange)
    }
}

/// Used by the offline screen with the same native controls and ownership.
struct LAADrivePlayerContent: View {
    @ObservedObject var owner: LAADrivePlayerOwner
    var poster: UIImage? = nil
    var presentationItem: LAADriveItem? = nil
    @State private var hasPresentedFrame = false
    var allowsPictureInPicture = true
    var onVideoDimensions: (CGSize) -> Void = { _ in }
    var onStateChange: (LAADrivePlaybackState) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x4) {
            LAADriveNativePlayerSurface(player: owner.source.player, delegate: owner, allowsPictureInPicture: allowsPictureInPicture) {
                hasPresentedFrame = true
                if let size = owner.source.player.currentItem?.presentationSize, size.width > 0, size.height > 0 {
                    onVideoDimensions(size)
                }
            }
                .aspectRatio(16 / 9, contentMode: .fit)
                .background(LAAColor.subtleSurface)
                .overlay {
                    if !hasPresentedFrame, owner.state == .loading, let poster {
                        Image(uiImage: poster).resizable().scaledToFit().allowsHitTesting(false).accessibilityHidden(true)
                    }
                    if owner.state == .loading { LAALoadingDots().allowsHitTesting(false) }
                }
                .accessibilityIdentifier("laa.drive.player")
                #if DEBUG
                .accessibilityValue(Text(verbatim: LAADriveData.fixture != nil && hasPresentedFrame && owner.source.position > 0
                    ? "Check Playback" : ""))
                #endif
            switch owner.state {
            case .loading:
                EmptyView()
            case .failed(let message):
                Text(verbatim: message).laaTextStyle(.body).foregroundStyle(LAAColor.attention)
                if owner.canRetry {
                    Button(String("Retry")) {
                        hasPresentedFrame = false
                        owner.playback.retry()
                    }
                        .accessibilityIdentifier("laa.drive.player.retry")
                }
            case .ended:
                Button(String("Replay")) { owner.playback.replay() }
                    .accessibilityIdentifier("laa.drive.player.replay")
            case .paused, .playing:
                EmptyView()
            }
            if let presentationItem {
                VStack(alignment: .leading, spacing: LAASpacing.x2) {
                    Text(verbatim: presentationItem.name).laaTextStyle(.heading).lineLimit(2)
                    if let size = presentationItem.size {
                        Text(verbatim: ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                            .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    }
                }
                .padding(.horizontal, 20)
                Spacer(minLength: 0)
            }
        }
        .padding(presentationItem == nil ? LAASpacing.horizontal : 0)
        .frame(maxWidth: .infinity, maxHeight: presentationItem == nil ? nil : .infinity, alignment: .top)
        .onAppear { owner.appear() }
        .onDisappear { owner.disappear() }
        .onChange(of: owner.state, initial: true) { _, state in onStateChange(state) }
    }
}
#endif
