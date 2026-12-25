#if LAA_BUILD
import LAAKit
import SwiftUI
import UIKit

enum LAAChatPerson {
    static func name(_ value: String) -> String {
        value.replacingOccurrences(of: "（無検閲）", with: " · 無検閲").replacingOccurrences(of: "[（(].*?[）)]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func role(profile: String?, name: String = "", existingRole: String? = nil) -> String? {
        if let existingRole, !existingRole.isEmpty,
           existingRole != "社長秘書・総合アドバイザー", existingRole != "Secretary" { return existingRole }
        let staff = profile.flatMap(LAAStaff.init(profile:))
            ?? LAAStaff.allCases.first { Self.name($0.name).localizedCaseInsensitiveCompare(Self.name(name)) == .orderedSame }
        guard let staff else { return nil }
        return staff.role
    }
    static func staff(member: GroupMember?, name: String) -> LAAStaff? {
        member?.profile.flatMap(LAAStaff.init(profile:))
            ?? LAAStaff.allCases.first { Self.name($0.name).localizedCaseInsensitiveCompare(Self.name(name)) == .orderedSame }
    }
}

struct LAARoleBadge: View {
    let role: String
    var body: some View {
        LAATranscriptRoleLabel(role: role)
    }
}

enum LAAChatVisibility {
    /// Internal `display_kind` tags excluded from owner-facing Chat surfaces.
    static let internalDisplayKinds: Set<String> = [
        "internal",
        "internal_notification",
        "session_return",
        "monet_inbox",
        "session_dispatch",
        "supervisor_job",
        "process_complete",
        "async_delegation_complete",
        "context_compression",
        "model_change",
    ]

    private static let backgroundAgentsFinishedRegex = try? NSRegularExpression(
        pattern: #"^\d+\s+background agents finished\b"#,
        options: [.caseInsensitive]
    )

    /// Deterministic internal text filter shared by Chat transcripts, in-chat
    /// search, Chats list previews, cached opening previews, and full-text search.
    /// Untagged legacy owner/staff messages return `false` (remain visible).
    static func isInternalText(_ text: String, displayKind: String? = nil, audience: String? = nil) -> Bool {
        if let audience = audience?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           audience == "internal" {
            return true
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Pre-verification raw Session relay notices and internal rotation
        // handoff/pointer notes must never surface in All Staff (owner
        // rulings 2026-11-30 & 2026-12-02). Scoped to `internal_notification`
        // or the cron-report wrapper itself (compaction can strip display_kind)
        // so normal owner/Monet dialogue mentioning these terms stays visible.
        let isInternalRelayOrRotationTitle = trimmed.contains("Monet｜Sessionからの報告")
            || trimmed.contains("Monetの照合前")
            || trimmed.contains("monet_followup_unacked")
            || trimmed.contains("Monet｜前の会話からの引継ぎ")
            || trimmed.contains("Monet｜会話の切替")
        if let kind = displayKind?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           internalDisplayKinds.contains(kind) {
            if !(kind == "internal_notification" && MessageNormalizer.isCronReportNote(trimmed)) {
                return true
            }
            if isInternalRelayOrRotationTitle {
                return true
            }
        } else if MessageNormalizer.isCronReportNote(trimmed), isInternalRelayOrRotationTitle {
            return true
        }
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        // Background-process and async-delegation completion notices must never
        // surface in owner-facing Chat (they can leak shell commands / auth paths).
        if lower.hasPrefix("background process finished:")
            || lower.hasPrefix("[important: background process ")
            || lower.hasPrefix("background agent work finished") {
            return true
        }
        if let regex = backgroundAgentsFinishedRegex,
           regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) != nil {
            return true
        }
        if lower.contains("[laa-internal]")
            || lower.contains("[monet-inbox]")
            || lower.contains("[session-return]")
            || lower.contains("[session-dispatch]") {
            return true
        }
        if trimmed.contains("Origin / owner: laa-bridge")
            || trimmed.contains("Client request ID: laa-bridge-") {
            return true
        }
        if trimmed.contains("You are Monet running an autonomous supervisor job turn")
            || trimmed.contains("## Event Packet") {
            return true
        }
        if trimmed.contains("\"schema\":\"laa.design.v1\"")
            || trimmed.contains("\"schema\": \"laa.design.v1\"")
            || trimmed.contains("\"kind\":\"session.returned\"")
            || trimmed.contains("\"kind\": \"session.returned\"") {
            return true
        }
        if trimmed.contains("RESULT:") && (
            trimmed.contains("REQUEST:")
                || trimmed.contains("CHANGED:")
                || trimmed.contains("VERIFIED:")
                || trimmed.contains("RESIDUAL:")
                || trimmed.contains("NEEDS_OWNER:")
        ) {
            return true
        }
        return false
    }

