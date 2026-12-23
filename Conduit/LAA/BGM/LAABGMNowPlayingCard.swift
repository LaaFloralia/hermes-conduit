#if LAA_BUILD
import LAAKit
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Deck Item Model

/// Unified display item for the Style #05 tactile Work BGM deck, wrapping either
/// an `LAABGMOfficialTrack` (determinate loopable focus track) or an `LAABGMStation` (live stream).
struct LAABGMDeckItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let badgeText: String
    let durationSec: Double?
    let isLiveStream: Bool
    let motifSeed: UInt64

    init(track: LAABGMOfficialTrack) {
        self.id = track.id
        self.title = track.title
        self.subtitle = track.mood ?? "LAA Official"
        if let bpm = track.bpm, bpm > 0 {
            self.badgeText = "\(bpm) BPM"
        } else if let formatted = track.formattedDuration {
            self.badgeText = formatted
        } else {
            self.badgeText = "OFFICIAL"
        }
        self.durationSec = track.durationSec
        self.isLiveStream = false
        self.motifSeed = Self.stableHash(track.id)
    }

    init(station: LAABGMStation) {
        self.id = station.id
        self.title = station.name
        self.subtitle = station.broadcaster
        self.badgeText = "LIVE"
        self.durationSec = nil
        self.isLiveStream = true
        self.motifSeed = Self.stableHash(station.id)
    }

    private static func stableHash(_ value: String) -> UInt64 {
        var hash: UInt64 = 0xCBF29CE484222325
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001B3
        }
        return hash
    }
}

// MARK: - Now playing

/// Work BGM's player, after `ozzyx.xyz/craft#nowplaying`: one narrow device, its lip carrying the
/// progress lights and its three keys hanging below as tabs, in front of a line of sleeves
/// (`LAABGMSleeveRibbon`). The device keeps LAA's dark tokens in both appearances.
struct LAABGMNowPlayingCard: View {
    @ObservedObject var player: LAABGMPlayer
    let items: [LAABGMDeckItem]
    let activeIndex: Int
    /// Current playback position in seconds for determinate Official tracks.
    var elapsedSeconds: Double = 0
    let onPrevious: () -> Void
    let onTogglePlayPause: () -> Void
    let onNext: () -> Void
    var onSelectIndex: ((Int) -> Void)? = nil

    @Environment(\.laaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.laaTabActive) private var tabActive
    @Environment(\.laaBehindSettingsCard) private var behindSettingsCard
    @ObservedObject private var appActivity = LAAAppActivity.shared
    @State private var motionAnchor = Date()
    /// The sleeve line's place, in sleeves and without end; `drag` is the finger's share of it.
    @State private var position: CGFloat?
    @State private var drag: CGFloat = 0
    @GestureState private var swipeDragging = false

    private static let deviceWidth: CGFloat = 196
    private static let coverInset: CGFloat = 10
    private static let ticks = 32
    /// The line's step: the spring settles in the half second it takes in the reference.
    private static let step = Animation.spring(response: 0.46, dampingFraction: 0.84)

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    private var darkTokens: LAAThemeColors { LAAThemeSets.laa.dark }

    private var chassisFill: Color { Color(laa: darkTokens.bg) }
    private var keyWellFill: Color { Color(laa: darkTokens.wash) }
    private var hairlineStroke: Color { Color(laa: darkTokens.rule) }
    private var ledCursorColor: Color { Color(laa: darkTokens.second) }
    private var chassisText: Color { Color(laa: darkTokens.text) }
    private var chassisMuted: Color { Color(laa: darkTokens.textMuted) }

    private var currentItem: LAABGMDeckItem? {
        guard !items.isEmpty else { return nil }
        let clamped = min(max(activeIndex, 0), items.count - 1)
        return items[clamped]
    }

    static func shouldAnimateEQ(
        playerState: LAABGMState,
        reduceMotion: Bool,
        scenePhase: ScenePhase,
        visibleActive: Bool,
        windowOnScreen: Bool = true,
        tabActive: Bool = true,
        behindSettingsCard: Bool = false
    ) -> Bool {
        playerState == .playing && !reduceMotion && scenePhase == .active && visibleActive
            && windowOnScreen && tabActive && !behindSettingsCard
    }

