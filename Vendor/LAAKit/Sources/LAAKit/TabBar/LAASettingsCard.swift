import SwiftUI

// Rows for the settings card that LAA's profile picture opens (tokens `tabBar.iphone.card`). The card is glass; these
// rows sit on it directly — never glass themselves (no nesting), separated by 1 pt `rule` lines. Rows are the
// settings the owner changes most, as direct controls, then one `LAASettingsCardEntry` to the full settings.

/// A setting row: icon, short name, and its control on the right (toggle, choice, status + action).
public struct LAASettingsCardRow<Trailing: View>: View {
    let title: String
    let icon: LAAIcon
    let trailing: Trailing
    @Environment(\.laaPalette) private var basePalette
    @Environment(\.colorScheme) private var scheme
    private var palette: LAAPalette { basePalette.matching(scheme) }

    public init(_ title: String, icon: LAAIcon, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.icon = icon
        self.trailing = trailing()
    }

    @Environment(\.dynamicTypeSize) private var typeSize

    public var body: some View {
        Group {
            // Accessibility sizes: the control moves under its name, at full width, so neither wraps per letter.
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: LAASpace.s4) {
                    label
                    trailing
                }
                .padding(.vertical, LAASpace.s8)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: LAASpace.s12) {
                    label
                    Spacer(minLength: LAASpace.s8)
                    trailing
                }
            }
        }
        .frame(minHeight: LAAPlatform.current.canvas.rowMinHeight)
        .accessibilityElement(children: .combine)
    }

    private var label: some View {
        HStack(spacing: LAASpace.s12) {
            LAAIconImage(icon, size: LAAIconSize.row)
                .foregroundStyle(palette.textMuted)
            Text(title)
                .laaFont(LAAPlatform.current.canvas.body)
                .foregroundStyle(palette.text)
                .lineLimit(2)
                .layoutPriority(1)
        }
    }
}

/// A row that opens something (a settings page, the full settings). No trailing chevron (DESIGN.md: no ">").
public struct LAASettingsCardButton: View {
    let title: String
    let icon: LAAIcon
    let value: String?
    let action: () -> Void
    @Environment(\.laaPalette) private var basePalette
    @Environment(\.colorScheme) private var scheme
    private var palette: LAAPalette { basePalette.matching(scheme) }

    public init(_ title: String, icon: LAAIcon, value: String? = nil, action: @escaping () -> Void) {
        self.title = title; self.icon = icon; self.value = value; self.action = action
    }

    @Environment(\.dynamicTypeSize) private var typeSize

    public var body: some View {
        let platform = LAAPlatform.current
        let size = platform.secondaryControl
        return Button(action: action) {
            HStack(spacing: LAASpace.s12) {
                LAAIconImage(icon, size: platform.iconControl.icon)
                    .foregroundStyle(palette.accent)
                // Accessibility sizes: the value sits under the name instead of beside it.
                let stack = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                                                         : AnyLayout(HStackLayout(spacing: LAASpace.s8))
                stack {
                    Text(title)
                        .laaFont(size.label)
                        .foregroundStyle(palette.text)
                        .lineLimit(2)
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    if let value {
                        Text(value)
                            .laaFont(LAAPlatform.current.canvas.small)
                            .foregroundStyle(palette.textMuted)
                            .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                            .truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .buttonStyle(LAACardRowPressStyle(size: size))
    }
}

public extension EnvironmentValues {
    /// Closes the card that hosts these rows (the bar collapses, the sidebar popover closes). Rows that open
    /// another surface call it first.
    @Entry var laaCloseSettingsCard: (@MainActor () -> Void)? = nil
}

/// The last row: the full settings. Closes the card, then opens Settings.
public struct LAASettingsCardEntry: View {
    let action: () -> Void
    @Environment(\.laaCloseSettingsCard) private var close
    public init(action: @escaping () -> Void) { self.action = action }
    public var body: some View {
        LAASettingsCardButton("Settings", icon: .settings) {
            close?()
            action()
        }
        .accessibilityIdentifier("laa.tabbar.settings")
        .modifier(LAACardPinned())
    }
}

@available(iOS 18, macOS 15, watchOS 11, *)
extension ContainerValues {
    /// Set by `LAASettingsCardEntry`: the glass card keeps it below its scrolling rows.
    @Entry var laaCardPinned = false
}

private struct LAACardPinned: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18, macOS 15, watchOS 11, *) {
            content.containerValue(\.laaCardPinned, true)
        } else {
            content
        }
    }
}

/// 1 pt `rule` between rows.
public struct LAASettingsCardDivider: View {
    @Environment(\.laaPalette) private var basePalette
    @Environment(\.colorScheme) private var scheme
    private var palette: LAAPalette { basePalette.matching(scheme) }
    public init() {}
    public var body: some View {
        Rectangle().fill(palette.rule).frame(height: LAAStroke.rule).accessibilityHidden(true)
    }
}

/// 2–4 short options inside the card, without glass: the chosen one on the `selection` face (corner 12).
public struct LAASettingsCardChoice<ID: Hashable>: View {
    public struct Option: Identifiable {
        public let id: ID
        public let label: String
        public init(_ id: ID, _ label: String) { self.id = id; self.label = label }
    }

