#if LAA_BUILD
import SwiftUI
import UIKit

/// One LAA group in the Chat list, drawn in the person row's sizes and type:
/// the main staff's 3D, the group's name, its latest words and an unread
/// mark when this device knows them.
struct LAAGroupListRow: View {
    @ScaledMetric(relativeTo: .body) private var japaneseNameSize: CGFloat = 16
    let row: LAAChatsGroupRow
    var selected = false
    /// The Mac's split list draws taller rows, as it does for people.
    var desktop = false

    private var rowHeight: CGFloat { desktop ? 72 : 64 }

    var body: some View {
        HStack(spacing: LAASpacing.x3) {
            LAAChatsAvatar(profile: row.group.main, name: row.name, size: LAAChatsContent.personAvatarSize)
            VStack(alignment: .leading, spacing: LAASpacing.x1) {
                Text(verbatim: row.name)
                    .font(LAAType.chatListName(row.name, japaneseSize: japaneseNameSize))
                    .lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(selected ? LAAColor.link : LAAColor.text)
                if let preview = row.lastMessage, !preview.isEmpty {
                    Text(verbatim: preview).laaTextStyle(.secondary).lineLimit(1).foregroundStyle(LAAColor.secondaryText)
                }
            }
            Spacer(minLength: LAASpacing.x2)
            VStack(alignment: .trailing, spacing: 8) {
                if let date = row.lastMessageAt {
                    Text(verbatim: LAADateText.relative(date)).laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                }
                if row.unread > 0 { LAAChatsUnreadMark(count: row.unread) }
            }
        }
        .frame(maxWidth: .infinity, minHeight: !desktop && (row.lastMessage ?? "").isEmpty ? 56 : rowHeight, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// A list row's 3D: the bundled staff art, else the name's first letter.
struct LAAChatsAvatar: View {
    let profile: String
    let name: String
    let size: CGFloat

    var body: some View {
        Group {
            if let image = LAAChatsAvatarCache.image(profile: profile) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Text(verbatim: String(name.prefix(1))).laaTextStyle(.body).foregroundStyle(LAAColor.link)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Unread in a list row: a dot for one, a count past one.
struct LAAChatsUnreadMark: View {
    let count: Int

    var body: some View {
        if count == 1 {
            Circle().fill(LAAColor.link).frame(width: 8, height: 8)
                .accessibilityLabel(Text(verbatim: LAACopy.chatsUnread(count)))
        } else {
            // A count, as the phone's chat lists show one: messages past the
            // read watermark, or one when only the server's flag is known.
            Text(verbatim: count > 99 ? "99+" : String(count))
                .laaTextStyle(.secondary).fontWeight(.semibold)
                .foregroundStyle(LAAColor.ownBubbleText)
                .padding(.horizontal, LAASpacing.x2)
                .frame(minWidth: 22, minHeight: 22)
                .background(LAAColor.ownBubble, in: RoundedRectangle(cornerRadius: LAARadius.control))
                .accessibilityLabel(Text(verbatim: LAACopy.chatsUnread(count)))
        }
    }
}
#endif