    static func shouldSweepLED(
        playerState: LAABGMState,
        isLiveStream: Bool,
        reduceMotion: Bool,
        scenePhase: ScenePhase,
        visibleActive: Bool,
        windowOnScreen: Bool = true,
        tabActive: Bool = true,
        behindSettingsCard: Bool = false
    ) -> Bool {
        isLiveStream && shouldAnimateEQ(
            playerState: playerState,
            reduceMotion: reduceMotion,
            scenePhase: scenePhase,
            visibleActive: visibleActive,
            windowOnScreen: windowOnScreen,
            tabActive: tabActive,
            behindSettingsCard: behindSettingsCard
        )
    }

    static func toggleAccessibilityKey(playerState: LAABGMState, isActive: Bool) -> String {
        if playerState == .playing { return "Pause" }
        return isActive ? "Stop" : "Play"
    }

    private var isPausedForVoice: Bool {
        player.state == .pausedForVoice
    }

    private var determinateProgress: Double {
        guard let duration = currentItem?.durationSec, duration > 0.5 else { return 0 }
        let normalized = elapsedSeconds.truncatingRemainder(dividingBy: duration) / duration
        return min(max(normalized, 0), 1)
    }

    var body: some View {
        ZStack {
            LAABGMSleeveRibbon(items: items, position: (position ?? CGFloat(activeIndex)) + drag, still: reduceMotion) { index in
                triggerRigidHaptic()
                select(index)
            }
            .offset(y: LAASpace.s8)
            device
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, LAASpace.s8)
        .contentShape(Rectangle())
        .laaSwipeNavigationExcluded()
        .gesture(
            DragGesture(minimumDistance: 20)
                .updating($swipeDragging) { _, dragging, _ in dragging = true }
                .onChanged { value in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    drag = -value.translation.width / LAABGMSleevePlace.pitch
                }
                .onEnded { value in
                    let thrown = -value.predictedEndTranslation.width / LAABGMSleevePlace.pitch
                    let steps = drag == 0 ? 0 : Int(min(3, max(-3, thrown)).rounded())
                    if steps != 0, items.count > 1 {
                        triggerRigidHaptic()
                        select(LAABGMSleeveRibbon.index(slot: activeIndex + steps, count: items.count))
                    }
                    withAnimation(reduceMotion ? nil : Self.step) { drag = 0 }
                }
        )
        .onChange(of: activeIndex) { old, new in
            let steps = LAABGMSleeveRibbon.steps(from: old, to: new, count: items.count)
            let from = position ?? CGFloat(old)
            if position == nil { position = from }
            withAnimation(reduceMotion ? nil : Self.step) { position = from + CGFloat(steps) }
        }
        .onChange(of: items.count) { _, _ in position = nil }
        .onChange(of: swipeDragging) { _, dragging in
            guard !dragging, drag != 0 else { return }
            Task { @MainActor in
                if !swipeDragging, drag != 0 {
                    withAnimation(reduceMotion ? nil : Self.step) { drag = 0 }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.bgm.deck")
    }

    private func select(_ index: Int) {
        guard index != activeIndex else { return }
        if let onSelectIndex {
            onSelectIndex(index)
        } else if LAABGMSleeveRibbon.steps(from: activeIndex, to: index, count: items.count) < 0 {
            onPrevious()
        } else {
            onNext()
        }
    }

    private var device: some View {
        let shape = RoundedRectangle(cornerRadius: LAARadius.photo - 4, style: .continuous)
        return VStack(spacing: 0) {
            // One body: the lip and the keys tuck in behind the device's edge.
            progressLip.padding(.bottom, -2).zIndex(-1)
            VStack(alignment: .leading, spacing: 0) {
                cover
                metadata
            }
            .padding(Self.coverInset)
            .background(shape.fill(chassisFill))
            .overlay { shape.strokeBorder(hairlineStroke, lineWidth: LAAStroke.rule).allowsHitTesting(false) }
            keys.padding(.top, -2).zIndex(-1)
        }
        .frame(width: Self.deviceWidth)
    }

    // MARK: - Lip: progress lights

    private var progressLip: some View {
        let shouldSweep = Self.shouldSweepLED(
            playerState: player.state,
            isLiveStream: currentItem?.isLiveStream == true,
            reduceMotion: reduceMotion,
            scenePhase: scenePhase,
            visibleActive: appActivity.isVisibleActive,
            windowOnScreen: windowOnScreen,
            tabActive: tabActive,
            behindSettingsCard: behindSettingsCard
        )
        let shape = UnevenRoundedRectangle(topLeadingRadius: LAARadius.selection, topTrailingRadius: LAARadius.selection, style: .continuous)
        return TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !shouldSweep)) { context in
            let sweepTime = shouldSweep ? max(0, context.date.timeIntervalSince(motionAnchor)) : 0
            HStack(spacing: 0) {
                ForEach(0..<Self.ticks, id: \.self) { index in
                    Capsule().fill(tickColor(index: index, sweepTime: sweepTime)).frame(width: 2, height: 6)
                    if index < Self.ticks - 1 { Spacer(minLength: 0) }
                }
            }
        }
        .padding(.horizontal, LAASpace.s12)
        .frame(width: Self.deviceWidth - 28, height: 13)
        .background(shape.fill(chassisFill))
        .overlay { shape.stroke(hairlineStroke, lineWidth: LAAStroke.rule).allowsHitTesting(false) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: progressAccessibilityLabel))
        .accessibilityValue(Text(verbatim: progressAccessibilityValue))
        .accessibilityIdentifier("laa.bgm.deck.led")
    }

