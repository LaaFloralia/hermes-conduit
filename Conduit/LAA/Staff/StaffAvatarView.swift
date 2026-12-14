#if LAA_BUILD
import AVFoundation
import ImageIO
import LAAKit
import SwiftUI
import UIKit

/// BUS-332: the muted avatar video must not take the audio session away from
/// the music another app is playing.
///
/// An `AVPlayer` connected to system audio activates the shared session as
/// soon as it plays (AVFoundation's `AVPlayerAudioSessionParticipation`), and
/// the app's category is the non-mixable default. On iOS 27+ the player
/// disconnects from system audio before starting. On Mac Catalyst the
/// disconnect API is unavailable, so playback runs only through the runtime
/// zero-audio-track verified-silent path (muted) gated by
/// `catalystPlaysVerifiedSilent`. iOS below 27 always stays on the still.
struct StaffAvatarIdleAudioPolicy: Equatable {
    /// Gate for Mac Catalyst verified-silent playback. Set to `false` if Mac
    /// load measurement exceeds budget so Catalyst pins cleanly to the still.
    static let catalystPlaysVerifiedSilent: Bool = true

    /// The avatar's existing visible / active / Reduce Motion / scrolling
    /// decision (`StaffAvatarPlaybackPolicy.shouldPlay`).
    var shouldPlay: Bool
    /// The player can be disconnected from system audio (iOS 27+, and not on
    /// Mac Catalyst, where the API is unavailable).
    var canDisconnectFromSystemAudio: Bool
    /// Mac Catalyst verified-silent path: allowed only after a runtime
    /// zero-audio-track check on a muted player.
    var allowsVerifiedSilentPlayback: Bool = false

    /// Playback needs either a system-audio disconnect (iOS 27+) or the
    /// verified-silent path (Mac Catalyst when enabled).
    var startsVideo: Bool {
        shouldPlay && (canDisconnectFromSystemAudio || allowsVerifiedSilentPlayback)
    }

    /// True when playback must verify zero audio tracks at runtime before
    /// calling `play()`.
    var requiresSilentVerification: Bool {
        startsVideo && !canDisconnectFromSystemAudio
    }

    /// The device's own capability. `shouldPlay` stays the caller's decision
    /// so a test can check both branches without a device.
    static func current(shouldPlay: Bool, allowsVerifiedSilent: Bool = catalystPlaysVerifiedSilent) -> Self {
#if targetEnvironment(macCatalyst)
        return Self(
            shouldPlay: shouldPlay,
            canDisconnectFromSystemAudio: false,
            allowsVerifiedSilentPlayback: allowsVerifiedSilent
        )
#else
        let canDisconnect: Bool
        if #available(iOS 27.0, *) {
            canDisconnect = true
        } else {
            canDisconnect = false
        }
        return Self(
            shouldPlay: shouldPlay,
            canDisconnectFromSystemAudio: canDisconnect,
            allowsVerifiedSilentPlayback: false
        )
#endif
    }
}

