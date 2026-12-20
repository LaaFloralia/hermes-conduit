#if LAA_BUILD
import AppIntents
import SwiftUI
import UIKit
import LAAKit
import WidgetKit
#if LAA_WIDGET_TEST
@testable import Conduit
private final class LAAWidgetTestResources {}
#endif

extension LAAWidgetEmployee: AppEnum {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Employee")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .monet: "Monet", .monetUncensored: "Monet（無検閲）", .cmo: "Flora", .cfo: "Morgan", .cpo: "Kepler",
        .cto: "Ada", .clo: "Solon", .cso: "Talos", .design: "Iris", .researcher: "Fermi",
        .reviewer: "Veritas", .argus: "Argus", .cro: "Shannon"
    ]
}

struct LAAEmployeeWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Employee"
    static let description = IntentDescription("Show an employee on the Home Screen. Chat opens All Staff and Call calls Monet.")
    @Parameter(title: "Employee", default: .monet) var employee: LAAWidgetEmployee
    init() { employee = .defaultEmployee }
}

/// Read the App Group once per medium timeline, not once per future entry.
struct LAAEmployeeWidgetWeather: Sendable {
    let reading: LAAFukuokaWeather.Reading
    let legalURL: URL
    let lightMark: Data?
    let darkMark: Data?

    init?(reading: LAAFukuokaWeather.Reading?, store: LAAFukuokaWeatherStore = .production) {
        guard let reading else { return nil }
        self.reading = reading
        legalURL = store.attributionLegalURL()
        lightMark = store.readAttributionMark(dark: false)
        darkMark = store.readAttributionMark(dark: true)
    }

    static let preview = LAAEmployeeWidgetWeather(reading: .placeholder, store: .init(directory: nil))
}

struct LAAEmployeeWidgetEntry: TimelineEntry {
    let date: Date
    let freshnessAnchor: Date
    let employee: LAAWidgetEmployee
    let chat: WidgetLaunchLink
    let call: WidgetLaunchLink
    let usageLink: WidgetLaunchLink
    let usage: WidgetUsageSnapshot?
    let weather: LAAEmployeeWidgetWeather?
    static let sessionsURL = URL(string: "hortensia://work/sessions")!
    static let weatherURL = URL(string: "hortensia://weather")!

    static func make(employee: LAAWidgetEmployee, snapshot: WidgetSnapshot?, date: Date = Date(), freshnessAnchor: Date? = nil,
                     weather: LAAEmployeeWidgetWeather? = nil) -> Self {
        // Only the fixed rows render; a snapshot an older build saved is
        // reprojected onto them (its AI Ultra rows keep their ids), and
        // anything without a place there (Codex since 2026-11-28, Claude
        // Ultra since 2026-12-09) is dropped.
        let usage = snapshot?.usage.map { usage in
            WidgetUsageSnapshot(meters: LAAWidgetUsageBuilder.widgetMeters(usage), checkedAt: usage.checkedAt,
                                hasOtherUsage: usage.hasOtherUsage ?? false)
        }
        return Self(date: date, freshnessAnchor: freshnessAnchor ?? date, employee: employee,
             // Owner, 2026-12-04: the displayed employee is only the face;
             // Chat always opens All Staff and Call always calls Monet.
             chat: LAAEmployeeWidgetLinks.chat(snapshot: snapshot),
             call: LAAEmployeeWidgetLinks.call(snapshot: snapshot),
             usageLink: WidgetLaunchLink(action: .usage, workspace: nil, reference: nil)!,
             usage: usage, weather: weather)
    }

    func defaultLink(for family: WidgetFamily) -> WidgetLaunchLink {
        if family == .systemMedium { return usageLink }
        // Lock Screen shows one action: Call, or Chat where the employee
        // has no Call button (Monet（無検閲）).
        return family == .systemSmall || !employee.showsCallAction ? chat : call
    }
}

struct LAAEmployeeTimelineProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> LAAEmployeeWidgetEntry {
        .make(employee: .defaultEmployee, snapshot: nil, weather: context.family == .systemMedium ? .preview : nil)
    }
    func snapshot(for configuration: LAAEmployeeWidgetIntent, in context: Context) async -> LAAEmployeeWidgetEntry {
        var weather: LAAEmployeeWidgetWeather?
        if context.family == .systemMedium {
            weather = context.isPreview ? .preview : LAAEmployeeWidgetWeather(reading: LAAFukuokaWeatherStore.production.read())
        }
        return .make(employee: configuration.employee, snapshot: WidgetSnapshotStore.production?.read(), weather: weather)
    }
    func timeline(for configuration: LAAEmployeeWidgetIntent, in context: Context) async -> Timeline<LAAEmployeeWidgetEntry> {
        async let snapshot = LAAWidgetUsageRefresh.refresh()
        var weather: LAAEmployeeWidgetWeather?
        if context.family == .systemMedium {
            weather = LAAEmployeeWidgetWeather(reading: await LAAFukuokaWeatherRefreshCoordinator.shared.refresh())
        }
        return await Self.makeTimeline(configuration: configuration, snapshot: snapshot, weather: weather)
    }

    static func makeTimeline(configuration: LAAEmployeeWidgetIntent, snapshot: WidgetSnapshot?,
                             weather: LAAEmployeeWidgetWeather? = nil) -> Timeline<LAAEmployeeWidgetEntry> {
        let entry = LAAEmployeeWidgetEntry.make(employee: configuration.employee, snapshot: snapshot, weather: weather)
        // Future entries update elapsed labels even if iOS delays the next
        // network reload. Refresh policy is independent of the last entry.
        let ageDates = stride(from: 300, through: 3600, by: 300).map { entry.date.addingTimeInterval(Double($0)) }
            + stride(from: 7200, through: 86400, by: 3600).map { entry.date.addingTimeInterval(Double($0)) }
        let futureDates = Set(ageDates + (entry.usage?.meters ?? []).flatMap { meter in
            [meter.freshUntil, meter.resetsAt,
             meter.observedAt.map { min($0, entry.freshnessAnchor).addingTimeInterval(10 * 60) }].compactMap { $0 }
        }
            .filter { $0 > entry.date }).sorted()
        let future = futureDates.map {
            LAAEmployeeWidgetEntry.make(employee: configuration.employee, snapshot: snapshot, date: $0,
                                        freshnessAnchor: entry.freshnessAnchor, weather: weather)
        }
        return Timeline(entries: [entry] + future, policy: .after(entry.date.addingTimeInterval(15 * 60)))
    }
}

struct LAAEmployeeWidget: Widget {
    static let supportedFamilies: [WidgetFamily] = [.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular]

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: ConduitWidgetKind.employee, intent: LAAEmployeeWidgetIntent.self, provider: LAAEmployeeTimelineProvider()) { entry in
            LAAEmployeeWidgetView(entry: entry)
        }
        .configurationDisplayName(Text(verbatim: LAACopy.widgetDisplayName))
        .description(Text(verbatim: LAACopy.widgetDescription))
        .supportedFamilies(Self.supportedFamilies)
        .contentMarginsDisabled()
    }
}

private extension LAACopy {
    static let widgetDisplayName = "LAA Employee"
    static let widgetDescription = "Show an employee, open All Staff, call Monet, check AI usage and view Fukuoka weather. Medium also opens Sessions."
    static let widgetCall = "Call"
    static let widgetChat = "Chat"
    static let widgetBrand = "LAA"
}

/// How many Usage rows the medium widget drew, so a test can tell a row the
/// layout dropped from one that was never there.
struct LAAWidgetUsageRowsKey: PreferenceKey {
    static let defaultValue: Int? = nil
    static func reduce(value: inout Int?, nextValue: () -> Int?) { value = nextValue() ?? value }
}

/// Direction B 「のぞくモネ」 (owner, 2026-11-27, decision J3): the employee
/// peeks in from the widget's edge, enlarged and cropped by it, under a quiet
/// "LAA" label and name, with icon-only Call and Chat at the top right.
/// Geometry is authored at the 170 pt widget height and scales with it.
enum LAAWidgetPeek {
    static let designHeight: CGFloat = 170
    /// The eye line as a share of the trimmed hero's height (Monet's figure;
    /// every hero is trimmed to its figure, so the anchor carries over).
    static let eye: CGFloat = 0.463
    static let labelTop: CGFloat = 18
    static let leading: CGFloat = 16
    static let iconSize: CGFloat = 20
    /// The actions' vertical centre (icons drawn at y 28–48).
    static let iconCentre: CGFloat = 38
    static let target: CGFloat = 44

    /// The Phosphor paths use ~80% of their box; a fitted SF Symbol fills it.
    static let mediumIconSize = LAAIconSize.row
    static let mediumWeatherSize = LAAIconSize.inline

