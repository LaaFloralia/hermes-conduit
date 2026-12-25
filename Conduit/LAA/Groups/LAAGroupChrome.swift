#if LAA_BUILD
import Combine
import LAAKit
import SwiftUI
import UIKit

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

/// Shares live horizontal drag displacement between the navigation bar's
/// `.principal` touch proxy (`LAAGroupHeaderSwitchTargets`) and the visible
/// `LAAGroupHeader` carousel beneath it so iPhone swipes track the finger.
@MainActor
final class LAAGroupHeaderDragState: ObservableObject {
    static let shared = LAAGroupHeaderDragState()

    @Published private(set) var activeGroupID: String?
    @Published private(set) var offset: CGFloat = 0

    func offset(for groupID: String) -> CGFloat {
        activeGroupID == groupID ? offset : 0
    }

    func update(groupID: String, translation: CGSize, reduceMotion: Bool) {
        guard !reduceMotion else { return }
        let dx = translation.width
        let dy = translation.height
        guard abs(dx) > abs(dy) || (activeGroupID == groupID && offset != 0) else { return }
        activeGroupID = groupID
        offset = max(-36, min(36, dx))
    }

    func end(groupID: String, reduceMotion: Bool) {
        guard activeGroupID == groupID else { return }
        let reset = {
            self.offset = 0
            self.activeGroupID = nil
        }
        if reduceMotion || offset == 0 {
            reset()
        } else {
            withAnimation(LAAGlassMotion.spring(.bar, reduceMotion: reduceMotion), reset)
        }
    }
}

/// The group's heading: a swipeable 3D mascot stage (the current addressee or
/// All Staff showcase in front with 1 neighboring member peeking faintly on
/// each side) above the group's name pill. Swiping horizontally or tapping a
/// side neighbor switches the member; All Staff's showcase is presentation-only
/// across all 12 seated staff, while other groups switch the addressee.
/// Tapping the name pill opens the member sheet (LAAGroupEditor).
struct LAAGroupHeader: View {
    let group: LAAGroup
    var avatarURL: URL? = nil
    let status: String
    var activity: StaffAvatarActivity = .resting
    var motionState: LAAStaffMotionState? = nil
    var activeSpeaker: String? = nil
    var working: LAAWorkingStatus? = nil
    var isObscured = false
    var compact = false
    /// The conversation's information page, a row in the member sheet.
    var information: AnyView? = nil
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var groups = LAAGroupsStore.shared
    @ObservedObject private var dragState = LAAGroupHeaderDragState.shared
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var showEditor = false
    @GestureState private var isDragging = false

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    private var dragOffset: CGFloat { dragState.offset(for: group.id) }
    private var canSwipe: Bool { group.isAllStaff || group.memberStaff.count > 1 }

    struct HeaderTitle: Equatable {
        let primary: String
        let role: String?
    }

    /// Resolves the top header pill's primary text and optional role label.
    /// In All Staff, shows the currently selected/displayed staff member's name
    /// beside their canonical `LAAStaff.role` instead of fixed "All Staff".
    /// Custom and scheduled (routines) groups keep their group name unchanged.
    static func headerTitle(isAllStaff: Bool, groupName: String, staff: LAAStaff, profile: String? = nil) -> HeaderTitle {
        if isAllStaff {
            let resolvedProfile = profile ?? LAAGroup.profile(staff)
            let role = LAAChatPerson.role(profile: resolvedProfile, name: staff.name) ?? staff.role
            return HeaderTitle(primary: LAAChatPerson.name(staff.name), role: role)
        }
        return HeaderTitle(primary: groupName, role: nil)
    }

    static func accessibilitySummary(isAllStaff: Bool, groupName: String, staff: LAAStaff,
                                     statusLine: String?, profile: String? = nil) -> (label: String, value: String) {
        let title = headerTitle(isAllStaff: isAllStaff, groupName: groupName, staff: staff, profile: profile)
        if let role = title.role, !role.isEmpty {
            return (
                label: LAACopy.Groups.headerLabel("\(title.primary)（\(role)）"),
                value: statusLine ?? "\(title.primary) · \(role)"
            )
        }
        return (
            label: LAACopy.Groups.headerLabel(groupName),
            value: statusLine ?? LAAChatPerson.name(staff.name)
        )
    }

    /// Preserve the familiar opening sequence, but derive membership from
    /// the full local roster, independent of an offline/stale group listing.
    static let allStaffShowcaseProfiles: [String] = {
        let leading: [LAAStaff] = [.monet, .cro, .design, .cto]
        let roster = LAAGroup.eligible
        return (leading.filter(roster.contains) + roster.filter { !leading.contains($0) }).map(LAAGroup.profile)
    }()

    /// Default All Staff top 3D showcase character (owner, 2026-12-06: fup_373b92b7bb74).
    /// Presentation-only; All Staff chairing and message addressee routing stay
    /// on Monet (`LAAGroup.main` / `LAAGroupsStore.addressee(in:)`).
    static let defaultAllStaffShowcaseProfile: String = LAAGroup.profile(.cro)

    /// Legacy `@AppStorage` key that defaulted to Monet prior to 2026-12-06.
    static let legacyAllStaffShowcaseStorageKey = "laa.allStaff.headerShowcaseProfile"

