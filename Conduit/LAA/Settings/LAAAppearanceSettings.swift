#if LAA_BUILD
import LAAKit
import Observation
import SwiftUI

/// Visual style for Hortensia's thinking/working orb across Chat, Work, and loading states.
enum LAAOrbStyle: String, CaseIterable, Identifiable, Sendable {
    /// Faithful borderless Metal glowing particle burst with internal boiling turbulence.
    case glowingBurst = "glowingBurst"
    /// Sculptural botanical flower blooming inside an obsidian-teal glass sphere (`LAAFloraliaOrbView`).
    case floralia = "floralia"
    /// Preserved classic 2D starburst disc orb (`LAABurstOrbView`).
    case classic = "classic"

    static let defaultStyle: LAAOrbStyle = .glowingBurst

    var id: String { rawValue }

    static func resolve(_ rawValue: String?) -> LAAOrbStyle {
        guard let rawValue, let style = LAAOrbStyle(rawValue: rawValue) else {
            return defaultStyle
        }
        return style
    }
}

/// Persisted selection for `LAAOrbStyle`, observed live by `LAAOrbView` and Appearance Settings.
@Observable
@MainActor
final class LAAOrbStyleStore {
    static let shared = LAAOrbStyleStore()
    static let defaultsKey = "laa.appearance.orbStyle"

    @ObservationIgnored private let defaults: UserDefaults
    private(set) var style: LAAOrbStyle

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.style = Self.storedStyle(in: defaults)
    }

    convenience init(suiteName: String) {
        self.init(defaults: UserDefaults(suiteName: suiteName) ?? .standard)
    }

    static func storedStyle(in defaults: UserDefaults = .standard) -> LAAOrbStyle {
        LAAOrbStyle.resolve(defaults.string(forKey: defaultsKey))
    }

    func select(_ newStyle: LAAOrbStyle) {
        guard newStyle != style || defaults.string(forKey: Self.defaultsKey) != newStyle.rawValue else { return }
        style = newStyle
        defaults.set(newStyle.rawValue, forKey: Self.defaultsKey)
    }

    func reload() {
        let resolved = Self.storedStyle(in: defaults)
        if resolved != style {
            style = resolved
        }
    }
}

/// Appearance Settings preference row for switching between the default borderless Metal
/// particle burst orb and the preserved classic starburst disc orb, with a live preview.
struct LAAAppearanceOrbStyleRow: View {
    @Environment(\.laaPalette) private var palette
    private var store: LAAOrbStyleStore { LAAOrbStyleStore.shared }

    var body: some View {
        HStack(spacing: LAASpace.s12) {
            Text(verbatim: "Thinking Orb")
                .laaTextStyle(.body)
                .foregroundStyle(palette.text)
                .accessibilityHidden(true)
            Spacer(minLength: LAASpace.s8)
            LAAOrbView(state: .thinking, diameter: LAASpace.s24)
                .id(store.style)
                .accessibilityHidden(true)
            Picker(selection: Binding(
                get: { store.style },
                set: { next in
                    Haptics.selection()
                    store.select(next)
                }
            )) {
                Text(verbatim: "Glowing Burst").tag(LAAOrbStyle.glowingBurst)
                Text(verbatim: "Floralia").tag(LAAOrbStyle.floralia)
                Text(verbatim: "Classic").tag(LAAOrbStyle.classic)
            } label: {
                Text(verbatim: "Thinking Orb")
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(LAAColor.link)
            .accessibilityIdentifier("settings.appearance.orbStyle")
        }
        .frame(minHeight: LAASpacing.minimumRowHeight)
    }
}
#endif
