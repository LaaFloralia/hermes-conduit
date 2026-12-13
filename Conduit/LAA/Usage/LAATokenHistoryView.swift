#if LAA_BUILD
import SwiftUI
import LAAKit

@MainActor
final class LAATokenHistoryState: ObservableObject {
    @Published private(set) var refreshing = false
    @Published private(set) var failed = false
    @Published private(set) var snapshot: LAATokenHistory?
    private(set) var revision: Int?

    init() {}

    #if DEBUG
    init(snapshot: LAATokenHistory?, revision: Int = 0) {
        self.snapshot = snapshot
        self.revision = snapshot == nil ? nil : revision
    }
    #endif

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

/// Prominent Total Token counter placed at the very top of Usage so cumulative,
/// 1-year, last-year (2025), monthly and weekly totals are visible immediately
/// upon opening Usage without switching tabs first.
struct LAATokenHeroCard: View {
    @ObservedObject var history: LAATokenHistoryState
    let evaluatedAt: Date
    @Binding var showingHistory: Bool
    @Binding var selectedInterval: LAATokenHistory.Interval
    @EnvironmentObject private var bridge: LAABridgeSession
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var numberSize = LAAType.canvas.number * LAAType.platformScale

    var body: some View {
        let tokens = LAAComponentToken.ProviderCard.self
        VStack(alignment: .leading, spacing: tokens.gap) {
            if let snapshot = history.snapshot, let hero = snapshot.heroSummary(now: evaluatedAt) {
                headerRow(from: hero.cumulative.from, tokens: tokens)
                heroAmount(hero.cumulative)
                if history.failed || snapshot.stale == true {
                    Text(verbatim: "更新できないため、前回の集計を表示しています。")
                        .laaFont(tokens.windowLabel)
                        .foregroundStyle(LAAColor.caution)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Rectangle().fill(LAAColor.separator).frame(height: 1)
                metricGrid(hero.metrics, tokens: tokens)
            } else if history.failed {
                headerRow(from: nil, tokens: tokens)
                Text(verbatim: "履歴を読み込めません。接続を確認して再試行してください。")
                    .laaFont(tokens.windowLabel)
                    .foregroundStyle(LAAColor.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else if history.snapshot?.status == "ready" {
                headerRow(from: nil, tokens: tokens)
                Text(verbatim: "集計できる使用記録がありません。")
                    .laaFont(tokens.windowLabel)
                    .foregroundStyle(LAAColor.secondaryText)
            } else if history.refreshing || history.snapshot?.status == "building" {
                headerRow(from: nil, tokens: tokens)
                HStack(spacing: LAASpace.s8) {
                    LAALoadingDots()
                    Text(verbatim: "使用記録を集計中です。")
                        .laaFont(tokens.windowLabel)
                        .foregroundStyle(LAAColor.secondaryText)
                }
            } else {
                headerRow(from: nil, tokens: tokens)
                Text(verbatim: "—")
                    .font(LAAType.display(numberSize))
                    .foregroundStyle(LAAColor.secondaryText)
                    .accessibilityLabel(Text(verbatim: "累計トークン 読込中"))
            }
        }
        .padding(tokens.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: tokens.radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: tokens.radius, style: .continuous)
                .strokeBorder(LAAColor.separator, lineWidth: tokens.outline)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.usage.tokens.hero")
    }

    private func headerRow(from: String?, tokens: LAAComponentToken.ProviderCard.Type) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                    Text(verbatim: "累計トークン")
                        .laaFont(tokens.headerName, weight: .medium)
                        .foregroundStyle(LAAColor.text)
                        .accessibilityAddTraits(.isHeader)
                    if let from {
                        Text(verbatim: from)
                            .laaFont(tokens.windowLabel)
                            .monospacedDigit()
                            .foregroundStyle(LAAColor.secondaryText)
                    }
                }
                Spacer(minLength: LAASpace.s8)
                detailToggle(tokens: tokens)
            }
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                    Text(verbatim: "累計トークン")
                        .laaFont(tokens.headerName, weight: .medium)
                        .foregroundStyle(LAAColor.text)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    detailToggle(tokens: tokens)
                }
                if let from {
                    Text(verbatim: from)
                        .laaFont(tokens.windowLabel)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                }
            }
        }
    }

    @ViewBuilder private func detailToggle(tokens: LAAComponentToken.ProviderCard.Type) -> some View {
        if !showingHistory {
            Button {
                showingHistory = true
            } label: {
                Text(verbatim: "内訳")
                    .laaFont(tokens.windowLabel, weight: .medium)
                    .foregroundStyle(LAAColor.link)
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "トークン内訳を開く"))
            .accessibilityIdentifier("laa.usage.tokens.open")
        } else if let time = history.snapshot?.timestamp {
            Text(verbatim: time)
                .laaFont(tokens.windowLabel)
                .monospacedDigit()
                .foregroundStyle(LAAColor.secondaryText)
                .lineLimit(1)
        }
    }

    private func heroAmount(_ total: LAATokenHistory.Amount) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                Text(verbatim: total.number)
                    .font(LAAType.display(numberSize))
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.link)
                    .textSelection(.enabled)
                Text(verbatim: "トークン")
                    .laaTextStyle(.body)
                    .foregroundStyle(LAAColor.secondaryText)
            }.fixedSize()
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                Text(verbatim: total.number)
                    .font(LAAType.display(numberSize))
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.link)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .textSelection(.enabled)
                Text(verbatim: "トークン")
                    .laaTextStyle(.body)
                    .foregroundStyle(LAAColor.secondaryText)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: total.exact))
        .accessibilityIdentifier("laa.usage.tokens.total")
    }

    private func metricGrid(_ metrics: [LAATokenHistory.HeroMetric], tokens: LAAComponentToken.ProviderCard.Type) -> some View {
        let columns: Int = {
            if typeSize.isAccessibilitySize { return 1 }
            return sizeClass == .regular ? 4 : 2
        }()
        return Grid(alignment: .topLeading, horizontalSpacing: tokens.windowColumnGap, verticalSpacing: LAASpace.s12) {
            ForEach(Array(stride(from: 0, to: metrics.count, by: columns)), id: \.self) { start in
                GridRow {
                    ForEach(metrics[start..<min(start + columns, metrics.count)]) { metric in
                        Button {
                            selectedInterval = metric.interval
                            showingHistory = true
                        } label: {
                            VStack(alignment: .leading, spacing: LAASpace.s4) {
                                Text(verbatim: metric.label)
                                    .laaFont(tokens.windowLabel)
                                    .foregroundStyle(LAAColor.secondaryText)
                                    .lineLimit(1)
                                Text(verbatim: metric.valueText)
                                    .laaFont(metric.amount == nil ? tokens.windowValue : tokens.headerName,
                                             weight: metric.amount == nil ? .regular : .semibold)
                                    .monospacedDigit()
                                    .foregroundStyle(metric.amount == nil ? LAAColor.secondaryText : LAAColor.text)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text(verbatim: metric.label))
                        .accessibilityValue(Text(verbatim: metric.accessibilityValue))
                        .accessibilityIdentifier("laa.usage.tokens.hero.\(metric.id)")
                    }
                    if columns > 1, start + columns > metrics.count {
                        ForEach(0..<(start + columns - metrics.count), id: \.self) { _ in
                            Color.clear.frame(height: 0).gridCellUnsizedAxes([.vertical])
                        }
                    }
                }
            }
        }
    }
}

