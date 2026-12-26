//
//  PendingComposerSendBubble.swift
//  Conduit
//
//  A message sent while its chat was on its way, waiting below the chat's
//  rows until it goes (AppState+PendingSend.swift).
//

import SwiftUI

struct PendingComposerSendBubble: View {
    let pending: PendingComposerSend
    @EnvironmentObject var appState: AppState
    @Environment(\.sizeCategory) private var sizeCategory
    @Environment(\.chatTextSize) private var chatTextSize

    static let scrollID = "pending-composer-send"
    private static let timestampFormatter = ISO8601DateFormatter()

    /// What the waiting bubble's status line says, from the connection and
    /// turn state. Pure so the wording is testable without a view.
    enum StatusPresentation: Equatable {
        case disconnected
        case reconnecting
        case sending

        private static let disconnectedLabel = "接続待ち"
        private static let reconnectingLabel = "再接続待ち"
        private static let sendingLabel = "送信中…"

        var label: String {
            switch self {
            case .disconnected: Self.disconnectedLabel
            case .reconnecting: Self.reconnectingLabel
            case .sending: Self.sendingLabel
            }
        }
    }

    static func statusPresentation(
        isConnected: Bool,
        isConnecting: Bool,
        isRecoveringConnection: Bool,
        networkPathUsable: Bool,
        turnState: TurnState
    ) -> StatusPresentation {
        if !isConnected {
            if !networkPathUsable { return .disconnected }
            if isRecoveringConnection || isConnecting { return .reconnecting }
            return .disconnected
        }
        if isConnecting || turnState == .reconnecting { return .reconnecting }
        return .sending
    }

    @MainActor
    static func statusPresentation(for appState: AppState) -> StatusPresentation {
        statusPresentation(
            isConnected: appState.isConnected,
            isConnecting: appState.isConnecting,
            isRecoveringConnection: appState.isRecoveringConnection,
            networkPathUsable: appState.networkPathUsable,
            turnState: appState.turnState
        )
    }

    private var status: StatusPresentation { Self.statusPresentation(for: appState) }

    private var message: ChatMessage {
        ChatMessage(
            id: "pending-\(pending.id.uuidString)",
            role: .user,
            content: pending.outboundText,
            timestamp: Self.timestampFormatter.string(from: pending.queuedAt),
            attachments: pending.attachments.isEmpty ? nil : pending.attachments
        )
    }

    private var accessibilityText: String {
        if !pending.draftText.isEmpty { return pending.draftText }
        if !pending.attachments.isEmpty { return "画像\(pending.attachments.count)枚" }
        return ""
    }

#if LAA_BUILD
    static let editMinimumTapSize = CGSize(width: 44, height: 44)
#endif

    var body: some View {
#if LAA_BUILD
        LAATranscriptOwnerTurn(timestamp: message.timestamp) {
            VStack(alignment: .trailing, spacing: 4) {
                UserMessageContent(message: message, gatewayResolver: nil,
                    sizeCategory: sizeCategory, chatTextSize: chatTextSize)
                HStack(spacing: 4) {
                    Text(verbatim: status.label).font(.caption).accessibilityIdentifier("pending-composer-send.status")
                    Button {
                        Haptics.selection()
                        appState.editPendingComposerSend()
                    } label: {
                        Text(verbatim: "編集")
                            .font(.caption.weight(.semibold))
                            .frame(
                                minWidth: Self.editMinimumTapSize.width,
                                minHeight: Self.editMinimumTapSize.height,
                                alignment: .trailing
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("pending-composer-send.edit")
                }.foregroundStyle(LAAColor.secondaryText).laaPhotoSupportingText()
            }
        }.laaChatColumn(.trailing)
            .id(Self.scrollID).accessibilityIdentifier("pending-composer-send")
#else

        HStack {
            Spacer(minLength: 40)
            VStack(alignment: .trailing, spacing: 4) {
                UserMessageContent(
                    message: message,
                    gatewayResolver: nil,
                    sizeCategory: sizeCategory,
                    chatTextSize: chatTextSize
                )

                HStack(spacing: 10) {
                    Label("Sends when connected", systemImage: "clock")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Edit") {
                        Haptics.selection()
                        appState.editPendingComposerSend()
                    }
                    .font(.caption.weight(.semibold))
                    .accessibilityHint(Text("Puts the message back in the composer to change or delete"))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(accessibilityText))
            .accessibilityHint(Text(pending.replyText ?? ""))
            .accessibilityValue(Text("Sends when connected"))
            .accessibilityAction(named: Text("Edit")) {
                Haptics.selection()
                appState.editPendingComposerSend()
            }
        }
        .id(Self.scrollID)
        .accessibilityIdentifier("pending-composer-send")
#endif
    }
}