    struct MediumRow {
        let width: CGFloat
        // On compact widgets only the transparent end of the last link extends
        // into the gutter before Usage. Keep all four glyph centres unchanged.
        var slot: CGFloat { max(target, width / 4) }
        func offset(_ index: Int) -> CGFloat {
            let pitch = (width - 2 * LAASpacing.x1) / 4
            return LAASpacing.x1 + (CGFloat(index) + 0.5) * (pitch - slot)
        }
    }

    static func weatherSymbol(_ name: String) -> String {
        guard name.hasSuffix(".fill") else { return name }
        let outline = String(name.dropLast(".fill".count))
        return UIImage(systemName: outline) == nil ? name : outline
    }
}

struct LAAEmployeeWidgetView: View {
    let entry: LAAEmployeeWidgetEntry
    var familyOverride: WidgetFamily? = nil
    var renderingModeOverride: WidgetRenderingMode? = nil
    var renderedAtOverride: Date? = nil
    /// Tests stand in for StandBy (no container background) with `false`.
    var showsBackgroundOverride: Bool? = nil
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    private var effectiveRenderingMode: WidgetRenderingMode { renderingModeOverride ?? renderingMode }
    private var renderedAt: Date { max(entry.date, renderedAtOverride ?? Date()) }
    private var hasCall: Bool { entry.employee.showsCallAction }

    static func isPast(_ meter: WidgetUsageMeter, entryDate: Date, renderedAt: Date, anchor: Date? = nil) -> Bool {
        meter.isPast(at: max(entryDate, renderedAt), anchor: anchor ?? entryDate)
    }

    var body: some View {
        let current = familyOverride ?? family
        Group {
            switch current {
            case .accessoryRectangular: rectangular
            case .accessoryCircular: circular
            case .systemMedium: medium
            default: small
            }
        }
        .containerBackground(for: .widget) {
            if current == .accessoryRectangular || current == .accessoryCircular { Color.clear } else { LAAColor.surface }
        }
    }

