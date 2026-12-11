#if LAA_BUILD
import Foundation
import UIKit

/// A Bridge grant to play one Drive audio or video file straight from Google:
/// the Drive API media URL and a token limited to drive.readonly (about an
/// hour). Playback bytes then never pass through the Mac running the Bridge.
struct LAADriveStreamGrant: Decodable, Equatable, Sendable {
    let url: URL
    let token: String
    let expiresIn: Int
    let size: Int64
    let mimeType: String
    let version: String?

    private static let allowedHosts: Set<String> = ["www.googleapis.com"]

    func isValid(for id: String) -> Bool {
        guard url.scheme == "https", let host = url.host, Self.allowedHosts.contains(host), url.port == nil,
              url.user == nil, url.password == nil, url.path == "/drive/v3/files/\(id)",
              !token.isEmpty, token.utf8.count <= 4096, !token.contains(where: \.isWhitespace),
              (60...4000).contains(expiresIn), size > 0,
              mimeType.hasPrefix("video/") || mimeType.hasPrefix("audio/") else { return false }
        return version.map(LAADrivePaths.validVersion) ?? true
    }
}

enum LAADriveDirectError: Error, Equatable {
    /// Google refused the token (expired or revoked): ask the Bridge again.
    case unauthorized
    /// A dropped connection or a server error: resume from the current offset.
    case transient
    /// Anything else: let the Bridge serve the rest.
    case unavailable
}

extension LAABridgeClient {
    func driveStreamGrant(id: String, account: LAADriveAccountID, credentials: LAABridgeCredentials) async throws -> LAADriveStreamGrant {
        let path = try LAADrivePaths.stream(id, account: account)
        let response: LAABridgeResponse<LAADriveStreamGrant> = try await request(method: "GET", path: path,
                                                                                credentials: credentials, timeout: 15)
        guard response.data.isValid(for: id) else { throw LAABridgeError.invalidResponse }
        return response.data
    }
}

/// Shared thread-safe in-memory cache of direct Google stream grants so
/// reopening a video or switching between items avoids redundant Bridge grant
/// round-trips while keeping tokens strictly in RAM.
final class LAADriveStreamGrantCache: @unchecked Sendable {
    struct Key: Hashable, Sendable {
        let revision: Int
        let account: LAADriveAccountID
        let id: String
    }

    private struct Entry {
        let grant: LAADriveStreamGrant
        let expiresAt: Date
        var lastUsed: UInt64
    }

    static let shared = LAADriveStreamGrantCache()

    private let lock = NSLock()
    private let capacity: Int
    private var entries: [Key: Entry] = [:]
    private var inflight: [Key: Task<LAADriveStreamGrant, Error>] = [:]
    private var tick: UInt64 = 0

    init(capacity: Int = 64) {
        self.capacity = max(1, capacity)
    }

    func grant(for key: Key, minRemainingSeconds: TimeInterval = 120) -> LAADriveStreamGrant? {
        lock.withLock {
            guard var entry = entries[key] else { return nil }
            guard entry.expiresAt.timeIntervalSinceNow > minRemainingSeconds else {
                entries.removeValue(forKey: key)
                return nil
            }
            tick &+= 1
            entry.lastUsed = tick
            entries[key] = entry
            return entry.grant
        }
    }

    func store(_ grant: LAADriveStreamGrant, for key: Key) {
        let expiry = Date().addingTimeInterval(TimeInterval(grant.expiresIn))
        lock.withLock {
            tick &+= 1
            entries[key] = Entry(grant: grant, expiresAt: expiry, lastUsed: tick)
            while entries.count > capacity, let oldest = entries.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key {
                entries.removeValue(forKey: oldest)
            }
        }
    }

