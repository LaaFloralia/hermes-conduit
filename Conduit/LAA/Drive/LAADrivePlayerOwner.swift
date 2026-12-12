#if LAA_BUILD
import AVKit
import Combine
import SwiftUI

/// Owns the authenticated source while the screen or Picture in Picture uses it.
@MainActor
final class LAADrivePlayerOwner: NSObject, ObservableObject, @preconcurrency AVPlayerViewControllerDelegate {
    @Published private(set) var state: LAADrivePlaybackState = .loading
    let source: LAADrivePlayer
    let playback: LAADrivePlaybackCoordinator
    private let audio: LAADriveAudioLease
    private let autoPlay: Bool
    private var subscriptions: Set<AnyCancellable> = []
    private var visible = false
    private var pictureInPicture = false
    private(set) var isFullScreen = false
    private var invalidated = false
    var canRetry: Bool { !invalidated }
    private var accessTask: Task<Void, Never>?
    private var fullScreenExitCleanupTask: Task<Void, Never>?
    let fullScreenExitCleanupDelay: Duration
    private static var pictureInPictureOwners: [ObjectIdentifier: LAADrivePlayerOwner] = [:]
    private static var fullScreenOwners: [ObjectIdentifier: LAADrivePlayerOwner] = [:]

    init(item: LAADriveItem, account: LAADriveAccountID = .workspace, bridge: LAABridgeSession, studioPath: String?, autoPlay: Bool, localURL: URL? = nil, fullScreenExitCleanupDelay: Duration = .milliseconds(250)) {
        self.fullScreenExitCleanupDelay = fullScreenExitCleanupDelay
        let source = LAADrivePlayer(item: item, account: account, bridge: bridge, studioPath: studioPath, localURL: localURL)
        let audio = LAADriveAudioLease()
        let contentID = studioPath ?? (account == .workspace ? item.id : "\(account.rawValue):\(item.id)")
        let version = studioPath == nil ? item.version : "content-addressed"
        let identity = LAADrivePlaybackIdentity(pairingID: bridge.deviceID, contentID: contentID, version: version)
        let playback = LAADrivePlaybackCoordinator(
            player: source.player, identity: identity,
            startsBufferedPlayback: localURL == nil,
            openSource: { source.open() }, closeSource: { source.close() },
            resetForRetry: { source.resetForRetry() },
            acquireAudio: { try audio.acquire() }, releaseAudio: { audio.release() })
        self.source = source; self.audio = audio; self.playback = playback; self.autoPlay = autoPlay
        super.init()
        audio.onTakeover = { [weak playback] in playback?.pause() }
        playback.$state.sink { [weak self] state in self?.state = state }.store(in: &subscriptions)
        source.$error.compactMap { $0 }.sink { [weak playback] message in
            playback?.reportFailure(message)
        }.store(in: &subscriptions)
        if localURL != nil {
            let revision = bridge.revision
            bridge.$revision.dropFirst().sink { [weak self] current in
                if current != revision { self?.invalidate("Macとの接続が変わりました。このファイルを開き直してください。") }
            }.store(in: &subscriptions)
        }
        VoiceAudioSessionCoordinator.shared.$isInNativeCall.removeDuplicates().sink { [weak playback] active in
            if active { playback?.pause() }
        }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .sink { [weak playback] notification in
                guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      raw == AVAudioSession.InterruptionType.began.rawValue else { return }
                Task { @MainActor in playback?.pause() }
            }.store(in: &subscriptions)
    }

    func appear() {
        guard !invalidated else { return }
        visible = true
        fullScreenExitCleanupTask?.cancel()
        fullScreenExitCleanupTask = nil
        playback.start(autoPlay: autoPlay)
    }

    func disappear() {
        visible = false
        if !pictureInPicture && !isFullScreen { stop() }
    }

