#if LAA_BUILD
import SwiftUI
import UIKit

struct LAAChatsContent: View {
    @ScaledMetric(relativeTo: .body) private var japaneseNameSize: CGFloat = 16
    let snapshot: LAAChatsSnapshot
    var settingsAvailable: Bool
    /// The Mac's split list: the highlighted row and the menu bar's requests.
    var selection: LAAChatsListSelection? = nil
    var openPerson: (LAAChatsPerson) -> Void
    var callPerson: ((LAAChatsPerson) -> Void)? = nil
    var openRoom: (GroupRoom) -> Void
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

    @Environment(\.laaDesktop) private var laaDesktop
    @State private var query = ""
    @State private var showSearch = false
    @State private var hoveredRow: String?
    @FocusState private var searchFocused: Bool
    @FocusState private var focusedRow: String?

    private var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var monet: LAAChatsPerson? { LAAChatsPlacement.monet(snapshot.people) }
    private var employees: [LAAChatsPerson] {
        LAAChatsPlacement.people(snapshot.people, in: .employee).filter { LAAChatsSearch.person($0, matches: query) }
    }
    private var rooms: [GroupRoom] { snapshot.rooms.filter { LAAChatsSearch.room($0, matches: query) } }
    private var matchingMonet: LAAChatsPerson? {
        monet.flatMap { LAAChatsSearch.person($0, matches: query) ? $0 : nil }
    }
    private var matchingProjects: [LAAChatProject] {
        projects.filter { !searching || $0.name.localizedStandardContains(query) }
    }
    private var hasResults: Bool {
        matchingMonet != nil || !monetVariants.isEmpty || !employees.isEmpty || !rooms.isEmpty || !matchingProjects.isEmpty
    }

    private var failure: String? {
        switch snapshot.groupsState {
        case .failed(let reason): return reason.isEmpty ? LAACopy.chatsIncomplete : reason
        case .offline: return LAACopy.chatsOffline
        case .unsupported: return LAACopy.chatsGroupUnsupported
        default: return nil
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                // The Mac's window bar belongs to the whole window, so the
                // list's own new button sits by its heading there.
                HStack(alignment: .bottom) {
                    LAATabHeading(title: LAACopy.chatsTitle, identifier: "laa.chats.heading")
                    if laaDesktop {
                        Spacer()
                        newChatButton.buttonStyle(.borderless).foregroundStyle(LAAColor.link)
                    }
                }
                if showSearch { search }
                if let failure {
                    HStack(spacing: 8) {
                        Text(verbatim: failure).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                        Spacer(minLength: 0)
                        if snapshot.groupsState != .unsupported {
                            Button(String("Retry"), action: retry).laaTextStyle(.secondary).foregroundStyle(LAAColor.link).frame(minHeight: 44)
                        }
                    }
                }
                if searching && !hasResults {
                    searchEmpty
                } else {
                    if let monet, matchingMonet != nil || !monetVariants.isEmpty {
                        monetSection(monet, showPrimary: matchingMonet != nil)
                    }
                    if !searching || !employees.isEmpty { employeeSection }
                    if openProject != nil, !searching || !matchingProjects.isEmpty { projectSection }
                    if !searching || !rooms.isEmpty { groupSection }
                    if searching { searchIncomplete }
                }
            }
            .padding(.horizontal, 20)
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
        .onChange(of: query) { _, _ in searchChanged() }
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
        var ids: [String] = []
        if let monet = matchingMonet, monet.available { ids.append(LAAChatsRowID.person(monet.profile)) }
        ids += monetVariants.filter(\.available).map { LAAChatsRowID.person($0.profile) }
        ids += employees.filter(\.available).map { LAAChatsRowID.person($0.profile) }
        ids += matchingProjects.map { LAAChatsRowID.project($0.id) }
        if snapshot.groupsState != .offline { ids += rooms.map { LAAChatsRowID.room($0.roomID) } }
        return ids
    }

    private func isSelected(_ id: String) -> Bool {
        selection?.matches(rowID: id) ?? false
    }

