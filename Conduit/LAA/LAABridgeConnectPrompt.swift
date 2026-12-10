#if LAA_BUILD
import SwiftUI

/// What a tab shows while LAA Bridge is not usable, by the session's status.
/// One rule for every tab (DESIGN「未接続はWork共通の接続案内」): a revoked or
/// unauthorized device is told its link is no longer valid, an unreadable
/// Keychain item offers a re-read instead of a pairing it does not need, and
/// the pairing button carries one label, `Connect to Mac`.
struct LAABridgeConnectPromptContent: Equatable {
    enum Action: Equatable { case pair, retryCredentials }

    let message: String
    let action: Action
    let buttonTitle: String

    static let connectTitle = "Connect to Mac"
    static let retryTitle = "もう一度読み込む"
    static let unauthorizedMessage = "この端末の接続を確認できません。もう一度接続してください。"

    /// `permissionMessage`: the tab's own text for a paired device that lacks
    /// the tab's scope (Astrantia's Studio permission). It applies only while
    /// the device is paired; any other status describes the link itself.
    static func make(status: LAABridgeSession.Status, permissionMessage: String? = nil) -> Self {
        switch status {
        case .keychainError:
            return .init(message: LAABridgeError.keychain.japaneseText, action: .retryCredentials, buttonTitle: retryTitle)
        case .revoked:
            return .init(message: LAABridgeError.revoked.japaneseText, action: .pair, buttonTitle: connectTitle)
        case .unauthorized:
            return .init(message: unauthorizedMessage, action: .pair, buttonTitle: connectTitle)
        case .paired:
            return .init(message: permissionMessage ?? LAACopy.bridgeNotPairedBody, action: .pair, buttonTitle: connectTitle)
        case .unpaired:
            return .init(message: LAACopy.bridgeNotPairedBody, action: .pair, buttonTitle: connectTitle)
        }
    }
}

/// The leading-aligned connection notice of Doc, Drive and Astrantia.
struct LAABridgeConnectPrompt: View {
    @EnvironmentObject private var bridge: LAABridgeSession
    var permissionMessage: String? = nil
    /// Accessibility identifier of the button; existing UI tests key on it.
    let identifier: String
    let pair: () -> Void

    var body: some View {
        let content = LAABridgeConnectPromptContent.make(status: bridge.status, permissionMessage: permissionMessage)
        VStack(alignment: .leading, spacing: LAASpacing.x3) {
            Text(verbatim: content.message)
                .laaTextStyle(.body)
                .foregroundStyle(LAAColor.text)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                switch content.action {
                case .pair: pair()
                case .retryCredentials: bridge.retryReadingCredentialsIfNeeded()
                }
            } label: {
                Text(verbatim: content.buttonTitle)
            }
            .laaButton(.primary)
            .accessibilityIdentifier(content.action == .pair ? identifier : "laa.bridge.retryCredentials")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.bridge.connectPrompt")
    }
}
#endif