/// Reusable crossfading mascot renderer driven by `LAAStaffMotionMachine`.
/// Continuously loops the thinking clip at rate 1.0 across all motion states,
/// applies per-staff art compensation to the video layers only, crossfades
/// smoothly on profile changes, preserves `StaffAvatarIdleAudioPolicy` (BUS-332),
/// and freezes frame 1 cleanly under Reduce Motion / Low Power / offscreen /
/// scrolling / compact surfaces.
@MainActor
struct LAAStaffThinkingView: View {
    let profile: String
    let name: String
    var fallbackURL: URL? = nil
    var size: CGFloat = 40
    var scrolling = false
    var state: LAAStaffMotionState = .idle
    var surface: LAAStaffSurface = .chat
    var allowsSilentAtelierClips = false
    var crossfadeDuration: TimeInterval = LAAStaffMotionMachine.defaultCrossfadeDuration

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.laaTabActive) private var tabActive
    @ObservedObject private var appActivity = LAAAppActivity.shared
    @State private var visible = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    @State private var assets = StaffAssets()
    @State private var stillImage: UIImage?
    @State private var loadedProfile: String?

    @StateObject private var primaryLoop = StaffAvatarLoop()
    @StateObject private var secondaryLoop = StaffAvatarLoop()
    @State private var activeSlot = 0
    @State private var slotURLs: [URL?] = [nil, nil]
    @State private var slotReady: [Bool] = [false, false]
    @State private var slotCompensation: [LAAStaffArtCompensation] = [.identity, .identity]
    @State private var retireTask: Task<Void, Never>?

    static func isPlaybackActive(
        scenePhase: ScenePhase,
        visibleActive: Bool,
        tabActive: Bool = true
    ) -> Bool {
        scenePhase == .active && visibleActive && tabActive
    }

    private var decision: LAAStaffMotionDecision {
        LAAStaffMotionMachine.resolve(
            state: state,
            surface: surface,
            size: size,
            visible: visible,
            active: Self.isPlaybackActive(
                scenePhase: scenePhase,
                visibleActive: appActivity.isVisibleActive,
                tabActive: tabActive
            ),
            reduceMotion: reduceMotion,
            lowPower: lowPower,
            scrolling: scrolling,
            assets: assets,
            requestedCrossfade: crossfadeDuration
        )
    }

    private var anyVideoReady: Bool {
        (slotURLs[0] != nil && slotReady[0]) || (slotURLs[1] != nil && slotReady[1])
    }

    private var showStill: Bool {
        !(decision.shouldPlayVideo && assets.avatar != nil && anyVideoReady)
    }

    var body: some View {
        ZStack {
            still
                .opacity(showStill ? 1 : 0)
            if let player0 = primaryLoop.player, shouldRenderSlot(0) {
                StaffVideoLayer(player: player0) { onSlotReady(0, ready: $0) }
                    .scaleEffect(CGFloat(slotCompensation[0].scale), anchor: .center)
                    .offset(
                        x: CGFloat(slotCompensation[0].offsetX) * size,
                        y: CGFloat(slotCompensation[0].offsetY) * size
                    )
                    .opacity(slotOpacity(0))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .onDisappear { slotReady[0] = false }
            }
            if let player1 = secondaryLoop.player, shouldRenderSlot(1) {
                StaffVideoLayer(player: player1) { onSlotReady(1, ready: $0) }
                    .scaleEffect(CGFloat(slotCompensation[1].scale), anchor: .center)
                    .offset(
                        x: CGFloat(slotCompensation[1].offsetX) * size,
                        y: CGFloat(slotCompensation[1].offsetY) * size
                    )
                    .opacity(slotOpacity(1))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .onDisappear { slotReady[1] = false }
            }
        }
        .animation(decision.crossfadeDuration > 0 ? .easeInOut(duration: decision.crossfadeDuration) : nil, value: activeSlot)
        .animation(decision.crossfadeDuration > 0 ? .easeInOut(duration: decision.crossfadeDuration) : nil, value: showStill)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: profile) {
            let result = await LAAStaffStillCache.load(profile: profile)
            guard !Task.isCancelled else { return }
            assets = result.assets
            stillImage = result.image
            loadedProfile = profile
            syncPlayback()
        }
        .onAppear { visible = true; syncPlayback() }
        .onDisappear { visible = false; stopAll() }
        .onChange(of: decision) { _, _ in syncPlayback() }
        .onChange(of: profile) { _, nextProfile in
            if LAAStaff(profile: nextProfile) == nil {
                stopAll()
            }
            if let hit = LAAStaffStillCache.cached(profile: nextProfile) {
                assets = hit.assets
                stillImage = hit.image
                loadedProfile = nextProfile
                syncPlayback()
            } else {
                assets = StaffAssets()
                stillImage = nil
                loadedProfile = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }

    private func shouldRenderSlot(_ idx: Int) -> Bool {
        slotURLs[idx] != nil && (decision.shouldPlayVideo || slotReady[idx])
    }

    private func slotOpacity(_ idx: Int) -> Double {
        guard !showStill else { return 0 }
        return (activeSlot == idx && slotReady[idx]) ? 1 : 0
    }

    @ViewBuilder private var still: some View {
        if assets.avatar != nil, let image = stillImage {
            Image(uiImage: image).resizable().scaledToFill()
        } else if assets.defaultMark != nil, let image = stillImage {
            Image(uiImage: image).renderingMode(.template).resizable().scaledToFit()
                .foregroundStyle(LAAColors.teal)
                .padding(size * 0.20)
                .background(LAAColors.surface)
                .clipShape(Circle())
        } else if let staff = LAAStaff(profile: profile) {
            if loadedProfile == profile {
                Circle()
                    .fill(LAAColors.surface)
                    .overlay(Circle().strokeBorder(LAAColor.separator, lineWidth: 1))
                    .overlay(
                        Text(verbatim: String(staff.name.prefix(1)))
                            .font(.system(size: max(11, size * 0.42), weight: .semibold))
                            .foregroundStyle(LAAColors.teal)
                    )
            } else {
                Color.clear
            }
        } else {
            ProfileAvatarView(profile: profile, displayName: name, url: fallbackURL, size: size)
        }
    }

    private func loopForSlot(_ idx: Int) -> StaffAvatarLoop {
        idx == 0 ? primaryLoop : secondaryLoop
    }

    private func onSlotReady(_ idx: Int, ready: Bool) {
        guard slotReady[idx] != ready else { return }
        slotReady[idx] = ready
        guard ready, decision.shouldPlayVideo, let targetURL = decision.url(in: assets), slotURLs[idx] == targetURL else {
            return
        }
        if activeSlot != idx {
            let previous = activeSlot
            activeSlot = idx
            retireSlotAfterCrossfade(previous, delay: decision.crossfadeDuration + 0.04)
        }
    }

    private func retireSlotAfterCrossfade(_ idx: Int, delay: TimeInterval) {
        retireTask?.cancel()
        guard slotURLs[idx] != nil else { return }
        retireTask = Task { @MainActor in
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }
            guard !Task.isCancelled, activeSlot != idx else { return }
            loopForSlot(idx).stop()
            slotURLs[idx] = nil
            slotReady[idx] = false
            slotCompensation[idx] = .identity
        }
    }

    private func stopAll() {
        retireTask?.cancel()
        retireTask = nil
        primaryLoop.stop()
        secondaryLoop.stop()
        slotURLs = [nil, nil]
        slotReady = [false, false]
        slotCompensation = [.identity, .identity]
        activeSlot = 0
    }

    private func syncPlayback() {
        let current = decision
        let audio = StaffAvatarIdleAudioPolicy.current(shouldPlay: current.shouldPlayVideo)
        let mayTrySilentAtelier = allowsSilentAtelierClips && profile == "laa-design" && current.shouldPlayVideo
        let mayStartVideo = audio.startsVideo || mayTrySilentAtelier
        let needsSilentCheck = audio.requiresSilentVerification || (!audio.startsVideo && mayTrySilentAtelier)
        guard mayStartVideo, assets.avatar != nil, let targetURL = current.url(in: assets) else {
            // Stop immediately if instant (Reduce Motion / Low Power / disappear / off-tab / unfocused-occluded),
            // else fade cleanly to frame 1 still.
            if current.crossfadeDuration <= 0 || !anyVideoReady || !appActivity.isVisibleActive || !tabActive {
                stopAll()
            } else {
                let fade = current.crossfadeDuration + 0.04
                retireTask?.cancel()
                retireTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(fade))
                    guard !Task.isCancelled, !decision.shouldPlayVideo else { return }
                    stopAll()
                }
            }
            return
        }

        let compensation = LAAStaffArtMetrics.compensation(
            forProfile: profile,
            isThinkingClip: current.clip.isThinkingClip
        )

        if slotURLs[activeSlot] == targetURL {
            retireTask?.cancel()
            slotCompensation[activeSlot] = compensation
            let activeLoop = loopForSlot(activeSlot)
            if activeLoop.currentRate != current.playbackRate {
                activeLoop.setRate(current.playbackRate)
            }
            activeLoop.play(targetURL, verifySilent: needsSilentCheck)
            return
        }

        // Start incoming URL on standby slot while keeping outgoing slot visible until ready.
        let hasActiveReady = slotURLs[activeSlot] != nil && slotReady[activeSlot]
        let targetSlot = hasActiveReady ? (1 - activeSlot) : activeSlot
        slotURLs[targetSlot] = targetURL
        slotReady[targetSlot] = false
        slotCompensation[targetSlot] = compensation
        let targetLoop = loopForSlot(targetSlot)
        targetLoop.setRate(current.playbackRate)
        targetLoop.play(targetURL, verifySilent: needsSilentCheck)
        if !hasActiveReady {
            activeSlot = targetSlot
        }
    }
}

