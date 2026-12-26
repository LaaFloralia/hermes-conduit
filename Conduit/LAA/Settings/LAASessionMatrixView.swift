#if LAA_BUILD
import LAAKit
import SwiftUI

/// Settings › Session Matrix: read-only reference of the automatic router
/// outcomes in `LAASessionMSAMatrix`, grouped by the condition they depend on.
/// No dispatch, no live capacity.
struct LAASessionMatrixView: View {
    @Environment(\.pixelLength) private var pixelLength
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Columns widen with the text size so model names do not break inside a word.
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1
    @State private var viewportWidth: CGFloat = 0

    private var k: CGFloat { LAAType.platformScale }
    private var columnWidths: [CGFloat] { [136, 112, 88, 88, 168].map { $0 * k * max(1, textScale) } }
    private var columnGap: CGFloat { LAASpace.s12 * k }
    private var tableWidth: CGFloat {
        columnWidths.reduce(0, +) + columnGap * CGFloat(columnWidths.count - 1)
    }
    private var overflows: Bool { viewportWidth > 0 && viewportWidth < tableWidth }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LAASpace.s16) {
                Text(verbatim: "新しいセッションの選定基準です。担当と推論の強さは依頼の内容で変わります。")
                    .laaTextStyle(.body)
                    .foregroundStyle(LAAColor.text)
                    .fixedSize(horizontal: false, vertical: true)

                Text(verbatim: "Googleの利用枠が切れても、親を別のモデルに切り替えません。ここには現在の残量は表示しません。")
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                if overflows {
                    Text(verbatim: "横にスクロールして全列を確認")
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                        .accessibilityHidden(true)
                }

                ScrollView(.horizontal, showsIndicators: true) {
                    // Fixed columns in plain stacks: `Grid` mis-measured wrapped rows here and overlapped them.
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .center, spacing: columnGap) {
                            headerCell("Task / Tier", width: columnWidths[0])
                            headerCell("Main", width: columnWidths[1])
                            headerCell("Sub", width: columnWidths[2])
                            headerCell("Adviser", width: columnWidths[3])
                            headerCell("Preset", width: columnWidths[4])
                        }
                        .frame(minHeight: 32 * k, alignment: .leading)
                        LAASettingsRule()
                        ForEach(LAASessionMSARoute.allCases) { route in
                            routeHeader(route)
                            LAASettingsRule()
                            ForEach(LAASessionMSAMatrix.rows(for: route)) { row in
                                HStack(alignment: .center, spacing: columnGap) {
                                    caseCell(row, width: columnWidths[0])
                                    bodyCell(row.mainSeat, width: columnWidths[1])
                                    bodyCell(row.subSeat, width: columnWidths[2])
                                    bodyCell(row.adviserSeat, width: columnWidths[3])
                                    presetCell(row, width: columnWidths[4])
                                }
                                .frame(minHeight: 60 * k, alignment: .leading)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(Text(verbatim: accessibilityText(row)))
                                .accessibilityIdentifier("settings.session-matrix.row.\(row.id)")
                                LAASettingsRule()
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minWidth: tableWidth, alignment: .leading)
                    // A container keeps each row's own identifier; without it the table's replaces them all.
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("settings.session-matrix.table")
                }
                .background(
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { viewportWidth = proxy.size.width }
                            .onChange(of: proxy.size.width) { _, width in viewportWidth = width }
                    }
                )

                notesSection
            }
            .padding(.horizontal, LAASpacing.horizontal)
            .padding(.vertical, LAASpace.s16)
        }
        .background(LAAColor.background.ignoresSafeArea())
        .navigationTitle(Text(verbatim: "Session Matrix"))
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("settings.session-matrix.detail")
    }

    private func headerCell(_ title: String, width: CGFloat) -> some View {
        Text(verbatim: title)
            .laaTextStyle(.note)
            .foregroundStyle(LAAColor.secondaryText)
            .frame(width: width, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    /// Kept inside the visible width so the condition reads without scrolling sideways.
    private func routeHeader(_ route: LAASessionMSARoute) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            Text(verbatim: route.routeTitle)
                .laaTextStyle(.section)
                .foregroundStyle(LAAColor.text)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: route.condition)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: viewportWidth > 0 ? min(viewportWidth, tableWidth) : tableWidth, alignment: .leading)
        .padding(.top, LAASpace.s24)
        .padding(.bottom, LAASpace.s8)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("settings.session-matrix.route.\(route.id)")
    }

    private func caseCell(_ row: LAASessionMSARow, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            Text(verbatim: row.caseTitle)
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.text)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: row.tier)
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: width, alignment: .leading)
        .padding(.vertical, LAASpace.s8)
    }

    private func bodyCell(_ text: String, width: CGFloat) -> some View {
        Text(verbatim: text)
            .laaTextStyle(.body)
            .foregroundStyle(LAAColor.text)
            .frame(width: width, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, LAASpace.s8)
    }

    private func presetCell(_ row: LAASessionMSARow, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            Text(verbatim: presetTitle(row.preset))
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.text)
                .fixedSize(horizontal: false, vertical: true)
            if row.preset != LAASessionMSARow.none {
                Text(verbatim: row.preset)
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: width, alignment: .leading)
        .padding(.vertical, LAASpace.s8)
    }

    private func presetTitle(_ id: String) -> String {
        LAASessionMSAMatrix.presetTitles[id] ?? id
    }

    private func accessibilityText(_ row: LAASessionMSARow) -> String {
        [
            row.route.routeTitle,
            row.caseTitle,
            row.tier,
            "Main \(row.mainSeat)",
            "Sub \(row.subSeat)",
            "Adviser \(row.adviserSeat)",
            row.preset == LAASessionMSARow.none
                ? "Preset \(LAASessionMSARow.none)"
                : "Preset \(presetTitle(row.preset)) \(row.preset)",
        ].joined(separator: "、")
    }

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: LAASpace.s12) {
            LAASettingsRule()
            noteBlock(title: "Workers", body: LAASessionMSAMatrix.workersNote)
            noteBlock(title: "Colab", body: LAASessionMSAMatrix.colabNote)
            LAASettingsRule()
            VStack(alignment: .leading, spacing: LAASpace.s8) {
                ForEach(LAASessionMSAMatrix.invariants, id: \.self) { invariant in
                    HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                        Text(verbatim: "・")
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                            .accessibilityHidden(true)
                        Text(verbatim: invariant)
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Text(verbatim: "基準 \(LAASessionMSAMatrix.policyVersion)")
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("settings.session-matrix.policy")
        }
    }

    private func noteBlock(title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: LAASpace.s4) {
            Text(verbatim: title)
                .laaTextStyle(.section)
                .foregroundStyle(LAAColor.text)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: body)
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
#endif
