#if LAA_BUILD
import XCTest
import AVFoundation
@testable import Conduit

final class LAADrivePlaybackOptimizationTests: XCTestCase {
    // MARK: - MP4 Box Scanner

    private func makeBox(type: String, payloadSize: Int) -> Data {
        let total = UInt32(8 + payloadSize)
        var data = Data()
        data.append(contentsOf: withUnsafeBytes(of: total.bigEndian) { Array($0) })
        data.append(contentsOf: type.utf8.prefix(4))
        if payloadSize > 0 { data.append(Data(repeating: 0, count: payloadSize)) }
        return data
    }

    private func make64BitBoxHeader(type: String, totalSize: UInt64) -> Data {
        var data = Data()
        data.append(contentsOf: withUnsafeBytes(of: UInt32(1).bigEndian) { Array($0) })
        data.append(contentsOf: type.utf8.prefix(4))
        data.append(contentsOf: withUnsafeBytes(of: totalSize.bigEndian) { Array($0) })
        return data
    }

    func testMP4BoxScannerDetectsFastStartTailMoovAnd64BitLargeSize() {
        // 1. Standard faststart (`ftyp` + `moov` + `mdat`)
        var fastStart = makeBox(type: "ftyp", payloadSize: 16)
        fastStart.append(makeBox(type: "moov", payloadSize: 64))
        fastStart.append(makeBox(type: "mdat", payloadSize: 100))
        XCTAssertEqual(LAAMP4BoxScanner.inspect(headData: fastStart, fileSize: 100_000), .fastStart)

        // 2. Fragmented MP4 (`ftyp` + `moof`)
        var fragmented = makeBox(type: "ftyp", payloadSize: 12)
        fragmented.append(makeBox(type: "moof", payloadSize: 32))
        XCTAssertEqual(LAAMP4BoxScanner.inspect(headData: fragmented, fileSize: 50_000), .fastStart)

        // 3. Non-faststart (`ftyp` + `free` + `mdat` + trailing `moov` at exact mdat end)
        var nonFast = makeBox(type: "ftyp", payloadSize: 16) // 24 bytes
        nonFast.append(makeBox(type: "free", payloadSize: 8)) // 16 bytes -> offset 40
        // mdat header declaring 10_000_000 bytes (mdat ends at 10_000_040)
        var mdatHeader = Data()
        mdatHeader.append(contentsOf: withUnsafeBytes(of: UInt32(10_000_000).bigEndian) { Array($0) })
        mdatHeader.append(contentsOf: "mdat".utf8)
        nonFast.append(mdatHeader)
        let totalSize: Int64 = 10_850_040
        XCTAssertEqual(
            LAAMP4BoxScanner.inspect(headData: nonFast, fileSize: totalSize),
            .tailMoov(offset: 10_000_040, length: 850_000)
        )

        // 4. 64-bit extended `largesize` `mdat` (> 4 GiB) capped to maxTailPrefetchBytes
        var large = makeBox(type: "ftyp", payloadSize: 16) // 24 bytes
        let mdat64Size: UInt64 = 5_000_000_000
        large.append(make64BitBoxHeader(type: "mdat", totalSize: mdat64Size))
        let largeFileSize: Int64 = 5_010_000_024
        XCTAssertEqual(
            LAAMP4BoxScanner.inspect(headData: large, fileSize: largeFileSize),
            .tailMoov(offset: 5_000_000_024, length: LAAMP4BoxScanner.maxTailPrefetchBytes)
        )

        // 5. Non-MP4 payload returns .unknown
        XCTAssertEqual(LAAMP4BoxScanner.inspect(headData: Data("<html>not mp4</html>".utf8), fileSize: 4096), .unknown)
    }

    // MARK: - O(1) Segmented Byte-Range Cache

