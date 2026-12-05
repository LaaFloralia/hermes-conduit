#if LAA_BUILD
import Foundation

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

    func invalidate(_ key: Key) {
        lock.withLock { _ = entries.removeValue(forKey: key) }
    }

    func removeAll() {
        lock.withLock { entries.removeAll() }
    }
}

/// Bounded in-memory byte-range cache for Drive video playback. Coalesces
/// AVFoundation's small header (`bytes=0-1`, `bytes=0-65535`) and non-faststart
/// MP4 tail `moov` probes into a single network fetch and makes re-opens or
/// seeks back to buffered regions instantaneous.
final class LAADriveByteRangeCache: @unchecked Sendable {
    struct Key: Hashable, Sendable {
        let account: LAADriveAccountID
        let id: String
        let version: String
    }

    private struct Segment {
        var start: Int64
        var data: Data
        var end: Int64 { start + Int64(data.count) }
    }

    private struct FileEntry {
        var segments: [Segment] = []
        var totalBytes: Int = 0
        var lastUsed: UInt64 = 0
    }

    static let shared = LAADriveByteRangeCache()

    private let lock = NSLock()
    private let maxTotalBytes: Int
    private let maxBytesPerFile: Int
    private var files: [Key: FileEntry] = [:]
    private var totalBytes = 0
    private var tick: UInt64 = 0

    init(maxTotalBytes: Int = 24 * 1024 * 1024, maxBytesPerFile: Int = 6 * 1024 * 1024) {
        self.maxTotalBytes = max(64 * 1024, maxTotalBytes)
        self.maxBytesPerFile = max(64 * 1024, min(maxTotalBytes, maxBytesPerFile))
    }

    /// Returns the longest contiguous cached prefix starting at `offset`, up to `maxLength`.
    func read(key: Key, offset: Int64, maxLength: Int) -> Data? {
        guard offset >= 0, maxLength > 0 else { return nil }
        return lock.withLock {
            guard var entry = files[key] else { return nil }
            for seg in entry.segments where offset >= seg.start && offset < seg.end {
                let localStart = Int(offset - seg.start)
                let available = seg.data.count - localStart
                let take = min(maxLength, available)
                guard take > 0 else { return nil }
                tick &+= 1
                entry.lastUsed = tick
                files[key] = entry
                return seg.data.subdata(in: localStart..<(localStart + take))
            }
            return nil
        }
    }

    /// Stores `data` starting at `start`, merging adjacent/overlapping segments
    /// and evicting least-recently-used entries to stay strictly within budget.
    func store(key: Key, start: Int64, data: Data) {
        guard start >= 0, !data.isEmpty, data.count <= maxBytesPerFile else { return }
        lock.withLock {
            var entry = files[key] ?? FileEntry()
            let previousFileBytes = entry.totalBytes

            var merged = Segment(start: start, data: data)
            var kept: [Segment] = []
            kept.reserveCapacity(entry.segments.count + 1)

            for seg in entry.segments {
                if seg.end < merged.start || seg.start > merged.end {
                    kept.append(seg)
                    continue
                }
                // Merge overlapping or touching segments.
                let newStart = min(seg.start, merged.start)
                let newEnd = max(seg.end, merged.end)
                let span = Int(newEnd - newStart)
                if span > maxBytesPerFile {
                    // Too big to merge cleanly: keep the newer segment.
                    continue
                }
                var combined = Data(count: span)
                combined.withUnsafeMutableBytes { dst in
                    guard let base = dst.baseAddress else { return }
                    seg.data.withUnsafeBytes { src in
                        if let srcBase = src.baseAddress {
                            memcpy(base.advanced(by: Int(seg.start - newStart)), srcBase, seg.data.count)
                        }
                    }
                    merged.data.withUnsafeBytes { src in
                        if let srcBase = src.baseAddress {
                            memcpy(base.advanced(by: Int(merged.start - newStart)), srcBase, merged.data.count)
                        }
                    }
                }
                merged = Segment(start: newStart, data: combined)
            }
            kept.append(merged)
            kept.sort { $0.start < $1.start }

            // Bound per-file storage while keeping head (start == 0) and newest segment.
            var fileBytes = kept.reduce(0) { $0 + $1.data.count }
            while fileBytes > maxBytesPerFile, kept.count > 1 {
                if let dropIndex = kept.indices.first(where: { kept[$0].start != merged.start && kept[$0].start != 0 })
                    ?? kept.indices.first(where: { kept[$0].start != merged.start }) {
                    fileBytes -= kept[dropIndex].data.count
                    kept.remove(at: dropIndex)
                } else {
                    break
                }
            }

            tick &+= 1
            entry.segments = kept
            entry.totalBytes = fileBytes
            entry.lastUsed = tick
            files[key] = entry
            totalBytes += (fileBytes - previousFileBytes)

            while totalBytes > maxTotalBytes,
                  let victim = files.filter({ $0.key != key }).min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key {
                totalBytes -= files[victim]?.totalBytes ?? 0
                files.removeValue(forKey: victim)
            }
        }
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
    /// Ranges above `parallelThresholdBytes` use a paired 2-stream sliding window
    /// (streaming the current 2 MiB segment progressively while prefetching the next
    /// 2 MiB segment concurrently) to maximize Google Drive throughput with <= 2 MiB RAM.
    static func stream(grant: LAADriveStreamGrant, from: Int64, to: Int64,
                       session: URLSession = Self.session, deliver: (Data) -> Void) async throws {
        guard from >= 0, from < to, to <= grant.size else { throw LAADriveDirectError.unavailable }
        if to - from <= parallelThresholdBytes {
            try await streamSingle(grant: grant, from: from, to: to, session: session, deliver: deliver)
            return
        }
        var cursor = from
        let chunkSize = parallelChunkBytes
        while cursor < to {
            if Task.isCancelled { return }
            let firstEnd = min(to, cursor + chunkSize)
            let secondStart = firstEnd
            let secondEnd = min(to, secondStart + chunkSize)
            let lookahead: Task<Data, Error>? = secondStart < secondEnd
                ? Task { try await downloadSegment(grant: grant, from: secondStart, to: secondEnd, session: session) }
                : nil
            defer { lookahead?.cancel() }

            var deliveredFirst: Int64 = 0
            do {
                try await withTaskCancellationHandler {
                    try await streamSingle(grant: grant, from: cursor, to: firstEnd, session: session) { chunk in
                        deliveredFirst += Int64(chunk.count)
                        deliver(chunk)
                    }
                } onCancel: {
                    lookahead?.cancel()
                }
            } catch {
                lookahead?.cancel()
                throw error
            }
            if Task.isCancelled { return }
            guard cursor + deliveredFirst >= firstEnd else { return }
            cursor = firstEnd

            if let lookahead {
                let buffered = try await withTaskCancellationHandler {
                    try await lookahead.value
                } onCancel: {
                    lookahead.cancel()
                }
                if Task.isCancelled { return }
                let expectedSecond = Int(secondEnd - secondStart)
                var sliceOffset = 0
                let sliceStep = 128 * 1024
                while sliceOffset < buffered.count {
                    if Task.isCancelled { return }
                    let sliceEnd = min(buffered.count, sliceOffset + sliceStep)
                    deliver(buffered.subdata(in: sliceOffset..<sliceEnd))
                    sliceOffset = sliceEnd
                }
                guard buffered.count >= expectedSecond else { return }
                cursor = secondEnd
            }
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
