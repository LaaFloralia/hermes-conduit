#if LAA_BUILD
import AVFAudio
import Foundation
import XCTest
@testable import Conduit

@MainActor
final class FakeLAABGMPlaybackEngine: LAABGMPlaybackEngine {
    var onEvent: ((LAABGMPlaybackEvent) -> Void)?
    private(set) var loadedURLs: [URL] = []
    private(set) var pauseCount = 0
    private(set) var stopCount = 0
    var onLoad: ((URL, FakeLAABGMPlaybackEngine) -> Void)?

    func loadAndPlay(url: URL) {
        loadedURLs.append(url)
        onLoad?(url, self)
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
final class FakeLAABGMNowPlaying: LAABGMNowPlayingPresenting {
    struct Entry: Equatable {
        let stationID: String
        let stationName: String
        let isPlaying: Bool
    }

    private(set) var beginCalls: [Entry] = []
    private(set) var updateCalls: [Entry] = []
    private(set) var endCount = 0
    private(set) var isActive = false
    private(set) var commands: LAABGMRemoteCommands?

    func begin(station: LAABGMStation, isPlaying: Bool, commands: LAABGMRemoteCommands) {
        beginCalls.append(Entry(stationID: station.id, stationName: station.name, isPlaying: isPlaying))
        self.commands = commands
        isActive = true
    }

    func update(station: LAABGMStation, isPlaying: Bool) {
        updateCalls.append(Entry(stationID: station.id, stationName: station.name, isPlaying: isPlaying))
    }

    func end() {
        endCount += 1
        isActive = false
    }
}

@MainActor
final class BGMFakeVoiceAudioSession: VoiceAudioSessionControlling {
    struct CategoryCall: Equatable {
        let category: AVAudioSession.Category
        let mode: AVAudioSession.Mode
        let options: AVAudioSession.CategoryOptions
    }

    var isOtherAudioPlaying = false
    private(set) var categoryCalls: [CategoryCall] = []
    private(set) var activationCalls: [(active: Bool, options: AVAudioSession.SetActiveOptions)] = []
    var categoryError: Error?
    var activateError: Error?

    var activationCount: Int { activationCalls.filter(\.active).count }
    var deactivationCount: Int { activationCalls.filter { !$0.active }.count }

    func resetRecordings() {
        categoryCalls.removeAll()
        activationCalls.removeAll()
    }

    func setCategory(
        _ category: AVAudioSession.Category,
        mode: AVAudioSession.Mode,
        options: AVAudioSession.CategoryOptions
    ) throws {
        if let categoryError { throw categoryError }
        categoryCalls.append(CategoryCall(category: category, mode: mode, options: options))
    }

    func setActive(_ active: Bool, options: AVAudioSession.SetActiveOptions) throws {
        if active, let activateError { throw activateError }
        activationCalls.append((active, options))
    }
}

@MainActor
final class LAABGMPlayerTests: XCTestCase {
    private var session: BGMFakeVoiceAudioSession!
    private var coordinator: VoiceAudioSessionCoordinator!
    private var engine: FakeLAABGMPlaybackEngine!
    private var nowPlaying: FakeLAABGMNowPlaying!
    private var interruptionCenter: NotificationCenter!

    private let sampleStations: [LAABGMStation] = [
        LAABGMStation(id: "st-a", name: "Station A", broadcaster: "Op A", streamURL: URL(string: "https://example.invalid/a.mp3")!),
        LAABGMStation(id: "st-b", name: "Station B", broadcaster: "Op B", streamURL: URL(string: "https://example.invalid/b.mp3")!),
        LAABGMStation(id: "st-c", name: "Station C", broadcaster: "Op C", streamURL: URL(string: "https://example.invalid/c.mp3")!),
        LAABGMStation(id: "st-d", name: "Station D", broadcaster: "Op D", streamURL: URL(string: "https://example.invalid/d.mp3")!),
    ]

    override func setUp() {
        super.setUp()
        session = BGMFakeVoiceAudioSession()
        coordinator = VoiceAudioSessionCoordinator(session: session)
        engine = FakeLAABGMPlaybackEngine()
        nowPlaying = FakeLAABGMNowPlaying()
        interruptionCenter = NotificationCenter()
    }

    private func makePlayer(
        stations: [LAABGMStation]? = nil,
        picks: [Int] = [0]
    ) -> LAABGMPlayer {
        var cursor = 0
        return LAABGMPlayer(
            stations: stations ?? sampleStations,
            engine: engine,
            coordinator: coordinator,
            nowPlaying: nowPlaying,
            interruptionCenter: interruptionCenter,
            resumeDebounce: .milliseconds(30),
            randomIndex: { count in
                guard !picks.isEmpty else { return 0 }
                let value = picks[min(cursor, picks.count - 1)]
                cursor += 1
                return value % count
            }
        )
    }

    func testNeverAutoplaysAtLaunch() {
        let player = makePlayer()

        XCTAssertEqual(player.state, .idle)
        XCTAssertNil(player.currentStation)
        XCTAssertFalse(player.isActive)
        XCTAssertFalse(player.holdsAudioLease)
        XCTAssertTrue(engine.loadedURLs.isEmpty)
        XCTAssertTrue(nowPlaying.beginCalls.isEmpty)
        XCTAssertEqual(session.activationCount, 0)
        XCTAssertNil(coordinator.appliedPolicy)
    }

    func testTogglePlaysRandomPickAndStopsCleanly() {
        let firstPlayer = makePlayer(picks: [2])
        firstPlayer.toggle()

        XCTAssertEqual(firstPlayer.state, .loading)
        XCTAssertEqual(firstPlayer.currentStation?.id, "st-c")
        XCTAssertTrue(firstPlayer.isActive)
        XCTAssertTrue(firstPlayer.holdsAudioLease)
        XCTAssertEqual(engine.loadedURLs, [sampleStations[2].streamURL])
        XCTAssertEqual(nowPlaying.beginCalls, [.init(stationID: "st-c", stationName: "Station C", isPlaying: false)])
        XCTAssertEqual(coordinator.appliedPolicy, .backgroundMusic)

        engine.emit(.playing)
        XCTAssertEqual(firstPlayer.state, .playing)
        XCTAssertEqual(nowPlaying.updateCalls, [.init(stationID: "st-c", stationName: "Station C", isPlaying: true)])

        // Stopping clears current station, releases lease, and ends Now Playing.
        firstPlayer.toggle()
        XCTAssertEqual(firstPlayer.state, .idle)
        XCTAssertNil(firstPlayer.currentStation)
        XCTAssertFalse(firstPlayer.isActive)
        XCTAssertFalse(firstPlayer.holdsAudioLease)
        XCTAssertEqual(engine.stopCount, 1)
        XCTAssertEqual(nowPlaying.endCount, 1)
        XCTAssertFalse(nowPlaying.isActive)
        XCTAssertNil(coordinator.appliedPolicy)
        XCTAssertEqual(session.deactivationCount, 1)

        // Different random index picks a different station.
        let secondEngine = FakeLAABGMPlaybackEngine()
        let secondPlayer = LAABGMPlayer(
            stations: sampleStations,
            engine: secondEngine,
            coordinator: coordinator,
            nowPlaying: FakeLAABGMNowPlaying(),
            interruptionCenter: interruptionCenter,
            resumeDebounce: .milliseconds(30),
            randomIndex: { _ in 0 }
        )
        secondPlayer.toggle()
        XCTAssertEqual(secondPlayer.currentStation?.id, "st-a")
        secondPlayer.stop()
    }

    func testNextAlwaysSwitchesToDifferentRandomStation() {
        // Even when the RNG keeps returning 0, next() excludes the current station.
        let player = makePlayer(picks: [0, 0, 1, 2, 0])
        player.toggle()
        engine.emit(.playing)
        var previousID = try? XCTUnwrap(player.currentStation?.id)
        XCTAssertEqual(previousID, "st-a")

        for _ in 0..<8 {
            player.next()
            engine.emit(.playing)
            let nextID = player.currentStation?.id
            XCTAssertNotNil(nextID)
            XCTAssertNotEqual(nextID, previousID, "next() must pick a station different from the current one")
            previousID = nextID
        }
    }

    func testBoundedFailureSkipTriesEachStationAtMostOnceThenFails() {
        let player = makePlayer(picks: [1, 0, 0, 0])
        engine.onLoad = { _, eng in
            eng.emit(.failed)
        }

        player.toggle()

        XCTAssertEqual(player.state, .failed)
        XCTAssertNil(player.currentStation)
        XCTAssertFalse(player.isActive)
        XCTAssertFalse(player.holdsAudioLease)
        XCTAssertEqual(engine.loadedURLs.count, sampleStations.count, "each station may be tried at most once per action")
        XCTAssertEqual(Set(engine.loadedURLs).count, sampleStations.count, "no station should be retried in the same action")
        XCTAssertFalse(nowPlaying.isActive)
        XCTAssertNil(coordinator.appliedPolicy)

        // Extra failure events after entering .failed must never trigger a retry loop.
        let countAfterFailure = engine.loadedURLs.count
        engine.emit(.failed)
        XCTAssertEqual(engine.loadedURLs.count, countAfterFailure)
        XCTAssertEqual(player.state, .failed)
    }

    func testPartialFailureSkipsToWorkingStation() {
        let player = makePlayer(picks: [0, 0, 0])
        player.toggle()
        XCTAssertEqual(player.currentStation?.id, "st-a")

        engine.emit(.failed)
        XCTAssertEqual(player.state, .loading)
        XCTAssertEqual(player.currentStation?.id, "st-b")

        engine.emit(.failed)
        XCTAssertEqual(player.state, .loading)
        XCTAssertEqual(player.currentStation?.id, "st-c")

        engine.emit(.playing)
        XCTAssertEqual(player.state, .playing)
        XCTAssertEqual(player.currentStation?.id, "st-c")
        XCTAssertEqual(engine.loadedURLs.count, 3)
        XCTAssertEqual(Set(engine.loadedURLs).count, 3)
    }

    func testNextFailureDoesNotRevisitPreviousStationAndRemainsBounded() {
        let player = makePlayer(picks: [0, 0, 0, 0])
        player.toggle()
        engine.emit(.playing)
        XCTAssertEqual(player.currentStation?.id, "st-a")

        engine.onLoad = { _, eng in
            eng.emit(.failed)
        }
        player.next()

        // Only st-b, st-c, st-d are attempted for next(); st-a is excluded and no retry occurs.
        let nextAttempts = Array(engine.loadedURLs.dropFirst())
        XCTAssertEqual(nextAttempts.count, sampleStations.count - 1)
        XCTAssertFalse(nextAttempts.contains(sampleStations[0].streamURL))
        XCTAssertEqual(Set(nextAttempts).count, sampleStations.count - 1)
        XCTAssertEqual(player.state, .failed)
    }

    func testRemoteCommandsHandlePlayPauseNextAndToggle() throws {
        let player = makePlayer(picks: [0, 0, 1])
        player.toggle()
        engine.emit(.playing)
        let commands = try XCTUnwrap(nowPlaying.commands)
        let initialID = player.currentStation?.id

        XCTAssertTrue(commands.nextTrack())
        engine.emit(.playing)
        XCTAssertNotEqual(player.currentStation?.id, initialID)

        XCTAssertTrue(commands.pause())
        XCTAssertEqual(player.state, .idle)

        XCTAssertTrue(commands.play())
        XCTAssertEqual(player.state, .loading)
        engine.emit(.playing)

        XCTAssertTrue(commands.togglePlayPause())
        XCTAssertEqual(player.state, .idle)
    }

    func testCatalogHasFourToEightVerifiedHTTPSStationsWithoutForbiddenSources() {
        let stations = LAABGMCatalog.stations
        XCTAssertGreaterThanOrEqual(stations.count, 4)
        XCTAssertLessThanOrEqual(stations.count, 8)
        XCTAssertEqual(Set(stations.map(\.id)).count, stations.count)

        let forbidden = ["youtube", "youtu.be", "yt-dlp", "claudefm", "mpv"]
        for station in stations {
            XCTAssertFalse(station.name.isEmpty)
            XCTAssertFalse(station.broadcaster.isEmpty)
            XCTAssertEqual(station.streamURL.scheme?.lowercased(), "https")
            let combined = "\(station.id) \(station.name) \(station.broadcaster) \(station.streamURL.absoluteString)".lowercased()
            for term in forbidden {
                XCTAssertFalse(combined.contains(term), "Catalog must not reference \(term)")
            }
        }
    }
}
#endif