    func testByteRangeCacheStitchesAcrossSegmentsAndPinsHeadAndTail() {
        let cache = LAADriveByteRangeCache(maxTotalBytes: 4 * 1024 * 1024, maxBytesPerFile: 3 * 1024 * 1024)
        let key = LAADriveByteRangeCache.Key(account: .workspace, id: "vid-seg", version: "7")
        let fileSize: Int64 = 20 * 1024 * 1024

        // Write 1.5 MiB head in 64 KiB chunks (spans three 512 KiB internal segments).
        let headSize = 1536 * 1024
        let headPayload = Data((0..<headSize).map { UInt8(($0 * 17 + 3) & 0xFF) })
        var cursor = 0
        while cursor < headSize {
            let step = min(64 * 1024, headSize - cursor)
            cache.store(key: key, start: Int64(cursor), data: headPayload.subdata(in: cursor..<(cursor + step)), fileSize: fileSize)
            cursor += step
        }

        // Stitch read spanning across two 512 KiB segment boundaries.
        let stitched = cache.read(key: key, offset: 480 * 1024, maxLength: 600 * 1024)
        XCTAssertEqual(stitched?.count, 600 * 1024)
        XCTAssertEqual(stitched, headPayload.subdata(in: (480 * 1024)..<(1080 * 1024)))

        // Store tail segment and then stream 2.5 MiB of mid-video chunks to trigger per-file LRU eviction.
        let tailOffset = fileSize - 256 * 1024
        let tailData = Data(repeating: 0xAA, count: 256 * 1024)
        cache.store(key: key, start: tailOffset, data: tailData, fileSize: fileSize)

        for idx in 0..<10 {
            let midOffset = Int64(4 * 1024 * 1024 + idx * 256 * 1024)
            cache.store(key: key, start: midOffset, data: Data(repeating: UInt8(idx), count: 256 * 1024), fileSize: fileSize)
        }

        XCTAssertLessThanOrEqual(cache.cachedByteCount, 3 * 1024 * 1024)
        // Pinned head and tail must survive mid-video eviction.
        XCTAssertEqual(cache.read(key: key, offset: 0, maxLength: 1024), headPayload.prefix(1024))
        XCTAssertEqual(cache.read(key: key, offset: tailOffset, maxLength: 1024), tailData.prefix(1024))

        cache.removeAll()
        XCTAssertEqual(cache.cachedByteCount, 0)
    }

    // MARK: - Continuous 2-Slot Sliding Pipeline

    func testContinuousSlidingPipelineStreamsLargeRangeInExactOrder() async throws {
        // 8.5 MiB payload exercises 5 consecutive 2 MiB segments through the continuous sliding loop.
        let total = 8 * 1024 * 1024 + 512 * 1024
        let payload = Data((0..<total).map { UInt8(($0 * 13 + 5) & 0xFF) })
        SlidingRangeURLProtocol.configure(payload: payload)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SlidingRangeURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let grant = LAADriveStreamGrant(
            url: try XCTUnwrap(URL(string: "https://www.googleapis.com/drive/v3/files/sliding01?alt=media")),
            token: "tok-slide", expiresIn: 3500, size: Int64(total), mimeType: "video/mp4", version: "3"
        )
        var received = Data()
        received.reserveCapacity(total)
        try await LAADriveDirectStream.stream(grant: grant, from: 0, to: Int64(total), session: session) { chunk in
            received.append(chunk)
        }
        XCTAssertEqual(received.count, total)
        XCTAssertEqual(received, payload)
        XCTAssertEqual(SlidingRangeURLProtocol.recordedRanges.count, 5)
    }

    // MARK: - Grant Cache Coalescing

    func testStreamGrantCacheCoalescesConcurrentFetches() async throws {
        let cache = LAADriveStreamGrantCache(capacity: 8)
        let key = LAADriveStreamGrantCache.Key(revision: 1, account: .workspace, id: "coalesce01")
        let counter = AtomicCounter()
        let grant = LAADriveStreamGrant(
            url: try XCTUnwrap(URL(string: "https://www.googleapis.com/drive/v3/files/coalesce01?alt=media")),
            token: "tok-once", expiresIn: 3500, size: 4096, mimeType: "video/mp4", version: "1"
        )

        async let first = cache.grantOrFetch(for: key) {
            counter.increment()
            try await Task.sleep(for: .milliseconds(40))
            return grant
        }
        async let second = cache.grantOrFetch(for: key) {
            counter.increment()
            try await Task.sleep(for: .milliseconds(40))
            return grant
        }
        let (a, b) = try await (first, second)
        XCTAssertEqual(a, grant)
        XCTAssertEqual(b, grant)
        XCTAssertEqual(counter.value, 1, "Concurrent prefetches for the same file must share a single Bridge grant request")
    }

