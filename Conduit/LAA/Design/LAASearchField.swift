#if LAA_BUILD
import LAAKit
import SwiftUI

/// The one search field in LAA. Chat, Doc, Studio and Work all draw this same
/// glass capsule, inside the page and above the list, so the control looks the
/// same and sits in the same place in every section. The identifier lands on
/// the text field itself: the UI tests find the field by it, and the clear
/// button takes the same identifier with `.clear` after it.
struct LAASearchField: View {
    let placeholder: String
    @Binding var text: String
    let identifier: String
    /// The screen's own focus, so the Mac's ⌘F can put the cursor here.
    /// Screens without a menu item pass nothing.
    var focus: FocusState<Bool>.Binding? = nil
    /// Glass by default. A screen that already shows three glass groups
    /// (Work: top bar, switcher, tab bar) sets the field on the paper: an
    /// opaque `surface` with a 1pt rule, radius 12 (opaque controls are not
    /// capsules).
    var glass = true
    /// When true, focusing the field exposes a one-tap dismiss action even while the text is empty,
    /// so inline top search bars (such as Drive) never trap keyboard focus.
    var showsDismissWhenFocused = false

    @Environment(\.laaDesktop) private var desktop
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @AppStorage(ChatTypography.inputPreferenceKey) private var inputTextSizeRaw = ChatTypography.defaultInputSize.rawValue
    @ScaledMetric(relativeTo: .body) private var scaledBodySize = LAAType.bodySize
    @Namespace private var searchGlass

    private enum TrailingAction: Equatable {
        case none, clear, dismiss
    }

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    private var isFocused: Bool { focus?.wrappedValue == true }
    private var trailingAction: TrailingAction {
        if !text.isEmpty { return .clear }
        if showsDismissWhenFocused && isFocused { return .dismiss }
        return .none
    }
    /// Compact visual bar height (36pt iPhone matching Work inner tab bar, 28pt scaled Mac)
    /// while outer padding preserves the 44pt iPhone touch target (owner, 2026-12-07).
    private var visualHeight: CGFloat {
        desktop ? LAATabHeaderLayout.innerTabTrackHeightMac : LAATabHeaderLayout.innerTabTrackHeightIPhone
    }

    /// The input size step, clamped to ±12% so the search text stays inside
    /// the compact 36pt/28pt glass capsule.
    private var scaledFieldFontSize: CGFloat {
        let scale = min(1.12, max(0.88, ChatTypography.inputSize(rawValue: inputTextSizeRaw).scale))
        return scaledBodySize * scale
    }

    private var dropletTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .scale(scale: 0.84).combined(with: .opacity)
    }

    @ViewBuilder var body: some View {
        if glass {
            LAAGlassClusterScope(spacing: LAASpace.s8) {
                bar
            }
        } else {
            bar
        }
    }

    private var bar: some View {
        let k = LAAType.platformScale
        let hit = LAASpacing.minimumTouchTarget
        let visual = visualHeight
        let ax = typeSize.isAccessibilitySize
        let faceInset = ax ? 0 : max(0, (hit - visual) / 2)
        let searchSize: CGFloat = (desktop ? 16 : 18) * k
        let closeSize: CGFloat = 16 * k
        return HStack(spacing: LAASpace.s8 * k) {
            Image(systemName: "magnifyingglass")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .fontWeight(.regular)
                .frame(width: searchSize, height: searchSize)
                .foregroundStyle(LAAColor.secondaryText)
                .accessibilityHidden(true)
            field
            if trailingAction == .clear {
                Button(action: clear) {
                    Image(systemName: "xmark")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .fontWeight(.regular)
                        .frame(width: closeSize, height: closeSize)
                        .foregroundStyle(LAAColor.link)
                        .frame(minWidth: hit, minHeight: hit)
                        .contentShape(Rectangle())
                }
                .buttonStyle(LAATactilePressButtonStyle())
                .accessibilityLabel(Text(verbatim: LAACopy.searchClear))
                .accessibilityIdentifier("\(identifier).clear")
                .macTooltip(LAACopy.searchClear)
                .transition(dropletTransition)
            } else if trailingAction == .dismiss {
                Button(action: leaveField) {
                    Text(verbatim: "Done")
                        .laaTextStyle(.secondary)
                        .fontWeight(.medium)
                        .foregroundStyle(LAAColor.link)
                        .padding(.horizontal, LAASpace.s8 * k)
                        .frame(minWidth: hit, minHeight: hit)
                        .contentShape(Rectangle())
                }
                .buttonStyle(LAATactilePressButtonStyle())
                .accessibilityLabel(Text(verbatim: "検索を閉じる"))
                .accessibilityIdentifier("\(identifier).dismiss")
                .transition(dropletTransition)
            }
        }
        .animation(LAAGlassMotion.spring(.snappy, reduceMotion: reduceMotion), value: trailingAction)
        // Hit-height stack (44/28) with a centred visual-height glass face.
        .padding(.leading, LAASpace.s12 * k)
        .padding(.trailing, LAASpace.s4 * k)
        .padding(.vertical, ax ? LAASpace.s4 * k : 0)
        .frame(minHeight: hit)
        .frame(height: ax ? nil : hit)
        .background {
            Color.clear
                .modifier(LAASearchFieldFace(glass: glass, namespace: searchGlass))
                .padding(.vertical, faceInset)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var field: some View {
        if let focus {
            textField.focused(focus)
        } else {
            textField
        }
    }

    private var textField: some View {
        TextField("", text: $text,
                  prompt: Text(verbatim: placeholder).foregroundStyle(LAAColor.secondaryText))
            .textFieldStyle(.plain)
            .font(.system(size: scaledFieldFontSize))
            .foregroundStyle(LAAColor.text)
            .frame(minHeight: LAASpacing.minimumTouchTarget)
            .submitLabel(.search)
            .onSubmit { leaveField() }
            .accessibilityLabel(Text(verbatim: placeholder))
            .accessibilityIdentifier(identifier)
    }

    private func clear() {
        LAAGlassMotion.perform(.snappy, reduceMotion: reduceMotion) {
            text = ""
        }
        leaveField()
    }

    private func leaveField() {
        focus?.wrappedValue = false
        #if canImport(UIKit)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }
}

private struct LAASearchFieldFace: ViewModifier {
    let glass: Bool
    let namespace: Namespace.ID
    @Environment(\.pixelLength) private var pixelLength

    @ViewBuilder func body(content: Content) -> some View {
        if glass {
            // laa-design:allow pill Interactive Liquid Glass search bar follows OS capsule geometry.
            content.laaInteractiveGlass(in: Capsule(), interactive: true, glassID: "search.field", namespace: namespace)
        } else {
            let shape = RoundedRectangle(cornerRadius: LAAKit.LAARadius.button, style: .continuous)
            content.background(LAAColor.surface, in: shape)
                .overlay(shape.stroke(LAAColor.separator, lineWidth: pixelLength))
        }
    }
}

extension LAACopy {
    /// The clear button's name, read by VoiceOver and shown as the Mac's
    /// tooltip. One label for every section's search.
    static let searchClear = "Clear Search"
}
#endif
