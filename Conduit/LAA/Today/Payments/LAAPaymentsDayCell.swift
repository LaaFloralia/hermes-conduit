#if LAA_BUILD
import LAAKit
import SwiftUI

// MARK: - Paid / Upcoming Dual Color + Shape Indicator

/// Color-plus-shape payment state glyph (`✓` in `positive` for paid; hollow circle in `link` for upcoming).
/// Avoids font sizes below 12 pt by rendering crisp vector geometry.
struct LAAPaymentStateGlyph: View {
    let isPaid: Bool
    var onAccentFill: Bool = false
    var size: CGFloat = 9

    var body: some View {
        Group {
            if isPaid {
                Image(systemName: "checkmark")
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.bold)
                    .frame(width: size, height: size)
                    .foregroundStyle(onAccentFill ? LAAColor.filledButtonText : LAAColor.positive)
            } else {
                Circle()
                    .strokeBorder(
                        onAccentFill ? LAAColor.filledButtonText : LAAColor.link,
                        lineWidth: LAAStroke.icon
                    )
                    .frame(width: max(7, size - 1), height: max(7, size - 1))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Subscription Calendar Day Cell

struct LAAPaymentsDayCellView: View {
    static let phoneRowHeight: CGFloat = 44
    static var macRowHeight: CGFloat { 38 * LAAType.platformScale }

    let slot: LAAPaymentsCalendarGrid.Slot
    let year: Int
    let month: Int
    let isSelected: Bool
    let hidesRestingSelection: Bool
    let isHighlightedFromScroll: Bool
    let isInteractive: Bool
    let language: AppLanguage
    let onTap: () -> Void

    @Environment(\.laaDesktop) private var desktop
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @ScaledMetric(relativeTo: .body) private var rawDayNumberSize: CGFloat = 16

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    private var rowHeight: CGFloat { desktop ? Self.macRowHeight : Self.phoneRowHeight }
    private var dayNumberSize: CGFloat { min(22 * LAAType.platformScale, rawDayNumberSize) }
    private var singleTileSize: CGFloat { desktop ? 28 * LAAType.platformScale : 32 }
    private var stackedTileSize: CGFloat { desktop ? 22 * LAAType.platformScale : 26 }
    private var singleIconSize: CGFloat { desktop ? 22 * LAAType.platformScale : 24 }
    private var stackedIconSize: CGFloat { desktop ? 16 * LAAType.platformScale : 18 }

    var body: some View {
        if slot.isOutsideMonth {
            Text(verbatim: "\(slot.day)")
                .font(.system(size: dayNumberSize, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(LAAColor.secondaryText)
                .frame(maxWidth: .infinity)
                .frame(height: rowHeight)
                .accessibilityHidden(true)
        } else if isInteractive {
            Button(action: onTap) {
                cellSurface
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: LAATodayPaymentsAccessibility.dayLabel(
                year: year,
                month: month,
                day: slot.day,
                paymentNames: slot.occurrences.map(\.payment.name),
                isToday: slot.isToday,
                language: language
            )))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier("laa.today.payments.day.\(slot.day)")
            .accessibilityShowsLargeContentViewer {
                Label(
                    slot.occurrences.first.map { "\(slot.day) · \($0.payment.name)" } ?? "\(slot.day)",
                    systemImage: slot.occurrences.isEmpty ? "calendar" : "creditcard"
                )
            }
        } else {
            cellSurface
                .accessibilityHidden(true)
        }
    }

    private var cellSurface: some View {
        let hasItems = !slot.occurrences.isEmpty
        let lifted = isHighlightedFromScroll && !reduceMotion && hasItems

        return ZStack {
            if isSelected && !hidesRestingSelection {
                restingSelectionBacking(hasItems: hasItems)
            }

            if hasItems {
                paymentTilesContent
                    .scaleEffect(lifted ? 1.12 : 1.0)
                    .offset(y: lifted ? -5 : 0)
                    .animation(LAAGlassMotion.spring(.tactilePress, reduceMotion: reduceMotion), value: lifted)
            } else {
                emptyDayNumber
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: rowHeight)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func restingSelectionBacking(hasItems: Bool) -> some View {
        let side: CGFloat = hasItems ? rowHeight : (desktop ? 34 * LAAType.platformScale : 40)
        if slot.isToday && !hasItems {
            Circle()
                .strokeBorder(LAAColor.link, lineWidth: LAAStroke.rule)
                .frame(width: 34, height: 34)
                .accessibilityHidden(true)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
                    .fill(LAAColor.selectionFill)
                RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
                    .strokeBorder(LAAColor.link, lineWidth: LAAStroke.rule)
            }
            .frame(width: side, height: side)
            .accessibilityHidden(true)
        }
    }

    private var emptyDayNumber: some View {
        let showSelectedStyle = isSelected && !hidesRestingSelection
        return ZStack {
            if slot.isToday {
                Circle()
                    .fill(LAAColor.filledButton)
                    .frame(width: desktop ? 26 * LAAType.platformScale : 30,
                           height: desktop ? 26 * LAAType.platformScale : 30)
                    .accessibilityHidden(true)
            }
            Text(verbatim: "\(slot.day)")
                .font(.system(
                    size: dayNumberSize,
                    weight: (slot.isToday || showSelectedStyle) ? .semibold : .medium
                ))
                .monospacedDigit()
                .foregroundStyle(
                    slot.isToday ? LAAColor.filledButtonText :
                        (showSelectedStyle ? LAAColor.link : LAAColor.text)
                )
        }
    }

    private var paymentTilesContent: some View {
        let items = slot.occurrences
        let count = items.count
        let allPaid = items.allSatisfy(\.isPaid)
        let singleTilt: Double = reduceMotion ? 0 : (slot.day % 2 == 0 ? -6 : 6)
        let backTilt: Double = reduceMotion ? 0 : -8
        let frontTilt: Double = reduceMotion ? 0 : 6

        return ZStack {
            if count > 1 {
                serviceTile(items[1].payment, tileSize: stackedTileSize, iconSize: stackedIconSize, degrees: backTilt)
                    .offset(x: -9, y: -6)
                serviceTile(items[0].payment, tileSize: stackedTileSize, iconSize: stackedIconSize, degrees: frontTilt)
                    .offset(x: 3, y: -2)
            } else if let first = items.first {
                serviceTile(first.payment, tileSize: singleTileSize, iconSize: singleIconSize, degrees: singleTilt)
                    .offset(x: -1.5, y: -2)
            }

            if count > 2 {
                overflowBadge(extraCount: count - 2)
                    .offset(x: 14, y: -14)
            }

            HStack(spacing: 0) {
                Spacer(minLength: 0)
                dateStatusChip(allPaid: allPaid)
            }
            .frame(width: desktop ? 44 * LAAType.platformScale : 46)
            .offset(x: 1, y: 12)
        }
    }

    /// Drawn via ZStack shapes (not nested `.background(RoundedRectangle…)`) to avoid `nested-card`.
    private func serviceTile(
        _ payment: LAARecurringPayment,
        tileSize: CGFloat,
        iconSize: CGFloat,
        degrees: Double
    ) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous)
                .fill(LAAColor.background)
            RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous)
                .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
            LAAPaymentServiceIcon(iconKey: payment.iconKey, name: payment.name, size: iconSize)
        }
        .frame(width: tileSize, height: tileSize)
        .rotationEffect(.degrees(degrees))
    }

    private func overflowBadge(extraCount: Int) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: LAARadius.small, style: .continuous)
                .fill(LAAColor.subtleSurface)
            Text(verbatim: "+\(extraCount)")
                .laaTextStyle(.note)
                .fontWeight(.semibold)
                .monospacedDigit()
                .foregroundStyle(LAAColor.text)
                .padding(.horizontal, 3)
        }
        .fixedSize()
        .frame(height: 16)
        .accessibilityHidden(true)
    }

    private func dateStatusChip(allPaid: Bool) -> some View {
        let onAccent = slot.isToday
        let fill: Color = onAccent
            ? LAAColor.filledButton
            : ((isSelected && !hidesRestingSelection) ? LAAColor.selectionFill : LAAColor.surface)
        let textColor = onAccent ? LAAColor.filledButtonText : LAAColor.text

        return ZStack {
            RoundedRectangle(cornerRadius: LAARadius.small, style: .continuous)
                .fill(fill)
            HStack(spacing: 2) {
                LAAPaymentStateGlyph(isPaid: allPaid, onAccentFill: onAccent, size: 8)
                Text(verbatim: "\(slot.day)")
                    .laaTextStyle(.note)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .foregroundStyle(textColor)
            }
            .padding(.horizontal, 3)
        }
        .fixedSize()
        .frame(height: 16)
    }
}

