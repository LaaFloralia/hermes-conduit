#if LAA_BUILD
import XCTest
import AVFoundation
import AVKit
import UIKit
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
        try await LAADriveDirectStream.stream(
            grant: grant,
            from: 0,
            to: Int64(total),
            session: session,
            policy: .legacyParallel()
        ) { chunk in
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

    @MainActor
    func testFullScreenDelegateReadsTransitionContextSynchronouslyWithoutEscaping() async throws {
        // Regression test for the 2026-12-12 iPhone & Mac Catalyst SIGSEGV in
        // `LAADrivePlayerOwner.playerViewController(_:willBeginFullScreenPresentationWithAnimationCoordinator:)`:
        // AVKit invalidates the transition coordinator context immediately after
        // `animate(alongsideTransition:completion:)` returns. Any async hop that
        // reads `context.isCancelled` afterwards faults with SIGSEGV.
        let bridge = LAABridgeSession()
        let itemData = Data("""
        {"id":"fullscreen-crash-reg-1","name":"review.mp4","mimeType":"video/mp4","kind":"file","size":8192,"version":"1","downloadable":true}
        """.utf8)
        let item = try JSONDecoder().decode(LAADriveItem.self, from: itemData)
        let owner = LAADrivePlayerOwner(
            item: item,
            account: .workspace,
            bridge: bridge,
            studioPath: nil,
            autoPlay: false,
            fullScreenExitCleanupDelay: .milliseconds(50)
        )
        defer { owner.disappear() }

        let playerVC = AVPlayerViewController()
        playerVC.player = owner.source.player
        playerVC.delegate = owner

        owner.appear()
        XCTAssertNotNil(owner.source.player.currentItem)

        // 1. Successful fullscreen presentation: context expires the instant completion returns.
        let beginCoordinator = EphemeralFullScreenTransitionCoordinator(cancelled: false)
        owner.playerViewController(playerVC, willBeginFullScreenPresentationWithAnimationCoordinator: beginCoordinator)
        XCTAssertTrue(owner.isFullScreen)
        beginCoordinator.completeTransitionAndInvalidateContext()
        // Allow any stray async Tasks (the old buggy pattern) a chance to run and trip the invalidation trap.
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(beginCoordinator.synchronousReadCount, 1)
        XCTAssertEqual(beginCoordinator.postInvalidationReadCount, 0,
                       "Transition context MUST NOT be accessed after animate(alongsideTransition:completion:) returns")
        XCTAssertTrue(owner.isFullScreen)

        // Inline view disappears while fullscreen is active; playback must remain alive.
        owner.disappear()
        XCTAssertNotNil(owner.source.player.currentItem)

        // 2. Cancelled interactive fullscreen dismissal keeps fullscreen active.
        let cancelledEnd = EphemeralFullScreenTransitionCoordinator(cancelled: true)
        owner.playerViewController(playerVC, willEndFullScreenPresentationWithAnimationCoordinator: cancelledEnd)
        cancelledEnd.completeTransitionAndInvalidateContext()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(cancelledEnd.synchronousReadCount, 1)
        XCTAssertEqual(cancelledEnd.postInvalidationReadCount, 0)
        XCTAssertTrue(owner.isFullScreen)
        XCTAssertNotNil(owner.source.player.currentItem)

        // 3. Completed fullscreen dismissal restores inline when .appear() arrives promptly.
        let completedEnd = EphemeralFullScreenTransitionCoordinator(cancelled: false)
        owner.playerViewController(playerVC, willEndFullScreenPresentationWithAnimationCoordinator: completedEnd)
        completedEnd.completeTransitionAndInvalidateContext()
        XCTAssertEqual(completedEnd.synchronousReadCount, 1)
        XCTAssertEqual(completedEnd.postInvalidationReadCount, 0)
        XCTAssertFalse(owner.isFullScreen)
        owner.appear()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNotNil(owner.source.player.currentItem)

        // 4. Cancelled fullscreen presentation resets isFullScreen cleanly.
        let cancelledBegin = EphemeralFullScreenTransitionCoordinator(cancelled: true)
        owner.playerViewController(playerVC, willBeginFullScreenPresentationWithAnimationCoordinator: cancelledBegin)
        XCTAssertTrue(owner.isFullScreen)
        cancelledBegin.completeTransitionAndInvalidateContext()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(cancelledBegin.synchronousReadCount, 1)
        XCTAssertEqual(cancelledBegin.postInvalidationReadCount, 0)
        XCTAssertFalse(owner.isFullScreen)
    }

    @MainActor
    func testNativePlayerSurfaceCoordinatorInvalidatesOnDismantle() {
        var readyCalls = 0
        let controller = AVPlayerViewController()
        let coordinator = LAADriveNativePlayerSurface.Coordinator { readyCalls += 1 }
        coordinator.observe(controller)
        LAADriveNativePlayerSurface.dismantleUIViewController(controller, coordinator: coordinator)
        XCTAssertEqual(readyCalls, 0)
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
            policy: .legacyParallel(chunkBytes: 2 * 1024 * 1024, maxConcurrency: 4),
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

    func testProgressiveSequentialUsesBoundedRangesWithSingleOverlap() async throws {
        // 26 MiB payload -> default policy must issue 3 ranges: 8 MiB, 16 MiB, 2 MiB (not 13 x 2 MiB).
        let totalSize = 26 * 1024 * 1024
        var payload = Data(count: totalSize)
        payload.withUnsafeMutableBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in stride(from: 0, to: totalSize, by: 4096) {
                bytes[i] = UInt8((i >> 12) & 0xFF)
            }
        }
        SlidingRangeURLProtocol.configure(payload: payload)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SlidingRangeURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let grant = LAADriveStreamGrant(
            url: try XCTUnwrap(URL(string: "https://www.googleapis.com/drive/v3/files/seq-test?alt=media")),
            token: "test-token",
            expiresIn: 3600,
            size: Int64(totalSize),
            mimeType: "video/mp4",
            version: "v3"
        )

        var received = Data()
        received.reserveCapacity(totalSize)
        try await LAADriveDirectStream.stream(
            grant: grant,
            from: 0,
            to: Int64(totalSize),
            session: session
        ) { chunk in
            received.append(chunk)
        }

        XCTAssertEqual(received, payload)
        XCTAssertEqual(SlidingRangeURLProtocol.recordedRanges, [
            "bytes=0-8388607",
            "bytes=8388608-25165823",
            "bytes=25165824-27262975",
        ])
        XCTAssertLessThanOrEqual(SlidingRangeURLProtocol.maxConcurrentInFlight, 2)
    }

    func testStreamSingleResumesShortReadAndFailsOnEmptyEOF() async throws {
        let totalSize = 512 * 1024
        var payload = Data(count: totalSize)
        for i in 0..<totalSize { payload[i] = UInt8((i * 13 + 7) & 0xFF) }
        // Truncate first response to 128 KiB; stream must transparently resume at 128 KiB.
        SlidingRangeURLProtocol.configure(payload: payload, shortReadBytesOnce: 128 * 1024)

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SlidingRangeURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        let grant = LAADriveStreamGrant(
            url: try XCTUnwrap(URL(string: "https://www.googleapis.com/drive/v3/files/short-read?alt=media")),
            token: "test-token",
            expiresIn: 3600,
            size: Int64(totalSize),
            mimeType: "video/mp4",
            version: "v1"
        )

        var received = Data()
        try await LAADriveDirectStream.stream(grant: grant, from: 0, to: Int64(totalSize), session: session) { chunk in
            received.append(chunk)
        }
        XCTAssertEqual(received, payload)
        XCTAssertEqual(SlidingRangeURLProtocol.recordedRanges, [
            "bytes=0-524287",
            "bytes=131072-524287",
        ])

        // Empty 206 EOF must throw transient instead of silently dropping bytes.
        SlidingRangeURLProtocol.configure(payload: payload, emptyBody: true)
        do {
            try await LAADriveDirectStream.stream(grant: grant, from: 0, to: Int64(totalSize), session: session) { _ in }
            XCTFail("Expected LAADriveDirectError.transient on empty EOF")
        } catch LAADriveDirectError.transient {
            // Expected
        }
    }

    func testGrantCachePreservesAbsoluteExpiryAndGuardsStaleOverwrite() async throws {
        let cache = LAADriveStreamGrantCache(capacity: 8)
        let key = LAADriveStreamGrantCache.Key(revision: 1, account: .workspace, id: "grant-exp")
        let grantA = LAADriveStreamGrant(
            url: try XCTUnwrap(URL(string: "https://www.googleapis.com/drive/v3/files/grant-exp?alt=media")),
            token: "tok-a",
            expiresIn: 3600,
            size: 1024,
            mimeType: "video/mp4",
            version: "1"
        )
        let exactExpiry = Date().addingTimeInterval(600)
        cache.store(grantA, for: key, expiresAt: exactExpiry)
        let entry = try XCTUnwrap(cache.grantEntry(for: key))
        XCTAssertEqual(entry.expiresAt.timeIntervalSince1970, exactExpiry.timeIntervalSince1970, accuracy: 0.5)

        // Start a slow initial fetch, then trigger a faster refresh; stale slow fetch must NOT overwrite refresh.
        let key2 = LAADriveStreamGrantCache.Key(revision: 1, account: .workspace, id: "grant-race")
        let staleGrant = LAADriveStreamGrant(
            url: try XCTUnwrap(URL(string: "https://www.googleapis.com/drive/v3/files/grant-race?alt=media")),
            token: "stale-tok",
            expiresIn: 3600,
            size: 1024,
            mimeType: "video/mp4",
            version: "1"
        )
        let freshGrant = LAADriveStreamGrant(
            url: try XCTUnwrap(URL(string: "https://www.googleapis.com/drive/v3/files/grant-race?alt=media")),
            token: "fresh-tok",
            expiresIn: 3600,
            size: 1024,
            mimeType: "video/mp4",
            version: "2"
        )
        let slowStarted = AsyncStream<Void>.makeStream()
        let releaseSlow = AsyncStream<Void>.makeStream()
        let slowTask = Task {
            try await cache.grantOrFetch(for: key2) {
                slowStarted.continuation.yield(())
                var it = releaseSlow.stream.makeAsyncIterator()
                _ = await it.next()
                return staleGrant
            }
        }
        var startedIt = slowStarted.stream.makeAsyncIterator()
        _ = await startedIt.next()
        let refreshed = try await cache.grantOrFetch(for: key2, refresh: true) {
            freshGrant
        }
        releaseSlow.continuation.yield(())
        XCTAssertEqual(refreshed.token, "fresh-tok")
        let slowResult = try await slowTask.value
        XCTAssertEqual(slowResult.token, "fresh-tok", "stale completion must not return stale grant after refresh")
        XCTAssertEqual(cache.grant(for: key2)?.token, "fresh-tok", "stale in-flight grant must not overwrite newer refresh")

        // Reverse order (deterministic barrier): obsolete fetch completes BEFORE slow replacement finishes;
        // active consumer must join replacement, never throw CancellationError.
        let key3 = LAADriveStreamGrantCache.Key(revision: 1, account: .workspace, id: "rev-race")
        let obsStarted = AsyncStream<Void>.makeStream()
        let releaseObs = AsyncStream<Void>.makeStream()
        let repStarted = AsyncStream<Void>.makeStream()
        let releaseRep = AsyncStream<Void>.makeStream()
        let obsoleteTask = Task {
            try await cache.grantOrFetch(for: key3) {
                obsStarted.continuation.yield(())
                var it = releaseObs.stream.makeAsyncIterator()
                _ = await it.next()
                return staleGrant
            }
        }
        var obsIt = obsStarted.stream.makeAsyncIterator()
        _ = await obsIt.next()
        let slowRefreshTask = Task {
            try await cache.grantOrFetch(for: key3, refresh: true) {
                repStarted.continuation.yield(())
                var it = releaseRep.stream.makeAsyncIterator()
                _ = await it.next()
                return freshGrant
            }
        }
        var repIt = repStarted.stream.makeAsyncIterator()
        _ = await repIt.next()
        // Release obsolete fetch FIRST while replacement is still running.
        releaseObs.continuation.yield(())
        try await Task.sleep(for: .milliseconds(20))
        releaseRep.continuation.yield(())
        let obsoleteJoined = try await obsoleteTask.value
        let slowRefreshDone = try await slowRefreshTask.value
        XCTAssertEqual(obsoleteJoined.token, "fresh-tok", "superseded consumer must join replacement instead of failing with CancellationError")
        XCTAssertEqual(slowRefreshDone.token, "fresh-tok")

        // Throwing supersession path: another caller calls invalidate(key) cancelling shared fetch;
        // uncancelled waiter must receive LAADriveDirectError.transient, NEVER CancellationError.
        let key4 = LAADriveStreamGrantCache.Key(revision: 1, account: .workspace, id: "inv-cancel")
        let invStarted = AsyncStream<Void>.makeStream()
        let waiterTask = Task {
            try await cache.grantOrFetch(for: key4) {
                invStarted.continuation.yield(())
                try await Task.sleep(for: .seconds(5))
                return staleGrant
            }
        }
        var invIt = invStarted.stream.makeAsyncIterator()
        _ = await invIt.next()
        cache.invalidate(key4)
        do {
            _ = try await waiterTask.value
            XCTFail("invalidated shared fetch without replacement must throw .transient")
        } catch LAADriveDirectError.transient {
            // Expected: distinct retryable error, never CancellationError for uncancelled consumer.
        } catch {
            XCTFail("expected LAADriveDirectError.transient, got \(error)")
        }
    }

    func testByteRangeCacheFirstMissingOffsetAndContiguousPlayheadWatchdog() {
        let cache = LAADriveByteRangeCache(maxTotalBytes: 8 * 1024 * 1024, maxBytesPerFile: 8 * 1024 * 1024)
        let key = LAADriveByteRangeCache.Key(account: .workspace, id: "partial-head", version: "1")
        XCTAssertEqual(cache.firstMissingOffset(key: key, in: 0..<(4 * 1024 * 1024)), 0)
        cache.store(key: key, start: 0, data: Data(repeating: 0xAA, count: 1024 * 1024), fileSize: 10 * 1024 * 1024)
        XCTAssertEqual(cache.firstMissingOffset(key: key, in: 0..<(4 * 1024 * 1024)), 1024 * 1024)
        cache.store(key: key, start: 1024 * 1024, data: Data(repeating: 0xBB, count: 3 * 1024 * 1024), fileSize: 10 * 1024 * 1024)
        XCTAssertNil(cache.firstMissingOffset(key: key, in: 0..<(4 * 1024 * 1024)))

        // Disjoint future loaded range must NOT look like contiguous playhead progress.
        let disjoint = [CMTimeRange(start: CMTime(seconds: 40, preferredTimescale: 600),
                                    duration: CMTime(seconds: 10, preferredTimescale: 600))]
        XCTAssertEqual(LAADrivePlaybackCoordinator.contiguousLoadedEnd(in: disjoint, at: 10), -1)
        // Touching ranges [5..15] + [15..25] merge to 25 while disjoint [40..50] is ignored.
        let covering = [
            CMTimeRange(start: CMTime(seconds: 5, preferredTimescale: 600),
                        duration: CMTime(seconds: 10, preferredTimescale: 600)),
            CMTimeRange(start: CMTime(seconds: 15, preferredTimescale: 600),
                        duration: CMTime(seconds: 10, preferredTimescale: 600)),
            CMTimeRange(start: CMTime(seconds: 40, preferredTimescale: 600),
                        duration: CMTime(seconds: 10, preferredTimescale: 600)),
        ]
        XCTAssertEqual(LAADrivePlaybackCoordinator.contiguousLoadedEnd(in: covering, at: 10), 25, accuracy: 0.01)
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
    private static var inFlight = 0
    private static var peakInFlight = 0
    private static var shortReadBytesOnce: Int? = nil
    private static var emptyBody = false
    static var recordedRanges: [String] { lock.withLock { ranges } }
    static var maxConcurrentInFlight: Int { lock.withLock { peakInFlight } }
    static func configure(payload: Data, shortReadBytesOnce: Int? = nil, emptyBody: Bool = false) {
        lock.withLock {
            self.payload = payload
            self.ranges = []
            self.inFlight = 0
            self.peakInFlight = 0
            self.shortReadBytesOnce = shortReadBytesOnce
            self.emptyBody = emptyBody
        }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let rangeHeader = request.value(forHTTPHeaderField: "Range") ?? ""
        let (data, shortBytes, sendEmpty) = Self.lock.withLock { () -> (Data, Int?, Bool) in
            Self.ranges.append(rangeHeader)
            Self.inFlight += 1
            if Self.inFlight > Self.peakInFlight { Self.peakInFlight = Self.inFlight }
            let sb = Self.shortReadBytesOnce
            Self.shortReadBytesOnce = nil
            return (Self.payload, sb, Self.emptyBody)
        }
        defer {
            Self.lock.withLock { Self.inFlight = max(0, Self.inFlight - 1) }
        }
        let cleaned = rangeHeader.replacingOccurrences(of: "bytes=", with: "")
        let parts = cleaned.split(separator: "-")
        guard parts.count == 2, let start = Int(parts[0]), let end = Int(parts[1]),
              start >= 0, end >= start, end < data.count else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let actualEnd: Int
        let slice: Data
        if sendEmpty {
            actualEnd = end
            slice = Data()
        } else if let shortBytes, shortBytes > 0, start + shortBytes - 1 < end {
            actualEnd = start + shortBytes - 1
            slice = data.subdata(in: start..<(actualEnd + 1))
        } else {
            actualEnd = end
            slice = data.subdata(in: start..<(end + 1))
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: 206, httpVersion: nil,
            headerFields: [
                "Content-Range": "bytes \(start)-\(actualEnd)/\(data.count)",
                "Content-Length": "\(slice.count)",
                "Content-Type": "video/mp4",
            ]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !slice.isEmpty { client?.urlProtocol(self, didLoad: slice) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// Mimics AVKit's ephemeral fullscreen transition coordinator whose context is
/// only valid synchronously during `animate(alongsideTransition:completion:)`.
private final class EphemeralFullScreenTransitionCoordinator: NSObject, UIViewControllerTransitionCoordinator {
    private let cancelledValue: Bool
    private var completions: [(any UIViewControllerTransitionCoordinatorContext) -> Void] = []
    private var invalidated = false
    private(set) var synchronousReadCount = 0
    private(set) var postInvalidationReadCount = 0

    init(cancelled: Bool) {
        self.cancelledValue = cancelled
        super.init()
    }

    func completeTransitionAndInvalidateContext() {
        let pending = completions
        completions.removeAll()
        for completion in pending {
            completion(self)
        }
        invalidated = true
    }

    // MARK: - UIViewControllerTransitionCoordinator

    func animate(
        alongsideTransition animation: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?,
        completion: ((any UIViewControllerTransitionCoordinatorContext) -> Void)? = nil
    ) -> Bool {
        if let completion { completions.append(completion) }
        return true
    }

    func animateAlongsideTransition(
        in view: UIView?,
        animation: ((any UIViewControllerTransitionCoordinatorContext) -> Void)?,
        completion: ((any UIViewControllerTransitionCoordinatorContext) -> Void)? = nil
    ) -> Bool {
        if let completion { completions.append(completion) }
        return true
    }

    func notifyWhenInteractionEnds(_ handler: @escaping (any UIViewControllerTransitionCoordinatorContext) -> Void) {}
    func notifyWhenInteractionChanges(_ handler: @escaping (any UIViewControllerTransitionCoordinatorContext) -> Void) {}

    // MARK: - UIViewControllerTransitionCoordinatorContext

    var isAnimated: Bool { true }
    var presentationStyle: UIModalPresentationStyle { .fullScreen }
    var initiallyInteractive: Bool { false }
    var isInterruptible: Bool { false }
    var isInteractive: Bool { false }
    var isCancelled: Bool {
        if invalidated {
            postInvalidationReadCount += 1
        } else {
            synchronousReadCount += 1
        }
        return cancelledValue
    }
    var transitionDuration: TimeInterval { 0.25 }
    var percentComplete: CGFloat { 1 }
    var completionVelocity: CGFloat { 1 }
    var completionCurve: UIView.AnimationCurve { .easeInOut }
    func viewController(forKey key: UITransitionContextViewControllerKey) -> UIViewController? { nil }
    func view(forKey key: UITransitionContextViewKey) -> UIView? { nil }
    var containerView: UIView { UIView() }
    var targetTransform: CGAffineTransform { .identity }
}
#endif
