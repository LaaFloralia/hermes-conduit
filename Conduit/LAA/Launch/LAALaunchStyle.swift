#if LAA_BUILD
import LAAKit
import Observation
import SwiftUI

/// Which opening plays on a cold launch (Settings › Appearance › Opening).
enum LAALaunchStyle: String, CaseIterable, Identifiable, Sendable {
    /// The staff rising out of a glass sphere (`LAAStaffRise`).
    case rise
    /// A stickered parcel torn open (`LAAParcelLaunch`).
    case parcel
    /// Straight to the app.
    case off

    static let defaultStyle = LAALaunchStyle.parcel
    var id: String { rawValue }
}

@Observable
@MainActor
final class LAALaunchStyleStore {
    static let shared = LAALaunchStyleStore()
    static let defaultsKey = "laa.appearance.launchStyle"

    @ObservationIgnored private let defaults: UserDefaults
    private(set) var style: LAALaunchStyle

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        style = defaults.string(forKey: Self.defaultsKey).flatMap(LAALaunchStyle.init(rawValue:)) ?? .defaultStyle
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-laa-launch-style"), arguments.indices.contains(index + 1),
           let forced = LAALaunchStyle(rawValue: arguments[index + 1]) { style = forced }
        #endif
    }

    func select(_ next: LAALaunchStyle) {
        guard next != style else { return }
        style = next
        defaults.set(next.rawValue, forKey: Self.defaultsKey)
    }
}

/// The opening chosen when the process started. A change in Settings waits for the next launch.
struct LAALaunchOpening: View {
    let interrupted: Bool
    @Binding var dismissed: Bool
    @State private var style = LAALaunchStyleStore.shared.style

    var body: some View {
        switch style {
        case .rise: LAAStaffRise(interrupted: interrupted, dismissed: $dismissed)
        case .parcel: LAAParcelLaunch(interrupted: interrupted, dismissed: $dismissed)
        case .off: Color.clear.allowsHitTesting(false).onAppear { dismissed = true }
        }
    }
}

struct LAAAppearanceLaunchRow: View {
    @Environment(\.laaPalette) private var palette
    private var store: LAALaunchStyleStore { LAALaunchStyleStore.shared }

    var body: some View {
        HStack(spacing: LAASpace.s12) {
            Text(verbatim: "Opening")
                .laaTextStyle(.body)
                .foregroundStyle(palette.text)
                .accessibilityHidden(true)
            Spacer(minLength: LAASpace.s8)
            Picker(selection: Binding(get: { store.style }, set: { next in
                Haptics.selection()
                store.select(next)
            })) {
                Text(verbatim: "Parcel").tag(LAALaunchStyle.parcel)
                Text(verbatim: "Staff Rise").tag(LAALaunchStyle.rise)
                Text(verbatim: "Off").tag(LAALaunchStyle.off)
            } label: {
                Text(verbatim: "Opening")
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .tint(LAAColor.link)
            .accessibilityIdentifier("settings.appearance.launchStyle")
        }
        .frame(minHeight: LAASpacing.minimumRowHeight)
    }
}
#endif