    /// `shows` runs over the whole transcript on every Chat render, and the
    /// text test trims, lowercases and scans each body. Its answer is kept
    /// per row and reused only for byte-identical content and tags (a row
    /// whose text changed, or another chat's row with the same id, is tested
    /// again), so a render no longer rescans every message (build 2611291448
    /// was killed by the watchdog mid-render).
    private final class InternalAnswer {
        let content: String
        let rawContent: String?
        let displayKind: String?
        let audience: String?
        let isInternal: Bool

        init(_ message: ChatMessage, isInternal: Bool) {
            content = message.content
            rawContent = message.rawContent
            displayKind = message.displayKind
            audience = message.audience
            self.isInternal = isInternal
        }

        func answers(_ message: ChatMessage) -> Bool {
            content == message.content && rawContent == message.rawContent
                && displayKind == message.displayKind && audience == message.audience
        }
    }

    private static let internalAnswers: NSCache<NSString, InternalAnswer> = {
        let cache = NSCache<NSString, InternalAnswer>()
        cache.countLimit = 20_000
        return cache
    }()

    static func isInternal(_ message: ChatMessage) -> Bool {
        let key = message.id as NSString
        if let known = internalAnswers.object(forKey: key), known.answers(message) { return known.isInternal }
        let answer = isInternalText(message.content, displayKind: message.displayKind, audience: message.audience)
            || message.rawContent.map { isInternalText($0, displayKind: message.displayKind, audience: message.audience) } == true
        internalAnswers.setObject(InternalAnswer(message, isInternal: answer), forKey: key)
        return answer
    }

    static func shows(_ message: ChatMessage) -> Bool {
        shows(message, inGroup: nil)
    }

    /// Group-aware chat transcript visibility: in All Staff and custom LAA
    /// groups (non-routines), only owner messages, staff messages, and
    /// interactive clarify/rich cards appear — internal system cards and
    /// runtime status notices are completely suppressed.
    static func shows(_ message: ChatMessage, inGroup group: LAAGroup?) -> Bool {
        if isInternal(message) { return false }
        if let group, group.kind != .routines {
            if message.role == .system || message.laaSourceKind == .systemNotice {
                return false
            }
        }
        switch message.role {
        case .reasoning: return false
        case .tool:
            // Questions and delivered cards are conversation content.
            guard let tool = message.tool else { return false }
            return ClarifyActivity.historyRecord(for: tool, rowID: message.id) != nil || !RichCard.cards(for: tool).isEmpty
        default: return true
        }
    }
    static let reactions = ["❤️", "👍", "👎", "‼️", "😂", "✅"]
    /// The stamp palette (LAAStampSet): 👍 first, now that All Staff has no
    /// good button, then more stamps to put on a reply (owner, 2026-12-04).
    static let reactionsQuick = ["👍", "❤️", "😂", "‼️", "✅", "👎"]
    static let reactionsMore = ["🙏", "🎉", "👏", "🔥", "💯", "👀", "🤔", "😮", "😢", "💡", "⭐️", "🙌"]
}

/// The transcript rows `LAAChatVisibility.shows` keeps, computed once per
/// scroll-target revision and open group. ChatView's body runs for many
/// reasons that leave the transcript alone (busy state, composer, step
/// toggles, toolbar); re-filtering the whole transcript on each of them,
/// with a cache lookup and a content compare per row, was 28 of 71 main-
/// thread samples in a 1 s Main Runloop Hang on Mac build 2612051452
/// (`ChatView.drawnMessageScrollTargets`). The target cache bumps its
/// revision on every change to a row, so an unchanged revision and group
/// means an unchanged answer.
@MainActor
final class LAAChatVisibleTargetsMemo {
    private var revision: UInt64?
    private var group: LAAGroup?
    private var previous: [ChatMessageScrollTarget] = []
    private var visibility: [Bool] = []
    private var visible: [ChatMessageScrollTarget] = []
    private(set) var computations = 0
    private(set) var lastEvaluatedRows = 0

