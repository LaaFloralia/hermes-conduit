#if LAA_BUILD
import LAAKit
import SwiftUI

struct LAAButtonMetrics: Equatable {
    let visual: CGFloat
    let glyph: CGFloat
    let hit: CGFloat

    /// Catalyst converts native-point tokens to the scaled iPad coordinate space.
    static let chromeIcon = Self(visual: LAAType.iconButton.visual * LAAType.platformScale,
                                 glyph: LAAType.iconButton.icon * LAAType.platformScale,
                                 hit: LAASpacing.minimumTouchTarget)

    /// Frame of `LAAChromeIconSurface`: 44 pt touch target on iPhone, 28 pt native pointer target on Mac.
    static var chromeSurfaceHit: CGFloat {
        LAAPlatform.current == .mac ? chromeIcon.visual : chromeIcon.hit
    }

    /// HStack spacing between adjacent `LAAChromeIconSurface` buttons so their
    /// visual circles keep a consistent 8 pt gap while hit frames never overlap.
    static var clusterSpacing: CGFloat {
        max(0, LAASpace.s8 * LAAType.platformScale - (chromeSurfaceHit - chromeIcon.visual))
    }

    /// Clip-safe top-right badge anchor insets on the visual circle (~46% X, ~46% Y)
    /// so a 21pt circular `LAANotificationBadge` stays inside the 44pt iPhone hit frame
    /// and never clips against toolbar/composer/glass bounds (owner, 2026-12-07).
    static var badgeTrailingInset: CGFloat {
        (LAAPlatform.current == .mac ? 13 : 17) * LAAType.platformScale
    }

    static var badgeTopInset: CGFloat {
        (LAAPlatform.current == .mac ? 13 : 17) * LAAType.platformScale
    }

    /// Presence dot diameter: the status-dot token (8) on iPhone, one point
    /// smaller on the 28 pt Mac circle, in Catalyst's scaled space.
    static var dotDiameter: CGFloat {
        (LAAPlatform.current == .mac ? LAAComponentToken.statusDot - 1 : LAAComponentToken.statusDot) * LAAType.platformScale
    }

    /// Background separation ring around the dot, as on `LAANotificationBadge`.
    static var dotRing: CGFloat { LAAStroke.icon * LAAType.platformScale }

    /// Inset of the dot's center from the visual circle's top and trailing
    /// edges: on the top-right rim at 45°, pushed out by a quarter of the dot
    /// so the ring clears glyphs that reach their top-right corner (checklist).
    static var dotCenterInset: CGFloat {
        let radius = chromeIcon.visual / 2
        return radius - (radius + dotDiameter / 4) * 0.7071
    }
}

extension View {
    /// Anchor the badge to the top-right rim of the visual circle so the glyph
    /// stays clear and multi-digit counts grow outward to the right.
    /// Apply last inside `.overlay(alignment: .topTrailing)` so SwiftUI preserves both guides.
    func laaChromeBadgeAnchor() -> some View {
        alignmentGuide(.trailing) { $0[.leading] + LAAButtonMetrics.badgeTrailingInset }
            .alignmentGuide(.top) { $0[.bottom] - LAAButtonMetrics.badgeTopInset }
    }

    /// Anchor the presence dot (ring included) so its center lies on the
    /// top-right rim of the visual circle, clear of the centered glyph.
    /// Apply last inside `.overlay(alignment: .topTrailing)` on the visual circle,
    /// the same place as `laaChromeBadgeAnchor()`.
    func laaChromeDotAnchor() -> some View {
        let center = LAAButtonMetrics.dotCenterInset
        return alignmentGuide(.trailing) { $0.width / 2 + center }
            .alignmentGuide(.top) { $0.height / 2 - center }
    }
}

/// Presence-only notification mark for the All Staff composer buttons: a filled
/// accent dot with the badge's background separation ring, no count.
/// Spoken counts stay on the owning button's `accessibilityValue`.
struct LAAChromePresenceDot: View {
    @Environment(\.laaPalette) private var palette

