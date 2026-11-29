#if LAA_BUILD
import LAAKit
import SwiftUI

/// Who said a message, the same way in Chat, groups and Work: the speaker's
/// 30 pt picture and name above the bubble, once per run of messages, the
/// bubble starting at the picture's edge. AI speakers lead on the left; the
/// owner trails on the right, with the square role label only the owner
/// carries.
enum LAASender {
    /// The group chat's member picture (`GroupMemberBubble.avatarSize`).
    static let avatarSize: CGFloat = 30
    static let avatarSpacing: CGFloat = 9
    static let headerSpacing: CGFloat = 3
    /// Small, so the label reads as a square plate rather than a pill.
    static let badgeCornerRadius: CGFloat = 4
    /// What a bubble leaves free on the other speaker's side, so whose side
    /// it is stays plain. The bubble starts at its own edge, under the
    /// picture, not indented under the name: indented on both sides the
    /// conversation sat in a narrow strip down the middle (owner, 2026-11-11).
    static let oppositeGap: CGFloat = 44
    /// The widest a bubble gets, a comfortable line on a Mac or iPad; on the
    /// iPhone the column less `oppositeGap` is narrower.
    static let bubbleMaxWidth: CGFloat = 620

    /// The widest a bubble gets in a chat column `column` wide: 620, and on
    /// a Mac's wide window a share of the column, so a maximized window's
    /// bubbles, tables, pictures and previews widen with it (owner,
    /// 2026-11-15).
    static func bubbleMaxWidth(column: CGFloat) -> CGFloat {
        #if targetEnvironment(macCatalyst)
        max(bubbleMaxWidth, (column * ReadableWidth.macBubbleShare).rounded(.down))
        #else
        bubbleMaxWidth
        #endif
    }

    /// The employee's name as the chat's header shows it.
    static func agentName(profile: String, identity: ConversationAgentIdentity) -> String {
        LAAStaff(profile: profile)?.name ?? (profile == "default" ? LAACopy.agent : identity.name)
    }

    /// Who an agent row names: the staff member who said it in a group
    /// (`ChatMessage.laaSpeaker`, or the store's live speaker while it
    /// streams), else the conversation's own agent.
    struct Author: Equatable {
        let profile: String
        let name: String
        let role: String?
        /// The picture's accessibility name; the agent's own for the
        /// conversation's agent.
        let avatarName: String
    }

    static func author(speaker: String?, conversation profile: String, identity: ConversationAgentIdentity) -> Author {
        guard let speaker = LAASenderRun.groupSpeaker(speaker) else {
            return Author(profile: profile, name: LAAChatPerson.name(agentName(profile: profile, identity: identity)),
                          role: LAAChatPerson.role(profile: profile), avatarName: identity.name)
        }
        let name = LAAChatPerson.name(LAAStaff(profile: speaker)?.name ?? speaker)
        return Author(profile: speaker, name: name, role: LAAChatPerson.role(profile: speaker), avatarName: name)
    }

    /// A routine report card's title in a group (定期実行): led by the staff
    /// member whose routine it is, unless the title already names them.
    static func reportTitle(_ title: String, speaker: String?) -> String {
        guard let speaker, let staff = LAAStaff(profile: speaker) else { return title }
        let name = LAAChatPerson.name(staff.name)
        guard !name.isEmpty, !title.hasPrefix(name) else { return title }
        return name + " · " + title
    }

    /// The staff member responsible for a scheduled-run report row: prefers the
    /// authoritative `display_metadata.speaker`, and falls back to a leading
    /// staff name in legacy untagged report titles.
    static func reportStaff(speaker: String?, title: String) -> LAAStaff? {
        if let speaker, let staff = LAAStaff(profile: speaker) { return staff }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for staff in LAAGroup.eligible {
            let name = LAAChatPerson.name(staff.name)
            guard !name.isEmpty else { continue }
            for sep in ["｜", ":", "：", " · "] where trimmed.hasPrefix(name + sep) {
                return staff
            }
        }
        return nil
    }
}

