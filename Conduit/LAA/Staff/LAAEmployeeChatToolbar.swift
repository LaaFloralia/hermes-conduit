#if LAA_BUILD
import LAAKit
import SwiftUI

struct LAAEmployeeChatToolbar: ToolbarContent {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var bridge: LAABridgeSession
    @EnvironmentObject private var calls: LAAEmployeeCallCoordinator
    /// A group's list landing or changing redraws the bar.
    @ObservedObject private var groups = LAAGroupsStore.shared

    private var profile: String { appState.conversationIdentityProfile }
    private var name: String {
        LAAStaff(profile: profile)?.name ?? (profile == "default" ? LAACopy.agent : appState.conversationAgentIdentity.name)
    }
    private var sameCall: Bool {
        calls.snapshot?.context.profile == profile && calls.snapshot?.context.conversationID == appState.activeSessionId
    }
    private var reason: String? {
        LAAEmployeeCallAvailability.reason(appState: appState, bridge: bridge.status, calls: calls)
    }
    private var callButton: some View {
        LAAEmployeeCallButton(reason: reason) {
            if LAAStaff(profile: profile) != nil {
                _ = calls.startEmployeeConversation(appState)
            } else if sameCall {
                calls.showCall()
            } else {
                calls.start(profile: profile, name: name, conversationID: appState.activeSessionId)
            }
        }
    }

    // Keep the call action in the native trailing slot beside Back.
    // A group's call button picks whom to call (LAAGroupCallMenu); it is
    // always there, dimmed with the reason when no call can start.
    private var toolbarGroup: LAAGroup? {
        LAAGroup.allStaffChromeFixture ?? appState.laaActiveGroup
    }

    @ToolbarContentBuilder var body: some ToolbarContent {
        #if targetEnvironment(macCatalyst)
        // Mac Catalyst collapses a ToolbarItem holding a Button and a Menu into the Menu (2026-11-09).
        if let group = toolbarGroup {
            LAAChromeToolbarItem(placement: .topBarTrailing) { LAAGroupCallMenu(group: group, reason: reason) }
        } else if reason == nil, LAAStaff(profile: profile)?.supportsCalls != false {
            LAAChromeToolbarItem(placement: .topBarTrailing) { callButton }
        }
        LAAChromeToolbarItem(placement: .topBarTrailing) { LAAConversationBackgroundButton() }
        #else
        // A group heading's carousel sits under the bar's center: the bar
        // takes the touches there, so its switch targets live in the bar.
        if let group = toolbarGroup {
            LAAChromeToolbarItem(placement: .principal) { LAAGroupHeaderSwitchTargets(group: group) }
        }
        // Single hidden-background slot keeps adjacent 36 pt circles 8 pt apart instead of UIKit's ~24 pt inter-slot gap.
        LAAChromeToolbarItem(placement: .topBarTrailing) {
            HStack(spacing: LAAButtonMetrics.clusterSpacing) {
                if let group = toolbarGroup {
                    LAAGroupCallMenu(group: group, reason: reason)
                } else if reason == nil, LAAStaff(profile: profile)?.supportsCalls != false {
                    callButton
                }
                LAAConversationBackgroundButton()
            }
            .fixedSize()
        }
        #endif
    }
}

