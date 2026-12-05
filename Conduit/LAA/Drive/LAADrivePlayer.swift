#if LAA_BUILD
import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

/// AVFoundation asks for byte ranges on a private URL. Drive files stream from
/// Google with a read-only token the Bridge grants; Studio media and any file
/// the Bridge will not grant use the Bridge session. No bearer is placed in a URL.
@MainActor
final class LAADrivePlayer: NSObject, ObservableObject, @preconcurrency AVAssetResourceLoaderDelegate {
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
    private var resolvedVersion: String?
    private var requests: [ObjectIdentifier: Task<Void, Never>] = [:]
    /// Drive files play straight from Google once the Bridge grants a
    /// read-only token; the Bridge ranges remain the fallback.
    private var directGrant: LAADriveStreamGrant?
    private var directGrantExpiry = Date.distantPast
    private var directGrantTask: Task<LAADriveStreamGrant?, Never>?
    private var headPrefetchTask: Task<Void, Never>?
    private var headPrefetchActive = false
    private var headPrefetchGeneration: UInt64 = 0
    private var headWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var directDisabled = false
    private var directFailures = 0
    private let sessionCacheNonce = UUID().uuidString
    private var observer: Any?
    private var statusObservation: NSKeyValueObservation?

    init(item: LAADriveItem, account: LAADriveAccountID = .workspace, bridge: LAABridgeSession, studioPath: String? = nil, localURL: URL? = nil) {
        self.item = item; self.account = account; self.bridge = bridge; self.studioPath = studioPath; self.localURL = localURL
        self.resolvedVersion = item.version.flatMap { LAADrivePaths.validVersion($0) ? $0 : nil }
        super.init()
        open()
    }

    private func byteCacheKey(version: String?) -> LAADriveByteRangeCache.Key {
        // Versioned items share cache across re-opens; unversioned items stay scoped to this player instance.
        LAADriveByteRangeCache.Key(account: account, id: item.id, version: version ?? "session:\(sessionCacheNonce)")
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
        if localURL == nil { asset.resourceLoader.setDelegate(self, queue: .main) }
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
        // Warm the direct Google grant and initial 512 KiB head immediately while
        // AVFoundation initializes the asset, collapsing serial probe latency.
        if studioPath == nil, localURL == nil {
            startDirectWarmup()
        }
    }

    private func notifyHeadProgress() {
        guard !headWaiters.isEmpty else { return }
        let pending = Array(headWaiters.values)
        headWaiters.removeAll()
        for continuation in pending { continuation.resume() }
    }