    // MARK: - Off-Main Resource Loader & Coordinator Stall/Retry

    @MainActor
    func testResourceLoaderUsesDedicatedOffMainQueue() throws {
        let bridge = LAABridgeSession()
        let data = Data("""
        {"id":"offmain01","name":"clip.mp4","mimeType":"video/mp4","kind":"file","size":4096,"version":"1","downloadable":true}
        """.utf8)
        let item = try JSONDecoder().decode(LAADriveItem.self, from: data)
        let player = LAADrivePlayer(item: item, account: .workspace, bridge: bridge)
        defer { player.close() }
        let asset = player.player.currentItem?.asset as? AVURLAsset
        XCTAssertNotNil(asset)
        XCTAssertNotNil(asset?.resourceLoader.delegateQueue)
        XCTAssertTrue(asset?.resourceLoader.delegateQueue !== DispatchQueue.main,
                      "AVAssetResourceLoaderDelegate must never run on DispatchQueue.main")
        XCTAssertEqual(player.player.currentItem?.preferredForwardBufferDuration, 3)
    }

    @MainActor
    func testPlaybackCoordinatorResetForRetryAndFailedToEndNotification() async throws {
        let player = AVPlayer()
        var resetCalls = 0
        var openCalls = 0
        let dummyURL = URL(fileURLWithPath: "/dev/null")
        let coordinator = LAADrivePlaybackCoordinator(
            player: player,
            identity: nil,
            startsBufferedPlayback: true,
            stallTimeoutSeconds: 10,
            openSource: {
                openCalls += 1
                let item = AVPlayerItem(asset: AVURLAsset(url: dummyURL))
                item.preferredForwardBufferDuration = 12
                player.replaceCurrentItem(with: item)
            },
            closeSource: { player.replaceCurrentItem(with: nil) },
            resetForRetry: { resetCalls += 1 },
            acquireAudio: {},
            releaseAudio: {}
        )
        defer { coordinator.stop() }
        coordinator.start(autoPlay: false)
        XCTAssertEqual(openCalls, 1)

        guard let item = player.currentItem else {
            XCTFail("Expected AVPlayerItem after start")
            return
        }

        // Playback stall resets adaptive forward buffer back to 3s for fast resume.
        NotificationCenter.default.post(name: AVPlayerItem.playbackStalledNotification, object: item)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(item.preferredForwardBufferDuration, 3)

        // Failed-to-play-to-end transitions cleanly into retryable failed state.
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: item)
        try await Task.sleep(for: .milliseconds(50))
        if case .failed = coordinator.state {
            // Expected
        } else {
            XCTFail("Expected .failed after failedToPlayToEndTimeNotification, got \(coordinator.state)")
        }

