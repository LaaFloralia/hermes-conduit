#if LAA_BUILD
import SwiftUI
import AVFAudio
import AVKit
import Combine

struct LAAEmployeeCallView: View {
    static let mascotSize: CGFloat = 280
    static let mascotFrameSize: CGFloat = 288

    @ObservedObject var calls: LAAEmployeeCallCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var routeLabel = LAAAudioRouteLabel.current()

    var body: some View {
        ZStack {
            LAAColor.background
                .ignoresSafeArea()
            if let snapshot = calls.snapshot {
                GeometryReader { geometry in
                    ScrollView {
                        VStack(spacing: 0) {
                            avatar(snapshot)
                                .padding(.top, LAASpacing.x8 + LAASpacing.x6)
                            VStack(spacing: LAASpacing.x2) {
                                Text(snapshot.context.name)
                                    .font(LAAType.screenTitle)
                                    .accessibilityIdentifier("laa.call.name")
                                status(snapshot)
                                    .laaTextStyle(.secondary)
                                    .foregroundStyle(LAAColor.secondaryText)
                                    .accessibilityIdentifier("laa.call.status")
                                if let note = visibleVoiceNote(for: snapshot) {
                                    Text(verbatim: note)
                                        .laaTextStyle(.secondary)
                                        .foregroundStyle(LAAColor.secondaryText)
                                        .multilineTextAlignment(.center)
                                        .accessibilityIdentifier("laa.call.voice-note")
                                }
                            }
                            .padding(.top, LAASpacing.x2)
                            if case .failed = snapshot.phase, snapshot.failure?.retryable == true {
                                Button(action: calls.retry) {
                                    Text(verbatim: "再接続")
                                }
                                .laaButton(.primary)
                                .accessibilityIdentifier("laa.call.retry")
                                .padding(.top, LAASpacing.x6)
                            }
                            Spacer(minLength: LAASpacing.x8)
                            controls(snapshot)
                                .padding(.bottom, LAASpacing.x8 + LAASpacing.x4)
                        }
                        .frame(maxWidth: 540)
                        .frame(maxWidth: .infinity, minHeight: max(0, geometry.size.height - LAASpacing.minimumTouchTarget))
                        .padding(.horizontal, LAASpacing.horizontal)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .safeAreaInset(edge: .top, alignment: .leading, spacing: 0) {
                        LAAToolbarIconButton(systemName: "chevron.left", label: "Chat",
                                             identifier: "laa.call.back", tint: LAAColor.text, action: calls.showChat)
                            .disabled(!snapshot.phase.isOngoing)
                            .padding(.horizontal, LAASpacing.horizontal)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(LAAColor.background)
                    }
                }
            }
        }
        .foregroundStyle(LAAColor.text)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("laa.call.screen")
        // laa-lab:allow sheet-dismiss-locked active voice call requires explicit hang-up
        .interactiveDismissDisabled()
        .onAppear { routeLabel = LAAAudioRouteLabel.current() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: RunLoop.main)) { _ in
                routeLabel = LAAAudioRouteLabel.current()
            }
    }

    private func avatar(_ snapshot: LAAEmployeeCallSnapshot) -> some View {
        StaffMascotView(profile: snapshot.context.profile, name: snapshot.context.name, size: Self.mascotSize,
                        activity: snapshot.speaking ? .lively : .resting, surface: .call, level: Self.level(snapshot.audioLevel))
            .frame(width: Self.mascotFrameSize, height: Self.mascotFrameSize)
    }

    private func visibleVoiceNote(for snapshot: LAAEmployeeCallSnapshot) -> String? {
        if case .failed = snapshot.phase { return nil }
        guard let note = snapshot.voiceNote, !note.isEmpty else { return nil }
        return note
    }

    static func level(_ value: Float?) -> Float {
        guard let value, value.isFinite else { return 0 }
        return min(1, max(0, value))
    }

    @ViewBuilder private func status(_ snapshot: LAAEmployeeCallSnapshot) -> some View {
        VStack(spacing: 4) {
            Text(verbatim: Self.statusText(snapshot))
            if case .failed(let message) = snapshot.phase {
                Text(verbatim: snapshot.failure?.message ?? message)
                    .laaTextStyle(.note)
                    .multilineTextAlignment(.center)
            }
        }
    }