struct LAADotsAvatar: View {
    let size: CGFloat

    var body: some View {
        Image(systemName: "ellipsis.message.fill")
            .resizable().scaledToFit()
            .foregroundStyle(LAAColor.link)
            .padding(size / 8)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Each visible avatar owns its own muted looper; the idle audio policy above
/// keeps it from taking another app's audio. The still shows until the video's
/// first frame is on screen, and is also the Reduce Motion fallback.
struct StaffAvatarView: View {
    let profile: String
    let name: String
    var fallbackURL: URL? = nil
    var size: CGFloat = 40
    var scrolling = false
    var activity: StaffAvatarActivity = .resting
    var motionState: LAAStaffMotionState? = nil
    var surface: LAAStaffSurface = .chat
    var allowsSilentAtelierClips = false

    var body: some View {
        LAAStaffThinkingView(
            profile: profile,
            name: name,
            fallbackURL: fallbackURL,
            size: size,
            scrolling: scrolling,
            state: motionState ?? activity.motionState,
            surface: surface,
            allowsSilentAtelierClips: allowsSilentAtelierClips
        )
    }
}

@MainActor
final class StaffAvatarLoop: ObservableObject {
    @Published private(set) var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var currentURL: URL?
    /// The player has left system audio (or never had to): only then may the
    /// video play. A start that arrives before this must not call play().
    private var readyToPlay = false
    /// Bumped by every start and stop: a disconnect that completes after the
    /// avatar moved on must not start playback.
    private var generation = 0
    private var rate: Float = 1
    var currentRate: Float { rate }

    private let makePlayer: () -> AVQueuePlayer
    private let makeLooper: (AVQueuePlayer, URL) -> AVPlayerLooper?
    private let disconnect: @MainActor (AVQueuePlayer) async -> Void
    private let isSilentAsset: @Sendable (URL) async -> Bool

    /// The seams are injectable so a test can hold the disconnect or silent
    /// verification open and check that nothing plays before it completes.
    init(
        makePlayer: @escaping () -> AVQueuePlayer = { AVQueuePlayer() },
        makeLooper: @escaping (AVQueuePlayer, URL) -> AVPlayerLooper? = { player, url in
            AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        },
        disconnect: @escaping @MainActor (AVQueuePlayer) async -> Void = StaffAvatarLoop.disconnectFromSystemAudio,
        isSilentAsset: @escaping @Sendable (URL) async -> Bool = StaffAvatarLoop.hasNoAudioTracks
    ) {
        self.makePlayer = makePlayer
        self.makeLooper = makeLooper
        self.disconnect = disconnect
        self.isSilentAsset = isSilentAsset
    }

    /// Starts or resumes the muted loop. A connected player activates the
    /// audio session as soon as it plays, so every start either leaves system
    /// audio (iOS 27+) or verifies at runtime that the asset carries zero audio
    /// tracks (Mac Catalyst verified-silent path) before calling `play()`.
    func play(_ url: URL, verifySilent: Bool = false) {
        if currentURL == url, let player {
            // The avatar may start again before the disconnect/check completes
            // (onAppear, scenePhase, scrolling): that start must not play the
            // still-connected player. The completion below starts playback.
            if readyToPlay { player.play() }
            return
        }
        stop()
        generation &+= 1
        let generation = generation
        let player = makePlayer()
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.defaultRate = rate
        looper = makeLooper(player, url)
        currentURL = url
        self.player = player
        let isSilentAsset = self.isSilentAsset
        Task { @MainActor [weak self] in
            if verifySilent {
                let silent = await isSilentAsset(url)
                guard let self, self.generation == generation else { return }
                guard silent else {
                    self.stop()
                    return
                }
                self.readyToPlay = true
                self.player?.play()
            } else {
                await self?.disconnect(player)
                guard let self, self.generation == generation else { return }
                self.readyToPlay = true
                self.player?.play()
            }
        }
    }

    static func hasNoAudioTracks(_ url: URL) async -> Bool {
        guard let tracks = try? await AVURLAsset(url: url).loadTracks(withMediaType: .audio) else {
            return false
        }
        return tracks.isEmpty
    }

    /// Setting `rate` starts a player, so a start still waiting for the
    /// disconnect only records the speed; its `play()` picks it up.
    func setRate(_ rate: Float) {
        self.rate = rate
        guard let player else { return }
        player.defaultRate = rate
        if readyToPlay, player.timeControlStatus != .paused { player.rate = rate }
    }

    func stop() {
        generation &+= 1
        readyToPlay = false
        player?.pause()
        looper?.disableLooping()
        player?.removeAllItems()
        looper = nil
        player = nil
        currentURL = nil
    }

    /// iOS 27 and later can leave the audio session alone; elsewhere this
    /// completes at once (the idle policy only asks for the disconnect there).
    @MainActor
    static func disconnectFromSystemAudio(_ player: AVQueuePlayer) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
#if !targetEnvironment(macCatalyst)
            if #available(iOS 27.0, *) {
                // Called on an arbitrary queue; resuming the continuation from
                // there is allowed.
                player.setDisconnectedFromSystemAudio(true) { continuation.resume() }
                return
            }
#endif
            continuation.resume()
        }
    }
}