        // Explicit retry invokes resetForRetry before reopening.
        coordinator.retry()
        XCTAssertEqual(resetCalls, 1)
        XCTAssertEqual(openCalls, 2)
    }

    @MainActor
    func testFullScreenPresentationPreservesPlaybackAcrossInlineDisappearAndRestoresCleanly() async throws {
        let bridge = LAABridgeSession()
        let itemData = Data("""
        {"id":"fullscreen-video-1","name":"cinema.mp4","mimeType":"video/mp4","kind":"file","size":4096,"version":"1","downloadable":true}
        """.utf8)
        let item = try JSONDecoder().decode(LAADriveItem.self, from: itemData)
        let owner = LAADrivePlayerOwner(
            item: item,
            account: .workspace,
            bridge: bridge,
            studioPath: nil,
            autoPlay: false,
            fullScreenExitCleanupDelay: .milliseconds(60)
        )
        defer { owner.disappear() }

        owner.appear()
        XCTAssertNotNil(owner.source.player.currentItem)
        XCTAssertFalse(owner.isFullScreen)

        // Tapping maximize on iPhone notifies willBeginFullScreenPresentation BEFORE SwiftUI fires .onDisappear.
        owner.beginFullScreenPresentation()
        XCTAssertTrue(owner.isFullScreen)
        owner.disappear()
        // Playback MUST survive inline disappear while presented fullscreen!
        XCTAssertNotNil(owner.source.player.currentItem)

        // Cancelled interactive dismissal keeps fullscreen active and playback intact.
        owner.completeFullScreenDismissal(cancelled: true)
        XCTAssertTrue(owner.isFullScreen)
        XCTAssertNotNil(owner.source.player.currentItem)

        // Normal return to inline: dismissal completes, then SwiftUI delivers .onAppear shortly after.
        owner.completeFullScreenDismissal(cancelled: false)
        XCTAssertFalse(owner.isFullScreen)
        XCTAssertNotNil(owner.source.player.currentItem)
        owner.appear()
        try await Task.sleep(for: .milliseconds(100))
        // Returning to inline cancels deferred teardown and keeps the same player item alive.
        XCTAssertNotNil(owner.source.player.currentItem)

        // Entering fullscreen again and dismissing while the inline view never reappears tears down cleanly.
        owner.beginFullScreenPresentation()
        owner.disappear()
        XCTAssertNotNil(owner.source.player.currentItem)
        owner.completeFullScreenDismissal(cancelled: false)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertNil(owner.source.player.currentItem)
    }

    func testProgressiveFourSlotPipelineWritesThroughLookaheadChunksToCache() async throws {
        let totalSize = 8 * 1024 * 1024 + 512 * 1024
        var payload = Data(count: totalSize)
        payload.withUnsafeMutableBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in 0..<totalSize { bytes[i] = UInt8((i &* 31 &+ (i >> 11)) & 0xFF) }
        }
        SlidingRangeURLProtocol.configure(payload: payload)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SlidingRangeURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let grant = LAADriveStreamGrant(
            url: try XCTUnwrap(URL(string: "https://www.googleapis.com/drive/v3/files/wt-test?alt=media")),
            token: "test-token",
            expiresIn: 3600,
            size: Int64(totalSize),
            mimeType: "video/mp4",
            version: "v2"
        )

        let writeThroughBytes = AtomicInt64()
        var received = Data()
        received.reserveCapacity(totalSize)
        try await LAADriveDirectStream.stream(
            grant: grant,
            from: 0,
            to: Int64(totalSize),
            session: session,
            maxConcurrency: 4,
            onSegmentChunk: { _, chunk in
                writeThroughBytes.add(Int64(chunk.count))
            }
        ) { chunk in
            received.append(chunk)
        }

        XCTAssertEqual(received, payload)
        XCTAssertEqual(writeThroughBytes.value, Int64(totalSize))
        XCTAssertEqual(SlidingRangeURLProtocol.recordedRanges.count, 5)
    }
}

private final class AtomicInt64: @unchecked Sendable {
    private let lock = NSLock()
    private var total: Int64 = 0
    func add(_ delta: Int64) { lock.withLock { total += delta } }
    var value: Int64 { lock.withLock { total } }
}

private final class AtomicCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

private final class SlidingRangeURLProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var payload = Data()
    private static var ranges: [String] = []
    static var recordedRanges: [String] { lock.withLock { ranges } }
    static func configure(payload: Data) {
        lock.withLock {
            self.payload = payload
            self.ranges = []
        }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let rangeHeader = request.value(forHTTPHeaderField: "Range") ?? ""
        let data = Self.lock.withLock { () -> Data in
            Self.ranges.append(rangeHeader)
            return Self.payload
        }
        let cleaned = rangeHeader.replacingOccurrences(of: "bytes=", with: "")
        let parts = cleaned.split(separator: "-")
        guard parts.count == 2, let start = Int(parts[0]), let end = Int(parts[1]),
              start >= 0, end >= start, end < data.count else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let slice = data.subdata(in: start..<(end + 1))
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 206, httpVersion: nil,
            headerFields: [
                "Content-Range": "bytes \(start)-\(end)/\(data.count)",
                "Content-Length": "\(slice.count)",
                "Content-Type": "video/mp4",
            ]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: slice)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
#endif
