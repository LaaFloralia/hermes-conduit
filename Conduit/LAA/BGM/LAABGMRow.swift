#if LAA_BUILD
import LAAKit
import SwiftUI

/// Profile settings card row for one-tap Work BGM playback (LAA Official or Lofi Radio).
/// Sits directly on the shared glass settings card (never nested glass, no new card).
struct LAABGMRow: View {
    @ObservedObject var player: LAABGMPlayer
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.laaPalette) private var palette
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaWindowOnScreen) private var windowOnScreen
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @ObservedObject private var appActivity = LAAAppActivity.shared
    @State private var direction = 1
    /// The deck slides out of the row with the first tape and stays while the card is open, so the key that
    /// stopped it can start it again.
    @State private var deckOut = false

    /// The deck needs more of the screen than the card's usual 60%.
    static let cardMaxHeight = 0.74
    private static let deckWidth: CGFloat = 248

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    var body: some View {
        VStack(spacing: 0) {
            row
            if showsDeck, let tape {
                VStack(spacing: -2) {
                    LAABGMCassetteBay(item: tape, state: player.state, progress: progress(tape), direction: direction,
                                      animates: !reduceMotion && scenePhase == .active && appActivity.isVisibleActive && windowOnScreen,
                                      reduceMotion: reduceMotion, width: Self.deckWidth)
                        .contentShape(Rectangle())
                        .onTapGesture { player.toggle(bridge: bridge) }
                        .accessibilityIdentifier("laa.tabbar.bgm.cassette")
                        .zIndex(1)
                    LAABGMDeckKeys(state: player.state, isActive: player.isActive, prefix: "laa.tabbar.bgm", toggleSuffix: "toggle",
                                   reduceMotion: reduceMotion,
                                   onPrevious: { direction = -1; player.previous(bridge: bridge) },
                                   onTogglePlayPause: { player.toggle(bridge: bridge) },
                                   onNext: { direction = 1; player.next(bridge: bridge) })
                }
                .padding(.bottom, LAASpace.s12)
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .clipped()
        .animation(reduceMotion ? .easeInOut(duration: LAAMotionToken.quick)
                       : .spring(response: LAAMotionToken.soft.response, dampingFraction: LAAMotionToken.soft.damping), value: showsDeck)
        .onChange(of: player.isActive, initial: true) { _, active in if active { deckOut = true } }
    }

    private var showsDeck: Bool { player.isActive || deckOut }

    private var tape: LAABGMDeckItem? {
        if player.source == .official {
            let id = player.currentOfficialTrack?.id ?? player.selectedOfficialTrackID
            return (player.officialTracks.first { $0.id == id } ?? player.officialTracks.first).map(LAABGMDeckItem.init(track:))
        }
        return (player.currentStation ?? LAABGMCatalog.stations.first).map(LAABGMDeckItem.init(station:))
    }

    private func progress(_ tape: LAABGMDeckItem) -> Double {
        guard let duration = tape.durationSec, duration > 0.5 else { return 0.5 }
        return min(1, max(0, player.elapsedSeconds.truncatingRemainder(dividingBy: duration) / duration))
    }

    private var row: some View {
        let hit = LAAPlatform.current == .mac ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea
        let iconSize = LAAPlatform.current == .mac ? LAAIconSize.inline : LAAIconSize.row

        return LAASettingsCardRow("Work BGM", icon: .audio) {
            HStack(spacing: LAASpace.s4) {
                trackIndicator
                // With the deck out its own keys do this.
                if !showsDeck { HStack(spacing: 0) {
                    Button {
                        player.next(bridge: bridge)
                    } label: {
                        Image(systemName: "forward.end")
                            .font(.system(size: iconSize, weight: .regular))
                            .foregroundStyle(palette.textMuted)
                            .frame(width: hit, height: hit)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: AppLocalization.string("Next track")))
                    .accessibilityIdentifier("laa.tabbar.bgm.next")
                    .help(Text(verbatim: AppLocalization.string("Next track")))

                    Button {
                        player.toggle(bridge: bridge)
                    } label: {
                        LAAIconImage(
                            player.isActive ? .stop : .play,
                            size: iconSize,
                            selected: player.state == .playing
                        )
                        .foregroundStyle(toggleColor)
                        .opacity(player.state == .loading ? 0.6 : 1)
                        .frame(width: hit, height: hit)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: toggleControlName))
                    .accessibilityIdentifier("laa.tabbar.bgm.toggle")
                    .help(Text(verbatim: toggleControlName))
                } }
            }
            .accessibilityElement(children: .contain)
        }
        .accessibilityIdentifier("laa.tabbar.bgm")
    }

    @ViewBuilder
    private var trackIndicator: some View {
        switch player.state {
        case .idle:
            EmptyView()
        case .loading, .playing:
            if let title = player.currentDisplayTitle {
                Text(verbatim: title)
                    .laaFont(LAAPlatform.current.canvas.small)
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        case .pausedForVoice:
            Text(verbatim: "Paused")
                .laaFont(LAAPlatform.current.canvas.small)
                .foregroundStyle(palette.textMuted)
                .lineLimit(1)
        case .failed:
            HStack(spacing: LAASpace.s4) {
                Text(verbatim: "▲")
                    .foregroundStyle(palette.caution)
                    .accessibilityHidden(true)
                Text(verbatim: "Unavailable")
                    .laaFont(LAAPlatform.current.canvas.small)
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
            }
        }
    }

    private var toggleColor: Color {
        switch player.state {
        case .pausedForVoice:
            return palette.textMuted
        case .idle, .loading, .playing, .failed:
            return palette.accent
        }
    }

    private var toggleControlName: String {
        player.isActive ? "Stop" : "Play"
    }
}
#endif
