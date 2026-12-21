#if LAA_BUILD
import LAAKit
import SwiftUI

/// Profile settings card row for one-tap Work BGM playback (LAA Official or Lofi Radio).
/// Sits directly on the shared glass settings card (never nested glass, no new card).
struct LAABGMRow: View {
    @ObservedObject var player: LAABGMPlayer
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.laaPalette) private var palette

    var body: some View {
        let hit = LAAPlatform.current == .mac ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea
        let iconSize = LAAPlatform.current == .mac ? LAAIconSize.inline : LAAIconSize.row

        LAASettingsCardRow("Work BGM", icon: .audio) {
            HStack(spacing: LAASpace.s4) {
                trackIndicator
                HStack(spacing: 0) {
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
                }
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