    /// Coalesces concurrent `/stream` grant requests for the same `(revision, account, id)`
    /// so speculative UI prefetching (e.g. from Decision preview or Drive detail)
    /// and player startup share a single Bridge round-trip.
    func grantOrFetch(
        for key: Key,
        refresh: Bool = false,
        fetcher: @escaping @Sendable () async throws -> LAADriveStreamGrant
    ) async throws -> LAADriveStreamGrant {
        if !refresh, let cached = grant(for: key) { return cached }
        if refresh { invalidate(key) }
        let task: Task<LAADriveStreamGrant, Error> = lock.withLock {
            if !refresh, let existing = inflight[key] { return existing }
            let created = Task<LAADriveStreamGrant, Error> {
                try await fetcher()
            }
            inflight[key] = created
            return created
        }
        do {
            let fetched = try await task.value
            lock.withLock {
                if inflight[key] == task { inflight.removeValue(forKey: key) }
            }
            store(fetched, for: key)
            return fetched
        } catch {
            lock.withLock {
                if inflight[key] == task { inflight.removeValue(forKey: key) }
            }
            throw error
        }
    }

    /// Fire-and-forget grant warmup from UI surfaces that know a Drive media ID
    /// before mounting `LAADrivePlayer`.
    @MainActor
    func prefetch(id: String, account: LAADriveAccountID, bridge: LAABridgeSession) {
        guard LAADriveData.available(bridge) else { return }
        let key = Key(revision: bridge.revision, account: account, id: id)
        if grant(for: key) != nil { return }
        Task(priority: .userInitiated) {
            _ = try? await self.grantOrFetch(for: key) {
                try await bridge.driveStreamGrant(id: id, account: account)
            }
        }
    }

    func invalidate(_ key: Key) {
        lock.withLock {
            _ = entries.removeValue(forKey: key)
            _ = inflight.removeValue(forKey: key)
        }
    }

    func removeAll() {
        lock.withLock {
            entries.removeAll()
            inflight.values.forEach { $0.cancel() }
            inflight.removeAll()
        }
    }
}

/// Top-level ISO BMFF (MP4 / MOV) box scanner for detecting faststart vs
/// tail-`moov` layouts without buffering the full file. Correctly handles
/// 32-bit standard sizes, 64-bit extended `largesize` (`size == 1`), and
/// to-EOF boxes (`size == 0`).
enum LAAMP4Layout: Equatable, Sendable {
    /// `moov` (or fragmented `moof`) appears before `mdat` inside the head window.
    case fastStart
    /// `mdat` precedes `moov` and its exact end precedes EOF: `offset..<offset+length`
    /// targets the trailing `moov` atom directly without guessing.
    case tailMoov(offset: Int64, length: Int64)
    /// Non-MP4 container, truncated box header, or indeterminate layout.
    case unknown
}

enum LAAMP4BoxScanner {
    /// Maximum speculative tail prefetch window for non-faststart `moov` atoms.
    static let maxTailPrefetchBytes: Int64 = 4 * 1024 * 1024

    static func inspect(headData: Data, fileSize: Int64) -> LAAMP4Layout {
        guard fileSize > 16, headData.count >= 8 else { return .unknown }
        var offset: Int64 = 0
        var sawFtypOrStyp = false
        var scannedBoxes = 0
        while offset + 8 <= Int64(headData.count), scannedBoxes < 64 {
            scannedBoxes += 1
            let headerStart = Int(offset)
            let rawSize = readUInt32BE(headData, at: headerStart)
            let boxType = readFourCC(headData, at: headerStart + 4)
            let boxSize: Int64
            let headerLength: Int64
            if rawSize == 1 {
                guard offset + 16 <= Int64(headData.count) else { return .unknown }
                let ext = readUInt64BE(headData, at: headerStart + 8)
                guard ext >= 16, ext <= UInt64(Int64.max) else { return .unknown }
                boxSize = Int64(ext)
                headerLength = 16
            } else if rawSize == 0 {
                boxSize = fileSize - offset
                headerLength = 8
            } else {
                guard rawSize >= 8 else { return .unknown }
                boxSize = Int64(rawSize)
                headerLength = 8
            }
            guard boxSize >= headerLength else { return .unknown }

            if boxType == "ftyp" || boxType == "styp" {
                sawFtypOrStyp = true
            } else if !sawFtypOrStyp && scannedBoxes == 1 {
                // First box in an ISO BMFF / QuickTime stream is typically ftyp/styp/wide/free/skip/mdat/moov.
                let recognized = ["free", "skip", "wide", "uuid", "moov", "mdat", "moof", "sidx", "pdin"].contains(boxType)
                if !recognized { return .unknown }
            }

            if boxType == "moov" || boxType == "moof" {
                return .fastStart
            }

            let (nextOffset, overflow) = offset.addingReportingOverflow(boxSize)
            if overflow || nextOffset > fileSize { return .unknown }

            if boxType == "mdat" {
                // `mdat` precedes `moov`: if bytes follow `mdat`, `moov` lives at `nextOffset`.
                if nextOffset < fileSize {
                    let remaining = fileSize - nextOffset
                    return .tailMoov(offset: nextOffset, length: min(remaining, maxTailPrefetchBytes))
                }
                return .unknown
            }

            offset = nextOffset
        }
        return .unknown
    }

