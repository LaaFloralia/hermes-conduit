#if LAA_BUILD
import Combine
import LAAKit
import SwiftUI

/// The chrome of a group conversation (owner, 2026-11-29): the heading with
/// the main staff's 3D and the group's name, the member sheet behind it,
/// the composer's addressee and the call picker. The conversation itself is
/// the ordinary Chat on Monet's group conversation.
extension LAACopy.Groups {
    static func headerLabel(_ name: String) -> String { "\(name)、メンバーと設定を表示" }
    static func memberCount(_ count: Int) -> String { "\(count)人" }
    static let newGroup = "New Group"
    static let editGroup = "Group"
    static let addresseeHint = "このメッセージに答える社員を選びます"
    static let callHint = "グループのメンバーを選んで通話します"
    static func contextCount(_ count: Int) -> String { "\(count)/\(LAAGroup.contextLimit)" }
}

// MARK: - Heading

/// The group's heading, laid out as the 1:1 heading (LAAEmployeeHeader):
/// the main staff's 3D on the bar's row and the group's name in the same
/// pill under it. Either opens the member sheet (LAAGroupEditor).
struct LAAGroupHeader: View {
    let group: LAAGroup
    var avatarURL: URL? = nil
    let status: String
    var activity: StaffAvatarActivity = .resting
    var isObscured = false
    var compact = false
    /// The conversation's information page, a row in the member sheet.
    var information: AnyView? = nil
    @EnvironmentObject private var appState: AppState
    @Environment(\.laaClearGlassControls) private var clearGlass
    @State private var showEditor = false

    private var mascotSize: CGFloat {
        compact ? LAAConversationHeaderLayout.compactMascotSize : LAAConversationHeaderLayout.mascotSize
    }
    /// The connection or call status when there is one, else how many are in it.
    private var line: String { status.isEmpty ? LAACopy.Groups.memberCount(group.members.count) : status }

    var body: some View {
        VStack(spacing: 0) {
            Button { showEditor = true } label: {
                StaffAvatarView(profile: group.main, name: group.mainStaff.name, fallbackURL: avatarURL,
                                size: mascotSize, scrolling: showEditor || isObscured, activity: activity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)

            Button { showEditor = true } label: { namePill }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: LAACopy.Groups.headerLabel(group.name)))
                .accessibilityValue(Text(verbatim: line))
                .accessibilityIdentifier("laa.group.header")
        }
        .fixedSize(horizontal: false, vertical: true)
        .sheet(isPresented: $showEditor) {
            LAAGroupEditor(group: group, information: information, onClose: { showEditor = false })
                .environmentObject(appState)
        }
    }

    private var namePill: some View {
        VStack(spacing: 3) {
            Text(verbatim: group.name).laaTextStyle(.body)
                .lineLimit(1).minimumScaleFactor(0.8)
            Text(verbatim: line).laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText).lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: true)
        .modifier(LAAEmployeeHeaderGlass(clear: clearGlass))
        .contentShape(Rectangle())
    }
}

// MARK: - Member sheet

/// Makes (nil) or edits a group: its name, members, main staff and
/// context; deletes the owner's own groups. Saves through Hermes and shows
/// what it saved, never a guess.
struct LAAGroupEditor: View {
    let group: LAAGroup?
    var information: AnyView? = nil
    let onClose: () -> Void
    @EnvironmentObject private var appState: AppState
    @State private var draft: LAAGroupDraft
    @State private var saving = false
    @State private var failure: String?
    @State private var confirmsDelete = false

    init(group: LAAGroup?, onClose: @escaping () -> Void) {
        self.init(group: group, information: nil, onClose: onClose)
    }

    init(group: LAAGroup?, information: AnyView?, onClose: @escaping () -> Void) {
        self.group = group
        self.information = information
        self.onClose = onClose
        _draft = State(initialValue: LAAGroupDraft(group))
    }

    private var store: LAAGroupsStore { LAAGroupsStore.shared }
    private var canSave: Bool {
        guard draft.isValid, !saving else { return false }
        if let group { return draft.changes(group) }
        return true
    }
    private var mainStaff: LAAStaff { LAAStaff(profile: draft.main) ?? .monet }
    private var members: [LAAStaff] { LAAGroup.eligible.filter(draft.contains) }