    func visibleTargets(
        revision: UInt64,
        group: LAAGroup?,
        targets: () -> [ChatMessageScrollTarget]
    ) -> [ChatMessageScrollTarget] {
        if self.revision == revision, self.group == group { return visible }
        let all = targets()
        // A prepend or append updates target order and step placement, but
        // unchanged message content does not need another rich-card/clarify
        // parse. Reuse visibility, never the previous targets themselves.
        var prefix = 0
        var suffix = 0
        if self.group == group {
            let sharedCount = min(previous.count, all.count)
            while prefix < sharedCount, previous[prefix].message == all[prefix].message { prefix += 1 }
            while suffix < sharedCount - prefix,
                  previous[previous.count - 1 - suffix].message == all[all.count - 1 - suffix].message {
                suffix += 1
            }
        }
        let changed = all[prefix..<(all.count - suffix)]
        lastEvaluatedRows = changed.count
        var next = Array(visibility.prefix(prefix))
        next.reserveCapacity(all.count)
        next.append(contentsOf: changed.lazy.map { LAAChatVisibility.shows($0.message, inGroup: group) })
        next.append(contentsOf: visibility.suffix(suffix))
        visibility = next
        previous = all
        visible = visibility.contains(false) ? zip(all, visibility).compactMap { $0.1 ? $0.0 : nil } : all
        self.revision = revision
        self.group = group
        computations += 1
        return visible
    }
}

/// The working mark of every LAA chat: the orb (24 pt), what the agent is
/// doing when the caller knows it, and how long the turn has run. A room
/// passes neither words nor a start time and shows the orb alone.
struct LAATypingDots: View {
    var startedAt: Date? = nil
    var records: [ChatMessage] = []
    /// The real state only: thinking, a tool running, or idle while another device receives the reply.
    var state: LAAOrbState = .thinking
    var phrase: String? = nil
    /// False for the third and later orbs on one screen; they hold a still frame.
    var animates = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingRecords = false
    var body: some View {
        Button { showingRecords = true } label: {
            HStack(spacing: LAASpacing.x2) {
                LAAOrbView(state: state, diameter: 24, isOnScreen: animates && !reduceMotion)
                if let phrase {
                    Text(verbatim: phrase)
                        .id(phrase)
                        .laaTextStyle(.secondary).foregroundStyle(LAAColor.text)
                        .lineLimit(1)
                        .contentTransition(.opacity)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: phrase)
                }
                if let startedAt {
                    Spacer(minLength: LAASpacing.x2)
                    // Counts on its own; the row does not re-render each second.
                    Text(timerInterval: startedAt...Date.distantFuture, countsDown: false)
                        .laaTextStyle(.note).fontWeight(.medium).monospacedDigit()
                        .foregroundStyle(LAAColor.text)
                        .fixedSize()
                }
            }.laaPhotoSupportingText().frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(String("Show Activity Log"))
            .accessibilityValue(phrase ?? "")
            .accessibilityIdentifier("chat.typing")
            .sheet(isPresented: $showingRecords) { LAAWorkRecordsSheet(records: records) { showingRecords = false } }
    }
}

/// The turn's thinking and tool records, from the thinking row.
struct LAAWorkRecordsSheet: View {
    let records: [ChatMessage]
    let done: () -> Void
    var body: some View {
        NavigationStack {
            List {
                if records.isEmpty { Text(verbatim: "No Activity").foregroundStyle(LAAColor.secondaryText) }
                ForEach(records) { record in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(verbatim: record.role == .reasoning ? "Thinking" : "Running tool").laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                        Text(verbatim: record.content).laaTextStyle(.body).textSelection(.enabled)
                    }
                }
            }.navigationTitle(String("Activity Log")).navigationBarTitleDisplayMode(.inline)
                .toolbar { LAAChromeToolbarItem(placement: .confirmationAction) {
                    LAACloseButton(action: done).accessibilityIdentifier("laa.chat.records.close")
                } }
        }.laaSheetSize(.page)
    }
}

