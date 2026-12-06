#if LAA_BUILD
import AVFAudio
import Foundation
import XCTest
@testable import Conduit

@MainActor
final class LAABGMVoiceExclusivityTests: XCTestCase {
    private var session: BGMFakeVoiceAudioSession!
    private var coordinator: VoiceAudioSessionCoordinator!
    private var engine: FakeLAABGMPlaybackEngine!
    private var nowPlaying: FakeLAABGMNowPlaying!
    private var interruptionCenter: NotificationCenter!

    private let sampleStations: [LAABGMStation] = [
        LAABGMStation(id: "st-a", name: "Station A", broadcaster: "Op A", streamURL: URL(string: "https://example.invalid/a.mp3")!),
        LAABGMStation(id: "st-b", name: "Station B", broadcaster: "Op B", streamURL: URL(string: "https://example.invalid/b.mp3")!),
    ]

    override func setUp() {
        super.setUp()
        session = BGMFakeVoiceAudioSession()
        coordinator = VoiceAudioSessionCoordinator(session: session)
        engine = FakeLAABGMPlaybackEngine()
        nowPlaying = FakeLAABGMNowPlaying()
        interruptionCenter = NotificationCenter()
    }

    private func makePlayer(debounce: Duration = .milliseconds(45)) -> LAABGMPlayer {
        LAABGMPlayer(
            stations: sampleStations,
            engine: engine,
            coordinator: coordinator,
            nowPlaying: nowPlaying,
            interruptionCenter: interruptionCenter,
            resumeDebounce: debounce,
            randomIndex: { _ in 0 }
        )
    }

    func testVoiceIntentsWinOverMusicAndMusicOutranksWakeListening() throws {
        // Music reuses the standalone playback configuration and outranks wakeListening.
        session.isOtherAudioPlaying = false
        var wakeYields = 0
        var wakeLease: VoiceAudioLease? = try coordinator.acquire(.wakeListening)
        coordinator.onWakeListenerMustYield = { [weak self] in
            wakeYields += 1
            if let self, let lease = wakeLease {
                self.coordinator.release(lease)
                wakeLease = nil
            }
        }

        let musicLease = try coordinator.acquire(.backgroundMusic)
        XCTAssertEqual(wakeYields, 1, "backgroundMusic must outrank wakeListening")
        XCTAssertEqual(coordinator.appliedPolicy, .backgroundMusic)
        XCTAssertEqual(session.categoryCalls.last?.category, .playback)
        XCTAssertEqual(session.categoryCalls.last?.mode, VoiceAudioSessionConfiguration.standaloneNowPlaying.mode)
        XCTAssertEqual(session.categoryCalls.last?.options, VoiceAudioSessionConfiguration.standaloneNowPlaying.options)
        XCTAssertTrue(coordinator.hasOwnersOtherThanWakeListening)
        XCTAssertFalse(coordinator.hasVoiceOrSpeechOwner)

        // Standalone playback (Read Aloud) wins over backgroundMusic.
        let standaloneLease = try coordinator.acquire(.standalonePlayback)
        XCTAssertEqual(coordinator.appliedPolicy, .standalonePlayback)
        XCTAssertTrue(coordinator.hasVoiceOrSpeechOwner)

        // Conversation playback and capture win over both standalone and backgroundMusic.
        let playbackLease = try coordinator.acquire(.conversationPlayback)
        XCTAssertEqual(coordinator.appliedPolicy, .conversation)
        let captureLease = try coordinator.acquire(.conversationCapture)
        XCTAssertEqual(coordinator.appliedPolicy, .conversation)

        // Acquiring backgroundMusic while conversation is active never downgrades conversation.
        session.resetRecordings()
        let secondMusicLease = try coordinator.acquire(.backgroundMusic)
        XCTAssertEqual(coordinator.appliedPolicy, .conversation)
        XCTAssertTrue(session.categoryCalls.isEmpty, "music must never reconfigure an active conversation")

        coordinator.release(secondMusicLease)
        coordinator.release(captureLease)
        coordinator.release(playbackLease)
        XCTAssertEqual(coordinator.appliedPolicy, .standalonePlayback)

        coordinator.release(standaloneLease)
        XCTAssertEqual(coordinator.appliedPolicy, .backgroundMusic)
        XCTAssertFalse(coordinator.hasVoiceOrSpeechOwner)

        coordinator.release(musicLease)
        XCTAssertNil(coordinator.appliedPolicy)

        // With other audio playing, backgroundMusic reuses standalonePlayback mix/duck configuration.
        session.isOtherAudioPlaying = true
        let mixMusicLease = try coordinator.acquire(.backgroundMusic)
        XCTAssertEqual(session.categoryCalls.last?.category, VoiceAudioSessionConfiguration.standalonePlayback.category)
        XCTAssertEqual(session.categoryCalls.last?.mode, VoiceAudioSessionConfiguration.standalonePlayback.mode)
        XCTAssertEqual(session.categoryCalls.last?.options, VoiceAudioSessionConfiguration.standalonePlayback.options)
        coordinator.release(mixMusicLease)
    }

