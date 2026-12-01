#if LAA_BUILD
import Foundation

/// Mention presentation for LAA's own groups (All Staff, 定期実行 and the
/// owner's groups). Routing is unchanged: the text sent to Hermes is never
/// rewritten here. Only the copy handed to the Markdown renderer receives
/// the existing `conduit-mention` links, so recognized names take the shared
/// mention colour and the staff profile on the link lets the text bridge put
/// that employee's existing 3D face immediately after the name.
enum LAAGroupChatMentions {
    /// The group's staff as the hosted-room mention model understands them:
    /// profile and handle make `@laa-cfo`/`@cfo` resolve, the display name
    /// makes `@Morgan` resolve, and the role keeps `@CFO` recognizable for
    /// the officers whose personal name differs from their title.
    static func members(of group: LAAGroup) -> [GroupMember] {
        group.memberStaff.map { staff in
            let profile = LAAGroup.profile(staff)
            return GroupMember(
                memberID: profile,
                profile: profile,
                handle: staff.rawValue,
                displayName: staff.name,
                target: nil,
                extra: [:],
                previousNames: [staff.role]
            )
        }
    }

    /// The display copy with recognized mentions linked for styling. Unknown
    /// tokens, e-mail addresses, code spans/blocks and links keep the exact
    /// prose they had, as in GroupRoomMentions.
    static func linkingMarkdown(_ text: String, group: LAAGroup?) -> String {
        guard let group, text.contains("@") else { return text }
        return GroupRoomMentions.linkingMarkdown(text, members: members(of: group))
    }

    /// A shallow display copy of `message`; the stored/raw content is not
    /// changed. Nil or ordinary chats return the original value unchanged.
    static func presenting(_ message: ChatMessage, group: LAAGroup?) -> ChatMessage {
        guard let group else { return message }
        let linked = linkingMarkdown(message.content, group: group)
        guard linked != message.content else { return message }
        var copy = message
        copy.content = linked
        return copy
    }
}
#endif
