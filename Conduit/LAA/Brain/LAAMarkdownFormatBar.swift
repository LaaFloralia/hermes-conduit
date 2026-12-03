#if LAA_BUILD
import LAAKit
import SwiftUI

/// One row above the keyboard; headings, inline styles, and table insertion live in the Aa menu.
struct LAAMarkdownFormatBar: View {
    @Environment(\.laaDesktop) private var desktop
    @ObservedObject var session: LAAMarkdownEditingSession
    var imageAction: (() -> Void)? = nil
    var imageBusy = false

    var body: some View {
        HStack(spacing: 0) {
            control("checkbox", "checklist", LAACopy.Brain.checklist, .block(.checkbox), selected: session.block == .checkbox)
            control("bullet", "list.bullet", LAACopy.Brain.bullet, .block(.bullet), selected: session.block == .bullet)
            Menu {
                formatItem(copy("Heading 1", "見出し1"), "textformat.size.larger", .block(.heading1), selected: session.block == .heading1)
                formatItem(copy("Heading 2", "見出し2"), "textformat", .block(.heading2), selected: session.block == .heading2)
                formatItem(copy("Heading 3", "見出し3"), "textformat.size.smaller", .block(.heading3), selected: session.block == .heading3)
                formatItem(copy("Body", "本文"), "text.alignleft", .block(.body), selected: session.block == .body)
                Divider()
                formatItem(copy("Numbered List", "番号付きリスト"), "list.number", .block(.ordered), selected: session.block == .ordered)
                formatItem(copy("Quote", "引用"), "quote.opening", .block(.quote), selected: session.block == .quote)
                Divider()
                formatItem(copy("Bold", "太字"), "bold", .inline("**"))
                formatItem(copy("Italic", "斜体"), "italic", .inline("*"))
                formatItem(copy("Strikethrough", "取り消し線"), "strikethrough", .inline("~~"))
                formatItem(copy("Code", "コード"), "chevron.left.forwardslash.chevron.right", .inline("`"))
                formatItem(copy("Highlight", "ハイライト"), "highlighter", .inline("=="))
                Divider()
                formatItem(copy("Insert Table", "表を挿入"), "tablecells", .table)
                    .accessibilityIdentifier("laa.markdown.format.table")
            } label: {
                glyph("textformat", selected: isFormatSelected)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .buttonStyle(LAATactileButtonStyle())
            .accessibilityLabel(Text(verbatim: LAACopy.Brain.format))
            .accessibilityIdentifier("laa.markdown.format.heading")
            if let imageAction {
                Button(action: imageAction) {
                    if imageBusy {
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumTouchTarget)
                            .frame(minWidth: LAASpacing.minimumTouchTarget)
                    } else {
                        glyph("photo", selected: false)
                    }
                }
                .buttonStyle(LAATactileButtonStyle())
                .disabled(imageBusy)
                .accessibilityLabel(Text(verbatim: copy("Insert Image", "画像を挿入")))
                .accessibilityIdentifier("laa.markdown.format.image")
            }
            control("outdent", "decrease.indent", LAACopy.Brain.outdent, .indent(outdent: true))
            control("indent", "increase.indent", LAACopy.Brain.indent, .indent(outdent: false))
            control("undo", "arrow.uturn.backward", LAACopy.Brain.undo, .undo)
                .opacity(session.canUndo ? 1 : 0.4)
                .contextMenu {
                    Button(copy("Redo", "やり直す")) { session.apply(.redo) }
                        .disabled(!session.canRedo)
                }
            control("dismiss", "keyboard.chevron.compact.down", LAACopy.Brain.dismissKeyboard, .dismissKeyboard)
        }
        .frame(maxWidth: desktop ? 440 : .infinity)
        .modifier(LAAFormatBarGlass())
        .frame(maxWidth: .infinity, alignment: .center)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.markdown.formatBar")
    }

    private func copy(_ english: String, _ japanese: String) -> String {
        AppLocalization.formattingLocale.language.languageCode?.identifier == "ja" ? japanese : english
    }

    private func formatItem(_ title: String, _ icon: String, _ action: LAAMarkdownEditingSession.Action,
                            selected: Bool = false) -> some View {
        Button { session.apply(action) } label: {
            Label { Text(verbatim: title) } icon: { Image(systemName: selected ? "checkmark" : icon) }
        }
    }

    private var isFormatSelected: Bool {
        switch session.block {
        case .heading1, .heading2, .heading3, .ordered, .quote: return true
        default: return false
        }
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