    private static func readUInt32BE(_ data: Data, at index: Int) -> UInt32 {
        let base = data.startIndex + index
        return (UInt32(data[base]) << 24)
            | (UInt32(data[base + 1]) << 16)
            | (UInt32(data[base + 2]) << 8)
            | UInt32(data[base + 3])
    }

    private static func readUInt64BE(_ data: Data, at index: Int) -> UInt64 {
        let hi = UInt64(readUInt32BE(data, at: index))
        let lo = UInt64(readUInt32BE(data, at: index + 4))
        return (hi << 32) | lo
    }

    private static func readFourCC(_ data: Data, at index: Int) -> String {
        let base = data.startIndex + index
        return String(decoding: data[base..<(base + 4)], as: UTF8.self)
    }
}

/// Bounded in-memory byte-range cache for Drive video playback. Stores chunks
/// in capped contiguous segments (amortized O(1) append without O(N^2) segment
/// copies), pins head and tail windows, caches recent mid-video playback for
/// instant back-scrubbing, and evicts on OS memory warnings.
final class LAADriveByteRangeCache: @unchecked Sendable {
    struct Key: Hashable, Sendable {
        let account: LAADriveAccountID
        let id: String
        let version: String
    }

    private struct Segment {
        var start: Int64
        var data: Data
        var lastUsed: UInt64
        var end: Int64 { start + Int64(data.count) }
    }

    private struct FileEntry {
        var segments: [Segment] = []
        var totalBytes: Int = 0
        var lastUsed: UInt64 = 0
        var fileSize: Int64? = nil
    }

