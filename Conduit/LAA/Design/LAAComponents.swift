#if LAA_BUILD
import LAAKit
import SwiftUI

/// Unified vertical rhythm and inner tab bar metrics across all five Hortensia tabs (owner, 2026-12-07).
enum LAATabHeaderLayout {
    /// Balanced starting Y inset on iPhone (midpoint between old Astrantia 12pt and toolbar tabs 48-60pt).
    static let topInsetIPhone: CGFloat = LAASpace.s16 + LAASpace.s4
    /// Desktop top inset aligned across Mac list/root columns.
    static var topInsetMac: CGFloat { LAASpace.s16 * LAAType.platformScale }
    /// Canonical inner tab bar visual height matching Work's inner switcher.
    static var innerTabTrackHeightIPhone: CGFloat { LAAControl.IPhone.secondary.height }
    static var innerTabTrackHeightMac: CGFloat { LAAControl.Mac.secondary.height * LAAType.platformScale }
    /// Canonical selected pill height inside iPhone Liquid Glass inner tab bars.
    static var innerTabPillHeightIPhone: CGFloat { LAAControl.IPhone.secondary.height - LAASpace.s8 }
}

struct LAAScreenHeader: View {
    let title: String
    var identifier = ""
    @ScaledMetric(relativeTo: .largeTitle) private var titleSize = LAAType.canvas.title * LAAType.platformScale
    var body: some View {
        Text(verbatim: title).font(LAAType.display(titleSize)).foregroundStyle(LAAColor.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader).accessibilityIdentifier(identifier)
    }
}

/// Unified root tab header: title on the left, inline glass chrome actions on the right.
/// Guarantees pixel-identical title starting Y-position across Chat, Work, Plan, Doc, and Astrantia.
struct LAATabHeaderRow<Trailing: View>: View {
    let title: String
    var identifier = ""
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.laaProfileSheet) private var profileSheet

    private var heading: some View {
        HStack(spacing: LAASpace.s8) {
            LAAProfileButton()
            LAAScreenHeader(title: title, identifier: identifier)
        }
    }

    @ViewBuilder private var actions: some View {
        if Trailing.self != EmptyView.self {
            LAAGlassClusterScope(spacing: LAASpace.s4) { trailing() }
        }
    }

    var body: some View {
        Group {
            if profileSheet != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: LAASpace.s8) {
                        heading.fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: 0)
                        actions
                    }
                    VStack(alignment: .trailing, spacing: LAASpace.s8) {
                        heading
                        actions
                    }
                }
            } else {
                HStack(spacing: LAAButtonMetrics.clusterSpacing) {
                    LAAScreenHeader(title: title, identifier: identifier)
                    actions
                }
            }
        }
        .frame(minHeight: LAAButtonMetrics.chromeSurfaceHit, alignment: .center)
    }
}

extension LAATabHeaderRow where Trailing == EmptyView {
    init(title: String, identifier: String = "") {
        self.init(title: title, identifier: identifier) { EmptyView() }
    }
}

/// Shared Usage gauge chrome icon button used in both Chat and Work headers.
struct LAAUsageGaugeButton: View {
    @ObservedObject var usageState: LAAUsageState
    var identifier: String
    let action: (LAAUsagePresentation) -> Void
    @Environment(\.laaPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Namespace private var gauge

    var body: some View {
        if #available(iOS 18, *), !reduceMotion, !forceReduceMotion {
            button(source: gauge)
                .matchedTransitionSource(id: LAAUsagePresentation.gaugeID, in: gauge)
        } else {
            button(source: nil)
        }
    }

    private func button(source: Namespace.ID?) -> some View {
        let lowest = LAAUsageGauge.lowestWeeklyRemaining(usageState.usage.value ?? [])
        let usageLevel = LAAMeterLevel(remainingPercent: lowest)
        return LAAChromeIconButton(systemName: LAAUsageGauge.symbol(lowest), label: "Usage", identifier: identifier,
                                   tint: usageLevel == .unknown ? LAAColor.secondaryText : palette.meter(usageLevel),
                                   action: { action(LAAUsagePresentation(source: source)) })
            .accessibilityValue(Text(verbatim: lowest.map {
                LAACopy.Usage.lowestWeekly + " " + $0.formatted(.number.precision(.fractionLength(0))) + "%"
            } ?? ""))
    }
}

