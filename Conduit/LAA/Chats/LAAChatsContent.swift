#if LAA_BUILD
import LAAKit
import SwiftUI
import UIKit

/// The Chat tab (owner, 2026-11-29): the groups on top (All Staff, 定期実行,
/// the owner's own), then one staff list (Monet, the roster staff, the
/// uncensored Monet last).
struct LAAChatsContent: View, Equatable {
    let snapshot: LAAChatsSnapshot
    var settingsAvailable: Bool
    /// The Mac's split list: the highlighted row and the menu bar's requests.
    var selection: LAAChatsListSelection? = nil
    var modalPresented = false
    var listFocusRequest = 0
    var isListActive = true
    var usageState: LAAUsageState? = nil
    var openUsage: ((LAAUsagePresentation) -> Void)? = nil
    var openUnifiedSearch: (() -> Void)? = nil
    var openStaffModels: (() -> Void)? = nil
    var openPerson: (LAAChatsPerson) -> Void
    var callPerson: ((LAAChatsPerson) -> Void)? = nil
    /// Legacy hosted rooms are no longer listed; kept for older callers.
    var openRoom: (GroupRoom) -> Void = { _ in }
    var openGroup: (LAAGroup) -> Void = { _ in }
    var deleteGroup: ((LAAGroup) -> Void)? = nil
    var newChat: () -> Void
    var newGroup: () -> Void
    var openSettings: () -> Void
    var retry: () -> Void
    var searchChanged: () -> Void
    var publishesMacCommands = true
    var autoRecommendEnabled: Bool? = nil
    var autoRecommendSaving = false
    var autoRecommendError: String? = nil
    var changeAutoRecommend: ((Bool) -> Void)? = nil