    @Binding var selection: ID
    let options: [Option]
    let name: String
    @Namespace private var space
    @Environment(\.laaPalette) private var basePalette
    @Environment(\.colorScheme) private var scheme
    private var palette: LAAPalette { basePalette.matching(scheme) }
    @Environment(\.dynamicTypeSize) private var typeSize
    @LAAReduceMotion private var reduceMotion

    public init(_ name: String, selection: Binding<ID>, options: [Option]) {
        self.name = name
        _selection = selection
        self.options = options
    }

    public var body: some View {
        let platform = LAAPlatform.current
        let size = platform.compactControl
        HStack(spacing: 0) {
            ForEach(options) { option in
                let on = option.id == selection
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: LAAMotionToken.snappy.response,
                                                               dampingFraction: LAAMotionToken.snappy.damping)) {
                        selection = option.id
                    }
                } label: {
                    Text(option.label)
                        .laaFont(size.label, weight: on ? .semibold : .regular)
                        .foregroundStyle(on ? palette.accent : palette.textMuted)
                        .lineLimit(1)
                        // The row offered less than the words need, and "Auto / Light / Dark" read "Au… Li… Da…".
                        .fixedSize(horizontal: !typeSize.isAccessibilitySize, vertical: false)
                        .padding(.horizontal, LAASpace.s8)
                        .frame(minHeight: size.height)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: size.radius, style: .continuous)
                                    .fill(palette.selection)
                                    .modifier(Matched(id: "choice", space: space, enabled: !reduceMotion))
                            }
                        }
                        .frame(minWidth: platform.controlHitArea, minHeight: platform.controlHitArea)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(option.label))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(name))
        .sensoryFeedback(.selection, trigger: selection)
    }
}

/// Canonical Auto / Light / Dark appearance row for the profile settings card (Hortensia reference).
public struct LAASettingsCardModeRow<ID: Hashable>: View {
    @Binding var selection: ID
    let system: ID
    let light: ID
    let dark: ID

    public init(selection: Binding<ID>, system: ID, light: ID, dark: ID) {
        _selection = selection
        self.system = system
        self.light = light
        self.dark = dark
    }

    public var body: some View {
        LAASettingsCardRow("Mode", icon: .appearance) {
            LAASettingsCardChoice("Mode", selection: $selection, options: [
                .init(system, "Auto"),
                .init(light, "Light"),
                .init(dark, "Dark"),
            ])
            // On iPhone the words' 44 pt hit areas leave the choice almost no give, so the row would size it first,
            // at an equal share, and cut the words to "Au…" beside empty space.
            .layoutPriority(1)
        }
        .accessibilityIdentifier("laa.tabbar.mode")
    }
}

/// Canonical five-swatch theme row for the profile settings card (Hortensia reference, BUS-576).
/// Keeps "Theme" on a single line across iPhone widths and stacks vertically at accessibility text sizes.
public struct LAASettingsCardThemeRow: View {
    public nonisolated static let swatchHitWidth: Double = LAAPlatform.current.controlHitArea

    private let selectedID: String
    private let onSelect: (String) -> Void
    @Namespace private var space
    @Environment(\.laaPalette) private var basePalette
    @Environment(\.colorScheme) private var scheme
    private var palette: LAAPalette { basePalette.matching(scheme) }
    @Environment(\.dynamicTypeSize) private var typeSize
    @LAAReduceMotion private var reduceMotion

    public init(selection: Binding<String>) {
        selectedID = selection.wrappedValue
        onSelect = { selection.wrappedValue = $0 }
    }

    public init(themeID: String, onSelect: @escaping (String) -> Void) {
        selectedID = themeID
        self.onSelect = onSelect
    }

    @MainActor
    public init(store: LAAThemeStore, onSelect: ((String) -> Void)? = nil) {
        selectedID = store.themeID
        self.onSelect = onSelect ?? { store.select($0) }
    }

