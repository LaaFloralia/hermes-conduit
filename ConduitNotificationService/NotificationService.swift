import UserNotifications
#if LAA_BUILD && targetEnvironment(macCatalyst)
import os.log
#endif

/// Decrypts end-to-end encrypted Conduit notifications on the iPhone (#431).
///
/// The relay sends encrypted pushes with the generic copy for their type and
/// `mutable-content`, so iOS hands them here first. Every encrypted push is
/// rewritten in the App Language (#1144): a push that verifies gets its real
/// title, profile and body with Show in notifications on Full previews
/// (NotificationCopy), its chat's title and profile over the generic body
/// with Chat names (#1415), and the generic copy for its type otherwise. Anything that doesn't
/// verify, is a replay, or is plaintext for a pairing that has a key shows
/// only the generic copy and loses its routing data, so tapping it routes
/// nowhere. Conduit itself re-verifies the envelope on tap; nothing this
/// extension writes into the notification is trusted on its own.
final class NotificationService: UNNotificationServiceExtension {
    #if LAA_BUILD && targetEnvironment(macCatalyst)
    private static let checkAppGroup: Void = {
        if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: NotificationE2E.appGroup) == nil {
            os_log("Notification App Group container is unavailable",
                   log: OSLog(subsystem: "com.milim.relay", category: "NotificationE2E"), type: .error)
        }
    }()
    #endif

    // didReceive and serviceExtensionTimeWillExpire may run on different
    // threads; the lock makes sure the handler is called exactly once.
    private let lock = NSLock()
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var fallback: UNMutableNotificationContent?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        #if LAA_BUILD && targetEnvironment(macCatalyst)
        _ = Self.checkAppGroup
        #endif
        lock.withLock { self.contentHandler = contentHandler }
        AppLocalization.adopt(appLanguage: NotificationSharedSettings.appLanguage)
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            deliver(request.content)
            return
        }
        let userInfo = content.userInfo
        #if LAA_BUILD
        // Only the dedicated badge-only push may set the count. Ordinary
        // alerts can be delayed and must not restore a stale badge.
        content.badge = nil
        #endif
        let type = (NotificationE2E.routingStub(userInfo)?["type"] as? String)
        // Prepared up front so a timeout can only ever deliver generic text.
        let prepared = Self.generic(content.mutableCopy() as? UNMutableNotificationContent ?? content, type: type)
        lock.withLock { fallback = prepared }

        switch NotificationE2E.evaluate(
            userInfo,
            records: KeychainE2EKeyStore().records(),
            knownGatewayIDs: NotificationSharedSettings.knownGatewayIDs,
            keysProvisioned: NotificationSharedSettings.keysProvisioned
        ) {
        case .legacy:
            #if LAA_BUILD
            let stub = NotificationE2E.routingStub(userInfo)
            decorated(content, sessionID: stub?["session_id"] as? String, profile: stub?["profile"] as? String,
                      profileName: stub?["profile_name"] as? String, answers: false)
            #else
            deliver(content)
            #endif
        case .untrusted(let type):
            deliver(Self.generic(content, type: type))
        case .verified(let verified):
            guard E2ESeenStore.shared.insert(verified.envelope.replayKey, namespace: "delivered") else {
                deliver(Self.generic(content, type: verified.type))
                return
            }
            let generic = NotificationCopy.generic(for: verified.type)
            content.title = generic.title
            content.subtitle = ""
            content.body = generic.body
            if NotificationSharedSettings.showPreviews {
                let preview = NotificationCopy.preview(verified.content)
                if let title = preview.title { content.title = title }
                if let subtitle = preview.subtitle { content.subtitle = subtitle }
                if let body = preview.body { content.body = body }
            } else if NotificationSharedSettings.showChatNames {
                let names = NotificationCopy.chatNames(verified.content)
                if let title = names.title { content.title = title }
                if let subtitle = names.subtitle { content.subtitle = subtitle }
            }
            #if LAA_BUILD
            decorated(content, sessionID: verified.content["session_id"] as? String,
                      profile: verified.content["profile"] as? String,
                      profileName: verified.content["profile_name"] as? String, answers: true)
            #else
            deliver(content)
            #endif
        }
    }

    #if LAA_BUILD
    /// An LAA Bridge notification gets quiet delivery from its session id
    /// (LAANotificationMeta), and its answer buttons only when that id came
    /// sealed and verified; every other notification is delivered as it is.
    /// Either way it carries the speaking employee's mascot when there is
    /// one (LAANotificationStaffArt); an untrusted push never reaches here.
    private func decorated(_ content: UNMutableNotificationContent, sessionID: String?, profile: String?,
                           profileName: String? = nil, answers: Bool) {
        let meta = LAANotificationMeta.parse(sessionID)
        LAANotificationStaffArt.decorate(content, kind: meta?.kind, profile: profile, staffHint: meta?.staff, profileName: profileName)
        LAAMonetReportLedger.note(kind: meta?.kind)
        LAANotificationActions.decorate(content, sessionID: sessionID, answers: answers) { [weak self] in self?.deliver(content) }
    }
    #endif

    override func serviceExtensionTimeWillExpire() {
        if let fallback = lock.withLock({ fallback }) { deliver(fallback) }
    }

    private func deliver(_ content: UNNotificationContent) {
        let handler: ((UNNotificationContent) -> Void)? = lock.withLock {
            defer { contentHandler = nil }
            return contentHandler
        }
        handler?(Self.brandedRedactedApproval(content))
    }

    /// The notifier on the Mac writes this explanation in place of a redacted
    /// approval's real text (its `REDACTED_APPROVAL_TEXT`) and names the app
    /// in it. Only that exact sentence is rewritten, never a chat's words.
    private static func brandedRedactedApproval(_ content: UNNotificationContent) -> UNNotificationContent {
        let branded = NotificationCopy.redactedApprovalBody(content.body)
        guard branded != content.body,
              let copy = content.mutableCopy() as? UNMutableNotificationContent
        else { return content }
        copy.body = branded
        return copy
    }

    /// Generic copy, and no routing data or envelope left to act on.
    private static func generic(_ content: UNMutableNotificationContent, type: String?) -> UNMutableNotificationContent {
        let copy = NotificationCopy.generic(for: type)
        content.title = copy.title
        content.subtitle = ""
        content.body = copy.body
        content.userInfo = [:]
        // A call's Talk button would have nothing to open.
        content.categoryIdentifier = ""
        return content
    }
}