/// An owner's message: the header above, the picture beside it on the
/// trailing side. `continues` drops both for the next message in a run, and
/// keeps the bubble's edge where the first one's was.
struct LAAOwnerMessageRow<Content: View>: View {
    @Environment(\.chatColumnWidth) private var column
    var continues = false
    var timestamp: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if !continues {
                HStack(spacing: 8) {
                    LAAMessageTime(timestamp: timestamp)
                    LAAOwnerHeader(name: LAAOwnerIdentity.name, badgeFirst: true)
                    LAAOwnerAvatarView().frame(width: 30, height: 30).accessibilityHidden(true)
                }
            }
            content.frame(maxWidth: LAASender.bubbleMaxWidth(column: column), alignment: .trailing)
                .padding(.leading, LAASender.oppositeGap)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }.frame(maxWidth: .infinity, alignment: .trailing)
    }
}

struct LAAAgentMessageRow<Avatar: View, Content: View>: View {
    @Environment(\.chatColumnWidth) private var column
    let name: String
    var continues = false
    var role: String? = nil
    var timestamp: String? = nil
    @ViewBuilder let avatar: Avatar
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !continues {
                HStack(spacing: 8) {
                    avatar.frame(width: 30, height: 30).accessibilityHidden(true)
                    LAASenderName(text: name).accessibilityIdentifier("chat.sender.agent")
                    if let role { LAARoleBadge(role: role) }
                    LAAMessageTime(timestamp: timestamp)
                }
            }
            content.frame(maxWidth: LAASender.bubbleMaxWidth(column: column), alignment: .leading)
                .padding(.trailing, LAASender.oppositeGap)
                .frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A neutral face for an AI that has no employee mascot: the model is named
/// beside it, and nothing about the picture claims an employee.
struct LAAAgentPlaceholderAvatar: View {
    var size: CGFloat = LAASender.avatarSize
    var body: some View {
        Image(systemName: "sparkle")
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(LAAColor.link)
            .frame(width: size, height: size)
            .background(LAAColor.selectionFill, in: Circle())
            .overlay { Circle().strokeBorder(LAAColor.separator, lineWidth: 0.5) }
    }
}

/// Which rows start a run. A row continues the run when the row right
/// before it is the same speaker's message bubble. In a group, each staff
/// member who answers is a speaker of their own (`member`), so a reply by
/// another member starts a new run with its own header.
enum LAASenderRun {
    enum Speaker: Equatable { case owner, agent, member(String), other }

    /// A group row's staff profile; nil for the conversation's own agent
    /// (Monet chairs every group, so her rows stay `agent`).
    static func groupSpeaker(_ profile: String?) -> String? {
        guard let profile, !profile.isEmpty, profile != LAAGroup.monet else { return nil }
        return profile
    }

    /// An agent row's speaker: the group member who said it, else the agent.
    static func agent(_ speaker: String?) -> Speaker {
        groupSpeaker(speaker).map(Speaker.member) ?? .agent
    }

    static func continues(_ speakers: [Speaker], at index: Int) -> Bool {
        guard index > 0, speakers.indices.contains(index), speakers[index] != .other else { return false }
        return speakers[index - 1] == speakers[index]
    }

    /// The chat transcript's rows: steps (thinking, tools) break a run, so the
    /// reply after them names its speaker again.
    static func speaker(of target: ChatMessageScrollTarget) -> Speaker {
        guard target.step == nil, !target.isStep else { return .other }
        switch target.message.role {
        case .user: return target.message.isSteer ? .other : .owner
        case .assistant: return agent(target.message.laaSpeaker)
        default: return .other
        }
    }

    /// The previous visible row, found by order like the day separator.
    static func continues(_ target: ChatMessageScrollTarget, in visible: [ChatMessageScrollTarget]) -> Bool {
        let speaker = speaker(of: target)
        guard speaker != .other else { return false }
        var lower = 0, upper = visible.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if visible[middle].order < target.order { lower = middle + 1 } else { upper = middle }
        }
        guard lower > 0 else { return false }
        return self.speaker(of: visible[lower - 1]) == speaker
    }
}

private struct LAASenderContinuesKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Set per chat row: the row before it is the same speaker's bubble.
    var laaSenderContinues: Bool {
        get { self[LAASenderContinuesKey.self] }
        set { self[LAASenderContinuesKey.self] = newValue }
    }
}

/// A message's time under its bubble, in the chat's style.
struct LAAMessageTime: View {
    let timestamp: String?
    var body: some View {
        if let timestamp, let label = MessageTimestampFormatter.displayString(for: timestamp) {
            Text(verbatim: label)
                .laaTextStyle(.note).fontWeight(.medium)
                .monospacedDigit()
                .laaPhotoSupportingText()
                .foregroundStyle(LAAColor.secondaryText)
        }
    }
}
#endif