struct LAATokenHistoryView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var history: LAATokenHistoryState
    @Binding var interval: LAATokenHistory.Interval
    var showsHeaderSummary: Bool = false
    @EnvironmentObject private var bridge: LAABridgeSession
    @State private var expanded: String?
    @ScaledMetric(relativeTo: .largeTitle) private var numberSize = LAAType.canvas.number * LAAType.platformScale

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpacing.section) {
            if history.snapshot == nil && history.revision != bridge.revision {
                LAALoadingDots()
            } else if let snapshot = history.snapshot, let total = snapshot.total {
                if showsHeaderSummary {
                    summary(snapshot, total: total)
                }
                providersCard(snapshot.providers ?? [])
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

    private func providersCard(_ values: [LAATokenHistory.Provider]) -> some View {
        let tokens = LAAComponentToken.ProviderCard.self
        return VStack(alignment: .leading, spacing: tokens.gap) {
            Text(verbatim: "サービス別累計")
                .laaFont(tokens.headerName, weight: .medium)
                .foregroundStyle(LAAColor.text)
                .accessibilityAddTraits(.isHeader)
            providers(values, showDates: true)
        }
        .padding(tokens.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: tokens.radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: tokens.radius, style: .continuous)
                .strokeBorder(LAAColor.separator, lineWidth: tokens.outline)
                .allowsHitTesting(false)
        }
    }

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
            note("端末とAPIの記録を集計。トークン数を公開しないWebチャット利用や、プランを特定できない利用、記録のない年（2025年等）は推測せず含みません。")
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
