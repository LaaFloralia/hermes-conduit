#if LAA_BUILD
import CryptoKit
import Foundation
import XCTest
@testable import Conduit

@MainActor
private final class RecordingLAABGMPlaybackEngine: LAABGMPlaybackEngine {
    struct LoadCall: Equatable {
        let url: URL
        let loop: Bool
        let volume: Float
    }

    var onEvent: ((LAABGMPlaybackEvent) -> Void)?
    private(set) var loadCalls: [LoadCall] = []
    private(set) var volumeUpdates: [Float] = []
    private(set) var pauseCount = 0
    private(set) var stopCount = 0

    func loadAndPlay(url: URL) {
        loadAndPlay(url: url, loop: false, volume: 1.0)
    }

    func loadAndPlay(url: URL, loop: Bool, volume: Float) {
        loadCalls.append(LoadCall(url: url, loop: loop, volume: volume))
    }

    func setVolume(_ volume: Float) {
        volumeUpdates.append(volume)
    }

    func pause() {
        pauseCount += 1
    }

    func stop() {
        stopCount += 1
    }

    func emit(_ event: LAABGMPlaybackEvent) {
        onEvent?(event)
    }
}

@MainActor
private final class FakeLAABGMTrackRepository: LAABGMTrackRepository {
    var manifest: [LAABGMOfficialTrack] = []
    var cachedURLs: [String: URL] = [:]
    var resolveHandler: ((LAABGMOfficialTrack) async throws -> URL)?
    private(set) var fetchManifestCalls = 0
    private(set) var resolveCalls: [String] = []

    func loadCachedManifest() -> [LAABGMOfficialTrack] {
        manifest
    }

    func fetchManifest(bridge: LAABridgeSession) async throws -> [LAABGMOfficialTrack] {
        fetchManifestCalls += 1
        return manifest
    }

    func cachedFileURL(for track: LAABGMOfficialTrack) -> URL? {
        cachedURLs[track.id]
    }

    func resolvePlayableFileURL(for track: LAABGMOfficialTrack, bridge: LAABridgeSession?) async throws -> URL {
        resolveCalls.append(track.id)
        if let cached = cachedURLs[track.id] {
            return cached
        }
        if let resolveHandler {
            return try await resolveHandler(track)
        }
        throw LAABGMCacheError.bridgeUnavailable
    }
}

@MainActor
final class LAABGMOfficialTests: XCTestCase {
    private var session: BGMFakeVoiceAudioSession!
    private var coordinator: VoiceAudioSessionCoordinator!
    private var engine: RecordingLAABGMPlaybackEngine!
    private var nowPlaying: FakeLAABGMNowPlaying!
    private var repository: FakeLAABGMTrackRepository!
    private var defaultsSuite: String!
    private var defaults: UserDefaults!

    private let track1 = LAABGMOfficialTrack(
        id: "laa-work-01-warm-cadence",
        title: "Warm Cadence",
        titleJa: "朝の歩調",
        bpm: 120,
        durationSec: 128.0,
        recommendedPlaybackGainDb: -2.0,
        loopSeamType: "seamless_groove_loop"
    )
    private let track2 = LAABGMOfficialTrack(
        id: "laa-work-02-drafting-grid",
        title: "Drafting Grid",
        titleJa: "方眼の軌跡",
        bpm: 126,
        durationSec: 148.654,
        recommendedPlaybackGainDb: -2.0,
        loopSeamType: "natural_decay_tail"
    )
    private let track3 = LAABGMOfficialTrack(
        id: "laa-work-03-slipstream",
        title: "Slipstream",
        titleJa: "加速流",
        bpm: 130,
        durationSec: 148.027,
        recommendedPlaybackGainDb: -2.0,
        loopSeamType: "soft_decay_tail"
    )

    override func setUp() {
        super.setUp()
        session = BGMFakeVoiceAudioSession()
        coordinator = VoiceAudioSessionCoordinator(session: session)
        engine = RecordingLAABGMPlaybackEngine()
        nowPlaying = FakeLAABGMNowPlaying()
        repository = FakeLAABGMTrackRepository()
        defaultsSuite = "LAABGMOfficialTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuite)!
    }