/// The heading above the transcript: the mascot on the navigation row and
/// the name under it. The conversation lays this out separately from the transcript.
struct LAAEmployeeConversationHeader: View {
    var screenWidth: CGFloat
    var menu: AnyView? = nil
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var calls: LAAEmployeeCallCoordinator
    @Environment(\.laaChatTurn) private var turn
    @Environment(\.laaDesktop) private var desktop
    @Environment(\.laaBubble) private var bubble
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var profile: String { appState.conversationIdentityProfile }
    private var name: String {
        LAAStaff(profile: profile)?.name ?? (profile == "default" ? LAACopy.agent : appState.conversationAgentIdentity.name)
    }
    private var sameCall: Bool {
        calls.snapshot?.context.profile == profile && calls.snapshot?.context.conversationID == appState.activeSessionId
    }
    @State private var connectingFired: LAAConnectionWait.Key?
    @State private var connectingStalled: LAAConnectionWait.Key?
    @State private var retries = 0
    private var status: String {
        if sameCall {
            if case .failed = calls.snapshot?.phase { return "Check Call" }
            return "On Call"
        }
        return LAAConnectionWait.text(phase)
    }
    /// Quiet, 接続中… after half a second, the reason after ten (D-25).
    private var phase: LAAConnectionWait.Phase {
        if sameCall { return .quiet }
        // Loss of the network path isn't a slow handshake. Don't wait for
        // a reconnect timer that cannot start until the path returns.
        if !appState.isConnected && !appState.networkPathUsable {
            return .stalled(LAAConnectionWait.offline)
        }
        if appState.laaOffersManualReconnect {
            return .stalled(appState.laaConnectionStallReason)
        }
        return LAAConnectionWait.phase(connectingTarget, scope: connectingScope, fired: connectingFired,
                                       stalled: connectingStalled, reason: appState.laaConnectionStallReason)
    }
    /// A quick reconnect on a usable path still stays quiet (D-15).
    private var connectingTarget: String {
        appState.isConnected || appState.hidesBriefReconnect || !appState.isRecoveringConnection
            ? "" : LAAConnectionWait.connecting
    }
    /// A Retry starts the clock over.
    private var connectingScope: String { "\(profile)|\(appState.activeSessionId ?? "")|\(retries)" }

    private var motionState: LAAStaffMotionState {
        if sameCall, case .failed = calls.snapshot?.phase { return .error }
        return turn?.motion ?? .idle
    }

    private var headerGroup: LAAGroup? { LAAGroup.allStaffChromeFixture ?? appState.laaActiveGroup }

    @ViewBuilder private var header: some View {
        if let group = headerGroup {
            LAAGroupHeader(group: group, avatarURL: appState.profileAvatarURL(for: group.main),
                           status: status, activity: .from(motionState), motionState: motionState,
                           activeSpeaker: turn?.speaker, working: turn?.header,
                           isObscured: calls.isShowingCall, compact: dynamicTypeSize.isAccessibilitySize,
                           information: menu)
                .laaPhotoGlassScope()
        } else {
            LAAEmployeeHeader(profile: profile, name: name, avatarURL: appState.profileAvatarURL(for: profile),
                              status: status, activity: .from(motionState), motionState: motionState,
                              working: turn?.header,
                              isObscured: calls.isShowingCall,
                              voiceSetting: appState.laaEmployeeVoiceBinding(profile: profile), voiceSettingEnabled: appState.isConnected,
                              compact: dynamicTypeSize.isAccessibilitySize, information: menu)
                .laaPhotoGlassScope()
        }
    }
    var body: some View {
        VStack(spacing: LAASpacing.x2) {
            header
            // The reason alone while the retries run: a tap would only drop
            // the attempt under way.
            if !sameCall, appState.networkPathUsable, appState.laaOffersManualReconnect {
                Button {
                    retries &+= 1
                    Task { await appState.reconnect() }
                } label: {
                    let label = Label {
                        Text(verbatim: LAAConnectionWait.manualActionTitle(needsSignIn: appState.signInRequiredForReconnect))
                    } icon: {
                        LAASymbol(LAAConnectionWait.manualActionSymbol(needsSignIn: appState.signInRequiredForReconnect))
                    }
                    Group {
                        if appState.showsConnectionRepair && !appState.signInRequiredForReconnect {
                            // Repair is the primary action in the composer. Keep
                            // a plain secondary retry, not two competing pills.
                            Text(verbatim: "修復せずに再試行")
                                .font(.footnote)
                                .foregroundStyle(LAAColor.secondaryText)
                                .laaPhotoSupportingText()
                        } else if bubble == .glass {
                            label
                                .foregroundStyle(LAAColor.text)
                                .padding(.horizontal, LAASpace.s12)
                                .laaChatControlGlass(.metadata)
                        } else {
                            label
                                .foregroundStyle(LAAColor.link)
                                .laaPhotoSupportingText()
                        }
                    }
                    .frame(minHeight: LAAMessageActionMetrics.hit + LAASpace.s4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("laa.employee.header.retry")
            }
        }
            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? nil : LAAConversationHeaderLayout.nameWidth(screenWidth: screenWidth))
            .padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? LAASpace.s16 : 0)
            .frame(maxWidth: .infinity)
            .padding(.top, LAAConversationHeaderLayout.topPadding(compact: dynamicTypeSize.isAccessibilitySize,
                                                                 desktop: desktop))
            .laaConnectionWait(connectingTarget, scope: connectingScope, fired: $connectingFired,
                               stalled: $connectingStalled)
            #if DEBUG
            .background { LAAConnectionWaitTestHook(words: sameCall ? "" : status, identifier: "laa.employee.header.connecting") }
            #endif
    }
}