    private func waitForHeadProgress() async throws {
        try Task.checkCancellation()
        guard headPrefetchActive else { return }
        let waiterID = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                guard self.headPrefetchActive, !Task.isCancelled else {
                    continuation.resume()
                    return
                }
                self.headWaiters[waiterID] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.headWaiters.removeValue(forKey: waiterID)?.resume()
            }
        }
        try Task.checkCancellation()
    }

    private func startDirectWarmup() {
        headPrefetchTask?.cancel()
        headPrefetchGeneration &+= 1
        let gen = headPrefetchGeneration
        headPrefetchActive = true
        headPrefetchTask = Task { @MainActor [weak self] in
            defer {
                if let self, self.headPrefetchGeneration == gen {
                    self.headPrefetchActive = false
                    self.notifyHeadProgress()
                }
            }
            guard let self, let grant = await self.directPlaybackGrant(), !Task.isCancelled else { return }
            let key = self.byteCacheKey(version: grant.version ?? self.resolvedVersion)
            let headEnd = min(grant.size, LAADriveDirectStream.probeWindowBytes)
            guard headEnd > 0, LAADriveByteRangeCache.shared.read(key: key, offset: 0, maxLength: 1) == nil else { return }
            let worker = Task.detached(priority: .userInitiated) { [weak self] in
                var cursor: Int64 = 0
                try? await LAADriveDirectStream.stream(grant: grant, from: 0, to: headEnd) { chunk in
                    LAADriveByteRangeCache.shared.store(key: key, start: cursor, data: chunk)
                    cursor += Int64(chunk.count)
                    Task { @MainActor [weak self] in self?.notifyHeadProgress() }
                }
            }
            await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
        }
    }

    func toggle() {
        guard error == nil else { return }
        if playing { player.pause() } else { player.play() }
        playing.toggle()
    }
    func seek(_ seconds: Double) {
        guard seconds.isFinite else { return }
        player.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600))
        position = seconds
    }
    func close() {
        player.pause(); playing = false
        headPrefetchGeneration &+= 1
        headPrefetchTask?.cancel(); headPrefetchTask = nil
        headPrefetchActive = false; notifyHeadProgress()
        directGrantTask?.cancel(); directGrantTask = nil
        requests.values.forEach { $0.cancel() }; requests.removeAll()
        if let observer { player.removeTimeObserver(observer); self.observer = nil }
        player.replaceCurrentItem(with: nil)
        statusObservation = nil
        duration = 0; position = 0
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        let id = ObjectIdentifier(request)
        requests[id] = Task {
            defer { requests.removeValue(forKey: id) }
            do {
                try await fill(request)
                try Task.checkCancellation()
                request.finishLoading()
            } catch is CancellationError { }
            catch {
                self.error = LAADrivePresentation.message(error)
                self.playing = false
                request.finishLoading(with: error)
            }
        }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                        didCancel request: AVAssetResourceLoadingRequest) {
        // AVFoundation cancels obsolete loading requests on seek; stop the
        // corresponding Bridge transfer as soon as that happens.
        requests.removeValue(forKey: ObjectIdentifier(request))?.cancel()
    }

    /// The current grant, asked for again shortly before it expires. A Bridge
    /// without the route, or a file it will not grant, turns direct play off
    /// for this player; a passing network error keeps a still-valid grant.
    private func directPlaybackGrant(refresh: Bool = false) async -> LAADriveStreamGrant? {
        guard studioPath == nil, localURL == nil, !directDisabled else { return nil }
        let cacheKey = LAADriveStreamGrantCache.Key(revision: bridge.revision, account: account, id: item.id)
        if !refresh {
            if let directGrant, directGrantExpiry.timeIntervalSinceNow > 120 { return directGrant }
            if let cached = LAADriveStreamGrantCache.shared.grant(for: cacheKey) {
                directGrant = cached
                directGrantExpiry = Date().addingTimeInterval(TimeInterval(cached.expiresIn))
                return cached
            }
        } else {
            LAADriveStreamGrantCache.shared.invalidate(cacheKey)
        }
        if let directGrantTask { return await directGrantTask.value }
        let id = item.id, driveAccount = self.account, session = self.bridge
        let task = Task<LAADriveStreamGrant?, Never> { @MainActor [weak self] in
            do {
                let grant = try await session.driveStreamGrant(id: id, account: driveAccount)
                guard let self else { return nil }
                self.directGrant = grant
                self.directGrantExpiry = Date().addingTimeInterval(TimeInterval(grant.expiresIn))
                LAADriveStreamGrantCache.shared.store(grant, for: cacheKey)
                return grant
            } catch is LAABridgeHTTPError {
                // Any refusal (an older Bridge, a file it will not grant, Google
                // unavailable) means this player uses the Bridge from now on.
                self?.directDisabled = true
                return nil
            } catch LAABridgeError.invalidResponse {
                self?.directDisabled = true
                return nil
            } catch {
                guard let self, let grant = self.directGrant, self.directGrantExpiry.timeIntervalSinceNow > 0 else { return nil }
                return grant
            }
        }
        directGrantTask = task
        let grant = await task.value
        directGrantTask = nil
        return grant
    }

    private func fillDirect(_ request: AVAssetResourceLoadingRequest, grant first: LAADriveStreamGrant) async throws {
        var grant = first
        if let version = grant.version {
            guard resolvedVersion == nil || resolvedVersion == version else { throw LAADriveRangeError.versionChanged }
            resolvedVersion = version
        }
        if let info = request.contentInformationRequest {
            info.contentType = UTType(mimeType: grant.mimeType)?.identifier ?? UTType.data.identifier
            info.contentLength = grant.size
            info.isByteRangeAccessSupported = true
        }
        guard let dataRequest = request.dataRequest else { return }
        let end: Int64
        if dataRequest.requestsAllDataToEndOfResource {
            end = grant.size
        } else {
            let (value, overflow) = dataRequest.requestedOffset.addingReportingOverflow(Int64(dataRequest.requestedLength))
            guard !overflow else { throw LAADriveRangeError.invalidRange }
            end = min(value, grant.size)
        }
        let cacheKey = byteCacheKey(version: grant.version ?? resolvedVersion)
        let deliverToRequest = { (chunk: Data) in
            dataRequest.respond(with: chunk)
        }
        var refreshed = false
        var stalls = 0
        while true {
            try Task.checkCancellation()
            var offset = max(dataRequest.requestedOffset, dataRequest.currentOffset)
            guard offset < end else { return }

            var servedFromCache = false
            // 1. Serve immediately from in-memory range cache (0 ms).
            while offset < end {
                let remaining = Int(min(Int64(512 * 1024), end - offset))
                guard let hit = LAADriveByteRangeCache.shared.read(key: cacheKey, offset: offset, maxLength: remaining) else { break }
                deliverToRequest(hit)
                offset += Int64(hit.count)
                servedFromCache = true
            }
            guard offset < end else { return }

            // 2. While the open() head-prefetch is streaming `0..<512 KiB`, wake on
            // every 16 KiB flush instead of blocking `0..<2` or `moov` probes for
            // the entire 512 KiB download.
            while offset < LAADriveDirectStream.probeWindowBytes, headPrefetchActive {
                let remaining = Int(min(Int64(512 * 1024), end - offset))
                if let hit = LAADriveByteRangeCache.shared.read(key: cacheKey, offset: offset, maxLength: remaining) {
                    deliverToRequest(hit)
                    offset += Int64(hit.count)
                    servedFromCache = true
                    if offset >= end { return }
                    continue
                }
                try await waitForHeadProgress()
            }
            while offset < end {
                let remaining = Int(min(Int64(512 * 1024), end - offset))
                guard let hit = LAADriveByteRangeCache.shared.read(key: cacheKey, offset: offset, maxLength: remaining) else { break }
                deliverToRequest(hit)
                offset += Int64(hit.count)
                servedFromCache = true
            }
            guard offset < end else { return }

            // Yield once after serving cached MP4 header bytes on a to-end request so
            // AVFoundation can parse `moov` and cancel obsolete probe requests before
            // we open a full-file body connection to Google.
            if servedFromCache, dataRequest.requestsAllDataToEndOfResource {
                await Task.yield()
                try Task.checkCancellation()
                if request.isCancelled { return }
            }

            // 3. Coalesce small AVFoundation header/tail probes (< 512 KiB) into a
            // single 512 KiB cache window while streaming requested bytes immediately.
            let isSmallProbe = !dataRequest.requestsAllDataToEndOfResource && (end - offset) < LAADriveDirectStream.probeWindowBytes
            let fetchEnd = isSmallProbe
                ? min(grant.size, max(end, offset + LAADriveDirectStream.probeWindowBytes))
                : end
            let tailStart = max(0, grant.size - LAADriveDirectStream.tailCacheLimit)
            let currentGrant = grant
            let requestEnd = end
            let startOffset = offset
            final class BoxedRequest: @unchecked Sendable {
                let loading: AVAssetResourceLoadingRequest
                let data: AVAssetResourceLoadingDataRequest
                init(_ loading: AVAssetResourceLoadingRequest, _ data: AVAssetResourceLoadingDataRequest) {
                    self.loading = loading
                    self.data = data
                }
            }
            let boxed = BoxedRequest(request, dataRequest)

            do {
                let worker = Task.detached(priority: .userInitiated) {
                    var cursor = startOffset
                    try await LAADriveDirectStream.stream(grant: currentGrant, from: startOffset, to: fetchEnd) { chunk in
                        let chunkStart = cursor
                        cursor += Int64(chunk.count)
                        // Cache small probe windows, head prefix (<= 2 MiB), and tail window (last 512 KiB).
                        if isSmallProbe || chunkStart < LAADriveDirectStream.headCacheLimit || chunkStart >= tailStart {
                            LAADriveByteRangeCache.shared.store(key: cacheKey, start: chunkStart, data: chunk)
                        }
                        if chunkStart < requestEnd {
                            let room = Int(requestEnd - chunkStart)
                            let slice = chunk.count > room ? Data(chunk.prefix(room)) : chunk
                            if !slice.isEmpty {
                                DispatchQueue.main.async {
                                    guard !boxed.loading.isCancelled else { return }
                                    boxed.data.respond(with: slice)
                                }
                            }
                        }
                    }
                    // Drain any chunks queued on main before returning.
                    await MainActor.run {}
                }
                try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
            } catch LAADriveDirectError.unauthorized where !refreshed {
                refreshed = true
                guard let next = await directPlaybackGrant(refresh: true), next.size == grant.size else { throw LAADriveDirectError.unavailable }
                if let version = next.version, let resolvedVersion, version != resolvedVersion { throw LAADriveRangeError.versionChanged }
                grant = next
                continue
            } catch LAADriveDirectError.transient where stalls < 2 { }
            // A stream that ended short resumes from where it stopped.
            if max(dataRequest.requestedOffset, dataRequest.currentOffset) == offset { stalls += 1 } else { stalls = 0 }
            guard stalls <= 2 else { throw LAADriveDirectError.unavailable }
        }
    }

    private func fill(_ request: AVAssetResourceLoadingRequest) async throws {
        let dataRequest = request.dataRequest
        // AVFoundation's initial metadata probe needs zero round-trips when the
        // versioned listing already supplies size and type. Direct grant & head
        // prefetch warm in parallel from `open()`.
        if dataRequest == nil, studioPath == nil, resolvedVersion != nil, let info = request.contentInformationRequest,
           let size = item.size, size > 0 {
            info.contentType = UTType(mimeType: item.mimeType)?.identifier ?? UTType.data.identifier
            info.contentLength = size
            info.isByteRangeAccessSupported = true
            return
        }
        if let grant = await directPlaybackGrant() {
            do {
                try await fillDirect(request, grant: grant)
                directFailures = 0
                return
            } catch is CancellationError { throw CancellationError() }
            catch LAADriveRangeError.versionChanged { throw LAADriveRangeError.versionChanged }
            catch {
                // The rest of this request comes through the Bridge.
                directFailures += 1
                if directFailures >= 3 { directDisabled = true }
            }
            try Task.checkCancellation()
        }
        var offset = dataRequest.map { max($0.requestedOffset, $0.currentOffset) } ?? 0
        let requestedEnd: Int64
        if let dataRequest, !dataRequest.requestsAllDataToEndOfResource {
            let (end, overflow) = dataRequest.requestedOffset.addingReportingOverflow(Int64(dataRequest.requestedLength))
            guard !overflow else { throw LAADriveRangeError.invalidRange }
            requestedEnd = end
        } else { requestedEnd = Int64.max }
        var expectedTotal: Int64?
        var pending: [Int64: Task<LAADriveRangeResponse, Error>] = [:]
        defer { pending.values.forEach { $0.cancel() } }
        func fetch(_ start: Int64, _ length: Int, _ version: String?) async throws -> LAADriveRangeResponse {
            if let studioPath { return try await bridge.driveRange(path: studioPath, offset: start, length: length) }
            return try await LAADriveContent.range(item, offset: start, length: length, account: account, bridge: bridge, expectedVersion: version)
        }
        repeat {
            try Task.checkCancellation()
            let maximumPart = expectedTotal == nil ? min(256 * 1024, LAADriveContent.chunkSize) : LAADriveContent.chunkSize
            let remaining = requestedEnd == Int64.max ? maximumPart :
                Int(min(Int64(maximumPart), max(1, requestedEnd - offset)))
            let result: LAADriveRangeResponse
            if let task = pending[offset] {
                result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
                pending.removeValue(forKey: offset)
            } else { result = try await fetch(offset, remaining, resolvedVersion) }
            try Task.checkCancellation()
            if studioPath == nil {
                if let version = result.version {
                    guard resolvedVersion == nil || resolvedVersion == version else { throw LAADriveRangeError.versionChanged }
                    resolvedVersion = version
                } else if resolvedVersion != nil { throw LAADriveRangeError.versionChanged }
            }
            guard expectedTotal == nil || expectedTotal == result.total else { throw LAADriveRangeError.invalidRange }
            expectedTotal = result.total
            if let info = request.contentInformationRequest {
                info.contentType = UTType(mimeType: result.mimeType ?? item.mimeType)?.identifier ?? UTType.data.identifier
                info.contentLength = result.total
                info.isByteRangeAccessSupported = true
            }
            guard let dataRequest else { return }
            dataRequest.respond(with: result.data)
            offset += Int64(result.data.count)
            // A sliding window keeps at most 4 MiB in flight per AVFoundation
            // request. Each part still validates fresh permission and version.
            // The first response stays small; canceled seeks cancel this window.
            let end = min(requestedEnd, result.total)
            var next = offset
            while pending.count < 8 && next < end {
                let length = Int(min(Int64(LAADriveContent.chunkSize), end - next))
                if pending[next] == nil {
                    let start = next, version = resolvedVersion
                    pending[start] = Task { try await fetch(start, length, version) }
                }
                next += Int64(length)
            }
        } while offset < min(requestedEnd, expectedTotal ?? 0)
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
                    Button(String("Retry")) { owner.playback.retry() }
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
