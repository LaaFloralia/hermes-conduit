#if LAA_BUILD
import AVFoundation
import Foundation
import MediaPlayer

enum LAABGMPlaybackEvent: Equatable {
    case playing
    case failed
}

/// Playback engine seam behind `LAABGMPlayer` so tests run deterministically
/// without network requests or system media hardware.
@MainActor
protocol LAABGMPlaybackEngine: AnyObject {
    var onEvent: ((LAABGMPlaybackEvent) -> Void)? { get set }
    func loadAndPlay(url: URL)
    func pause()
    func stop()
}

/// Live-stream `AVPlayer` engine with bounded startup and stall watchdogs.
@MainActor
final class LAAAVPlayerBGMEngine: LAABGMPlaybackEngine {
    var onEvent: ((LAABGMPlaybackEvent) -> Void)?

    private let startupTimeout: Duration
    private let stallTimeout: Duration
    private var player: AVPlayer?
    private var statusObservation: NSKeyValueObservation?
    private var timeControlObservation: NSKeyValueObservation?
    private var notificationTokens: [NSObjectProtocol] = []
    private var watchdogTask: Task<Void, Never>?
    private var generation: UInt64 = 0

    init(
        startupTimeout: Duration = .seconds(15),
        stallTimeout: Duration = .seconds(12)
    ) {
        self.startupTimeout = startupTimeout
        self.stallTimeout = stallTimeout
    }

    func loadAndPlay(url: URL) {
        teardown()
        generation &+= 1
        let activeGeneration = generation

        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 4.0
        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.automaticallyWaitsToMinimizeStalling = true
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
        let failedToken = center.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification,
            object: item,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.emitFailure(for: activeGeneration)
            }
        }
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
        notificationTokens = [failedToken, stalledToken]

        armWatchdog(duration: startupTimeout, generation: activeGeneration)
        avPlayer.play()
    }

    func pause() {
        // For live internet radio, tear down the live HTTP item on pause so
        // we never hold stale buffers or bleed audio while voice owns the route.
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
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }
}

/// Remote control handlers answered while Lofi BGM owns Now Playing.
struct LAABGMRemoteCommands {
    var play: @MainActor () -> Bool
    var pause: @MainActor () -> Bool
    var togglePlayPause: @MainActor () -> Bool
    var stop: @MainActor () -> Bool
    var nextTrack: @MainActor () -> Bool
}

@MainActor
protocol LAABGMNowPlayingPresenting: AnyObject {
    func begin(station: LAABGMStation, isPlaying: Bool, commands: LAABGMRemoteCommands)
    func update(station: LAABGMStation, isPlaying: Bool)
    func end()
}

/// Lock screen, Control Center, and headphone controls for Lofi BGM.
/// Cleared synchronously before voice or Read Aloud acquires audio so
/// remote controls never collide across features.
@MainActor
final class SystemLAABGMNowPlaying: LAABGMNowPlayingPresenting {
    private var targets: [(MPRemoteCommand, Any)] = []
    private var hiddenCommands: [MPRemoteCommand] = []

    func begin(station: LAABGMStation, isPlaying: Bool, commands: LAABGMRemoteCommands) {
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
        applyInfo(station: station, isPlaying: isPlaying)
    }

    func update(station: LAABGMStation, isPlaying: Bool) {
        guard !targets.isEmpty else { return }
        applyInfo(station: station, isPlaying: isPlaying)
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

    private func applyInfo(station: LAABGMStation, isPlaying: Bool) {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: station.name,
            MPMediaItemPropertyArtist: station.broadcaster,
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
        ]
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
