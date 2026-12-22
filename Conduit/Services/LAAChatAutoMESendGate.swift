#if LAA_BUILD
import Foundation

/// Pure, deterministic eligibility for the one-turn Auto ME opt-in carried on
/// a regular 1:1 Chat `prompt.submit`. It performs no I/O, reads no
/// preferences, and never changes a model, effort, session, or draft.
///
/// The caller derives these facts at the regular send before the optimistic
/// turn state and attachment upload, from the captured submission identity
/// and the turn's own inputs. The server remains authoritative for manual
/// pins the app cannot see.
enum LAAChatAutoMESendGate {
    struct Turn: Equatable, Sendable {
        /// The local opt-in toggle `laa.chat.autoME.enabled`.
        let isEnabled: Bool
        /// The gateway advertised `laa_auto_me` on `gateway.ready`.
        let gatewaySupportsAutoME: Bool
        let isQueued: Bool
        let isVoice: Bool
        let isCall: Bool
        let isPendingReplay: Bool
        let isGroup: Bool
        let isHidden: Bool
        let isSlash: Bool
        let hasText: Bool
        let isAttachmentOnly: Bool
        let isCurrentConversation: Bool
        /// The app knows the conversation is on an explicit manual pin
        /// (a manual-only route in the Chat catalog).
        let hasKnownManualPin: Bool
    }

    static func eligible(_ turn: Turn) -> Bool {
        turn.isEnabled
            && turn.gatewaySupportsAutoME
            && !turn.isQueued
            && !turn.isVoice
            && !turn.isCall
            && !turn.isPendingReplay
            && !turn.isGroup
            && !turn.isHidden
            && !turn.isSlash
            && turn.hasText
            && !turn.isAttachmentOnly
            && turn.isCurrentConversation
            && !turn.hasKnownManualPin
    }
}
#endif
