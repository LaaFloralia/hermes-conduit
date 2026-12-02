#if LAA_BUILD
import LAAKit
import SwiftUI

/// Liquid Glass for LAA's own controls: search fields, filter chips and
/// action buttons. Reading surfaces (rows, cards, note bodies) stay opaque.
/// Before iOS 26 and with Reduce Transparency the control falls back to the
/// opaque card with a hairline.
private struct LAAGlassControl<S: Shape>: ViewModifier {
    let shape: S
    let selected: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !reduceTransparency {
            content.glassEffect(.regular.tint(selected ? LAAColor.selectionFill : nil).interactive(), in: shape)
        } else {
            content.background(selected ? LAAColor.selectionFill : LAAColor.surface, in: shape)
                .overlay(shape.stroke(LAAColor.separator, lineWidth: 1))
        }
    }
}

extension View {
    func laaGlass<S: Shape>(in shape: S, selected: Bool = false) -> some View {
        modifier(LAAGlassControl(shape: shape, selected: selected))
    }

    /// Standard control sizing via `LAAButtonStyle` (`primary` or `secondary`),
    /// separating visual height (44/36 pt iPhone, 32/28 pt Mac) from hit target (44/28 pt).
    func laaGlassButton(prominent: Bool = false) -> some View {
        buttonStyle(LAAButtonStyle(prominent ? .primary : .secondary))
    }
}

/// Compatibility entry point; all tabs use the same unbranded heading.
struct LAATabHeading: View {
    let title: String
    var identifier = ""
    var body: some View { LAAScreenHeader(title: title, identifier: identifier) }
}
#endif
