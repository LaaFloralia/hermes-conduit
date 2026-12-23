#if LAA_BUILD
import LAAKit
import SwiftUI

// Hortensia's owner-facing LAA copy follows the fixed Japanese group UI.
private enum StockCopy {
    static let clear = "すべて削除"
    static let confirmClear = "送信待ちストックをすべて削除しますか？"
    static let resume = "再開"
    static let expand = "ストック一覧を開く"
    static let collapse = "ストック一覧を閉じる"
    static let sending = "送信中…"
    static let promote = "今すぐ送信"
    static let edit = "編集"
    static let restore = "入力欄に戻す"
    static let delete = "削除"
    static let editTitle = "送信待ちストックを編集"
    static let addressee = "宛先"
    static let message = "本文"
    static let cancel = "キャンセル"
    static let close = "閉じる"
    static let save = "保存"
    static let conflictBanner = "他の端末で更新されました。内容を確認してからもう一度保存してください。"
    static let conflictServerLabel = "現在のサーバー内容"
    static let conflictAdoptServer = "最新の内容を反映"
    static let alreadyGone = "この項目はすでに送信または削除されました。"
    static let picturesOnly = "（画像のみ）"
    static func picturesNote(_ count: Int) -> String {
        "画像\(count)枚つき：宛先はMonetのみ。入力欄には戻せません（不要なら削除）。"
    }
}

struct LAAGroupStockButton: View {
    let groupID: String
    /// Nil while the composer can't add at all (offline, a send in flight).
    let check: LAAGroupStockComposerCheck?
    let onStock: () -> Void
    let onBlocked: (String) -> Void
    @ObservedObject private var stock = LAAGroupStockStore.shared

    /// The button's single job, whatever the queue holds: add the draft, or
    /// say why it can't. It never opens or closes the tray (owner, 2026-12-04).
    enum Action: Equatable {
        case add
        case explain(String)
        case none
    }

    static func action(for check: LAAGroupStockComposerCheck?) -> Action {
        switch check {
        case .ready?: .add
        case .blocked(let reason)?: .explain(reason)
        case .empty?, nil: .none
        }
    }

    var body: some View {
        let items = stock.items(for: groupID)
        let count = items.count
        let showsDot = LAAAllStaffComposerBadges.stockDot(items: items)
        let action = Self.action(for: check)
        let canStock = action == .add
        let discussionActive = stock.isDiscussionActive(for: groupID)
        let ink = canStock && discussionActive ? LAAColor.link
            : (action == .none ? LAAColor.secondaryText : LAAColor.text)
        let holding = stock.hold(for: groupID) != nil
        let label = "送信待ちストックに追加"
        let hint: String = {
            switch action {
            case .add:
                return holding ? "再開するまで自動送信されません。"
                    : (discussionActive ? "整理完了後に自動送信します。" : "本文と画像を送信待ちに追加します。")
            case .explain(let reason): return reason
            case .none: return "本文または画像を入力すると追加できます。"
            }
        }()
        Button {
            switch action {
            case .add: onStock()
            case .explain(let reason): onBlocked(reason)
            case .none: break
            }
        } label: {
            LAAChromeIconSurface(systemName: "tray.and.arrow.down", tint: ink, interactive: action != .none,
                                 badgeCount: showsDot ? 1 : 0,
                                 badgeIdentifier: "composer.group.stock.badge", badgeDot: true,
                                 probeIdentifier: "composer.group.stock")
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .disabled(action == .none)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(Text(verbatim: "\(count)件"))
        .accessibilityHint(Text(verbatim: hint))
        .accessibilityIdentifier("composer.group.stock")
        .macTooltip(label)
    }
}

struct LAAGroupStockTray: View {
    let group: LAAGroup
    let client: HermesClient?
    let dashboardID: UUID?
    let draftKey: ComposerDraftKey
    let draftStore: ComposerDraftStore
    @Binding var isExpanded: Bool
    let canRestore: Bool
    let onBeforeRestoreCommit: () -> Void
    let onRestoredDraft: (ComposerDraft, ComposerDraftKey, String) -> Void
    @ObservedObject private var stock = LAAGroupStockStore.shared
    @Environment(\.displayScale) private var displayScale
    @State private var isWorking = false
    @State private var editing: LAAStockEditSelection?
    @State private var confirmsClear = false
    @State private var errorMessage: String?