    static let shared: LAADriveByteRangeCache = {
        let cache = LAADriveByteRangeCache()
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak cache] _ in
            cache?.removeAll()
        }
        return cache
    }()

    /// Maximum single-segment allocation (512 KiB) so streaming appends are O(1)
    /// and mid-video eviction is fine-grained.
    private static let maxSegmentBytes = 512 * 1024

    private let lock = NSLock()
    private let maxTotalBytes: Int
    private let maxBytesPerFile: Int
    private var files: [Key: FileEntry] = [:]
    private var totalBytes = 0
    private var tick: UInt64 = 0

    init(maxTotalBytes: Int = 64 * 1024 * 1024, maxBytesPerFile: Int = 32 * 1024 * 1024) {
        self.maxTotalBytes = max(64 * 1024, maxTotalBytes)
        self.maxBytesPerFile = max(64 * 1024, min(maxTotalBytes, maxBytesPerFile))
    }

    /// Returns the longest contiguous cached prefix starting at `offset`, up to `maxLength`.
    /// Seamlessly stitches across adjacent 512 KiB segments.
    func read(key: Key, offset: Int64, maxLength: Int) -> Data? {
        guard offset >= 0, maxLength > 0 else { return nil }
        return lock.withLock {
            guard var entry = files[key], !entry.segments.isEmpty else { return nil }
            // Binary search for the first segment with seg.end > offset.
            var low = 0
            var high = entry.segments.count
            while low < high {
                let mid = (low + high) / 2
                if entry.segments[mid].end <= offset {
                    low = mid + 1
                } else {
                    high = mid
                }
            }
            guard low < entry.segments.count, entry.segments[low].start <= offset else { return nil }

            tick &+= 1
            let currentTick = tick
            entry.lastUsed = currentTick

            let first = entry.segments[low]
            let firstLocal = Int(offset - first.start)
            let firstAvailable = first.data.count - firstLocal
            if firstAvailable >= maxLength || low + 1 >= entry.segments.count || entry.segments[low + 1].start != first.end {
                let take = min(maxLength, firstAvailable)
                guard take > 0 else { return nil }
                entry.segments[low].lastUsed = currentTick
                files[key] = entry
                return first.data.subdata(in: firstLocal..<(firstLocal + take))
            }

            // Stitch contiguous segments up to maxLength.
            var assembled = Data()
            var cursor = offset
            var remaining = maxLength
            var index = low
            while index < entry.segments.count, remaining > 0 {
                let seg = entry.segments[index]
                guard seg.start <= cursor, seg.end > cursor else { break }
                let localStart = Int(cursor - seg.start)
                let take = min(remaining, seg.data.count - localStart)
                if assembled.isEmpty { assembled.reserveCapacity(min(maxLength, take * 2)) }
                assembled.append(seg.data[seg.data.startIndex.advanced(by: localStart)..<seg.data.startIndex.advanced(by: localStart + take)])
                entry.segments[index].lastUsed = currentTick
                cursor += Int64(take)
                remaining -= take
                index += 1
            }
            files[key] = entry
            return assembled.isEmpty ? nil : assembled
        }
    }

    /// Stores `data` starting at `start` using capped contiguous segments (O(1) append),
    /// pinning head and tail windows during per-file LRU eviction.
    func store(key: Key, start: Int64, data: Data, fileSize: Int64? = nil) {
        guard start >= 0, !data.isEmpty, data.count <= maxBytesPerFile else { return }
        lock.withLock {
            var entry = files[key] ?? FileEntry()
            if let fileSize, fileSize > 0 { entry.fileSize = fileSize }
            let previousFileBytes = entry.totalBytes
            tick &+= 1
            let currentTick = tick

            // Split incoming write into <= maxSegmentBytes chunks so every segment stays bounded.
            var chunkOffset = 0
            var newestStart = start
            while chunkOffset < data.count {
                let pieceStart = start + Int64(chunkOffset)
                let pieceLen = min(Self.maxSegmentBytes, data.count - chunkOffset)
                let piece: Data
                if chunkOffset == 0 && pieceLen == data.count {
                    piece = data
                } else {
                    piece = data.subdata(in: chunkOffset..<(chunkOffset + pieceLen))
                }
                newestStart = pieceStart
                insertPiece(&entry.segments, start: pieceStart, data: piece, tick: currentTick)
                chunkOffset += pieceLen
            }

            // Enforce per-file budget, preferring to evict oldest mid-video segments
            // while pinning head (< 2 MiB) and tail (last 2 MiB) whenever possible.
            var fileBytes = entry.segments.reduce(0) { $0 + $1.data.count }
            let tailPinStart = entry.fileSize.map { max(LAADriveDirectStream.headCacheLimit, $0 - 2 * 1024 * 1024) }
            while fileBytes > maxBytesPerFile, entry.segments.count > 1 {
                let isPinned: (Segment) -> Bool = { seg in
                    if seg.start == newestStart { return true }
                    if seg.start < LAADriveDirectStream.headCacheLimit { return true }
                    if let tailPinStart, seg.end > tailPinStart { return true }
                    return false
                }
                let victimIndex = entry.segments.indices
                    .filter { !isPinned(entry.segments[$0]) }
                    .min(by: { entry.segments[$0].lastUsed < entry.segments[$1].lastUsed })
                    ?? entry.segments.indices
                        .filter { entry.segments[$0].start != newestStart && entry.segments[$0].start != 0 }
                        .min(by: { entry.segments[$0].lastUsed < entry.segments[$1].lastUsed })
                    ?? entry.segments.indices
                        .filter { entry.segments[$0].start != newestStart }
                        .min(by: { entry.segments[$0].lastUsed < entry.segments[$1].lastUsed })
                guard let dropIndex = victimIndex else { break }
                fileBytes -= entry.segments[dropIndex].data.count
                entry.segments.remove(at: dropIndex)
            }

            entry.totalBytes = fileBytes
            entry.lastUsed = currentTick
            files[key] = entry
            totalBytes += (fileBytes - previousFileBytes)

            while totalBytes > maxTotalBytes,
                  let victim = files.filter({ $0.key != key }).min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key {
                totalBytes -= files[victim]?.totalBytes ?? 0
                files.removeValue(forKey: victim)
            }
        }
    }

    private func insertPiece(_ segments: inout [Segment], start: Int64, data: Data, tick: UInt64) {
        let end = start + Int64(data.count)
        // Binary search for insertion index (first segment with seg.end >= start).
        var low = 0
        var high = segments.count
        while low < high {
            let mid = (low + high) / 2
            if segments[mid].end < start {
                low = mid + 1
            } else {
                high = mid
            }
        }

        // Fast path: exact tail append onto segments[low] with room under maxSegmentBytes
        // and no overlap with segments[low + 1].
        if low < segments.count,
           segments[low].end == start,
           segments[low].data.count + data.count <= Self.maxSegmentBytes,
           (low + 1 >= segments.count || segments[low + 1].start >= end) {
            segments[low].data.append(data)
            segments[low].lastUsed = tick
            return
        }

        // Fast path: non-overlapping insert between segments[low - 1] and segments[low].
        if low >= segments.count || segments[low].start >= end {
            var copy = Data()
            copy.reserveCapacity(min(Self.maxSegmentBytes, max(data.count, 128 * 1024)))
            copy.append(data)
            segments.insert(Segment(start: start, data: copy, lastUsed: tick), at: low)
            return
        }

        // General path: trim or replace any strictly overlapping segments without O(N^2) giant merges.
        var replaceEnd = low
        var prefixKeep: Segment?
        var suffixKeep: Segment?
        while replaceEnd < segments.count, segments[replaceEnd].start < end {
            let existing = segments[replaceEnd]
            if existing.start < start {
                let keepLen = Int(start - existing.start)
                prefixKeep = Segment(start: existing.start, data: existing.data.prefix(keepLen), lastUsed: existing.lastUsed)
            }
            if existing.end > end {
                let dropLen = Int(end - existing.start)
                suffixKeep = Segment(start: end, data: existing.data.subdata(in: dropLen..<existing.data.count), lastUsed: existing.lastUsed)
            }
            replaceEnd += 1
        }
        var replacement: [Segment] = []
        if let prefixKeep { replacement.append(prefixKeep) }
        replacement.append(Segment(start: start, data: data, lastUsed: tick))
        if let suffixKeep { replacement.append(suffixKeep) }
        segments.replaceSubrange(low..<replaceEnd, with: replacement)
    }

    func removeAll() {
        lock.withLock {
            files.removeAll()
            totalBytes = 0
        }
    }

    var cachedByteCount: Int { lock.withLock { totalBytes } }
}

