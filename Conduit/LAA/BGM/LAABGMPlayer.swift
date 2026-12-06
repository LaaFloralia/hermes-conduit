#if LAA_BUILD
import AVFAudio
import Combine
import Foundation
import OSLog

private let bgmLogger = Logger(subsystem: "com.laa.hortensia", category: "BGM")

enum LAABGMState: Equatable {
    case idle
    case loading
    case playing
    case pausedForVoice
    case failed
}

/// Manages random Lofi work-BGM playback on iPhone and Mac.
/// Never autoplays at launch; yields immediately to calls, voice conversations,
/// Read Aloud, dictation, recording, and system audio interruptions, then resumes
/// after a short debounce only if the user has not stopped playback.
@MainActor
final class LAABGMPlayer: ObservableObject {
    static let shared = LAABGMPlayer()

    @Published private(set) var state: LAABGMState = .idle
    @Published private(set) var currentStation: LAABGMStation?

    private let stations: [LAABGMStation]
    private let engine: LAABGMPlaybackEngine
    private let coordinator: VoiceAudioSessionCoordinator
    private let nowPlaying: LAABGMNowPlayingPresenting
    private let resumeDebounce: Duration
    private let randomIndex: (Int) -> Int

    private var audioLease: VoiceAudioLease?
    private var attemptedStationIDs: Set<String> = []
    private var awaitingSystemInterruptionEnd = false
    private var resumeTask: Task<Void, Never>?
    private var subscriptions: Set<AnyCancellable> = []