    /// Versioned `@AppStorage` key (v2) so existing devices with `"laa-monet"`
    /// persisted under the legacy key land cleanly on Shannon (`laa-cro`).
    static let allStaffShowcaseStorageKey = "laa.allStaff.headerShowcaseProfile.v2"

    static func normalizedShowcaseProfile(_ profile: String) -> String {
        let lower = profile.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allStaffShowcaseProfiles.first { $0 == lower } ?? defaultAllStaffShowcaseProfile
    }

    static func resolvedShowcaseProfile(in defaults: UserDefaults) -> String {
        let raw = defaults.string(forKey: allStaffShowcaseStorageKey) ?? defaultAllStaffShowcaseProfile
        return normalizedShowcaseProfile(raw)
    }

    static func nextShowcaseProfile(from current: String, offset: Int) -> String {
        let list = allStaffShowcaseProfiles
        let resolved = normalizedShowcaseProfile(current)
        guard let idx = list.firstIndex(of: resolved), !list.isEmpty else { return defaultAllStaffShowcaseProfile }
        let nextIdx = ((idx + offset) % list.count + list.count) % list.count
        return list[nextIdx]
    }

    /// Resolves a completed horizontal swipe across the compact 3D carousel into
    /// a single-step offset (`+1` = next / swipe left, `-1` = previous / swipe right,
    /// `0` = vertical drag, reversed pull, or insufficient horizontal travel).
    static func swipeStep(
        translation: CGSize,
        predictedEndWidth: CGFloat,
        layoutDirection: LayoutDirection = .leftToRight
    ) -> Int {
        let dx = translation.width
        let dy = translation.height
        guard abs(dx) > abs(dy), abs(dx) >= 12 else { return 0 }
        let sameDirectionPredicted: CGFloat = (dx < 0 && predictedEndWidth < 0) || (dx > 0 && predictedEndWidth > 0)
            ? abs(predictedEndWidth)
            : 0
        guard max(abs(dx), sameDirectionPredicted) >= 24 else { return 0 }
        let rawStep = dx < 0 ? 1 : -1
        return layoutDirection == .rightToLeft ? -rawStep : rawStep
    }

    @AppStorage(LAAGroupHeader.allStaffShowcaseStorageKey)
    private var storedShowcaseProfile = LAAGroupHeader.defaultAllStaffShowcaseProfile

    private var mascotSize: CGFloat {
        compact ? LAAConversationHeaderLayout.compactMascotSize : LAAConversationHeaderLayout.mascotSize
    }
    private var nameOverlap: CGFloat {
        LAAConversationHeaderLayout.nameOverlap(compact: compact)
    }
    /// In its own row the side buttons, not toolbar proxies, are the hit
    /// targets. Keep the small art but give each its own unscaled 44 pt slot.
    struct Stage {
        let size: CGFloat
        let separate: Bool
        var side: CGFloat { separate ? LAAConversationHeaderLayout.controlHeight : size * 0.56 }
        var offset: CGFloat { separate ? (size + side) / 2 : size * 0.52 }
        var width: CGFloat { separate ? size + 2 * side : size * 1.75 }
    }
    private var stage: Stage {
        Stage(size: mascotSize, separate: LAAConversationHeaderLayout.separateRow(compact: compact, desktop: desktop))
    }

    private func sideArt(_ staff: LAAStaff) -> some View {
        LAAStaffStill(staff: staff, size: mascotSize * 0.56)
            .scaleEffect(0.75)
            .frame(width: stage.side, height: stage.side)
            .contentShape(Rectangle())
    }
    private var current: String { groups.addressee(in: group) }
    private var currentStaff: LAAStaff { LAAStaff(profile: current) ?? group.mainStaff }
    private var currentName: String { LAAChatPerson.name(currentStaff.name) }
    private var isLiveSpeaking: Bool { activity == .lively || activeSpeaker != nil }
    private var showcaseProfile: String { Self.normalizedShowcaseProfile(storedShowcaseProfile) }
    private var displayedProfile: String {
        if group.isAllStaff {
            return showcaseProfile
        }
        if isLiveSpeaking, let activeSpeaker, !activeSpeaker.isEmpty {
            return activeSpeaker
        }
        return current
    }
    private var displayedStaff: LAAStaff { LAAStaff(profile: displayedProfile) ?? currentStaff }
    private var displayedName: String { LAAChatPerson.name(displayedStaff.name) }
    private var resolvedMotionState: LAAStaffMotionState? {
        guard isLiveSpeaking else { return motionState }
        if let motionState, motionState != .idle { return motionState }
        return .thinking
    }
    private var prevProfile: String? {
        if group.isAllStaff {
            return Self.nextShowcaseProfile(from: showcaseProfile, offset: -1)
        }
        guard group.memberStaff.count >= 3 else { return nil }
        return LAAGroupAddresseeSelection.profile(movingFrom: displayedProfile, offset: -1, in: group)
    }
    private var nextProfile: String? {
        if group.isAllStaff {
            return Self.nextShowcaseProfile(from: showcaseProfile, offset: 1)
        }
        return LAAGroupAddresseeSelection.profile(movingFrom: displayedProfile, offset: 1, in: group)
    }
    /// The pill's second line: the connection or call status when there is
    /// one. An idle All Staff shows its name alone on one line (owner,
    /// 2026-12-06: 「Monet・9人」を消す); a custom group keeps its addressee
    /// and member count.
    static func subtitle(status: String, isAllStaff: Bool, addresseeName: String, memberCount: Int) -> String? {
        if !status.isEmpty { return status }
        if isAllStaff { return nil }
        return "@\(addresseeName) · \(LAACopy.Groups.memberCount(memberCount))"
    }