struct LAASectionHeader<MenuContent: View>: View {
    let title: String
    private let menu: MenuContent
    init(_ title: String, @ViewBuilder menu: () -> MenuContent) {
        self.title = title; self.menu = menu()
    }
    var body: some View {
        HStack {
            Text(verbatim: title).laaTextStyle(.section).foregroundStyle(LAAColor.text)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: LAASpacing.x2)
            if MenuContent.self != EmptyView.self {
                LAAChromeIconMenu(icon: .more, label: "\(title)のメニュー") { menu }
            }
        }.textCase(nil)
    }
}
extension LAASectionHeader where MenuContent == EmptyView {
    init(_ title: String) { self.init(title) { EmptyView() } }
}

/// A single glass track for the phone and desktop segment controls.
struct LAASegmentedControl<Value: Hashable>: View {
    let values: [Value]
    @Binding var selection: Value
    let title: (Value) -> String
    var identifier: (Value) -> String = { _ in "" }
    /// A small number after a segment's name (Chat's unread Routines); nil for none.
    var count: (Value) -> Int? = { _ in nil }
    var compact: Bool = false

    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var trackWidth: CGFloat = 0
    @State private var segmentFrames: [Int: CGRect] = [:]
    @State private var dragX: CGFloat? = nil
    @State private var dragHoverIndex: Int? = nil
    @State private var suppressTap = false
    @GestureState private var fingerDown = false

    private static var trackSpace: String { "laa.segmented.track" }
    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    private var isDragging: Bool { dragX != nil }