    /// The person or room a row id names, in the rows the list shows now.
    private func rowTarget(_ id: String) -> LAAChatsRowTarget? {
        if id.hasPrefix("person.") {
            let profile = String(id.dropFirst("person.".count))
            let people = ([matchingMonet].compactMap { $0 } + monetVariants + employees)
            return people.first { $0.profile == profile }.map(LAAChatsRowTarget.person)
        }
        if id.hasPrefix("project."), let projectID = UUID(uuidString: String(id.dropFirst("project.".count))) {
            return matchingProjects.contains { $0.id == projectID } ? .project(projectID) : nil
        }
        if id.hasPrefix("room.") {
            let roomID = String(id.dropFirst("room.".count))
            return rooms.first { $0.roomID == roomID }.map(LAAChatsRowTarget.room)
        }
        return nil
    }

    private func openFocusedRow() -> KeyPress.Result {
        guard selection != nil else { return .ignored }
        guard let id = focusedRow ?? rowIDs.first(where: isSelected),
              let target = rowTarget(id) else { return .ignored }
        switch target {
        case .person(let person): openPerson(person)
        case .room(let room): openRoom(room)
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

    private func rowChrome(_ id: String) -> some ViewModifier {
        LAAChatsRowChrome(active: selection != nil, selected: isSelected(id),
                          hovering: hoveredRow == id)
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

    private var monetVariants: [LAAChatsPerson] {
        LAAChatsPlacement.monetVariants(snapshot.people).filter { LAAChatsSearch.person($0, matches: query) }
    }

    private func monetSection(_ monet: LAAChatsPerson, showPrimary: Bool) -> some View {
        let monetID = LAAChatsRowID.person(monet.profile)
        let monetSelected = isSelected(monetID)
        return VStack(spacing: 0) {
            if showPrimary {
                HStack(spacing: 0) {
                    Button { openPerson(monet) } label: {
                        // Monet leads the list in the same size as every other
                        // employee's row (owner, 2026-11-13: not a larger 3D).
                        HStack(spacing: LAASpacing.x3) {
                            avatar(profile: monet.profile, name: monet.name, size: Self.personAvatarSize)
                            VStack(alignment: .leading, spacing: LAASpacing.x1) {
                                HStack(spacing: 6) {
                                    LAAChatsNameLine(role: "Secretary") {
                                        Text(verbatim: "Monet")
                                            .font(LAAType.title("Monet", size: 17, relativeTo: .body))
                                            .foregroundStyle(monetSelected ? LAAColor.link : LAAColor.text)
                                    }
                                    if let unread = snapshot.unreadByProfile[monet.profile], unread > 0 {
                                        if unread == 1 { unreadDot(unread) } else { unreadBadge(unread) }
                                    }
                                }
                                if let preview = monet.lastMessage, !preview.isEmpty {
                                    Text(verbatim: preview).laaTextStyle(.secondary)
                                        .lineLimit(1).foregroundStyle(LAAColor.secondaryText)
                                }
                            }
                            Spacer(minLength: 0)
                        }.frame(minHeight: rowHeight).contentShape(Rectangle())
                    }.buttonStyle(LAAListRowStyle())
                        .disabled(!monet.available)
                        .accessibilityHint(Text(verbatim: monet.available ? "" : LAACopy.chatsUnavailable))
                        .accessibilityAddTraits(monetSelected ? .isSelected : [])
                        .accessibilityIdentifier("laa.chats.person.\(monet.profile)")
                        .focused($focusedRow, equals: monetID)
                    if let callPerson, monet.available {
                        Button { callPerson(monet) } label: {
                            LAACompactGlassIcon(icon: .call)
                        }.buttonStyle(.plain).fixedSize()
                            .disabled(!monet.available).accessibilityLabel(String("Call Monet"))
                            .accessibilityIdentifier("laa.chats.monet.call")
                    }
                }
                .modifier(rowChrome(monetID))
                .onHover(perform: hover(monetID))
            }
            ForEach(monetVariants) { person in
                let variantID = LAAChatsRowID.person(person.profile)
                let variantSelected = isSelected(variantID)
                Button { openPerson(person) } label: {
                    HStack(spacing: 12) {
                        avatar(profile: person.profile, name: person.name, size: 36)
                        // System type like every sibling row: Georgia set the
                        // Japanese "無検閲" in a Mincho fallback.
                        Text(verbatim: LAAChatPerson.name(person.name))
                            .font(LAAType.chatListName(person.name, japaneseSize: japaneseNameSize))
                            .foregroundStyle(variantSelected ? LAAColor.link : LAAColor.text)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                    }.frame(minHeight: 56).contentShape(Rectangle())
                }.buttonStyle(LAAListRowStyle()).disabled(!person.available)
                    .accessibilityHint(Text(verbatim: person.available ? "" : LAACopy.chatsUnavailable))
                    .accessibilityAddTraits(variantSelected ? .isSelected : [])
                    .accessibilityIdentifier("laa.chats.person.\(person.profile)")
                    .modifier(rowChrome(variantID))
                    .focused($focusedRow, equals: variantID)
                    .onHover(perform: hover(variantID))
            }
        }.foregroundStyle(LAAColor.text)
    }

    private var employeeSection: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            sectionHeader(LAACopy.chatsEmployees)
            if employees.isEmpty && snapshot.groupsState == .loading {
                LAALoadingDots()
            } else if employees.isEmpty {
                note(LAACopy.chatsNoEmployees)
            } else {
                personRows(employees)
            }
        }
    }

    /// A section of people under its heading, drawn as the employees are.
    private func personRows(_ people: [LAAChatsPerson]) -> some View {
        VStack(spacing: 0) {
            ForEach(people) { employee in
                let id = LAAChatsRowID.person(employee.profile)
                Button { openPerson(employee) } label: { personRow(employee, size: Self.personAvatarSize, selected: isSelected(id)) }
                    .buttonStyle(LAAListRowStyle())
                    .disabled(!employee.available)
                    .accessibilityHint(Text(verbatim: employee.available ? "" : LAACopy.chatsUnavailable))
                    .accessibilityAddTraits(isSelected(id) ? .isSelected : [])
                    .accessibilityIdentifier("laa.chats.person.\(employee.profile)")
                    .modifier(rowChrome(id))
                    .focused($focusedRow, equals: id)
                    .onHover(perform: hover(id))
            }
        }
    }

    private var newChatButton: some View {
        Button(action: newGroup) {
            Image(systemName: "plus")
                .frame(minWidth: laaDesktop ? LAASpacing.minimumTouchTarget : nil,
                       minHeight: laaDesktop ? LAASpacing.minimumTouchTarget : nil)
        }
        .disabled(!snapshot.canCreateGroup)
        .accessibilityLabel(Text(verbatim: LAACopy.chatsNew))
        .accessibilityHint(Text(verbatim: snapshot.canCreateGroup ? "" : LAACopy.chatsNewUnavailable))
        .accessibilityIdentifier("laa.chats.new")
        .macTooltip(LAACopy.chatsNew)
    }

    private var projectSection: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x1) {
            HStack {
                sectionHeader(LAACopy.ChatProjects.title)
                Spacer(minLength: 0)
                if !searching, let newProject, !projectsUnavailable {
                    Button(LAACopy.ChatProjects.new, action: newProject)
                        .buttonStyle(.borderless).laaTextStyle(.secondary).foregroundStyle(LAAColor.link)
                        .frame(minHeight: LAASpacing.minimumTouchTarget)
                        .accessibilityIdentifier("laa.chatProject.new")
                }
            }
            if projectsUnavailable { note(LAACopy.ChatProjects.storageReadError) }
            else if matchingProjects.isEmpty { note(LAACopy.ChatProjects.empty) }
            ForEach(matchingProjects) { project in
                let id = LAAChatsRowID.project(project.id)
                Button { openProject?(project.id) } label: {
                    VStack(alignment: .leading, spacing: LAASpacing.x1) {
                        Text(verbatim: project.name).laaTextStyle(.rowTitle).foregroundStyle(LAAColor.text)
                        Text(verbatim: project.model.name).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, LAASpacing.x2)
                    .frame(minHeight: LAASpacing.minimumTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(rowChrome(id))
                .onHover(perform: hover(id))
                .focused($focusedRow, equals: id)
                .accessibilityIdentifier("laa.chatProject.row.\(project.id.uuidString)")
                Divider()
            }
        }
        .accessibilityIdentifier("laa.chatProject.section")
    }

    private var groupSection: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x2) {
            sectionHeader(LAACopy.chatsGroups)
            if rooms.isEmpty {
                loadNote(snapshot.groupsState, empty: LAACopy.chatsNoGroups)
            } else {
                VStack(spacing: 0) {
                ForEach(rooms) { room in
                    let id = LAAChatsRowID.room(room.roomID)
                    Button { openRoom(room) } label: { roomRow(room, selected: isSelected(id)) }
                        .buttonStyle(LAAListRowStyle())
                        .disabled(snapshot.groupsState == .offline)
                        .accessibilityAddTraits(isSelected(id) ? .isSelected : [])
                        .accessibilityIdentifier("laa.chats.group.\(room.roomID)")
                        .modifier(rowChrome(id))
                        .focused($focusedRow, equals: id)
                        .onHover(perform: hover(id))
                }
                }
                if snapshot.groupsState != .ready { loadNote(snapshot.groupsState, empty: "") }
            }
        }
    }

    private func personRow(_ person: LAAChatsPerson, size: CGFloat, selected: Bool = false) -> some View {
        HStack(spacing: LAASpacing.x3) {
            avatar(profile: person.profile, name: person.name, size: size)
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
                    if unread == 1 { unreadDot(unread) } else { unreadBadge(unread) }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: selection == nil && (person.lastMessage ?? "").isEmpty ? 56 : rowHeight, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var rowHeight: CGFloat { selection == nil ? 64 : 72 }

    /// Every person's 3D in the list, Monet's included.
    static let personAvatarSize: CGFloat = 48

    private func unreadDot(_ count: Int) -> some View {
        Circle().fill(LAAColor.link).frame(width: 8, height: 8)
            .accessibilityLabel(Text(verbatim: LAACopy.chatsUnread(count)))
    }

    /// A count, as the phone's chat lists show one: messages past the read
    /// watermark, or one when only the server's flag is known.
    private func unreadBadge(_ count: Int) -> some View {
        Text(verbatim: count > 99 ? "99+" : String(count))
            .laaTextStyle(.secondary).fontWeight(.semibold)
            .foregroundStyle(.white)
            .padding(.horizontal, LAASpacing.x2)
            .frame(minWidth: 22, minHeight: 22)
            .background(LAAColor.link, in: Capsule())
            .accessibilityLabel(Text(verbatim: LAACopy.chatsUnread(count)))
    }

    private func roomRow(_ room: GroupRoom, selected: Bool = false) -> some View {
        HStack(spacing: LAASpacing.x3) {
            LAAGroupFaces(members: room.members, size: 40)
            VStack(alignment: .leading, spacing: LAASpacing.x1) {
                Text(verbatim: room.name).laaTextStyle(.body)
                    .foregroundStyle(selected ? LAAColor.link : LAAColor.text)
                Text(verbatim: "\(room.members.count)人").laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            }
            Spacer(minLength: LAASpacing.x2)

        }
        .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func avatar(profile: String, name: String, size: CGFloat) -> some View {
        Group {
            if let image = LAAChatsAvatarCache.image(profile: profile) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Text(verbatim: String(name.prefix(1))).laaTextStyle(.body).foregroundStyle(LAAColor.link)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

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

    private var groupUnavailableReason: String {
        snapshot.groupsState == .unsupported ? LAACopy.chatsGroupUnsupported : LAACopy.chatsUnavailable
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
                    .frame(width: size, height: size).background(LAAColor.subtleSurface, in: Circle())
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
private enum LAAChatsAvatarCache {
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
    case person(LAAChatsPerson)
    case room(GroupRoom)
    case project(UUID)
}

/// Mac only: a row's selected and hovered fill. `active` is false on the
/// phone, where the list draws neither, so the row is untouched there.
/// A name and its role on one line. The role shows whole or not at all: a
/// role squeezed by a long name or large text was cut mid-glyph with no
/// ellipsis, and a name never breaks inside a word ("Mone / t").
private struct LAAChatsNameLine<Name: View>: View {
    let role: String?
    @ViewBuilder let name: Name

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if let role {
                HStack(spacing: 6) {
                    name.lineLimit(1).fixedSize()
                    LAARoleBadge(role: role).fixedSize()
                }
            }
            name.lineLimit(1)
        }
    }
}

private struct LAAChatsRowChrome: ViewModifier {
    let active: Bool
    let selected: Bool
    let hovering: Bool

    func body(content: Content) -> some View {
        content.background {
            if active {
                RoundedRectangle(cornerRadius: LAARadius.card)
                    .fill(selected ? LAAColor.selectionFill
                          : (hovering ? LAAColor.subtleSurface.opacity(0.7) : Color.clear))
            }
        }
    }
}
#endif
