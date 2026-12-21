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

// MARK: - Style #05 Tactile Now Playing Deck

/// Hortensia Work BGM Style #05 (`ozzyx.xyz/craft#nowplaying`) drop-in hardware deck
/// for `LAABGMSettingsView` and the expandable Work BGM sheet.
///
/// Design constraints (`laa-design show app`):
/// - Fixed dark obsidian-teal hardware chassis built strictly from `LAAThemeSets.laa.dark`
///   and `LAAThemeSets.laa.light` tokens (zero hard-coded hexes, zero outer drop shadows).
/// - Stepped top notch with a 20-segment LED progress rail (determinate for Official tracks,
///   calm live sweep for Lofi Radio, visibly dimmed & frozen on `.pausedForVoice`).
/// - Symmetrical curved arc carousel of procedural LAA botanical-geometric track sleeves
///   with spring physics (`response: 0.42, dampingFraction: 0.78`).
/// - Top-right 4-bar live EQ indicator embedded in the active sleeve cover.
/// - Stepped bottom notch with 3 chunky physical hardware keys (`Prev`, `Play/Pause`, `Next`)
///   featuring `2.5pt` downward travel (`spring(response: 0.16, dampingFraction: 0.72)`)
///   and `UIImpactFeedbackGenerator(.rigid)` haptics.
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

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    private var darkTokens: LAAThemeColors { LAAThemeSets.laa.dark }
    private var lightTokens: LAAThemeColors { LAAThemeSets.laa.light }

    private var chassisFill: Color { Color(laa: darkTokens.bg) }
    private var bezelFill: Color { Color(laa: darkTokens.surface) }
    private var keyWellFill: Color { Color(laa: darkTokens.wash) }
    private var hairlineStroke: Color { Color(laa: darkTokens.rule) }
    private var ledActiveColor: Color { Color(laa: darkTokens.accent) }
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
        VStack(spacing: 0) {
            topLEDNotch
            sleeveCarouselSection
            metadataStrip
            bottomControlsNotch
        }
        .background(
            RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                .fill(chassisFill)
        )
        .overlay {
            RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                .strokeBorder(hairlineStroke, lineWidth: LAAStroke.rule)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.bgm.deck")
    }

    // MARK: - Top Stepped Notch (20-Segment LED Progress Rail)

    private var topLEDNotch: some View {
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
        return TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !shouldSweep)) { context in
            let sweepTime = shouldSweep ? max(0, context.date.timeIntervalSince(motionAnchor)) : 0
            HStack(spacing: LAASpace.s4) {
                ForEach(0..<20, id: \.self) { index in
                    ledSegment(index: index, sweepTime: sweepTime)
                }
            }
            .padding(.horizontal, LAASpace.s16)
            .padding(.vertical, LAASpace.s8)
            .background(
                LAABGMSteppedNotchShape(edge: .top, cornerRadius: LAARadius.selection)
                    .fill(bezelFill)
            )
            .overlay {
                LAABGMSteppedNotchShape(edge: .top, cornerRadius: LAARadius.selection)
                    .stroke(hairlineStroke, lineWidth: LAAStroke.rule)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, LAASpace.s24)
        .padding(.top, LAASpace.s8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: progressAccessibilityLabel))
        .accessibilityValue(Text(verbatim: progressAccessibilityValue))
        .accessibilityIdentifier("laa.bgm.deck.led")
    }

    private func ledSegment(index: Int, sweepTime: Double) -> some View {
        let state = segmentState(index: index, sweepTime: sweepTime)
        let fillColor: Color
        let alpha: Double
        switch state {
        case .cursor:
            fillColor = ledCursorColor
            alpha = isPausedForVoice ? 0.30 : 1.0
        case .lit:
            fillColor = ledActiveColor
            alpha = isPausedForVoice ? 0.26 : 0.92
        case .dim:
            fillColor = keyWellFill
            alpha = 0.85
        }
        return RoundedRectangle(cornerRadius: LAARadius.small, style: .continuous)
            .fill(fillColor.opacity(alpha))
            .frame(maxWidth: .infinity)
            .frame(height: LAASpace.s8)
    }

    private enum LEDSegmentState {
        case dim, lit, cursor
    }

    private func segmentState(index: Int, sweepTime: Double) -> LEDSegmentState {
        guard player.state == .playing || player.state == .pausedForVoice || player.state == .loading else {
            return .dim
        }
        if currentItem?.isLiveStream == true {
            if reduceMotion || isPausedForVoice {
                return (index >= 8 && index <= 11) ? (index == 11 ? .cursor : .lit) : .dim
            }
            // Calm back-and-forth 4-bar sweep for live Lofi Radio streams.
            let cycle = sweepTime * 0.45
            let triangle = 1.0 - abs((cycle.truncatingRemainder(dividingBy: 2.0)) - 1.0)
            let head = Int((triangle * 16.0).rounded()) + 3
            if index == head { return .cursor }
            if index >= head - 3 && index < head { return .lit }
            return .dim
        }
        let litCount = max(1, Int((determinateProgress * 20.0).rounded(.up)))
        let cursorIndex = min(19, max(0, litCount - 1))
        if index == cursorIndex { return .cursor }
        if index < cursorIndex { return .lit }
        return .dim
    }

    // MARK: - Symmetrical Curved Arc Sleeve Carousel

    private var sleeveCarouselSection: some View {
        let offsets = [-2, -1, 1, 2, 0]
        return ZStack {
            ForEach(offsets, id: \.self) { offset in
                if let resolvedIndex = resolvedCarouselIndex(offset: offset) {
                    let item = items[resolvedIndex]
                    let absOffset = abs(offset)
                    let isHero = offset == 0
                    let xOffset = CGFloat(offset) * 44
                    let yOffset = CGFloat(absOffset * absOffset) * 7
                    let angle = Angle.degrees(Double(offset) * 9.5)
                    let scale = max(0.76, 1.0 - CGFloat(absOffset) * 0.11)
                    let opacity = max(0.0, 1.0 - Double(absOffset) * 0.34)

                    sleeveTile(item: item, isHero: isHero)
                        .frame(width: 176, height: 176)
                        .scaleEffect(scale)
                        .rotationEffect(reduceMotion ? .zero : angle, anchor: .bottom)
                        .offset(x: xOffset, y: reduceMotion ? 0 : yOffset)
                        .opacity(opacity)
                        .zIndex(Double(10 - absOffset))
                        .onTapGesture {
                            guard !isHero else { return }
                            triggerRigidHaptic()
                            if let onSelectIndex {
                                onSelectIndex(resolvedIndex)
                            } else if offset < 0 {
                                onPrevious()
                            } else {
                                onNext()
                            }
                        }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 204)
        .clipped()
        .padding(.top, LAASpace.s16)
        .animation(
            reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.78),
            value: activeIndex
        )
        .accessibilityIdentifier("laa.bgm.deck.carousel")
    }

    private func resolvedCarouselIndex(offset: Int) -> Int? {
        guard !items.isEmpty else { return nil }
        if items.count == 1 { return offset == 0 ? 0 : nil }
        let raw = activeIndex + offset
        let wrapped = ((raw % items.count) + items.count) % items.count
        if items.count < 5 && abs(offset) == 2 { return nil }
        return wrapped
    }

    private func sleeveTile(item: LAABGMDeckItem, isHero: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
        return ZStack(alignment: .topTrailing) {
            LAABGMSleeveArtwork(
                seed: item.motifSeed,
                isLiveStream: item.isLiveStream,
                darkTokens: darkTokens,
                lightTokens: lightTokens
            )
            .clipShape(shape)

            if isHero {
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
                .padding(LAASpace.s8)
            }
        }
        .overlay {
            shape.strokeBorder(
                isHero ? ledActiveColor.opacity(0.45) : hairlineStroke,
                lineWidth: LAAStroke.rule
            )
            .allowsHitTesting(false)
        }
        .modifier(LAABGMDeckHover(cornerRadius: LAARadius.selection, reduceMotion: reduceMotion, enabled: !isHero))
        .accessibilityHidden(!isHero)
    }

    // MARK: - Crisp Metadata Strip

    private var metadataStrip: some View {
        HStack(alignment: .bottom, spacing: LAASpace.s12) {
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                HStack(spacing: LAASpace.s4) {
                    Text(verbatim: statusShape)
                        .font(.system(size: LAACanvas.iphone.label, weight: .semibold))
                        .foregroundStyle(statusTint)
                        .accessibilityHidden(true)
                    Text(verbatim: statusLabel)
                        .font(.system(size: LAACanvas.iphone.label, weight: .medium))
                        .foregroundStyle(statusTint)
                        .lineLimit(1)
                }

                Text(verbatim: currentItem?.title ?? player.source.displayName)
                    .font(.system(size: LAACanvas.iphone.heading, weight: .semibold))
                    .foregroundStyle(chassisText)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let subtitle = currentItem?.subtitle, !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(.system(size: LAACanvas.iphone.small, weight: .regular))
                        .foregroundStyle(chassisMuted)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: LAASpace.s8)

            if let badge = currentItem?.badgeText {
                Text(verbatim: badge)
                    .font(.system(size: LAACanvas.iphone.label, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(chassisText)
                    .padding(.horizontal, LAASpace.s8)
                    .padding(.vertical, LAASpace.s4)
                    .background(
                        RoundedRectangle(cornerRadius: LAARadius.small, style: .continuous)
                            .fill(bezelFill)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: LAARadius.small, style: .continuous)
                            .strokeBorder(hairlineStroke, lineWidth: LAAStroke.rule)
                            .allowsHitTesting(false)
                    }
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, LAASpace.s16)
        .padding(.top, LAASpace.s12)
        .padding(.bottom, LAASpace.s16)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("laa.bgm.deck.metadata")
    }

    // MARK: - Bottom Stepped Notch (3 Chunky Hardware Keys)

    private var bottomControlsNotch: some View {
        let hit = LAAPlatform.current == .mac ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea
        let keyHeight = max(hit, LAASpace.s48)

        return HStack(spacing: LAASpace.s8) {
            hardwareKey(
                label: AppLocalization.string("Previous track"),
                identifier: "laa.bgm.deck.prev",
                prominent: false,
                height: keyHeight,
                action: onPrevious
            ) {
                LAABGMTransportGlyph(kind: .previous)
                    .stroke(chassisText, style: StrokeStyle(lineWidth: LAAStroke.icon, lineCap: .round, lineJoin: .round))
                    .frame(width: LAAIconSize.default, height: LAAIconSize.default)
            }

            hardwareKey(
                label: {
                    switch Self.toggleAccessibilityKey(playerState: player.state, isActive: player.isActive) {
                    case "Pause": return AppLocalization.string("Pause")
                    case "Stop": return AppLocalization.string("Stop")
                    default: return AppLocalization.string("Play")
                    }
                }(),
                identifier: "laa.bgm.deck.playPause",
                prominent: true,
                height: keyHeight,
                action: onTogglePlayPause
            ) {
                LAABGMTransportGlyph(kind: player.state == .playing ? .pause : .play)
                    .stroke(
                        player.state == .playing ? Color(laa: darkTokens.onAccent) : chassisText,
                        style: StrokeStyle(lineWidth: LAAStroke.icon, lineCap: .round, lineJoin: .round)
                    )
                    .frame(width: LAAIconSize.default, height: LAAIconSize.default)
            }

            hardwareKey(
                label: AppLocalization.string("Next track"),
                identifier: "laa.bgm.deck.next",
                prominent: false,
                height: keyHeight,
                action: onNext
            ) {
                LAABGMTransportGlyph(kind: .next)
                    .stroke(chassisText, style: StrokeStyle(lineWidth: LAAStroke.icon, lineCap: .round, lineJoin: .round))
                    .frame(width: LAAIconSize.default, height: LAAIconSize.default)
            }
        }
        .padding(.horizontal, LAASpace.s12)
        .padding(.vertical, LAASpace.s8)
        .background(
            LAABGMSteppedNotchShape(edge: .bottom, cornerRadius: LAARadius.selection)
                .fill(bezelFill)
        )
        .overlay {
            LAABGMSteppedNotchShape(edge: .bottom, cornerRadius: LAARadius.selection)
                .stroke(hairlineStroke, lineWidth: LAAStroke.rule)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, LAASpace.s16)
        .padding(.bottom, LAASpace.s12)
    }

    private func hardwareKey<Icon: View>(
        label: String,
        identifier: String,
        prominent: Bool,
        height: CGFloat,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        Button {
            triggerRigidHaptic()
            action()
        } label: {
            icon()
                .frame(maxWidth: .infinity)
                .frame(minHeight: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(
            LAABGMHardwareKeyStyle(
                capFill: prominent && player.state == .playing ? Color(laa: darkTokens.accentFill) : keyWellFill,
                wellFill: chassisFill,
                borderColor: prominent && player.state == .playing ? ledActiveColor : hairlineStroke,
                reduceMotion: reduceMotion
            )
        )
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
        case .playing: ledActiveColor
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

// MARK: - Tactile Hardware Key ButtonStyle

private struct LAABGMHardwareKeyStyle: ButtonStyle {
    let capFill: Color
    let wellFill: Color
    let borderColor: Color
    let reduceMotion: Bool

    private static let travelPt: CGFloat = 2.5

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: LAARadius.button, style: .continuous)
        let pressed = configuration.isPressed
        configuration.label
            .background(shape.fill(capFill))
            .overlay {
                shape.strokeBorder(borderColor, lineWidth: LAAStroke.rule)
                    .allowsHitTesting(false)
            }
            .modifier(LAABGMDeckHover(cornerRadius: LAARadius.button, reduceMotion: reduceMotion))
            .offset(y: pressed ? (reduceMotion ? 0 : Self.travelPt) : 0)
            .scaleEffect(pressed ? (reduceMotion ? 1.0 : 0.985) : 1.0)
            .animation(
                reduceMotion ? nil : .spring(response: 0.16, dampingFraction: 0.72),
                value: pressed
            )
            .background {
                // Recessed key-well baseplate visualizes real downward travel without drop shadows.
                shape
                    .fill(wellFill)
                    .overlay {
                        shape.strokeBorder(borderColor.opacity(0.6), lineWidth: LAAStroke.rule)
                    }
                    .offset(y: Self.travelPt)
            }
            .padding(.bottom, Self.travelPt)
    }
}

// MARK: - 4-Bar Live EQ Indicator

private struct LAABGMDeckEQBadge: View {
    let state: LAABGMState
    let shouldAnimate: Bool
    let darkTokens: LAAThemeColors

    @State private var anchor = Date()

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LAARadius.small, style: .continuous)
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
            .padding(.horizontal, LAASpace.s8)
            .padding(.vertical, LAASpace.s4)
            .background(shape.fill(Color(laa: darkTokens.bg).opacity(0.88)))
            .overlay {
                shape.strokeBorder(Color(laa: darkTokens.rule), lineWidth: LAAStroke.rule)
                    .allowsHitTesting(false)
            }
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

// MARK: - Procedural Botanical-Geometric Sleeve Art

private struct LAABGMSleeveArtwork: View {
    let seed: UInt64
    let isLiveStream: Bool
    let darkTokens: LAAThemeColors
    let lightTokens: LAAThemeColors

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let minDim = min(size.width, size.height)

            // Base architectural plate
            context.fill(Path(rect), with: .color(Color(laa: darkTokens.surface)))

            // Deterministic accent field using brand tokens only
            let variant = Int(seed % 3)
            let primaryArcColor = variant == 1 ? Color(laa: darkTokens.second) : Color(laa: darkTokens.accent)
            let secondaryArcColor = variant == 2 ? Color(laa: lightTokens.bg) : Color(laa: darkTokens.accentFill)

            // Concentric geometric rings (vinyl + LAA Logos AI Arc)
            for ring in 1...4 {
                let r = minDim * (0.14 + CGFloat(ring) * 0.095)
                let ringRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                context.stroke(
                    Path(ellipseIn: ringRect),
                    with: .color(Color(laa: darkTokens.rule).opacity(ring == 2 ? 0.85 : 0.45)),
                    style: StrokeStyle(lineWidth: LAAStroke.rule)
                )
            }

            // Botanical radial petals (LaaFloralia signature)
            let petalCount = isLiveStream ? 6 : (5 + Int(seed % 4))
            let baseAngle = Double(seed % 360) * .pi / 180.0
            for idx in 0..<petalCount {
                let theta = baseAngle + (Double(idx) / Double(petalCount)) * .pi * 2.0
                let petalLen = minDim * (0.28 + Double((idx + variant) % 2) * 0.06)
                let petalWidth = minDim * 0.11

                var petal = Path()
                petal.move(to: center)
                let tip = CGPoint(x: center.x + cos(theta) * petalLen, y: center.y + sin(theta) * petalLen)
                let normalAngle = theta + .pi * 0.5
                let mid = CGPoint(x: center.x + cos(theta) * (petalLen * 0.55), y: center.y + sin(theta) * (petalLen * 0.55))
                let cp1 = CGPoint(x: mid.x + cos(normalAngle) * petalWidth, y: mid.y + sin(normalAngle) * petalWidth)
                let cp2 = CGPoint(x: mid.x - cos(normalAngle) * petalWidth, y: mid.y - sin(normalAngle) * petalWidth)
                petal.addQuadCurve(to: tip, control: cp1)
                petal.addQuadCurve(to: center, control: cp2)
                petal.closeSubpath()

                let fillColor = idx % 2 == 0 ? primaryArcColor.opacity(0.26) : secondaryArcColor.opacity(0.22)
                context.fill(petal, with: .color(fillColor))
                context.stroke(
                    petal,
                    with: .color(primaryArcColor.opacity(0.65)),
                    style: StrokeStyle(lineWidth: LAAStroke.rule, lineJoin: .round)
                )
            }

            // Crisp architectural crosshair and center jewel
            var axis = Path()
            axis.move(to: CGPoint(x: LAASpace.s16, y: center.y))
            axis.addLine(to: CGPoint(x: size.width - LAASpace.s16, y: center.y))
            context.stroke(
                axis,
                with: .color(Color(laa: darkTokens.rule).opacity(0.55)),
                style: StrokeStyle(lineWidth: LAAStroke.rule, dash: [3, 4])
            )

            let coreR = minDim * 0.045
            let coreRect = CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2)
            context.fill(Path(ellipseIn: coreRect), with: .color(Color(laa: lightTokens.bg).opacity(0.9)))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Stepped Hardware Bezel Shape & 1.5pt Transport Icons

private struct LAABGMSteppedNotchShape: Shape {
    enum Edge { case top, bottom }
    let edge: Edge
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = min(cornerRadius, min(rect.width, rect.height) * 0.5)
        let radii: RectangleCornerRadii
        switch edge {
        case .top:
            radii = RectangleCornerRadii(
                topLeading: r,
                bottomLeading: LAARadius.small,
                bottomTrailing: LAARadius.small,
                topTrailing: r
            )
        case .bottom:
            radii = RectangleCornerRadii(
                topLeading: LAARadius.small,
                bottomLeading: r,
                bottomTrailing: r,
                topTrailing: LAARadius.small
            )
        }
        return Path(roundedRect: rect, cornerRadii: radii, style: .continuous)
    }
}

private struct LAABGMTransportGlyph: Shape {
    enum Kind { case previous, play, pause, next }
    let kind: Kind

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()
        switch kind {
        case .previous:
            path.move(to: CGPoint(x: w * 0.22, y: h * 0.24))
            path.addLine(to: CGPoint(x: w * 0.22, y: h * 0.76))
            path.move(to: CGPoint(x: w * 0.78, y: h * 0.24))
            path.addLine(to: CGPoint(x: w * 0.34, y: h * 0.50))
            path.addLine(to: CGPoint(x: w * 0.78, y: h * 0.76))
            path.closeSubpath()
        case .next:
            path.move(to: CGPoint(x: w * 0.78, y: h * 0.24))
            path.addLine(to: CGPoint(x: w * 0.78, y: h * 0.76))
            path.move(to: CGPoint(x: w * 0.22, y: h * 0.24))
            path.addLine(to: CGPoint(x: w * 0.66, y: h * 0.50))
            path.addLine(to: CGPoint(x: w * 0.22, y: h * 0.76))
            path.closeSubpath()
        case .play:
            path.move(to: CGPoint(x: w * 0.30, y: h * 0.20))
            path.addLine(to: CGPoint(x: w * 0.80, y: h * 0.50))
            path.addLine(to: CGPoint(x: w * 0.30, y: h * 0.80))
            path.closeSubpath()
        case .pause:
            path.move(to: CGPoint(x: w * 0.34, y: h * 0.22))
            path.addLine(to: CGPoint(x: w * 0.34, y: h * 0.78))
            path.move(to: CGPoint(x: w * 0.66, y: h * 0.22))
            path.addLine(to: CGPoint(x: w * 0.66, y: h * 0.78))
        }
        return path
    }
}
#endif