enum LAAChatReadReceipt {
    static func wasRead(_ id: String, messages: [ChatMessage], hasLiveResponse: Bool = false) -> Bool {
        guard messages.last(where: { $0.role == .user && !$0.isSteer })?.id == id,
              let index = messages.firstIndex(where: { $0.id == id }) else { return false }
        return hasLiveResponse || messages.dropFirst(index + 1).contains {
            [.assistant, .partial, .tool, .reasoning].contains($0.role)
        }
    }
}
/// 既読 under the owner's newest message. Reads the rows' state rather than
/// observing AppState: a bubble drawn without the chat's AppState (a test
/// host, a preview) has no environment object, and reading one there traps.
struct LAAChatDelivery: View {
    let message: ChatMessage
    @Environment(\.chatRowState) private var rowState
    @Environment(\.chatRowActions) private var rowActions
    var body: some View {
        if rowState.latestOwnerMessageID == message.id {
            if rowState.latestOwnerMessageAnswered {
                LAAChatReadMark()
            } else if let projection = rowActions?.appState.liveTurn {
                LAAChatLiveDelivery(projection: projection)
            }
        }
    }
}
private struct LAAChatReadMark: View {
    var body: some View {
        Text(verbatim: "Read").laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
            .laaPhotoSupportingText()
            .accessibilityIdentifier("chat.delivery.read")
    }
}
/// Before the reply lands: read once Hermes starts streaming or thinking.
private struct LAAChatLiveDelivery: View {
    @ObservedObject var projection: LiveTurnProjection
    var body: some View {
        if !projection.streamingText.isEmpty || projection.reasoningSegment != nil || projection.thinkingStatus != nil {
            LAAChatReadMark()
        }
    }
}
#endif
#if LAA_BUILD
/// Read aloud under a chat message: the iPhone's, not the Mac's (HO-29).
enum LAAChatReadAloud {
    static var offered: Bool {
        #if targetEnvironment(macCatalyst)
        false
        #else
        true
        #endif
    }
}