    /// A saved file can continue in PiP after its screen disappears. The
    /// access check must therefore live with the owner, not with the view.
    func monitorAccess(_ check: @escaping @MainActor () async throws -> Void) {
        accessTask?.cancel()
        accessTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(60))
                    try await check()
                } catch is CancellationError { return }
                catch {
                    if let failure = error as? LAADriveOfflineError,
                       failure == .forbidden || failure == .notFound || failure == .accessChanged || failure == .permissionUnknown {
                        self?.invalidate("この保存済みファイルはもう開けません。")
                        return
                    }
                }
            }
        }
    }

    func invalidate(_ message: String) {
        invalidated = true
        isFullScreen = false
        Self.fullScreenOwners.removeValue(forKey: ObjectIdentifier(self))
        playback.reportFailure(message)
        stop()
    }

    private func stop() {
        fullScreenExitCleanupTask?.cancel()
        fullScreenExitCleanupTask = nil
        accessTask?.cancel()
        accessTask = nil
        playback.stop()
    }

    func beginFullScreenPresentation() {
        guard !invalidated else { return }
        fullScreenExitCleanupTask?.cancel()
        fullScreenExitCleanupTask = nil
        isFullScreen = true
        Self.fullScreenOwners[ObjectIdentifier(self)] = self
    }

    func completeFullScreenPresentation(cancelled: Bool) {
        guard cancelled else { return }
        isFullScreen = false
        Self.fullScreenOwners.removeValue(forKey: ObjectIdentifier(self))
        if !visible && !pictureInPicture { stop() }
    }

    func completeFullScreenDismissal(cancelled: Bool) {
        guard !cancelled else { return }
        isFullScreen = false
        Self.fullScreenOwners.removeValue(forKey: ObjectIdentifier(self))
        // On iOS, the fullscreen dismissal transition coordinator can fire its
        // completion block one or two run-loop turns before SwiftUI delivers
        // `.onAppear` to the inline player view. Defer teardown briefly so a
        // normal return to inline keeps playback alive seamlessly, while a real
        // dismissal still stops cleanly.
        guard !visible && !pictureInPicture else { return }
        fullScreenExitCleanupTask?.cancel()
        let delay = fullScreenExitCleanupDelay
        fullScreenExitCleanupTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, !Task.isCancelled, !self.visible, !self.isFullScreen, !self.pictureInPicture else { return }
            self.stop()
        }
    }

    private nonisolated static func deliverOnMainActor(_ work: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            Task { @MainActor in work() }
        }
    }

    func playerViewController(
        _ playerViewController: AVPlayerViewController,
        willBeginFullScreenPresentationWithAnimationCoordinator coordinator: any UIViewControllerTransitionCoordinator
    ) {
        beginFullScreenPresentation()
        // Read `context.isCancelled` synchronously inside the transition completion
        // callback. AVKit tears down its fullscreen transition context as soon as
        // this callback returns; capturing `context` into an async `Task` causes
        // SIGSEGV (`objc_msgSend` on a dangling context) on iOS and Mac Catalyst.
        coordinator.animate(alongsideTransition: nil) { [weak self] context in
            let cancelled = context.isCancelled
            Self.deliverOnMainActor {
                self?.completeFullScreenPresentation(cancelled: cancelled)
            }
        }
    }

    func playerViewController(
        _ playerViewController: AVPlayerViewController,
        willEndFullScreenPresentationWithAnimationCoordinator coordinator: any UIViewControllerTransitionCoordinator
    ) {
        coordinator.animate(alongsideTransition: nil) { [weak self] context in
            let cancelled = context.isCancelled
            Self.deliverOnMainActor {
                self?.completeFullScreenDismissal(cancelled: cancelled)
            }
        }
    }

    func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
        pictureInPicture = true
        Self.pictureInPictureOwners[ObjectIdentifier(self)] = self
    }

    func playerViewController(_ playerViewController: AVPlayerViewController,
                              failedToStartPictureInPictureWithError error: Error) {
        finishPictureInPicture()
    }

    func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
        finishPictureInPicture()
    }

    func playerViewController(_ playerViewController: AVPlayerViewController,
                              restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        completionHandler(visible || isFullScreen)
    }

    private func finishPictureInPicture() {
        pictureInPicture = false
        if !visible && !isFullScreen { stop() }
        Self.pictureInPictureOwners.removeValue(forKey: ObjectIdentifier(self))
    }
}

/// The existing session coordinator remains the only authority for audio.
@MainActor
private final class LAADriveAudioLease {
    var onTakeover: (() -> Void)?
    private var lease: VoiceAudioLease?

    func acquire() throws {
        guard lease == nil else { return }
        let coordinator = VoiceAudioSessionCoordinator.shared
        guard !coordinator.isInNativeCall, !coordinator.hasOwnersOtherThanWakeListening else {
            throw LAABridgeError.unavailable
        }
        lease = try coordinator.acquire(.standalonePlayback) { [weak self] in self?.onTakeover?() }
    }

    func release() {
        guard let lease else { return }
        self.lease = nil
        VoiceAudioSessionCoordinator.shared.release(lease)
    }
}
#endif