    var body: some View {
        trayContent.sheet(item: $editing) { selection in
            LAAGroupStockEditSheet(group: group, selection: selection, isWorking: isWorking,
                                   canRestore: canRestore && selection.item.imageCount == 0, error: errorMessage,
                                   onSave: { text, addressee, baseRev in
                                       await save(selection, text: text, addressee: addressee, baseRev: baseRev)
                                   },
                                   onRestore: { restore(selection.item) }, onDelete: { remove(selection.item) })
        }
    }

    @ViewBuilder
    private var trayContent: some View {
        if let snapshot = stock.snapshots[group.id], !snapshot.items.isEmpty {
            let queuedCount = snapshot.items.filter { $0.state == .queued }.count
            let canAct = client?.laaHasGroupStock == true && client?.isConnected == true && !isWorking
            VStack(spacing: 0) {
                LAAStockTrayHeader(count: snapshot.items.count, activity: snapshot.activity, hold: snapshot.hold,
                                   retry: snapshot.retry, isExpanded: $isExpanded, showsClear: queuedCount >= 2,
                                   canClear: canAct && queuedCount == snapshot.items.count,
                                   canResume: canAct, onResume: resume, onClear: { confirmsClear = true })
                if let error = errorMessage ?? stock.lastError[group.id] {
                    Text(verbatim: error)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, LAASpacing.x3)
                        .padding(.bottom, LAASpacing.x1)
                }
                if isExpanded {
                    rule
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(snapshot.items.enumerated()), id: \.element.id) { index, item in
                                if index != 0 { rule }
                                LAAStockTrayRow(item: item, index: index + 1, canAct: canAct,
                                                canRestore: canRestore && item.imageCount == 0,
                                                onEdit: { edit(item, rev: snapshot.rev) }, onPromote: { promote(item) },
                                                onRestore: { restore(item) }, onDelete: { remove(item) })
                            }
                        }
                    }
                    #if targetEnvironment(macCatalyst)
                    .frame(maxHeight: min(CGFloat(snapshot.items.count) * 48, 156))
                    #else
                    .frame(maxHeight: min(CGFloat(snapshot.items.count) * 52, 156))
                    #endif
                }
            }
            .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("laa.group.stock.tray")
            .confirmationDialog(StockCopy.confirmClear, isPresented: $confirmsClear, titleVisibility: .visible) {
                Button(StockCopy.clear, role: .destructive) {
                    perform { client in try await stock.remove(groupID: group.id, all: true, using: client) }
                }
                Button(StockCopy.cancel, role: .cancel) {}
            }
        }
    }

    private var rule: some View { LAAColor.separator.frame(height: 1 / displayScale).accessibilityHidden(true) }

    private func edit(_ item: LAAGroupStockItem, rev: Int) {
        errorMessage = nil
        editing = LAAStockEditSelection(item: item, rev: rev)
    }

    private func save(_ selection: LAAStockEditSelection, text: String, addressee: String,
                      baseRev: Int) async -> LAAGroupStockEditSaveResult {
        guard let client, client.laaHasGroupStock, client.isConnected, !isWorking else {
            return .failed("ストックを使えません。接続を確認してください。")
        }
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        let result = await stock.saveEdit(groupID: group.id, id: selection.item.id, text: text,
                                          addressee: addressee, baseRev: baseRev, using: client)
        switch result {
        case .saved:
            editing = nil
        case .conflict:
            Haptics.error()
        case .failed(let message):
            errorMessage = message
            Haptics.error()
        }
        return result
    }

    private func resume() {
        perform { client in try await stock.resume(groupID: group.id, using: client) }
    }

    private func promote(_ item: LAAGroupStockItem) {
        Haptics.medium()
        perform { client in try await stock.promote(groupID: group.id, id: item.id, immediate: true, using: client) }
    }

    private func remove(_ item: LAAGroupStockItem) {
        Haptics.light()
        perform { client in
            try await stock.remove(groupID: group.id, ids: [item.id], using: client)
            editing = nil
        }
    }

    private func restore(_ item: LAAGroupStockItem) {
        guard canRestore, let dashboardID else { return }
        perform { client in
            guard let queued = stock.items(for: group.id).first(where: { $0.id == item.id && $0.state == .queued }) else {
                throw RpcError(code: 4090, message: "Item is no longer queued")
            }
            let outcome = try await stock.restoreToComposer(groupID: group.id, item: queued,
                                                            dashboardID: dashboardID, draftKey: draftKey,
                                                            draftStore: draftStore, using: client,
                                                            beforeCommit: onBeforeRestoreCommit) { confirmed, restored, committedKey in
                onRestoredDraft(restored, committedKey, confirmed.laaAddressee)
            }
            editing = nil
            if outcome == .alreadyGone {
                errorMessage = StockCopy.alreadyGone
            }
        }
    }

    private func perform(_ operation: @escaping @MainActor (HermesClient) async throws -> Void) {
        guard let client, client.laaHasGroupStock, client.isConnected, !isWorking else { return }
        isWorking = true
        errorMessage = nil
        Task { @MainActor in
            defer { isWorking = false }
            do { try await operation(client) }
            catch {
                errorMessage = LAAGroupStockStore.message(for: error)
                Haptics.error()
            }
        }
    }
}

