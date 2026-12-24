#if LAA_BUILD
import LAAKit
import SwiftUI

// MARK: - Pinned List Header with Opaque Sort/Filter Menu

struct LAAPaymentsListHeader: View {
    let title: String
    let unconfirmedCount: Int
    @Binding var sortMode: LAAPaymentsSortMode
    @Binding var sourceFilter: LAAPaymentsSourceFilter
    let desktop: Bool
    let language: AppLanguage

    var body: some View {
        HStack(alignment: .center, spacing: LAASpace.s8) {
            Text(verbatim: title)
                .laaTextStyle(.heading)
                .foregroundStyle(LAAColor.text)
                .lineLimit(1)

            if unconfirmedCount > 0 {
                Text(verbatim: "▲ \(LAACopy.Today.unconfirmed) \(unconfirmedCount)")
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.attention)
                    .lineLimit(1)
            }

            Spacer(minLength: LAASpace.s8)

            Menu {
                Picker(selection: $sortMode) {
                    ForEach(LAAPaymentsSortMode.allCases) { mode in
                        Text(verbatim: mode.title).tag(mode)
                    }
                } label: {
                    Text(verbatim: LAACopy.Today.byDate)
                }

                Divider()

                Picker(selection: $sourceFilter) {
                    ForEach(LAAPaymentsSourceFilter.allCases) { filter in
                        Text(verbatim: filter.title).tag(filter)
                    }
                } label: {
                    Text(verbatim: LAACopy.Today.all)
                }
            } label: {
                HStack(spacing: LAASpace.s4) {
                    Text(verbatim: sortControlLabel)
                        .laaTextStyle(.secondary)
                        .fontWeight(.medium)
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .resizable()
                        .scaledToFit()
                        .fontWeight(.medium)
                        .frame(width: 10, height: 10)
                        .foregroundStyle(LAAColor.secondaryText)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, LAASpace.s12)
                .frame(height: desktop ? LAAControl.Mac.secondary.height : 32)
                .background(
                    LAAColor.subtleSurface,
                    in: RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
                )
                .frame(minHeight: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("laa.today.payments.sort")
        }
        .frame(minHeight: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea)
        .background(LAAColor.background)
    }

    private var sortControlLabel: String {
        if sourceFilter == .all {
            return sortMode.title
        }
        return "\(sortMode.title) · \(sourceFilter.title)"
    }
}

// MARK: - Editorial Monthly Payment Row

struct LAAPaymentsListRow: View {
    let occurrence: LAAPaymentOccurrence
    let today: Date
    let highlighted: Bool
    let desktop: Bool
    let language: AppLanguage
    let isUserScrolling: Bool
    let onTap: () -> Void
    let onScrollEnter: (Int) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.laaForceReduceTransparency) private var forceReduceTransparency

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    private var reduceTransparency: Bool { systemReduceTransparency || forceReduceTransparency }

