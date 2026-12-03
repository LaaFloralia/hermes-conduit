#if LAA_BUILD
import LAAKit
import SwiftUI
import UIKit

/// The Chat tab (owner, 2026-11-29): the groups on top (All Staff, 定期実行,
/// the owner's own), then one staff list (Monet, the roster staff, the
/// uncensored Monet last), then Projects, which load when scrolled to.
struct LAAChatsContent: View {
    let snapshot: LAAChatsSnapshot
    var settingsAvailable: Bool
    /// The Mac's split list: the highlighted row and the menu bar's requests.
    var selection: LAAChatsListSelection? = nil
    var restoreProjectFocus: UUID? = nil
    var openPerson: (LAAChatsPerson) -> Void
    var callPerson: ((LAAChatsPerson) -> Void)? = nil
    /// Legacy hosted rooms are no longer listed; kept for older callers.
    var openRoom: (GroupRoom) -> Void = { _ in }
    var openGroup: (LAAGroup) -> Void = { _ in }
    var newChat: () -> Void
    var newGroup: () -> Void
    var openSettings: () -> Void
    var retry: () -> Void
    var searchChanged: () -> Void
    var publishesMacCommands = true
    var projects: [LAAChatProject] = []
    var projectsUnavailable = false
    var openProject: ((UUID) -> Void)? = nil
    var newProject: (() -> Void)? = nil
    /// False until the Projects section first scrolls into view and its
    /// store is read; the section shows loading dots meanwhile.
    var projectsLoaded = true
    var projectsAppeared: (() -> Void)? = nil

    @Environment(\.laaDesktop) private var laaDesktop
    @State private var query = ""
    @State private var showSearch = false
    @State private var hoveredRow: String?
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedRow: String?

    private var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var groups: [LAAChatsGroupRow] {
        snapshot.groups.filter { LAAChatsSearch.group($0, matches: query) }
    }
    /// Monet, the roster staff, the uncensored Monet: one list.
    private var staff: [LAAChatsPerson] {
        LAAChatsPlacement.staff(snapshot.people).filter { LAAChatsSearch.person($0, matches: query) }
    }
    private var matchingProjects: [LAAChatProject] {
        projects.filter { !searching || $0.name.localizedStandardContains(query) }
    }
    private var hasResults: Bool {
        !groups.isEmpty || !staff.isEmpty || !matchingProjects.isEmpty
    }

    private let columnInset = LAASpace.s16 + LAASpace.s4
    private var trailingInset: CGFloat { columnInset + (laaDesktop ? LAASpace.s8 : 0) }
    private let projectsAnchor = "laa.chatProject.section"

    var body: some View {
        ScrollViewReader { proxy in
            scrollContent { proxy.scrollTo(projectsAnchor, anchor: .top) }
                .onChange(of: focusedRow) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
                .onChange(of: restoreProjectFocus) { _, id in
                    guard let id else { return }
                    let row = LAAChatsRowID.project(id)
                    focusedRow = rowIDs.contains(row) ? row : rowIDs.first
                }
        }
    }