enum LAADriveDirectStream {
    /// Minimum coalesced range window for small AVFoundation header/tail probes.
    static let probeWindowBytes: Int64 = 512 * 1024
    /// Maximum head prefix cached per video for instant re-probes and re-opens.
    static let headCacheLimit: Int64 = 2 * 1024 * 1024
    /// Tail window cached for non-faststart MP4 `moov` atoms.
    static let tailCacheLimit: Int64 = 512 * 1024
    /// Ranges larger than 2 MiB use a paired 2-stream sliding window (empirically
    /// doubles Google Drive throughput without hitting >2-stream throttling).
    static let parallelThresholdBytes: Int64 = 2 * 1024 * 1024
    /// Per-segment byte size for paired 2-stream downloads (bounds lookahead RAM to <= 2 MiB).
    static let parallelChunkBytes: Int64 = 2 * 1024 * 1024

    /// No cache, no cookies: the token travels only in this request's header.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }()

    private enum Event: Sendable { case response(HTTPURLResponse), data(Data) }

    /// Progressive batching: flushes the very first 16 KiB immediately so
    /// AVFoundation can parse MP4 atoms and decode the first frame with minimal
    /// latency, then widens batches to 64 KiB and 128 KiB for low-overhead playback.
    private final class Loader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let continuation: AsyncThrowingStream<Event, Error>.Continuation
        private let requestedLength: Int64
        private var flushCount = 0
        private var buffer = Data()