    var body: some View {
        NavigationStack {
            Form {
                nameSection
                memberSection
                mainSection
                contextSection
                if let information { informationSection(information) }
                if let failure {
                    Section {
                        Text(verbatim: failure).laaTextStyle(.secondary).foregroundStyle(LAAColor.attention)
                    }
                }
                if let group { deleteSection(group) }
            }
            .scrollContentBackground(.hidden)
            .background(LAAColor.background.ignoresSafeArea())
            .navigationTitle(Text(verbatim: group?.name ?? LAACopy.Groups.newGroup))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    LAACloseButton(action: onClose).accessibilityIdentifier("laa.group.editor.close")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button(action: save) {
                            Text(verbatim: group == nil ? LAACopy.Groups.create : LAACopy.Groups.save)
                        }
                        .disabled(!canSave)
                        .accessibilityIdentifier("laa.group.editor.save")
                    }
                }
            }
            .confirmationDialog(Text(verbatim: LAACopy.Groups.deleteTitle), isPresented: $confirmsDelete,
                                titleVisibility: .visible) {
                Button(role: .destructive, action: delete) { Text(verbatim: LAACopy.Groups.delete) }
                Button(role: .cancel) {} label: { Text(verbatim: LAACopy.cancel) }
            } message: {
                Text(verbatim: LAACopy.Groups.deleteNote)
            }
        }
        .tint(LAAColor.link)
        .interactiveDismissDisabled(saving)
        .laaSheetSize(.form)
        .presentationBackground(LAAColor.background)
        .accessibilityIdentifier("laa.group.editor")
    }

    private var nameSection: some View {
        Section {
            TextField(text: $draft.name) { Text(verbatim: LAACopy.Groups.name) }
                .laaTextStyle(.body)
                .onChange(of: draft.name) { _, name in
                    if name.count > LAAGroup.nameLimit { draft.name = String(name.prefix(LAAGroup.nameLimit)) }
                }
                .accessibilityIdentifier("laa.group.editor.name")
        } header: {
            Text(verbatim: LAACopy.Groups.name)
        }
    }

    private var memberSection: some View {
        Section {
            ForEach(LAAGroup.eligible, id: \.self) { staff in
                let profile = LAAGroup.profile(staff)
                let selected = draft.contains(staff)
                Button { draft.toggle(staff) } label: {
                    HStack(spacing: LAASpacing.x3) {
                        LAAGroupAvatar(profile: profile, name: staff.name, size: LAASpace.s32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: LAAChatPerson.name(staff.name))
                                .laaTextStyle(.body).foregroundStyle(LAAColor.text)
                            Text(verbatim: staff.role)
                                .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: LAASpacing.x2)
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(selected ? LAAColor.link : LAAColor.secondaryText)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: LAASpacing.minimumTouchTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                // The last member stays (LAAGroupDraft.toggle).
                .disabled(saving || (selected && members.count == 1))
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("laa.group.editor.member.\(profile)")
            }
        } header: {
            Text(verbatim: LAACopy.Groups.members)
        }
    }

    private var mainSection: some View {
        Section {
            Picker(selection: Binding(get: { mainStaff }, set: { draft.setMain($0) })) {
                ForEach(members, id: \.self) { staff in
                    Text(verbatim: LAAChatPerson.name(staff.name)).tag(staff)
                }
            } label: {
                Text(verbatim: LAACopy.Groups.main)
            }
            .pickerStyle(.menu)
            .disabled(saving)
            .accessibilityIdentifier("laa.group.editor.main")
        } footer: {
            Text(verbatim: LAACopy.Groups.mainNote).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
        }
    }

    private var contextSection: some View {
        Section {
            TextEditor(text: $draft.context)
                .laaTextStyle(.body)
                .frame(minHeight: LAASpace.s96)
                .scrollContentBackground(.hidden)
                .onChange(of: draft.context) { _, context in
                    if context.count > LAAGroup.contextLimit {
                        draft.context = String(context.prefix(LAAGroup.contextLimit))
                    }
                }
                .disabled(saving)
                .accessibilityLabel(Text(verbatim: LAACopy.Groups.context))
                .accessibilityIdentifier("laa.group.editor.context")
        } header: {
            Text(verbatim: LAACopy.Groups.context)
        } footer: {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: LAACopy.Groups.contextNote)
                Spacer(minLength: LAASpacing.x2)
                Text(verbatim: LAACopy.Groups.contextCount(draft.context.count)).monospacedDigit()
            }
            .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
        }
    }

    private func informationSection(_ information: AnyView) -> some View {
        Section {
            NavigationLink {
                information
                    .environment(\.laaDismissConversationInfo, onClose)
                    .navigationTitle(Text(verbatim: LAACopy.conversationInfo))
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: LAACopy.conversationInfo).laaTextStyle(.body).foregroundStyle(LAAColor.text)
                    Text(verbatim: LAACopy.conversationInfoContents)
                        .laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
                }
            }
            .accessibilityIdentifier("laa.group.editor.conversation")
        }
    }

    @ViewBuilder private func deleteSection(_ group: LAAGroup) -> some View {
        Section {
            if group.deletable {
                Button(role: .destructive) { confirmsDelete = true } label: {
                    Text(verbatim: LAACopy.Groups.delete).foregroundStyle(LAAColor.attention)
                }
                .disabled(saving)
                .accessibilityIdentifier("laa.group.editor.delete")
            } else {
                Text(verbatim: LAACopy.Groups.fixed).laaTextStyle(.secondary).foregroundStyle(LAAColor.secondaryText)
            }
        }
    }

    private func save() {
        guard canSave else { return }
        guard let client = appState.client, let dashboardID = appState.activeDashboardID else {
            failure = LAACopy.Groups.saveFailed
            return
        }
        let id = group?.id
        let draft = draft
        saving = true
        failure = nil
        Task { @MainActor in
            defer { saving = false }
            do {
                let saved = try await store.save(client, dashboardID: dashboardID, id: id, draft: draft)
                onClose()
                if id == nil { appState.laaOpenGroup(saved) }
            } catch {
                failure = LAAGroupsFailure.message(error)
            }
        }
    }

    private func delete() {
        guard let group, group.deletable, !saving else { return }
        guard let client = appState.client, let dashboardID = appState.activeDashboardID else {
            failure = LAACopy.Groups.saveFailed
            return
        }
        let wasOpen = appState.laaActiveGroup?.id == group.id
        saving = true
        failure = nil
        Task { @MainActor in
            defer { saving = false }
            do {
                try await store.delete(client, dashboardID: dashboardID, id: group.id)
                onClose()
                // The archived conversation stays readable, but the open
                // chat goes back to All Staff rather than a group that is gone.
                if wasOpen { appState.laaOpenGroup(id: LAAGroup.allStaffID) }
            } catch {
                failure = LAAGroupsFailure.message(error)
            }
        }
    }
}