    private var resolvedSelectedID: String { LAAThemeSets.set(id: selectedID).id }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            if !typeSize.isAccessibilitySize {
                HStack(spacing: LAASpace.s8) {
                    label
                    Spacer(minLength: LAASpace.s8)
                    swatches
                }
            }
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                label
                swatches
            }
            .padding(.vertical, LAASpace.s8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: LAAPlatform.current.canvas.rowMinHeight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.tabbar.theme")
    }

    private var label: some View {
        HStack(spacing: LAASpace.s12) {
            LAAIconImage(.theme, size: LAAIconSize.row)
                .foregroundStyle(palette.textMuted)
            Text(verbatim: "Theme")
                .laaFont(LAAPlatform.current.canvas.body)
                .foregroundStyle(palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
        }
    }

    private var swatches: some View {
        let hitHeight = LAAPlatform.current.controlHitArea
        let current = resolvedSelectedID
        return HStack(spacing: 0) {
            ForEach(LAAThemeSets.all) { set in
                let colours = set.colors(dark: palette.isDark)
                let selected = current == set.id
                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: LAAMotionToken.snappy.response,
                                                               dampingFraction: LAAMotionToken.snappy.damping)) {
                        onSelect(set.id)
                    }
                } label: {
                    HStack(spacing: 2) {
                        Circle().fill(Color(laa: colours.accent))
                        Circle().fill(Color(laa: colours.second))
                    }
                    .frame(width: LAAIconSize.row, height: LAAComponentToken.statusDot)
                    .padding(.vertical, LAASpace.s8)
                    .padding(.horizontal, LAASpace.s4)
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
                                .fill(palette.selection)
                                .modifier(Matched(id: "theme", space: space, enabled: !reduceMotion))
                        }
                    }
                    .frame(minWidth: Self.swatchHitWidth, minHeight: hitHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(set.name)
                .accessibilityLabel(Text(verbatim: set.name))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("laa.tabbar.theme.\(set.id)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: "Theme"))
        .sensoryFeedback(.selection, trigger: current)
    }
}

private struct LAACardRowPressStyle: ButtonStyle {
    let size: LAAControlSize
    @Environment(\.laaPalette) private var basePalette
    @Environment(\.colorScheme) private var scheme
    private var palette: LAAPalette { basePalette.matching(scheme) }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minHeight: size.height)
            .background {
                RoundedRectangle(cornerRadius: size.radius, style: .continuous)
                    .fill(palette.selection)
                    .padding(.horizontal, -LAASpace.s8)
                    .opacity(configuration.isPressed ? 1 : 0)
            }
            .frame(minHeight: LAAPlatform.current.canvas.rowMinHeight)
            .contentShape(Rectangle())
    }
}

struct LAASettingsCardOwnerHeading: View {
    let app: LAAAppIdentity
    @Environment(\.laaPalette) private var basePalette
    @Environment(\.colorScheme) private var scheme
    private var palette: LAAPalette { basePalette.matching(scheme) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LAAOwnerHeader(name: app.displayedOwnerName())
            if !app.version.isEmpty {
                Text(verbatim: app.version)
                    .font(.system(size: LAAPlatform.current.canvas.label).monospacedDigit())
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
            }
        }
    }
}

#if !os(watchOS)
/// Mac and iPad sidebar: the owner's picture and name at the foot of the sidebar (never the app's, D-30); it opens
/// the same card as a popover.
public struct LAASidebarAppEntry<Card: View>: View {
    let app: LAAAppIdentity
    let card: () -> Card
    @State private var open = false
    @Environment(\.laaPalette) private var basePalette
    @Environment(\.colorScheme) private var scheme
    private var palette: LAAPalette { basePalette.matching(scheme) }

    public init(app: LAAAppIdentity, @ViewBuilder card: @escaping () -> Card) {
        self.app = app
        self.card = card
    }

    public var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: LAASpace.s8) {
                LAAProfileImage(profile: app.displayedProfile(), initial: app.displayedInitial(), size: LAAIconSize.tab)
                    .accessibilityHidden(true)
                Text(app.displayedOwnerName())
                    .font(.system(size: LAAPlatform.current.canvas.small, weight: .medium))
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(minHeight: LAAPlatform.current.controlHitArea)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(app.settingsAccessibilityLabel()))
        .accessibilityIdentifier("laa.sidebar.app")
        .popover(isPresented: $open, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: LAASpace.s12) {
                    LAAProfileImage(profile: app.displayedProfile(), initial: app.displayedInitial(),
                                    size: LAATabBarToken.Card.headerIcon)
                        .accessibilityHidden(true)
                    LAASettingsCardOwnerHeading(app: app)
                }
                .padding(.bottom, LAASpace.s8)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                card()
            }
            .environment(\.laaCloseSettingsCard, { open = false })
            .padding(LAATabBarToken.Card.padding)
            .frame(width: 320)
            .environment(\.laaPalette, palette)
            .environment(\.colorScheme, palette.isDark ? .dark : .light)
        }
    }
}
#endif
