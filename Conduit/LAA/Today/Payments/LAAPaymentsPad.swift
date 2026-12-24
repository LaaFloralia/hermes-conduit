#if LAA_BUILD
import LAAKit
import SwiftUI

// MARK: - Spiral Binding Rings

/// Geometric spiral wire binding along the top edge of the calendar pad.
/// Uses flat LAA tokens only (no shadows, gradients, or hardcoded colors).
struct LAAPaymentsSpiralRings: View {
    let width: CGFloat
    var ringCount: Int = 12

    var body: some View {
        Canvas { context, size in
            let count = max(2, ringCount)
            let inset = min(40.0, size.width * 0.12)
            let span = max(1.0, size.width - inset * 2.0)
            for idx in 0..<count {
                let x = inset + Double(idx) * span / Double(count - 1)
                context.fill(
                    Path(ellipseIn: CGRect(x: x - 4.5, y: 12, width: 9, height: 9)),
                    with: .color(LAAColor.separator)
                )
                var wire = Path()
                wire.move(to: CGPoint(x: x, y: 3))
                wire.addLine(to: CGPoint(x: x, y: 16))
                context.stroke(
                    wire,
                    with: .color(LAAColor.secondaryText),
                    style: StrokeStyle(lineWidth: 6, lineCap: .round)
                )
                var specular = Path()
                specular.move(to: CGPoint(x: x - 1, y: 3))
                specular.addLine(to: CGPoint(x: x - 1, y: 14))
                context.stroke(
                    specular,
                    with: .color(LAAColor.separator),
                    style: StrokeStyle(lineWidth: 2, lineCap: .round)
                )
            }
        }
        .frame(width: width, height: 22)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Animatable Flap + Rings-in-Front Layer

/// Receives interpolated `curl` / `tuck` values so `ringsInFront` switches at the exact
/// interpolated frame (`curl > 0.97`) rather than snapping on the first target frame.
private struct LAAPaymentsTurnOverlay: View, Animatable {
    var curl: Double
    var tuck: Double
    let flapLimit: Double
    let width: CGFloat
    let height: CGFloat

    var animatableData: AnimatablePair<Double, Double> {
        get { .init(curl, tuck) }
        set { curl = newValue.first; tuck = newValue.second }
    }

    var body: some View {
        let turn = LAAPaymentsPageTurn(curl: curl, tuck: tuck, flapLimit: flapLimit)
        ZStack(alignment: .top) {
            ZStack {
                LAAPaymentsFlapShape(turn: turn, part: .back, cornerRadius: LAARadius.card)
                    .fill(LAAColor.subtleSurface)
                LAAPaymentsFlapShape(turn: turn, part: .back, cornerRadius: LAARadius.card)
                    .stroke(LAAColor.separator, lineWidth: LAAStroke.rule)
                LAAPaymentsFlapShape(turn: turn, part: .crease, cornerRadius: LAARadius.card)
                    .fill(LAAColor.separator)
            }
            .frame(width: width, height: height)

            if turn.ringsInFront {
                LAAPaymentsSpiralRings(width: width)
                    .offset(y: -7)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Month Turn State

struct LAAPaymentsMonthTurn: Equatable {
    let id: Int
    let leaf: LAAPaymentsMonthSummary
    let forward: Bool
}

// MARK: - Spiral-Bound Subscription Calendar Pad

/// Opaque paper spiral-bound calendar pad with stationary Liquid Glass controls layered above it:
/// (1) single `LAAGlassButtonGroup` month switcher (`[ This Month | < | > ]`), and
/// (2) single clear-glass active-date travelling selection lens (visible only while moving).
struct LAAPaymentsPad: View {
    @ObservedObject var store: LAATodayPaymentsStore
    let summary: LAAPaymentsMonthSummary
    let annualTotals: [LAAPaymentsYearMonthTotal]
    let highlightedDayFromScroll: Int?
    let desktopSelectedID: String?
    let language: AppLanguage
    let onSelectOccurrence: (LAAPaymentOccurrence) -> Void
    let onAddForDay: () -> Void
    #if DEBUG
    var debugTurn: LAAPaymentsPageTurn? = nil
    var debugLeafSummary: LAAPaymentsMonthSummary? = nil
    var debugDetailProgress: Double? = nil
    #endif

    @Environment(\.laaDesktop) private var desktop
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.laaForceReduceTransparency) private var forceReduceTransparency

    @Namespace private var glassNamespace
    @State private var measuredWidth: CGFloat = 358
    @State private var activeTurn: LAAPaymentsMonthTurn?
    @State private var turnSequence = 0
    @State private var curl: Double = 0
    @State private var tuck: Double = 0
    @State private var dragLockedHorizontal: Bool?
    @State private var dragDirection = 0
    @State private var turnTask: Task<Void, Never>?
    @State private var feedbackPulse = 0

    // Inline day-panel host state (retained during close animation so reverse tap never jumps).
    @State private var hostedDay: Int?
    @State private var hostedWeekIndex: Int?
    @State private var hostedColumn: Int?

    // Travelling clear-glass selection lens state (nil at rest so numbers stay purely opaque).
    @State private var lensPosition: (week: Int, column: Int)?
    @State private var lensVisible = false
    @State private var lensTask: Task<Void, Never>?

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    private var reduceTransparency: Bool { systemReduceTransparency || forceReduceTransparency }
    private var rowHeight: CGFloat { desktop ? LAAPaymentsDayCellView.macRowHeight : LAAPaymentsDayCellView.phoneRowHeight }
    private var titleRowHeight: CGFloat { desktop ? 38 * LAAType.platformScale : 44 }
    private var weekdayRowHeight: CGFloat { 24 }
    private var topPadding: CGFloat { LAASpace.s16 }
    private var bottomPadding: CGFloat { LAASpace.s12 }
    private var horizontalPadding: CGFloat { LAASpace.s12 }

    private var currentWeeks: [[LAAPaymentsCalendarGrid.Slot]] {
        LAAPaymentsCalendarGrid.weeks(from: summary)
    }

    private func basePageHeight(weekCount: Int) -> CGFloat {
        topPadding
            + titleRowHeight
            + (dynamicTypeSize.isAccessibilitySize ? titleRowHeight : 0)
            + weekdayRowHeight
            + rowHeight * CGFloat(max(LAAPaymentsCalendarGrid.minimumWeeks, weekCount))
            + bottomPadding
    }

    private var effectiveLeafSummary: LAAPaymentsMonthSummary? {
        #if DEBUG
        if let debugLeafSummary { return debugLeafSummary }
        #endif
        return activeTurn?.leaf
    }

    private var effectiveTurn: LAAPaymentsPageTurn? {
        #if DEBUG
        if let debugTurn { return debugTurn }
        #endif
        guard activeTurn != nil else { return nil }
        let weeksMax = max(currentWeeks.count, effectiveLeafSummary.map { LAAPaymentsCalendarGrid.weeks(from: $0).count } ?? 5)
        let pageH = Double(basePageHeight(weekCount: weeksMax))
        return LAAPaymentsPageTurn(
            curl: curl,
            tuck: tuck,
            flapLimit: LAAPaymentsPageTurn.flapLimit(roomAbove: 136, pageHeight: pageH)
        )
    }

    var body: some View {
        let weeks = currentWeeks
        let leafSummary = effectiveLeafSummary
        let turnState = effectiveTurn
        let displayWeekCount: Int = {
            if let leafSummary {
                return max(weeks.count, LAAPaymentsCalendarGrid.weeks(from: leafSummary).count)
            }
            return weeks.count
        }()
        let padHeight = basePageHeight(weekCount: displayWeekCount)
        let innerWidth = max(200, Double(measuredWidth - horizontalPadding * 2))

        ZStack(alignment: .top) {
            // Live incoming / resting calendar page with two opaque under-sheets.
            livePage(weeks: weeks, innerWidth: innerWidth, padHeight: padHeight)
                .background(alignment: .top) {
                    underSheets
                }

            // Outgoing / incoming turning leaf (accessibility hidden, zero identifiers).
            if let leafSummary, let turnState {
                let leafWeeks = LAAPaymentsCalendarGrid.weeks(from: leafSummary)
                calendarPageContent(
                    summary: leafSummary,
                    weeks: leafWeeks,
                    innerWidth: innerWidth,
                    interactive: false,
                    showDetailPanel: false
                )
                .frame(minHeight: padHeight, alignment: .top)
                .clipShape(LAAPaymentsLeafShape(turn: turnState))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }

            // Spiral rings along the pad's top edge.
            LAAPaymentsSpiralRings(width: measuredWidth)
                .offset(y: -7)

            // Back of turning leaf + crease + animatable rings-in-front transition.
            if let turnState {
                LAAPaymentsTurnOverlay(
                    curl: turnState.curl,
                    tuck: turnState.tuck,
                    flapLimit: turnState.flapLimit,
                    width: measuredWidth,
                    height: padHeight
                )
            }

            // Stationary Liquid Glass control overlay (the single LAAGlassClusterScope in Payments).
            stationaryGlassOverlay(innerWidth: innerWidth)
        }
        .padding(.bottom, LAASpace.s8)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if width > 0 && abs(measuredWidth - width) > 0.5 {
                measuredWidth = width
            }
        }
        .onAppear {
            syncHostedDayPanel()
        }
        .onChange(of: store.isDayPanelOpen) { _, _ in
            syncHostedDayPanel()
        }
        .onChange(of: store.selectedDay) { _, _ in
            syncHostedDayPanel()
        }
        .onChange(of: summary.monthKey) { _, _ in
            hostedDay = nil
            hostedWeekIndex = nil
            hostedColumn = nil
            lensVisible = false
        }
        .onDisappear {
            turnTask?.cancel()
            lensTask?.cancel()
        }
        .laaSwipeNavigationExcluded()
        .simultaneousGesture(padSwipeGesture)
        .sensoryFeedback(.selection, trigger: feedbackPulse)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.today.payments.calendar")
    }

    // MARK: - Under-Sheets

    private var underSheets: some View {
        ZStack(alignment: .top) {
            ForEach([2, 1], id: \.self) { layer in
                RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                    .fill(LAAColor.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                            .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
                    )
                    .padding(.horizontal, CGFloat(layer) * 2)
                    .offset(y: CGFloat(layer) * 4)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Live Page (Monthly Grid or Annual 3×4 Grid)

    private func livePage(
        weeks: [[LAAPaymentsCalendarGrid.Slot]],
        innerWidth: Double,
        padHeight: CGFloat
    ) -> some View {
        Group {
            if store.showAnnualOverview {
                annualPageContent
                    .frame(minHeight: padHeight, alignment: .top)
            } else {
                calendarPageContent(
                    summary: summary,
                    weeks: weeks,
                    innerWidth: innerWidth,
                    interactive: true,
                    showDetailPanel: true
                )
                .frame(minHeight: padHeight, alignment: .top)
            }
        }
        .animation(LAAGlassMotion.crossFade(.bar, reduceMotion: reduceMotion), value: store.showAnnualOverview)
    }

    private func calendarPageContent(
        summary: LAAPaymentsMonthSummary,
        weeks: [[LAAPaymentsCalendarGrid.Slot]],
        innerWidth: Double,
        interactive: Bool,
        showDetailPanel: Bool
    ) -> some View {
        let weekdayShort = LAATodayPaymentsAccessibility.weekdaySymbols(language: language)
        let weekdayFull = LAATodayPaymentsAccessibility.weekdayAccessibilitySymbols(language: language)
        let colWidth = max(1, innerWidth / 7.0)

        return VStack(spacing: 0) {
            pageHeaderRow(
                year: summary.year,
                month: summary.month,
                showAnnual: false,
                interactive: interactive
            )

            if dynamicTypeSize.isAccessibilitySize {
                Spacer()
                    .frame(height: titleRowHeight)
            }

            HStack(spacing: 0) {
                ForEach(Array(weekdayShort.enumerated()), id: \.offset) { index, label in
                    Text(verbatim: label)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(Text(verbatim: weekdayFull.indices.contains(index) ? weekdayFull[index] : label))
                }
            }
            .frame(height: weekdayRowHeight)

            ForEach(Array(weeks.enumerated()), id: \.offset) { weekIndex, week in
                HStack(spacing: 0) {
                    ForEach(week) { slot in
                        let selected = interactive && !slot.isOutsideMonth && store.selectedDay == slot.day && (store.isDayPanelOpen || desktop)
                        LAAPaymentsDayCellView(
                            slot: slot,
                            year: summary.year,
                            month: summary.month,
                            isSelected: selected,
                            hidesRestingSelection: lensVisible,
                            isHighlightedFromScroll: interactive && !slot.isOutsideMonth && highlightedDayFromScroll == slot.day,
                            isInteractive: interactive,
                            language: language
                        ) {
                            handleDayTap(slot: slot, weeks: weeks)
                        }
                    }
                }

                if showDetailPanel,
                   let openDay = hostedDay,
                   let openWeek = hostedWeekIndex,
                   let openCol = hostedColumn,
                   openWeek == weekIndex {
                    let dayItems = summary.scheduledByDay[openDay] ?? []
                    let isToday = summary.cells.first(where: { $0.day == openDay })?.isToday ?? false
                    let cellRange = (colWidth * Double(openCol))...(colWidth * Double(openCol + 1))
                    let fullHeight = LAAPaymentsInlineDayDetail.fullHeight(occurrenceCount: dayItems.count)
                    let forced: Double? = {
                        #if DEBUG
                        return debugDetailProgress
                        #else
                        return nil
                        #endif
                    }()

                    LAAPaymentsDetailHost(
                        isOpen: store.isDayPanelOpen && store.selectedDay == openDay,
                        fullHeight: fullHeight,
                        cell: cellRange,
                        animation: LAAGlassMotion.spring(.bar, reduceMotion: reduceMotion),
                        forcedProgress: forced,
                        onClosed: {
                            if !store.isDayPanelOpen {
                                hostedDay = nil
                                hostedWeekIndex = nil
                                hostedColumn = nil
                            }
                        }
                    ) {
                        LAAPaymentsInlineDayDetail(
                            year: summary.year,
                            month: summary.month,
                            day: openDay,
                            isToday: isToday,
                            occurrences: dayItems,
                            column: openCol,
                            pageInnerWidth: innerWidth,
                            desktop: desktop,
                            desktopSelectedID: desktopSelectedID,
                            language: language,
                            onSelectOccurrence: onSelectOccurrence,
                            onAddForDay: onAddForDay
                        )
                    }
                }
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, topPadding)
        .padding(.bottom, bottomPadding)
        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
        )
    }

    private func pageHeaderRow(
        year: Int,
        month: Int,
        showAnnual: Bool,
        interactive: Bool
    ) -> some View {
        let titleText = LAATodayPaymentsAccessibility.periodTitle(
            year: year,
            month: month,
            showAnnual: showAnnual,
            language: language
        )
        let titleSize: CGFloat = CGFloat(LAAType.canvas.heading) * LAAType.platformScale

        return HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
            Text(verbatim: titleText)
                .font(.system(size: titleSize, weight: .semibold))
                .foregroundStyle(LAAColor.text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .modifier(LAAOptionalPaymentsIdentifier(id: interactive ? "laa.today.payments.monthTitle" : nil))
            if !showAnnual {
                Text(verbatim: "\(year)")
                    .font(.system(size: titleSize, weight: .regular))
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: LAASpace.s8)
        }
        .padding(.leading, LAASpace.s8)
        .frame(height: titleRowHeight)
    }

    // MARK: - Annual Overview (3×4 Grid / AX 1-Column List)

    private var annualPageContent: some View {
        let maxTotal = max(annualTotals.map(\.totalYen).max() ?? 1, 1)
        let columns = Array(repeating: GridItem(.flexible(), spacing: LAASpace.s8), count: 3)

        return VStack(alignment: .leading, spacing: LAASpace.s8) {
            pageHeaderRow(
                year: store.displayYear,
                month: store.displayMonth,
                showAnnual: true,
                interactive: true
            )

            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: LAASpace.s4) {
                    ForEach(annualTotals) { row in
                        annualRowCell(row: row, maxTotal: maxTotal)
                    }
                }
            } else {
                LazyVGrid(columns: columns, spacing: LAASpace.s8) {
                    ForEach(annualTotals) { row in
                        annualGridCell(row: row, maxTotal: maxTotal)
                    }
                }
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, topPadding)
        .padding(.bottom, bottomPadding)
        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
                .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
        )
    }

    private func annualGridCell(row: LAAPaymentsYearMonthTotal, maxTotal: Int) -> some View {
        let ratio = CGFloat(row.totalYen) / CGFloat(maxTotal)
        let isActiveMonth = row.month == store.displayMonth

        return Button {
            jumpToMonthWithTurn(year: store.displayYear, month: row.month)
        } label: {
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                Text(verbatim: LAATodayMonthAccessibility.monthTitle(
                    month: row.month,
                    language: language,
                    style: .abbreviated
                ))
                .laaTextStyle(.body)
                .fontWeight(isActiveMonth ? .semibold : .medium)
                .foregroundStyle(isActiveMonth ? LAAColor.link : LAAColor.text)
                .lineLimit(1)

                Text(verbatim: LAATodayPaymentsEngine.formatYen(row.totalYen))
                    .laaTextStyle(.secondary)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(LAAColor.separator)
                            .frame(height: LAAStroke.rule)
                        Rectangle()
                            .fill(LAAColor.link)
                            .frame(width: max(row.totalYen > 0 ? 4 : 0, geo.size.width * ratio), height: 4)
                    }
                    .frame(maxHeight: .infinity, alignment: .center)
                }
                .frame(height: 8)
            }
            .padding(LAASpace.s8)
            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityIdentifier("laa.today.payments.annual.\(row.month)")
    }

    private func annualRowCell(row: LAAPaymentsYearMonthTotal, maxTotal: Int) -> some View {
        let ratio = CGFloat(row.totalYen) / CGFloat(maxTotal)
        return Button {
            jumpToMonthWithTurn(year: store.displayYear, month: row.month)
        } label: {
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                HStack {
                    Text(verbatim: LAATodayMonthAccessibility.monthTitle(month: row.month, language: language, style: .abbreviated))
                        .laaTextStyle(.body)
                        .foregroundStyle(LAAColor.text)
                    Spacer(minLength: LAASpace.s8)
                    Text(verbatim: LAATodayPaymentsEngine.formatYen(row.totalYen))
                        .laaTextStyle(.secondary)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.text)
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(LAAColor.separator).frame(height: LAAStroke.rule)
                        Rectangle()
                            .fill(LAAColor.link)
                            .frame(width: max(row.totalYen > 0 ? 4 : 0, geo.size.width * ratio), height: 4)
                    }
                }
                .frame(height: 8)
            }
            .padding(.vertical, LAASpace.s8)
            .frame(minHeight: LAASpacing.minimumRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityIdentifier("laa.today.payments.annual.\(row.month)")
    }

    // MARK: - Stationary Liquid Glass Overlay (Single Cluster: Switcher + Travelling Lens)

    private func stationaryGlassOverlay(innerWidth: Double) -> some View {
        let colWidth = max(1, innerWidth / 7.0)
        let switcherTop = topPadding + (dynamicTypeSize.isAccessibilitySize ? titleRowHeight : 0)
        let gridTop = topPadding + titleRowHeight + (dynamicTypeSize.isAccessibilitySize ? titleRowHeight : 0) + weekdayRowHeight
        let lensSide: CGFloat = desktop ? 36 * LAAType.platformScale : 40

        return LAAGlassClusterScope(spacing: LAASpace.s8) {
            ZStack(alignment: .topLeading) {
                // (a) Month Switcher — single Liquid Glass capsule hosting [ This Month | < | > ].
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    monthSwitcherCapsule
                }
                .padding(.horizontal, horizontalPadding)
                .frame(height: titleRowHeight)
                .offset(y: switcherTop)

                // (b) Active-Date Travelling Liquid Glass Lens (only while in motion between cells).
                if lensVisible, let pos = lensPosition, !store.showAnnualOverview, !reduceMotion, !reduceTransparency {
                    let centerX = Double(horizontalPadding) + colWidth * (Double(pos.column) + 0.5)
                    let centerY = Double(gridTop) + Double(rowHeight) * (Double(pos.week) + 0.5)
                    travellingSelectionLens(side: lensSide)
                        .position(x: centerX, y: centerY)
                }
            }
        }
        .frame(width: measuredWidth, alignment: .topLeading)
    }

    private var monthSwitcherCapsule: some View {
        let showsThisMonth = !store.isCurrentMonth && !store.showAnnualOverview
        let useCompactIcon = showsThisMonth && usesCompactTodayControl
        let hitHeight = desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea

        return LAAGlassButtonGroup(
            spacing: 0,
            tinted: false,
            glassID: "payments.switcher",
            namespace: glassNamespace
        ) {
            if showsThisMonth {
                Button {
                    jumpToTodayWithTurn()
                } label: {
                    Group {
                        if useCompactIcon {
                            LAAIconImage(.today, size: Double(LAAButtonMetrics.chromeIcon.glyph))
                                .foregroundStyle(LAAColor.link)
                                .frame(width: LAAButtonMetrics.chromeIcon.visual, height: LAAButtonMetrics.chromeIcon.visual)
                        } else {
                            Text(verbatim: LAACopy.Today.thisMonth)
                                .laaTextStyle(.secondary)
                                .fontWeight(.semibold)
                                .foregroundStyle(LAAColor.link)
                                .lineLimit(1)
                                .padding(.horizontal, LAASpace.s8)
                        }
                    }
                    .frame(minWidth: LAAButtonMetrics.chromeIcon.visual, minHeight: hitHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(LAATactilePressButtonStyle())
                .accessibilityLabel(Text(verbatim: LAACopy.Today.thisMonth))
                .accessibilityIdentifier("laa.today.payments.today")

                LAAGlassGroupDivider()
            }

            LAAChromeIconButton(
                icon: .back,
                label: AppLocalization.string("Previous", language: language),
                identifier: "laa.today.payments.prev",
                tint: LAAColor.link,
                onGlass: true
            ) {
                stepPeriod(by: -1)
            }

            LAAGlassGroupDivider()

            LAAChromeIconButton(
                systemName: "chevron.right",
                label: AppLocalization.string("Next", language: language),
                identifier: "laa.today.payments.next",
                tint: LAAColor.link,
                onGlass: true
            ) {
                stepPeriod(by: 1)
            }
        }
    }

    /// Switches `"This Month"` to the compact `LAAIcon.today` glyph on narrow widths with long
    /// non-CJK month titles (e.g. `September 2027` at 390 pt) so the title never truncates.
    private var usesCompactTodayControl: Bool {
        let title = LAATodayPaymentsAccessibility.periodTitle(
            year: summary.year,
            month: summary.month,
            showAnnual: false,
            language: language
        )
        return (measuredWidth < 380 && title.count >= 6) || (measuredWidth < 415 && title.count >= 8)
    }

    @ViewBuilder
    private func travellingSelectionLens(side: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
        Group {
            if #available(iOS 26.0, *) {
                shape
                    .fill(.clear)
                    .glassEffect(Glass.clear.interactive(), in: shape)
                    .glassEffectTransition(.materialize)
            } else {
                shape
                    .fill(LAAColor.selectionFill)
                    .overlay(shape.strokeBorder(LAAColor.link, lineWidth: LAAStroke.rule))
            }
        }
        .frame(width: side, height: side)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Day Tap & Travelling Lens Choreography

    private func handleDayTap(slot: LAAPaymentsCalendarGrid.Slot, weeks: [[LAAPaymentsCalendarGrid.Slot]]) {
        guard !slot.isOutsideMonth else { return }
        feedbackPulse &+= 1
        let previousDay = store.selectedDay
        let previousPos = previousDay.flatMap { LAAPaymentsCalendarGrid.position(of: $0, in: weeks) }
        let nextPos = (week: slot.weekIndex, column: slot.column)

        if !reduceMotion, !reduceTransparency, let previousPos, previousDay != slot.day {
            lensTask?.cancel()
            lensPosition = previousPos
            lensVisible = true
            LAAGlassMotion.perform(.week, reduceMotion: false) {
                lensPosition = nextPos
            }
            lensTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(320))
                guard !Task.isCancelled else { return }
                lensVisible = false
            }
        } else {
            lensTask?.cancel()
            lensVisible = false
            lensPosition = nextPos
        }

        store.toggleDayPanel(for: slot.day)
        if store.isDayPanelOpen {
            hostedDay = slot.day
            hostedWeekIndex = slot.weekIndex
            hostedColumn = slot.column
        }
    }

    private func syncHostedDayPanel() {
        guard store.isDayPanelOpen, let day = store.selectedDay else { return }
        if let pos = LAAPaymentsCalendarGrid.position(of: day, in: currentWeeks) {
            hostedDay = day
            hostedWeekIndex = pos.week
            hostedColumn = pos.column
        }
    }

    // MARK: - Month Turn & Swipe Choreography

    private var padSwipeGesture: some Gesture {
        DragGesture(minimumDistance: LAATodayCalendarHeaderCard.weekSwipeMinimumDistance, coordinateSpace: .local)
            .onChanged { value in
                guard !store.showAnnualOverview else { return }
                if dragLockedHorizontal == nil {
                    let dx = abs(value.translation.width)
                    let dy = abs(value.translation.height)
                    if dx > dy * LAATodayCalendarHeaderCard.weekSwipeAxisDominance {
                        dragLockedHorizontal = true
                    } else if dy > dx {
                        dragLockedHorizontal = false
                    }
                }
                guard dragLockedHorizontal == true else { return }
                let width = max(200, measuredWidth)
                let dx = value.translation.width
                if reduceMotion {
                    dragDirection = dx < 0 ? 1 : -1
                    return
                }
                if dx < 0 {
                    // Pulling left previews lifting the current page foot (forward turn).
                    let previewCurl = min(0.22, Double(-dx / width) * 0.5)
                    if activeTurn == nil || dragDirection != 1 {
                        turnTask?.cancel()
                        dragDirection = 1
                        turnSequence &+= 1
                        activeTurn = LAAPaymentsMonthTurn(id: turnSequence, leaf: summary, forward: true)
                        tuck = 0
                    }
                    if let anim = LAAGlassMotion.follow(reduceMotion: false) {
                        withAnimation(anim) { curl = previewCurl }
                    } else {
                        curl = previewCurl
                    }
                } else if dx > 0 {
                    // Pulling right previews lowering the previous month leaf.
                    let previewTuck = 1.0 - min(0.35, Double(dx / width) * 0.8)
                    if activeTurn == nil || dragDirection != -1 {
                        turnTask?.cancel()
                        dragDirection = -1
                        turnSequence &+= 1
                        activeTurn = LAAPaymentsMonthTurn(id: turnSequence, leaf: summary, forward: false)
                        curl = 1
                    }
                    if let anim = LAAGlassMotion.follow(reduceMotion: false) {
                        withAnimation(anim) { tuck = previewTuck }
                    } else {
                        tuck = previewTuck
                    }
                }
            }
            .onEnded { value in
                defer {
                    dragLockedHorizontal = nil
                    dragDirection = 0
                }
                guard !store.showAnnualOverview, dragLockedHorizontal == true else { return }
                if let step = LAATodayCalendarHeaderCard.swipeStep(for: value.translation) {
                    stepPeriod(by: step, continueFromPreview: !reduceMotion)
                } else if activeTurn != nil {
                    // Snap cancelled preview back cleanly.
                    let id = turnSequence
                    LAAGlassMotion.perform(.week, reduceMotion: reduceMotion) {
                        curl = dragDirection == -1 ? 1 : 0
                        tuck = dragDirection == -1 ? 1 : 0
                    }
                    turnTask?.cancel()
                    turnTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(320))
                        guard !Task.isCancelled, activeTurn?.id == id else { return }
                        activeTurn = nil
                        curl = 0
                        tuck = 0
                    }
                }
            }
    }

    private func stepPeriod(by delta: Int, continueFromPreview: Bool = false) {
        feedbackPulse &+= 1
        if store.showAnnualOverview {
            LAAGlassMotion.perform(.bar, reduceMotion: reduceMotion) {
                store.displayYear += delta
            }
            return
        }
        let outgoing = summary
        if reduceMotion {
            withAnimation(LAAGlassMotion.crossFade(.week, reduceMotion: true)) {
                store.moveMonth(by: delta)
            }
            return
        }
        let forward = delta > 0
        let initialCurl = continueFromPreview && forward ? curl : (forward ? 0.0 : 1.0)
        let initialTuck = continueFromPreview && !forward ? tuck : (forward ? 0.0 : 1.0)
        store.moveMonth(by: delta)
        let incoming = store.summary
        startTurn(
            leaf: forward ? outgoing : incoming,
            forward: forward,
            startCurl: initialCurl,
            startTuck: initialTuck
        )
    }

    private func jumpToTodayWithTurn() {
        feedbackPulse &+= 1
        let outgoing = summary
        let nowYM = LAATodayPaymentsEngine.yearMonth(from: store.currentTodayDate)
        let targetCode = nowYM.year * 100 + nowYM.month
        let currentCode = store.displayYear * 100 + store.displayMonth
        if reduceMotion || targetCode == currentCode {
            withAnimation(LAAGlassMotion.crossFade(.week, reduceMotion: reduceMotion)) {
                store.jumpToToday()
            }
            return
        }
        let forward = targetCode > currentCode
        store.jumpToToday()
        let incoming = store.summary
        startTurn(leaf: forward ? outgoing : incoming, forward: forward, startCurl: forward ? 0 : 1, startTuck: forward ? 0 : 1)
    }

    private func jumpToMonthWithTurn(year: Int, month: Int) {
        feedbackPulse &+= 1
        if reduceMotion {
            withAnimation(LAAGlassMotion.crossFade(.bar, reduceMotion: true)) {
                store.jumpToMonth(year: year, month: month)
            }
            return
        }
        store.jumpToMonth(year: year, month: month)
    }

    private func startTurn(leaf: LAAPaymentsMonthSummary, forward: Bool, startCurl: Double, startTuck: Double) {
        turnTask?.cancel()
        turnSequence &+= 1
        let id = turnSequence
        activeTurn = LAAPaymentsMonthTurn(id: id, leaf: leaf, forward: forward)
        curl = startCurl
        tuck = startTuck

        if forward {
            if let weekAnim = LAAGlassMotion.spring(.week, reduceMotion: false) {
                withAnimation(weekAnim) { curl = 1.0 }
            }
            if let barAnim = LAAGlassMotion.spring(.bar, reduceMotion: false)?.delay(0.20) {
                withAnimation(barAnim) { tuck = 1.0 }
            }
            turnTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(480))
                guard !Task.isCancelled, activeTurn?.id == id else { return }
                activeTurn = nil
                curl = 0
                tuck = 0
            }
        } else {
            if let barAnim = LAAGlassMotion.spring(.bar, reduceMotion: false) {
                withAnimation(barAnim) { tuck = 0.0 }
            }
            if let weekAnim = LAAGlassMotion.spring(.week, reduceMotion: false)?.delay(0.10) {
                withAnimation(weekAnim) { curl = 0.0 }
            }
            turnTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled, activeTurn?.id == id else { return }
                activeTurn = nil
                curl = 0
                tuck = 0
            }
        }
    }
}

private struct LAAOptionalPaymentsIdentifier: ViewModifier {
    let id: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let id {
            content.accessibilityIdentifier(id)
        } else {
            content
        }
    }
}
#endif