struct LAAChatTypingRow: View {
    var startedAt: Date?
    @ObservedObject var projection: LiveTurnProjection
    /// The tool running now, its input and its own words for it, as the upstream working line reads them.
    var currentToolName: String? = nil
    var currentToolInput: String? = nil
    var currentToolTitle: String? = nil
    /// Another device is getting this chat's reply.
    var repliesElsewhere = false
    @EnvironmentObject private var appState: AppState
    @Environment(\.chatRowState) private var rowState
    @ObservedObject private var groups = LAAGroupsStore.shared
    @State private var showingRecords = false
    var body: some View {
        // The thinking row of the shared transcript (HO-05): the orb and one
        // muted line on the paper, as in Work. How long the turn has run is
        // the working control's, above the composer.
        Button { showingRecords = true } label: {
            // Live thought (P0-1): the newest reasoning words on that line
            // from the first event, without a bubble.
            LAAChatLiveThoughtRow(phrase: phrase, detail: repliesElsewhere ? nil : projection.reasoningSegment?.content,
                                  isLive: !repliesElsewhere, state: orbState)
                .laaPhotoSupportingText()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(minHeight: LAASpacing.minimumTouchTarget)
        .padding(.top, LAATranscriptMetrics.turnGap - LAATranscriptMetrics.rowGap)
        .accessibilityLabel(String("Show Activity Log"))
        .accessibilityValue(LAAChatLiveThoughtRow.liveLine(repliesElsewhere ? nil : projection.reasoningSegment?.content) ?? spokenPhrase)
        .accessibilityIdentifier("chat.typing")
        .sheet(isPresented: $showingRecords) { LAAWorkRecordsSheet(records: records) { showingRecords = false } }
        .laaChatColumn(.leading)
    }
    private var orbState: LAAOrbState {
        if repliesElsewhere { return .idle }
        return currentToolName != nil || currentToolTitle != nil ? .tool : .thinking
    }
    private var activeProfile: String {
        if let group = appState.laaActiveGroup {
            return groups.liveSpeaker ?? group.main
        }
        return appState.conversationIdentityProfile
    }

    private var phrase: String {
        if repliesElsewhere { return AppLocalization.string("Replying on another device") }
        if let currentToolTitle { return currentToolTitle }
        if let currentToolName {
            return ChatStepLabel(toolName: currentToolName, input: currentToolInput, catalog: rowState.toolCatalog).runningTitle
        }
        // An employee's chat (or group live speaker): the pill's word for this wait (D-01).
        return LAAChatWorking.rowPhrase(profile: activeProfile)
    }
    /// What VoiceOver reads: the employee's word without its emoji.
    private var spokenPhrase: String {
        let phrase = phrase
        guard !repliesElsewhere, currentToolTitle == nil, currentToolName == nil,
              phrase != LAACopy.chatThinking else { return phrase }
        let spoken = LAASpokenWords.label(phrase)
        return spoken.isEmpty ? phrase : spoken
    }
    private var records: [ChatMessage] {
        var result = appState.messages.filter { $0.role == .tool || $0.role == .reasoning }
        if let segment = projection.reasoningSegment, !result.contains(where: { $0.id == segment.id }) {
            result.append(ChatMessage(id: segment.id, role: .reasoning, content: segment.content, timestamp: segment.timestamp))
        }
        return result
    }
}
#endif
#if LAA_BUILD
struct LAAConversationSearchView: View {
    @EnvironmentObject private var appState: AppState
    @State private var query = ""
    var body: some View {
        List {
            if appState.activeRoomSurface != nil {
                ForEach(appState.activeRoomReplay.events.filter {
                    GroupRoomTurns.isVisible($0)
                        && !LAAChatVisibility.isInternalText($0.messageText ?? "", displayKind: nil, audience: nil)
                        && !query.isEmpty
                        && ($0.messageText ?? "").localizedCaseInsensitiveContains(query)
                }) { event in
                    Text(verbatim: event.messageText ?? "").textSelection(.enabled)
                }
            } else {
                ForEach(appState.messages.filter { LAAChatVisibility.shows($0, inGroup: appState.laaActiveGroup) && !query.isEmpty && $0.content.localizedCaseInsensitiveContains(query) }) { message in
                    Text(verbatim: message.content).textSelection(.enabled)
                }
            }
        }.searchable(text: $query, prompt: "Search").navigationTitle(String("Find in Chat"))
    }
}
struct LAAConversationHistoryView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.laaDismissConversationInfo) private var dismissInfo
    var body: some View {
        List(appState.listedSessions.filter { $0.source == .chat && ($0.profile ?? appState.activeProfile) == appState.conversationIdentityProfile }) { session in
            Button { dismissInfo(); appState.requestOpenSession(session.id) } label: {
                Text(verbatim: session.title).foregroundStyle(LAAColor.text)
            }
        }.navigationTitle(String("Chat History"))
    }
}
#endif
#if LAA_BUILD
struct LAAGroupMemberMessage: View {
    let member: GroupMember?
    let name: String
    let text: String
    let members: [GroupMember]
    let timestamp: Double?
    let continues: Bool
    let eventID: String?
    @EnvironmentObject private var appState: AppState
    var body: some View {
        let parts = GroupMessageParts(text)
        let reply = GroupRoomReplyQuote.parse(parts.text)
        let ownText = reply?.message ?? parts.text
        LAATranscriptAgentTurn(name: LAAChatPerson.name(name), continues: continues,
            role: LAAChatPerson.role(profile: member?.profile, name: name),
            timestamp: timestamp.map { ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: $0)) }) {
                GroupMemberAvatar(member: member, name: name, size: LAATranscriptMetrics.avatar)
            } content: {
                VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    if let reply { ReplyReferenceQuoteCard(quote: reply.quote, onAccentSurface: false, authorName: reply.author) }
                    switch LAAChatDigest.presentation(text: ownText, speaker: member?.profile) {
                    case .plain:
                        HugsIdealWidth { MarkdownText(source: LAAChatLinks.linkified(GroupRoomMentions.linkingMarkdown(ownText, members: members))) }.laaChatProse()
                    case .card(let digest):
                        LAAChatDigestCard(messageID: eventID ?? name, model: digest)
                    case .proseWithEmbeddedCard(let prose, let digest):
                        VStack(alignment: .leading, spacing: LAAChatDigestCard.embeddedSpacing) {
                            HugsIdealWidth { MarkdownText(source: LAAChatLinks.linkified(GroupRoomMentions.linkingMarkdown(prose, members: members))) }.laaChatProse()
                            LAAChatDigestCard(messageID: eventID ?? name, model: digest)
                        }
                    }
                    // Preserve attachment rendering through the original component.
                    if !parts.files.isEmpty { GroupMessageFilesForLAA(text: text) }
                }
                // A hold on the text selects it; the actions are this row.
                LAAMessageActionBar(text: GroupRoomMentions.refanged(ownText),
                    onQuote: nil,
                    onReply: appState.canQuoteIntoRoom() ? { appState.replyInRoomComposer(text: text, authorName: name, authorHandle: member?.handle) } : nil,
                    onRead: LAAChatReadAloud.offered && appState.isConnected
                        ? eventID.map { id in { appState.toggleRoomReadAloud(eventID: id, text: ownText, memberProfile: member?.profile) } } : nil,
                    identifierPrefix: "room.message")
                    .padding(.leading, -8)
                }
            }.laaChatColumn(.leading)
    }
}
#endif