    private func tickColor(index: Int, sweepTime: Double) -> Color {
        let dim = keyWellFill
        guard player.state == .playing || player.state == .pausedForVoice || player.state == .loading else { return dim }
        let strength = isPausedForVoice ? 0.35 : 1
        let head: Int
        let tail: Int
        if currentItem?.isLiveStream == true {
            // A stream has no end to measure: five lights walk the lip and back.
            let turn = (sweepTime * 0.45).truncatingRemainder(dividingBy: 2)
            let place = reduceMotion || isPausedForVoice ? 0.5 : 1 - abs(turn - 1)
            head = 4 + Int((place * Double(Self.ticks - 5)).rounded())
            tail = head - 4
        } else {
            head = min(Self.ticks - 1, Int(determinateProgress * Double(Self.ticks)))
            tail = 0
        }
        if index == head { return ledCursorColor.opacity(strength) }
        return index >= tail && index < head ? chassisText.opacity(strength) : dim
    }

    // MARK: - Cover

    private var cover: some View {
        let side = Self.deviceWidth - 2 * Self.coverInset
        let shape = RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
        return ZStack {
            if let item = currentItem {
                LAABGMSleeveArtwork(seed: item.motifSeed)
                    .equatable()
                    .id(item.id)
                    .transition(reduceMotion ? .opacity : AnyTransition(.blurReplace(.downUp)))
            } else {
                keyWellFill
            }
        }
        // The title changes at once; the picture dissolves while its sleeve is behind the player.
        .animation(.easeInOut(duration: 0.24).delay(reduceMotion ? 0 : 0.08), value: currentItem?.id)
        .frame(width: side, height: side)
        .clipShape(shape)
        .overlay(alignment: .topTrailing) {
            LAABGMDeckEQBadge(
                state: player.state,
                shouldAnimate: Self.shouldAnimateEQ(
                    playerState: player.state,
                    reduceMotion: reduceMotion,
                    scenePhase: scenePhase,
                    visibleActive: appActivity.isVisibleActive,
                    windowOnScreen: windowOnScreen,
                    tabActive: tabActive,
                    behindSettingsCard: behindSettingsCard
                ),
                darkTokens: darkTokens
            )
            .padding(.leading, LAASpace.s8)
            .padding(.trailing, LAASpace.s4)
            .padding(.bottom, LAASpace.s8)
            .padding(.top, 2)
            // Cut out of the picture's corner by the device's own body.
            .background(UnevenRoundedRectangle(bottomLeadingRadius: LAARadius.selection, style: .continuous).fill(chassisFill))
        }
        .overlay(alignment: .bottomLeading) {
            HStack(spacing: LAASpace.s4) {
                Text(verbatim: statusShape).accessibilityHidden(true)
                Text(verbatim: statusLabel).lineLimit(1)
            }
            .font(.system(size: LAACanvas.iphone.label, weight: .medium))
            .foregroundStyle(statusTint)
            .contentTransition(.opacity)
            .padding(.top, LAASpace.s8)
            .padding(.trailing, LAASpace.s12)
            .padding(.bottom, 2)
            .background(UnevenRoundedRectangle(topTrailingRadius: LAARadius.selection, style: .continuous).fill(chassisFill))
            .animation(LAAGlassMotion.crossFade(.tactilePress, reduceMotion: reduceMotion), value: player.state)
        }
        .accessibilityIdentifier("laa.bgm.deck.carousel")
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: currentItem?.title ?? player.source.displayName)
                .font(.system(size: LAACanvas.iphone.body, weight: .semibold))
                .foregroundStyle(chassisText)
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                Text(verbatim: currentItem?.subtitle ?? " ")
                Spacer(minLength: 0)
                if let badge = currentItem?.badgeText { Text(verbatim: badge).monospacedDigit().fixedSize() }
            }
            .font(.system(size: LAACanvas.iphone.label))
            .foregroundStyle(chassisMuted)
        }
        .lineLimit(1)
        .padding(.top, LAASpace.s12)
        .padding(.horizontal, 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("laa.bgm.deck.metadata")
    }

    // MARK: - Keys

    private var keys: some View {
        HStack(alignment: .top, spacing: LAASpace.s8) {
            key(label: AppLocalization.string("Previous track"), identifier: "laa.bgm.deck.prev", glyph: .previous, action: onPrevious)
            key(label: {
                switch Self.toggleAccessibilityKey(playerState: player.state, isActive: player.isActive) {
                case "Pause": return AppLocalization.string("Pause")
                case "Stop": return AppLocalization.string("Stop")
                default: return AppLocalization.string("Play")
                }
            }(), identifier: "laa.bgm.deck.playPause", glyph: player.state == .playing ? .pause : .play, action: onTogglePlayPause)
            key(label: AppLocalization.string("Next track"), identifier: "laa.bgm.deck.next", glyph: .next, action: onNext)
        }
    }

    private func key(label: String, identifier: String, glyph: LAABGMTransportGlyph.Kind, action: @escaping () -> Void) -> some View {
        Button {
            triggerRigidHaptic()
            action()
        } label: {
            LAABGMTransportGlyph(kind: glyph)
                .fill(chassisText)
                .frame(width: LAAIconSize.default, height: LAAIconSize.default)
                .frame(width: 48, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(LAABGMTabKeyStyle(fill: chassisFill, border: hairlineStroke, reduceMotion: reduceMotion))
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityIdentifier(identifier)
    }

    // MARK: - Status & Haptics

    private var statusShape: String {
        switch player.state {
        case .playing: LAAShape.normal
        case .failed: LAAShape.attention
        case .idle, .loading, .pausedForVoice: LAAShape.unknown
        }
    }

    private var statusLabel: String {
        switch player.state {
        case .playing: AppLocalization.string("Active")
        case .pausedForVoice: AppLocalization.string("Paused")
        case .loading: AppLocalization.string("Syncing")
        case .idle: AppLocalization.string("Ready")
        case .failed: AppLocalization.string("Unavailable")
        }
    }

    private var statusTint: Color {
        switch player.state {
        case .playing: chassisText
        case .failed: Color(laa: LAASemantic.dark.caution)
        case .idle, .loading, .pausedForVoice: chassisMuted
        }
    }

    private var progressAccessibilityLabel: String {
        currentItem?.isLiveStream == true
            ? AppLocalization.string("Live output")
            : AppLocalization.string("Playback position")
    }

    private var progressAccessibilityValue: String {
        if currentItem?.isLiveStream == true { return statusLabel }
        return determinateProgress.formatted(.percent.precision(.fractionLength(0)).locale(AppLocalization.formattingLocale))
    }

    private func triggerRigidHaptic() {
        #if canImport(UIKit) && !targetEnvironment(macCatalyst)
        let generator = UIImpactFeedbackGenerator(style: .rigid)
        generator.prepare()
        generator.impactOccurred(intensity: 0.85)
        #endif
    }
}

// Keep pointer updates local to the individual key or sleeve, not the whole deck.
struct LAABGMDeckHover: ViewModifier {
    /// The deck outline shares the calendar week strip's hover opacity.
    static let hoverOpacity = LAAOpacity.hover

    static func nextHovered(enabled: Bool, inside: Bool) -> Bool {
        enabled && inside
    }

    static func outlineOpacity(enabled: Bool, hovered: Bool) -> Double {
        enabled && hovered ? hoverOpacity : 0
    }

    let cornerRadius: CGFloat
    let reduceMotion: Bool
    var enabled = true
    @State private var hovered = false

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color(laa: LAAThemeSets.laa.dark.text), lineWidth: LAAStroke.ruleStrong)
                    .opacity(Self.outlineOpacity(enabled: enabled, hovered: hovered))
                    .animation(reduceMotion ? nil : .easeOut(duration: LAAMotionToken.quick), value: hovered)
                    .allowsHitTesting(false)
            }
            .onHover { inside in
                let next = Self.nextHovered(enabled: enabled, inside: inside)
                if hovered != next { hovered = next }
            }
            .onChange(of: enabled) { _, isEnabled in
                if !isEnabled && hovered { hovered = false }
            }
        #else
        content
        #endif
    }
}

