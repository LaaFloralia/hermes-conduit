#if LAA_BUILD
import SwiftUI
import UIKit

/// Which visual emblem a group row draws in the Chat list (iPhone and Mac):
/// - `定期実行` draws a dedicated routines emblem (never Monet's single icon).
/// - `All Staff` and multi-member groups draw overlapping member faces.
/// - A single-member group draws that member's face.
enum LAAGroupRowIconModel: Equatable {
    case routinesIcon
    case memberFaces([LAAStaff])
    case singleStaff(LAAStaff)

    static func resolve(for group: LAAGroup) -> Self {
        if group.kind == .routines { return .routinesIcon }
        var ordered: [LAAStaff] = []
        let main = group.mainStaff
        if group.members.contains(LAAGroup.profile(main)) { ordered.append(main) }
        for staff in group.memberStaff where !ordered.contains(staff) { ordered.append(staff) }
        if ordered.count > 1 { return .memberFaces(ordered) }
        return .singleStaff(ordered.first ?? main)
    }
}

/// One LAA group in the Chat list, drawn in the person row's sizes and type:
/// its group emblem (overlapping member faces, or the routines emblem for
/// 定期実行), name, latest words and unread mark when this device knows them.
struct LAAGroupListRow: View {
    @ScaledMetric(relativeTo: .body) private var japaneseNameSize: CGFloat = 16
    let row: LAAChatsGroupRow
    var selected = false
    /// The Mac's split list draws taller rows, as it does for people.
    var desktop = false

    private var rowHeight: CGFloat { desktop ? 72 : 64 }

    var body: some View {
        HStack(spacing: LAASpacing.x3) {
            LAAGroupListIcon(group: row.group, size: LAAChatsContent.personAvatarSize)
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

/// A group row's icon in the Chat list (iPhone and Mac).
struct LAAGroupListIcon: View {
    let group: LAAGroup
    let size: CGFloat

    var body: some View {
        switch LAAGroupRowIconModel.resolve(for: group) {
        case .routinesIcon:
            Image(systemName: "clock.arrow.2.circlepath")
                .laaTextStyle(.rowTitle)
                .foregroundStyle(LAAColor.link)
                .frame(width: size, height: size)
                .background(LAAColor.subtleSurface, in: Circle())
                .overlay { Circle().strokeBorder(LAAColor.separator, lineWidth: 0.5) }
                .accessibilityHidden(true)
        case .memberFaces(let members):
            LAAGroupMemberFaces(members: members, size: size)
        case .singleStaff(let staff):
            LAAChatsAvatar(profile: LAAGroup.profile(staff), name: staff.name, size: size)
        }
    }
}

/// Overlapping circular staff faces for multi-member LAA groups (All Staff and
/// custom groups): two faces on a diagonal, three in a cluster, or two faces
/// with a `+N` count badge when four or more staff belong to the group.
struct LAAGroupMemberFaces: View {
    let members: [LAAStaff]
    let size: CGFloat

    private enum Slot: Identifiable {
        case staff(LAAStaff)
        case more(Int)

        var id: String {
            switch self {
            case .staff(let member): return member.rawValue
            case .more(let count): return "more-\(count)"
            }
        }
    }

    private var slots: [Slot] {
        guard members.count > 3 else { return members.map(Slot.staff) }
        return members.prefix(2).map(Slot.staff) + [.more(members.count - 2)]
    }

    var body: some View {
        let items = slots
        ZStack(alignment: .topLeading) {
            switch items.count {
            case 0:
                Image(systemName: "person.2.fill")
                    .laaTextStyle(.secondary)
                    .foregroundStyle(LAAColor.link)
                    .frame(width: size, height: size)
                    .background(LAAColor.subtleSurface, in: Circle())
            case 1:
                slotView(items[0], diameter: size)
            case 2:
                let diameter = (size * 0.68).rounded(.down)
                slotView(items[0], diameter: diameter)
                slotView(items[1], diameter: diameter)
                    .offset(x: size - diameter, y: size - diameter)
            default:
                let diameter = (size * 0.58).rounded(.down)
                slotView(items[0], diameter: diameter)
                    .offset(x: ((size - diameter) / 2).rounded(.down), y: 0)
                slotView(items[1], diameter: diameter)
                    .offset(x: 0, y: size - diameter)
                slotView(items[2], diameter: diameter)
                    .offset(x: size - diameter, y: size - diameter)
            }
        }
        .frame(width: size, height: size, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    private func slotView(_ slot: Slot, diameter: CGFloat) -> some View {
        Group {
            switch slot {
            case .staff(let member):
                let profile = LAAGroup.profile(member)
                if let image = LAAChatsAvatarCache.image(profile: profile) {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Text(verbatim: String(member.name.prefix(1)))
                        .laaTextStyle(.note).fontWeight(.semibold)
                        .foregroundStyle(LAAColor.link)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(LAAColor.subtleSurface)
                }
            case .more(let count):
                Text(verbatim: "+\(count)")
                    .laaTextStyle(.note).fontWeight(.semibold)
                    .foregroundStyle(LAAColor.link)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(LAAColor.subtleSurface)
            }
        }
        .frame(width: diameter, height: diameter)
        .background(LAAColor.background)
        .clipShape(Circle())
        .overlay { Circle().strokeBorder(LAAColor.background, lineWidth: 1.5) }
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