private struct LAAStockTrayHeader: View {
    let count: Int
    let activity: LAAGroupStockActivity
    let hold: LAAGroupStockHold?
    let retry: LAAGroupStockRetry?
    @Binding var isExpanded: Bool
    let showsClear: Bool
    let canClear: Bool
    let canResume: Bool
    let onResume: () -> Void
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: LAASpacing.x2) {
            if hold != nil || activity.state != .idle {
                Circle().fill(hold == nil ? LAAColor.link : LAAColor.attention)
                    .frame(width: LAASpacing.x1, height: LAASpacing.x1)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: LAASpacing.x1) {
                Text(verbatim: hold == nil ? "送信待ちストック・\(count)件" : "一時停止中・\(count)件")
                    .laaTextStyle(.secondary).fontWeight(.semibold)
                    .foregroundStyle(hold == nil ? LAAColor.text : LAAColor.attention)
                if let subtitle {
                    Text(verbatim: subtitle).laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                }
            }
            .accessibilityElement(children: .combine)
            .layoutPriority(1)
            Spacer(minLength: 0)
            if hold != nil {
                Button(action: onResume) {
                    Text(verbatim: StockCopy.resume).laaTextStyle(.secondary).foregroundStyle(LAAColor.link)
                        .fixedSize().frame(minHeight: LAAGlassActionButton.touch).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canResume)
                .accessibilityIdentifier("laa.group.stock.resume")
            }
            if showsClear {
                Button(action: onClear) {
                    Text(verbatim: StockCopy.clear).laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                        .fixedSize().frame(minHeight: LAAGlassActionButton.touch).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canClear)
                .accessibilityIdentifier("laa.group.stock.clearAll")
            }
            Button { isExpanded.toggle() } label: {
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: LAAType.iconButton.icon * LAAType.platformScale))
                    .foregroundStyle(LAAColor.link)
                    .frame(width: LAAGlassActionButton.touch, height: LAAGlassActionButton.touch)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: isExpanded ? StockCopy.collapse : StockCopy.expand))
        }
        .padding(.leading, LAASpacing.x3)
        .padding(.trailing, LAASpacing.x1)
        .padding(.vertical, LAASpacing.x1)
    }

    private var subtitle: String? {
        LAAGroupStockStatus.subtitle(hold: hold, retry: retry, activity: activity)
    }
}

private struct LAAStockTrayRow: View {
    let item: LAAGroupStockItem
    let index: Int
    let canAct: Bool
    let canRestore: Bool
    let onEdit: () -> Void
    let onPromote: () -> Void
    let onRestore: () -> Void
    let onDelete: () -> Void
    @State private var swipe: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var enabled: Bool { canAct && item.state == .queued }