    var body: some View {
        Circle()
            .fill(palette.accent)
            .frame(width: LAAButtonMetrics.dotDiameter, height: LAAButtonMetrics.dotDiameter)
            .padding(LAAButtonMetrics.dotRing)
            .background(Circle().fill(palette.bg))
            .fixedSize()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct LAAChromeIconSurface: View {
    var icon: LAAIcon? = nil
    var systemName = ""
    var tint = LAAColor.link
    var interactive = true
    var onGlass = false
    var tinted = false
    var badgeCount = 0
    var badgeStyle: LAANotificationBadgeStyle = .prominent
    var badgeIdentifier: String? = nil
    /// Show a presence dot instead of the numeric badge while `badgeCount > 0`.
    var badgeDot: Bool = false
    var probeIdentifier: String? = nil
    var glassID: String? = nil
    var namespace: Namespace.ID? = nil
    var impulse: Int = 0
    var sendContext: Bool = false
    var pressFeedback: Bool = false

    private let metrics = LAAButtonMetrics.chromeIcon

    @ViewBuilder var body: some View {
        Group {
            if onGlass { circle }
            else {
                circle.laaInteractiveGlass(
                    in: Circle(),
                    interactive: interactive,
                    tinted: tinted,
                    glassID: glassID,
                    namespace: namespace
                )
            }
        }
        .overlay(alignment: .topTrailing) {
            LAAChromePresenceDot()
                .opacity(badgeCount > 0 && badgeDot ? 1 : 0)
                .modifier(LAAOptionalIdentifier(identifier: badgeIdentifier))
                .laaChromeDotAnchor()
        }
        .overlay(alignment: .topTrailing) {
            LAANotificationBadge(count: badgeDot ? 0 : badgeCount, style: badgeStyle, size: .compact, separationRing: true)
                .modifier(LAAOptionalIdentifier(identifier: badgeIdentifier))
                .accessibilityHidden(true)
                .laaChromeBadgeAnchor()
        }
        .frame(width: LAAButtonMetrics.chromeSurfaceHit, height: LAAButtonMetrics.chromeSurfaceHit)
        .fixedSize()
        .contentShape(Rectangle())
    }

    private var circle: some View {
        let spec = LAAMotionActionSpec.resolve(icon: icon, systemName: systemName, sendContext: sendContext)
        return Group {
            if let spec {
                LAAMotionActionIcon(spec: spec, size: metrics.glyph, impulse: impulse, pressFeedback: pressFeedback)
            } else if let icon {
                LAAIconImage(icon, size: metrics.glyph)
            } else if let flora = LAAFloraData.symbols[systemName] {
                LAAFloraIcon(flora, size: Double(metrics.glyph), trigger: impulse)
            } else {
                Image(systemName: systemName)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.regular)
                    .frame(width: metrics.glyph, height: metrics.glyph)
            }
        }
        .foregroundStyle(tint)
        .frame(width: metrics.glyph, height: metrics.glyph, alignment: .center)
        .accessibilityHidden(true)
        .frame(width: metrics.visual, height: metrics.visual, alignment: .center)
        .laaChromeMeasure(probeIdentifier)
    }

    static func phosphor(for name: String) -> LAAIcon? {
        switch name {
        case "plus": .new
        case "chevron.left": .back
        case "gearshape": .settings
        case "xmark": .close
        case "arrow.clockwise": .refresh
        default: nil
        }
    }
}

struct LAAChromeIconButton: View {
    @Environment(\.isEnabled) private var enabled
    var icon: LAAIcon? = nil
    var systemName = ""
    let label: String
    var identifier: String? = nil
    var tint = LAAColor.link
    var onGlass = false
    var role: ButtonRole? = nil
    var glassID: String? = nil
    var namespace: Namespace.ID? = nil
    let action: () -> Void

    @State private var impulse: Int = 0

    var body: some View {
        Button(role: role) {
            guard enabled else { return }
            impulse &+= 1
            action()
        } label: {
            LAAChromeIconSurface(icon: icon ?? LAAChromeIconSurface.phosphor(for: systemName), systemName: systemName,
                                 tint: tint, interactive: enabled, onGlass: onGlass, probeIdentifier: identifier,
                                 glassID: glassID, namespace: namespace, impulse: impulse)
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityLabel(Text(verbatim: label))
        .modifier(LAAOptionalIdentifier(identifier: identifier))
        .macTooltip(label)
        .laaHiddenBehindSettingsCard()
    }
}

struct LAAChromeIconMenu<Items: View>: View {
    @Environment(\.isEnabled) private var enabled
    var icon: LAAIcon? = nil
    var systemName = ""
    let label: String
    var identifier: String? = nil
    var tint = LAAColor.link
    var onGlass = false
    var glassID: String? = nil
    var namespace: Namespace.ID? = nil
    @ViewBuilder let items: () -> Items

