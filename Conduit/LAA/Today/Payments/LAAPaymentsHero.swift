#if LAA_BUILD
import LAAKit
import SwiftUI

/// Centered hero amount header for Today › Payments.
/// Keeps all amounts static, tabular, and immediately legible above the calendar pad
/// (`.zIndex(2)` in `LAATodayPaymentsView`) so turning calendar leaves never obscure figures.
struct LAAPaymentsHero: View {
    /// Binding adopted acceptance criterion (`fup_f480ddc0b267`): amounts stay static and immediately
    /// legible without rolling/blur jitter on month transitions.
    static let rollsHeroDigits = false

    let summary: LAAPaymentsMonthSummary
    let annualTotals: [LAAPaymentsYearMonthTotal]
    let showAnnual: Bool
    let today: Date
    let language: AppLanguage
    let onToggleAnnual: () -> Void

    @Environment(\.laaDesktop) private var desktop
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var heroSize: CGFloat = CGFloat(LAAType.canvas.number) * LAAType.platformScale

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    private var period: LAAPaymentsHeroPeriod {
        LAAPaymentsCalendarGrid.heroPeriod(
            year: summary.year,
            month: summary.month,
            showAnnual: showAnnual,
            today: today
        )
    }

    private var annualSum: Int {
        showAnnual ? annualTotals.reduce(0) { $0 + $1.totalYen } : 0
    }

    private var heroAmountValue: Int {
        switch period {
        case .currentMonth: summary.upcomingYen
        case .futureMonth, .pastMonth: summary.totalYen
        case .annual: annualSum
        }
    }

    private var heroAmountIdentifier: String {
        switch period {
        case .currentMonth: "laa.today.payments.upcomingTotal"
        case .futureMonth, .pastMonth, .annual: "laa.today.payments.monthlyTotal"
        }
    }

    private var captionText: String {
        switch period {
        case .currentMonth:
            LAATodayPaymentsCopy.remainingThisMonth(language: language)
        case .futureMonth:
            LAATodayPaymentsCopy.dueInMonth(summary.month, language: language)
        case .pastMonth:
            LAATodayPaymentsCopy.paymentsInMonth(summary.month, language: language)
        case .annual:
            LAACopy.Today.annualTotal
        }
    }

    var body: some View {
        let captionAnimation = LAAGlassMotion.crossFade(.bar, reduceMotion: reduceMotion)
        let toggleHit = desktop ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea

        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: LAASpace.s8) {
                    heroCore(captionAnimation: captionAnimation)
                    periodToggleButton(hitSize: toggleHit)
                }
            } else {
                ZStack(alignment: .topTrailing) {
                    heroCore(captionAnimation: captionAnimation)
                        .padding(.horizontal, toggleHit + LAASpace.s8)
                    periodToggleButton(hitSize: toggleHit)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, LAASpace.s8)
    }

    private func heroCore(captionAnimation: Animation?) -> some View {
        VStack(spacing: LAASpace.s4) {
            Text(verbatim: LAATodayPaymentsEngine.formatYen(heroAmountValue))
                .font(.system(size: heroSize, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(LAAColor.text)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .accessibilityIdentifier(heroAmountIdentifier)

            HStack(spacing: LAASpace.s4) {
                Text(verbatim: captionText)
                    .laaTextStyle(.body)
                    .foregroundStyle(LAAColor.secondaryText)
                    .id("\(period)-\(summary.month)-\(language.rawValue)")
                    .transition(.opacity)
                if period != .annual {
                    Text(verbatim: "·")
                        .laaTextStyle(.body)
                        .foregroundStyle(LAAColor.secondaryText)
                        .accessibilityHidden(true)
                    Text(verbatim: LAATodayPaymentsAccessibility.countLabel(summary.itemCount, language: language))
                        .laaTextStyle(.body)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                        .accessibilityIdentifier("laa.today.payments.count")
                }
            }
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .animation(captionAnimation, value: "\(period)-\(summary.month)")

            supportLine
                .lineLimit(2)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var supportLine: some View {
        switch period {
        case .currentMonth:
            HStack(spacing: LAASpace.s4) {
                Text(verbatim: "\(LAACopy.Today.paid) \(LAATodayPaymentsEngine.formatYen(summary.paidYen))")
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
                    .accessibilityIdentifier("laa.today.payments.paidTotal")
                Text(verbatim: "·")
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
                    .accessibilityHidden(true)
                Text(verbatim: "\(LAACopy.Today.total) \(LAATodayPaymentsEngine.formatYen(summary.totalYen))")
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
                    .accessibilityIdentifier("laa.today.payments.monthlyTotal")
            }
        case .futureMonth, .pastMonth:
            HStack(spacing: LAASpace.s4) {
                Text(verbatim: "\(LAACopy.Today.paid) \(LAATodayPaymentsEngine.formatYen(summary.paidYen))")
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
                    .accessibilityIdentifier("laa.today.payments.paidTotal")
                Text(verbatim: "·")
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
                    .accessibilityHidden(true)
                Text(verbatim: "\(LAACopy.Today.upcoming) \(LAATodayPaymentsEngine.formatYen(summary.upcomingYen))")
                    .laaTextStyle(.note)
                    .monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
                    .accessibilityIdentifier("laa.today.payments.upcomingTotal")
            }
        case .annual:
            Text(verbatim: "\(LAACopy.Today.monthlyAverage) \(LAATodayPaymentsEngine.formatYen(annualSum / 12))")
                .laaTextStyle(.note)
                .monospacedDigit()
                .foregroundStyle(LAAColor.secondaryText)
        }
    }

    private func periodToggleButton(hitSize: CGFloat) -> some View {
        Button(action: onToggleAnnual) {
            Text(verbatim: showAnnual ? LAACopy.Today.monthLabel : LAACopy.Today.yearLabel)
                .laaTextStyle(.secondary)
                .fontWeight(.semibold)
                .foregroundStyle(LAAColor.link)
                .frame(minWidth: hitSize, minHeight: hitSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityLabel(Text(verbatim: showAnnual ? LAACopy.Today.monthLabel : LAACopy.Today.yearLabel))
        .accessibilityIdentifier("laa.today.payments.periodToggle")
    }
}
#endif