    override func tearDown() {
        UserDefaults.standard.removePersistentDomain(forName: defaultsSuite)
        super.tearDown()
    }

    func testVolumeMathAppliesComfortTrimAndPerceptualTaper() {
        XCTAssertEqual(LAABGMVolumeMath.effectiveGain(userVolume: 0.0, trackGainDb: -2.0), 0.0, accuracy: 0.0001)
        let fullOfficial = LAABGMVolumeMath.effectiveGain(userVolume: 1.0, trackGainDb: -2.0)
        // -2.0 dB = 10^(-2/20) ~= 0.7943
        XCTAssertEqual(fullOfficial, 0.7943, accuracy: 0.002)
        let fullRadio = LAABGMVolumeMath.effectiveGain(userVolume: 1.0, trackGainDb: 0.0)
        XCTAssertEqual(fullRadio, 1.0, accuracy: 0.0001)
        let halfOfficial = LAABGMVolumeMath.effectiveGain(userVolume: 0.5, trackGainDb: -2.0)
        XCTAssertGreaterThan(halfOfficial, 0.2)
        XCTAssertLessThan(halfOfficial, fullOfficial)
    }

    func testOfficialTrackPlaybackUsesLoopOneAndVolumeTrim() {
        let url1 = URL(fileURLWithPath: "/tmp/laa-work-01.m4a")
        repository.manifest = [track1, track2]
        repository.cachedURLs[track1.id] = url1

        let player = LAABGMPlayer(
            engine: engine,
            coordinator: coordinator,
            nowPlaying: nowPlaying,
            repository: repository,
            defaults: defaults
        )

        XCTAssertEqual(player.source, .official)
        XCTAssertEqual(player.loopMode, .loopOne)
        XCTAssertEqual(player.state, .idle)

        player.toggle()
        XCTAssertEqual(player.state, .loading)
        XCTAssertEqual(player.currentOfficialTrack, track1)
        XCTAssertNil(player.currentStation)
        XCTAssertEqual(engine.loadCalls.count, 1)
        XCTAssertEqual(engine.loadCalls[0].url, url1)
        XCTAssertTrue(engine.loadCalls[0].loop)
        let expectedGain = LAABGMVolumeMath.effectiveGain(userVolume: player.volume, trackGainDb: -2.0)
        XCTAssertEqual(engine.loadCalls[0].volume, expectedGain, accuracy: 0.001)

        engine.emit(.playing)
        XCTAssertEqual(player.state, .playing)
        XCTAssertEqual(player.currentDisplayTitle, "Warm Cadence")
        XCTAssertEqual(player.currentDisplaySubtitle, "朝の歩調")

        // Live volume adjustment updates engine with -2 dB trim applied.
        player.volume = 0.5
        XCTAssertEqual(engine.volumeUpdates.last ?? -1, LAABGMVolumeMath.effectiveGain(userVolume: 0.5, trackGainDb: -2.0), accuracy: 0.001)
    }

    func testLoopAllAdvancesSequentiallyOnTrackEnd() {
        let url1 = URL(fileURLWithPath: "/tmp/laa-work-01.m4a")
        let url2 = URL(fileURLWithPath: "/tmp/laa-work-02.m4a")
        repository.manifest = [track1, track2]
        repository.cachedURLs[track1.id] = url1
        repository.cachedURLs[track2.id] = url2

        let player = LAABGMPlayer(
            engine: engine,
            coordinator: coordinator,
            nowPlaying: nowPlaying,
            repository: repository,
            defaults: defaults
        )
        player.setLoopMode(.loopAll)
        player.selectOfficialTrack(track1, playImmediately: true)
        XCTAssertEqual(engine.loadCalls.last?.loop, false)
        engine.emit(.playing)

        // Track 1 ends -> Track 2 starts
        engine.emit(.ended)
        XCTAssertEqual(player.currentOfficialTrack, track2)
        XCTAssertEqual(engine.loadCalls.last?.url, url2)
        engine.emit(.playing)

        // Track 2 ends -> wraps around to Track 1
        engine.emit(.ended)
        XCTAssertEqual(player.currentOfficialTrack, track1)
        XCTAssertEqual(engine.loadCalls.last?.url, url1)
    }