/// "接続中…" appears only once a wait has lasted half a second, so an open
/// or reconnect that lands sooner never shows it (D-15). The fired wait is
/// kept with its scope and words, and `words` checks it against the current
/// ones in the same render, so a wait that ended or belongs to another
/// employee never shows for a frame before the reset runs.
enum LAAConnectionWait {
    static let connecting = "接続中…"
    static let retry = "接続を再試行"
    static let signInAction = "ログイン"
    static func manualActionTitle(needsSignIn: Bool) -> String { needsSignIn ? signInAction : retry }
    static func manualActionSymbol(needsSignIn: Bool) -> String {
        needsSignIn ? "rectangle.portrait.and.arrow.right" : "arrow.clockwise"
    }
    static let delay: Duration = .milliseconds(500)
    /// A wait never says 接続中… past this: it gives its reason instead
    /// (D-25). It never brings up a Retry by itself: that is
    /// `AppState.laaOffersManualReconnect`, or an open that failed.
    static let stallAfter: Duration = .seconds(10)

    struct Key: Equatable {
        let scope: String
        let target: String
    }

    /// The one state machine behind the opening screen and the live
    /// heading (D-25): quiet under half a second, 接続中… until ten, then
    /// the reason.
    enum Phase: Equatable {
        case quiet
        case connecting
        case stalled(String)
    }

    static func words(_ target: String, scope: String, fired: Key?) -> String {
        !target.isEmpty && fired == Key(scope: scope, target: target) ? target : ""
    }

    /// The phase for a wait `target` (empty: no wait) in `scope`, from the
    /// keys the timers fired. A fired key for another scope or wait counts
    /// as nothing, in the same render that the reset runs in.
    static func phase(_ target: String, scope: String, fired: Key?, stalled: Key?, reason: String) -> Phase {
        guard !target.isEmpty else { return .quiet }
        let key = Key(scope: scope, target: target)
        if stalled == key { return .stalled(reason) }
        return fired == key ? .connecting : .quiet
    }

    /// The same phase by elapsed time, for code that keeps a start time.
    static func phase(elapsed: TimeInterval, reason: String) -> Phase {
        if elapsed < seconds(delay) { return .quiet }
        if elapsed < seconds(stallAfter) { return .connecting }
        return .stalled(reason)
    }

    static func seconds(_ duration: Duration) -> TimeInterval {
        let parts = duration.components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }

    static func text(_ phase: Phase) -> String {
        switch phase {
        case .quiet: return ""
        case .connecting: return connecting
        case .stalled(let reason): return reason
        }
    }

    static let offline = "オフラインです"
    static let signIn = "再ログインが必要です"
    static let repair = "接続を修復してください"
    static let slowMac = "Macの応答が遅れています"

    /// Why a wait stalled, from what the app already knows, most decisive
    /// first: no network, a sign-in, the last step that failed, else a slow
    /// Mac. `failedStep` is a connection timeline line ("Ticket failed …").
    static func reason(networkUsable: Bool, needsSignIn: Bool, failure: ConnectionFailure?,
                       failedStep: String?) -> String {
        if !networkUsable || failure == .offline { return offline }
        if needsSignIn || failure == .loginRequired { return signIn }
        if failure == .authenticationRejected { return repair }
        if let failedStep {
            if failedStep.hasPrefix("Ticket") || failedStep.hasPrefix("Password sign-in and ticket") {
                return "接続の許可を受け取れません"
            }
            if failedStep.hasPrefix("Socket") { return "Macとの通信を開けません" }
            if failedStep.hasPrefix("Chat list") || failedStep.hasPrefix("Cron runs") { return "会話の一覧を読めません" }
            if failedStep.hasPrefix("Chat history") || failedStep.hasPrefix("Chat sync") { return "会話を再開できません" }
            if failedStep.hasPrefix("Connection check") { return "Macの応答を確認できません" }
        }
        switch failure {
        case .hostNotFound, .unreachable, .connectionRefused: return "Macに届きません"
        case .tlsUntrusted, .tlsBadDate, .tlsFailure, .tlsHostnameMismatch, .tlsNotStandardsCompliant:
            return "安全な接続を確立できません"
        case .sessionTicketFailure: return "接続の許可を受け取れません"
        case .dashboardUnavailable, .unexpectedServerResponse: return "Macの会話サービスが応答しません"
        default: return slowMac
        }
    }
}