    /// Where one segment ends and the next begins must read at a glance: the
    /// selected segment sits on the selection tint (the sidebar's pair, not the
    /// paper-white surface that vanished into the glass, so "Works" and "Drive"
    /// read as one word; the owner, 2026-11-11), and a hairline stands between
    /// two unselected neighbours, as in the system control.
    var body: some View {
        let isMac = LAAPlatform.current == .mac
        let trackHeight: CGFloat = isMac ? LAATabHeaderLayout.innerTabTrackHeightMac : LAATabHeaderLayout.innerTabTrackHeightIPhone
        let innerMinHeight: CGFloat = isMac ? (22 * LAAType.platformScale) : LAATabHeaderLayout.innerTabPillHeightIPhone
        let hitHeight = LAASpacing.minimumTouchTarget
        let tapPad: CGFloat = max(0, (hitHeight - innerMinHeight) / 2)
        let inset = CGFloat(LAASpace.s4)
        let itemWidth = max(1, (trackWidth - 2 * inset) / CGFloat(max(values.count, 1)))
        let activeValue = dragHoverIndex.flatMap { values.indices.contains($0) ? values[$0] : nil } ?? selection

        HStack(spacing: 0) {
            ForEach(Array(values.enumerated()), id: \.element) { index, value in
                let selected = selection == value
                let lit = activeValue == value
                if index > 0 {
                    Rectangle().fill(LAAColor.separator)
                        .frame(width: LAAStroke.rule, height: compact ? 11 : LAASpace.s12)
                        .opacity(lit || activeValue == values[index - 1] ? 0 : 1)
                        .accessibilityHidden(true)
                }
                Button {
                    guard !suppressTap else {
                        suppressTap = false
                        return
                    }
                    LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion) {
                        selection = value
                    }
                } label: {
                    // Center-align text + notification badge and give horizontal inset so circular
                    // badges never collide with capsule endcaps or clip vertically (owner, 2026-12-07).
                    HStack(alignment: .center, spacing: LAASpace.s4) {
                        Text(verbatim: title(value))
                            .laaTextStyle(compact ? .note : .secondary).fontWeight(lit ? .semibold : .medium)
                            .monospacedDigit()
                            .foregroundStyle(lit ? LAAColor.link : LAAColor.text)
                        if let number = count(value), number > 0 {
                            LAANotificationBadge(count: number, style: .prominent, size: .compact, separationRing: false)
                                .accessibilityHidden(true)
                        }
                    }
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, LAASpace.s8)
                        .frame(maxWidth: compact ? nil : .infinity, minHeight: innerMinHeight)
                        .fixedSize(horizontal: compact, vertical: false)
                        .background {
                            if selected && !isDragging {
                                LAAGlassTravelingLens(id: "selection", in: pill)
                            }
                        }
                        .padding(.vertical, tapPad)
                        .contentShape(Rectangle())
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.trackSpace)) } action: { frame in
                            if compact, segmentFrames[index] != frame {
                                segmentFrames[index] = frame
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier(identifier(value))
                .accessibilityShowsLargeContentViewer { Text(verbatim: title(value)) }
            }
        }
        .padding(.horizontal, LAASpace.s4)
        .frame(minHeight: hitHeight)
        .frame(height: typeSize.isAccessibilitySize ? nil : hitHeight)
        .background(alignment: .leading) {
            if let x = dragX, values.count > 1, trackWidth > 2 * inset {
                let geom = liftedLensGeometry(atX: x, itemWidth: itemWidth, inset: inset)
                LAAGlassTravelingLens(lifted: true)
                    .frame(width: geom.width, height: innerMinHeight)
                    .offset(x: geom.centerX - geom.width / 2)
                    .animation(LAAGlassMotion.follow(reduceMotion: reduceMotion), value: dragX)
            }
        }
        .background {
            Color.clear
                // laa-design:allow pill Interactive Liquid Glass segmented control follows OS capsule geometry.
                .laaInteractiveGlass(in: Capsule(), interactive: true)
                .padding(.vertical, max(0, (hitHeight - trackHeight) / 2))
        }
        .coordinateSpace(.named(Self.trackSpace))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if abs(width - trackWidth) >= 0.5 { trackWidth = width }
        }
        .simultaneousGesture(slideGesture(itemWidth: itemWidth, inset: inset))
        .sensoryFeedback(.selection, trigger: selection)
        .sensoryFeedback(.selection, trigger: dragHoverIndex) { old, new in
            old != nil && new != nil && old != new
        }
        .onChange(of: fingerDown) { _, down in
            guard !down else { return }
            Task { @MainActor in
                if !fingerDown, dragX != nil { endSlide() }
            }
        }
        // The track is one line: past this size the names no longer fit and
        // each one shrank on its own. Touch and hold shows a name large.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func slideGesture(itemWidth: CGFloat, inset: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.trackSpace))
            .updating($fingerDown) { _, down, _ in down = true }
            .onChanged { value in
                guard values.count > 1, trackWidth > 2 * inset else { return }
                if dragX == nil, abs(value.translation.height) > abs(value.translation.width) {
                    return
                }
                let x = value.location.x
                let hover = hoveredIndex(atX: x, itemWidth: itemWidth, inset: inset)
                dragX = x
                if hover != dragHoverIndex { dragHoverIndex = hover }
            }
            .onEnded { value in
                guard dragX != nil else { return }
                let targetIndex = hoveredIndex(atX: value.location.x, itemWidth: itemWidth, inset: inset)
                endSlide()
                suppressTap = true
                Task { @MainActor in suppressTap = false }
                if values.indices.contains(targetIndex), values[targetIndex] != selection {
                    LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion) {
                        selection = values[targetIndex]
                    }
                }
            }
    }

    private func endSlide() {
        dragX = nil
        dragHoverIndex = nil
    }

    private func hoveredIndex(atX x: CGFloat, itemWidth: CGFloat, inset: CGFloat) -> Int {
        if compact, segmentFrames.count == values.count {
            if let hit = (0..<values.count).first(where: { segmentFrames[$0].map { x >= $0.minX && x <= $0.maxX } == true }) {
                return hit
            }
            if let first = segmentFrames[0], x < first.minX { return 0 }
            return values.count - 1
        }
        return LAAGlassTravelingLens.index(atX: x, count: values.count, itemWidth: itemWidth, inset: inset)
    }

    private func liftedLensGeometry(atX x: CGFloat, itemWidth: CGFloat, inset: CGFloat) -> (centerX: CGFloat, width: CGFloat) {
        if compact, segmentFrames.count == values.count,
           let first = segmentFrames[0], let last = segmentFrames[values.count - 1] {
            let hover = dragHoverIndex ?? hoveredIndex(atX: x, itemWidth: itemWidth, inset: inset)
            let width = segmentFrames[hover]?.width ?? itemWidth
            let clamped = min(max(x, first.midX), last.midX)
            return (clamped, width)
        }
        let center = LAAGlassTravelingLens.clampedCenterX(x, count: values.count, itemWidth: itemWidth, inset: inset)
        return (center, itemWidth)
    }
}

struct LAABackToolbar: ToolbarContent {
    let action: () -> Void

    @ToolbarContentBuilder var body: some ToolbarContent {
        if #available(iOS 26.0, *) { item.sharedBackgroundVisibility(.hidden) }
        else { item }
    }

    private var item: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            LAAToolbarIconButton(systemName: "chevron.left", label: "Back", identifier: "BackButton",
                                 tint: LAAColor.text, action: action)
        }
    }
}