    private func scrollContent(jumpToProjects: @escaping () -> Void) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LAASpace.s32) {
                // The Mac's window bar belongs to the whole window, so the
                // list's own new button sits by its heading there.
                HStack(spacing: LAASpace.s8) {
                    LAATabHeading(title: LAACopy.chatsTitle, identifier: "laa.chats.heading")
                    Spacer(minLength: 0)
                    if openProject != nil && !searching {
                        Button(action: jumpToProjects) {
                            Text(verbatim: LAACopy.ChatProjects.title)
                                .laaTextStyle(.secondary)
                                .laaControlHitTarget()
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(LAAColor.link)
                    }
                    if laaDesktop { newChatButton.buttonStyle(.plain).foregroundStyle(LAAColor.link) }
                }
                .padding(.trailing, trailingInset - columnInset)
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
                    if openProject != nil, !searching || !matchingProjects.isEmpty || !projectsLoaded {
                        // Lazy, so the projects file is read only when the
                        // section is scrolled to, not when Chat opens.
                        LazyVStack(alignment: .leading, spacing: 0) {
                            projectSection.onAppear { projectsAppeared?() }
                        }
                        .id(projectsAnchor)
                    }
                    if searching { searchIncomplete }
                }
            }
            .padding(.horizontal, columnInset)
            .padding(.top, LAASpacing.x3)
            .padding(.bottom, LAASpacing.x8)
        }
        .background(LAAColor.background.ignoresSafeArea())
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar {
            if settingsAvailable && !laaDesktop { LAASettingsToolbar(action: openSettings) }
            if !laaDesktop { ToolbarItem(placement: .topBarTrailing) { newChatButton } }
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: query) { _, _ in
            if searching { projectsAppeared?() }
            searchChanged()
        }
        // The arrow keys walk the rows the list actually shows; Return opens
        // the focused one, so the list answers the keyboard the way the Mac's
        // other lists do. ⌘N, ⌘F and ⌘R come from the menu bar, which reads
        // the commands this section publishes below.
        .onKeyPress(.downArrow) { moveFocus(by: 1) }
        .onKeyPress(.upArrow) { moveFocus(by: -1) }
        .onKeyPress(.return) { openFocusedRow() }
        .laaMacSectionCommands(LAAMacSectionCommands(
            newTitle: LAACopy.chatsNewGroup,
            canCreate: snapshot.canCreateGroup,
            create: newGroup,
            canSearch: true,
            focusSearch: { showSearch = true; searchFocused = true },
            canReload: true,
            reload: retry
        ), enabled: publishesMacCommands)
        .accessibilityIdentifier("laa.chats.list")
    }

    // MARK: Mac rows

    /// The rows a click or the arrow keys can reach, in the order shown.
    private var rowIDs: [String] {
        var ids: [String] = groups.map { LAAChatsRowID.group($0.id) }
        ids += staff.filter(\.available).map { LAAChatsRowID.person($0.profile) }
        ids += matchingProjects.map { LAAChatsRowID.project($0.id) }
        return ids
    }

    private func isSelected(_ id: String) -> Bool {
        selection?.matches(rowID: id) ?? false
    }

    /// The group, person or project a row id names, in the rows shown now.
    private func rowTarget(_ id: String) -> LAAChatsRowTarget? {
        if id.hasPrefix("group.") {
            let groupID = String(id.dropFirst("group.".count))
            return groups.first { $0.id == groupID }.map { LAAChatsRowTarget.group($0.group) }
        }
        if id.hasPrefix("person.") {
            let profile = String(id.dropFirst("person.".count))
            return staff.first { $0.profile == profile }.map(LAAChatsRowTarget.person)
        }
        if id.hasPrefix("project."), let projectID = UUID(uuidString: String(id.dropFirst("project.".count))) {
            return matchingProjects.contains { $0.id == projectID } ? .project(projectID) : nil
        }
        return nil
    }

    private func openFocusedRow() -> KeyPress.Result {
        guard selection != nil else { return .ignored }
        guard let id = focusedRow ?? rowIDs.first(where: isSelected),
              let target = rowTarget(id) else { return .ignored }
        switch target {
        case .group(let group): openGroup(group)
        case .person(let person): openPerson(person)
        case .project(let id): openProject?(id)
        }
        return .handled
    }

    private func moveFocus(by delta: Int) -> KeyPress.Result {
        guard selection != nil else { return .ignored }
        let ids = rowIDs
        guard let next = LAAChatsListNavigation.nextFocus(
            current: focusedRow,
            selected: ids.first(where: isSelected),
            in: ids,
            delta: delta
        ) else { return .ignored }
        focusedRow = next
        return .handled
    }

    private func rowChrome(_ id: String) -> some View {
        LAAListRowChrome(selected: isSelected(id), hovered: selection != nil && hoveredRow == id)
    }

    private func rowInsets<Label: View>(_ label: Label) -> some View {
        label.padding(.leading, columnInset).padding(.trailing, trailingInset).contentShape(Rectangle())
    }

    /// One row's pointer entry and exit. A row clears the highlight only if
    /// it still owns it, so moving between rows keeps the new one lit.
    private func hover(_ id: String) -> (Bool) -> Void {
        { inside in
            if inside { hoveredRow = id } else if hoveredRow == id { hoveredRow = nil }
        }
    }

    private var search: some View {
        LAASearchField(placeholder: LAACopy.chatsSearch, text: $query,
                       identifier: "laa.chats.search", focus: $searchFocused)
            .onAppear { searchFocused = true }
            .onKeyPress(.escape) {
                query = ""
                showSearch = false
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
                        Button { openGroup(row.group) } label: {
                            rowInsets(LAAGroupListRow(row: row, selected: isSelected(id), desktop: selection != nil))
                        }
                        .buttonStyle(LAAListRowStyle())
                        .accessibilityAddTraits(isSelected(id) ? .isSelected : [])
                        .accessibilityIdentifier("laa.chats.group.\(row.id)")
                        .background { rowChrome(id) }
                        .focused($focusedRow, equals: id)
                        .onHover(perform: hover(id))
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
            sectionHeader(LAACopy.chatsEmployees)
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
        return HStack(spacing: 0) {
            Button { openPerson(person) } label: {
                personRow(person, selected: isSelected(id))
                    .padding(.leading, columnInset)
                    .padding(.trailing, person.staff == .monet && callPerson != nil && person.available ? 0 : trailingInset)
                    .contentShape(Rectangle())
            }
            .buttonStyle(LAAListRowStyle())
            .disabled(!person.available)
            .accessibilityHint(Text(verbatim: person.available ? "" : LAACopy.chatsUnavailable))
            .accessibilityAddTraits(isSelected(id) ? .isSelected : [])
            .accessibilityIdentifier("laa.chats.person.\(person.profile)")
            .focused($focusedRow, equals: id)
            if person.staff == .monet, let callPerson, person.available {
                Button { callPerson(person) } label: {
                    LAAIconImage(.call, size: LAAType.iconButton.icon * LAAType.platformScale)
                        .foregroundStyle(LAAColor.link)
                        .laaControlHitTarget()
                }.buttonStyle(.plain).padding(.trailing, trailingInset)
                    .accessibilityLabel(String("Call Monet"))
                    .accessibilityIdentifier("laa.chats.monet.call")
            }
        }
        .background { rowChrome(id) }
        .onHover(perform: hover(id))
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
        Button(action: newGroup) {
            Image(systemName: "plus").font(.system(size: LAAType.iconButton.icon * LAAType.platformScale))
                .laaControlHitTarget()
        }
        .disabled(!snapshot.canCreateGroup)
        .accessibilityLabel(Text(verbatim: LAACopy.chatsNew))
        .accessibilityHint(Text(verbatim: snapshot.canCreateGroup ? "" : LAACopy.chatsNewUnavailable))
        .accessibilityIdentifier("laa.chats.new")
        .macTooltip(LAACopy.chatsNew)
    }

    // MARK: Projects

    private var projectSection: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x1) {
            HStack {
                sectionHeader(LAACopy.ChatProjects.title)
                Spacer(minLength: 0)
                if !searching, let newProject, projectsLoaded, !projectsUnavailable {
                    Button(action: newProject) {
                        Text(verbatim: LAACopy.ChatProjects.new)
                            .laaTextStyle(.secondary).foregroundStyle(LAAColor.link)
                            .laaControlHitTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("laa.chatProject.new")
                }
            }
            if !projectsLoaded { LAALoadingDots() }
            else if projectsUnavailable { note(LAACopy.ChatProjects.storageReadError) }
            else if matchingProjects.isEmpty { note(LAACopy.ChatProjects.empty) }
            ForEach(matchingProjects) { project in
                let id = LAAChatsRowID.project(project.id)
                Button { openProject?(project.id) } label: {
                    VStack(alignment: .leading, spacing: LAASpacing.x1) {
                        Text(verbatim: project.name).laaTextStyle(.rowTitle).foregroundStyle(LAAColor.text)
                        Text(verbatim: project.model.name).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, LAASpace.s8)
                    .padding(.leading, columnInset).padding(.trailing, trailingInset)
                    .laaControlHitTarget()
                }
                .buttonStyle(.plain)
                .background { rowChrome(id) }
                .onHover(perform: hover(id))
                .focused($focusedRow, equals: id)
                .padding(.horizontal, -columnInset)
                .id(id)
                .accessibilityAddTraits(isSelected(id) ? .isSelected : [])
                .accessibilityIdentifier("laa.chatProject.row.\(project.id.uuidString)")
                Divider()
            }
        }
        .accessibilityIdentifier("laa.chatProject.section")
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
    case project(UUID)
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
#endif