extension LAAGroup {
    /// UI-test fixture (`-LAA_FIXTURE_ALL_STAFF_CHROME`, DEBUG only): the All Staff
    /// group for both the toolbar call menu and the conversation header, so a
    /// fixture chat shows the group heading instead of the employee's.
    static var allStaffChromeFixture: LAAGroup? {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-LAA_FIXTURE_ALL_STAFF_CHROME") {
            _ = resetAllStaffShowcaseForFixture
            return .init(id: LAAGroup.allStaffID, kind: .allStaff, name: "All Staff", members: LAAGroup.eligible.map(LAAGroup.profile),
                         main: LAAGroup.monet, context: "", sessionID: "fixture-chat")
        }
        #endif
        return nil
    }

    #if DEBUG
    /// The fixture always opens on the default showcase (Shannon). A launch
    /// argument would pin the key in the argument domain, where the header's
    /// own write on a switch could never be read back.
    private static let resetAllStaffShowcaseForFixture: Void = {
        UserDefaults.standard.removeObject(forKey: LAAGroupHeader.allStaffShowcaseStorageKey)
    }()
    #endif
}

extension AppState {
    /// The concrete reason a connection wait shows at ten seconds (D-25).
    var laaConnectionStallReason: String {
        let failedStep = connectionTimeline?.events.last(where: { $0.label.contains(" failed") })?.label
        return LAAConnectionWait.reason(networkUsable: networkPathUsable, needsSignIn: showLogin,
                                        failure: lastConnectionFailure, failedStep: failedStep)
    }
}

private struct LAAConnectionWaitModifier: ViewModifier {
    let key: LAAConnectionWait.Key
    @Binding var fired: LAAConnectionWait.Key?
    var stalled: Binding<LAAConnectionWait.Key?>?

    func body(content: Content) -> some View {
        content.task(id: key) {
            if fired != nil, fired != key { fired = nil }
            if let stalled, stalled.wrappedValue != nil, stalled.wrappedValue != key { stalled.wrappedValue = nil }
            guard !key.target.isEmpty else { return }
            if fired != key {
                guard (try? await Task.sleep(for: LAAConnectionWait.delay)) != nil, !Task.isCancelled else { return }
                fired = key
            }
            guard let stalled, stalled.wrappedValue != key else { return }
            guard (try? await Task.sleep(for: LAAConnectionWait.stallAfter - LAAConnectionWait.delay)) != nil,
                  !Task.isCancelled else { return }
            stalled.wrappedValue = key
        }
    }
}

extension View {
    func laaConnectionWait(_ target: String, scope: String, fired: Binding<LAAConnectionWait.Key?>,
                           stalled: Binding<LAAConnectionWait.Key?>? = nil) -> some View {
        modifier(LAAConnectionWaitModifier(key: LAAConnectionWait.Key(scope: scope, target: target), fired: fired,
                                           stalled: stalled))
    }
}

#if DEBUG
/// UI tests only (`CONDUIT_UITEST`): the heading's label is hidden from
/// accessibility, so the delayed words get a findable twin.
struct LAAConnectionWaitTestHook: View {
    let words: String
    let identifier: String

    var body: some View {
        if ProcessInfo.processInfo.environment["CONDUIT_UITEST"] == "1", !words.isEmpty {
            Color.clear.frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityElement()
                .accessibilityLabel(Text(verbatim: words))
                .accessibilityIdentifier(identifier)
        }
    }
}
#endif