struct LAASettingsToolbar: ToolbarContent {
    let action: () -> Void

    @ToolbarContentBuilder var body: some ToolbarContent {
        if LAASettingsEntry.showsToolbarGear {
            if #available(iOS 26.0, *) { item.sharedBackgroundVisibility(.hidden) }
            else { item }
        }
    }

    private var item: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) { LAASettingsButton(action: action) }
    }
}

enum LAADateText {
    static let locale = Locale(identifier: "ja_JP")

    enum Format: String, CaseIterable {
        case time = "H:mm"
        case dateFile = "yyyy-MM-dd"
        case day = "M月d日（E）"
        case monthDay = "M月d日"
        case yearMonth = "yyyy年M月"
        case dayNumber = "d"
        case weekday = "E"
        case dayTime = "M月d日（E） H:mm"
        case monthDayTime = "M月d日 H:mm"
        case yearDay = "yyyy年M月d日（E）"
        case weekdayTime = "E H:mm"
    }

    private static let formatters = Dictionary(uniqueKeysWithValues: Format.allCases.map { format in
        (format, makeFormatter(format, timeZone: .autoupdatingCurrent))
    })

    private static func makeFormatter(_ format: Format, timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = format.rawValue
        return formatter
    }

    private static func formatter(_ format: Format, timeZone: TimeZone) -> DateFormatter {
        if timeZone == .autoupdatingCurrent, let shared = formatters[format] { return shared }
        return makeFormatter(format, timeZone: timeZone)
    }

    static func string(_ date: Date, _ format: Format, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        formatter(format, timeZone: timeZone).string(from: date)
    }

    static func calendarDate(_ value: String, timeZone: TimeZone = .autoupdatingCurrent) -> Date? {
        guard value.count == 10 else { return nil }
        let formatter = formatter(.dateFile, timeZone: timeZone)
        guard let date = formatter.date(from: value), formatter.string(from: date) == value else { return nil }
        return date
    }

    static func noteTitle(_ name: String) -> String {
        guard let date = calendarDate(name) else { return name }
        return string(date, .day)
    }

    static func dueDay(
        _ value: String?, now: Date = Date(), timeZone: TimeZone = .autoupdatingCurrent
    ) -> (label: String, urgent: Bool)? {
        guard let value, let date = calendarDate(value, timeZone: timeZone) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        // A date-only task is due through the end of that local day.
        guard let endOfDay = calendar.date(byAdding: .day, value: 1, to: date) else { return nil }
        let timeRemaining = endOfDay.timeIntervalSince(now)
        return (string(date, .day, timeZone: timeZone), !(timeRemaining > 24 * 60 * 60))
    }

    static func relative(_ date: Date, now: Date = .now) -> String {
        let interval = now.timeIntervalSince(date)
        let seconds = abs(interval)
        let amount: String
        switch seconds {
        case ..<60: return "たった今"
        case ..<3_600: amount = "\(Int(seconds / 60))分"
        case ..<86_400: amount = "\(Int(seconds / 3_600))時間"
        case ..<604_800: amount = "\(Int(seconds / 86_400))日"
        default: return string(date, .day)
        }
        return amount + (interval >= 0 ? "前" : "後")
    }
}

/// A section of rows on the same paper background as the screen.
struct LAAListSurface<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
struct LAAListDivider: View {
    var body: some View { EmptyView() }
}
struct LAAListRow<Content: View>: View {
    private let action: (() -> Void)?
    private let content: Content
    init(action: (() -> Void)? = nil, @ViewBuilder content: () -> Content) {
        self.action = action; self.content = content()
    }
    var body: some View {
        if let action {
            Button(action: action) { row }.buttonStyle(LAAListRowStyle())
        } else { row }
    }
    private var row: some View {
        content.laaTextStyle(.rowTitle).foregroundStyle(LAAColor.text)
            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumRowHeight, alignment: .leading)
            .padding(.horizontal, LAASpace.s16).padding(.vertical, LAASpace.s4).contentShape(Rectangle())
    }
}
struct LAAListRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background {
            LAAListRowChrome(selected: configuration.isPressed, hovered: false)
        }
    }
}

/// The fill is independent of the contents and their hit area.
struct LAAListRowChrome: View {
    let selected: Bool
    let hovered: Bool

