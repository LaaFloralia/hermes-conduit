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

    var body: some View {
#if LAA_BUILD
        LAATranscriptOwnerTurn(timestamp: message.timestamp) {
            VStack(alignment: .trailing, spacing: 4) {
                UserMessageContent(message: message, gatewayResolver: nil,
                    sizeCategory: sizeCategory, chatTextSize: chatTextSize)
                HStack(spacing: 12) {
                    Text(verbatim: "送信中…").font(.caption)
                    Button("編集") { Haptics.selection(); appState.editPendingComposerSend() }
                        .font(.caption.weight(.semibold)).frame(minHeight: 44)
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