    func testPausesAndReleasesLeaseOnConversationCaptureDictationAndRecording() throws {
        let player = makePlayer()
        player.toggle()
        engine.emit(.playing)
        XCTAssertEqual(player.state, .playing)
        XCTAssertTrue(player.holdsAudioLease)

        // Conversation calls (Haru / Local Live / Gemini Live), dictation, and voice recording
        // all acquire .conversationCapture on VoiceAudioSessionCoordinator.
        let captureLease = try coordinator.acquire(.conversationCapture)

        XCTAssertEqual(player.state, .pausedForVoice)
        XCTAssertFalse(player.holdsAudioLease, "BGM must release its lease immediately when voice starts")
        XCTAssertEqual(engine.pauseCount, 1)
        XCTAssertFalse(nowPlaying.isActive)
        XCTAssertEqual(coordinator.appliedPolicy, .conversation)

        coordinator.release(captureLease)
    }

    func testPausesAndReleasesLeaseOnStandalonePlaybackReadAloud() throws {
        let player = makePlayer()
        player.toggle()
        engine.emit(.playing)
        XCTAssertTrue(nowPlaying.isActive)

        let readAloudLease = try coordinator.acquire(.standalonePlayback)

        XCTAssertEqual(player.state, .pausedForVoice)
        XCTAssertFalse(player.holdsAudioLease)
        XCTAssertEqual(engine.pauseCount, 1)
        XCTAssertFalse(nowPlaying.isActive, "BGM must drop Now Playing before Read Aloud takes ownership")
        XCTAssertEqual(coordinator.appliedPolicy, .standalonePlayback)

        coordinator.release(readAloudLease)
    }

    func testPausesOnNativeCallWithoutDeactivatingCallKitAndResumesAfterCallEnds() async throws {
        let player = makePlayer(debounce: .milliseconds(45))
        player.toggle()
        engine.emit(.playing)
        let playedStationID = player.currentStation?.id
        session.resetRecordings()

        coordinator.configureForNativeCall()

        XCTAssertEqual(player.state, .pausedForVoice)
        XCTAssertFalse(player.holdsAudioLease)
        XCTAssertEqual(engine.pauseCount, 1)
        XCTAssertEqual(session.deactivationCount, 0, "BGM lease release must never deactivate CallKit's audio session")
        XCTAssertEqual(session.categoryCalls.last?.category, VoiceAudioSessionConfiguration.nativeCall.category)
        XCTAssertEqual(session.categoryCalls.last?.mode, VoiceAudioSessionConfiguration.nativeCall.mode)

        coordinator.nativeCallEnded()
        XCTAssertEqual(player.state, .pausedForVoice, "resume must wait for the debounce window")

        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(player.state, .loading)
        XCTAssertEqual(player.currentStation?.id, playedStationID)
        XCTAssertTrue(player.holdsAudioLease)
        XCTAssertEqual(engine.loadedURLs.count, 2)
    }