    var body: some View {
        ZStack {
            if swipe != 0 {
                Image(systemName: swipe > 0 ? "arrow.up" : "trash")
                    .font(.system(size: LAAType.iconButton.icon * LAAType.platformScale))
                    .foregroundStyle(swipe > 0 ? LAAColor.link : LAAColor.end)
                    .padding(.horizontal, LAASpacing.x4)
                    .frame(maxWidth: .infinity, alignment: swipe > 0 ? .leading : .trailing)
                    .accessibilityHidden(true)
            }
            HStack(spacing: LAASpacing.x2) {
                Button(action: onEdit) { rowLabel }
                    .buttonStyle(.plain)
                    .disabled(!enabled)
                    .simultaneousGesture(drag)
                    .accessibilityIdentifier("laa.group.stock.row.\(index)")
                if item.state == .dispatching {
                    ProgressView().controlSize(.small).accessibilityLabel(Text(verbatim: StockCopy.sending))
                    Text(verbatim: StockCopy.sending).laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                        .accessibilityHidden(true)
                } else {
                    Button(action: onPromote) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: LAAType.iconButton.icon * LAAType.platformScale))
                            .foregroundStyle(enabled ? LAAColor.link : LAAColor.secondaryText)
                            .frame(width: 32 * LAAType.platformScale, height: 32 * LAAType.platformScale)
                            .frame(minWidth: LAAGlassActionButton.touch, minHeight: LAAGlassActionButton.touch)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!enabled)
                    .accessibilityLabel(Text(verbatim: StockCopy.promote))
                    .accessibilityIdentifier("laa.group.stock.promote.\(index)")
                    .macTooltip(StockCopy.promote)
                }
            }
            .padding(.leading, LAASpacing.x3)
            .padding(.trailing, LAASpacing.x1)
            .background(LAAColor.surface)
            .offset(x: swipe)
        }
        .clipped()
        .laaSwipeNavigationExcluded()
        .contextMenu {
            Button(StockCopy.promote, systemImage: "arrow.up", action: onPromote).disabled(!enabled)
            Button(StockCopy.edit, systemImage: "pencil", action: onEdit).disabled(!enabled)
            Button(StockCopy.restore, systemImage: "text.cursor", action: onRestore).disabled(!enabled || !canRestore)
            Button(role: .destructive, action: onDelete) { Label(StockCopy.delete, systemImage: "trash") }.disabled(!enabled)
        }
    }

    private var rowLabel: some View {
        HStack(spacing: LAASpacing.x2) {
            Text(verbatim: index.formatted()).laaTextStyle(.note).monospacedDigit().foregroundStyle(LAAColor.secondaryText)
            Text(verbatim: "@\(LAAStaff(profile: item.laaAddressee)?.name ?? item.laaAddressee)")
                .laaTextStyle(.note).foregroundStyle(LAAColor.link)
                .lineLimit(1)
                .padding(.horizontal, LAASpacing.x1)
                .background(LAAColor.subtleSurface, in: RoundedRectangle(cornerRadius: LAARadius.control))
            Text(verbatim: item.text.isEmpty ? StockCopy.picturesOnly : item.text)
                .laaTextStyle(.secondary).foregroundStyle(item.text.isEmpty ? LAAColor.secondaryText : LAAColor.text)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            if item.imageCount > 0 {
                Label { Text(verbatim: "\(item.imageCount)") } icon: { Image(systemName: "photo") }
                    .labelStyle(.titleAndIcon)
                    .laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                    .accessibilityLabel(Text(verbatim: "画像\(item.imageCount)枚"))
            }
        }
        .padding(.vertical, LAASpacing.x1)
        .frame(minHeight: LAAGlassActionButton.touch)
        .contentShape(Rectangle())
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { value in
                guard enabled, Self.isHorizontal(value.translation) else { return }
                swipe = max(-96, min(96, value.translation.width))
            }
            .onEnded { value in
                if reduceMotion { swipe = 0 }
                else { withAnimation(LAAGlassMotion.spring(.bar, reduceMotion: reduceMotion)) { swipe = 0 } }
                guard enabled, Self.isHorizontal(value.translation) else { return }
                if value.translation.width > 76 { onPromote() }
                else if value.translation.width < -76 { onDelete() }
            }
    }

    private static func isHorizontal(_ offset: CGSize) -> Bool { abs(offset.width) > 1.4 * abs(offset.height) }
}

private struct LAAStockEditSelection: Identifiable {
    let item: LAAGroupStockItem
    let rev: Int
    var id: String { item.id }
}

private struct LAAGroupStockEditSheet: View {
    let group: LAAGroup
    let selection: LAAStockEditSelection
    let isWorking: Bool
    let canRestore: Bool
    let error: String?
    let onSave: @MainActor (String, String, Int) async -> LAAGroupStockEditSaveResult
    let onRestore: () -> Void
    let onDelete: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var addressee: String
    @State private var baseRev: Int
    @State private var conflictItem: LAAGroupStockItem?
    @State private var conflictNotice: String?
    @State private var itemGone = false