    var body: some View {
        Menu(content: items) {
            LAAChromeIconSurface(icon: icon ?? LAAChromeIconSurface.phosphor(for: systemName), systemName: systemName,
                                 tint: tint, interactive: enabled, onGlass: onGlass, probeIdentifier: identifier,
                                 glassID: glassID, namespace: namespace, pressFeedback: true)
        }
        #if targetEnvironment(macCatalyst)
        .menuStyle(.borderlessButton)
        .fixedSize()
        #else
        // Borderless Menu asks the toolbar for 64×36 even with a 44×44 label.
        // Use the same button style and slot as its neighbor, not a larger glass circle.
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: LAAButtonMetrics.chromeSurfaceHit, height: LAAButtonMetrics.chromeSurfaceHit)
        .contentShape([.interaction, .accessibility], Rectangle())
        #endif
        .menuIndicator(.hidden)
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityLabel(Text(verbatim: label))
        .modifier(LAAOptionalIdentifier(identifier: identifier))
        .macTooltip(label)
        .laaHiddenBehindSettingsCard()
    }
}

/// One slot per icon. Do not use ToolbarItemGroup: UIKit can paint another capsule behind the glass.
struct LAAChromeToolbarItem<Content: View>: ToolbarContent {
    var placement: ToolbarItemPlacement = .topBarTrailing
    @ViewBuilder let content: () -> Content

    @ToolbarContentBuilder var body: some ToolbarContent {
        if #available(iOS 26.0, *) { item.sharedBackgroundVisibility(.hidden) }
        else { item }
    }

    private var item: some ToolbarContent { ToolbarItem(placement: placement, content: content) }
}

struct LAATactilePressButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.laaForceReduceTransparency) private var forceReduceTransparency
    @Environment(\.isEnabled) private var enabled

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    private var reduceTransparency: Bool { systemReduceTransparency || forceReduceTransparency }

    private var liveGlass: Bool {
        if #available(iOS 26.0, *) { return !reduceTransparency }
        return false
    }

    func makeBody(configuration: Configuration) -> some View {
        let pressedOpacity: Double = liveGlass ? 1 : (configuration.isPressed ? 0.88 : 1)
        configuration.label
            .environment(\.laaChromePressActive, configuration.isPressed)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.95 : 1)
            .opacity(enabled ? pressedOpacity : 0.45)
            .animation(LAAGlassMotion.spring(.tactilePress, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

#if DEBUG
@MainActor private final class LAAChromeGeometry: ObservableObject {
    static let shared = LAAChromeGeometry()
    @Published private(set) var circles: [String: CGSize] = [:]
    func record(_ size: CGSize, for id: String) {
        if size.width > 0, size.height > 0, circles[id] != size { circles[id] = size }
    }
}

private struct LAAChromeGeometryReadout: View {
    @ObservedObject private var geometry = LAAChromeGeometry.shared
    var body: some View {
        VStack {
            ForEach(geometry.circles.keys.sorted(), id: \.self) { id in
                if let size = geometry.circles[id] {
                    Text(verbatim: "\(size.width)×\(size.height)")
                        .laaTextStyle(.secondary)
                        .opacity(0.02)
                        .accessibilityIdentifier("fixture.chrome.circle." + id)
                }
            }
        }
        .allowsHitTesting(false)
    }
}
#endif

extension View {
    @ViewBuilder fileprivate func laaChromeMeasure(_ identifier: String?) -> some View {
        #if DEBUG
        if let identifier, ProcessInfo.processInfo.arguments.contains("-LAA_MEASURE_CHROME") {
            onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
                LAAChromeGeometry.shared.record(size, for: identifier)
            }
        } else { self }
        #else
        self
        #endif
    }

    @ViewBuilder func laaChromeMeasureReadout() -> some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-LAA_MEASURE_CHROME") {
            overlay(alignment: .topLeading) { LAAChromeGeometryReadout() }
        } else { self }
        #else
        self
        #endif
    }
}

struct LAAOptionalIdentifier: ViewModifier {
    let identifier: String?
    func body(content: Content) -> some View {
        if let identifier, !identifier.isEmpty { content.accessibilityIdentifier(identifier) }
        else { content }
    }
}
#endif