/// The call button and the conversation menu at the bar's trailing end.
/// One item on iPhone, since two get a capsule too wide to leave the name
/// centered. Two on Mac, whose bar turns an item holding a menu into that
/// menu, so the call button there opened the menu (2026-11-09).
struct LAAConversationControlItems<Call: View>: ToolbarContent {
    let call: Call
    var menu: AnyView? = nil

    @ToolbarContentBuilder var body: some ToolbarContent {
        #if targetEnvironment(macCatalyst)
        ToolbarItem(placement: .topBarTrailing) { call }
        if let menu { ToolbarItem(placement: .topBarTrailing) { menu } }
        #else
        ToolbarItem(placement: .topBarTrailing) {
            LAAConversationControls {
                call
                if let menu { menu }
            }
        }
        #endif
    }
}

/// The call button and the conversation menu side by side in one bar item,
/// so the system draws one glass around both.
struct LAAConversationControls<Controls: View>: View {
    @ViewBuilder let controls: Controls

    var body: some View {
        HStack(spacing: 0) { controls }
            .frame(height: LAAConversationHeaderLayout.controlHeight)
            .fixedSize()
    }
}

enum LAAConversationHeaderLayout {
    /// The bar's controls are all this tall, so their centers line up.
    static let controlHeight: CGFloat = 44
    /// The employee's 3D in the conversation's heading: 56, 66, 78, 90, now 82
    /// (owner 2026-12-06: 気持ちもう一回りだけ小さく, fup_bb612dfd3984), still clear of Back and Call.
    static let mascotSize: CGFloat = 82
    /// At accessibility text sizes, where the name needs the room (76 -> 70,
    /// the same step as the regular size).
    static let compactMascotSize: CGFloat = 70
    /// Vertical pull-up that tucks the name pill slightly onto the 3D mascot's
    /// lower edge (owner, 2026-12-06: fup_373b92b7bb74). Shared by
    /// `LAAGroupHeader` and `LAAEmployeeHeader` so All Staff, custom groups and
    /// 1:1 chats keep the same subtle overlap in both idle and Thinking states
    /// while staying strictly below the navigation control row. Scaled with the
    /// 3D (16 at 90 pt -> 15 at 82 pt) so the pill covers the same share of art.
    static let nameOverlap: CGFloat = 15
    /// At accessibility sizes the pill overlaps only its own 70 pt mascot,
    /// not the navigation row.
    static let compactNameOverlap: CGFloat = 12

    static func nameOverlap(compact: Bool) -> CGFloat {
        compact ? compactNameOverlap : nameOverlap
    }
    /// How far the heading rises above the navigation controls' top (owner,
    /// 2026-12-06: 3Dアイコン上部の余白を詰めて上へ). The 3D's art starts
    /// about a quarter of its frame below the frame's top, so on iPhone the
    /// art stays below the status bar and Dynamic Island; Mac's taller
    /// toolbar row leaves less room under the window's top edge.
    #if targetEnvironment(macCatalyst)
    static let topLift: CGFloat = 8
    #else
    static let topLift: CGFloat = 14
    #endif
    /// Only the regular iPhone overlay has proxy tap targets in the toolbar.
    /// A dedicated row must keep the entire carousel below the bar instead.
    static var topOverlap: CGFloat { controlHeight + topLift }

    static func separateRow(compact: Bool, desktop: Bool) -> Bool { compact || desktop }

    static func topPadding(compact: Bool, desktop: Bool) -> CGFloat {
        separateRow(compact: compact, desktop: desktop) ? 0 : -topOverlap
    }
    /// What the call/menu capsule and its margin take on the trailing side.
    /// A name no wider than the screen less this on both sides fits between
    /// equal margins, so the bar keeps it on the screen's center.
    static let sideReserve: CGFloat = 76

    /// The widest the name may be; nil until the screen width is known.
    static func nameWidth(screenWidth: CGFloat) -> CGFloat? {
        guard screenWidth > 0 else { return nil }
        return max(96, screenWidth - 2 * sideReserve)
    }
}

/// Hit-test shape for the 3D header mascot sitting in front of the name pill:
/// keeps the full mascot art rendered above the pill while letting taps on the
/// overlapping lower band pass straight through to the pill button below.
struct LAAHeaderMascotHitShape: Shape {
    let bottomInset: CGFloat

