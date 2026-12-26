import LAATokens
import SwiftUI

public enum LAANotificationBadgeStyle: Sendable { case prominent, subtle }
public enum LAANotificationBadgeSize: Sendable { case standard, compact }

/// A numeric notification indicator, not a status tag or a pane number.
/// The host supplies the spoken count as part of its accessible label/value.
public struct LAANotificationBadge: View {
    @Environment(\.laaPalette) private var basePalette
    @Environment(\.colorScheme) private var scheme
    private var palette: LAAPalette { basePalette.matching(scheme) }
    @Environment(\.displayScale) private var displayScale
    private let count: Int
    private let style: LAANotificationBadgeStyle
    private let size: LAANotificationBadgeSize
    private let separationRing: Bool

    public init(count: Int, style: LAANotificationBadgeStyle = .prominent,
                size: LAANotificationBadgeSize = .standard, separationRing: Bool = true) {
        self.count = count; self.style = style; self.size = size; self.separationRing = separationRing
    }

    public static func label(for count: Int) -> String? {
        guard count > 0 else { return nil }
        return count > 99 ? "99+" : "\(count)"
    }

    private var layoutScale: CGFloat {
        #if targetEnvironment(macCatalyst)
        // Hortensia's Catalyst target uses Scale Interface to Match iPad.
        1 / 0.77
        #else
        1
        #endif
    }

    private var isCompactDesktop: Bool { size == .compact && LAAPlatform.current == .mac }

    @ViewBuilder public var body: some View {
        if let label = Self.label(for: count) {
            let height = (isCompactDesktop ? 16 : 18) * layoutScale
            // laa-design:allow pill canonical numeric notification badge.
            let capsule = Capsule()
            let shape = count < 10 ? AnyShape(Circle()) : AnyShape(capsule)
            Text(verbatim: label)
                .font(.system(size: LAAPlatform.current.canvas.label * layoutScale, weight: .semibold).monospacedDigit())
                .foregroundStyle(style == .prominent ? palette.onAccent : palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.9)
                .fixedSize()
                .padding(.horizontal, count < 10 ? 0 : 5 * layoutScale)
                .frame(minWidth: height, minHeight: height, maxHeight: height)
                .background(style == .prominent ? palette.accentFill : palette.surface, in: shape)
                .overlay {
                    if style == .subtle {
                        let hairline = 1 / max(1, displayScale)
                        if count < 10 { Circle().strokeBorder(palette.rule, lineWidth: hairline) }
                        else { capsule.strokeBorder(palette.rule, lineWidth: hairline) }
                    }
                }
                .padding(separationRing ? 1.5 * layoutScale : 0)
                .background { if separationRing { shape.fill(palette.bg) } }
                .fixedSize()
                .allowsHitTesting(false)
        }
    }
}
