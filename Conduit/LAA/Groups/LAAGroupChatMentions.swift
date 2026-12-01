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

    /// Distinct, high-contrast, WCAG-readable per-staff accent colors so each
    /// employee's `@mention` stands out clearly in both assistant and owner bubbles.
    static let staffTints: [String: CustomAccentColor] = {
        let hexes: [LAAStaff: String] = [
            .monet: "#7A4BB8",
            .monetUncensored: "#9333EA",
            .cto: "#2563EB",
            .cfo: "#0D7A5F",
            .cio: "#B45309",
            .cos: "#4338CA",
            .cso: "#B91C1C",
            .argus: "#0E7490",
            .researcher: "#6D28D9",
            .design: "#BE185D",
        ]
        var result: [String: CustomAccentColor] = [:]
        for (staff, hex) in hexes {
            if let color = CustomAccentColor(hex: hex) {
                result[LAAGroup.profile(staff)] = color
            }
        }
        return result
    }()

    /// The display copy with recognized mentions linked for styling. Unknown
    /// tokens, e-mail addresses, code spans/blocks and links keep the exact
    /// prose they had, as in GroupRoomMentions.
    static func linkingMarkdown(_ text: String, group: LAAGroup?) -> String {
        guard let group, text.contains("@") else { return text }
        return GroupRoomMentions.linkingMarkdown(text, members: members(of: group), tints: staffTints)
    }

    private static let legacyGroupPrefixRegex = try? NSRegularExpression(
        pattern: #"^\s*\[LAAグループ「[^」\n]*」での発言です。[^\]]*\](?:\s*\[(?:このグループの前提|議長ルール):[^\]]*\])*\s*"#,
        options: []
    )

    /// Strips any legacy DB-persisted group routing preamble from owner messages
    /// (`[LAAグループ「...」での発言です。...][議長ルール:...]`) when followed by the
    /// owner's actual message text.
    static func strippingLegacyPrefix(_ text: String) -> String {
        guard text.contains("[LAAグループ「"), let regex = legacyGroupPrefixRegex else { return text }
        let full = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: full),
              match.range.location == 0,
              let swiftRange = Range(match.range, in: text) else {
            return text
        }
        let remainder = String(text[swiftRange.upperBound...])
        return remainder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : remainder
    }

    /// A shallow display copy of `message`; the stored/raw content is not
    /// changed. Strips legacy group prefixes for owner rows and links group
    /// mentions when `group` is non-nil.
    static func presenting(_ message: ChatMessage, group: LAAGroup?) -> ChatMessage {
        var content = message.role == .user ? strippingLegacyPrefix(message.content) : message.content
        if let group {
            content = linkingMarkdown(content, group: group)
        }
        guard content != message.content else { return message }
        var copy = message
        copy.content = content
        return copy
    }
}
#endif
