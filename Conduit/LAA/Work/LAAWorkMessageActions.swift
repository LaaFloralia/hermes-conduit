#if LAA_BUILD
import LAAKit
import SwiftUI
import UIKit

/// A message put into the follow-up field as a Markdown quote. The token makes
/// quoting the same message twice a second request.
struct LAAWorkQuoteRequest: Equatable {
    let text: String
    let token: Int

    /// The quoted lines, each behind "> ", cut at a readable length so a long
    /// reply does not fill the field; then an empty line for the owner's words.
    static func markdown(_ source: String, limit: Int = 400) -> String {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let cut = trimmed.count > limit ? String(trimmed.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…" : trimmed
        return cut.components(separatedBy: .newlines).map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n") + "\n\n"
    }

    /// Where the quote goes: at the end of what is already typed, after a
    /// blank line, so a draft in progress is never overwritten.
    static func inserting(_ quote: String, into draft: String) -> String {
        guard !quote.isEmpty else { return draft }
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return quote }
        return draft.hasSuffix("\n\n") ? draft + quote : draft.trimmingCharacters(in: .newlines) + "\n\n" + quote
    }
}

/// The owner's good marks on Work replies. The Bridge has no feedback route, so
/// the mark stays on this device: it is the owner's own bookmark, and nothing
/// is sent to the model.
enum LAAWorkLikes {
    static let storageKey = "laa.work.likes.v1"
    /// Old marks fall off past this many, oldest first.
    static let capacity = 500

    static func key(session: String, message: String) -> String { session + "/" + message }

    static func decode(_ raw: String) -> [String] {
        raw.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    static func toggled(_ raw: String, key: String) -> String {
        var keys = decode(raw)
        if let index = keys.firstIndex(of: key) { keys.remove(at: index) } else { keys.append(key) }
        if keys.count > capacity { keys.removeFirst(keys.count - capacity) }
        return keys.joined(separator: "\n")
    }
}

/// The actions under a message, on the same line as its time, in the
/// transcript's secondary ink with no plate behind them: the bubble stays the
/// thing to read (owner, 2026-11-11: the actions were only in the long press,
/// or missing). Chat, rooms and Work draw the same bar, and it is the only
/// place for them: a hold on the text selects it, as in Safari, so there is no
/// long-press menu, and 返信 and the reactions the menu had are here (owner,
/// 2026-11-16 07:00). In order: コピー, 返信 (Chat, rooms) or 引用 (Work),
/// リアクション, グッド, 読み上げ. All Staff's staff replies pass no good and
/// no read aloud: 👍 is in the stamp palette there, and the owner can put
/// several stamps on one reply (owner, 2026-12-04).
struct LAAMessageActionBar: View {
    let text: String
    /// Puts the message into the composer as a quote; nil hides 引用.
    let onQuote: (() -> Void)?
    /// Answers this message: the composer shows it as the reply's
    /// reference. Nil hides 返信.
    var onReply: (() -> Void)? = nil
    /// Adds a reaction; nil hides リアクション.
    var onReact: ((String) -> Void)? = nil
    /// The good mark: whether it is on, and how to flip it. Nil hides it.
    var liked: Bool? = nil
    var onLike: (() -> Void)? = nil
    /// Reads the message aloud, or stops it; nil hides 読み上げ.
    var onRead: (() -> Void)? = nil
    /// Forwards a 1:1 specialist reply into All Staff with @Monet; nil hides it.
    var handoffState: LAAHandoffButtonState? = nil
    var onHandoff: (() -> Void)? = nil
    /// The owner's stamps on this message, highlighted in the palette.
    var selectedStamps: [String] = []
    /// The palette toggles stamps and stays open, so several can be put on
    /// one message; otherwise a pick closes it (one reaction, Tapback).
    var multiStamp = false
    /// 44 pt touch areas for the bar's buttons (All Staff's three-button bar).
    var wideTargets = false
    var identifierPrefix = "chat.message"
    @State private var copied = false
    @State private var picking = false
    @State private var addingStamp = false
    @State private var stamp = ""
    @Environment(\.laaBubble) private var bubble
    @Environment(\.laaInsideChatPlate) private var insidePlate

    private var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var glass: Bool { bubble == .glass && !insidePlate }