    private var medium: some View {
        GeometryReader { frame in
            // The employee keeps about 46% on the left; the quota rows take
            // the rest (T3's subscription list, 2026-11-25).
            let employeeWidth = max(0, (frame.size.width - LAASpacing.x3 * 2 - 1) * 0.46)
            let ruleX = LAASpacing.x3 + employeeWidth + LAASpacing.x3
            let scale = frame.size.height / LAAWidgetPeek.designHeight
            let eyeLine = 142 * scale
            let heroHeight = 178 * scale
            ZStack(alignment: .topLeading) {
                peekingHero(height: heroHeight, centreX: ruleX / 2, eyeLine: eyeLine)
                    .frame(width: ruleX, height: frame.size.height, alignment: .topLeading)
                    .clipped()
                let row = LAAWidgetPeek.MediumRow(width: ruleX)
                HStack(spacing: 0) {
                    mediumIconAction(entry.call.url, icon: .call, label: LAACopy.widgetCall, target: LAAEmployeeWidgetLinks.callTargetName, row: row, index: 0)
                    mediumIconAction(entry.chat.url, icon: .chat, label: LAACopy.widgetChat, target: LAAEmployeeWidgetLinks.chatTargetName, row: row, index: 1)
                    mediumIconAction(LAAEmployeeWidgetEntry.sessionsURL, icon: .session, label: "Sessions", target: "Work", row: row, index: 2)
                    mediumWeatherAction(row)
                }
                .padding(.top, LAASpacing.x2)
                HStack(spacing: LAASpacing.x3) {
                    Color.clear.frame(width: employeeWidth)
                    Rectangle().fill(LAAColor.separator).frame(width: 1)
                    usageSummary.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .padding(LAASpacing.x3)
            }
        }
        .widgetURL(entry.usageLink.url)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private var small: some View {
        GeometryReader { frame in
            let scale = frame.size.height / LAAWidgetPeek.designHeight
            let lastCentre = frame.size.width - LAAWidgetPeek.target / 2
            ZStack(alignment: .topLeading) {
                if showsBackgroundOverride ?? showsBackground {
                    peekingHero(height: 164 * scale, centreX: frame.size.width * 88 / 170, eyeLine: 134 * scale)
                } else {
                    // StandBy drops the background, and with it the edge
                    // that crops the peek: the employee stands whole.
                    peekingHero(height: 112 * scale, centreX: frame.size.width * 100 / 170, eyeLine: nil,
                                bottom: 166 * scale)
                }
                identity(nameWidth: nameWidth(firstActionCentre: lastCentre - (hasCall ? LAAWidgetPeek.target : 0)))
                actions(lastCentre: lastCentre)
            }
            .frame(width: frame.size.width, height: frame.size.height, alignment: .topLeading)
            .clipped()
        }
        .widgetURL(entry.defaultLink(for: .systemSmall).url)
    }

    /// "LAA" over the employee's name, top left. Georgia carries both: the
    /// widget bundles no display face (LAA Kit keeps fonts to app targets),
    /// and Georgia is the display stack's first face iOS has.
    private var brand: some View {
        Text(verbatim: LAACopy.widgetBrand)
            .font(.custom("Georgia", size: 12, relativeTo: .caption))
            .tracking(12 * 0.11)
            .foregroundStyle(LAAColor.secondaryText)
            .lineLimit(1)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private func employeeName(width: CGFloat, size: CGFloat) -> some View {
        Text(verbatim: entry.employee.name)
            .font(.custom("Georgia", size: size, relativeTo: .title3))
            .foregroundStyle(LAAColor.text)
            .lineLimit(1)
            .minimumScaleFactor(hasCall ? 0.7 : 0.55)
            .frame(width: max(0, width), alignment: .leading)
    }

    private func identity(nameWidth: CGFloat, nameSize: CGFloat = 20) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            brand
            employeeName(width: nameWidth, size: nameSize)
        }
        .padding(.leading, LAAWidgetPeek.leading)
        .padding(.top, LAAWidgetPeek.labelTop)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    /// The name stops short of the first icon, so a tap on it stays the
    /// widget's own link.
    private func nameWidth(firstActionCentre: CGFloat) -> CGFloat {
        firstActionCentre - LAAWidgetPeek.iconSize / 2 - 6 - LAAWidgetPeek.leading
    }

    /// Icon-only Call and Chat, side by side and ending at `lastCentre`;
    /// each icon is 20 pt in a 44 pt target that does not overlap the other.
    private func actions(lastCentre: CGFloat, centreY: CGFloat = LAAWidgetPeek.iconCentre) -> some View {
        ZStack(alignment: .topLeading) {
            if hasCall {
                iconAction(entry.call.url, icon: .call, label: LAACopy.widgetCall, target: LAAEmployeeWidgetLinks.callTargetName)
                    .position(x: lastCentre - LAAWidgetPeek.target, y: centreY)
            }
            iconAction(entry.chat.url, icon: .chat, label: LAACopy.widgetChat, target: LAAEmployeeWidgetLinks.chatTargetName)
                .position(x: lastCentre, y: centreY)
        }
    }

    // Bare line icons (LAA Kit's Phosphor set), like the system's own widget
    // controls: a filled plate reads as a hazy glow on tinted and clear Home Screens.
    private func iconAction(_ url: URL, icon: LAAIcon, label: String, target: String) -> some View {
        Link(destination: url) {
            LAAIconImage(icon, size: LAAWidgetPeek.iconSize)
                .foregroundStyle(LAAColor.link)
                .frame(width: LAAWidgetPeek.target, height: LAAWidgetPeek.target)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(target), \(label)")
    }

    private func mediumIconAction(_ url: URL, icon: LAAIcon, label: String, target: String,
                                  row: LAAWidgetPeek.MediumRow, index: Int) -> some View {
        Link(destination: url) {
            LAAIconImage(icon, size: LAAWidgetPeek.mediumIconSize)
                .foregroundStyle(LAAColor.link)
                .offset(x: row.offset(index))
                .frame(width: row.slot, height: LAAWidgetPeek.target)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(target), \(label)")
    }

    private func mediumWeatherAction(_ row: LAAWidgetPeek.MediumRow) -> some View {
        let symbol = LAAWidgetPeek.weatherSymbol(entry.weather?.reading.symbolName ?? LAAFukuokaWeather.fallbackSymbolName)
        let accessibility = entry.weather.map { "\($0.reading.accessibilityLabel)、Apple Weatherの出典" }
            ?? "\(LAAFukuokaWeather.cityName)の天気、Apple Weatherの出典"
        return Link(destination: LAAEmployeeWidgetEntry.weatherURL) {
            Image(systemName: symbol)
                .resizable().scaledToFit()
                .symbolRenderingMode(.monochrome)
                .fontWeight(.regular)
                .frame(width: LAAWidgetPeek.mediumWeatherSize, height: LAAWidgetPeek.mediumWeatherSize)
                .foregroundStyle(entry.weather != nil ? LAAColor.link : LAAColor.secondaryText.opacity(0.45))
                .offset(x: row.offset(3))
                .frame(width: row.slot, height: LAAWidgetPeek.target)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: accessibility))
    }

    /// The selected employee's hero, fitted into a `height` square whose
    /// centre is `centreX`. With `eyeLine` the figure's eye line sits there
    /// and the widget edge crops the rest; with `bottom` it stands on it.
    private func peekingHero(height: CGFloat, centreX: CGFloat, eyeLine: CGFloat?, bottom: CGFloat? = nil) -> some View {
        let top = eyeLine.map { $0 - LAAWidgetPeek.eye * height } ?? ((bottom ?? height) - height)
        return heroImage
            .scaledToFit()
            .frame(width: height, height: height, alignment: eyeLine == nil ? .bottom : .top)
            .offset(x: centreX - height / 2, y: top)
            .accessibilityHidden(true)
    }

    /// Its own view, so its text sizes read the medium widget's capped
    /// Dynamic Type rather than the environment above the cap.
    private var usageSummary: some View {
        // Six readings with their numbers need the column's width: past
        // xxLarge the names and periods alone would fill it.
        LAAWidgetUsageColumn(entry: entry, renderedAt: renderedAt, renderingMode: effectiveRenderingMode)
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    static func timeText(_ observation: Date, at date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.dateFormat = Calendar.current.isDate(observation, inSameDayAs: date) ? "HH:mm" : "M/d HH:mm"
        if Calendar.current.component(.year, from: observation) != Calendar.current.component(.year, from: date) {
            formatter.dateFormat = "yyyy/M/d HH:mm"
        }
        return formatter.string(from: observation) + " 時点"
    }

    static func displayValue(_ meter: WidgetUsageMeter, entryDate: Date, renderedAt: Date, anchor: Date? = nil) -> String {
        guard meter.hasRecordedValue(at: renderedAt) else { return "Unknown" }
        let note = freshnessText(meter, at: max(entryDate, renderedAt), anchor: anchor ?? entryDate)
        return valueText(meter) + (note.map { " · " + $0 } ?? "")
    }

    static func freshnessText(_ meter: WidgetUsageMeter, at now: Date, anchor: Date? = nil) -> String? {
        guard meter.hasRecordedValue(at: now) else { return nil }
        if meter.resetsAt.map({ !(now < $0) }) == true, let observed = meter.observedAt {
            return LAAUsageAge.text(observed, at: now) + " · Reset"
        }
        guard meter.isPast(at: now, anchor: anchor), let observed = meter.observedAt else { return nil }
        return LAAUsageAge.text(observed, at: now)
    }

    static func valueText(_ meter: WidgetUsageMeter) -> String {
        switch meter.unit {
        case .percent: return percentageText(meter.amount)
        case .usd: return (meter.amount < 0 ? "-$" : "$") + abs(meter.amount).formatted(.number.precision(.fractionLength(2)))
        case .credits: return meter.amount.formatted(.number.locale(Locale(identifier: "ja_JP")).precision(.fractionLength(0...2)))
        }
    }

    static func percentageText(_ value: Double) -> String {
        if value > 0 && value < 0.01 { return "<0.01%" }
        if value < 100 && value > 99.99 { return ">99.99%" }
        return value.formatted(.number.precision(.fractionLength(0...2))) + "%"
    }

    private var accessoryLabel: String { hasCall ? LAACopy.widgetCall : LAACopy.widgetChat }
    /// VoiceOver names where the one action goes, not the employee shown.
    private var accessoryAccessibilityLabel: String {
        let target = hasCall ? LAAEmployeeWidgetLinks.callTargetName : LAAEmployeeWidgetLinks.chatTargetName
        return "\(entry.employee.name), \(target), \(accessoryLabel)"
    }

    /// Lock Screen: the employee peeks in from the bottom left, with no
    /// plate behind it, beside the name and the one action.
    private var rectangular: some View {
        GeometryReader { frame in
            let scale = frame.size.height / 76
            ZStack(alignment: .topLeading) {
                // Owner 2026-11-28 (J28): no square plate and no "LAA" label;
                // keep the peeking employee, the name and Call/Chat.
                peekingHero(height: 76 * scale, centreX: 30 * scale, eyeLine: 58 * scale)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: entry.employee.name)
                        .font(.custom("Georgia", size: 20, relativeTo: .title3))
                        .foregroundStyle(LAAColor.text)
                        .minimumScaleFactor(0.55)
                    HStack(spacing: LAASpacing.x2) {
                        LAAIconImage(hasCall ? .call : .chat, size: 16)
                        Text(verbatim: accessoryLabel)
                            .font(LAAKit.LAAType.operating(.small)).fontWeight(.medium)
                    }
                    .foregroundStyle(LAAColor.text)
                    .padding(.top, LAASpacing.x1)
                }
                .lineLimit(1)
                .padding(.leading, 74 * scale)
                .padding(.trailing, LAASpacing.x2)
                .frame(width: frame.size.width, height: frame.size.height, alignment: .leading)
            }
            .clipShape(ContainerRelativeShape())
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .widgetURL(entry.defaultLink(for: .accessoryRectangular).url)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessoryAccessibilityLabel)
    }

    /// Lock Screen: the employee peeks in from the bottom of the OS disc,
    /// the app icon's gesture.
    private var circular: some View {
        GeometryReader { frame in
            let scale = min(frame.size.width, frame.size.height) / 76
            ZStack(alignment: .topLeading) {
                AccessoryWidgetBackground()
                peekingHero(height: 72 * scale, centreX: frame.size.width / 2, eyeLine: 52 * scale)
            }
            .clipShape(Circle())
        }
        .widgetURL(entry.defaultLink(for: .accessoryCircular).url)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessoryAccessibilityLabel)
    }

    private func widgetImage(_ name: String) -> Image {
        #if LAA_WIDGET_TEST
        Image(name, bundle: Bundle(for: LAAWidgetTestResources.self))
        #else
        Image(name)
        #endif
    }

    /// Tinted and clear Home Screens draw the hero desaturated in the accent
    /// colour rather than in full colour (HIG: reserve full colour).
    @ViewBuilder
    private var heroImage: some View {
        if #available(iOS 18.0, *) {
            widgetImage(entry.employee.heroImage).resizable().widgetAccentedRenderingMode(.accentedDesaturated)
        } else {
            widgetImage(entry.employee.heroImage).resizable()
        }
    }
}