    @Environment(\.laaDesktop) private var laaDesktop
    @Environment(\.laaBehindSettingsCard) private var behindSettingsCard
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var query = ""
    @State private var showSearch = false
    @State private var keyboardFocusedRow: String?
    @State private var openGroupSwipe: String?
    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.snapshot == rhs.snapshot
            && lhs.settingsAvailable == rhs.settingsAvailable
            && lhs.selection == rhs.selection
            && lhs.modalPresented == rhs.modalPresented
            && lhs.listFocusRequest == rhs.listFocusRequest
            && lhs.isListActive == rhs.isListActive
            && lhs.usageState === rhs.usageState
            && (lhs.openUsage != nil) == (rhs.openUsage != nil)
            && (lhs.openUnifiedSearch != nil) == (rhs.openUnifiedSearch != nil)
            && (lhs.openStaffModels != nil) == (rhs.openStaffModels != nil)
            && (lhs.callPerson != nil) == (rhs.callPerson != nil)
            && (lhs.deleteGroup != nil) == (rhs.deleteGroup != nil)
            && lhs.publishesMacCommands == rhs.publishesMacCommands
            && lhs.autoRecommendEnabled == rhs.autoRecommendEnabled
            && lhs.autoRecommendSaving == rhs.autoRecommendSaving
            && lhs.autoRecommendError == rhs.autoRecommendError
            && (lhs.changeAutoRecommend != nil) == (rhs.changeAutoRecommend != nil)
    }

    private var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var groups: [LAAChatsGroupRow] {
        snapshot.groups.filter { LAAChatsSearch.group($0, matches: query) }
    }
    /// Monet, the roster staff, the uncensored Monet: one list.
    private var staff: [LAAChatsPerson] {
        LAAChatsPlacement.staff(snapshot.people).filter { LAAChatsSearch.person($0, matches: query) }
    }
    private var hasResults: Bool {
        !groups.isEmpty || !staff.isEmpty
    }

    private let columnInset = LAASpacing.horizontal
    private var trailingInset: CGFloat { columnInset + (laaDesktop ? LAASpace.s8 : 0) }

    nonisolated static func macCommands(
        canCreateGroup: Bool,
        modalPresented: Bool,
        create: @escaping () -> Void,
        focusSearch: @escaping () -> Void,
        reload: @escaping () -> Void
    ) -> LAAMacSectionCommands {
        LAAMacSectionCommands(
            newTitle: LAACopy.chatsNewGroup,
            canCreate: canCreateGroup && !modalPresented,
            create: create,
            canSearch: !modalPresented,
            focusSearch: focusSearch,
            canReload: !modalPresented,
            reload: reload
        )
    }

    var body: some View {
        ScrollViewReader { proxy in
            scrollContent
                .onChange(of: keyboardFocusedRow) { _, id in
                    guard let id else { return }
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.15)) {
                        proxy.scrollTo(id)
                    }
                }
        }
    }

    private var scrollContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LAASpace.s32) {
                // Unified tab header row: exact same starting Y as Work, Plan, Doc, Astrantia.
                // Button order (owner, 2026-12-07): Usage -> Search -> + (Search directly left of +).
                VStack(alignment: .leading, spacing: LAASpace.s8) {
                    LAATabHeaderRow(title: LAACopy.chatsTitle, identifier: "laa.chats.heading") {
                        if !behindSettingsCard {
                            HStack(spacing: LAAButtonMetrics.clusterSpacing) {
                                // App host, independent of the selected conversation and its speaker.
                                if let portrait = LAAChatsAvatarCache.image(profile: "laa-\(LAAStaff.monet.rawValue)") {
                                    Image(uiImage: portrait)
                                        .resizable().scaledToFit()
                                        .frame(width: LAAButtonMetrics.chromeSurfaceHit, height: LAAButtonMetrics.chromeSurfaceHit)
                                        .accessibilityLabel(Text(verbatim: "Hortensia · \(LAAStaff.monet.name)"))
                                        .accessibilityIdentifier("laa.chats.host.monet")
                                }
                                LAAChatWeatherButton()
                                if let usageState, let openUsage {
                                    LAAUsageGaugeButton(usageState: usageState, identifier: "laa.chats.usage", action: openUsage)
                                }
                                if let openUnifiedSearch {
                                    LAAChromeIconButton(icon: .search, label: LAASearchCopy.title,
                                                        identifier: "laa.chats.unifiedSearch", action: openUnifiedSearch)
                                } else if laaDesktop {
                                    LAAChromeIconButton(icon: .search, label: LAASearchCopy.title,
                                                        identifier: "laa.chats.unifiedSearch") {
                                        let next = LAAChatsListNavigation.toggledSearch(showSearch: showSearch, query: query)
                                        showSearch = next.showSearch
                                        query = next.query
                                        searchFocused = next.showSearch
                                        if !next.showSearch { listFocused = true }
                                    }
                                }
                                newChatButton
                            }
                            .fixedSize()
                        }
                    }
                    .padding(.trailing, trailingInset - columnInset)
                    if let autoRecommendEnabled, let changeAutoRecommend {
                        LAAJudgmentAutoRecommendRow(enabled: autoRecommendEnabled, saving: autoRecommendSaving,
                                                    errorMessage: autoRecommendError, onChange: changeAutoRecommend)
                    }
                }
                if showSearch { search }
                if snapshot.groupsState == .offline {
                    HStack(spacing: 8) {
                        Text(verbatim: LAACopy.chatsOffline).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                        Spacer(minLength: 0)
                        retryButton
                    }
                }
                if searching && !hasResults {
                    searchEmpty
                } else {
                    if !searching || !groups.isEmpty { groupSection }
                    if !searching || !staff.isEmpty { staffSection }
                    if searching { searchIncomplete }
                }
            }
            .padding(.horizontal, columnInset)
            .padding(.top, laaDesktop ? LAATabHeaderLayout.topInsetMac : LAATabHeaderLayout.topInsetIPhone)
            .padding(.bottom, LAASpacing.x8)
        }
        .background(LAAColor.background.ignoresSafeArea())
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar(laaDesktop ? .visible : .hidden, for: .navigationBar)
        .toolbar {
            if !behindSettingsCard && settingsAvailable && !laaDesktop {
                LAASettingsToolbar(action: openSettings)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: query) { _, _ in
            searchChanged()
        }
        .onChange(of: rowIDs) { _, ids in
            let reconciled = LAAChatsListNavigation.reconciledFocus(current: keyboardFocusedRow, in: ids)
            if keyboardFocusedRow != reconciled { keyboardFocusedRow = reconciled }
        }
        .onChange(of: listFocusRequest) { _, _ in
            guard selection != nil, !searchFocused else { return }
            listFocused = true
        }
        // The arrow keys walk the rows the list actually shows; Return opens
        // the focused one, and Escape dismisses an open search bar before
        // bubbling to the outer Mac split. ⌘N, ⌘F and ⌘R come from the menu bar.
        .modifier(LAAChatsDesktopKeyboardModifier(
            enabled: selection != nil,
            listFocused: $listFocused,
            searchFocused: searchFocused,
            onUp: { moveFocus(by: -1) },
            onDown: { moveFocus(by: 1) },
            onReturn: { openFocusedRow() },
            onEscape: { handleEscape() }
        ))
        .laaMacSectionCommands(Self.macCommands(
            canCreateGroup: snapshot.canCreateGroup,
            modalPresented: modalPresented,
            create: newGroup,
            focusSearch: { showSearch = true; searchFocused = true },
            reload: retry
        ), enabled: publishesMacCommands)
        .accessibilityIdentifier("laa.chats.list")
    }

    // MARK: Mac rows

    /// The rows a click or the arrow keys can reach, in the order shown.
    private var rowIDs: [String] {
        var ids: [String] = groups.map { LAAChatsRowID.group($0.id) }
        ids += staff.filter(\.available).map { LAAChatsRowID.person($0.profile) }
        return ids
    }

    private func isSelected(_ id: String) -> Bool {
        selection?.matches(rowID: id) ?? false
    }

    /// The group or person a row id names, in the rows shown now.
    private func rowTarget(_ id: String) -> LAAChatsRowTarget? {
        if id.hasPrefix("group.") {
            let groupID = String(id.dropFirst("group.".count))
            return groups.first { $0.id == groupID }.map { LAAChatsRowTarget.group($0.group) }
        }
        if id.hasPrefix("person.") {
            let profile = String(id.dropFirst("person.".count))
            return staff.first { $0.profile == profile }.map(LAAChatsRowTarget.person)
        }
        return nil
    }

    private func openFocusedRow() -> KeyPress.Result {
        guard selection != nil else { return .ignored }
        let ids = rowIDs
        guard let id = LAAChatsListNavigation.targetToOpen(
            focused: keyboardFocusedRow,
            selected: ids.first(where: isSelected),
            in: ids,
            searching: searching
        ), let target = rowTarget(id) else { return .ignored }
        keyboardFocusedRow = nil
        switch target {
        case .group(let group): openGroup(group)
        case .person(let person): openPerson(person)
        }
        return .handled
    }

    private func moveFocus(by delta: Int) -> KeyPress.Result {
        guard selection != nil else { return .ignored }
        let ids = rowIDs
        guard let next = LAAChatsListNavigation.nextFocus(
            current: keyboardFocusedRow,
            selected: ids.first(where: isSelected),
            in: ids,
            delta: delta
        ) else { return .ignored }
        keyboardFocusedRow = next
        return .handled
    }

    private func dismissSearch() {
        query = ""
        showSearch = false
        searchFocused = false
        if selection != nil { listFocused = true }
    }

    private func handleEscape() -> KeyPress.Result {
        guard selection != nil else { return .ignored }
        if LAAChatsListNavigation.escapeAction(
            showSearch: showSearch,
            query: query,
            hasOpenConversation: false
        ) == .dismissSearch {
            dismissSearch()
            return .handled
        }
        return .ignored
    }

    private func rowInsets<Label: View>(_ label: Label) -> some View {
        label.padding(.leading, columnInset).padding(.trailing, trailingInset).contentShape(Rectangle())
    }

    private var search: some View {
        LAASearchField(placeholder: LAACopy.chatsSearch, text: $query,
                       identifier: "laa.chats.search", focus: $searchFocused)
            .onAppear { searchFocused = true }
            .onSubmit { _ = openFocusedRow() }
            .onKeyPress(.downArrow) {
                guard selection != nil else { return .ignored }
                searchFocused = false
                listFocused = true
                return moveFocus(by: 1)
            }
            .onKeyPress(.escape) {
                dismissSearch()
                return .handled
            }
    }

    private var retryButton: some View {
        Button(action: retry) {
            Text(verbatim: LAACopy.chatsRetry)
                .laaTextStyle(.secondary).foregroundStyle(LAAColor.link)
                .laaControlHitTarget()
        }
        .buttonStyle(.plain)
    }

    // MARK: Groups

    private var groupSection: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            sectionHeader(LAACopy.chatsGroups)
            if groups.isEmpty {
                groupsNote
            } else {
                VStack(spacing: 0) {
                    ForEach(groups) { row in
                        let id = LAAChatsRowID.group(row.id)
                        let isDesktop = selection != nil
                        let selected = isSelected(id)
                        let keyboardFocused = isDesktop && keyboardFocusedRow == id
                        let label = rowInsets(LAAGroupListRow(row: row, selected: selected, desktop: isDesktop))
                        Group {
                            if row.group.deletable, let deleteGroup {
                                // This is a ScrollView, not a List. Even a full swipe only asks.
                                LAAWorkSwipeRow(id: row.id, openID: $openGroupSwipe,
                                    leading: .init(title: "開く", systemImage: "bubble.left", tint: LAAColor.link) {
                                        keyboardFocusedRow = nil
                                        openGroup(row.group)
                                    },
                                    trailing: .init(title: "削除", systemImage: "trash", tint: LAAColor.attention,
                                                    identifier: "laa.chats.group.delete.\(row.id)") { deleteGroup(row.group) },
                                    rowBackground: LAAColor.background, onOpen: {
                                        keyboardFocusedRow = nil
                                        openGroup(row.group)
                                    }) {
                                        label.modifier(LAAChatsRowHoverChrome(selected: selected, keyboardFocused: keyboardFocused, desktop: isDesktop))
                                    }
                                    .contextMenu {
                                        Button(role: .destructive) { deleteGroup(row.group) } label: {
                                            Label(LAACopy.Groups.delete, systemImage: "trash")
                                        }
                                    }
                            } else {
                                Button {
                                    keyboardFocusedRow = nil
                                    openGroup(row.group)
                                } label: { label }
                                    .buttonStyle(LAAListRowStyle())
                                    .focusEffectDisabled(isDesktop)
                                    .modifier(LAAChatsRowHoverChrome(selected: selected, keyboardFocused: keyboardFocused, desktop: isDesktop))
                            }
                        }
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("laa.chats.group.\(row.id)")
                        .padding(.horizontal, -columnInset)
                        .id(id)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.chats.groups")
    }

    /// No group rows yet: the listing's read, in the list's note style.
    @ViewBuilder private var groupsNote: some View {
        switch snapshot.groupsState {
        case .loading:
            LAALoadingDots()
        case .unsupported:
            note(LAACopy.chatsGroupUnsupported)
        case .failed(let reason):
            HStack(spacing: 8) {
                note(reason.isEmpty ? LAACopy.Groups.unavailable : reason)
                retryButton
            }
        case .ready:
            note(LAACopy.chatsNoGroups)
        case .offline:
            EmptyView()
        }
    }

    // MARK: Staff

    private var staffSection: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            HStack {
                sectionHeader(LAACopy.chatsEmployees)
                Spacer()
                if let openStaffModels {
                    LAAChromeIconButton(systemName: "slider.horizontal.3", label: LAACopy.staffModels,
                                        identifier: "laa.chats.staffModels", action: openStaffModels)
                }
            }
            VStack(spacing: 0) {
                ForEach(staff) { person in staffRow(person) }
            }
            // The roster's staff arrive with the first read; Monet is always
            // listed, so the dots stand under Monet until then.
            if LAAChatsPlacement.people(snapshot.people, in: .employee).isEmpty {
                if snapshot.groupsState == .loading { LAALoadingDots() }
                else if !searching { note(LAACopy.chatsNoEmployees) }
            }
        }
    }

    private func staffRow(_ person: LAAChatsPerson) -> some View {
        let id = LAAChatsRowID.person(person.profile)
        let isDesktop = selection != nil
        let selected = isSelected(id)
        let keyboardFocused = isDesktop && keyboardFocusedRow == id
        let canCall = (person.staff?.supportsCalls == true) && callPerson != nil && person.available
        let callID = person.staff == .monet ? "laa.chats.monet.call" : "laa.chats.person.\(person.profile).call"
        return HStack(spacing: 0) {
            Button {
                keyboardFocusedRow = nil
                openPerson(person)
            } label: {
                personRow(person, selected: selected)
                    .padding(.leading, columnInset)
                    .padding(.trailing, canCall ? 0 : trailingInset)
                    .contentShape(Rectangle())
            }
            .buttonStyle(LAAListRowStyle())
            .focusEffectDisabled(isDesktop)
            .disabled(!person.available)
            .accessibilityHint(Text(verbatim: person.available ? "" : LAACopy.chatsUnavailable))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("laa.chats.person.\(person.profile)")
            if canCall, let callPerson {
                LAAChromeIconButton(icon: .call, label: "Call \(person.name)", identifier: callID) { callPerson(person) }
                    .padding(.trailing, trailingInset)
            }
        }
        .modifier(LAAChatsRowHoverChrome(selected: selected, keyboardFocused: keyboardFocused, desktop: isDesktop))
        .padding(.horizontal, -columnInset)
        .id(id)
    }

    private func personRow(_ person: LAAChatsPerson, selected: Bool = false) -> some View {
        HStack(spacing: LAASpacing.x3) {
            LAAChatsAvatar(profile: person.profile, name: person.name, size: Self.personAvatarSize)
            VStack(alignment: .leading, spacing: LAASpacing.x1) {
                LAAChatsNameLine(role: LAAChatPerson.role(profile: person.profile, existingRole: person.role)) {
                    Text(verbatim: LAAChatPerson.name(person.name)).font(LAAType.chatListName(person.name, japaneseSize: japaneseNameSize))
                        .truncationMode(.middle)
                        .foregroundStyle(selected ? LAAColor.link : LAAColor.text)
                }
                if let preview = person.lastMessage, !preview.isEmpty {
                    Text(verbatim: preview).laaTextStyle(.secondary).lineLimit(1).foregroundStyle(LAAColor.secondaryText)
                }
            }
            Spacer(minLength: LAASpacing.x2)
            VStack(alignment: .trailing, spacing: 8) {
                if let date = person.lastMessageAt { Text(verbatim: LAADateText.relative(date)).laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText) }
                if let unread = snapshot.unreadByProfile[person.profile], unread > 0 {
                    LAAChatsUnreadMark(count: unread)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: selection == nil && (person.lastMessage ?? "").isEmpty ? 56 : rowHeight, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ScaledMetric(relativeTo: .body) private var japaneseNameSize: CGFloat = 16

    private var rowHeight: CGFloat { selection == nil ? 64 : 72 }

    /// Every person's and group's 3D in the list, Monet's included.
    static let personAvatarSize: CGFloat = 48

    private var newChatButton: some View {
        LAAChromeIconButton(systemName: "plus", label: LAACopy.chatsNew, identifier: "laa.chats.new", action: newGroup)
            .disabled(!snapshot.canCreateGroup)
            .accessibilityHint(Text(verbatim: snapshot.canCreateGroup ? "" : LAACopy.chatsNewUnavailable))
    }

    // MARK: Shared pieces

    private func sectionHeader(_ title: String) -> some View {
        Text(verbatim: title)
            .laaTextStyle(.body).fontWeight(.semibold)
            .foregroundStyle(LAAColor.text)
            .accessibilityAddTraits(.isHeader)
    }

    private func note(_ message: String) -> some View {
        Text(verbatim: message).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func loadNote(_ state: LAAChatsLoadState, empty: String) -> some View {
        switch state {
        case .ready: note(empty)
        case .loading:
            LAALoadingDots()
        case .offline, .unsupported, .failed: EmptyView()
        }
    }

    @ViewBuilder private var searchEmpty: some View {
        let state = LAAChatsSearch.emptySearchState(groups: snapshot.groupsState)
        if state == .ready {
            note(LAACopy.chatsNoResults).accessibilityIdentifier("laa.chats.search.empty")
        } else {
            loadNote(state, empty: LAACopy.chatsNoResults)
        }
    }

    @ViewBuilder private var searchIncomplete: some View {
        let state = LAAChatsSearch.emptySearchState(groups: snapshot.groupsState)
        if state != .ready { loadNote(state, empty: "") }
    }
}


/// A group's members as overlapping faces in one avatar-sized square, so the
/// row shows who is in it: two faces on a diagonal, three in a cluster, the
/// third giving way to a count when there are more.
struct LAAGroupFaces: View {
    let members: [GroupMember]
    var size: CGFloat = 40

    private struct Face: Identifiable {
        let id: String
        let profile: String?
        let initial: String
        var more: Int = 0
    }

    private var faces: [Face] {
        let all = members.enumerated().map { index, member in
            Face(id: "\(index)", profile: member.profile,
                 initial: String((member.displayName ?? member.profile ?? member.handle ?? "?").prefix(1)))
        }
        guard all.count > 3 else { return all }
        var shown = Array(all.prefix(2))
        shown.append(Face(id: "more", profile: nil, initial: "", more: all.count - 2))
        return shown
    }

    var body: some View {
        let faces = faces
        ZStack(alignment: .topLeading) {
            switch faces.count {
            case 0:
                Image(systemName: "person.2.fill").laaTextStyle(.secondary).foregroundStyle(LAAColor.link)
                    .frame(width: size, height: size)
            case 1:
                face(faces[0], diameter: size)
            case 2:
                let diameter = size * 0.7
                face(faces[0], diameter: diameter)
                face(faces[1], diameter: diameter).offset(x: size - diameter, y: size - diameter)
            default:
                let diameter = size * 0.6
                face(faces[0], diameter: diameter).offset(x: (size - diameter) / 2, y: 0)
                face(faces[1], diameter: diameter).offset(x: 0, y: size - diameter)
                face(faces[2], diameter: diameter).offset(x: size - diameter, y: size - diameter)
            }
        }
        .frame(width: size, height: size, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    private func face(_ face: Face, diameter: CGFloat) -> some View {
        Group {
            if face.more > 0 {
                Text(verbatim: "+\(face.more)").font(.system(size: diameter * 0.4, weight: .semibold))
                    .foregroundStyle(LAAColor.link)
            } else if let image = face.profile.flatMap({ LAAChatsAvatarCache.image(profile: $0) }) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Text(verbatim: face.initial).font(.system(size: diameter * 0.45, weight: .medium))
                    .foregroundStyle(LAAColor.link)
            }
        }
        .frame(width: diameter, height: diameter)

    }
}

/// Staff art is bundled with the app and cannot change during its lifetime.
/// Resolve each profile once and reuse the bounded, downsampled avatar cache
/// instead of reading and decoding a 512px file on every chat-list redraw.
@MainActor
enum LAAChatsAvatarCache {
    private static var avatarURLs: [String: URL] = [:]
    private static var lookedUp: Set<String> = []

    static func image(profile: String) -> UIImage? {
        let key = profile.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard LAAStaff(profile: key) != nil else { return nil }
        if lookedUp.insert(key).inserted {
            avatarURLs[key] = StaffAssetResolver.bundled.resolve(profile: key).avatar
        }
        guard let url = avatarURLs[key] else { return nil }
        return ProfileAvatarImageCache.image(at: url)
    }
}

/// What a list row opens. The Mac's list selects the row's conversation in
/// the detail column; the phone pushes the same screen.
private enum LAAChatsRowTarget {
    case group(LAAGroup)
    case person(LAAChatsPerson)
}

/// A name and its role on one line. The role shows whole or not at all: a
/// role squeezed by a long name or large text was cut mid-glyph with no
/// ellipsis, and a name never breaks inside a word ("Mone / t").
private struct LAAChatsNameLine<Name: View>: View {
    let role: String?
    @ViewBuilder let name: Name

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if let role {
                HStack(spacing: LAASpace.s8) {
                    name.lineLimit(1).fixedSize()
                    LAARoleBadge(role: role).fixedSize()
                }
            }
            name.fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Localizes pointer hover per row so moving the cursor across the Mac Chat
/// list never invalidates `LAAChatsContent.body`, and reflects keyboard focus
/// with the same subtle LAA row chrome (without a system focus halo).
private struct LAAChatsRowHoverChrome: ViewModifier {
    let selected: Bool
    let keyboardFocused: Bool
    let desktop: Bool
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .background {
                LAAListRowChrome(selected: selected, hovered: desktop && (hovered || keyboardFocused))
            }
            .onHover { inside in
                guard desktop else { return }
                if hovered != inside { hovered = inside }
            }
    }
}

/// Desktop keyboard navigation for Mac Chat: claims list focus without drawing
/// a system focus ring and handles ↑/↓/Return/Escape cleanly alongside search.
private struct LAAChatsDesktopKeyboardModifier: ViewModifier {
    let enabled: Bool
    let listFocused: FocusState<Bool>.Binding
    let searchFocused: Bool
    let onUp: () -> KeyPress.Result
    let onDown: () -> KeyPress.Result
    let onReturn: () -> KeyPress.Result
    let onEscape: () -> KeyPress.Result

    @ViewBuilder func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        if enabled {
            content
                .focusable()
                .focusEffectDisabled()
                .focused(listFocused)
                .onAppear {
                    if !searchFocused { listFocused.wrappedValue = true }
                }
                .onKeyPress(.upArrow, action: onUp)
                .onKeyPress(.downArrow, action: onDown)
                .onKeyPress(.return, action: onReturn)
                .onKeyPress(.escape, action: onEscape)
        } else {
            content
        }
        #else
        content
        #endif
    }
}
#endif