private struct StaffVideoLayer: UIViewRepresentable {
    let player: AVQueuePlayer
    let onReadyForDisplay: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        view.isOpaque = false
        view.backgroundColor = .clear
        view.layerPlayer.videoGravity = .resizeAspectFill
        view.layerPlayer.player = player
        let coordinator = context.coordinator
        coordinator.onReadyForDisplay = onReadyForDisplay
        coordinator.observation = view.layerPlayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { layer, _ in
            let ready = layer.isReadyForDisplay
            DispatchQueue.main.async { coordinator.onReadyForDisplay?(ready) }
        }
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {
        context.coordinator.onReadyForDisplay = onReadyForDisplay
        view.layerPlayer.player = player
    }

    final class Coordinator {
        var observation: NSKeyValueObservation?
        var onReadyForDisplay: ((Bool) -> Void)?
    }

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var layerPlayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}
#endif

#if LAA_BUILD
@MainActor
private enum LAAStaffStillCache {
    struct Loaded {
        let assets: StaffAssets
        let image: UIImage?
    }
    static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 24
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()
    private static var assetsByProfile: [String: StaffAssets] = [:]

    static func cached(profile: String) -> Loaded? {
        let key = profile.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let assets = assetsByProfile[key], let image = cache.object(forKey: key as NSString) else {
            return nil
        }
        return Loaded(assets: assets, image: image)
    }

