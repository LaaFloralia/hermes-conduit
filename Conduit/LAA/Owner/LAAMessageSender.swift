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

    /// Neutral label rendered for invalid/spoofed speakers or unattributed legacy
    /// rows in custom groups whose main staff is not Monet.
    static let neutralSpeakerLabel = "AI社員"

    /// Who an agent row names: a notification source (`decision_board`,
    /// `proactive_alert`, `system_notice`), an allowlisted group staff member,
    /// the conversation's own agent, or a neutral fallback when anti-spoofing
    /// rejects an invalid speaker or a custom group row has nil speaker.
    struct Author: Equatable {
        let profile: String?
        let name: String
        let role: String?
        /// The picture's accessibility name; the agent's own for the
        /// conversation's agent.
        let avatarName: String
        /// Non-nil when the row carries a closed `LAAMessageSourceKind`.
        let sourceKind: LAAMessageSourceKind?
        /// True when the row must render the neutral placeholder avatar
        /// (never attributed to Monet).
        let isNeutral: Bool
    }

    static func author(
        speaker: String?,
        speakerInvalid: Bool = false,
        sourceKind: LAAMessageSourceKind? = nil,
        conversation profile: String,
        identity: ConversationAgentIdentity,
        group: LAAGroup? = nil,
        content: String? = nil
    ) -> Author {
        author(
            speaker: speaker,
            speakerInvalid: speakerInvalid,
            sourceKind: sourceKind,
            conversation: profile,
            identity: identity,
            inGroup: group != nil,
            groupMain: group?.main,
            content: content
        )
    }

    static func author(
        speaker: String?,
        speakerInvalid: Bool = false,
        sourceKind: LAAMessageSourceKind? = nil,
        conversation profile: String,
        identity: ConversationAgentIdentity,
        inGroup: Bool,
        groupMain: String? = nil,
        content: String? = nil
    ) -> Author {
        // 1. Notification/system sources render fixed-frame SF Symbol tile + source label.
        if let sourceKind, sourceKind.usesSourceTile {
            return Author(
                profile: nil,
                name: sourceKind.label,
                role: nil,
                avatarName: sourceKind.label,
                sourceKind: sourceKind,
                isNeutral: false
            )
        }

        // 2. Anti-spoofing: speaker present but outside closed 9-staff allowlist
        // NEVER falls back to Monet.
        let trimmedSpeaker = speaker?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validatedSpeaker = LAAGroup.validatedSpeaker(trimmedSpeaker)
        let rejected = speakerInvalid || (trimmedSpeaker != nil && !trimmedSpeaker!.isEmpty && validatedSpeaker == nil)
        if rejected {
            return Author(
                profile: nil,
                name: neutralSpeakerLabel,
                role: nil,
                avatarName: neutralSpeakerLabel,
                sourceKind: sourceKind,
                isNeutral: true
            )
        }

        // 3. Valid allowlisted speaker (any of the 9 eligible staff), or unambiguous
        // group self-introduction when metadata was lost mid-stream/reconnect.
        let resolvedSpeaker = validatedSpeaker
            ?? (inGroup ? content.flatMap { LAAGroupChatMentions.inferredSpeaker(from: $0, inGroupMain: groupMain) } : nil)
        if let valid = resolvedSpeaker {
            let name = LAAChatPerson.name(LAAStaff(profile: valid)?.name ?? valid)
            return Author(
                profile: valid,
                name: name,
                role: LAAChatPerson.role(profile: valid),
                avatarName: name,
                sourceKind: sourceKind,
                isNeutral: false
            )
        }

        // 4. Legacy nil speaker in a custom group where main != laa-monet -> neutral.
        if inGroup, let groupMain, groupMain != LAAGroup.monet {
            return Author(
                profile: nil,
                name: neutralSpeakerLabel,
                role: nil,
                avatarName: neutralSpeakerLabel,
                sourceKind: sourceKind,
                isNeutral: true
            )
        }

        // 5. Legacy nil speaker in All Staff (group.main == laa-monet) or 1:1 chat -> conversation agent.
        let resolvedName = LAAChatPerson.name(agentName(profile: profile, identity: identity))
        return Author(
            profile: profile,
            name: resolvedName,
            role: LAAChatPerson.role(profile: profile),
            avatarName: identity.name,
            sourceKind: sourceKind,
            isNeutral: false
        )
    }

    /// A routine report card's title in a group (定期実行): led by the staff
    /// member whose routine it is, unless the title already names them.
    static func reportTitle(_ title: String, speaker: String?) -> String {
        guard let valid = LAAGroup.validatedSpeaker(speaker), let staff = LAAStaff(profile: valid) else { return title }
        let name = LAAChatPerson.name(staff.name)
        guard !name.isEmpty, !title.hasPrefix(name) else { return title }
        return name + " · " + title
    }

    /// The staff member responsible for a scheduled-run report row: prefers the
    /// authoritative `display_metadata.speaker` (validated against the closed
    /// 9-staff allowlist), and falls back to a leading staff name in legacy
    /// untagged report titles when speaker was not rejected.
    static func reportStaff(speaker: String?, speakerInvalid: Bool = false, title: String) -> LAAStaff? {
        if speakerInvalid { return nil }
        if let valid = LAAGroup.validatedSpeaker(speaker), let staff = LAAStaff(profile: valid) { return staff }
        if let speaker, !speaker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nil
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for staff in LAAGroup.eligible {
            var prefixes = [LAAChatPerson.name(staff.name)]
            if staff == .cio { prefixes.append("Sherlock") }
            if staff == .cos { prefixes.append("Merlin") }
            for name in prefixes where !name.isEmpty {
                for sep in ["｜", ":", "：", " · "] where trimmed.hasPrefix(name + sep) {
                    return staff
                }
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
                    HStack(spacing: LAASpace.s8) {
                        LAAAdministrationRoleLabel().layoutPriority(1)
                        LAASenderName(text: LAAOwnerIdentity.name)
                    }
                    .accessibilityRepresentation { Text(verbatim: LAAOwnerIdentity.spokenHeader) }
                    .accessibilityIdentifier("chat.sender.owner")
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

/// A neutral face for an AI that has no employee mascot or failed speaker
/// allowlist validation: nothing about the picture claims an employee.
struct LAAAgentPlaceholderAvatar: View {
    var size: CGFloat = LAASender.avatarSize
    var body: some View {
        ZStack {
            Circle()
                .fill(LAAColor.subtleSurface)
            Circle()
                .strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
            Image(systemName: "sparkle")
                .font(.system(size: size * 0.45, weight: .semibold))
                .foregroundStyle(LAAColor.secondaryText)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Which rows start a run. A row continues the run when the row right
/// before it is the same speaker's ordinary message bubble within the
/// run-collapsing window, on the same calendar day, with no notification
/// source, owner-note, or invalid-speaker boundary.
enum LAASenderRun {
    enum Speaker: Equatable { case owner, agent, member(String), other }

    /// Maximum gap between consecutive same-speaker turns in a group chat
    /// before showing the header again (3 minutes).
    static let groupBreakInterval: TimeInterval = 180
    /// Maximum gap between consecutive same-speaker turns in a 1:1 chat
    /// before showing the header again (15 minutes).
    static let directBreakInterval: TimeInterval = 900

    /// A group row's validated non-Monet staff profile; nil for Monet or
    /// absent/invalid speakers.
    static func groupSpeaker(_ profile: String?) -> String? {
        guard let valid = LAAGroup.validatedSpeaker(profile), valid != LAAGroup.monet else { return nil }
        return valid
    }

    /// An agent row's speaker: the group member who said it, else the agent.
    static func agent(_ speaker: String?) -> Speaker {
        groupSpeaker(speaker).map(Speaker.member) ?? .agent
    }

    static func continues(_ speakers: [Speaker], at index: Int) -> Bool {
        guard index > 0, speakers.indices.contains(index), speakers[index] != .other else { return false }
        return speakers[index - 1] == speakers[index]
    }

    /// Resolves a message's run-collapsing speaker identity. Returns `.other`
    /// (always starts a fresh header) for steps, steers, system/tool rows,
    /// non-nil `laaSourceKind`, `laaOwnerNote`, invalid speakers, or legacy
    /// nil-speaker rows inside a custom non-Monet group.
    static func speaker(
        of target: ChatMessageScrollTarget,
        inGroup: Bool = false,
        groupMain: String? = nil
    ) -> Speaker {
        guard target.step == nil, !target.isStep else { return .other }
        return speaker(of: target.message, inGroup: inGroup, groupMain: groupMain)
    }

    static func speaker(
        of message: ChatMessage,
        inGroup: Bool = false,
        groupMain: String? = nil
    ) -> Speaker {
        if message.laaSourceKind != nil || message.laaOwnerNote || message.laaSpeakerInvalid {
            return .other
        }
        switch message.role {
        case .user:
            return message.isSteer ? .other : .owner
        case .assistant:
            if let raw = message.laaSpeaker?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                guard let valid = LAAGroup.validatedSpeaker(raw) else { return .other }
                return valid == LAAGroup.monet ? .agent : .member(valid)
            }
            if inGroup, let inferred = LAAGroupChatMentions.inferredSpeaker(from: message.content, inGroupMain: groupMain) {
                return inferred == LAAGroup.monet ? .agent : .member(inferred)
            }
            if inGroup, let groupMain, groupMain != LAAGroup.monet {
                return .other
            }
            return .agent
        default:
            return .other
        }
    }

    /// True when `target` may omit its header because the immediately preceding
    /// visible row is the same speaker without crossing a day boundary,
    /// notification source, standalone owner-note, invalid speaker, or time gap
    /// (`>= 180s` in groups, `>= 900s` in 1:1).
    static func continues(
        _ target: ChatMessageScrollTarget,
        in visible: [ChatMessageScrollTarget],
        inGroup: Bool = false,
        groupMain: String? = nil,
        calendar: Calendar = .current
    ) -> Bool {
        let currentSpeaker = speaker(of: target, inGroup: inGroup, groupMain: groupMain)
        guard currentSpeaker != .other else { return false }
        var lower = 0, upper = visible.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if visible[middle].order < target.order { lower = middle + 1 } else { upper = middle }
        }
        guard lower > 0 else { return false }
        let previous = visible[lower - 1]
        if previous.message.laaSourceKind != nil
            || previous.message.laaOwnerNote
            || previous.message.laaSpeakerInvalid {
            return false
        }
        guard speaker(of: previous, inGroup: inGroup, groupMain: groupMain) == currentSpeaker else {
            return false
        }
        let currentDate = MessageTimestampFormatter.date(from: target.message.timestamp)
        let previousDate = MessageTimestampFormatter.date(from: previous.message.timestamp)
        if LAAChatDay.startsSection(currentDate, after: previousDate, calendar: calendar) {
            return false
        }
        if let currentDate, let previousDate {
            let threshold = inGroup ? groupBreakInterval : directBreakInterval
            let elapsed = abs(currentDate.timeIntervalSince(previousDate))
            if !(elapsed < threshold) {
                return false
            }
        }
        return true
    }

    /// Matching run-continuation check for `StreamingBubble` so headers never
    /// flicker or misattribute while a turn streams before settling.
    static func streamingContinues(
        previous: ChatMessage?,
        liveAttribution: LAAGroupsStore.LiveTurnAttribution,
        startedAt: Date? = nil,
        inGroup: Bool,
        groupMain: String? = nil,
        calendar: Calendar = .current
    ) -> Bool {
        guard let previous, previous.role == .assistant else { return false }
        if liveAttribution.speakerInvalid || liveAttribution.sourceKind != nil || liveAttribution.isOwnerNote {
            return false
        }
        if previous.laaSpeakerInvalid || previous.laaSourceKind != nil || previous.laaOwnerNote {
            return false
        }
        let liveSpeaker: Speaker
        if let valid = LAAGroup.validatedSpeaker(liveAttribution.speaker) {
            liveSpeaker = valid == LAAGroup.monet ? .agent : .member(valid)
        } else if inGroup, let groupMain, groupMain != LAAGroup.monet {
            return false
        } else {
            liveSpeaker = .agent
        }
        guard speaker(of: previous, inGroup: inGroup, groupMain: groupMain) == liveSpeaker else {
            return false
        }
        let previousDate = MessageTimestampFormatter.date(from: previous.timestamp)
        if let startedAt {
            if LAAChatDay.startsSection(startedAt, after: previousDate, calendar: calendar) {
                return false
            }
            if let previousDate {
                let threshold = inGroup ? groupBreakInterval : directBreakInterval
                let elapsed = abs(startedAt.timeIntervalSince(previousDate))
                if !(elapsed < threshold) {
                    return false
                }
            }
        }
        return true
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