    func path(in rect: CGRect) -> Path {
        let trimmedHeight = max(0, rect.height - max(0, bottomInset))
        return Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: trimmedHeight))
    }
}

enum LAAEmployeeCallAvailability {
    @MainActor
    static func reason(appState: AppState, bridge: LAABridgeSession.Status, calls: LAAEmployeeCallCoordinator) -> String? {
        let profile = appState.conversationIdentityProfile
        if let staff = LAAStaff(profile: profile), !staff.supportsCalls {
            return "この会話はテキスト専用です"
        }
        if let snapshot = calls.snapshot {
            return snapshot.context.profile == profile && snapshot.context.conversationID == appState.activeSessionId
                ? nil : "別の会話の通話を確認してください"
        }
        if appState.isVoiceCallInProgress || appState.laaStaffCallPlan != nil {
            return LAACopy.otherCallInProgress
        }
        if let reason = bridgeReason(bridge) { return reason }
        guard appState.isConnected else { return "Macに接続してください" }
        if let reason = voiceReason(profile: profile, canStart: appState.canStartPhoneVoiceConversation,
                                    issue: appState.voiceSetupIssue) { return reason }
        return calls.unavailableReason
    }

    static func voiceReason(profile: String, canStart: Bool, issue: VoiceSetupIssue?) -> String? {
        guard LAAStaff(profile: profile) == nil, !canStart else { return nil }
        return voiceReason(issue)
    }

    static func bridgeReason(_ status: LAABridgeSession.Status) -> String? {
        switch status {
        case .paired: return nil
        case .unpaired: return "端末を接続すると通話できます"
        case .revoked, .unauthorized: return "端末を再接続してください"
        case .keychainError: return "接続情報を読み込めません"
        }
    }

    static func voiceReason(_ issue: VoiceSetupIssue?) -> String {
        switch issue {
        case .voiceOff: return "音声をオンにしてください"
        case .speechRecognitionDenied: return "音声認識を許可してください"
        case .speechRecognitionUnsupported: return "この言語の音声認識を設定してください"
        case .noSpeechToText: return "音声入力を設定してください"
        case .noTextToSpeech: return "音声出力を設定してください"
        default: return "音声設定を確認してください"
        }
    }
}

struct LAAEmployeeHeader: View {
    let profile: String
    let name: String
    var avatarURL: URL? = nil
    let status: String
    var activity: StaffAvatarActivity = .resting
    var motionState: LAAStaffMotionState? = nil
    var working: LAAWorkingStatus? = nil
    var isObscured = false
    var voiceSetting: Binding<String>? = nil
    var voiceSettingEnabled = true
    var compact = false
    var information: AnyView? = nil
    @State private var showDetails = false
    /// The mascot sits on the bar's own row, a little taller than the
    /// controls beside it, with the name pill gently overlapping its lower
    /// edge (owner, 2026-12-06: fup_373b92b7bb74).
    private var mascotSize: CGFloat { compact ? LAAConversationHeaderLayout.compactMascotSize : LAAConversationHeaderLayout.mascotSize }
    private var nameOverlap: CGFloat { LAAConversationHeaderLayout.nameOverlap(compact: compact) }

    var body: some View {
        VStack(spacing: -nameOverlap) {
            Button { showDetails = true } label: {
                LAAHeaderAvatar(profile: profile, name: name, fallbackURL: avatarURL, size: mascotSize,
                                motion: motionState ?? activity.motionState, obscured: showDetails || isObscured)
                    .contentShape(LAAHeaderMascotHitShape(bottomInset: nameOverlap))
            }
            .buttonStyle(.plain)
            .contentShape(LAAHeaderMascotHitShape(bottomInset: nameOverlap))
            .zIndex(1)
            .accessibilityHidden(true)

            LAAConversationHeaderPill(working: working, obscured: showDetails || isObscured,
                                      label: LAACopy.staffIntroHeaderLabel(name), value: status,
                                      identifier: "laa.employee.header", action: { showDetails = true }) {
                namePillLabel
            }
            .zIndex(0)
        }
        .fixedSize(horizontal: false, vertical: true)
            // The mascot opens the employee's introduction, as it did before
            // the header took the conversation menu (owner, 2026-11-11); the
            // conversation's information is a row inside it.
            .sheet(isPresented: $showDetails) {
                LAAStaffIntroView(profile: profile, name: name, avatarURL: avatarURL, status: status,
                                  voiceSetting: voiceSetting, voiceSettingEnabled: voiceSettingEnabled,
                                  information: information, onClose: { showDetails = false })
            }
    }

