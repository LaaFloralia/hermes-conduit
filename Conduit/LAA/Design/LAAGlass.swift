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

/// Native Liquid Glass switch toggle style across Hortensia (owner, 2026-12-07).
/// Uses a clean translucent glass track on iOS 26+/macOS with crisp accent tint when ON,
/// opaque surface fallback for Reduce Transparency, zero shadows, and full hit targets.
struct LAALiquidGlassToggleStyle: ToggleStyle {
    var showsLabel: Bool = true
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let scale: CGFloat = desktop ? LAAType.platformScale : 1
        let trackWidth: CGFloat = (desktop ? 40 : 50) * scale
        let trackHeight: CGFloat = (desktop ? 24 : 30) * scale
        let thumbInset: CGFloat = 2 * scale
        let thumbDiameter: CGFloat = trackHeight - thumbInset * 2
        let hitHeight: CGFloat = desktop ? LAAControl.Mac.hitArea * scale : LAAControl.IPhone.hitArea
        let isOn = configuration.isOn

        let switchControl = Button {
            let toggleAction = { configuration.isOn.toggle() }
            if reduceMotion {
                toggleAction()
            } else {
                withAnimation(.spring(response: LAAMotionToken.snappy.response,
                                      dampingFraction: LAAMotionToken.snappy.damping), toggleAction)
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                track(isOn: isOn, width: trackWidth, height: trackHeight)
                Circle()
                    .fill(isOn ? LAAColor.filledButtonText : LAAColor.surface)
                    .overlay(
                        Circle()
                            .strokeBorder(isOn ? LAAColor.filledButton.opacity(0.22) : LAAColor.separator,
                                          lineWidth: LAAStroke.rule)
                    )
                    .frame(width: thumbDiameter, height: thumbDiameter)
                    .padding(thumbInset)
            }
            .frame(width: trackWidth, height: trackHeight)
            .frame(minWidth: max(trackWidth, hitHeight), minHeight: hitHeight, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityValue(Text(verbatim: isOn ? "オン" : "オフ"))
        .accessibilityAddTraits(.isButton)

        if showsLabel {
            HStack(spacing: LAASpace.s12) {
                configuration.label
                    .frame(maxWidth: .infinity, alignment: .leading)
                switchControl
            }
            .accessibilityElement(children: .combine)
        } else {
            switchControl
        }
    }

    @ViewBuilder
    private func track(isOn: Bool, width: CGFloat, height: CGFloat) -> some View {
        if #available(iOS 26.0, *), !reduceTransparency {
            // laa-design:allow pill Native Liquid Glass toggle switch track follows OS capsule geometry.
            Capsule()
                .fill(isOn ? LAAColor.filledButton.opacity(0.86) : LAAColor.subtleSurface.opacity(0.55))
                .frame(width: width, height: height)
                // laa-design:allow pill Native Liquid Glass toggle switch track.
                .laaGlass(in: Capsule(), interactive: isEnabled, tinted: isOn)
                .overlay(
                    // laa-design:allow pill Crisp hairline outline keeps track legible across all themes.
                    Capsule().strokeBorder(isOn ? LAAColor.filledButton : LAAColor.separator, lineWidth: LAAStroke.rule)
                )
        } else {
            // laa-design:allow pill Opaque fallback toggle track for Reduce Transparency.
            Capsule()
                .fill(isOn ? LAAColor.filledButton : LAAColor.subtleSurface)
                .frame(width: width, height: height)
                .overlay(
                    // laa-design:allow pill Crisp hairline outline keeps track legible across all themes.
                    Capsule().strokeBorder(isOn ? LAAColor.filledButton : LAAColor.separator, lineWidth: LAAStroke.rule)
                )
        }
    }
}

extension ToggleStyle where Self == LAALiquidGlassToggleStyle {
    static var laaLiquidGlass: LAALiquidGlassToggleStyle { LAALiquidGlassToggleStyle(showsLabel: true) }
    static var laaLiquidGlassCompact: LAALiquidGlassToggleStyle { LAALiquidGlassToggleStyle(showsLabel: false) }
}
#endif
