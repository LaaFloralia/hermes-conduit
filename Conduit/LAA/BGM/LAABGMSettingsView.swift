#if LAA_BUILD
import LAAKit
import SwiftUI

/// Settings › Work BGM page for configuring LAA Official dopamine-focus BGM tracks,
/// Lofi Radio streams, loop mode, and playback volume.
struct LAABGMSettingsView: View {
    @ObservedObject var player: LAABGMPlayer = .shared
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.laaPalette) private var palette

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LAASpacing.section) {
                playbackSection
                if player.source == .official {
                    officialTracksSection
                } else {
                    lofiStationsSection
                }
            }
            .padding(.horizontal, LAASpacing.horizontal)
            .padding(.vertical, LAASpacing.x4)
        }
        .background(LAAColor.background.ignoresSafeArea())
        .navigationTitle(Text(verbatim: "Work BGM"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: bridge.revision) {
            if bridge.status == .paired {
                await player.refreshCatalog(bridge: bridge)
            }
        }
    }

    // MARK: - Playback controls

    private var playbackSection: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            LAASectionHeader("Playback")
            deckCard
            LAAListSurface {
                sourceRow
                if player.source == .official {
                    LAAListDivider()
                    loopModeRow
                }
                LAAListDivider()
                volumeRow
            }
            Text(verbatim: "LAA公式BGMは長時間の作業向けに音量を自動調整（-2 dB）しています。通話・音声入力・読み上げが始まると自動で一時停止します。")
                .laaFont(LAAPlatform.current.canvas.small)
                .foregroundStyle(palette.textMuted)
                .padding(.horizontal, LAASpace.s4)
        }
    }

    private var deckCard: some View {
        let deckItems: [LAABGMDeckItem] = player.source == .official
            ? player.officialTracks.map(LAABGMDeckItem.init(track:))
            : LAABGMCatalog.stations.map(LAABGMDeckItem.init(station:))
        let activeIdx: Int = {
            if player.source == .official {
                let targetID = player.currentOfficialTrack?.id ?? player.selectedOfficialTrackID
                if let targetID, let idx = player.officialTracks.firstIndex(where: { $0.id == targetID }) {
                    return idx
                }
                return 0
            } else {
                if let currentID = player.currentStation?.id,
                   let idx = LAABGMCatalog.stations.firstIndex(where: { $0.id == currentID }) {
                    return idx
                }
                return 0
            }
        }()
        return LAABGMNowPlayingCard(
            player: player,
            items: deckItems,
            activeIndex: activeIdx,
            elapsedSeconds: player.elapsedSeconds,
            onPrevious: { player.previous(bridge: bridge) },
            onTogglePlayPause: { player.toggle(bridge: bridge) },
            onNext: { player.next(bridge: bridge) },
            onSelectIndex: { idx in
                if player.source == .official {
                    guard player.officialTracks.indices.contains(idx) else { return }
                    player.selectOfficialTrack(player.officialTracks[idx], bridge: bridge, playImmediately: true)
                } else {
                    guard LAABGMCatalog.stations.indices.contains(idx) else { return }
                    player.selectStation(LAABGMCatalog.stations[idx])
                }
            }
        )
    }

    private var nowPlayingRow: some View {
        let hit = LAAPlatform.current == .mac ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea
        let iconSize = LAAPlatform.current == .mac ? LAAIconSize.inline : LAAIconSize.row

        return LAAListRow {
            HStack(spacing: LAASpace.s12) {
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: statusTitle)
                        .laaFont(LAAPlatform.current.canvas.body, weight: .medium)
                        .foregroundStyle(palette.text)
                        .lineLimit(1)
                    if let subtitle = statusSubtitle {
                        Text(verbatim: subtitle)
                            .laaFont(LAAPlatform.current.canvas.small)
                            .foregroundStyle(statusSubtitleColor)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: LAASpace.s8)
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
                    .accessibilityIdentifier("laa.settings.bgm.next")

                    Button {
                        player.toggle(bridge: bridge)
                    } label: {
                        LAAIconImage(
                            player.isActive ? .stop : .play,
                            size: iconSize,
                            selected: player.state == .playing
                        )
                        .foregroundStyle(player.state == .pausedForVoice ? palette.textMuted : palette.accent)
                        .opacity(player.state == .loading ? 0.6 : 1)
                        .frame(width: hit, height: hit)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: player.isActive ? "Stop" : "Play"))
                    .accessibilityIdentifier("laa.settings.bgm.toggle")
                }
            }
        }
    }

    private var sourceRow: some View {
        LAAListRow {
            HStack(spacing: LAASpace.s12) {
                Text(verbatim: "Source")
                    .laaFont(LAAPlatform.current.canvas.body)
                    .foregroundStyle(palette.text)
                Spacer(minLength: LAASpace.s8)
                Picker(selection: Binding(
                    get: { player.source },
                    set: { next in
                        Haptics.selection()
                        player.setSource(next, bridge: bridge)
                    }
                )) {
                    ForEach(LAABGMSource.allCases) { item in
                        Text(verbatim: item.displayName).tag(item)
                    }
                } label: {
                    Text(verbatim: "Source")
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .tint(LAAColor.link)
                .accessibilityIdentifier("laa.settings.bgm.source")
            }
        }
    }

    private var loopModeRow: some View {
        LAAListRow {
            HStack(spacing: LAASpace.s12) {
                Text(verbatim: "Loop")
                    .laaFont(LAAPlatform.current.canvas.body)
                    .foregroundStyle(palette.text)
                Spacer(minLength: LAASpace.s8)
                Picker(selection: Binding(
                    get: { player.loopMode },
                    set: { next in
                        Haptics.selection()
                        player.setLoopMode(next, bridge: bridge)
                    }
                )) {
                    ForEach(LAABGMLoopMode.allCases) { mode in
                        Text(verbatim: mode.displayName).tag(mode)
                    }
                } label: {
                    Text(verbatim: "Loop")
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .tint(LAAColor.link)
                .accessibilityIdentifier("laa.settings.bgm.loop")
            }
        }
    }

    private var volumeRow: some View {
        LAAListRow {
            VStack(alignment: .leading, spacing: LAASpace.s8) {
                HStack(spacing: LAASpace.s8) {
                    Text(verbatim: "Volume")
                        .laaFont(LAAPlatform.current.canvas.body)
                        .foregroundStyle(palette.text)
                    Spacer(minLength: LAASpace.s8)
                    Text(verbatim: "\(Int((player.volume * 100).rounded()))%")
                        .laaFont(LAAPlatform.current.canvas.small)
                        .monospacedDigit()
                        .foregroundStyle(palette.textMuted)
                }
                Slider(value: $player.volume, in: 0...1, step: 0.05)
                    .tint(palette.accent)
                    .accessibilityLabel(Text(verbatim: "Volume"))
                    .accessibilityIdentifier("laa.settings.bgm.volume")
            }
        }
    }

    // MARK: - LAA Official tracks

    private var officialTracksSection: some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            HStack(spacing: LAASpace.s8) {
                LAASectionHeader("LAA Official")
                Spacer(minLength: 0)
                if bridge.status == .paired {
                    Button {
                        Task { await player.refreshCatalog(bridge: bridge) }
                    } label: {
                        Text(verbatim: player.isRefreshingCatalog ? "Syncing" : "Sync")
                            .laaFont(LAAPlatform.current.canvas.small, weight: .medium)
                            .foregroundStyle(palette.accent)
                            .laaControlHitTarget()
                    }
                    .buttonStyle(.plain)
                    .disabled(player.isRefreshingCatalog)
                    .accessibilityIdentifier("laa.settings.bgm.sync")
                }
            }

            if player.officialTracks.isEmpty {
                LAAListSurface {
                    LAAListRow {
                        VStack(alignment: .leading, spacing: LAASpace.s4) {
                            Text(verbatim: player.catalogError ?? emptyOfficialMessage)
                                .laaFont(LAAPlatform.current.canvas.small)
                                .foregroundStyle(palette.textMuted)
                        }
                    }
                }
            } else {
                LAAListSurface {
                    ForEach(Array(player.officialTracks.enumerated()), id: \.element.id) { index, track in
                        if index > 0 { LAAListDivider() }
                        officialTrackRow(track)
                    }
                }
            }
        }
    }

    private func officialTrackRow(_ track: LAABGMOfficialTrack) -> some View {
        let isCurrent = player.currentOfficialTrack?.id == track.id && player.isActive
        let isSelected = player.selectedOfficialTrackID == track.id
        let cached = player.isTrackCached(track)

        return LAAListRow(action: {
            Haptics.selection()
            if isCurrent {
                player.stop()
            } else {
                player.selectOfficialTrack(track, bridge: bridge, playImmediately: true)
            }
        }) {
            HStack(spacing: LAASpace.s12) {
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    HStack(spacing: LAASpace.s8) {
                        Text(verbatim: track.title)
                            .laaFont(LAAPlatform.current.canvas.body, weight: isCurrent || isSelected ? .semibold : .regular)
                            .foregroundStyle(isCurrent ? palette.accent : palette.text)
                            .lineLimit(1)
                        if let titleJa = track.titleJa, !titleJa.isEmpty {
                            Text(verbatim: titleJa)
                                .laaFont(LAAPlatform.current.canvas.small)
                                .foregroundStyle(palette.textMuted)
                                .lineLimit(1)
                        }
                    }
                    if let meta = track.technicalBadgeText {
                        Text(verbatim: cached ? "\(meta) · Cached" : meta)
                            .laaFont(LAAPlatform.current.canvas.small)
                            .foregroundStyle(palette.textMuted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: LAASpace.s8)
                if isCurrent {
                    Text(verbatim: player.state == .loading ? "Loading" : "Playing")
                        .laaFont(LAAPlatform.current.canvas.small, weight: .medium)
                        .foregroundStyle(palette.accent)
                } else if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: LAAIconSize.inline, weight: .regular))
                        .foregroundStyle(palette.accent)
                        .accessibilityHidden(true)
                }
            }
        }
        .accessibilityIdentifier("laa.settings.bgm.track.\(track.id)")
    }

    // MARK: - Lofi Radio stations

    private var lofiStationsSection: some View {
        VStack(alignment: .leading, spacing: LAASpace.s8) {
            LAASectionHeader("Lofi Radio")
            LAAListSurface {
                ForEach(Array(LAABGMCatalog.stations.enumerated()), id: \.element.id) { index, station in
                    if index > 0 { LAAListDivider() }
                    lofiStationRow(station)
                }
            }
        }
    }

    private func lofiStationRow(_ station: LAABGMStation) -> some View {
        let isCurrent = player.currentStation?.id == station.id && player.isActive
        return LAAListRow(action: {
            Haptics.selection()
            if isCurrent {
                player.stop()
            } else {
                player.selectStation(station)
            }
        }) {
            HStack(spacing: LAASpace.s12) {
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: station.name)
                        .laaFont(LAAPlatform.current.canvas.body, weight: isCurrent ? .semibold : .regular)
                        .foregroundStyle(isCurrent ? palette.accent : palette.text)
                        .lineLimit(1)
                    Text(verbatim: station.broadcaster)
                        .laaFont(LAAPlatform.current.canvas.small)
                        .foregroundStyle(palette.textMuted)
                        .lineLimit(1)
                }
                Spacer(minLength: LAASpace.s8)
                if isCurrent {
                    Text(verbatim: player.state == .loading ? "Loading" : "Playing")
                        .laaFont(LAAPlatform.current.canvas.small, weight: .medium)
                        .foregroundStyle(palette.accent)
                }
            }
        }
        .accessibilityIdentifier("laa.settings.bgm.station.\(station.id)")
    }

    // MARK: - Status helpers

    private var statusTitle: String {
        if let title = player.currentDisplayTitle, player.isActive {
            return title
        }
        return player.source.displayName
    }

    private var statusSubtitle: String? {
        switch player.state {
        case .idle:
            return "Idle"
        case .loading:
            return "Loading"
        case .playing:
            return player.currentDisplaySubtitle ?? "Playing"
        case .pausedForVoice:
            return "Paused"
        case .failed:
            return "▲ Unavailable"
        }
    }

    private var statusSubtitleColor: Color {
        player.state == .failed ? palette.caution : palette.textMuted
    }

    private var emptyOfficialMessage: String {
        if bridge.status == .paired {
            return "LAA公式BGMの曲が見つかりません。Syncを押すか、Lofi Radioに切替えて再生できます。"
        }
        return "Macに接続すると、LAA公式の作業用BGMを読み込めます。"
    }
}
#endif