    func testResumesAfterVoiceReleaseAndCancelsDebounceIfVoiceReturns() async throws {
        let player = makePlayer(debounce: .milliseconds(70))
        player.toggle()
        engine.emit(.playing)

        let firstVoice = try coordinator.acquire(.conversationCapture)
        XCTAssertEqual(player.state, .pausedForVoice)

        coordinator.release(firstVoice)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(player.state, .pausedForVoice, "must not resume before debounce completes")

        // A second speech owner (e.g. Read Aloud) starts before the debounce fires.
        let secondVoice = try coordinator.acquire(.standalonePlayback)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(player.state, .pausedForVoice, "pending resume must cancel when another voice owner appears")
        XCTAssertEqual(engine.loadedURLs.count, 1)
        XCTAssertFalse(player.holdsAudioLease)

        // Once the second owner finishes, debounce completes and BGM resumes cleanly.
        coordinator.release(secondVoice)
        try await Task.sleep(for: .milliseconds(140))
        XCTAssertEqual(player.state, .loading)
        XCTAssertTrue(player.holdsAudioLease)
        XCTAssertEqual(engine.loadedURLs.count, 2)
    }

    func testDoesNotResumeAfterUserStop() async throws {
        let player = makePlayer(debounce: .milliseconds(40))
        player.toggle()
        engine.emit(.playing)

        let voiceLease = try coordinator.acquire(.conversationCapture)
        XCTAssertEqual(player.state, .pausedForVoice)

        // User explicitly stops BGM while paused for voice.
        player.stop()
        XCTAssertEqual(player.state, .idle)
        XCTAssertNil(player.currentStation)

        coordinator.release(voiceLease)
        try await Task.sleep(for: .milliseconds(110))
        XCTAssertEqual(player.state, .idle, "user-stopped BGM must never auto-resume")
        XCTAssertFalse(player.holdsAudioLease)
        XCTAssertEqual(engine.loadedURLs.count, 1)
    }

    func testPlayDuringActiveVoiceNeverTouchesAudioSession() async throws {
        let player = makePlayer(debounce: .milliseconds(40))
        let voiceLease = try coordinator.acquire(.conversationCapture)
        session.resetRecordings()

        player.toggle()

        XCTAssertEqual(player.state, .pausedForVoice)
        XCTAssertFalse(player.holdsAudioLease)
        XCTAssertTrue(engine.loadedURLs.isEmpty)
        XCTAssertTrue(session.categoryCalls.isEmpty, "BGM must never touch audio category during active voice")
        XCTAssertEqual(session.activationCount, 0)
        XCTAssertEqual(session.deactivationCount, 0)

        coordinator.release(voiceLease)
        try await Task.sleep(for: .milliseconds(110))
        XCTAssertEqual(player.state, .loading)
        XCTAssertTrue(player.holdsAudioLease)
        XCTAssertEqual(engine.loadedURLs.count, 1)
    }

    func testAudioSessionInterruptionBeganAndEndedWithShouldResume() async throws {
        let player = makePlayer(debounce: .milliseconds(40))
        player.toggle()
        engine.emit(.playing)

        interruptionCenter.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
        )
        await Task.yield()
        try await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(player.state, .pausedForVoice)
        XCTAssertFalse(player.holdsAudioLease)
        XCTAssertFalse(nowPlaying.isActive)

        interruptionCenter.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [
                AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
                AVAudioSessionInterruptionOptionKey: AVAudioSession.InterruptionOptions.shouldResume.rawValue,
            ]
        )
        try await Task.sleep(for: .milliseconds(110))

        XCTAssertEqual(player.state, .loading)
        XCTAssertTrue(player.holdsAudioLease)
        XCTAssertEqual(engine.loadedURLs.count, 2)
    }

    func testAudioSessionInterruptionEndedWithoutShouldResumeDoesNotResume() async throws {
        let player = makePlayer(debounce: .milliseconds(40))
        player.toggle()
        engine.emit(.playing)

        interruptionCenter.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue]
        )
        await Task.yield()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(player.state, .pausedForVoice)

        interruptionCenter.post(
            name: AVAudioSession.interruptionNotification,
            object: nil,
            userInfo: [
                AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
                AVAudioSessionInterruptionOptionKey: UInt(0),
            ]
        )
        try await Task.sleep(for: .milliseconds(110))

        XCTAssertEqual(player.state, .idle)
        XCTAssertFalse(player.holdsAudioLease)
        XCTAssertEqual(engine.loadedURLs.count, 1)
    }
}
#endif
