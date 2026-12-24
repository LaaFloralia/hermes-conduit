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

/// Manages Work BGM playback on iPhone and Mac across two sources:
/// 1. LAA Official dopamine-focus instrumental tracks (hosted on Bridge, cached locally)
/// 2. Free public Lofi internet-radio streams (`docs/laa/BGM.md`)
///
/// Never autoplays at launch; yields synchronously to calls, voice conversations,
/// Read Aloud, dictation, recording, and system audio interruptions, then resumes
/// after a short debounce only if the user has not stopped playback.
@MainActor
final class LAABGMPlayer: ObservableObject {
    static let shared: LAABGMPlayer = {
        #if DEBUG
        if LAABGMFixture.isOn { return LAABGMFixture.player() }
        #endif
        return LAABGMPlayer(repository: LAADiskBGMTrackRepository.shared, defaults: .standard)
    }()

    private enum DefaultsKey {
        static let source = "laa.bgm.source"
        static let selectedOfficialTrackID = "laa.bgm.officialTrackID"
        static let loopMode = "laa.bgm.loopMode"
        static let volume = "laa.bgm.volume"
    }

    @Published private(set) var state: LAABGMState = .idle
    @Published private(set) var currentStation: LAABGMStation?
    @Published private(set) var currentOfficialTrack: LAABGMOfficialTrack?
    @Published private(set) var officialTracks: [LAABGMOfficialTrack] = []
    @Published private(set) var isRefreshingCatalog = false
    @Published private(set) var catalogError: String?
    /// Approximate elapsed playback seconds for determinate Official track progress (Style #05 LED bar).
    @Published private(set) var elapsedSeconds: Double = 0

    @Published var source: LAABGMSource {
        didSet {
            defaults?.set(source.rawValue, forKey: DefaultsKey.source)
        }
    }

    @Published var selectedOfficialTrackID: String? {
        didSet {
            if let id = selectedOfficialTrackID {
                defaults?.set(id, forKey: DefaultsKey.selectedOfficialTrackID)
            } else {
                defaults?.removeObject(forKey: DefaultsKey.selectedOfficialTrackID)
            }
        }
    }

    @Published var loopMode: LAABGMLoopMode {
        didSet {
            defaults?.set(loopMode.rawValue, forKey: DefaultsKey.loopMode)
        }
    }

    @Published var volume: Double {
        didSet {
            let clamped = min(max(volume.isFinite ? volume : LAABGMVolumeMath.defaultUserVolume, 0.0), 1.0)
            if clamped != volume {
                volume = clamped
                return
            }
            defaults?.set(clamped, forKey: DefaultsKey.volume)
            applyCurrentVolumeToEngine()
        }
    }

    private let stations: [LAABGMStation]
    private let engine: LAABGMPlaybackEngine
    private let coordinator: VoiceAudioSessionCoordinator
    private let nowPlaying: LAABGMNowPlayingPresenting
    private let repository: LAABGMTrackRepository?
    private let defaults: UserDefaults?
    private let resumeDebounce: Duration
    private let randomIndex: (Int) -> Int

    private weak var lastBridge: LAABridgeSession?
    private var audioLease: VoiceAudioLease?
    private var attemptedStationIDs: Set<String> = []
    private var attemptedOfficialIDs: Set<String> = []
    private var awaitingSystemInterruptionEnd = false
    private var resumeTask: Task<Void, Never>?
    private var downloadTask: Task<Void, Never>?
    private var elapsedTask: Task<Void, Never>?
    private var actionToken: UInt64 = 0
    private var subscriptions: Set<AnyCancellable> = []