    func testStopCancelsInFlightOfficialTrackDownloadWithoutStartingPlayback() async {
        repository.manifest = [track1]
        let downloadStarted = expectation(description: "download started")
        var continuation: CheckedContinuation<URL, Error>?
        repository.resolveHandler = { _ in
            downloadStarted.fulfill()
            return try await withCheckedThrowingContinuation { cont in
                continuation = cont
            }
        }

        let player = LAABGMPlayer(
            engine: engine,
            coordinator: coordinator,
            nowPlaying: nowPlaying,
            repository: repository,
            defaults: defaults
        )
        player.selectOfficialTrack(track1, playImmediately: true)
        await fulfillment(of: [downloadStarted], timeout: 1.0)
        XCTAssertEqual(player.state, .loading)

        // User stops before download resolves.
        player.stop()
        XCTAssertEqual(player.state, .idle)
        XCTAssertNil(player.currentOfficialTrack)

        // Late download completion must be ignored (no audio lease or play).
        continuation?.resume(returning: URL(fileURLWithPath: "/tmp/laa-work-01.m4a"))
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(player.state, .idle)
        XCTAssertTrue(engine.loadCalls.isEmpty)
        XCTAssertFalse(player.holdsAudioLease)
    }

    func testSourceSwitchPreservesVoiceExclusivityAndPreferencesPersist() {
        let url1 = URL(fileURLWithPath: "/tmp/laa-work-01.m4a")
        repository.manifest = [track1, track2]
        repository.cachedURLs[track1.id] = url1

        let player = LAABGMPlayer(
            engine: engine,
            coordinator: coordinator,
            nowPlaying: nowPlaying,
            repository: repository,
            defaults: defaults,
            randomIndex: { _ in 0 }
        )
        player.selectOfficialTrack(track1, playImmediately: true)
        engine.emit(.playing)
        XCTAssertTrue(player.holdsAudioLease)

        // Switch to Lofi Radio while playing
        player.setSource(.lofiRadio)
        XCTAssertNil(player.currentOfficialTrack)
        XCTAssertNotNil(player.currentStation)

        // Acquire voice call -> BGM must yield synchronously
        let voiceLease = try? coordinator.acquire(.conversationPlayback)
        XCTAssertNotNil(voiceLease)
        XCTAssertEqual(player.state, .pausedForVoice)
        XCTAssertFalse(player.holdsAudioLease)
        if let voiceLease { coordinator.release(voiceLease) }

        // Preferences survive reload into a fresh LAABGMPlayer using same defaults
        player.stop()
        player.volume = 0.4
        player.setLoopMode(.shuffle)
        let reloaded = LAABGMPlayer(
            engine: RecordingLAABGMPlaybackEngine(),
            coordinator: coordinator,
            nowPlaying: FakeLAABGMNowPlaying(),
            repository: repository,
            defaults: defaults
        )
        XCTAssertEqual(reloaded.source, .lofiRadio)
        XCTAssertEqual(reloaded.loopMode, .shuffle)
        XCTAssertEqual(reloaded.volume, 0.4, accuracy: 0.001)
        XCTAssertEqual(reloaded.selectedOfficialTrackID, track1.id)
        XCTAssertEqual(reloaded.state, .idle) // Never autoplays on reload
    }

    func testTrackFormattingHelpers() {
        XCTAssertEqual(track1.formattedDuration, "2:08")
        XCTAssertEqual(track1.technicalBadgeText, "120 BPM · 2:08")
        XCTAssertEqual(track1.nowPlayingArtist, "LAA Official · 朝の歩調")
    }
}
#endif
