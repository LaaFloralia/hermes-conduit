#if LAA_BUILD
import LAAKit
import SwiftUI

/// One row above the keyboard; less frequent formats live in the heading menu.
struct LAAMarkdownFormatBar: View {
    @ObservedObject var session: LAAMarkdownEditingSession
    var imageAction: (() -> Void)? = nil
    var imageBusy = false

    var body: some View {
        HStack(spacing: 0) {
            control("checkbox", "checklist", LAACopy.Brain.checklist, .block(.checkbox), selected: session.block == .checkbox)
            control("bullet", "list.bullet", LAACopy.Brain.bullet, .block(.bullet), selected: session.block == .bullet)
            control("heading", "textformat", LAACopy.Brain.format,
                    .block(session.block == .heading2 ? .body : .heading2), selected: isHeading)
                .accessibilityHint(Text(verbatim: copy("Touch and hold for more formats", "長押しでその他の書式")))
                .contextMenu {
                    formatItem(copy("Heading 1", "見出し1"), "textformat.size.larger", .block(.heading1))
                    formatItem(copy("Heading 3", "見出し3"), "textformat.size.smaller", .block(.heading3))
                    formatItem(copy("Quote", "引用"), "quote.opening", .block(.quote))
                    formatItem(copy("Bold", "太字"), "bold", .inline("**"))
                    formatItem(copy("Italic", "斜体"), "italic", .inline("*"))
                    formatItem(copy("Code", "コード"), "chevron.left.forwardslash.chevron.right", .inline("`"))
                    formatItem(LAACopy.Brain.ordered, "list.number", .block(.ordered))
                    formatItem(copy("Insert Table", "表を挿入"), "tablecells", .table)
                        .accessibilityIdentifier("laa.markdown.format.table")
                }
            if let imageAction {
                Button(action: imageAction) { glyph("photo", selected: false) }
                    .buttonStyle(LAATactileButtonStyle()).disabled(imageBusy)
                    .accessibilityLabel(Text(verbatim: copy("Insert Image", "画像を挿入")))
                    .accessibilityIdentifier("laa.markdown.format.image")
            }
            control("outdent", "decrease.indent", LAACopy.Brain.outdent, .indent(outdent: true))
            control("indent", "increase.indent", LAACopy.Brain.indent, .indent(outdent: false))
            control("undo", "arrow.uturn.backward", LAACopy.Brain.undo, .undo)
                .contextMenu { Button(String("Redo")) { session.apply(.redo) } }
            control("dismiss", "keyboard.chevron.compact.down", LAACopy.Brain.dismissKeyboard, .dismissKeyboard)
        }
        .frame(maxWidth: .infinity)
        .modifier(LAAFormatBarGlass())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.markdown.formatBar")
    }

    private func copy(_ english: String, _ japanese: String) -> String {
        AppLocalization.formattingLocale.language.languageCode?.identifier == "ja" ? japanese : english
    }

    private func formatItem(_ title: String, _ icon: String, _ action: LAAMarkdownEditingSession.Action) -> some View {
        Button { session.apply(action) } label: {
            Label { Text(verbatim: title) } icon: { Image(systemName: icon) }
        }
    }

    private var isHeading: Bool {
        session.block == .heading1 || session.block == .heading2 || session.block == .heading3
    }

    private func control(_ id: String, _ symbol: String, _ label: String,
                         _ action: LAAMarkdownEditingSession.Action, selected: Bool = false) -> some View {
        Button { session.apply(action) } label: { glyph(symbol, selected: selected) }
            .buttonStyle(LAATactileButtonStyle())
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityIdentifier("laa.markdown.format.\(id)")
    }

    private func glyph(_ symbol: String, selected: Bool) -> some View {
        Image(systemName: symbol)
            .laaTextStyle(.body).fontWeight(.medium)
            .foregroundStyle(selected ? LAAColor.link : LAAColor.text)
            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumTouchTarget)
            .frame(minWidth: LAASpacing.minimumTouchTarget)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .contentShape(Rectangle())
    }
}

private struct LAAFormatBarGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !reduceTransparency {
            content.glassEffect(.regular, in: .capsule)
        } else {
            content.background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card))
                .overlay { RoundedRectangle(cornerRadius: LAARadius.card).strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule) }
        }
    }
}
#endif