/// The medium widget's Usage column: the two AI Ultra accounts in the owner's
/// order (2026-12-09: AI Ultra 5h / 7d, AI Ultra 2 5h / 7d, then any later
/// account's). Each account's mark and name stand once, in a gutter beside its
/// first row; the row below aligns under it without one. A row is the period (12, muted) and, right-aligned in two
/// columns, the reset time (12, muted, tabular) and the value (widget-only
/// 11pt tabular, % one step smaller and lighter at 9.5pt), over the 4pt square
/// bar from the period's edge to the value's. Under 25% low quota is conveyed
/// by bar length, caution/critical bar & numeric tint (fullColor) and semibold
/// numeric weight (also legible in monochrome/tinted mode) — no ▲ triangle
/// (owner, 2026-12-05). Room runs short in this order: the reset time shortens,
/// then goes, then the provider's name truncates, and only then do rows give
/// way: every account's five-hour reading at once, so the accounts keep the
/// same rows. The weekly rows never do: both Ultra accounts are on every
/// widget (owner, 2026-12-09).
struct LAAWidgetUsageColumn: View {
    /// Widget-only numeric typography scale (decoupled from main-app
    /// `LAAComponentToken.ProviderCard.windowValue` so app cards stay unchanged).
    static let widgetReadingBaseSize: CGFloat = 11
    static let widgetPercentBaseSize: CGFloat = 9.5
    static let widgetValueColumnWidth: CGFloat = 30

