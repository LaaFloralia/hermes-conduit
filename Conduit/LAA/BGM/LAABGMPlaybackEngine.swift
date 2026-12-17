#if LAA_BUILD
import AVFoundation
import Foundation
import MediaPlayer

enum LAABGMPlaybackEvent: Equatable {
    case playing
    case ended
    case failed
}

/// Playback engine seam behind `LAABGMPlayer` so tests run deterministically
/// without network requests or system media hardware.
@MainActor
protocol LAABGMPlaybackEngine: AnyObject {
    var onEvent: ((LAABGMPlaybackEvent) -> Void)? { get set }
    func loadAndPlay(url: URL)
    func loadAndPlay(url: URL, loop: Bool, volume: Float)
    func setVolume(_ volume: Float)
    func pause()
    func stop()
}

extension LAABGMPlaybackEngine {
    func loadAndPlay(url: URL, loop: Bool, volume: Float) {
        setVolume(volume)
        loadAndPlay(url: url)
    }

    func setVolume(_ volume: Float) {}
}

/// `AVPlayer` / `AVQueuePlayer` + `AVPlayerLooper` engine for both local cached
/// Work BGM tracks (with gapless looping & volume trim) and live HTTPS radio streams.
@MainActor
final class LAAAVPlayerBGMEngine: LAABGMPlaybackEngine {
    var onEvent: ((LAABGMPlaybackEvent) -> Void)?

    private let startupTimeout: Duration
    private let stallTimeout: Duration
    private var player: AVPlayer?
    private var playerLooper: AVPlayerLooper?
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var notificationTokens: [NSObjectProtocol] = []
    private var watchdogTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var currentVolume: Float = 1.0

    init(
        startupTimeout: Duration = .seconds(15),
        stallTimeout: Duration = .seconds(12)
    ) {
        self.startupTimeout = startupTimeout
        self.stallTimeout = stallTimeout
    }

    deinit {
        watchdogTask?.cancel()
        statusObservation?.invalidate()
        timeControlObservation?.invalidate()
        let center = NotificationCenter.default
        for token in notificationTokens {
            center.removeObserver(token)
        }
        playerLooper?.disableLooping()
        player?.pause()
    }

    func loadAndPlay(url: URL) {
        loadAndPlay(url: url, loop: false, volume: currentVolume)
    }

    func loadAndPlay(url: URL, loop: Bool, volume: Float) {
        teardown()
        generation &+= 1
        let activeGeneration = generation
        currentVolume = min(max(volume.isFinite ? volume : 1.0, 0.0), 1.0)

        let item = AVPlayerItem(url: url)
        let isLocalFile = url.isFileURL
        let avPlayer: AVPlayer
        if isLocalFile, loop {
            let queuePlayer = AVQueuePlayer()
            queuePlayer.automaticallyWaitsToMinimizeStalling = false
            queuePlayer.volume = currentVolume
            playerLooper = AVPlayerLooper(player: queuePlayer, templateItem: item)
            avPlayer = queuePlayer
        } else {
            if !isLocalFile {
                item.preferredForwardBufferDuration = 4.0
            }
            let singlePlayer = AVPlayer(playerItem: item)
            singlePlayer.automaticallyWaitsToMinimizeStalling = !isLocalFile
            singlePlayer.volume = currentVolume
            avPlayer = singlePlayer
        }
        self.player = avPlayer

        statusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
            let status = observed.status
            Task { @MainActor [weak self] in
                guard let self, self.generation == activeGeneration else { return }
                if status == .failed {
                    self.emitFailure(for: activeGeneration)
                }
            }
        }

        timeControlObservation = avPlayer.observe(\.timeControlStatus, options: [.new]) { [weak self] observed, _ in
            let control = observed.timeControlStatus
            Task { @MainActor [weak self] in
                guard let self, self.generation == activeGeneration else { return }
                if control == .playing {
                    self.watchdogTask?.cancel()
                    self.watchdogTask = nil
                    self.onEvent?(.playing)
                }
            }
        }

