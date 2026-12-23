#if LAA_BUILD
import LAAKit
import SwiftUI

/// The pulldown a Work list starts with: its label is the range the rows
/// below are in, and every choice changes this list in place. Sessions and
/// Tasks share it so the two lists read and work the same way.
struct LAAWorkListPicker<Items: View>: View {
    let title: String
    let identifier: String
    var compact = false
    @ViewBuilder let items: () -> Items

    var body: some View {
        Menu {
            items()
        } label: {
            HStack(spacing: LAASpacing.x1) {
                Text(verbatim: title).laaTextStyle(.section).foregroundStyle(LAAColor.text)
                Image(systemName: "chevron.up.chevron.down")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.semibold)
                    .frame(width: LAAIconSize.inline * LAAType.platformScale,
                           height: LAAIconSize.inline * LAAType.platformScale)
                    .foregroundStyle(LAAColor.secondaryText)
            }
            .frame(minHeight: compact ? 36 : LAASpacing.minimumTouchTarget, alignment: .leading)
            // The compact label keeps its 36 pt row and still answers a 44 pt touch.
            .contentShape(Rectangle().inset(by: compact ? -LAASpace.s4 : 0))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: "View, \(title)"))
        .accessibilityIdentifier(identifier)
    }
}

/// One choice in a list pulldown, checked while it is the current one.
struct LAAWorkPickerItem: View {
    let title: String
    let selected: Bool
    var identifier = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if selected {
                Label { Text(verbatim: title) } icon: { Image(systemName: "checkmark") }
            } else {
                Text(verbatim: title)
            }
        }
        .accessibilityIdentifier(identifier)
    }
}
#endif