    let entry: LAAEmployeeWidgetEntry
    let renderedAt: Date
    var renderingMode: WidgetRenderingMode = .fullColor
    @Environment(\.laaThemeID) private var themeID
    @ScaledMetric(relativeTo: .caption) private var labelSize = LAAComponentToken.ProviderCard.windowLabel
    @ScaledMetric(relativeTo: .caption2) private var readingSize: CGFloat = LAAWidgetUsageColumn.widgetReadingBaseSize
    @ScaledMetric(relativeTo: .caption2) private var percentSize: CGFloat = LAAWidgetUsageColumn.widgetPercentBaseSize
    /// The mark's gutter: the inline icon size, so the mark sits at the
    /// height of the 12 pt line beside it.
    @ScaledMetric(relativeTo: .caption) private var markSize: CGFloat = LAAIconSize.inline
    /// "100%" at the widget value size, so every reset time ends on one line
    /// with extra horizontal breathing room in the narrow widget column.
    @ScaledMetric(relativeTo: .caption2) private var valueWidth: CGFloat = LAAWidgetUsageColumn.widgetValueColumnWidth
    @ScaledMetric(relativeTo: .caption) private var rowPitch: CGFloat = 26

    private typealias Row = LAAWidgetUsageBuilder.Row

    /// How the weekly rows' reset reads; one form for the whole column, so
    /// the times line up. `tight` also hides it and lets the provider's name
    /// truncate, so width alone never costs a row.
    enum ResetForm: CaseIterable { case full, short, hidden, tight }