    private var namePillLabel: some View {
        VStack(spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: LAAChatPerson.name(name)).laaTextStyle(.body)
                    .lineLimit(1).minimumScaleFactor(0.8).layoutPriority(1)
                if let role = LAAChatPerson.role(profile: profile) {
                    LAATranscriptRoleLabel(role: role).lineLimit(1).minimumScaleFactor(0.75)
                }
            }
            if !status.isEmpty {
                Text(verbatim: status).laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText).lineLimit(1)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// One top-anchored surface. The title and mascot never change identity;
/// only the lower edge opens. Tool changes and clock ticks keep the same slot.
struct LAAConversationHeaderPill<Title: View>: View {
    let working: LAAWorkingStatus?
    let obscured: Bool
    let label: String
    let value: String
    var hint: String? = nil
    let identifier: String
    var activityIdentifier: String = "chat.working"
    let action: () -> Void
    @ViewBuilder let title: Title

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.laaForceReduceMotion) private var forceStill
    @Environment(\.laaTabActive) private var tabActive
    @Environment(\.laaVisibleActive) private var visibleActive
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    private var still: Bool { reduceMotion || forceStill || lowPower || obscured || !tabActive || !visibleActive }

    @ViewBuilder var body: some View {
        let expanded = working != nil
        let isAccessibility = typeSize.isAccessibilitySize
        let pillContent = LAAHeaderActivityLayout(typeSize: typeSize, progress: expanded ? 1 : 0) {
            Button(action: action) {
                title
                    // The floating title already provides its own ground in
                    // both modes. Never draw a second chip around its role.
                    .environment(\.laaInsideChatPlate, true)
                    .foregroundStyle(LAAColor.text)
                    .padding(.horizontal, LAASpace.s16)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            .buttonStyle(LAATactilePressButtonStyle())
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityValue(Text(verbatim: value))
            .modifier(LAAOptionalHint(hint: hint))
            .accessibilityIdentifier(identifier)

            // The title button alone owns taps. Keep a stable second
            // layout slot so reversals never depend on a departing row.
            ZStack {
                if let working {
                    activityLine(working)
                        .transition(still ? .identity : .opacity)
                }
            }
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(!expanded)
        }
        .animation(LAAGlassMotion.spring(expanded ? .soft : .snappy, reduceMotion: still), value: expanded)
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }

        // Apply native Apple Liquid Glass directly without a single-child
        // GlassEffectContainer, glassEffectID, or pre-glass clipShape so the
        // pill matches adjacent toolbar circular glass controls.
        if isAccessibility {
            let shape = RoundedRectangle(cornerRadius: LAARadius.card, style: .continuous)
            pillContent
                .contentShape(.interaction, shape)
                .laaFloatingGlass(in: shape)
        } else {
            // laa-design:allow pill Header title pill matches adjacent OS Liquid Glass capsule geometry.
            let shape = Capsule()
            pillContent
                .contentShape(.interaction, shape)
                .laaFloatingGlass(in: shape)
        }
    }