// MARK: - Tab keys

/// A key that hangs out of the device: pressing pushes it up into the body.
private struct LAABGMTabKeyStyle: ButtonStyle {
    let fill: Color
    let border: Color
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        let shape = UnevenRoundedRectangle(bottomLeadingRadius: LAARadius.selection, bottomTrailingRadius: LAARadius.selection, style: .continuous)
        configuration.label
            .background(shape.fill(fill))
            .overlay { shape.strokeBorder(border, lineWidth: LAAStroke.rule).allowsHitTesting(false) }
            .modifier(LAABGMDeckHover(cornerRadius: LAARadius.selection, reduceMotion: reduceMotion))
            .opacity(reduceMotion && configuration.isPressed ? 0.7 : 1)
            .offset(y: configuration.isPressed && !reduceMotion ? -5 : 0)
            .animation(LAAGlassMotion.spring(.tactilePress, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

// MARK: - 4-Bar Live EQ Indicator

private struct LAABGMDeckEQBadge: View {
    let state: LAABGMState
    let shouldAnimate: Bool
    let darkTokens: LAAThemeColors

    @State private var anchor = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !shouldAnimate)) { context in
            let elapsed = shouldAnimate ? max(0, context.date.timeIntervalSince(anchor)) : 0
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<4, id: \.self) { index in
                    Rectangle()
                        .fill(barColor)
                        .frame(width: 2.5, height: barHeight(index: index, time: elapsed))
                }
            }
            .frame(height: LAASpace.s12, alignment: .bottom)
        }
        .accessibilityHidden(true)
    }

    private var barColor: Color {
        switch state {
        case .playing: Color(laa: darkTokens.accent)
        case .pausedForVoice: Color(laa: darkTokens.textMuted).opacity(0.55)
        case .loading, .idle, .failed: Color(laa: darkTokens.textMuted).opacity(0.4)
        }
    }

    private func barHeight(index: Int, time: Double) -> CGFloat {
        switch state {
        case .idle, .failed:
            return 3
        case .pausedForVoice, .loading:
            let frozen: [CGFloat] = [4, 7, 5, 3]
            return frozen[index]
        case .playing:
            if !shouldAnimate {
                let calm: [CGFloat] = [5, 10, 7, 9]
                return calm[index]
            }
            let freq = 4.2 + Double(index) * 1.15
            let phase = Double(index) * 1.1
            let wave = 0.5 + 0.5 * sin(time * freq + phase)
            return 3 + CGFloat(wave) * 9
        }
    }
}

