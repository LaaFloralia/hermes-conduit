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

    /// Proportional top-right badge anchor insets on the visual circle (39% X, 28% Y).
    static var badgeTrailingInset: CGFloat {
        (LAAPlatform.current == .mac ? 11 : 14) * LAAType.platformScale
    }

    static var badgeTopInset: CGFloat {
        (LAAPlatform.current == .mac ? 8 : 10) * LAAType.platformScale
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
}

struct LAAChromeIconSurface: View {
    var icon: LAAIcon? = nil
    var systemName = ""
    var tint = LAAColor.link
    var interactive = true
    var onGlass = false
    var rimReflection = false
    var badgeCount = 0
    var badgeStyle: LAANotificationBadgeStyle = .prominent
    var badgeIdentifier: String? = nil
    var probeIdentifier: String? = nil

    private let metrics = LAAButtonMetrics.chromeIcon

    @ViewBuilder var body: some View {
        Group {
            if onGlass { circle }
            else { circle.laaGlass(in: Circle(), interactive: interactive) }
        }
        .overlay { if rimReflection { LAAGlassRimReflection() } }
        .overlay(alignment: .topTrailing) {
            if badgeCount > 0 {
                LAANotificationBadge(count: badgeCount, style: badgeStyle, size: .compact, separationRing: true)
                    .modifier(LAAOptionalIdentifier(identifier: badgeIdentifier))
                    .accessibilityHidden(true)
                    .laaChromeBadgeAnchor()
            }
        }
        .frame(width: LAAButtonMetrics.chromeSurfaceHit, height: LAAButtonMetrics.chromeSurfaceHit)
        .fixedSize()
        .contentShape(Rectangle())
    }

    private var circle: some View {
        Group {
            if let icon { LAAIconImage(icon, size: metrics.glyph) }
            else { Image(systemName: systemName).font(.system(size: metrics.glyph, weight: .regular)) }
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
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            LAAChromeIconSurface(icon: icon ?? LAAChromeIconSurface.phosphor(for: systemName), systemName: systemName,
                                 tint: tint, interactive: enabled, onGlass: onGlass, probeIdentifier: identifier)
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
    @ViewBuilder let items: () -> Items

    var body: some View {
        Menu(content: items) {
            LAAChromeIconSurface(icon: icon ?? LAAChromeIconSurface.phosphor(for: systemName), systemName: systemName,
                                 tint: tint, interactive: enabled, onGlass: onGlass, probeIdentifier: identifier)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .buttonStyle(LAATactilePressButtonStyle())
        .fixedSize()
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
            .opacity(!enabled ? 0.45 : (configuration.isPressed && !reduceMotion ? 0.82 : 1))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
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