        let center = NotificationCenter.default
        var tokens: [NSObjectProtocol] = []
        let failedToken = center.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification,
            object: isLocalFile && loop ? nil : item,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.emitFailure(for: activeGeneration)
            }
        }
        tokens.append(failedToken)

        if !isLocalFile {
            let stalledToken = center.addObserver(
                forName: AVPlayerItem.playbackStalledNotification,
                object: item,
                queue: nil
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == activeGeneration else { return }
                    self.armWatchdog(duration: self.stallTimeout, generation: activeGeneration)
                }
            }
            tokens.append(stalledToken)
        } else if !loop {
            let endedToken = center.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification,
                object: item,
                queue: nil
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.generation == activeGeneration else { return }
                    self.watchdogTask?.cancel()
                    self.watchdogTask = nil
                    self.onEvent?(.ended)
                }
            }
            tokens.append(endedToken)
        }

        notificationTokens = tokens
        armWatchdog(duration: isLocalFile ? .seconds(8) : startupTimeout, generation: activeGeneration)
        avPlayer.play()
    }

    func setVolume(_ volume: Float) {
        let clamped = min(max(volume.isFinite ? volume : 1.0, 0.0), 1.0)
        currentVolume = clamped
        player?.volume = clamped
    }

    func pause() {
        // Tear down the active item on pause so we never hold stale buffers
        // or bleed audio while voice/calls own the route.
        teardown()
    }

    func stop() {
        teardown()
    }

    private func armWatchdog(duration: Duration, generation activeGeneration: UInt64) {
        watchdogTask?.cancel()
        watchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: duration)
            guard let self, !Task.isCancelled, self.generation == activeGeneration else { return }
            if self.player?.timeControlStatus != .playing {
                self.emitFailure(for: activeGeneration)
            }
        }
    }

    private func emitFailure(for activeGeneration: UInt64) {
        guard generation == activeGeneration else { return }
        teardown()
        onEvent?(.failed)
    }

    private func teardown() {
        generation &+= 1
        watchdogTask?.cancel()
        watchdogTask = nil
        statusObservation?.invalidate()
        statusObservation = nil
        timeControlObservation?.invalidate()
        timeControlObservation = nil
        let center = NotificationCenter.default
        for token in notificationTokens {
            center.removeObserver(token)
        }
        notificationTokens.removeAll()
        playerLooper?.disableLooping()
        playerLooper = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }
}

/// Remote control handlers answered while Work BGM owns Now Playing.
struct LAABGMRemoteCommands {
    var play: @MainActor () -> Bool
    var pause: @MainActor () -> Bool
    var togglePlayPause: @MainActor () -> Bool
    var stop: @MainActor () -> Bool
    var nextTrack: @MainActor () -> Bool
}

/// Unified metadata presented to Lock Screen / Control Center Now Playing.
struct LAABGMNowPlayingMetadata: Equatable, Sendable {
    let id: String
    let title: String
    let artist: String
    let isLiveStream: Bool
    let duration: Double?

    init(station: LAABGMStation) {
        self.id = station.id
        self.title = station.name
        self.artist = station.broadcaster
        self.isLiveStream = true
        self.duration = nil
    }

    init(track: LAABGMOfficialTrack) {
        self.id = track.id
        self.title = track.title
        self.artist = track.nowPlayingArtist
        self.isLiveStream = false
        self.duration = track.durationSec
    }
}

@MainActor
protocol LAABGMNowPlayingPresenting: AnyObject {
    func begin(station: LAABGMStation, isPlaying: Bool, commands: LAABGMRemoteCommands)
    func update(station: LAABGMStation, isPlaying: Bool)
    func begin(metadata: LAABGMNowPlayingMetadata, isPlaying: Bool, commands: LAABGMRemoteCommands)
    func update(metadata: LAABGMNowPlayingMetadata, isPlaying: Bool)
    func end()
}