// MARK: - Transport glyphs

/// Solid, as printed on a key.
private struct LAABGMTransportGlyph: Shape {
    enum Kind { case previous, play, pause, next }
    let kind: Kind

    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height)
        func bar(_ x: CGFloat) -> Path {
            Path(roundedRect: CGRect(x: rect.minX + x * unit, y: rect.minY + 0.26 * unit, width: 0.12 * unit, height: 0.48 * unit), cornerRadius: 1)
        }
        func triangle(from back: CGFloat, to tip: CGFloat) -> Path {
            Path { path in
                path.move(to: CGPoint(x: rect.minX + back * unit, y: rect.minY + 0.26 * unit))
                path.addLine(to: CGPoint(x: rect.minX + tip * unit, y: rect.minY + 0.50 * unit))
                path.addLine(to: CGPoint(x: rect.minX + back * unit, y: rect.minY + 0.74 * unit))
                path.closeSubpath()
            }
        }
        var path = Path()
        switch kind {
        case .play: path.addPath(triangle(from: 0.32, to: 0.76))
        case .pause: path.addPath(bar(0.31)); path.addPath(bar(0.57))
        case .next: path.addPath(triangle(from: 0.24, to: 0.64)); path.addPath(bar(0.66))
        case .previous: path.addPath(triangle(from: 0.76, to: 0.36)); path.addPath(bar(0.22))
        }
        return path
    }
}
#endif