    private var line: String? {
        Self.subtitle(status: status, isAllStaff: group.isAllStaff, addresseeName: currentName,
                      memberCount: group.members.count)
    }

    private var resolvedTitle: HeaderTitle {
        Self.headerTitle(isAllStaff: group.isAllStaff, groupName: group.displayName,
                         staff: displayedStaff, profile: displayedProfile)
    }

    private var accessibilityText: (label: String, value: String) {
        Self.accessibilitySummary(isAllStaff: group.isAllStaff, groupName: group.displayName,
                                  staff: displayedStaff, statusLine: line, profile: displayedProfile)
    }

    var body: some View {
        VStack(spacing: -nameOverlap) {
            carouselStage
                .zIndex(1)

            LAAConversationHeaderPill(working: working, obscured: showEditor || isObscured,
                                      label: accessibilityText.label, value: accessibilityText.value,
                                      identifier: "laa.group.header", action: { showEditor = true }) {
                namePill
            }
            .zIndex(0)
        }
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
        .laaSwipeNavigationExcluded()
        .highPriorityGesture(
            DragGesture(minimumDistance: 12)
                .updating($isDragging) { _, state, _ in state = true }
                .onChanged { value in
                    guard canSwipe else { return }
                    dragState.update(groupID: group.id, translation: value.translation, reduceMotion: reduceMotion)
                }
                .onEnded { value in
                    dragState.end(groupID: group.id, reduceMotion: reduceMotion)
                    guard canSwipe else { return }
                    let step = Self.swipeStep(
                        translation: value.translation,
                        predictedEndWidth: value.predictedEndTranslation.width,
                        layoutDirection: layoutDirection
                    )
                    if step != 0 { moveHeaderProfile(step) }
                }
        )
        .onChange(of: isDragging) { _, active in
            // A system cancellation need not deliver onEnded.
            if !active { dragState.end(groupID: group.id, reduceMotion: reduceMotion) }
        }
        .sheet(isPresented: $showEditor) {
            LAAGroupEditor(group: group, information: information, onClose: { showEditor = false })
                .environmentObject(appState)
        }
    }

    private var carouselStage: some View {
        ZStack {
            if let prevProfile, let prevStaff = LAAStaff(profile: prevProfile) {
                Button { selectHeaderProfile(prevProfile) } label: {
                    sideArt(prevStaff)
                }
                .buttonStyle(.plain)
                .opacity(0.32)
                .offset(x: -stage.offset + dragOffset * 0.35)
                .zIndex(1)
                .accessibilityLabel(Text(verbatim: "\(LAAChatPerson.name(prevStaff.name)) に切り替え"))
                .accessibilityIdentifier("laa.group.header.prev")
            }

            if let nextProfile, let nextStaff = LAAStaff(profile: nextProfile) {
                Button { selectHeaderProfile(nextProfile) } label: {
                    sideArt(nextStaff)
                }
                .buttonStyle(.plain)
                .opacity(0.32)
                .offset(x: stage.offset + dragOffset * 0.35)
                .zIndex(1)
                .accessibilityLabel(Text(verbatim: "\(LAAChatPerson.name(nextStaff.name)) に切り替え"))
                .accessibilityIdentifier("laa.group.header.next")
            }

            Button {
                if group.isAllStaff {
                    moveHeaderProfile(1)
                } else {
                    showEditor = true
                }
            } label: {
                // Single center slot without `.id(displayedProfile)` so switching
                // among staff reuses the existing player/view.
                LAAHeaderAvatar(profile: displayedProfile, name: displayedStaff.name,
                                fallbackURL: appState.profileAvatarURL(for: displayedProfile) ?? avatarURL,
                                size: mascotSize, motion: resolvedMotionState ?? activity.motionState,
                                obscured: showEditor || isObscured)
                    .contentShape(LAAHeaderMascotHitShape(bottomInset: nameOverlap))
            }
            .buttonStyle(.plain)
            .contentShape(LAAHeaderMascotHitShape(bottomInset: nameOverlap))
            .offset(x: dragOffset * 0.55)
            .zIndex(2)
            .accessibilityHidden(true)
        }
        .frame(minWidth: stage.width, minHeight: mascotSize)
        .contentShape(LAAHeaderMascotHitShape(bottomInset: nameOverlap))
        // DEBUG UI-test fixture only: which view a touch on the stage reaches.
        .laaFixtureHitProbe()
    }

    private func moveHeaderProfile(_ offset: Int) {
        if group.isAllStaff {
            selectHeaderProfile(Self.nextShowcaseProfile(from: showcaseProfile, offset: offset))
            return
        }
        guard let next = LAAGroupAddresseeSelection.profile(movingFrom: current, offset: offset, in: group) else { return }
        selectHeaderProfile(next)
    }