    static func hasVisibleActions(hasText: Bool, onQuote: (() -> Void)?, onReply: (() -> Void)?,
                                  onReact: ((String) -> Void)?, liked: Bool?, onLike: (() -> Void)?,
                                  onRead: (() -> Void)?, onHandoff: (() -> Void)?) -> Bool {
        hasText || onReact != nil || (liked != nil && onLike != nil)
    }

    private var hasVisibleActions: Bool {
        Self.hasVisibleActions(hasText: hasText, onQuote: onQuote, onReply: onReply, onReact: onReact,
                               liked: liked, onLike: onLike, onRead: onRead, onHandoff: onHandoff)
    }

    @ViewBuilder
    var body: some View {
        if hasVisibleActions {
            if glass {
                HStack(spacing: 0) {
                    actions
                }
                .laaChatControlGlass(.metadata)
                .sensoryFeedback(.success, trigger: copied) { _, now in now }
            } else {
                HStack(spacing: 2) {
                    actions
                }
                .sensoryFeedback(.success, trigger: copied) { _, now in now }
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        if hasText {
            action(copied ? "checkmark" : "doc.on.doc", label: copied ? "Copied" : "Copy",
                   id: "copy", tint: copied ? LAAColor.link : LAAColor.secondaryText) { copy() }
            if let onReply {
                action("arrowshape.turn.up.left", label: "Reply", id: "reply", tint: LAAColor.secondaryText, perform: onReply)
            }
            if let onQuote {
                action("text.quote", label: "引用", id: "quote", tint: LAAColor.secondaryText, perform: onQuote)
            }
        }
        if let liked, let onLike {
            likeButton(liked: liked, onLike: onLike, onReact: onReact)
        } else if let onReact {
            action("hand.thumbsup", label: "リアクション", id: "react", tint: LAAColor.secondaryText) { picking = true }
                .popover(isPresented: $picking, arrowEdge: .bottom) {
                    reactionPopover(onReact)
                }
                .alert(String("スタンプを追加"), isPresented: $addingStamp) {
                    addStampAlert(onReact)
                }
        }
        if hasText, let onRead {
            action("speaker.wave.2", label: "読み上げ", id: "read", tint: LAAColor.secondaryText, perform: onRead)
        }
        if hasText, let onHandoff {
            handoffButton(state: handoffState ?? .idle, perform: onHandoff)
        }
    }

    @ViewBuilder
    private func handoffButton(state: LAAHandoffButtonState, perform: @escaping () -> Void) -> some View {
        switch state {
        case .sending:
            ProgressView()
                .controlSize(.mini)
                .frame(width: glass ? LAAMessageActionMetrics.hit : 28,
                       height: glass ? LAAMessageActionMetrics.hit : 30)
                .accessibilityLabel(Text(verbatim: "All Staffへ引き継ぎ中"))
                .accessibilityIdentifier(identifierPrefix + ".handoff")
        case .sent:
            action("checkmark", label: "All Staffへ引き継ぎ済み", id: "handoff", tint: LAAColor.link, perform: perform)
        case .failed:
            action("exclamationmark.circle", label: "All Staffへ再送信", id: "handoff", tint: LAAColor.attention, perform: perform)
        case .idle:
            action("arrowshape.turn.up.right", label: "All Staffへ引き継ぐ", id: "handoff", tint: LAAColor.secondaryText, perform: perform)
        }
    }

    /// Unified Like button (owner, 2026-12-05): short tap toggles 👍; long-press
    /// (and VoiceOver custom action) opens the reaction palette for other stamps.
    @ViewBuilder
    private func likeButton(liked: Bool, onLike: @escaping () -> Void, onReact: ((String) -> Void)?) -> some View {
        let hasOtherReaction = selectedStamps.contains { $0 != LAAStampSet.good }
        let symbol = liked ? "hand.thumbsup.fill" : "hand.thumbsup"
        let tint = (liked || hasOtherReaction) ? LAAColor.link : LAAColor.secondaryText
        let glyph = LAAIconSize.inline * LAAType.platformScale
        let pitch: CGFloat = min(30, LAASpacing.minimumTouchTarget)
        let vPad = max(0, (LAASpacing.minimumTouchTarget - pitch) / 2)
        let base = Image(systemName: symbol)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .fontWeight(.regular)
            .frame(width: glyph, height: glyph)
            .foregroundStyle(tint)
            .contentTransition(.symbolEffect(.replace))
            .scaleEffect(liked ? 1.06 : 1)
            .frame(width: glass ? LAAMessageActionMetrics.hit : LAASpacing.minimumTouchTarget,
                   height: glass ? LAAMessageActionMetrics.hit : pitch)
            // Compact visual pitch (~30pt) with full 44pt vertical touch cushion.
            .padding(.vertical, glass ? 0 : vPad)
            .contentShape(Rectangle())
            .padding(.vertical, glass ? 0 : -vPad)
            .sensoryFeedback(.selection, trigger: liked)
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(Text(verbatim: "グッド"))
            .accessibilityValue(Text(verbatim: liked ? "On" : "Off"))
            .accessibilityAddTraits(liked ? .isSelected : [])
            .accessibilityHint(Text(verbatim: onReact != nil ? "長押しで他のリアクションを表示" : ""))
            .accessibilityIdentifier(identifierPrefix + ".like")
            .help(Text(verbatim: onReact != nil ? "グッド（長押しで他のリアクション）" : "グッド"))
            .onTapGesture {
                withAnimation(LAAGlassMotion.event(.tactilePress)) { onLike() }
            }

        if let onReact {
            base
                .onLongPressGesture(minimumDuration: 0.35) {
                    Haptics.selection()
                    picking = true
                }
                .accessibilityAction(named: Text(verbatim: "他のリアクション")) {
                    picking = true
                }
                .popover(isPresented: $picking, arrowEdge: .bottom) {
                    reactionPopover(onReact)
                }
                .alert(String("スタンプを追加"), isPresented: $addingStamp) {
                    addStampAlert(onReact)
                }
        } else {
            base
        }
    }

    @ViewBuilder
    private func reactionPopover(_ onReact: @escaping (String) -> Void) -> some View {
        Group {
            if multiStamp {
                LAAStampPalette(selected: selectedStamps, identifierPrefix: identifierPrefix,
                                onToggle: onReact,
                                onAdd: { picking = false; addingStamp = true })
            } else {
                reactionStrip(onReact)
            }
        }
        .presentationCompactAdaptation(.popover)
    }

    @ViewBuilder
    private func addStampAlert(_ onReact: @escaping (String) -> Void) -> some View {
        TextField(String("絵文字"), text: $stamp)
            .laaInputTextFont()
        Button(String("Add")) {
            let emoji = stamp.trimmingCharacters(in: .whitespacesAndNewlines)
            if !emoji.isEmpty { onReact(String(emoji.prefix(1))) }
            stamp = ""
        }
        Button(String("Cancel"), role: .cancel) { stamp = "" }
    }

    /// The six reactions and ＋ for any other emoji, as the long-press strip
    /// had them.
    private func reactionStrip(_ react: @escaping (String) -> Void) -> some View {
        HStack(spacing: 1) {
            ForEach(LAAChatVisibility.reactions, id: \.self) { emoji in
                Button { picking = false; react(emoji) } label: {
                    Text(verbatim: emoji).font(.system(size: 24)).laaControlHitTarget()
                }
                .accessibilityLabel(Text(verbatim: emoji))
                .accessibilityIdentifier(identifierPrefix + ".reaction." + emoji)
            }
            Button { picking = false; addingStamp = true } label: {
                LAAIconImage(.new, size: LAAIconSize.row * LAAType.platformScale)
                    .foregroundStyle(LAAColor.text)
                    .laaControlHitTarget()
            }
            .accessibilityLabel(Text(verbatim: "スタンプを追加"))
            .accessibilityIdentifier(identifierPrefix + ".reaction.add")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
    }

    private func copy() {
        UIPasteboard.general.string = text
        withAnimation(LAAGlassMotion.event(.tactilePress)) { copied = true }
        UIAccessibility.post(notification: .announcement, argument: "Copied")
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.4))
            withAnimation(LAAGlassMotion.event(.tactilePress)) { copied = false }
        }
    }