    var body: some View {
        if selected || hovered {
            RoundedRectangle(cornerRadius: LAARadius.selection)
                .fill(selected ? LAAColor.selectionFill : LAAColor.subtleSurface)
                .padding(.horizontal, LAASpace.s8)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    /// Apply to the label, not the enclosing Button.
    func laaControlHitTarget() -> some View {
        frame(minWidth: LAASpacing.minimumTouchTarget, minHeight: LAASpacing.minimumTouchTarget)
            .contentShape(Rectangle())
    }
}

/// One inline status line: use it beside cached data, not instead of it.
struct LAAReconnectNotice: View {
    let active: Bool

    var body: some View {
        Group {
            if active { Text("Reconnecting") }
            else { Text("Showing saved content") }
        }
            .laaTextStyle(.secondary)
            .foregroundStyle(LAAColor.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, LAASpace.s8)
            .overlay(alignment: .leading) {
                Rectangle().fill(LAAColor.link).frame(width: LAAStroke.ruleStrong)
                    .accessibilityHidden(true)
            }
    }
}

/// Keep the sheet's toolbar placement and use the kit's platform hit area.
struct LAACloseButton: View {
    var label = "Close"
    let action: () -> Void

    var body: some View {
        LAAChromeIconButton(icon: .close, label: label, tint: LAAColor.text, action: action)
    }
}

struct LAAToolbarIconButton: View {
    let systemName: String
    let label: String
    var identifier = ""
    var tint = LAAColor.link
    let action: () -> Void
    var body: some View {
        LAAChromeIconButton(systemName: systemName, label: label, identifier: identifier, tint: tint, action: action)
    }
}

struct LAACompactGlassIcon: View {
    let icon: LAAIcon?
    var systemName = ""
    var tint = LAAColor.link
    var body: some View { LAAChromeIconSurface(icon: icon, systemName: systemName, tint: tint) }
}

/// Each control gets a separate ToolbarItem, including on Catalyst.
struct LAAScreenToolbar: ToolbarContent {
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.laaBehindSettingsCard) private var behindSettingsCard
    let createLabel: String
    var createIdentifier = ""
    var canCreate = true
    let create: () -> Void
    let settings: () -> Void
    @ToolbarContentBuilder var body: some ToolbarContent {
        if !behindSettingsCard {
            createItem
            if !desktop && LAASettingsEntry.showsToolbarGear { settingsItem }
        }
    }
    @ToolbarContentBuilder private var createItem: some ToolbarContent {
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: .topBarTrailing) { createButton }.sharedBackgroundVisibility(.hidden)
        } else { ToolbarItem(placement: .topBarTrailing) { createButton } }
    }
    @ToolbarContentBuilder private var settingsItem: some ToolbarContent {
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: .topBarLeading) { settingsButton }.sharedBackgroundVisibility(.hidden)
        } else { ToolbarItem(placement: .topBarLeading) { settingsButton } }
    }
    private var createButton: some View {
        LAAToolbarIconButton(systemName: "plus", label: createLabel, identifier: createIdentifier, action: create)
            .disabled(!canCreate)
    }
    private var settingsButton: some View {
        LAAToolbarIconButton(systemName: "gearshape", label: LAACopy.settings, identifier: "laa.settings.open", action: settings)
    }

}