#if LAA_BUILD
private struct LAAConversationInfoDismissKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}
extension EnvironmentValues {
    var laaDismissConversationInfo: () -> Void {
        get { self[LAAConversationInfoDismissKey.self] }
        set { self[LAAConversationInfoDismissKey.self] = newValue }
    }
}

struct LAAReplyReferenceCard: View {
    let excerpt: String
    let author: String?
    var onAccent = false
    var body: some View {
        HStack(spacing: 8) {
            Rectangle().fill(onAccent ? LAAColor.ownBubbleText.opacity(0.7) : LAAColor.link).frame(width: 3)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: author.map(LAAChatPerson.name) ?? "Reply").laaTextStyle(.secondary).fontWeight(.semibold)
                Text(verbatim: excerpt).laaTextStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }.foregroundStyle(onAccent ? LAAColor.ownBubbleText : LAAColor.text)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
    }
}
#endif

#if LAA_BUILD
struct LAAComposerReplyReference: View {
    let reference: ComposerReplyReference
    let remove: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            LAAReplyReferenceCard(excerpt: reference.excerpt, author: reference.authorName)
            Button(action: remove) {
                LAAIconImage(.close, size: LAAIconSize.inline * LAAType.platformScale)
                    .laaControlHitTarget()
            }.buttonStyle(.plain).foregroundStyle(LAAColor.secondaryText)
                .accessibilityLabel(String("Cancel Reply"))
                .accessibilityIdentifier("composer.reply-reference.remove")
        }.padding(.leading, 12)
    }
}
#endif

#if LAA_BUILD
struct LAAGroupDelivery: View {
    let eventID: String
    @EnvironmentObject private var appState: AppState
    var body: some View {
        let events = appState.activeRoomReplay.events
        if events.last(where: \.isUserMessage)?.id == eventID,
           let index = events.firstIndex(where: { $0.id == eventID }),
           events.dropFirst(index + 1).contains(where: { $0.isMemberMessage || $0.kind == "turn.started" }) {
            Text(verbatim: "Read").laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
            .laaPhotoSupportingText()
                .accessibilityIdentifier("chat.delivery.read")
        }
    }
}
#endif

#if LAA_BUILD

#endif