    @ViewBuilder
    private func action(_ symbol: String, label: String, id: String, tint: Color,
                        perform: @escaping () -> Void) -> some View {
        let pitch: CGFloat = min(30, LAASpacing.minimumTouchTarget)
        let vPad = max(0, (LAASpacing.minimumTouchTarget - pitch) / 2)
        let button = Button(action: perform) {
            Image(systemName: symbol)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .fontWeight(.regular)
                .frame(width: LAAIconSize.inline * LAAType.platformScale,
                       height: LAAIconSize.inline * LAAType.platformScale)
                .foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: glass ? LAAMessageActionMetrics.hit : LAASpacing.minimumTouchTarget,
                       height: glass ? LAAMessageActionMetrics.hit : pitch)
                // Compact visual pitch (~30pt) with full 44pt vertical touch cushion.
                .padding(.vertical, glass ? 0 : vPad)
                .contentShape(Rectangle())
                .padding(.vertical, glass ? 0 : -vPad)
        }
        if glass {
            button.buttonStyle(LAATactilePressButtonStyle())
                .accessibilityLabel(Text(verbatim: label))
                .accessibilityIdentifier(identifierPrefix + "." + id)
                .help(Text(verbatim: label))
        } else {
            button.buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: label))
                .accessibilityIdentifier(identifierPrefix + "." + id)
                .help(Text(verbatim: label))
        }
    }
}