enum LAAButtonKind { case primary, secondary, text, destructive }
struct LAATactileButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.isEnabled) private var enabled

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .opacity(enabled ? (configuration.isPressed ? 0.82 : 1) : 0.45)
            .animation(LAAGlassMotion.spring(.tactilePress, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

struct LAAActionButtonStyle: ButtonStyle {
    let kind: LAAButtonKind
    func makeBody(configuration: Configuration) -> some View {
        LAAActionButtonLabel(kind: kind, isPressed: configuration.isPressed, label: configuration.label)
    }
}
private struct LAAActionButtonLabel<Label: View>: View {
    let kind: LAAButtonKind
    let isPressed: Bool
    let label: Label
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    private var size: LAAControlSize {
        switch (LAAPlatform.current, kind) {
        case (.mac, .primary): LAAControl.Mac.primary
        case (.iphone, .primary): LAAControl.IPhone.primary
        case (.mac, _): LAAControl.Mac.secondary
        case (.iphone, _): LAAControl.IPhone.secondary
        }
    }

    private var foreground: Color {
        switch kind {
        case .primary: LAAColor.filledButtonText
        case .secondary: LAAColor.text
        case .text: LAAColor.link
        case .destructive: LAAColor.end
        }
    }

    var body: some View {
        let k = LAAType.platformScale
        let s = size
        let hit = (LAAPlatform.current == .mac ? LAAControl.Mac.hitArea : LAAControl.IPhone.hitArea) * k
        let shape = RoundedRectangle(cornerRadius: s.radius * k, style: .continuous)
        label
            .laaFont(s.label * k, weight: s.weight >= 600 ? .semibold : .medium)
            .lineLimit(1)
            .padding(.horizontal, kind == .text ? 0 : s.paddingH * k)
            .frame(minHeight: s.height * k)
            .foregroundStyle(foreground)
            .background {
                switch kind {
                case .primary: shape.fill(LAAColor.filledButton.opacity(isPressed ? 0.85 : 1))
                case .secondary, .destructive: shape.fill(isPressed ? LAAColor.selectionFill : LAAColor.surface)
                case .text: Color.clear
                }
            }
            .overlay {
                if kind == .secondary || kind == .destructive {
                    shape.strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
                }
            }
            .frame(minWidth: hit, minHeight: hit)
            .contentShape(Rectangle())
            .opacity(enabled ? (isPressed && kind == .text ? 0.82 : 1) : 0.45)
            .animation(LAAGlassMotion.spring(.tactilePress, reduceMotion: reduceMotion), value: isPressed)
    }
}

extension View {
    func laaButton(_ kind: LAAButtonKind = .secondary) -> some View { buttonStyle(LAAActionButtonStyle(kind: kind)) }
}
struct LAAStatusTag: View {
    let title: String
    var attention = false
    var body: some View {
        Text(verbatim: markedTitle).laaTextStyle(.note).fontWeight(.semibold)
            .foregroundStyle(waiting ? LAAColor.background : failed ? LAAColor.attention : complete ? LAAColor.secondaryText : LAAColor.link)
            .padding(.horizontal, LAASpace.s8).padding(.vertical, LAASpace.s4)
            .background(waiting ? LAAColor.attention : failed || complete ? LAAColor.subtleSurface : LAAColor.selectionFill,
                        in: RoundedRectangle(cornerRadius: LAARadius.small))
    }
}
private extension LAAStatusTag {
    var waiting: Bool { attention || title.contains("判断待ち") }
    var failed: Bool { title.contains("失敗") }
    var complete: Bool { title.contains("完了") }
    var markedTitle: String {
        guard !["●", "?", "✓", "!"].contains(where: title.hasPrefix) else { return title }
        let mark = waiting ? "?" : failed ? "!" : complete ? "✓" : "●"
        return "\(mark) \(title)"
    }
}

struct LAAActivityDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.laaTabActive) private var tabActive
    @ObservedObject private var appActivity = LAAAppActivity.shared

    static func shouldAnimate(
        reduceMotion: Bool,
        scenePhase: ScenePhase,
        visibleActive: Bool,
        tabActive: Bool = true
    ) -> Bool {
        !reduceMotion && scenePhase == .active && visibleActive && tabActive
    }

    var body: some View {
        let still = !Self.shouldAnimate(
            reduceMotion: reduceMotion,
            scenePhase: scenePhase,
            visibleActive: appActivity.isVisibleActive,
            tabActive: tabActive
        )
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: still)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate * 4
            HStack(spacing: LAASpacing.x1) {
                ForEach(0..<3) { index in
                    Circle().fill(LAAColor.link)
                        .frame(width: LAASpacing.x1, height: LAASpacing.x1)
                        .opacity(still ? 0.7 : 0.70 + 0.27 * sin(phase - Double(index) * 1.1))
                }
            }
        }.accessibilityHidden(true)
    }
}

struct LAALoadingDots: View {
    @State private var visible = false

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, minHeight: 88)
            .overlay { if visible { LAAActivityDots() } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "Loading"))
            #if DEBUG
            .accessibilityIdentifier("laa.lab.loading")
            #endif
            .accessibilityHidden(!visible)
            .task {
                do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                visible = true
            }
    }
}

struct LAAInlineFailure: View {
    let reason: String
    let retry: () -> Void
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: reason).laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
            Spacer(minLength: 0)
            Button(action: retry) { Text(verbatim: "Retry") }.laaButton(.text).fixedSize()
        }
    }
}
struct LAAEmptyState: View {
    let message: String
    var body: some View {
        Text(verbatim: message).laaTextStyle(.body).foregroundStyle(LAAColor.secondaryText)
            .multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 112)
            #if DEBUG
            .accessibilityIdentifier("laa.lab.empty")
            #endif
    }
}
#endif