    /// Every layout the column tries, in order: all the rows with each
    /// form, then one drop step fewer, down to the weekly rows.
    static func candidates(for usage: WidgetUsageSnapshot?) -> [(rows: [LAAWidgetUsageBuilder.Row], form: ResetForm)] {
        let allRows = LAAWidgetUsageBuilder.widgetRows(for: usage)
        let steps = LAAWidgetUsageBuilder.dropSteps(for: usage)
        return (0...steps.count).flatMap { dropped in
            let kept = rows(from: allRows, dropSteps: steps, dropping: dropped)
            return ResetForm.allCases.map { (kept, $0) }
        }
    }

    static var candidates: [(rows: [LAAWidgetUsageBuilder.Row], form: ResetForm)] {
        candidates(for: nil)
    }

    var body: some View {
        let allRows = LAAWidgetUsageBuilder.widgetRows(for: entry.usage)
        let candidates = Self.candidates(for: entry.usage)
        // The first layout whose natural width and height fit; the last,
        // the weekly rows with truncating names, when none does.
        ViewThatFits(in: [.horizontal, .vertical]) {
            // One flat list: ViewThatFits needs each candidate's id unique.
            ForEach(0..<candidates.count, id: \.self) { index in
                usageList(rows: candidates[index].rows, totalCount: allRows.count, reset: candidates[index].form)
            }
        }
        .laaTheme(themeID)
    }

    private static func rows(from allRows: [LAAWidgetUsageBuilder.Row], dropSteps: [[String]], dropping count: Int) -> [LAAWidgetUsageBuilder.Row] {
        let gone = Set(dropSteps.prefix(count).flatMap { $0 })
        return allRows.filter { !gone.contains($0.id) }
    }

    /// The rows left once `count` drop steps have given way, still in widget order.
    static func rows(dropping count: Int, for usage: WidgetUsageSnapshot? = nil) -> [LAAWidgetUsageBuilder.Row] {
        rows(from: LAAWidgetUsageBuilder.widgetRows(for: usage),
             dropSteps: LAAWidgetUsageBuilder.dropSteps(for: usage),
             dropping: count)
    }

    /// Whether the row at `index` opens its provider's group: it alone
    /// carries the mark.
    static func opensProvider(_ rows: [LAAWidgetUsageBuilder.Row], at index: Int) -> Bool {
        index == 0 || rows[index - 1].provider != rows[index].provider
    }