/// The stamp palette: 👍 and the quick five, ＋ for any emoji, then more
/// stamps, in 44 pt cells. Each cell toggles its stamp and the palette stays
/// open; the owner's stamps are drawn selected (the selection fill and a 1 pt
/// accent edge, the selection radius).
struct LAAStampPalette: View {
    let selected: [String]
    var identifierPrefix = "chat.message"
    let onToggle: (String) -> Void
    let onAdd: () -> Void

    var body: some View {
        let columns = LAAStampSet.quick.count + 1
        let rows = [LAAStampSet.quick] + stride(from: 0, to: LAAStampSet.more.count, by: columns).map {
            Array(LAAStampSet.more[$0..<min($0 + columns, LAAStampSet.more.count)])
        }
        VStack(alignment: .leading, spacing: 2) {
            ForEach(rows.indices, id: \.self) { index in
                HStack(spacing: 2) {
                    ForEach(rows[index], id: \.self) { emoji in cell(emoji) }
                    if index == 0 {
                        Button(action: onAdd) {
                            LAAIconImage(.new, size: LAAIconSize.row * LAAType.platformScale)
                                .foregroundStyle(LAAColor.text)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel(Text(verbatim: "スタンプを追加"))
                        .accessibilityIdentifier(identifierPrefix + ".reaction.add")
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .padding(6)
    }

    private func cell(_ emoji: String) -> some View {
        let on = selected.contains(emoji)
        return Button { onToggle(emoji) } label: {
            Text(verbatim: emoji).font(.system(size: 24))
                .frame(width: 44, height: 44)
                .background {
                    if on {
                        RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
                            .fill(LAAColor.selectionFill)
                            .overlay {
                                RoundedRectangle(cornerRadius: LAARadius.selection, style: .continuous)
                                    .strokeBorder(LAAColor.link, lineWidth: 1)
                            }
                    }
                }
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: on ? "スタンプ \(emoji) を外す" : "スタンプ \(emoji)"))
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier(identifierPrefix + ".reaction." + emoji)
        .sensoryFeedback(.selection, trigger: on)
    }
}

/// Work's bar: the good mark is kept on this device.
struct LAAWorkMessageActions: View {
    let text: String
    let sessionID: String
    let messageID: String
    let isOwner: Bool
    let onQuote: ((String) -> Void)?
    @AppStorage(LAAWorkLikes.storageKey) private var likes = ""

    private var likeKey: String { LAAWorkLikes.key(session: sessionID, message: messageID) }

    var body: some View {
        LAAMessageActionBar(text: text, onQuote: onQuote.map { quote in { quote(text) } },
                            liked: isOwner ? nil : LAAWorkLikes.decode(likes).contains(likeKey),
                            onLike: isOwner ? nil : { likes = LAAWorkLikes.toggled(likes, key: likeKey) },
                            identifierPrefix: "work.message")
    }
}

#endif
