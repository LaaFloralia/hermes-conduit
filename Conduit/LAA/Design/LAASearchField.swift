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

    private var isFocused: Bool { focus?.wrappedValue == true }

    var body: some View {
        HStack(spacing: LAASpacing.x3) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(LAAColor.secondaryText)
                .accessibilityHidden(true)
            field
            if !text.isEmpty {
                Button(action: clear) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(LAAColor.secondaryText)
                        .frame(minWidth: LAASpacing.minimumTouchTarget,
                               minHeight: LAASpacing.minimumTouchTarget)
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
                        .frame(minHeight: LAASpacing.minimumTouchTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: "検索を閉じる"))
                .accessibilityIdentifier("\(identifier).dismiss")
            }
        }
        // The clear button carries the touch target, so the trailing inset is
        // the gap it leaves around its glyph; the leading one lines the icon up
        // with the text inside a card.
        .padding(.leading, LAASpacing.x4)
        .padding(.trailing, LAASpacing.x1)
        .frame(minHeight: LAASpacing.minimumTouchTarget)
        .modifier(LAASearchFieldFace(glass: glass))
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
