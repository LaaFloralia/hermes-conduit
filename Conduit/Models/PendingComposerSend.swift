//
//  PendingComposerSend.swift
//  Conduit
//
//  A message sent while its chat was still on its way: the saved copy at
//  launch, a New Chat Hermes hasn't created yet, or a chat reconnecting
//  (AppState+PendingSend.swift).
//

import Foundation

/// It shows as "Sends when connected" and goes through the normal send once
/// its chat is ready. It is tied to that chat: if another one opens instead,
/// or the app stops first, it goes back into its chat's draft and is never
/// sent on its own.
struct PendingComposerSend: Codable, Equatable, Identifiable {
    let id: UUID
    /// The idempotency key sent as `client_turn_id` when this message goes.
    /// It is fixed when the message is queued, so a replay after a reconnect
    /// carries the same id and a gateway that advertises `client_turn_id`
    /// deduplicates it instead of running the turn twice. Older files
    /// without the field use `id`, which was the turn id they were sent with.
    let clientTurnID: UUID
    /// Queued while the chat was reconnecting or synchronizing: Hermes may
    /// already have accepted it before the socket dropped, so it is only
    /// replayed automatically when the gateway can deduplicate by
    /// `client_turn_id`. A message queued while merely connecting (a New
    /// Chat, a saved copy) was never sent and needs no such gate.
    let queuedDuringReconnect: Bool
    /// The words as typed: what the bubble shows and what goes back into
    /// the composer if it isn't sent.
    var draftText: String
    /// Pictures or files queued alongside (or without) text while the chat
    /// connects/reconnects, so image-only sends never drop or stall.
    var attachments: [Attachment] = []
    /// A whole reply attached with its Quote button (#385), kept as its
    /// parts so it can go back into the composer as the chip.
    var replyAuthor: String?
    var replyText: String?
    var replyIsOwnMessage: Bool?
    let dashboardID: UUID
    let profile: String
    /// Every id its chat is known by. Empty for a New Chat.
    let sessionIDs: Set<String>
    /// The id its chat's draft is kept under.
    let draftSessionID: String
    /// Sent in a New Chat Hermes hadn't created yet.
    let isNewChat: Bool
    /// Its chat's title, for the notice when it isn't sent.
    let title: String
    let queuedAt: Date

    /// Every id its chat answers to, the draft's among them.
    var chatSessionIDs: Set<String> {
        isNewChat ? [] : sessionIDs.union([draftSessionID])
    }

    var draftKey: ComposerDraftKey {
        ComposerDraftKey(profile: profile, sessionID: draftSessionID, dashboardID: dashboardID)
    }

    var replyReference: ComposerReplyReference? {
        guard let replyAuthor, let replyText else { return nil }
        return ComposerReplyReference(authorName: replyAuthor, text: replyText, isOwnMessage: replyIsOwnMessage == true)
    }

    /// What goes to Hermes: the words, with the quoted reply when there is one.
    var outboundText: String {
        ComposerReplyReference.outboundText(draftText, hasAttachments: !attachments.isEmpty, replyingTo: replyReference)
    }

    /// The draft it goes back into the composer as.
    var draft: ComposerDraft {
        ComposerDraft(text: draftText, attachments: attachments, replyReference: replyReference)
    }

    init(
        id: UUID = UUID(),
        clientTurnID: UUID? = nil,
        queuedDuringReconnect: Bool = false,
        draftText: String,
        attachments: [Attachment] = [],
        replyReference: ComposerReplyReference?,
        dashboardID: UUID,
        profile: String,
        sessionIDs: Set<String>,
        draftSessionID: String,
        isNewChat: Bool,
        title: String,
        queuedAt: Date = Date()
    ) {
        self.id = id
        self.clientTurnID = clientTurnID ?? id
        self.queuedDuringReconnect = queuedDuringReconnect
        self.draftText = draftText
        self.attachments = attachments
        self.replyAuthor = replyReference?.authorName
        self.replyText = replyReference?.text
        self.replyIsOwnMessage = replyReference?.isOwnMessage
        self.dashboardID = dashboardID
        self.profile = profile
        self.sessionIDs = sessionIDs
        self.draftSessionID = draftSessionID
        self.isNewChat = isNewChat
        self.title = title
        self.queuedAt = queuedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        clientTurnID = try container.decodeIfPresent(UUID.self, forKey: .clientTurnID) ?? id
        queuedDuringReconnect = try container.decodeIfPresent(Bool.self, forKey: .queuedDuringReconnect) ?? false
        draftText = try container.decode(String.self, forKey: .draftText)
        attachments = try container.decodeIfPresent([Attachment].self, forKey: .attachments) ?? []
        replyAuthor = try container.decodeIfPresent(String.self, forKey: .replyAuthor)
        replyText = try container.decodeIfPresent(String.self, forKey: .replyText)
        replyIsOwnMessage = try container.decodeIfPresent(Bool.self, forKey: .replyIsOwnMessage)
        dashboardID = try container.decode(UUID.self, forKey: .dashboardID)
        profile = try container.decode(String.self, forKey: .profile)
        sessionIDs = try container.decode(Set<String>.self, forKey: .sessionIDs)
        draftSessionID = try container.decode(String.self, forKey: .draftSessionID)
        isNewChat = try container.decode(Bool.self, forKey: .isNewChat)
        title = try container.decode(String.self, forKey: .title)
        queuedAt = try container.decode(Date.self, forKey: .queuedAt)
    }

    /// Another send before this one went: one message, in the order typed.
    /// A reply already attached stays the one quoted.
    func appending(_ more: String, attachments moreAttachments: [Attachment] = [],
                   replyReference moreReply: ComposerReplyReference?) -> PendingComposerSend {
        var combined = self
        combined.draftText = ComposerDraft.joined(draftText, more)
        if !moreAttachments.isEmpty {
            combined.attachments.append(contentsOf: moreAttachments)
        }
        if combined.replyReference == nil, let moreReply {
            combined.replyAuthor = moreReply.authorName
            combined.replyText = moreReply.text
            combined.replyIsOwnMessage = moreReply.isOwnMessage
        }
        return combined
    }
}

extension ComposerDraft {
    /// Two drafts' words as one, the first above the second.
    static func joined(_ first: String, _ second: String) -> String {
        let top = first.trimmingCharacters(in: .whitespacesAndNewlines)
        let bottom = second.trimmingCharacters(in: .whitespacesAndNewlines)
        if top.isEmpty { return second }
        if bottom.isEmpty { return first }
        return first + "\n\n" + second
    }

    /// `restored` put back over this draft: its words first, then what was
    /// typed since; the reply chip already there stays.
    func restoring(_ restored: ComposerDraft) -> ComposerDraft {
        ComposerDraft(
            text: Self.joined(restored.text, text),
            attachments: attachments + restored.attachments,
            replyReference: replyReference ?? restored.replyReference,
            roomRecipients: roomRecipients?.isEmpty == false ? roomRecipients : restored.roomRecipients
        )
    }
}