/// A staff member's still face, as the Chat list draws it.
struct LAAGroupAvatar: View {
    let profile: String
    let name: String
    let size: CGFloat

    var body: some View {
        Group {
            if let image = LAAChatsAvatarCache.image(profile: profile) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Text(verbatim: String(name.prefix(1))).laaTextStyle(.body).foregroundStyle(LAAColor.link)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

/// A menu draws only text and plain images, so each face is rendered once
/// into a small image (as LAAHarnessMark.menuImage does).
@MainActor
enum LAAGroupMenuAvatar {
    private static var images: [String: Image] = [:]

    static func image(_ staff: LAAStaff) -> Image {
        let profile = LAAGroup.profile(staff)
        if let cached = images[profile] { return cached }
        let renderer = ImageRenderer(content: LAAGroupAvatar(profile: profile, name: staff.name, size: LAASpace.s24))
        renderer.scale = 3
        guard let image = renderer.uiImage?.withRenderingMode(.alwaysOriginal) else {
            return Image(systemName: "person.crop.circle")
        }
        let made = Image(uiImage: image).renderingMode(.original)
        images[profile] = made
        return made
    }
}

// MARK: - Composer

/// The composer's runtime slot: whom the message is for in a group, the
/// model and effort in a 1:1 chat (a member's model is set in its 1:1 chat
/// and applies in every group). Observes the groups and the two session
/// values it needs, never the whole AppState.
struct LAAComposerRuntimeSlot: View {
    let appState: AppState
    @ObservedObject private var groups = LAAGroupsStore.shared
    @State private var sessionID: String?
    @State private var identityIDs: Set<String>

    init(appState: AppState) {
        self.appState = appState
        _sessionID = State(initialValue: appState.activeSessionId)
        _identityIDs = State(initialValue: appState.activeChatScrollSessionIdentity.equivalentSessionIDs)
    }

    private var group: LAAGroup? {
        var ids = identityIDs
        if let sessionID { ids.insert(sessionID) }
        return groups.group(forSessionIDs: ids)
    }

    var body: some View {
        Group {
            if let group {
                LAAGroupAddresseePicker(group: group)
            } else {
                LAAChatModelPickers(appState: appState)
            }
        }
        .onReceive(appState.$activeSessionId.removeDuplicates()) { sessionID = $0 }
        .onReceive(appState.$activeChatScrollSessionIdentity.map(\.equivalentSessionIDs).removeDuplicates()) {
            identityIDs = $0
        }
    }
}

/// 宛先 + the addressee's face and name in the composer's capsule, opening
/// the members. Always shown in a group; the pick goes back to the main
/// staff on opening the group and after each send (LAAGroupsStore).
struct LAAGroupAddresseePicker: View {
    let group: LAAGroup
    @ObservedObject private var store = LAAGroupsStore.shared

    /// The model capsule's own metrics (LAAPickerMetrics in
    /// LAAModelEffortPicker.swift, private there), so the capsules in the
    /// composer row read and press alike. Keep the two in step.
    private enum Metrics {
        static let height: CGFloat = 36
        static let radius: CGFloat = 18
        static let face: CGFloat = 22
    }

    private var current: String { store.addressee(in: group) }
    private var currentStaff: LAAStaff { LAAStaff(profile: current) ?? group.mainStaff }
    private var currentName: String { LAAChatPerson.name(currentStaff.name) }

    var body: some View {
        Menu {
            Section {
                ForEach(group.memberStaff, id: \.self) { staff in
                    let profile = LAAGroup.profile(staff)
                    Toggle(isOn: Binding(get: { profile == current },
                                         set: { if $0 { store.pick(profile, in: group) } })) {
                        Label {
                            Text(verbatim: LAAChatPerson.name(staff.name))
                        } icon: {
                            LAAGroupMenuAvatar.image(staff)
                        }
                    }
                    .accessibilityIdentifier("composer.group.addressee.\(profile)")
                }
            } header: {
                Text(verbatim: LAACopy.Groups.addressee)
            }
        } label: {
            capsule
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(Text(verbatim: LAACopy.Groups.addressee))
        .accessibilityValue(Text(verbatim: currentName))
        .accessibilityHint(Text(verbatim: LAACopy.Groups.addresseeHint))
        .accessibilityIdentifier("composer.group.addressee")
    }

    private var capsule: some View {
        HStack(spacing: 6) {
            Text(verbatim: LAACopy.Groups.addressee).foregroundStyle(LAAColor.secondaryText)
            LAAGroupAvatar(profile: LAAGroup.profile(currentStaff), name: currentStaff.name, size: Metrics.face)
            Text(verbatim: currentName)
                .foregroundStyle(LAAColor.text)
                .fontWeight(.semibold)
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 12, weight: .semibold))
                .scaleEffect(10.0 / 12.0)
                .foregroundStyle(LAAColor.secondaryText)
                .accessibilityHidden(true)
        }
        .laaTextStyle(.secondary)
        .padding(.leading, LAASpacing.x3)
        .padding(.trailing, LAASpacing.x3)
        .frame(minHeight: Metrics.height)
        .contentShape(Capsule())
        .laaGlassSelection(step: .plain, motion: .live(nil), cornerRadius: Metrics.radius)
    }
}

// MARK: - Call

/// A group's call button: the 1:1 call button's glass, opening the members
/// who can be called; the choice starts that member's own call.
struct LAAGroupCallMenu: View {
    let group: LAAGroup
    let reason: String?
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Menu {
            Section {
                ForEach(group.callable, id: \.self) { staff in
                    let profile = LAAGroup.profile(staff)
                    Button { call(staff) } label: {
                        Label {
                            Text(verbatim: LAAChatPerson.name(staff.name))
                        } icon: {
                            LAAGroupMenuAvatar.image(staff)
                        }
                    }
                    .accessibilityIdentifier("laa.group.call.\(profile)")
                }
            } header: {
                Text(verbatim: LAACopy.Groups.call)
            }
        } label: {
            LAACompactGlassIcon(icon: .call)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .disabled(reason != nil || group.callable.isEmpty)
        .accessibilityLabel(Text(verbatim: "Call"))
        .accessibilityHint(Text(verbatim: reason ?? LAACopy.Groups.callHint))
        .accessibilityIdentifier("laa.group.call")
    }

    /// The member's 1:1 call, the way the Chat list starts one.
    private func call(_ staff: LAAStaff) {
        guard let dashboard = appState.activeDashboardID,
              let link = WidgetLaunchLink(action: .talk,
                                          workspace: WidgetWorkspaceID(dashboardID: dashboard,
                                                                       profile: LAAGroup.profile(staff)),
                                          reference: nil) else { return }
        _ = appState.routeWidgetLaunchURL(link.url)
    }
}
#endif