// MARK: - Inline Cell-Anchored Day Detail Panel

struct LAAPaymentsInlineDayDetail: View {
    static let headerHeight: Double = 36
    static let rowHeight: Double = 44
    static let emptyHeight: Double = 52

    let year: Int
    let month: Int
    let day: Int
    let isToday: Bool
    let occurrences: [LAAPaymentOccurrence]
    let column: Int
    let pageInnerWidth: Double
    let desktop: Bool
    let desktopSelectedID: String?
    let language: AppLanguage
    let onSelectOccurrence: (LAAPaymentOccurrence) -> Void
    let onAddForDay: () -> Void

    static func fullHeight(occurrenceCount: Int) -> Double {
        headerHeight + (occurrenceCount == 0 ? emptyHeight : rowHeight * Double(occurrenceCount))
    }

    var body: some View {
        let colWidth = max(1, pageInnerWidth / 7.0)
        let caretCenter = colWidth * Double(column) + colWidth / 2.0
        let weekday = LAATodayPaymentsEngine.weekdayLabel(year: year, month: month, day: day, language: language)
        let dateText = LAATodayPaymentsAccessibility.monthDayLabel(
            year: year,
            month: month,
            day: day,
            language: language,
            timeZone: LAATodayPaymentsEngine.calendar.timeZone
        )
        let dayTotal = occurrences.compactMap(\.amountYen).reduce(0, +)

        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                Text(verbatim: "\(dateText) \(weekday)" + (isToday ? " · \(LAACopy.Today.todayBadge)" : ""))
                    .laaTextStyle(.secondary)
                    .fontWeight(.semibold)
                    .foregroundStyle(LAAColor.text)
                    .lineLimit(1)
                    .accessibilityIdentifier("laa.today.payments.selectedDayTitle")
                Spacer(minLength: LAASpace.s8)
                if !occurrences.isEmpty {
                    Text(verbatim: LAATodayPaymentsEngine.formatYen(dayTotal))
                        .laaTextStyle(.secondary)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.text)
                }
            }
            .frame(height: Self.headerHeight)

            if occurrences.isEmpty {
                HStack(spacing: LAASpace.s8) {
                    Text(verbatim: LAATodayPaymentsCopy.noPaymentsForDay(language: language))
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(2)
                    Spacer(minLength: LAASpace.s8)
                    Button(action: onAddForDay) {
                        Text(verbatim: LAACopy.Today.add)
                            .laaTextStyle(.secondary)
                            .fontWeight(.semibold)
                            .foregroundStyle(LAAColor.link)
                            .frame(minHeight: desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(LAATactilePressButtonStyle())
                    .accessibilityIdentifier("laa.today.payments.dayAdd")
                }
                .frame(minHeight: Self.emptyHeight)
            } else {
                ForEach(occurrences) { occ in
                    panelOccurrenceRow(occ, highlighted: desktop && desktopSelectedID == occ.id)
                }
            }
        }
        .padding(.horizontal, LAASpace.s8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(LAAColor.separator)
                .frame(height: LAAStroke.rule)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .overlay(alignment: .topLeading) {
            Path { path in
                path.move(to: CGPoint(x: caretCenter - 5, y: 0))
                path.addLine(to: CGPoint(x: caretCenter, y: 5))
                path.addLine(to: CGPoint(x: caretCenter + 5, y: 0))
                path.closeSubpath()
            }
            .fill(LAAColor.separator)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.payments.selectedDay")
    }

    private func panelOccurrenceRow(_ occ: LAAPaymentOccurrence, highlighted: Bool) -> some View {
        Button {
            onSelectOccurrence(occ)
        } label: {
            HStack(spacing: LAASpace.s12) {
                LAAPaymentServiceIcon(iconKey: occ.payment.iconKey, name: occ.payment.name, size: 24)
                    .frame(width: 24, height: 24)
                Text(verbatim: occ.payment.name)
                    .laaTextStyle(.body)
                    .foregroundStyle(LAAColor.text)
                    .lineLimit(1)
                Spacer(minLength: LAASpace.s8)
                LAAPaymentStateGlyph(isPaid: occ.isPaid, size: 10)
                if let yen = occ.amountYen {
                    Text(verbatim: LAATodayPaymentsEngine.formatYen(yen))
                        .laaTextStyle(.body)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.text)
                } else {
                    Text(verbatim: LAACopy.Today.unconfirmed)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.attention)
                }
            }
            .padding(.horizontal, highlighted ? LAASpace.s4 : 0)
            .frame(height: Self.rowHeight)
            .background(
                highlighted ? LAAColor.selectionFill : Color.clear,
                in: RoundedRectangle(cornerRadius: LAARadius.medium, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityIdentifier("laa.today.payments.item.\(occ.payment.id)")
    }
}
#endif
