#if LAA_BUILD
import LAAKit
import SwiftUI

/// Modular state boundary for the Today › 支払い (Payments / Subscriptions) internal tab.
/// Owned extension point for `fup_b7accf1be938`: implement Bridge loading, recurring payment
/// models, and creation inside `Conduit/LAA/Today/Payments/` without modifying `LAATodayView`.
@MainActor final class LAATodayPaymentsStore: ObservableObject {
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?

    /// Flip to `true` in `fup_b7accf1be938` once payment creation is wired.
    var canCreate: Bool { false }

    func refresh(bridge: LAABridgeSession) async {
        // Extension point: fetch recurring payments & subscriptions from Bridge.
        _ = bridge
    }

    func reset() {
        isLoading = false
        errorMessage = nil
    }
}

/// Modular view slot for Today › 支払い (`fup_b7accf1be938`).
struct LAATodayPaymentsView: View {
    @ObservedObject var store: LAATodayPaymentsStore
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
                    LAAMacEmptyDetail(symbol: "creditcard", title: "支払いとサブスクリプションの管理枠です。")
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
        .accessibilityIdentifier("laa.today.payments.root")
    }

    private var slotBody: some View {
        VStack(alignment: .leading, spacing: LAASpace.s24) {
            VStack(alignment: .leading, spacing: LAASpace.s8) {
                LAAIconImage(.chart, size: LAAIconSize.tab)
                    .foregroundStyle(LAAColor.link)
                    .accessibilityHidden(true)
                Text(verbatim: LAACopy.Today.sectionPayments)
                    .laaTextStyle(.heading)
                    .foregroundStyle(LAAColor.text)
                Text(verbatim: "定期支払い・サブスクリプションの次回引き落としと月額をまとめて確認します。")
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
            }
            .padding(.top, LAASpace.s16)

            Rectangle()
                .fill(LAAColor.separator)
                .frame(height: LAAStroke.rule)

            VStack(alignment: .leading, spacing: LAASpace.s12) {
                summaryPlaceholderRow(label: "今月の予定", detail: "—")
                Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                summaryPlaceholderRow(label: "直近の引き落とし", detail: "—")
            }

            if bridge.status != .paired {
                Button(action: onConnect) {
                    Text(verbatim: LAACopy.pairingTitle)
                }
                .laaButton(.secondary)
                .accessibilityIdentifier("laa.today.payments.connect")
            }
        }
        .padding(.horizontal, desktop ? LAASpacing.horizontal : 0)
        .padding(.vertical, LAASpace.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func summaryPlaceholderRow(label: String, detail: String) -> some View {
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