    init(
        stations: [LAABGMStation] = LAABGMCatalog.stations,
        officialTracks: [LAABGMOfficialTrack]? = nil,
        engine: LAABGMPlaybackEngine? = nil,
        coordinator: VoiceAudioSessionCoordinator? = nil,
        nowPlaying: LAABGMNowPlayingPresenting? = nil,
        repository: LAABGMTrackRepository? = nil,
        defaults: UserDefaults? = nil,
        interruptionCenter: NotificationCenter = .default,
        resumeDebounce: Duration = .milliseconds(1500),
        randomIndex: @escaping (Int) -> Int = { Int.random(in: 0..<$0) }
    ) {
        self.stations = stations
        self.engine = engine ?? LAAAVPlayerBGMEngine()
        self.coordinator = coordinator ?? VoiceAudioSessionCoordinator.shared
        self.nowPlaying = nowPlaying ?? SystemLAABGMNowPlaying()
        self.repository = repository
        self.defaults = defaults
        self.resumeDebounce = resumeDebounce
        self.randomIndex = randomIndex

        let initialTracks = officialTracks ?? repository?.loadCachedManifest() ?? []
        self.officialTracks = initialTracks

        if let rawSource = defaults?.string(forKey: DefaultsKey.source),
           let parsedSource = LAABGMSource(rawValue: rawSource) {
            self.source = parsedSource
        } else if !initialTracks.isEmpty || repository != nil {
            self.source = .official
        } else {
            self.source = .lofiRadio
        }

        self.selectedOfficialTrackID = defaults?.string(forKey: DefaultsKey.selectedOfficialTrackID)

        if let rawLoop = defaults?.string(forKey: DefaultsKey.loopMode),
           let parsedLoop = LAABGMLoopMode(rawValue: rawLoop) {
            self.loopMode = parsedLoop
        } else {
            self.loopMode = .loopOne
        }

        if let defaults, defaults.object(forKey: DefaultsKey.volume) != nil {
            let stored = defaults.double(forKey: DefaultsKey.volume)
            self.volume = min(max(stored.isFinite ? stored : LAABGMVolumeMath.defaultUserVolume, 0.0), 1.0)
        } else {
            self.volume = LAABGMVolumeMath.defaultUserVolume
        }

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

    var currentDisplayTitle: String? {
        currentOfficialTrack?.title ?? currentStation?.name
    }

    var currentDisplaySubtitle: String? {
        currentOfficialTrack?.titleJa ?? currentStation?.broadcaster
    }

    /// True if `track` already has a verified audio file cached locally.
    func isTrackCached(_ track: LAABGMOfficialTrack) -> Bool {
        repository?.cachedFileURL(for: track) != nil
    }

    // MARK: - Catalog refresh & selection

    /// Refreshes the LAA official Work BGM catalog from the paired Mac mini Bridge.
    func refreshCatalog(bridge: LAABridgeSession) async {
        lastBridge = bridge
        guard let repository else { return }
        guard !isRefreshingCatalog else { return }
        isRefreshingCatalog = true
        catalogError = nil
        defer { isRefreshingCatalog = false }

        do {
            let tracks = try await repository.fetchManifest(bridge: bridge)
            officialTracks = tracks
            if let currentID = selectedOfficialTrackID,
               !tracks.contains(where: { $0.id == currentID }) {
                selectedOfficialTrackID = tracks.first?.id
            } else if selectedOfficialTrackID == nil {
                selectedOfficialTrackID = tracks.first?.id
            }
        } catch is CancellationError {
            return
        } catch {
            bgmLogger.notice("Work BGM manifest refresh failed: \(error.localizedDescription, privacy: .public)")
            if officialTracks.isEmpty {
                catalogError = "Macに接続すると、LAA公式の作業用BGMを読み込めます。"
            }
        }
    }

    /// Switches source (`LAA Official` vs `Lofi Radio`). If playback is active, transitions smoothly.
    func setSource(_ newSource: LAABGMSource, bridge: LAABridgeSession? = nil) {
        if let bridge { lastBridge = bridge }
        guard source != newSource else { return }
        let wasActive = isActive
        source = newSource
        if wasActive {
            switch newSource {
            case .official:
                startOfficialAction(preferredTrack: resolvedSelectedOfficialTrack(), bridge: lastBridge)
            case .lofiRadio:
                startRandomStationAction(excluding: [])
            }
        }
    }

    /// Updates loop mode for LAA Official tracks; if currently playing an official track, applies immediately.
    func setLoopMode(_ newMode: LAABGMLoopMode, bridge: LAABridgeSession? = nil) {
        if let bridge { lastBridge = bridge }
        guard loopMode != newMode else { return }
        loopMode = newMode
        if state == .playing, let track = currentOfficialTrack, let repository,
           let cachedURL = repository.cachedFileURL(for: track) {
            playResolvedOfficialFile(url: cachedURL, track: track)
        }
    }

    /// Selects a specific LAA official track and optionally starts playback immediately.
    func selectOfficialTrack(_ track: LAABGMOfficialTrack, bridge: LAABridgeSession? = nil, playImmediately: Bool = true) {
        if let bridge { lastBridge = bridge }
        source = .official
        selectedOfficialTrackID = track.id
        if playImmediately {
            startOfficialAction(preferredTrack: track, bridge: lastBridge)
        }
    }

    /// Selects a specific Lofi Radio station and starts playback immediately.
    func selectStation(_ station: LAABGMStation) {
        source = .lofiRadio
        cancelPendingResume()
        cancelDownload()
        actionToken &+= 1
        attemptedStationIDs = []
        attemptedOfficialIDs = []
        beginPlayingStation(station)
    }

    // MARK: - Playback controls

    /// Toggles playback: starts when idle/failed, or stops when active.
    func toggle() {
        toggle(bridge: lastBridge)
    }

    func toggle(bridge: LAABridgeSession?) {
        if let bridge { lastBridge = bridge }
        if isActive {
            stop()
        } else {
            startForCurrentSource(bridge: lastBridge)
        }
    }

    /// Starts or resumes playback without forcing over an active voice/call session.
    @discardableResult
    func play() -> Bool {
        play(bridge: lastBridge)
    }

    @discardableResult
    func play(bridge: LAABridgeSession?) -> Bool {
        if let bridge { lastBridge = bridge }
        switch state {
        case .playing, .loading:
            return true
        case .pausedForVoice:
            guard !isBlockedByVoiceOrInterruption else { return false }
            if let track = currentOfficialTrack {
                attemptedOfficialIDs = []
                beginPlayingOfficialTrack(track, bridge: lastBridge)
                return state == .loading || state == .playing
            }
            if let station = currentStation {
                attemptedStationIDs = []
                beginPlayingStation(station)
                return state == .loading || state == .playing
            }
            startForCurrentSource(bridge: lastBridge)
            return state == .loading || state == .playing
        case .idle, .failed:
            startForCurrentSource(bridge: lastBridge)
            return state == .loading || state == .playing
        }
    }

    /// Advances to the next official track or a different random Lofi station.
    func next() {
        next(bridge: lastBridge)
    }

    func next(bridge: LAABridgeSession?) {
        if let bridge { lastBridge = bridge }
        if source == .official, !officialTracks.isEmpty {
            let nextTrack = pickNextOfficialTrack(manualSkip: true)
            guard let nextTrack else {
                enterFailed()
                return
            }
            selectedOfficialTrackID = nextTrack.id
            startOfficialAction(preferredTrack: nextTrack, bridge: lastBridge)
            return
        }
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
        startRandomStationAction(excluding: excluded)
    }

    /// Steps back to the previous official track (wrapping cleanly) or selects a different Lofi station.
    func previous() {
        previous(bridge: lastBridge)
    }

    func previous(bridge: LAABridgeSession?) {
        if let bridge { lastBridge = bridge }
        if source == .official, !officialTracks.isEmpty {
            let prevTrack = pickPreviousOfficialTrack()
            guard let prevTrack else {
                enterFailed()
                return
            }
            selectedOfficialTrackID = prevTrack.id
            elapsedSeconds = 0
            startOfficialAction(preferredTrack: prevTrack, bridge: lastBridge)
            return
        }
        guard !stations.isEmpty else {
            enterFailed()
            return
        }
        if let currentID = currentStation?.id,
           let idx = stations.firstIndex(where: { $0.id == currentID }) {
            let prevIdx = (idx - 1 + stations.count) % stations.count
            selectStation(stations[prevIdx])
            return
        }
        startRandomStationAction(excluding: [])
    }

    /// Stops playback explicitly. User-stopped playback never auto-resumes.
    func stop() {
        actionToken &+= 1
        cancelPendingResume()
        cancelDownload()
        stopElapsedTicker(reset: true)
        awaitingSystemInterruptionEnd = false
        attemptedStationIDs = []
        attemptedOfficialIDs = []
        engine.stop()
        nowPlaying.end()
        releaseAudioLease()
        currentStation = nil
        currentOfficialTrack = nil
        state = .idle
    }

    /// Handles an `AVAudioSession.interruptionNotification` payload directly.
    func handleAudioSessionInterruption(rawType: UInt?, rawOptions: UInt?) {
        guard let rawType, let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        switch type {
        case .began:
            cancelPendingResume()
            cancelDownload()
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

    private func resolvedSelectedOfficialTrack() -> LAABGMOfficialTrack? {
        if let id = selectedOfficialTrackID,
           let match = officialTracks.first(where: { $0.id == id }) {
            return match
        }
        return officialTracks.first
    }

    private func startForCurrentSource(bridge: LAABridgeSession?) {
        if source == .official {
            if let track = resolvedSelectedOfficialTrack() {
                startOfficialAction(preferredTrack: track, bridge: bridge)
                return
            }
            if let bridge, bridge.status == .paired, repository != nil {
                // Lazy manifest fetch on first tap when paired.
                cancelPendingResume()
                cancelDownload()
                actionToken &+= 1
                let token = actionToken
                state = .loading
                downloadTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.refreshCatalog(bridge: bridge)
                    guard !Task.isCancelled, self.actionToken == token else { return }
                    if let first = self.resolvedSelectedOfficialTrack() {
                        self.beginPlayingOfficialTrack(first, bridge: bridge)
                    } else if !self.stations.isEmpty {
                        self.startRandomStationAction(excluding: [])
                    } else {
                        self.enterFailed()
                    }
                }
                return
            }
            // Fall back cleanly to Lofi Radio when unpaired and no official tracks are cached.
            if !stations.isEmpty {
                startRandomStationAction(excluding: [])
                return
            }
            enterFailed()
            return
        }
        startRandomStationAction(excluding: [])
    }

    private func startOfficialAction(preferredTrack: LAABGMOfficialTrack?, bridge: LAABridgeSession?) {
        cancelPendingResume()
        cancelDownload()
        attemptedOfficialIDs = []
        attemptedStationIDs = []
        guard let track = preferredTrack ?? resolvedSelectedOfficialTrack() else {
            if !stations.isEmpty {
                startRandomStationAction(excluding: [])
            } else {
                enterFailed()
            }
            return
        }
        selectedOfficialTrackID = track.id
        beginPlayingOfficialTrack(track, bridge: bridge)
    }

    private func beginPlayingOfficialTrack(_ track: LAABGMOfficialTrack, bridge: LAABridgeSession?) {
        cancelPendingResume()
        cancelDownload()
        actionToken &+= 1
        let token = actionToken
        attemptedOfficialIDs.insert(track.id)
        currentStation = nil
        currentOfficialTrack = track

        if isBlockedByVoiceOrInterruption {
            engine.pause()
            nowPlaying.end()
            releaseAudioLease()
            state = .pausedForVoice
            return
        }

        if let repository, let cachedURL = repository.cachedFileURL(for: track) {
            playResolvedOfficialFile(url: cachedURL, track: track)
            return
        }

        guard let repository else {
            enterFailed()
            return
        }

        state = .loading
        downloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let fileURL = try await repository.resolvePlayableFileURL(for: track, bridge: bridge ?? self.lastBridge)
                guard !Task.isCancelled, self.actionToken == token else { return }
                self.downloadTask = nil
                self.playResolvedOfficialFile(url: fileURL, track: track)
            } catch is CancellationError {
                return
            } catch {
                guard self.actionToken == token else { return }
                self.downloadTask = nil
                bgmLogger.notice("Official BGM download failed for \(track.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
                if let fallback = LAABGMCatalog.randomOfficialTrack(
                    excluding: self.attemptedOfficialIDs,
                    from: self.officialTracks,
                    using: self.randomIndex
                ) {
                    self.beginPlayingOfficialTrack(fallback, bridge: bridge ?? self.lastBridge)
                } else {
                    self.enterFailed()
                }
            }
        }
    }

    private func playResolvedOfficialFile(url: URL, track: LAABGMOfficialTrack) {
        if isBlockedByVoiceOrInterruption {
            engine.pause()
            nowPlaying.end()
            releaseAudioLease()
            state = .pausedForVoice
            return
        }
        guard acquireAudioLeaseIfNeeded() else { return }

        state = .loading
        let metadata = LAABGMNowPlayingMetadata(track: track)
        nowPlaying.begin(metadata: metadata, isPlaying: false, commands: remoteCommands())
        let gain = LAABGMVolumeMath.effectiveGain(
            userVolume: volume,
            trackGainDb: track.recommendedPlaybackGainDb
        )
        engine.loadAndPlay(url: url, loop: loopMode == .loopOne, volume: gain)
    }

    private func startRandomStationAction(excluding initialExcluded: Set<String>) {
        cancelPendingResume()
        cancelDownload()
        actionToken &+= 1
        attemptedStationIDs = initialExcluded
        attemptedOfficialIDs = []
        guard let station = pickStation(excluding: attemptedStationIDs) else {
            enterFailed()
            return
        }
        beginPlayingStation(station)
    }

    private func pickStation(excluding excludedIDs: Set<String>) -> LAABGMStation? {
        LAABGMCatalog.randomStation(excluding: excludedIDs, from: stations, using: randomIndex)
    }

    private func pickNextOfficialTrack(manualSkip: Bool) -> LAABGMOfficialTrack? {
        guard !officialTracks.isEmpty else { return nil }
        if officialTracks.count == 1 { return officialTracks[0] }
        let currentID = currentOfficialTrack?.id ?? selectedOfficialTrackID
        if loopMode == .shuffle {
            let excluded: Set<String> = currentID.map { [$0] } ?? []
            return LAABGMCatalog.randomOfficialTrack(excluding: excluded, from: officialTracks, using: randomIndex)
        }
        if !manualSkip, loopMode == .loopOne,
           let currentID, let same = officialTracks.first(where: { $0.id == currentID }) {
            return same
        }
        if let currentID, let idx = officialTracks.firstIndex(where: { $0.id == currentID }) {
            return officialTracks[(idx + 1) % officialTracks.count]
        }
        return officialTracks.first
    }

    private func pickPreviousOfficialTrack() -> LAABGMOfficialTrack? {
        guard !officialTracks.isEmpty else { return nil }
        if officialTracks.count == 1 { return officialTracks[0] }
        let currentID = currentOfficialTrack?.id ?? selectedOfficialTrackID
        if let currentID, let idx = officialTracks.firstIndex(where: { $0.id == currentID }) {
            return officialTracks[(idx - 1 + officialTracks.count) % officialTracks.count]
        }
        return officialTracks.last
    }

    private func startElapsedTicker(reset: Bool) {
        elapsedTask?.cancel()
        if reset { elapsedSeconds = 0 }
        guard source == .official else { return }
        elapsedTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.state == .playing, self.source == .official else { break }
                self.elapsedSeconds += 1
            }
        }
    }

    private func stopElapsedTicker(reset: Bool) {
        elapsedTask?.cancel()
        elapsedTask = nil
        if reset { elapsedSeconds = 0 }
    }

    private func beginPlayingStation(_ station: LAABGMStation) {
        cancelPendingResume()
        cancelDownload()
        attemptedStationIDs.insert(station.id)
        currentOfficialTrack = nil
        currentStation = station

        if isBlockedByVoiceOrInterruption {
            // Never acquire, silence, delay, or re-route while voice/call owns audio.
            engine.pause()
            nowPlaying.end()
            releaseAudioLease()
            state = .pausedForVoice
            return
        }

        guard acquireAudioLeaseIfNeeded() else { return }

        state = .loading
        nowPlaying.begin(station: station, isPlaying: false, commands: remoteCommands())
        let gain = LAABGMVolumeMath.effectiveGain(userVolume: volume, trackGainDb: 0.0)
        engine.loadAndPlay(url: station.streamURL, loop: false, volume: gain)
    }

    private func acquireAudioLeaseIfNeeded() -> Bool {
        guard audioLease == nil else { return true }
        do {
            audioLease = try coordinator.acquire(.backgroundMusic)
            return true
        } catch {
            bgmLogger.notice("BGM audio lease unavailable: \(error.localizedDescription, privacy: .public)")
            if coordinator.isInNativeCall || coordinator.hasVoiceOrSpeechOwner {
                engine.pause()
                nowPlaying.end()
                state = .pausedForVoice
            } else {
                enterFailed()
            }
            return false
        }
    }

    private func applyCurrentVolumeToEngine() {
        let trimDb = currentOfficialTrack?.recommendedPlaybackGainDb ?? 0.0
        let gain = LAABGMVolumeMath.effectiveGain(userVolume: volume, trackGainDb: trimDb)
        engine.setVolume(gain)
    }

    private func handleEngineEvent(_ event: LAABGMPlaybackEvent) {
        switch event {
        case .playing:
            guard state == .loading || state == .playing else { return }
            let wasLoading = state == .loading
            state = .playing
            if let track = currentOfficialTrack {
                nowPlaying.update(metadata: LAABGMNowPlayingMetadata(track: track), isPlaying: true)
                startElapsedTicker(reset: wasLoading)
            } else if let station = currentStation {
                stopElapsedTicker(reset: true)
                nowPlaying.update(station: station, isPlaying: true)
            }
        case .ended:
            guard state == .loading || state == .playing else { return }
            guard currentOfficialTrack != nil else { return }
            if let nextTrack = pickNextOfficialTrack(manualSkip: false) {
                selectedOfficialTrackID = nextTrack.id
                attemptedOfficialIDs = []
                beginPlayingOfficialTrack(nextTrack, bridge: lastBridge)
            } else {
                stop()
            }
        case .failed:
            guard state == .loading || state == .playing else { return }
            if currentOfficialTrack != nil {
                if let fallback = LAABGMCatalog.randomOfficialTrack(
                    excluding: attemptedOfficialIDs,
                    from: officialTracks,
                    using: randomIndex
                ) {
                    bgmLogger.info("Official BGM track failed; trying fallback \(fallback.id, privacy: .public)")
                    beginPlayingOfficialTrack(fallback, bridge: lastBridge)
                } else {
                    bgmLogger.notice("Official BGM exhausted all candidate tracks for this action")
                    enterFailed()
                }
            } else if let fallback = pickStation(excluding: attemptedStationIDs) {
                bgmLogger.info("BGM station failed; trying fallback \(fallback.id, privacy: .public)")
                beginPlayingStation(fallback)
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
        cancelDownload()
        stopElapsedTicker(reset: false)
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
            if let track = self.currentOfficialTrack {
                self.attemptedOfficialIDs = []
                self.beginPlayingOfficialTrack(track, bridge: self.lastBridge)
                return
            }
            guard let station = self.currentStation ?? self.pickStation(excluding: []) else {
                self.enterFailed()
                return
            }
            self.attemptedStationIDs = []
            self.beginPlayingStation(station)
        }
    }

    private func enterFailed() {
        actionToken &+= 1
        cancelPendingResume()
        cancelDownload()
        stopElapsedTicker(reset: true)
        awaitingSystemInterruptionEnd = false
        attemptedStationIDs = []
        attemptedOfficialIDs = []
        engine.stop()
        nowPlaying.end()
        releaseAudioLease()
        currentStation = nil
        currentOfficialTrack = nil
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

    private func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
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