    private func selectHeaderProfile(_ profile: String) {
        Haptics.selection()
        let apply = {
            if group.isAllStaff {
                // Decoupled: never mutates `groups.addressee(in: group)`.
                storedShowcaseProfile = Self.normalizedShowcaseProfile(profile)
            } else {
                groups.pick(profile, in: group)
            }
        }
        if reduceMotion {
            apply()
        } else {
            withAnimation(LAAGlassMotion.spring(.bar, reduceMotion: reduceMotion), apply)
        }
    }

    private var namePill: some View {
        VStack(spacing: 3) {
            if let role = resolvedTitle.role, !role.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: resolvedTitle.primary)
                        .laaTextStyle(.body)
                        .foregroundStyle(LAAColor.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .layoutPriority(1)
                    Text(verbatim: role)
                        .laaTextStyle(.note)
                        .foregroundStyle(LAAColor.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .truncationMode(.tail)
                }
            } else {
                Text(verbatim: resolvedTitle.primary)
                    .laaTextStyle(.body)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            if let line {
                Text(verbatim: line).laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText).lineLimit(1)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The heading's carousel rises into the navigation bar's row, and the bar
/// takes every touch there, so the stage's own buttons never got a tap
/// (req_63329dfc28ba: the bar's hitTest returned NavigationBarContentView,
/// and below the bar the transcript's scroll view, never the stage). This
/// sits in the bar's principal slot over the stage and does what the stage's
/// buttons do: the side mascots switch, and on All Staff the center does
/// what its tap does there (the next member). Only touches: VoiceOver keeps
/// the stage's labelled buttons, so this stays out of accessibility.
struct LAAGroupHeaderSwitchTargets: View {
    enum Metrics {
        static let mascotSize: CGFloat = LAAConversationHeaderLayout.mascotSize
        static let stageWidth: CGFloat = mascotSize * 1.75
        /// Narrower center tap zone (~73% of 82pt frame) so both peeking side
        /// mascots (centered at ±42.64pt) sit squarely inside their prev/next targets.
        static let centerTapWidth: CGFloat = 60
        static let sideTapWidth: CGFloat = (stageWidth - centerTapWidth) / 2
    }

    let group: LAAGroup
    @ObservedObject private var groups = LAAGroupsStore.shared
    @Environment(\.laaDesktop) private var laaDesktop
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.layoutDirection) private var layoutDirection
    @AppStorage(LAAGroupHeader.allStaffShowcaseStorageKey)
    private var storedShowcaseProfile = LAAGroupHeader.defaultAllStaffShowcaseProfile
    @GestureState private var isDragging = false

    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }
    private var canSwipe: Bool { group.isAllStaff || group.memberStaff.count > 1 }

    var body: some View {
        // Where the heading has its own row (Mac, accessibility text) the
        // stage is not under the bar.
        if !LAAConversationHeaderLayout.separateRow(compact: dynamicTypeSize.isAccessibilitySize, desktop: laaDesktop) {
            HStack(spacing: 0) {
                target(offset: hasPrevious ? -1 : nil).frame(width: Metrics.sideTapWidth)
                target(offset: group.isAllStaff ? 1 : nil).frame(width: Metrics.centerTapWidth)
                target(offset: 1).frame(width: Metrics.sideTapWidth)
            }
            .frame(width: Metrics.stageWidth, height: LAAConversationHeaderLayout.controlHeight)
            .contentShape(Rectangle())
            .laaSwipeNavigationExcluded()
            .highPriorityGesture(
                DragGesture(minimumDistance: 12)
                    .updating($isDragging) { _, state, _ in state = true }
                    .onChanged { value in
                        guard canSwipe else { return }
                        LAAGroupHeaderDragState.shared.update(
                            groupID: group.id,
                            translation: value.translation,
                            reduceMotion: reduceMotion
                        )
                    }
                    .onEnded { value in
                        LAAGroupHeaderDragState.shared.end(groupID: group.id, reduceMotion: reduceMotion)
                        guard canSwipe else { return }
                        let step = LAAGroupHeader.swipeStep(
                            translation: value.translation,
                            predictedEndWidth: value.predictedEndTranslation.width,
                            layoutDirection: layoutDirection
                        )
                        if step != 0 { move(step) }
                    }
            )
            .onChange(of: isDragging) { _, active in
                if !active {
                    LAAGroupHeaderDragState.shared.end(groupID: group.id, reduceMotion: reduceMotion)
                }
            }
            .accessibilityHidden(true)
        }
    }

    private var hasPrevious: Bool { group.isAllStaff || group.memberStaff.count >= 3 }

    @ViewBuilder private func target(offset: Int?) -> some View {
        if let offset {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { move(offset) }
        } else {
            Color.clear
        }
    }

    private func move(_ offset: Int) {
        if group.isAllStaff {
            let next = LAAGroupHeader.nextShowcaseProfile(from: storedShowcaseProfile, offset: offset)
            Haptics.selection()
            if reduceMotion {
                storedShowcaseProfile = next
            } else {
                withAnimation(LAAGlassMotion.spring(.bar, reduceMotion: reduceMotion)) { storedShowcaseProfile = next }
            }
            return
        }
        guard let next = LAAGroupAddresseeSelection.profile(movingFrom: groups.addressee(in: group),
                                                           offset: offset, in: group) else { return }
        Haptics.selection()
        if reduceMotion {
            groups.pick(next, in: group)
        } else {
            withAnimation(LAAGlassMotion.spring(.bar, reduceMotion: reduceMotion)) { groups.pick(next, in: group) }
        }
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
            .navigationTitle(Text(verbatim: group?.displayName ?? LAACopy.Groups.newGroup))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                LAAChromeToolbarItem(placement: .cancellationAction) {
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
                .laaInputTextFont()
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
                .laaInputTextFont()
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
                LAAGroupAddresseePicker(group: group, dashboardID: appState.activeDashboardID, appState: appState)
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

/// Circular addressee movement for the group composer's horizontal swipe.
/// Pure and tiny on purpose: the gesture only chooses an offset, and this
/// keeps the pick inside the group's member order.
enum LAAGroupAddresseeSelection {
    static func profile(movingFrom current: String, offset: Int, in group: LAAGroup) -> String? {
        let staff = group.memberStaff
        guard staff.count > 1, offset != 0 else { return nil }
        let profiles = staff.map(LAAGroup.profile)
        let index = profiles.firstIndex(of: current) ?? 0
        let count = profiles.count
        let next = (index + offset % count + count) % count
        return profiles[next]
    }
}

/// The composer's group control: a swipeable staff carousel (the chosen
/// employee in front, the neighbours faint at its sides) beside that
/// employee's interactive model and effort pickers.
struct LAAGroupAddresseePicker: View {
    let group: LAAGroup
    let dashboardID: UUID?
    let appState: AppState
    @ObservedObject private var store = LAAGroupsStore.shared

    private enum Metrics {
        static let height: CGFloat = 36
        static let radius: CGFloat = 18
        static let face: CGFloat = 22
        static let sideFace: CGFloat = 17
    }

    private var current: String { store.addressee(in: group) }
    private var currentStaff: LAAStaff { LAAStaff(profile: current) ?? group.mainStaff }
    private var currentName: String { LAAChatPerson.name(currentStaff.name) }
    private var staff: [LAAStaff] { group.memberStaff }

    var body: some View {
        LAAWrapRow {
            selector
            LAAGroupEmployeeModelPickers(profile: current, dashboardID: dashboardID, appState: appState)
        }
    }

    /// A tap still opens the complete member menu; a horizontal drag moves
    /// the carousel without opening it. The side faces are the previous and
    /// next members in the group's fixed staff order.
    private var selector: some View {
        Menu {
            Section {
                ForEach(staff, id: \.self) { member in
                    let profile = LAAGroup.profile(member)
                    Toggle(isOn: Binding(get: { profile == current },
                                         set: { if $0 { store.pick(profile, in: group) } })) {
                        Label {
                            Text(verbatim: LAAChatPerson.name(member.name))
                        } icon: {
                            LAAGroupMenuAvatar.image(member)
                        }
                    }
                    .accessibilityIdentifier("composer.group.addressee.\(profile)")
                }
            } header: {
                Text(verbatim: LAACopy.Groups.addressee)
            }
        } label: {
            carousel
                .contentShape(Capsule())
                .laaSwipeNavigationExcluded()
                .gesture(DragGesture(minimumDistance: 10).onEnded { value in
                    let width = value.predictedEndTranslation.width
                    if width <= -18 { move(1) } else if width >= 18 { move(-1) }
                })
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityLabel(Text(verbatim: LAACopy.Groups.addressee))
        .accessibilityValue(Text(verbatim: currentName))
        .accessibilityHint(Text(verbatim: LAACopy.Groups.addresseeHint))
        .accessibilityIdentifier("composer.group.addressee")
    }

    /// Single-staff pill showing only the currently selected recipient (no
    /// left/right peeking neighbor faces; owner 2026-12-05).
    private var carousel: some View {
        HStack(spacing: 6) {
            LAAGroupAvatar(profile: LAAGroup.profile(currentStaff), name: currentStaff.name, size: Metrics.face)
            Text(verbatim: currentName)
                .foregroundStyle(LAAColor.text)
                .fontWeight(.semibold)
                .lineLimit(1)
                .fixedSize()
        }
        .laaTextStyle(.secondary)
        .padding(.horizontal, LAASpacing.x3)
        .frame(minHeight: Metrics.height)
        .laaGlassSelection(step: .plain, motion: .live(nil), cornerRadius: Metrics.radius)
    }

    private func move(_ offset: Int) {
        guard let next = LAAGroupAddresseeSelection.profile(movingFrom: current, offset: offset, in: group) else { return }
        Haptics.selection()
        store.pick(next, in: group)
    }
}

/// Interactive Model & Effort pickers for the currently selected addressee in
/// a group composer: Monet delegates directly to `LAAChatModelPickers`, while
/// any other member loads/updates its runtime via `laa.groups.member_options`
/// and `laa.groups.set_runtime` (keeping `LAAChatRuntimeCache` in sync).
struct LAAGroupEmployeeModelPickers: View {
    let profile: String
    let dashboardID: UUID?
    let appState: AppState

    var body: some View {
        if profile == LAAGroup.monet {
            LAAChatModelPickers(appState: appState)
        } else {
            LAAGroupMemberRuntimePickers(profile: profile, dashboardID: dashboardID, appState: appState)
        }
    }
}

private struct LAAGroupMemberRuntimePickers: View {
    let profile: String
    let dashboardID: UUID?
    let appState: AppState
    @ObservedObject private var groups = LAAGroupsStore.shared

    @State private var optionsByProfile: [String: LAAGroupMemberOptionsResult] = [:]
    @State private var loadedClientByProfile: [String: ObjectIdentifier] = [:]
    @State private var loadingProfile: String?
    @State private var failedProfiles: Set<String> = []
    @State private var switching = false
    @State private var writingEffort = false
    @State private var connected = false
    @State private var cachedRecord: LAAChatRuntimeCache.Record?
    @State private var allowListRevision = 0

    private var listingRuntime: LAAGroupMemberRuntime? { groups.listing?.runtime[profile] }
    private var currentOptions: LAAGroupMemberOptionsResult? { optionsByProfile[profile] }

    private var activeModel: String? {
        currentOptions?.model ?? listingRuntime?.model ?? cachedRecord?.model
    }
    private var activeProvider: String? {
        currentOptions?.provider ?? listingRuntime?.provider ?? cachedRecord?.provider
    }
    private var activeEffort: String? {
        currentOptions?.effort ?? listingRuntime?.effort ?? cachedRecord?.effort
    }

    private var shown: LAAChatRuntime.Shown {
        LAAChatRuntime.Shown(
            model: activeModel,
            provider: activeProvider,
            effort: activeEffort,
            speed: nil,
            modelReported: activeModel != nil,
            effortReported: activeEffort != nil
        )
    }

    private var wait: LAAChatRuntimeDisplay.Wait {
        if !connected {
            return appState.isRecoveringConnection ? .checking : .unavailable(appState.laaConnectionStallReason)
        }
        if failedProfiles.contains(profile) && providers.isEmpty {
            return .unavailable(LAAChatRuntimeCopy.modelsUnavailableReason)
        }
        return loadingProfile == profile && providers.isEmpty ? .checking : .settled
    }

    private var display: LAAChatRuntimeDisplay.Value {
        LAAChatRuntimeDisplay.resolve(live: shown, lastConfirmed: cachedRecord, wait: wait)
    }

    private var providers: [ProviderInfo] {
        if let listed = currentOptions?.providers, !listed.isEmpty { return listed }
        return LAAChatModelCatalog.cachedProviders
    }

    private var choices: [LAAChatModelCatalog.Choice] {
        LAAChatModelCatalog.choices(
            providers,
            visibility: appState.modelVisibility,
            runningModel: display.model,
            runningProvider: display.provider,
            allowed: LAAChatModelAllowList.current(),
            profile: profile
        )
    }

    private var currentChoice: LAAChatModelCatalog.Choice? {
        choices.first { $0.model == display.model && $0.provider == display.provider } ?? choices.first(where: \.current)
    }

    private var harness: LAAHarness? {
        if let currentChoice { return LAAChatModelCatalog.harness(of: currentChoice) }
        return display.provider.map { LAAHarness.chat(provider: $0) }
    }

    private var effortChoices: [String] {
        LAAChatModelCatalog.efforts(
            current: display.effort,
            model: display.model,
            provider: display.provider,
            table: LAAChatModelAllowList.current()
        )
    }

    private var modelLock: String? {
        if switching { return "モデルを切り替えています…" }
        if !connected { return "Macに接続すると変更できます" }
        if choices.isEmpty && loadingProfile == profile { return "モデルの一覧を読んでいます…" }
        if choices.isEmpty { return "選べるモデルがありません" }
        return nil
    }

    private var effortLock: String? {
        if writingEffort { return "推論の強さを変えています…" }
        if !connected { return "Macに接続すると変更できます" }
        if let currentChoice, !currentChoice.reasoning { return "このモデルは推論の強さを選びません" }
        if effortChoices.count <= 1 { return "このモデルでは変更できません" }
        return nil
    }

    var body: some View {
        LAAModelEffortPickers(
            harness: .hermes,
            model: display.model,
            provider: display.provider,
            effort: display.effort,
            current: display.current,
            changingModel: switching,
            changingEffort: writingEffort,
            effortFixed: effortChoices.count == 1,
            identifier: "composer.group.employee",
            modelHint: modelLock ?? "この社員のモデルを変更（全グループに反映）",
            effortHint: effortLock ?? "この社員の推論の強さを変更（全グループに反映）",
            placeholder: display.placeholder,
            menuKey: [
                profile,
                display.model ?? "",
                display.provider ?? "",
                display.effort ?? "",
                modelLock ?? "",
                effortLock ?? "",
                "\(connected)|\(choices.count)|\(effortChoices.joined(separator: ","))|\(allowListRevision)"
            ].joined(separator: "\u{1E}"),
            sheetBuilder: .init { modelPickerSnapshot }
        ) {
            effortMenu
        }
        .onAppear { readCachedRecord() }
        .onChange(of: profile) { _, _ in readCachedRecord() }
        .onChange(of: dashboardID) { _, _ in readCachedRecord() }
        .onReceive(appState.$isConnected.removeDuplicates()) { connected = $0 }
        .onReceive(NotificationCenter.default.publisher(for: LAAChatModelAllowList.didChangeNotification)) { _ in
            allowListRevision &+= 1
        }
        .task(id: "\(profile)|\(connected)|\(dashboardID?.uuidString ?? "")") {
            await loadOptions(for: profile)
        }
    }

    private var modelPickerSnapshot: LAAModelPickerSnapshot {
        var notices: [LAAModelPickerSnapshot.Notice] = []
        if let reason = display.reason, reason != modelLock {
            notices.append(.init(id: "reason", text: reason, isAttention: true))
        }
        var actions: [LAAModelPickerSnapshot.Action] = []
        if appState.laaOffersManualReconnect {
            actions.append(.init(id: "reconnect", title: LAAConnectionWait.retry, systemImage: "arrow.clockwise",
                                 accessibilityIdentifier: nil) {
                Task { await appState.reconnect() }
            })
        }
        if failedProfiles.contains(profile) {
            actions.append(.init(id: "reload", title: "読み直す", systemImage: "arrow.clockwise",
                                 accessibilityIdentifier: nil) {
                Task { await loadOptions(for: profile, force: true) }
            })
        }
        return LAAChatModelCatalog.pickerSnapshot(
            choices: choices,
            runningHarness: harness,
            currentChoiceID: currentChoice?.id,
            identifier: "composer.group.employee",
            notices: notices,
            topActions: actions,
            lock: modelLock
        ) { choice in
            switchModel(choice)
        }
    }

    @ViewBuilder private var effortMenu: some View {
        if let effortLock { LAAMenuReason(text: effortLock) }
        if let reason = display.reason, reason != effortLock { LAAMenuReason(text: reason) }
        if let ceiling = LAAChatModelCatalog.effortCeilingNote(model: display.model) { LAAMenuReason(text: ceiling) }
        Section {
            ForEach(effortChoices, id: \.self) { effort in
                LAAEffortMenu.Row(effort: effort,
                                  selected: effort == display.effort,
                                  identifier: "composer.group.employee.effort.\(effort)") {
                    changeEffort(effort)
                }
                .disabled(effortLock != nil || effort == display.effort || !LAAEffort.order.contains(effort))
            }
        }
    }

    @MainActor private func readCachedRecord() {
        cachedRecord = dashboardID.flatMap { LAAChatRuntimeCache.last(dashboardID: $0, profile: profile) }
    }

    @MainActor private func loadOptions(for targetProfile: String, force: Bool = false) async {
        readCachedRecord()
        guard connected, let client = appState.client, client.isConnected else { return }
        let clientID = ObjectIdentifier(client)
        if !force,
           loadedClientByProfile[targetProfile] == clientID,
           let cached = optionsByProfile[targetProfile],
           !cached.providers.isEmpty {
            return
        }
        loadingProfile = targetProfile
        defer {
            if loadingProfile == targetProfile { loadingProfile = nil }
        }
        Task { await LAAChatModelAllowList.refresh() }
        do {
            let result = try await client.laaGroupsMemberOptions(profile: targetProfile)
            guard !Task.isCancelled else { return }
            optionsByProfile[targetProfile] = result
            loadedClientByProfile[targetProfile] = clientID
            failedProfiles.remove(targetProfile)
            if !result.providers.isEmpty { LAAChatModelCatalog.recordProviders(result.providers) }
            groups.updateMemberRuntime(profile: result.profile,
                                      model: result.model,
                                      provider: result.provider,
                                      effort: result.effort,
                                      dashboardID: dashboardID)
            if targetProfile == profile { readCachedRecord() }
        } catch {
            guard !Task.isCancelled else { return }
            if let sessionID = appState.activeSessionId,
               let operations = appState.laaChatModelOperations,
               let fallback = try? await operations.options(sessionID),
               !fallback.providers.isEmpty {
                LAAChatModelCatalog.recordProviders(fallback.providers)
                if optionsByProfile[targetProfile] == nil {
                    optionsByProfile[targetProfile] = LAAGroupMemberOptionsResult(
                        profile: targetProfile,
                        model: activeModel,
                        provider: activeProvider,
                        effort: activeEffort,
                        providers: fallback.providers
                    )
                }
                failedProfiles.remove(targetProfile)
            } else if LAAChatModelCatalog.cachedProviders.isEmpty {
                failedProfiles.insert(targetProfile)
            }
        }
    }

    private func switchModel(_ choice: LAAChatModelCatalog.Choice) {
        let targetProfile = profile
        guard !switching else { return }
        guard let client = appState.client else {
            notify("Macに接続すると変更できます", symbol: "exclamationmark.triangle")
            return
        }
        switching = true
        Task { @MainActor in
            defer { switching = false }
            do {
                let updated = try await client.laaGroupsSetRuntime(
                    profile: targetProfile,
                    model: choice.model,
                    provider: choice.provider,
                    effort: nil
                )
                let newModel = updated.model ?? choice.model
                let newProvider = updated.provider ?? choice.provider
                let newEffort = updated.effort ?? optionsByProfile[targetProfile]?.effort
                var nextResult = optionsByProfile[targetProfile] ?? LAAGroupMemberOptionsResult(
                    profile: targetProfile,
                    model: newModel,
                    provider: newProvider,
                    effort: newEffort,
                    providers: LAAChatModelCatalog.cachedProviders
                )
                nextResult.model = newModel
                nextResult.provider = newProvider
                if let newEffort { nextResult.effort = newEffort }
                optionsByProfile[targetProfile] = nextResult
                groups.updateMemberRuntime(profile: targetProfile,
                                          model: newModel,
                                          provider: newProvider,
                                          effort: updated.effort,
                                          dashboardID: dashboardID)
                if targetProfile == profile { readCachedRecord() }
                await loadOptions(for: targetProfile)
            } catch {
                notify(HermesChatFailure.failure(error).localizedDescription,
                       symbol: "exclamationmark.triangle")
            }
        }
    }

    private func changeEffort(_ effort: String) {
        let targetProfile = profile
        guard !writingEffort else { return }
        guard let client = appState.client else {
            notify("Macに接続すると変更できます", symbol: "exclamationmark.triangle")
            return
        }
        writingEffort = true
        Task { @MainActor in
            defer { writingEffort = false }
            do {
                let updated = try await client.laaGroupsSetRuntime(
                    profile: targetProfile,
                    model: nil,
                    provider: nil,
                    effort: effort
                )
                let appliedEffort = updated.effort ?? effort
                if var existing = optionsByProfile[targetProfile] {
                    existing.effort = appliedEffort
                    if let model = updated.model { existing.model = model }
                    if let provider = updated.provider { existing.provider = provider }
                    optionsByProfile[targetProfile] = existing
                }
                groups.updateMemberRuntime(profile: targetProfile,
                                          model: updated.model,
                                          provider: updated.provider,
                                          effort: appliedEffort,
                                          dashboardID: dashboardID)
                if targetProfile == profile { readCachedRecord() }
            } catch {
                notify(HermesChatFailure.failure(error).localizedDescription,
                       symbol: "exclamationmark.triangle")
            }
        }
    }

    @MainActor private func notify(_ message: String, symbol: String) {
        appState.composerNotice = message
        appState.composerNoticeSystemImage = symbol
        UIAccessibility.post(notification: .announcement, argument: message)
    }
}

// MARK: - Call

/// A group's call button: the 1:1 call button's glass, opening the members
/// who can be called; the choice starts that member's own call.
struct LAAGroupCallMenu: View {
    let group: LAAGroup
    let reason: String?
    @EnvironmentObject private var appState: AppState
    #if targetEnvironment(macCatalyst)
    @Environment(\.laaPalette) private var palette
    @State private var showingPicker = false
    #endif

    var body: some View {
        #if targetEnvironment(macCatalyst)
        // A toolbar Menu on Mac Catalyst expands its UIBarButtonItem slot to 44 pt (+15 pt air beside sibling buttons).
        // Using LAAChromeIconButton + popover keeps identical 8 pt rhythm across 依頼一覧・電話・壁紙・Artifacts.
        LAAChromeIconButton(icon: .call, label: "Call", identifier: "laa.group.call") {
            showingPicker = true
        }
        .disabled(reason != nil || group.callable.isEmpty)
        .accessibilityHint(Text(verbatim: reason ?? LAACopy.Groups.callHint))
        .popover(isPresented: $showingPicker, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: LAASpace.s4) {
                Text(verbatim: LAACopy.Groups.call)
                    .laaTextStyle(.section)
                    .foregroundStyle(palette.textMuted)
                    .padding(.horizontal, LAASpace.s12)
                    .padding(.top, LAASpace.s8)
                    .padding(.bottom, LAASpace.s4)
                ForEach(group.callable, id: \.self) { staff in
                    let profile = LAAGroup.profile(staff)
                    Button {
                        showingPicker = false
                        call(staff)
                    } label: {
                        HStack(spacing: LAASpace.s12) {
                            LAAGroupMenuAvatar.image(staff)
                            Text(verbatim: LAAChatPerson.name(staff.name))
                                .laaTextStyle(.body)
                                .foregroundStyle(palette.text)
                            Spacer(minLength: LAASpace.s12)
                            Text(verbatim: staff.role)
                                .laaTextStyle(.secondary)
                                .foregroundStyle(palette.textMuted)
                        }
                        .padding(.horizontal, LAASpace.s12)
                        .frame(minHeight: LAASpacing.minimumTouchTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("laa.group.call.\(profile)")
                }
            }
            .padding(.vertical, LAASpace.s8)
            .frame(minWidth: 260)
            .environment(\.laaPalette, palette)
            .environment(\.colorScheme, palette.isDark ? .dark : .light)
            .presentationCompactAdaptation(.popover)
        }
        #else
        LAAChromeIconMenu(icon: .call, label: "Call", identifier: "laa.group.call") {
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
        }
        .disabled(reason != nil || group.callable.isEmpty)
        .accessibilityHint(Text(verbatim: reason ?? LAACopy.Groups.callHint))
        #endif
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