    static func load(profile: String) async -> Loaded {
        let key = profile.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let assets = assetsByProfile[key], let image = cache.object(forKey: key as NSString) {
            return Loaded(assets: assets, image: image)
        }
        let found = assetsByProfile[key]
        let result = await Task.detached(priority: .userInitiated) {
            let assets = found ?? StaffAssetResolver.bundled.resolve(profile: key)
            guard let url = assets.avatar ?? assets.defaultMark,
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 256,
                    kCGImageSourceCreateThumbnailWithTransform: true
                  ] as CFDictionary) else { return Loaded(assets: assets, image: nil) }
            return Loaded(assets: assets, image: UIImage(cgImage: cg))
        }.value
        if assetsByProfile.count >= 24 { assetsByProfile.removeAll(keepingCapacity: true) }
        assetsByProfile[key] = result.assets
        if let image = result.image {
            cache.setObject(image, forKey: key as NSString, cost: (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0))
        }
        return result
    }
}
#endif

#if LAA_BUILD
/// A staff member's mascot as a small still for list rows (task assignees):
/// the shared still cache only, no player, so a long list stays light.
struct LAAStaffStill: View {
    let staff: LAAStaff
    var size: CGFloat = 18
    @State private var image: UIImage?
    @State private var loaded = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().interpolation(.high).scaledToFit()
            } else if loaded {
                Circle()
                    .fill(LAAColor.subtleSurface)
                    .overlay(
                        Text(verbatim: String(staff.name.prefix(1)))
                            .font(.system(size: max(8, size * 0.5), weight: .semibold))
                            .foregroundStyle(LAAColors.teal)
                    )
            } else {
                Circle().fill(LAAColor.subtleSurface)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: staff) {
            loaded = false
            image = await LAAStaffStillCache.load(profile: "laa-\(staff.rawValue)").image
            loaded = true
        }
    }
}
#endif