    private func activityLine(_ status: LAAWorkingStatus) -> some View {
        HStack(spacing: LAAWorkingControlMetrics.itemGap) {
            // Give the orb the clock's priority; the word can tighten or truncate.
            LAAOrbView(state: status.orb, diameter: LAAHeaderActivityLayout.orbSize(typeSize), isOnScreen: !still)
                .layoutPriority(2)
                .accessibilityHidden(true)
            Text(verbatim: status.word)
                .foregroundStyle(LAAColor.text)
                .lineLimit(1).minimumScaleFactor(0.85)
                .contentTransition(still ? .identity : .opacity)
                .modifier(LAAShimmerTextModifier(active: !still && contrast != .increased, baseOpacity: 0.85))
                .accessibilityLabel(Text(verbatim: status.spokenWord))
                .accessibilityIdentifier(activityIdentifier + ".word")
            if let start = status.startedAt {
                LAAWorkingElapsed(startedAt: start, obscured: obscured)
                    .accessibilityIdentifier(activityIdentifier + ".elapsed")
            }
        }
        .font(.system(size: LAAHeaderActivityLayout.textSize(typeSize), weight: .medium))
        .animation(LAAGlassMotion.spring(.snappy, reduceMotion: still), value: status.word)
        .animation(LAAGlassMotion.spring(.snappy, reduceMotion: still), value: status.startedAt == nil)
        .padding(.bottom, LAASpace.s4)
        .frame(maxWidth: .infinity, minHeight: LAAHeaderActivityLayout.height(typeSize))
        .padding(.horizontal, LAASpace.s16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(status.children.isEmpty ? activityIdentifier : activityIdentifier + ".activity")
    }
}

private struct LAAOptionalHint: ViewModifier {
    let hint: String?
    @ViewBuilder func body(content: Content) -> some View {
        if let hint, !hint.isEmpty {
            content.accessibilityHint(Text(verbatim: hint))
        } else {
            content
        }
    }
}

/// Drive the actual edge inset with the spring, not just a scaled drawing
/// over the transcript. The title stays on the top anchor through reversals.
struct LAAHeaderActivityLayout: Layout {
    private let openHeight: CGFloat
    private let preferredWidth: CGFloat
    private var progress: CGFloat

    init(typeSize: DynamicTypeSize, progress: CGFloat) {
        openHeight = Self.height(typeSize)
        preferredWidth = Self.width(typeSize)
        self.progress = progress
    }

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    private var fraction: CGFloat { min(1, max(0, progress)) }
    var revealHeight: CGFloat { openHeight * fraction }

    func width(title: CGFloat, available: CGFloat?) -> CGFloat {
        let limit = available ?? .infinity
        let idle = min(title, limit)
        let open = min(max(title, preferredWidth), limit)
        return idle + (open - idle) * fraction
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let title = subviews.first else { return .zero }
        let width = self.width(title: title.sizeThatFits(.unspecified).width, available: proposal.width)
        let label = title.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width, height: label.height + revealHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        // Clip to the current spring sample so the departing orb and clock
        // never hang below the glass during a collapse or reversal.
        let offer = ProposedViewSize(width: bounds.width, height: revealHeight)
        subviews.first?.place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top,
                              proposal: ProposedViewSize(bounds.size))
        if subviews.count > 1 {
            subviews[1].place(at: CGPoint(x: bounds.midX, y: bounds.maxY - revealHeight), anchor: .top, proposal: offer)
        }
    }

    static func textSize(_ size: DynamicTypeSize) -> CGFloat {
        LAAWorkingLayout.scaled(LAAWorkingControlMetrics.labelSize, size)
    }

    static func orbSize(_ size: DynamicTypeSize) -> CGFloat {
        let strip = LAAPlatform.current == .mac ? LAAComponentToken.WorkingStrip.mac : LAAComponentToken.WorkingStrip.iphone
        let base = CGFloat(strip.orb) * LAAType.platformScale
        // Keep a legible core at small sizes and leave room for the particle halo at AX sizes.
        return min(height(size) - LAASpace.s8, LAAWorkingControlMetrics.orb, max(base, LAAWorkingLayout.scaled(base, size)))
    }

    static func height(_ size: DynamicTypeSize) -> CGFloat {
        LAAWorkingLayout.lineHeight(textSize(size)) + LAASpace.s12
    }

    static func width(_ size: DynamicTypeSize) -> CGFloat {
        // Preferred, not fixed: narrower columns compress; a long title never shrinks on expansion.
        (size.isAccessibilitySize ? 352 : 224) * LAAType.platformScale
    }
}

struct LAAEmployeeCallButton: View {
    let reason: String?
    var hint: String? = nil
    let action: () -> Void
    var body: some View {
        LAAChromeIconButton(icon: .call, label: "Call", identifier: "laa.employee.call", action: action)
            .disabled(reason != nil)
            .accessibilityHint(Text(verbatim: reason ?? hint ?? "この会話の社員と通話します"))
    }
}
#endif
