#if LAA_BUILD
import LAAKit
import SwiftUI

/// The motion machine loops even .idle/.done. Work deliberately takes its
/// still/crossfade path between turns; Chat keeps its resting loop.
struct LAAHeaderMotion {
    let paused: Bool
    let allowsClip: Bool
    let leans: Bool

    init(_ motion: LAAStaffMotionState, surface: LAAStaffSurface, visible: Bool, active: Bool,
         reduceMotion: Bool, lowPower: Bool) {
        paused = !visible || !active || reduceMotion || lowPower
        leans = !paused && (motion == .thinking || motion == .researching || motion == .tool)
        allowsClip = !paused && motion != .error && (surface == .chat || leans)
    }
}

/// The one existing player owns the clip, crossfade and BUS-332 audio gates.
/// A slight lean toward the title gives even the still-only iOS path a working
/// cadence. It transforms the art, never the hit target or the glass below it.
struct LAAHeaderAvatar: View {
    let profile: String
    let name: String
    var fallbackURL: URL? = nil
    let size: CGFloat
    let motion: LAAStaffMotionState
    var surface: LAAStaffSurface = .chat
    var obscured = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.laaForceReduceMotion) private var forceStill
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaTabActive) private var tabActive
    @Environment(\.laaVisibleActive) private var visibleActive
    @Environment(\.laaBehindSettingsCard) private var behindSettings
    @Environment(\.laaMacModalPresented) private var behindModal
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var visible = false
    @State private var leaning = false

    var body: some View {
        let policy = LAAHeaderMotion(motion, surface: surface,
                                     visible: visible && !obscured && !behindSettings && !behindModal,
                                     active: scenePhase == .active && tabActive && visibleActive,
                                     reduceMotion: reduceMotion || forceStill, lowPower: lowPower)
        StaffAvatarView(profile: profile, name: name, fallbackURL: fallbackURL, size: size,
                        scrolling: !policy.allowsClip, motionState: motion, surface: surface)
            .rotationEffect(.degrees(leaning ? 1.2 : 0), anchor: .bottom)
            .offset(y: leaning ? size * 0.018 : 0)
            .onAppear { visible = true }
            .onDisappear { visible = false; leaning = false }
            .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
            .onChange(of: policy.leans) { _, moving in
                let cadence = Animation.easeInOut(duration: 1.45).repeatForever(autoreverses: true)
                withAnimation(moving ? cadence : LAAGlassMotion.spring(.soft, reduceMotion: policy.paused)) {
                    leaning = moving
                }
            }
    }
}
#endif
