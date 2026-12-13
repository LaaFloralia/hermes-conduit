#if LAA_BUILD
import SwiftUI
import LAAKit

@MainActor
final class LAATokenHistoryState: ObservableObject {
    @Published private(set) var refreshing = false
    @Published private(set) var failed = false
    @Published private(set) var snapshot: LAATokenHistory?
    private(set) var revision: Int?

    func refresh(_ bridge: LAABridgeSession) async {
        let scope = bridge.revision
        if scope != revision {
            revision = scope
            snapshot = nil
            failed = false
            refreshing = false
        }
        guard bridge.status == .paired, !refreshing else { return }
        refreshing = true
        defer { if revision == scope { refreshing = false } }
        do {
            let result: LAATokenHistory = try await bridge.read("/v1/usage/history")
            guard scope == bridge.revision, scope == revision, !Task.isCancelled else { return }
            failed = result.status != "ready" && result.status != "building"
            if !failed { snapshot = result }
        } catch {
            if scope == revision && !Task.isCancelled { failed = true }
        }
    }
}

struct LAAUsageTabs: View {
    @Binding var showingHistory: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        LAASegmentedBar(selection: $showingHistory, items: [
            .init(id: false, label: "Live"), .init(id: true, label: "Tokens")
        ])
        .transaction { if reduceMotion { $0.animation = nil } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.usage.tabs")
    }
}

struct LAATokenHistoryView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var history: LAATokenHistoryState
    @EnvironmentObject private var bridge: LAABridgeSession
    @State private var interval = LAATokenHistory.Interval.month
    @State private var expanded: String?
    @ScaledMetric(relativeTo: .largeTitle) private var numberSize = LAAType.canvas.number * LAAType.platformScale

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpacing.section) {
            if history.revision != bridge.revision {
                LAALoadingDots()
            } else if let snapshot = history.snapshot, let total = snapshot.total {
                summary(snapshot, total: total)
                providers(snapshot.providers ?? [], showDates: true)
                series(snapshot)
                coverage(snapshot)
            } else if history.failed {
                note("履歴を読み込めません。接続を確認して再試行してください。")
            } else if history.snapshot?.status == "ready" {
                note("集計できる使用記録がありません。")
            } else {
                LAALoadingDots()
                note("使用記録を集計中です。")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(LAAColor.text)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.usage.tokens")
    }

    private func summary(_ snapshot: LAATokenHistory, total: LAATokenHistory.Amount) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            note("確認できた累計（下限）　" + total.from)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: LAASpacing.x2) {
                    amount(total)
                    unit
                }.fixedSize()
                VStack(alignment: .leading, spacing: LAASpacing.x1) {
                    amount(total).lineLimit(1).minimumScaleFactor(0.6)
                    unit
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: total.exact))
            .accessibilityIdentifier("laa.usage.tokens.total")
            if history.failed || snapshot.stale == true {
                note("更新できないため、前回の集計を表示しています。")
            }
        }
    }

    private func amount(_ total: LAATokenHistory.Amount) -> some View {
        Text(verbatim: total.number).font(LAAType.display(numberSize)).monospacedDigit()
            .foregroundStyle(LAAColor.link).textSelection(.enabled)
    }

    private var unit: some View { Text(verbatim: "トークン").laaTextStyle(.body) }

    private func providers(_ values: [LAATokenHistory.Provider], showDates: Bool) -> some View {
        VStack(alignment: .leading, spacing: LAASpacing.x3) {
            ForEach(values) { provider in
                let name = VStack(alignment: .leading, spacing: LAASpacing.x1) {
                    Text(verbatim: provider.name).laaTextStyle(.body)
                    if showDates, let value = provider.usage { note(value.from) }
                }
                let value = Text(verbatim: provider.usage?.number ?? "—")
                    .laaTextStyle(.body).monospacedDigit().fontWeight(.medium)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: LAASpacing.x3) {
                        name.fixedSize()
                        Spacer(minLength: 0)
                        value.fixedSize()
                    }
                    VStack(alignment: .leading, spacing: LAASpacing.x1) { name; value }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: provider.name))
                .accessibilityValue(Text(verbatim: provider.usage.map { (showDates ? $0.from + " " : "") + $0.exact } ?? "記録なし"))
            }
        }
    }

    private func series(_ snapshot: LAATokenHistory) -> some View {
        let rows = snapshot.periods?[interval] ?? []
        let peak = rows.map(\.total.total).max() ?? 1
        return VStack(alignment: .leading, spacing: LAASpacing.x3) {
            LAASegmentedBar(selection: $interval, items: LAATokenHistory.Interval.allCases.map {
                .init(id: $0, label: $0.rawValue)
            })
            .transaction { if reduceMotion { $0.animation = nil } }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("laa.usage.tokens.period")
            .onChange(of: interval) { _, _ in expanded = nil }
            if rows.isEmpty { note("この単位で集計できる記録はありません。") }
            ForEach(rows) { row in
                let open = expanded == row.start
                Button { expanded = open ? nil : row.start } label: {
                    VStack(alignment: .leading, spacing: LAASpacing.x2) {
                        let date = Text(verbatim: interval.label(row.start)).laaTextStyle(.body)
                        let value = HStack(spacing: LAASpacing.x2) {
                            Text(verbatim: row.total.number).laaTextStyle(.body).fontWeight(.medium)
                            Image(systemName: open ? "chevron.up" : "chevron.down")
                                .laaTextStyle(.note).foregroundStyle(LAAColor.link)
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack { date.fixedSize(); Spacer(); value.fixedSize() }
                            VStack(alignment: .leading) { date; value }
                        }.monospacedDigit()
                        GeometryReader { proxy in
                            Rectangle().fill(LAAColor.link)
                                .frame(width: proxy.size.width * CGFloat(row.total.total) / CGFloat(max(peak, 1)))
                        }.frame(height: LAASpacing.x1)
                    }
                    .frame(minHeight: LAASpacing.minimumTouchTarget).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: interval.label(row.start)))
                .accessibilityValue(Text(verbatim: row.total.exact + (open ? "、展開中" : "")))
                .accessibilityIdentifier("laa.usage.tokens.\(row.start)")
                if open {
                    providers(row.providers, showDates: false).padding(.leading, LAASpacing.x4)
                }
            }
            if let unplaced = snapshot.unplaced?[interval], unplaced > 0 {
                note("期間をまたぐ\(unplaced.formatted())トークンは、内訳に分けず累計に含めています。")
            }
        }
    }

    private func coverage(_ snapshot: LAATokenHistory) -> some View {
        let gaps = snapshot.coverage ?? []
        return VStack(alignment: .leading, spacing: LAASpacing.x2) {
            note("端末とAPIの記録を集計。記録のないWeb利用や、プランを特定できない利用は含みません。")
            if gaps.contains("api") || gaps.contains("archive") {
                note("一部のAPIまたは保管記録は未反映です。")
            }
            if gaps.contains("source") {
                note("重複の疑いがある記録や不完全な記録は除外しています。")
            }
            note("日本時間・月曜始まり。記録のある期間のみ表示します。")
            if let time = snapshot.timestamp { note(time) }
        }
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }
}
#endif