    private var hasPictures: Bool { selection.item.imageCount > 0 }

    /// A picture item may keep an empty text; a text-only item may not.
    private var savableText: String? {
        if let clean = LAAGroupStockDraft.outboundText(text) { return clean }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return hasPictures && trimmed.isEmpty ? "" : nil
    }

    init(group: LAAGroup, selection: LAAStockEditSelection, isWorking: Bool, canRestore: Bool, error: String?,
         onSave: @escaping @MainActor (String, String, Int) async -> LAAGroupStockEditSaveResult,
         onRestore: @escaping () -> Void, onDelete: @escaping () -> Void) {
        self.group = group
        self.selection = selection
        self.isWorking = isWorking
        self.canRestore = canRestore
        self.error = error
        self.onSave = onSave
        self.onRestore = onRestore
        self.onDelete = onDelete
        _text = State(initialValue: selection.item.text)
        _addressee = State(initialValue: group.members.contains(selection.item.laaAddressee)
                           ? selection.item.laaAddressee : group.defaultAddressee)
        _baseRev = State(initialValue: selection.rev)
    }

    var body: some View {
        NavigationStack {
            Form {
                if let conflictNotice {
                    Section {
                        Text(verbatim: conflictNotice)
                            .laaTextStyle(.secondary)
                            .foregroundStyle(LAAColor.attention)
                        if let conflictItem {
                            VStack(alignment: .leading, spacing: LAASpacing.x1) {
                                Text(verbatim: StockCopy.conflictServerLabel)
                                    .laaTextStyle(.note)
                                    .foregroundStyle(LAAColor.secondaryText)
                                Text(verbatim: conflictItem.text)
                                    .laaTextStyle(.secondary)
                                    .foregroundStyle(LAAColor.text)
                            }
                            Button(StockCopy.conflictAdoptServer) {
                                text = conflictItem.text
                                if group.members.contains(conflictItem.laaAddressee) {
                                    addressee = conflictItem.laaAddressee
                                }
                                self.conflictItem = nil
                                self.conflictNotice = nil
                            }
                        }
                    }
                }
                Picker(StockCopy.addressee, selection: $addressee) {
                    ForEach(group.memberStaff, id: \.rawValue) { staff in
                        Text(verbatim: staff.name).tag(LAAGroup.profile(staff))
                    }
                }
                .disabled(hasPictures)
                if hasPictures {
                    Text(verbatim: StockCopy.picturesNote(selection.item.imageCount))
                        .laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                }
                TextEditor(text: $text)
                    .laaInputTextFont()
                    .foregroundStyle(LAAColor.text)
                    .frame(minHeight: 132)
                    .accessibilityLabel(Text(verbatim: StockCopy.message))
                if let error {
                    Text(verbatim: error).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                }
                Button(StockCopy.restore, action: onRestore).disabled(!canRestore || itemGone)
                Button(StockCopy.delete, role: .destructive, action: onDelete).disabled(itemGone)
            }
            .disabled(isWorking)
            .navigationTitle(Text(verbatim: StockCopy.editTitle))
            .toolbar {
                LAAChromeToolbarItem(placement: .cancellationAction) {
                    LAACloseButton(label: StockCopy.close) { dismiss() }
                        .accessibilityIdentifier("laa.group.stock.edit.close")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(StockCopy.save) {
                        guard let clean = savableText else { return }
                        let expectedRev = baseRev
                        Task { @MainActor in
                            let outcome = await onSave(clean, addressee, expectedRev)
                            switch outcome {
                            case .saved:
                                break
                            case .conflict(let latestRev, let latestItem):
                                if let latestItem {
                                    conflictItem = latestItem
                                    conflictNotice = StockCopy.conflictBanner
                                    baseRev = latestRev
                                } else {
                                    conflictItem = nil
                                    conflictNotice = StockCopy.alreadyGone
                                    itemGone = true
                                }
                            case .failed:
                                break
                            }
                        }
                    }
                    .disabled(isWorking || itemGone || savableText == nil)
                }
            }
        }
    }
}
#endif
