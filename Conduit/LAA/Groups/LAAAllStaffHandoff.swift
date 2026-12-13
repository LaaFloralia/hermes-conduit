#if LAA_BUILD
import Foundation
import LAAKit
import SwiftUI

enum LAAHandoffButtonState: Equatable {
    case idle
    case sending
    case sent
    case failed
}

/// Pure eligibility and formatting rules for forwarding a 1-on-1 staff message
/// into All Staff with `@Monet`.
enum LAAAllStaffHandoffEligibility {
    /// Available on 1-on-1 specialist staff replies (e.g. Ada, Iris, Morgan,
    /// Talos, Fermi, Veritas, Argus, Shannon, Flora, Kepler, Solon) where the
    /// live session runs on that specialist's profile rather than Monet's
    /// group host. Hidden in All Staff, custom groups, uncensored Monet, and
    /// offline chats.
    static func canHandoff(profile: String?, isAllStaff: Bool, online: Bool) -> Bool {
        guard !isAllStaff, online, let raw = profile else { return false }
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let staff = LAAStaff(profile: normalized), staff != .monet else { return false }
        return LAAGroup.eligible.contains(staff)
    }

    static func formatMessage(fromProfile: String, text: String) -> String {
        let trimmed = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(3000))
        let staffName = LAAStaff(profile: fromProfile).map { LAAChatPerson.name($0.name) } ?? fromProfile
        let alreadyMentionsMonet = trimmed.range(
            of: #"(?:^|[\s「『（(・•\-])[@＠](?:monet|laa-monet|coo)\b"#,
            options: [.regularExpression, .caseInsensitive]
        ) != nil
        let header = alreadyMentionsMonet
            ? "【1対1会話（\(staffName)）からの引き継ぎ】"
            : "@Monet 【1対1会話（\(staffName)）からの引き継ぎ】"
        return "\(header)\n\n\(trimmed)"
    }

    static func idempotencyKey(profile: String, messageID: String) -> LAABridgeIdempotencyKey {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:-")
        let cleanProfile = String(profile.unicodeScalars.filter(allowed.contains).prefix(32))
        let cleanMessage = String(messageID.unicodeScalars.filter(allowed.contains).prefix(120))
        let candidate = "handoff:\(cleanProfile):\(cleanMessage)"
        return LAABridgeIdempotencyKey(restoring: candidate) ?? LAABridgeIdempotencyKey()
    }
}

struct LAAAllStaffHandoffResponse: Decodable, Equatable {
    let id: String
    let targetGroup: String
    let fromProfile: String
    let staffName: String
    let mentionMonet: Bool
    let handoffMessage: String
}

@MainActor
final class LAAAllStaffHandoffStore: ObservableObject {
    static let shared = LAAAllStaffHandoffStore()

    @Published private(set) var states: [String: LAAHandoffButtonState] = [:]

    #if DEBUG
    var senderForTesting: ((_ profile: String, _ messageID: String, _ text: String) async throws -> LAAAllStaffHandoffResponse)?
    #endif

    func state(profile: String, messageID: String) -> LAAHandoffButtonState {
        states[key(profile: profile, messageID: messageID)] ?? .idle
    }

    /// Formats the 1-on-1 message through Bridge (or locally offline), merges it
    /// into All Staff's composer draft without overwriting an existing draft,
    /// and opens All Staff so the owner can review or send straight to Monet.
    @discardableResult
    func handoff(profile: String, messageID: String, text: String, bridge: LAABridgeSession?,
                 appState: AppState? = nil) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let slot = key(profile: profile, messageID: messageID)
        if states[slot] == .sending { return false }
        states[slot] = .sending

        let handoffText: String
        do {
            #if DEBUG
            if let senderForTesting {
                let res = try await senderForTesting(profile, messageID, trimmed)
                handoffText = res.handoffMessage
            } else {
                handoffText = await resolveHandoffText(profile: profile, messageID: messageID,
                                                       trimmed: trimmed, bridge: bridge)
            }
            #else
            handoffText = await resolveHandoffText(profile: profile, messageID: messageID,
                                                   trimmed: trimmed, bridge: bridge)
            #endif
        } catch {
            states[slot] = .failed
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(3))
                if self?.states[slot] == .failed { self?.states[slot] = .idle }
            }
            return false
        }

        if let appState {
            stageIntoAllStaffComposer(handoffText, appState: appState)
        }
        states[slot] = .sent
        Haptics.selection()
        UIAccessibility.post(notification: .announcement, argument: "All Staffの入力欄へ引き継ぎました")
        return true
    }

    private func resolveHandoffText(profile: String, messageID: String, trimmed: String,
                                    bridge: LAABridgeSession?) async -> String {
        if let bridge, bridge.status == .paired {
            let payload: [String: Any] = [
                "fromProfile": profile,
                "text": String(trimmed.prefix(3000)),
                "mentionMonet": true,
                "messageId": messageID,
            ]
            if let body = try? JSONSerialization.data(withJSONObject: payload) {
                let idemKey = LAAAllStaffHandoffEligibility.idempotencyKey(profile: profile, messageID: messageID)
                if let response: LAABridgeResponse<LAAAllStaffHandoffResponse> = try? await bridge.request(
                    method: "POST",
                    path: "/v1/groups/all-staff/handoff",
                    jsonBody: body,
                    idempotencyKey: idemKey,
                    timeout: 15
                ), !response.data.handoffMessage.isEmpty {
                    return response.data.handoffMessage
                }
            }
        }
        return LAAAllStaffHandoffEligibility.formatMessage(fromProfile: profile, text: trimmed)
    }

    private func stageIntoAllStaffComposer(_ message: String, appState: AppState) {
        let store = LAAGroupsStore.shared
        if let dashboardID = appState.activeDashboardID ?? appState.savedDashboardRegistry.dashboards.first?.id {
            store.restore(dashboardID: dashboardID)
            let sessionID = store.group(id: LAAGroup.allStaffID)?.sessionID ?? ComposerDraftKey.newConversationSessionID
            let draftKey = ComposerDraftKey(profile: LAAGroup.monet, sessionID: sessionID, dashboardID: dashboardID)
            var draft = appState.composerDraftStore.draft(for: draftKey)
            draft.text = LAAWorkQuoteRequest.inserting(message, into: draft.text)
            _ = appState.composerDraftStore.save(draft, for: draftKey)
        }
        appState.laaOpenGroup(id: LAAGroup.allStaffID)
    }

    #if DEBUG
    func resetForTesting() {
        states.removeAll()
        senderForTesting = nil
    }
    #endif

    private func key(profile: String, messageID: String) -> String {
        "\(profile)|\(messageID)"
    }
}
#endif