    init(
        stations: [LAABGMStation] = LAABGMCatalog.stations,
        engine: LAABGMPlaybackEngine? = nil,
        coordinator: VoiceAudioSessionCoordinator? = nil,
        nowPlaying: LAABGMNowPlayingPresenting? = nil,
        interruptionCenter: NotificationCenter = .default,
        resumeDebounce: Duration = .milliseconds(1500),
        randomIndex: @escaping (Int) -> Int = { Int.random(in: 0..<$0) }
    ) {
        self.stations = stations
        self.engine = engine ?? LAAAVPlayerBGMEngine()
        self.coordinator = coordinator ?? VoiceAudioSessionCoordinator.shared
        self.nowPlaying = nowPlaying ?? SystemLAABGMNowPlaying()
        self.resumeDebounce = resumeDebounce
        self.randomIndex = randomIndex

        self.engine.onEvent = { [weak self] event in
            self?.handleEngineEvent(event)
        }

        self.coordinator.onBackgroundMusicMustYield = { [weak self] in
            self?.pauseForVoiceIfNeeded()
        }

        self.coordinator.$hasVoiceOrSpeechOwner
            .combineLatest(self.coordinator.$isInNativeCall)
            .map { $0 || $1 }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] active in
                self?.handleVoiceOwnershipChange(active: active)
            }
            .store(in: &subscriptions)

        interruptionCenter.publisher(for: AVAudioSession.interruptionNotification)
            .sink { [weak self] notification in
                let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
                Task { @MainActor [weak self] in
                    self?.handleAudioSessionInterruption(rawType: rawType, rawOptions: rawOptions)
                }
            }
            .store(in: &subscriptions)
    }

    var isActive: Bool {
        switch state {
        case .loading, .playing, .pausedForVoice:
            return true
        case .idle, .failed:
            return false
        }
    }

    var holdsAudioLease: Bool {
        audioLease != nil
    }

    /// Toggles playback: starts a random station when idle/failed, or stops when active.
    func toggle() {
        if isActive {
            stop()
        } else {
            startRandomAction(excluding: [])
        }
    }

    /// Starts or resumes playback without forcing over an active voice/call session.
    @discardableResult
    func play() -> Bool {
        switch state {
        case .playing, .loading:
            return true
        case .pausedForVoice:
            guard !isBlockedByVoiceOrInterruption else { return false }
            guard let station = currentStation ?? pickStation(excluding: []) else {
                enterFailed()
                return false
            }
            attemptedStationIDs = []
            beginPlaying(station)
            return true
        case .idle, .failed:
            startRandomAction(excluding: [])
            return state == .loading || state == .playing
        }
    }

    /// Switches to a different random station (excluding the current station when >1 exist).
    func next() {
        guard !stations.isEmpty else {
            enterFailed()
            return
        }
        let excluded: Set<String>
        if stations.count > 1, let currentID = currentStation?.id {
            excluded = [currentID]
        } else {
            excluded = []
        }
        startRandomAction(excluding: excluded)
    }

    /// Stops playback explicitly. User-stopped playback never auto-resumes.
    func stop() {
        cancelPendingResume()
        awaitingSystemInterruptionEnd = false
        attemptedStationIDs = []
        engine.stop()
        nowPlaying.end()
        releaseAudioLease()
        currentStation = nil
        state = .idle
    }

    /// Handles an `AVAudioSession.interruptionNotification` payload directly.
    func handleAudioSessionInterruption(rawType: UInt?, rawOptions: UInt?) {
        guard let rawType, let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        switch type {
        case .began:
            cancelPendingResume()
            guard state == .playing || state == .loading || state == .pausedForVoice else { return }
            if !coordinator.hasVoiceOrSpeechOwner && !coordinator.isInNativeCall {
                awaitingSystemInterruptionEnd = true
            }
            if state == .playing || state == .loading {
                engine.pause()
                nowPlaying.end()
                releaseAudioLease()
                state = .pausedForVoice
            }
        case .ended:
            guard awaitingSystemInterruptionEnd else { return }
            awaitingSystemInterruptionEnd = false
            guard state == .pausedForVoice else { return }
            let options = rawOptions.map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
            if options.contains(.shouldResume) {
                scheduleResumeIfAppropriate(
                    coordinatorBlocked: coordinator.hasVoiceOrSpeechOwner || coordinator.isInNativeCall
                )
            } else {
                // Another media app claimed audio permanently; do not steal it back.
                stop()
            }
        @unknown default:
            break
        }
    }

    // MARK: - Internal flow

    private var isBlockedByVoiceOrInterruption: Bool {
        coordinator.hasVoiceOrSpeechOwner || coordinator.isInNativeCall || awaitingSystemInterruptionEnd
    }

    private func startRandomAction(excluding initialExcluded: Set<String>) {
        cancelPendingResume()
        attemptedStationIDs = initialExcluded
        guard let station = pickStation(excluding: attemptedStationIDs) else {
            enterFailed()
            return
        }
        beginPlaying(station)
    }

    private func pickStation(excluding excludedIDs: Set<String>) -> LAABGMStation? {
        LAABGMCatalog.randomStation(excluding: excludedIDs, from: stations, using: randomIndex)
    }

    private func beginPlaying(_ station: LAABGMStation) {
        cancelPendingResume()
        attemptedStationIDs.insert(station.id)
        currentStation = station

        if isBlockedByVoiceOrInterruption {
            // Never acquire, silence, delay, or re-route while voice/call owns audio.
            engine.pause()
            nowPlaying.end()
            releaseAudioLease()
            state = .pausedForVoice
            return
        }

        if audioLease == nil {
            do {
                audioLease = try coordinator.acquire(.backgroundMusic)
            } catch {
                bgmLogger.notice("BGM audio lease unavailable: \(error.localizedDescription, privacy: .public)")
                if coordinator.isInNativeCall || coordinator.hasVoiceOrSpeechOwner {
                    engine.pause()
                    nowPlaying.end()
                    state = .pausedForVoice
                } else {
                    enterFailed()
                }
                return
            }
        }

        state = .loading
        nowPlaying.begin(station: station, isPlaying: false, commands: remoteCommands())
        engine.loadAndPlay(url: station.streamURL)
    }

    private func handleEngineEvent(_ event: LAABGMPlaybackEvent) {
        switch event {
        case .playing:
            guard state == .loading || state == .playing else { return }
            state = .playing
            if let station = currentStation {
                nowPlaying.update(station: station, isPlaying: true)
            }
        case .failed:
            guard state == .loading || state == .playing else { return }
            if let fallback = pickStation(excluding: attemptedStationIDs) {
                bgmLogger.info("BGM station failed; trying fallback \(fallback.id, privacy: .public)")
                beginPlaying(fallback)
            } else {
                bgmLogger.notice("BGM exhausted all candidate stations for this action")
                enterFailed()
            }
        }
    }

    private func handleVoiceOwnershipChange(active: Bool) {
        if active {
            pauseForVoiceIfNeeded()
        } else {
            // @Published delivers in willSet before the stored property flips;
            // pass the incoming state here and re-verify live properties after debounce.
            scheduleResumeIfAppropriate(coordinatorBlocked: false)
        }
    }

    private func pauseForVoiceIfNeeded() {
        cancelPendingResume()
        guard state == .playing || state == .loading else { return }
        engine.pause()
        nowPlaying.end()
        releaseAudioLease()
        state = .pausedForVoice
    }

    private func scheduleResumeIfAppropriate(coordinatorBlocked: Bool) {
        guard state == .pausedForVoice, !coordinatorBlocked, !awaitingSystemInterruptionEnd else { return }
        cancelPendingResume()
        resumeTask = Task { @MainActor [weak self, resumeDebounce] in
            try? await Task.sleep(for: resumeDebounce)
            guard let self, !Task.isCancelled else { return }
            self.resumeTask = nil
            guard self.state == .pausedForVoice, !self.isBlockedByVoiceOrInterruption else { return }
            guard let station = self.currentStation ?? self.pickStation(excluding: []) else {
                self.enterFailed()
                return
            }
            self.attemptedStationIDs = []
            self.beginPlaying(station)
        }
    }

    private func enterFailed() {
        cancelPendingResume()
        awaitingSystemInterruptionEnd = false
        attemptedStationIDs = []
        engine.stop()
        nowPlaying.end()
        releaseAudioLease()
        currentStation = nil
        state = .failed
    }

    private func releaseAudioLease() {
        guard let lease = audioLease else { return }
        audioLease = nil
        coordinator.release(lease)
    }

    private func cancelPendingResume() {
        resumeTask?.cancel()
        resumeTask = nil
    }

    private func remoteCommands() -> LAABGMRemoteCommands {
        LAABGMRemoteCommands(
            play: { [weak self] in
                guard let self else { return false }
                return self.play()
            },
            pause: { [weak self] in
                guard let self, self.isActive else { return false }
                self.stop()
                return true
            },
            togglePlayPause: { [weak self] in
                guard let self else { return false }
                self.toggle()
                return true
            },
            stop: { [weak self] in
                guard let self, self.isActive else { return false }
                self.stop()
                return true
            },
            nextTrack: { [weak self] in
                guard let self else { return false }
                self.next()
                return self.state != .failed
            }
        )
    }
}
#endif