        init(_ continuation: AsyncThrowingStream<Event, Error>.Continuation, requestedLength: Int64) {
            self.continuation = continuation
            self.requestedLength = requestedLength
        }

        private var currentFlushThreshold: Int {
            let cap = Int(min(requestedLength, Int64(128 * 1024)))
            switch flushCount {
            case 0: return min(cap, 16 * 1024)
            case 1: return min(cap, 64 * 1024)
            default: return min(cap, 128 * 1024)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let http = response as? HTTPURLResponse else {
                continuation.finish(throwing: LAADriveDirectError.unavailable)
                completionHandler(.cancel)
                return
            }
            continuation.yield(.response(http))
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            buffer.append(data)
            guard buffer.count >= currentFlushThreshold else { return }
            flushCount += 1
            continuation.yield(.data(buffer))
            buffer = Data()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if !buffer.isEmpty { continuation.yield(.data(buffer)); buffer = Data() }
            if let error { continuation.finish(throwing: error) } else { continuation.finish() }
        }

        /// Google may hand the download to its content host; never carry the
        /// token anywhere else.
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            guard let url = request.url, url.scheme == "https", url.port == nil, url.user == nil,
                  let host = url.host, ["www.googleapis.com", "content.googleapis.com", "drive.usercontent.google.com"].contains(host),
                  let original = task.originalRequest else {
                completionHandler(nil)
                return
            }
            var next = request
            next.setValue(original.value(forHTTPHeaderField: "Authorization"), forHTTPHeaderField: "Authorization")
            next.setValue(original.value(forHTTPHeaderField: "Range"), forHTTPHeaderField: "Range")
            completionHandler(next)
        }
    }

    /// Streams bytes `from..<to` of the grant's media into `deliver`, in order.
    /// Runs completely off the main actor; returns early without throwing on cancellation.
    /// Ranges above `parallelThresholdBytes` use a continuous 2-slot sliding pipeline:
    /// segment 0 streams progressively while segment 1 downloads concurrently; as soon as
    /// each segment finishes, the next segment launches immediately before draining the
    /// buffered segment, eliminating the stop-and-wait RTT stall every 4 MiB while
    /// keeping lookahead RAM bounded to <= 2 MiB.
    static func stream(grant: LAADriveStreamGrant, from: Int64, to: Int64,
                       session: URLSession = Self.session, deliver: (Data) -> Void) async throws {
        guard from >= 0, from < to, to <= grant.size else { throw LAADriveDirectError.unavailable }
        if to - from <= parallelThresholdBytes {
            try await streamSingle(grant: grant, from: from, to: to, session: session, deliver: deliver)
            return
        }

        let chunkSize = parallelChunkBytes
        let firstEnd = min(to, from + chunkSize)
        var nextStart = firstEnd
        var inflight: (start: Int64, end: Int64, task: Task<Data, Error>)? = nil

        func launchNext() -> (start: Int64, end: Int64, task: Task<Data, Error>)? {
            guard nextStart < to, !Task.isCancelled else { return nil }
            let segStart = nextStart
            let segEnd = min(to, segStart + chunkSize)
            nextStart = segEnd
            let task = Task(priority: .userInitiated) {
                try await downloadSegment(grant: grant, from: segStart, to: segEnd, session: session)
            }
            return (segStart, segEnd, task)
        }

        inflight = launchNext()
        defer { inflight?.task.cancel() }

        // Stream segment 0 progressively for immediate first-byte delivery while segment 1 prefetches.
        var deliveredFirst: Int64 = 0
        do {
            try await withTaskCancellationHandler {
                try await streamSingle(grant: grant, from: from, to: firstEnd, session: session) { chunk in
                    deliveredFirst += Int64(chunk.count)
                    deliver(chunk)
                }
            } onCancel: {
                inflight?.task.cancel()
            }
        } catch {
            inflight?.task.cancel()
            throw error
        }
        if Task.isCancelled { return }
        guard from + deliveredFirst >= firstEnd else { return }

        // Continuous 2-slot sliding loop: the instant one segment finishes, launch the
        // next segment BEFORE awaiting the already-running segment so 2 HTTP ranges stay
        // saturated end-to-end with zero stop-and-wait RTT gaps.
        while let current = inflight {
            if Task.isCancelled { current.task.cancel(); return }
            let upcoming = launchNext()
            let buffered: Data
            do {
                buffered = try await withTaskCancellationHandler {
                    try await current.task.value
                } onCancel: {
                    current.task.cancel()
                    upcoming?.task.cancel()
                }
            } catch {
                upcoming?.task.cancel()
                throw error
            }
            if Task.isCancelled {
                upcoming?.task.cancel()
                return
            }

            let expectedCount = Int(current.end - current.start)
            var sliceOffset = 0
            let sliceStep = 128 * 1024
            while sliceOffset < buffered.count {
                if Task.isCancelled {
                    upcoming?.task.cancel()
                    return
                }
                let sliceEnd = min(buffered.count, sliceOffset + sliceStep)
                deliver(buffered.subdata(in: sliceOffset..<sliceEnd))
                sliceOffset = sliceEnd
            }
            guard buffered.count >= expectedCount else {
                upcoming?.task.cancel()
                return
            }
            inflight = upcoming
        }
    }

    private static func downloadSegment(grant: LAADriveStreamGrant, from: Int64, to: Int64, session: URLSession) async throws -> Data {
        var collected = Data()
        collected.reserveCapacity(Int(to - from))
        try await streamSingle(grant: grant, from: from, to: to, session: session) { chunk in
            collected.append(chunk)
        }
        return collected
    }

    private static func streamSingle(grant: LAADriveStreamGrant, from: Int64, to: Int64,
                                     session: URLSession, deliver: (Data) -> Void) async throws {
        guard from >= 0, from < to, to <= grant.size else { throw LAADriveDirectError.unavailable }
        var request = URLRequest(url: grant.url)
        request.setValue("Bearer \(grant.token)", forHTTPHeaderField: "Authorization")
        request.setValue("bytes=\(from)-\(to - 1)", forHTTPHeaderField: "Range")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let events = AsyncThrowingStream<Event, Error> { continuation in
            let loader = Loader(continuation, requestedLength: to - from)
            let task = session.dataTask(with: request)
            task.delegate = loader
            continuation.onTermination = { _ in task.cancel() }
            task.resume()
        }
        var expected = from
        var validated = false
        do {
            for try await event in events {
                if Task.isCancelled { return }
                switch event {
                case .response(let http):
                    switch http.statusCode {
                    case 206:
                        guard let header = http.value(forHTTPHeaderField: "Content-Range"),
                              let range = LAABridgeClient.parseDriveRange(header), range.start == from,
                              range.total == grant.size, range.end < to else { throw LAADriveDirectError.unavailable }
                    case 200 where from == 0 && to == grant.size:
                        break
                    case 401, 403:
                        throw LAADriveDirectError.unauthorized
                    case 408, 429, 500...599:
                        throw LAADriveDirectError.transient
                    default:
                        throw LAADriveDirectError.unavailable
                    }
                    validated = true
                case .data(let chunk):
                    guard validated else { throw LAADriveDirectError.unavailable }
                    let room = to - expected
                    let piece = Int64(chunk.count) > room ? chunk.prefix(Int(room)) : chunk
                    if !piece.isEmpty { deliver(piece) }
                    expected += Int64(piece.count)
                    if expected >= to { return }
                }
            }
        } catch let error as URLError {
            if error.code == .cancelled || Task.isCancelled { return }
            throw LAADriveDirectError.transient
        }
        if Task.isCancelled { return }
        guard validated else { throw LAADriveDirectError.unavailable }
    }
}
#endif