    var body: some View {
        let baseRow = Button(action: onTap) {
            rowBody
                .padding(.horizontal, highlighted ? LAASpace.s8 : 0)
                .padding(.vertical, LAASpace.s8)
                .frame(
                    minHeight: desktop ? LAACanvas.mac.rowTwoLine * LAAType.platformScale : LAACanvas.iphone.rowTwoLine,
                    alignment: .leading
                )
                .background(
                    highlighted ? LAAColor.selectionFill : Color.clear,
                    in: RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
                )
                .overlay(alignment: .bottom) {
                    if contrast == .increased {
                        Rectangle()
                            .fill(LAAColor.separator)
                            .frame(height: LAAStroke.rule)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: rowAccessibilityLabel))
        .accessibilityIdentifier("laa.today.payments.item.\(occurrence.payment.id)")

        rowWithEdgeAndScrollHooks(baseRow)
    }

    @ViewBuilder
    private var rowBody: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                HStack(spacing: LAASpace.s12) {
                    LAAPaymentServiceIcon(iconKey: occurrence.payment.iconKey, name: occurrence.payment.name, size: 28)
                        .frame(width: 32, height: 32)
                    Text(verbatim: occurrence.payment.name)
                        .laaTextStyle(.body)
                        .fontWeight(.medium)
                        .foregroundStyle(LAAColor.text)
                }
                subtitleText
                amountStack(alignment: .leading)
            }
        } else {
            HStack(spacing: LAASpace.s12) {
                LAAPaymentServiceIcon(iconKey: occurrence.payment.iconKey, name: occurrence.payment.name, size: 28)
                    .frame(width: 32, height: 32)

                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    Text(verbatim: occurrence.payment.name)
                        .laaTextStyle(.body)
                        .fontWeight(.medium)
                        .foregroundStyle(LAAColor.text)
                        .lineLimit(1)
                    subtitleText
                }

                Spacer(minLength: LAASpace.s8)

                HStack(spacing: LAASpace.s8) {
                    LAAPaymentStateGlyph(isPaid: occurrence.isPaid, size: 10)
                    amountStack(alignment: .trailing)
                }
            }
        }
    }

    private var subtitleText: some View {
        Text(verbatim: formattedSubtitle)
            .laaTextStyle(.note)
            .monospacedDigit()
            .foregroundStyle(occurrence.day == nil ? LAAColor.attention : LAAColor.secondaryText)
            .lineLimit(1)
    }

    private func amountStack(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            if let yen = occurrence.amountYen {
                Text(verbatim: LAATodayPaymentsEngine.formatYen(yen))
                    .laaTextStyle(.body)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.text)
                    .lineLimit(1)
            } else {
                Text(verbatim: LAACopy.Today.unconfirmed)
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.attention)
                    .lineLimit(1)
            }
            if let orig = LAATodayPaymentsEngine.formatOriginalCurrency(
                amount: occurrence.payment.amount,
                currency: occurrence.payment.parsedCurrency
            ) {
                Text(verbatim: orig)
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1)
            }
        }
    }

    private var formattedSubtitle: String {
        let sourceTitle = occurrence.payment.source.title
        guard let day = occurrence.day else {
            return "\(LAACopy.Today.notSet) · \(sourceTitle)"
        }
        let dateText = LAATodayPaymentsAccessibility.monthDayLabel(
            year: occurrence.year,
            month: occurrence.month,
            day: day,
            language: language,
            timeZone: LAATodayPaymentsEngine.calendar.timeZone
        )
        if let relative = LAAPaymentsCalendarGrid.relativeDay(
            year: occurrence.year,
            month: occurrence.month,
            day: day,
            today: today
        ) {
            let relText = LAATodayPaymentsCopy.relativeDayLabel(relative, language: language)
            return "\(relText) · \(dateText) · \(sourceTitle)"
        }
        let wd = LAATodayPaymentsEngine.weekdayLabel(
            year: occurrence.year,
            month: occurrence.month,
            day: day,
            language: language
        )
        return "\(dateText) \(wd) · \(sourceTitle)"
    }

    private var rowAccessibilityLabel: String {
        let statusText = occurrence.isPaid ? LAACopy.Today.paid : LAACopy.Today.upcoming
        let amountText = occurrence.amountYen.map(LAATodayPaymentsEngine.formatYen) ?? LAACopy.Today.unconfirmed
        return "\(occurrence.payment.name), \(formattedSubtitle), \(statusText), \(amountText)"
    }

    @ViewBuilder
    private func rowWithEdgeAndScrollHooks<V: View>(_ content: V) -> some View {
        let allowBlur = !reduceMotion && !reduceTransparency
        let withEdges = content.visualEffect { view, proxy in
            guard let bounds = proxy.bounds(of: .scrollView(axis: .vertical)), bounds.height > 140 else {
                return view.opacity(1).blur(radius: 0)
            }
            let frame = proxy.frame(in: .scrollView(axis: .vertical))
            let topLimit: CGFloat = 44
            let edgeZone: CGFloat = 28
            let topFactor = min(1, max(0, (frame.minY - topLimit + edgeZone) / edgeZone))
            let bottomFactor = min(1, max(0, (bounds.height - frame.maxY + edgeZone) / edgeZone))
            let t = min(topFactor, bottomFactor)
            return view
                .opacity(Double(max(0.25, t)))
                .blur(radius: allowBlur ? 4 * (1 - t) : 0)
        }

        if #available(iOS 18.0, macOS 15.0, *) {
            withEdges.onScrollVisibilityChange(threshold: 0.75) { visible in
                if visible, isUserScrolling, !reduceMotion, let day = occurrence.day {
                    onScrollEnter(day)
                }
            }
        } else {
            withEdges
        }
    }
}
#endif