extension LAABGMNowPlayingPresenting {
    func begin(metadata: LAABGMNowPlayingMetadata, isPlaying: Bool, commands: LAABGMRemoteCommands) {
        let synthetic = LAABGMStation(
            id: metadata.id,
            name: metadata.title,
            broadcaster: metadata.artist,
            streamURL: URL(string: "https://laa.local/\(metadata.id)")!
        )
        begin(station: synthetic, isPlaying: isPlaying, commands: commands)
    }

    func update(metadata: LAABGMNowPlayingMetadata, isPlaying: Bool) {
        let synthetic = LAABGMStation(
            id: metadata.id,
            name: metadata.title,
            broadcaster: metadata.artist,
            streamURL: URL(string: "https://laa.local/\(metadata.id)")!
        )
        update(station: synthetic, isPlaying: isPlaying)
    }
}

/// Lock screen, Control Center, and headphone controls for Work BGM.
/// Cleared synchronously before voice or Read Aloud acquires audio so
/// remote controls never collide across features.
@MainActor
final class SystemLAABGMNowPlaying: LAABGMNowPlayingPresenting {
    private var targets: [(MPRemoteCommand, Any)] = []
    private var hiddenCommands: [MPRemoteCommand] = []

    func begin(station: LAABGMStation, isPlaying: Bool, commands: LAABGMRemoteCommands) {
        begin(metadata: LAABGMNowPlayingMetadata(station: station), isPlaying: isPlaying, commands: commands)
    }

    func update(station: LAABGMStation, isPlaying: Bool) {
        update(metadata: LAABGMNowPlayingMetadata(station: station), isPlaying: isPlaying)
    }

    func begin(metadata: LAABGMNowPlayingMetadata, isPlaying: Bool, commands: LAABGMRemoteCommands) {
        end()
        let center = MPRemoteCommandCenter.shared()
        register(center.playCommand) { commands.play() }
        register(center.pauseCommand) { commands.pause() }
        register(center.togglePlayPauseCommand) { commands.togglePlayPause() }
        register(center.stopCommand) { commands.stop() }
        register(center.nextTrackCommand) { commands.nextTrack() }

        hiddenCommands = Self.unsupportedCommands(center).filter(\.isEnabled)
        for command in hiddenCommands {
            command.isEnabled = false
        }
        applyInfo(metadata: metadata, isPlaying: isPlaying)
    }

    func update(metadata: LAABGMNowPlayingMetadata, isPlaying: Bool) {
        guard !targets.isEmpty else { return }
        applyInfo(metadata: metadata, isPlaying: isPlaying)
    }

    func end() {
        guard !targets.isEmpty else { return }
        for (command, target) in targets {
            command.removeTarget(target)
            command.isEnabled = false
        }
        targets.removeAll()
        for command in hiddenCommands {
            command.isEnabled = true
        }
        hiddenCommands.removeAll()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func applyInfo(metadata: LAABGMNowPlayingMetadata, isPlaying: Bool) {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: metadata.title,
            MPMediaItemPropertyArtist: metadata.artist,
            MPNowPlayingInfoPropertyIsLiveStream: metadata.isLiveStream,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
        if let duration = metadata.duration, duration > 0, !metadata.isLiveStream {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private static func unsupportedCommands(_ center: MPRemoteCommandCenter) -> [MPRemoteCommand] {
        [
            center.previousTrackCommand,
            center.skipForwardCommand,
            center.skipBackwardCommand,
            center.seekForwardCommand,
            center.seekBackwardCommand,
            center.changePlaybackPositionCommand,
            center.changePlaybackRateCommand,
        ]
    }

    private func register(_ command: MPRemoteCommand, _ action: @escaping @MainActor () -> Bool) {
        command.isEnabled = true
        let target = command.addTarget { _ in
            guard Thread.isMainThread else {
                Task { @MainActor in _ = action() }
                return .success
            }
            return MainActor.assumeIsolated { action() } ? .success : .commandFailed
        }
        targets.append((command, target))
    }
}
#endif
