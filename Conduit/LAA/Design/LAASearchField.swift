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
    private var isFocused: Bool { focus?.wrappedValue == true }
    /// Compact visual bar height (36pt iPhone matching Work inner tab bar, 28pt scaled Mac)
    /// while outer padding preserves the 44pt iPhone touch target (owner, 2026-12-07).
    private var visualHeight: CGFloat {
        desktop ? LAATabHeaderLayout.innerTabTrackHeightMac : LAATabHeaderLayout.innerTabTrackHeightIPhone
    }

    var body: some View {
        let hitPad: CGFloat = desktop ? 0 : max(0, (LAASpacing.minimumTouchTarget - visualHeight) / 2)
        HStack(spacing: LAASpacing.x2) {
            Image(systemName: "magnifyingglass")
                .laaTextStyle(.secondary)
                .foregroundStyle(LAAColor.secondaryText)
                .accessibilityHidden(true)
            field
            if !text.isEmpty {
                Button(action: clear) {
                    Image(systemName: "xmark.circle.fill")
                        .laaTextStyle(.secondary)
                        .foregroundStyle(LAAColor.secondaryText)
                        .frame(minWidth: visualHeight, minHeight: visualHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: LAACopy.searchClear))
                .accessibilityIdentifier("\(identifier).clear")
                .macTooltip(LAACopy.searchClear)
            } else if showsDismissWhenFocused && isFocused {
                Button(action: leaveField) {
                    Text(verbatim: "完了")
                        .laaTextStyle(.secondary)
                        .fontWeight(.medium)
                        .foregroundStyle(LAAColor.link)
                        .padding(.horizontal, LAASpace.s8)
                        .frame(minHeight: visualHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "検索を閉じる"))
                .accessibilityIdentifier("\(identifier).dismiss")
            }
        }
        // Compact vertical profile matching Work's inner tab bar height; outer
        // transparent vertical padding preserves a full 44pt iPhone touch target.
        .padding(.leading, LAASpacing.x3)
        .padding(.trailing, LAASpacing.x1)
        .frame(minHeight: visualHeight)
        .frame(height: typeSize.isAccessibilitySize ? nil : visualHeight)
        .modifier(LAASearchFieldFace(glass: glass))
        .padding(.vertical, hitPad)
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
            .laaTextStyle(.body)
            .foregroundStyle(LAAColor.text)
            .submitLabel(.search)
            .onSubmit { leaveField() }
            .accessibilityLabel(Text(verbatim: placeholder))
            .accessibilityIdentifier(identifier)
    }

    private func clear() {
        text = ""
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
    @ViewBuilder func body(content: Content) -> some View {
        if glass {
            content.laaGlass(in: Capsule())
        } else {
            let shape = RoundedRectangle(cornerRadius: LAAKit.LAARadius.button, style: .continuous)
            content.background(LAAColor.surface, in: shape)
                .overlay(shape.stroke(LAAColor.separator, lineWidth: 1))
        }
    }
}

extension LAACopy {
    /// The clear button's name, read by VoiceOver and shown as the Mac's
    /// tooltip. One label for every section's search.
    static let searchClear = "Clear Search"
}
#endif
