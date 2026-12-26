#if LAA_BUILD && DEBUG
import LAAKit
import SwiftUI

/// The reference motions of 2026-12-22, each on its own with the production views
/// (`-LAA_REFERENCE_MOTION parcel|refresh|call|player`, read by `LAAReferenceMotionUITests`). Today's join and the
/// tab bar have full fixtures of their own. No network, microphone or audio.
struct LAAReferenceMotionFixture: View {
    static let launchArgument = "-LAA_REFERENCE_MOTION"

    private var surface: String {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: Self.launchArgument), arguments.indices.contains(index + 1) else { return "" }
        return arguments[index + 1]
    }

    var body: some View {
        // `ConduitApp` sets this for the root view only, and a fixture stands in its place.
        content.environment(\.laaForceReduceMotion,
                            ProcessInfo.processInfo.arguments.contains(LAAMotionCapture.forceReduceMotionArgument))
    }

    @ViewBuilder private var content: some View {
        switch surface {
        case "parcel": Parcel()
        case "refresh": Refresh(staff: .monet)
        case "refresh-veritas": Refresh(staff: .reviewer)
        case "call": Call()
        case "player": Player()
        default: Text(verbatim: "Unknown reference motion")
        }
    }

    private struct Rows: View {
        var body: some View {
            VStack(alignment: .leading, spacing: LAASpace.s24) {
                Text(verbatim: "Chat").laaTextStyle(.title).accessibilityIdentifier("laa.reference.title")
                ForEach(0..<18, id: \.self) { Text(verbatim: "Conversation \($0 + 1)").laaTextStyle(.body) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(LAASpacing.horizontal)
        }
    }

    private struct Parcel: View {
        @State private var dismissed = false
        var body: some View {
            Rows()
                .frame(maxHeight: .infinity, alignment: .top)
                .background(LAAColor.background.ignoresSafeArea())
                .overlay { if !dismissed { LAAParcelLaunch(interrupted: false, dismissed: $dismissed) } }
                .overlay(alignment: .bottom) {
                    Text(verbatim: dismissed ? "open" : "closed").laaTextStyle(.note).opacity(0.02)
                        .accessibilityIdentifier("laa.reference.parcel")
                        .allowsHitTesting(false)
                }
        }
    }

    private struct Refresh: View {
        let staff: LAAStaff
        @State private var count = 0
        var body: some View {
            ScrollView { Rows() }
                .background(LAAColor.background.ignoresSafeArea())
                .laaStaffRefreshable(staff) {
                    try? await Task.sleep(for: .seconds(1.8))
                    count += 1
                }
                .overlay(alignment: .bottomTrailing) {
                    TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                        Text(verbatim: LAAStaffRefreshDebug.trace.joined(separator: ">") + "|\(Int(LAAStaffRefreshDebug.lowest))")
                            .laaTextStyle(.note).accessibilityIdentifier("laa.reference.trace")
                    }
                }
                .overlay(alignment: .bottom) {
                    Text(verbatim: "\(count)").laaTextStyle(.note).accessibilityIdentifier("laa.reference.count")
                }
        }
    }

    private struct Call: View {
        @State private var connecting = true
        var body: some View {
            VStack {
                Spacer()
                LAACallSketchScene(connecting: connecting, height: LAAEmployeeCallView.mascotFrameSize) {
                    StaffMascotView(profile: "laa-monet", name: "Monet", size: LAAEmployeeCallView.mascotSize,
                                    activity: .resting, surface: .call, level: 0)
                        .frame(width: LAAEmployeeCallView.mascotFrameSize, height: LAAEmployeeCallView.mascotFrameSize)
                }
                Text(verbatim: connecting ? "Connecting" : "Connected").accessibilityIdentifier("laa.reference.call")
                Spacer()
                Button { connecting.toggle() } label: { Text(verbatim: connecting ? "Answer" : "Again") }
                    .accessibilityIdentifier("laa.reference.answer")
                    .padding(LAASpace.s32)
            }
            .frame(maxWidth: .infinity)
            .background(LAAColor.background.ignoresSafeArea())
        }
    }

    private struct Player: View {
        @State private var index = 0
        @ObservedObject private var player = LAABGMPlayer.shared
        private var items: [LAABGMDeckItem] {
            LAABGMFixture.isOn ? LAABGMFixture.tracks.map(LAABGMDeckItem.init(track:)) : LAABGMCatalog.stations.map(LAABGMDeckItem.init(station:))
        }
        var body: some View {
            // In a page that scrolls, as in Settings: the sleeves must not take a vertical drag.
            ScrollView {
                VStack {
                    LAABGMNowPlayingCard(player: player, items: items, activeIndex: index, elapsedSeconds: player.elapsedSeconds,
                                         onPrevious: { step(-1) }, onTogglePlayPause: { if LAABGMFixture.isOn { player.toggle() } },
                                         onNext: { step(1) }, onSelectIndex: { index = $0 })
                    Text(verbatim: "\(index)").laaTextStyle(.note).accessibilityIdentifier("laa.reference.track")
                }
                .containerRelativeFrame(.vertical)
                Rows()
            }
            .padding(.horizontal, LAASpacing.horizontal)
            .background(LAAColor.background.ignoresSafeArea())
        }
        private func step(_ by: Int) { index = (index + by + items.count) % items.count }
    }
}
#endif