    private func usageList(rows: [Row], totalCount: Int, reset form: ResetForm) -> some View {
        let hidden = totalCount - rows.count
        return VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                let opens = Self.opensProvider(rows, at: index)
                usageRow(row, marked: opens, reset: form)
                    .frame(maxHeight: rowPitch)
                    // Providers part by one step more than their rows; a
                    // tight column gives that step back before a row goes.
                    .padding(.top, opens && index > 0 ? (form == .tight ? LAASpacing.x1 : LAASpacing.x2) : 0)
            }
            if hidden > 0 {
                Text(verbatim: "+\(hidden)")
                    .font(.system(size: labelSize, weight: .medium)).monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
        }
        .preference(key: LAAWidgetUsageRowsKey.self, value: rows.count)
    }

    /// The reading a row shows now: a recorded value whose reset is still
    /// ahead. Past the reset, or with nothing recorded, the row is unknown
    /// until a fresh observation arrives.
    static func shown(_ meter: WidgetUsageMeter?, at date: Date) -> WidgetUsageMeter? {
        guard let meter, meter.unit == .percent, meter.hasRecordedValue(at: date) else { return nil }
        if let reset = meter.resetsAt, !(date < reset) { return nil }
        return meter
    }

    private func usageRow(_ row: Row, marked: Bool, reset form: ResetForm) -> some View {
        let meter = entry.usage?.meters.first { $0.id == row.id }
        let value = Self.shown(meter, at: renderedAt)
        let reset = row.showsReset ? value?.resetsAt : nil
        let resetText: String? = reset.flatMap { date in
            switch form {
            case .full: LAAUsageResetText.full(date, now: renderedAt)
            case .short: LAAUsageResetText.short(date, now: renderedAt)
            case .hidden, .tight: nil
            }
        }
        return VStack(alignment: .leading, spacing: LAASpacing.x1) {
            readingLine(row, marked: marked, value: value, reset: resetText, tight: form == .tight)
            LAAUsageMeterTrack(fraction: value.map { $0.amount / 100 }, animates: false,
                               blockHeight: CGFloat(LAAComponentToken.Meter.barHeight), renderingMode: renderingMode)
                .padding(.leading, markSize + (form == .tight ? LAASpacing.x1 : LAASpacing.x2))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: row.label))
        .accessibilityValue(Text(verbatim: accessibilityValue(value, reset: reset)))
        .accessibilityIdentifier("laa.widget.usage.\(row.id)")
    }

    private func readingLine(_ row: Row, marked: Bool, value: WidgetUsageMeter?, reset: String?, tight: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: tight ? LAASpacing.x1 : LAASpacing.x2) {
            Group {
                if marked {
                    LAAUsageProviderMark(provider: row.provider, size: markSize)
                } else {
                    Color.clear.frame(width: markSize, height: markSize)
                }
            }
            // The mark's centre on the line's x-height.
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + labelSize * 0.36 }
            if marked {
                // The provider's name on its first row only (2026-11-28).
                Text(verbatim: row.name)
                    .font(.system(size: labelSize, weight: .medium)).foregroundStyle(LAAColor.text)
                    .lineLimit(1).truncationMode(.tail)
                    // Tight: measured as nothing, so width alone never costs
                    // a row, then drawn in all the room the row has left.
                    .frame(minWidth: tight ? 0 : nil, idealWidth: tight ? 0 : nil,
                           maxWidth: tight ? .infinity : nil, alignment: .leading)
                    .layoutPriority(tight ? 1 : 0)
            }
            Text(verbatim: row.period.abbreviation)
                .font(.system(size: labelSize)).foregroundStyle(LAAColor.secondaryText)
                .lineLimit(1).fixedSize(horizontal: true, vertical: false)
            Spacer(minLength: LAASpacing.x1)
            if let reset {
                Text(verbatim: reset).font(.system(size: labelSize)).monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1).fixedSize()
            }
            reading(value)
        }
        // Keep the row's intrinsic text height for ViewThatFits.
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The value, right-aligned in a compact widget column; an unknown reading
    /// says 「未取得」 over the bare track, never 0%. Low quota (<25%) is
    /// expressed by bar length, caution/critical tint (fullColor), and semibold
    /// numeric emphasis (legible in monochrome/tinted mode as well) without ▲.
    private func reading(_ value: WidgetUsageMeter?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 1) {
            if let value {
                let level = LAAMeterLevel(remaining: value.amount / 100)
                let isLow = level == .caution || level == .critical
                let valueColor: Color = {
                    guard renderingMode == .fullColor else { return LAAColor.text }
                    switch level {
                    case .critical: return LAAColor.critical
                    case .caution: return LAAColor.caution
                    default: return LAAColor.text
                    }
                }()
                let text = LAAEmployeeWidgetView.percentageText(value.amount)
                Text(verbatim: String(text.dropLast()))
                    .font(.system(size: readingSize, weight: isLow ? .semibold : .medium)).monospacedDigit()
                    .foregroundStyle(valueColor)
                Text(verbatim: "%")
                    .font(.system(size: percentSize, weight: .regular))
                    .foregroundStyle(isLow ? valueColor : LAAColor.secondaryText)
            } else {
                Text(verbatim: LAAWidgetUsageBuilder.notFetched)
                    .font(.system(size: readingSize))
                    .foregroundStyle(LAAColor.secondaryText)
            }
        }
        .lineLimit(1)
        .fixedSize()
        .frame(minWidth: valueWidth, alignment: .trailing)
    }

    private func accessibilityValue(_ value: WidgetUsageMeter?, reset: Date?) -> String {
        guard let value else { return "Unknown" }
        let text = LAAEmployeeWidgetView.displayValue(value, entryDate: entry.date, renderedAt: renderedAt,
                                                     anchor: entry.freshnessAnchor)
        return reset.map { text + ", Reset " + LAAUsageResetText.full($0, now: renderedAt) } ?? text
    }
}
#endif
