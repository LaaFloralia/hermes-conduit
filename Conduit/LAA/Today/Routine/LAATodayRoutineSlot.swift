#if LAA_BUILD
import LAAKit
import SwiftUI

/// Modular state boundary for the Today › ルーティン (Custom Routine) internal tab.
/// Owned extension point for `fup_454d2876fd52`: replaces the legacy standalone Habit tab
/// with custom daily routines inside `Conduit/LAA/Today/Routine/` without modifying `LAATodayView`.
@MainActor final class LAATodayRoutineStore: ObservableObject {
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    /// Flip to `true` in `fup_454d2876fd52` once routine creation is wired.
    var canCreate: Bool { false }

    func refresh(bridge: LAABridgeSession) async {
        // Extension point: fetch custom routine templates and daily checkoffs from Bridge.
        _ = bridge
    }

    func reset() {
        isLoading = false
        errorMessage = nil
    }
}

/// Modular view slot for Today › ルーティン (`fup_454d2876fd52`).
struct LAATodayRoutineView: View {
    @ObservedObject var store: LAATodayRoutineStore
    let createID: Int
    let onCreateConsumed: () -> Void
    let onConnect: () -> Void

    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.laaDesktop) private var desktop

    var body: some View {
        Group {
            if desktop {
                LAAMacListDetail(listWidth: 440) {
                    slotBody
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(LAAColor.background)
                } detail: {
                    LAAMacEmptyDetail(symbol: "repeat", title: "カスタムルーティンの管理枠です。")
                }
            } else {
                ScrollView(.vertical) {
                    slotBody
                }
            }
        }
        .onChange(of: createID) { _, value in
            guard value > 0 else { return }
            onCreateConsumed()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.routine.root")
    }

    private var slotBody: some View {
        VStack(alignment: .leading, spacing: LAASpace.s24) {
            VStack(alignment: .leading, spacing: LAASpace.s8) {
                LAAIconImage(.routine, size: LAAIconSize.tab)
                    .foregroundStyle(LAAColor.link)
                    .accessibilityHidden(true)
                Text(verbatim: LAACopy.Today.sectionRoutine)
                    .laaTextStyle(.heading)
                    .foregroundStyle(LAAColor.text)
                Text(verbatim: "朝・昼・夜のカスタムルーティンと今日の進み具合を整理します。")
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
            }
            .padding(.top, LAASpace.s16)

            Rectangle()
                .fill(LAAColor.separator)
                .frame(height: LAAStroke.rule)

            VStack(alignment: .leading, spacing: LAASpace.s12) {
                routineBlockRow(label: "朝のルーティン", detail: "—")
                Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                routineBlockRow(label: "夜のルーティン", detail: "—")
            }

            if bridge.status != .paired {
                Button(action: onConnect) {
                    Text(verbatim: LAACopy.pairingTitle)
                }
                .laaButton(.secondary)
                .accessibilityIdentifier("laa.today.routine.connect")
            }
        }
        .padding(.horizontal, desktop ? LAASpacing.horizontal : 0)
        .padding(.vertical, LAASpace.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func routineBlockRow(label: String, detail: String) -> some View {
        HStack {
            Text(verbatim: label)
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.text)
            Spacer(minLength: LAASpace.s8)
            Text(verbatim: detail)
                .laaTextStyle(.body)
                .monospacedDigit()
                .foregroundStyle(LAAColor.secondaryText)
        }
        .frame(minHeight: LAASpacing.minimumRowHeight)
    }
}
#endif