    static func statusText(_ snapshot: LAAEmployeeCallSnapshot) -> String {
        switch snapshot.phase {
        case .connecting: return "Connecting"
        case .reconnecting: return "Reconnecting"
        case .connected:
            switch snapshot.activity {
            case .ready: return "Ready"
            case .listening: return "Listening"
            case .thinking: return "Thinking"
            }
        case .ending: return "Ending"
        case .ended, .failed: return "Disconnected"
        }
    }

    // DESIGN-V3 §9 keeps these four visible labels stable when toggled.
    static let controlTitles = ["Mute", "Speaker", "Chat", "End"]

    static func elapsed(since start: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    private func controls(_ snapshot: LAAEmployeeCallSnapshot) -> some View {
        // One compositing pass for the row of glass controls.
        ConduitGlassGroup(spacing: 12) {
            HStack(alignment: .top, spacing: 16) {
                CallGlassButton(title: Self.controlTitles[0],
                                symbol: snapshot.muted ? "mic.slash.fill" : "mic.fill",
                                identifier: "laa.call.mute", accessibilityTitle: snapshot.muted ? "Unmute" : "Mute", selected: snapshot.muted,
                                action: calls.toggleMute)
                    .disabled(!snapshot.phase.isOngoing)
                if snapshot.usesSystemRoutePicker {
                    let visual = LAAType.iconButton.visual * LAAType.platformScale
                    VStack(spacing: LAASpacing.x2) {
                        LAAAudioRoutePicker()
                            .frame(width: visual, height: visual)
                            .modifier(CallGlassCircle(selected: false, destructive: false))
                            .frame(minWidth: LAASpacing.minimumTouchTarget, minHeight: LAASpacing.minimumTouchTarget)
                        Text(verbatim: Self.controlTitles[1]).laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .disabled(!snapshot.phase.isOngoing)
                } else {
                    CallGlassButton(title: Self.controlTitles[1],
                                    symbol: snapshot.speaker ? "speaker.wave.2.fill" : "speaker.fill",
                                    identifier: "laa.call.speaker", accessibilityTitle: "Speaker, \(routeLabel)",
                                    selected: snapshot.speaker, action: calls.toggleSpeaker)
                        .disabled(!snapshot.phase.isOngoing)
                }
                CallGlassButton(title: Self.controlTitles[2], symbol: "bubble.left.fill",
                                identifier: "laa.call.chat", action: calls.showChat)
                    .disabled(!snapshot.phase.isOngoing)
                CallGlassButton(title: Self.controlTitles[3], symbol: "phone.down.fill", identifier: "laa.call.end",
                                destructive: true, action: calls.end)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

private struct CallGlassButton: View {
    let title: String
    let symbol: String
    let identifier: String
    var accessibilityTitle: String? = nil
    var selected = false
    var destructive = false
    let action: () -> Void

    var body: some View {
        let visual = LAAType.iconButton.visual * LAAType.platformScale
        let iconSize = LAAType.iconButton.icon * LAAType.platformScale
        Button(action: action) {
            VStack(spacing: LAASpacing.x2) {
                Image(systemName: symbol)
                    .font(.system(size: iconSize, weight: .regular))
                    .frame(width: visual, height: visual)
                    .modifier(CallGlassCircle(selected: selected, destructive: destructive))
                    .frame(minWidth: LAASpacing.minimumTouchTarget, minHeight: LAASpacing.minimumTouchTarget)
                Text(title).laaTextStyle(.note).foregroundStyle(LAAColor.secondaryText)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(LAATactilePressButtonStyle())
        .accessibilityIdentifier(identifier)
        .accessibilityLabel(accessibilityTitle ?? title)
    }
}

enum LAAAudioRouteLabel {
    static func label(type: AVAudioSession.Port, name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        switch type {
        case .builtInReceiver: return LAACopy.callReceiver
        case .builtInSpeaker: return LAACopy.callSpeaker
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
            return name.isEmpty ? "Bluetooth" : name
        default:
            return name.isEmpty ? LAACopy.callAudioRoute : name
        }
    }

    static func labels(_ outputs: [(type: AVAudioSession.Port, name: String)]) -> String {
        guard !outputs.isEmpty else { return LAACopy.callNoOutput }
        return outputs.map { label(type: $0.type, name: $0.name) }.joined(separator: ", ")
    }

    static func current() -> String {
        labels(AVAudioSession.sharedInstance().currentRoute.outputs.map { ($0.portType, $0.portName) })
    }
}

private struct LAAAudioRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = UIColor(LAAColor.link)
        picker.activeTintColor = UIColor(LAAColor.link)
        picker.prioritizesVideoDevices = false
        picker.accessibilityLabel = "Speaker, Audio Output"
        picker.accessibilityIdentifier = "laa.call.audio-route"
        return picker
    }

    func updateUIView(_ picker: AVRoutePickerView, context: Context) {}
}

private struct CallGlassCircle: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let selected: Bool
    let destructive: Bool

    /// `regular`, not `clear`: the call screen sits on the app's paper, where
    /// clear would leave the symbols floating on a flat colour. Only the
    /// selected control and the end button carry a tint.
    private var tint: Color? {
        destructive ? LAAColor.end : (selected ? LAAColor.selectionFill : nil)
    }

    private var fill: Color {
        destructive ? LAAColor.end : (selected ? LAAColor.selectionFill : LAAColor.surface)
    }

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !reduceTransparency {
            styled(content)
                .glassEffect(.regular.tint(tint).interactive(), in: Circle())
                .overlay(border)
        } else {
            styled(content)
                .background(fill, in: Circle())
                .overlay(border)
        }
    }

    private func styled(_ content: Content) -> some View {
        content.foregroundStyle(destructive ? LAAColor.filledButtonText : LAAColor.link)
    }

    private var border: some View {
        Circle().strokeBorder(destructive ? Color.clear : LAAColor.separator, lineWidth: 1)
            .allowsHitTesting(false)
    }
}

struct LAACallPresentation: ViewModifier {
    @ObservedObject var calls: LAAEmployeeCallCoordinator
    var topBanner: AnyView? = nil
    var bottomOverlay: AnyView? = nil
    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        // On the Mac the call is a page the window holds, not a cover over
        // the whole window. Its own host keeps it from competing with the
        // consent sheet for the window's single sheet slot.
        content
            .sheet(isPresented: $calls.isShowingCall) {
                callSurface.laaSheetSize(.page)
            }
            .background {
                Color.clear
                    .sheet(item: $calls.consentRequest, onDismiss: calls.consentDidDismiss) { request in
                        LiveVoiceConsentSheet(mode: request.mode, onAnswer: calls.answerConsent)
                            .laaSheetSize(.picker)
                    }
            }
        #else
        // laa-lab:allow cover-without-swipe-down active voice call requires explicit hang-up
        content.fullScreenCover(isPresented: $calls.isShowingCall) {
            callSurface
        }
        .sheet(item: $calls.consentRequest, onDismiss: calls.consentDidDismiss) { request in
            LiveVoiceConsentSheet(mode: request.mode, onAnswer: calls.answerConsent)
                .presentationDetents([.medium, .large])
        }
        #endif
    }

    private var callSurface: some View {
        LAAEmployeeCallView(calls: calls)
            .safeAreaInset(edge: .top, spacing: 0) { topBanner }
            .overlay(alignment: .bottom) { bottomOverlay }
    }
}

struct LAAInCallBar: View {
    @ObservedObject var calls: LAAEmployeeCallCoordinator
    let profile: String
    let conversationID: String?

    var body: some View {
        if let snapshot = calls.snapshot,
           !calls.isShowingCall,
           snapshot.context.profile == profile,
           snapshot.context.conversationID == conversationID {
            Button(action: calls.showCall) {
                HStack(spacing: LAASpacing.x2) {
                    Image(systemName: "phone.fill")
                    if case .failed = snapshot.phase {
                        Text(verbatim: "通話を確認してください")
                    } else {
                        Text(verbatim: "\(snapshot.context.name) と通話中")
                    }
                    Spacer()
                    Text(verbatim: LAACopy.callReturn)
                }
                .laaTextStyle(.secondary).fontWeight(.semibold)
                .padding(.horizontal, LAASpacing.x4)
                .padding(.vertical, LAASpacing.x2)
                .frame(minHeight: LAASpacing.minimumTouchTarget)
                .foregroundStyle(LAAColors.ink)
                .background(LAAColors.surface)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("laa.call.return")
        }
    }
}

struct LAAInCallBarModifier: ViewModifier {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var calls: LAAEmployeeCallCoordinator
    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .top, spacing: 0) {
            LAAInCallBar(calls: calls, profile: appState.conversationIdentityProfile,
                         conversationID: appState.activeSessionId)
        }
    }
}
#endif
