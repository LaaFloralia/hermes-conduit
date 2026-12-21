#if LAA_BUILD
import LAAKit
import SwiftUI

/// Settings › Session Matrix: read-only reference of the five automatic
/// router outcomes (`planRoute` at `ed8787fbf`). No dispatch, no live capacity.
struct LAASessionMatrixView: View {
    @Environment(\.pixelLength) private var pixelLength
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var viewportWidth: CGFloat = 0

    private var k: CGFloat { LAAType.platformScale }
    private var columnWidths: [CGFloat] { [112, 88, 88, 88, 136].map { $0 * k } }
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

                Text(verbatim: "上位の判定を優先。補助担当は実行時の役割で変わります。")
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
                    Grid(alignment: .leading, horizontalSpacing: columnGap, verticalSpacing: 0) {
                        GridRow {
                            headerCell("Task / Tier", width: columnWidths[0])
                            headerCell("Main", width: columnWidths[1])
                            headerCell("Sub", width: columnWidths[2])
                            headerCell("Adviser", width: columnWidths[3])
                            headerCell("Preset", width: columnWidths[4])
                        }
                        .frame(minHeight: 32 * k, alignment: .leading)
                        GridRow {
                            LAASettingsRule().gridCellColumns(5)
                        }
                        ForEach(LAASessionMSAMatrix.rows) { row in
                            GridRow {
                                bodyCell(row.caseTitle, width: columnWidths[0])
                                bodyCell(row.mainSeat, width: columnWidths[1])
                                bodyCell(row.subSeat, width: columnWidths[2])
                                bodyCell(row.adviserSeat, width: columnWidths[3])
                                presetCell(row, width: columnWidths[4])
                            }
                            .frame(minHeight: 60 * k, alignment: .leading)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(verbatim: accessibilityText(row)))
                            .accessibilityIdentifier("settings.session-matrix.row.\(row.id)")
                            GridRow {
                                LAASettingsRule().gridCellColumns(5)
                            }
                        }
                    }
                    .frame(minWidth: tableWidth, alignment: .leading)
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
            Text(verbatim: row.preset)
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: width, alignment: .leading)
        .padding(.vertical, LAASpace.s8)
    }

    private func presetTitle(_ id: String) -> String {
        switch id {
        case "preset-helium-ds1214": return "Standard"
        case "preset-helium-astra": return "Design & Astra"
        case "preset-neon-ds1214": return "Pro Eco"
        case "preset-neon-astra-helium": return "Flagship"
        case "preset-carbon-astra-helium": return "Carbon"
        default: return id
        }
    }

    private func accessibilityText(_ row: LAASessionMSARow) -> String {
        [
            row.caseTitle,
            row.tier,
            "Main \(row.mainSeat)",
            "Sub \(row.subSeat)",
            "Adviser \(row.adviserSeat)",
            "Preset \(presetTitle(row.preset)) \(row.preset)",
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
