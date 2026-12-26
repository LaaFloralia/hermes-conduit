#if LAA_BUILD
import LAAKit
import SwiftUI
import AVFAudio
import AVKit
import Combine

struct LAAEmployeeCallView: View {
    static let mascotSize: CGFloat = 280
    static let mascotFrameSize: CGFloat = 288

    @ObservedObject var calls: LAAEmployeeCallCoordinator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Namespace private var callControlsGlass
    @State private var routeLabel = LAAAudioRouteLabel.current()

    private var effectiveReduceMotion: Bool { reduceMotion || forceReduceMotion }

    var body: some View {
        ZStack {
            LAAColor.background
                .ignoresSafeArea()
            if let snapshot = calls.snapshot, let mode = calls.missingConsent(for: snapshot) {
                LiveVoiceConsentPanel(mode: mode, onAllow: {
                    calls.allowAndReconnect(mode, for: snapshot)
                }, onNotNow: calls.end)
                .accessibilityIdentifier("laa.call.consent")
            } else if let snapshot = calls.snapshot {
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
                                if let route = visibleRouteLabel(for: snapshot) {
                                    Text(verbatim: "経路: \(route)")
                                        .laaTextStyle(.note)
                                        .foregroundStyle(LAAColor.secondaryText)
                                        .multilineTextAlignment(.center)
                                        .accessibilityIdentifier("laa.call.route")
                                }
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
                            LAACallInputControls(calls: calls, snapshot: snapshot)
                                .padding(.bottom, LAASpacing.x4)
                            controls(snapshot)
                                .padding(.bottom, LAASpacing.x8 + LAASpacing.x4)
                        }
                        .frame(maxWidth: 540)
                        .frame(maxWidth: .infinity, minHeight: max(0, geometry.size.height - LAASpacing.minimumTouchTarget))
                        .padding(.horizontal, LAASpacing.horizontal)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .safeAreaInset(edge: .top, alignment: .leading, spacing: 0) {
                        LAAChromeIconButton(systemName: "chevron.left", label: "Chat",
                                            identifier: "laa.call.back", tint: LAAColor.text, action: calls.showChat)
                            .disabled(!snapshot.phase.isOngoing)
                            .padding(.horizontal, LAASpacing.horizontal)
                            .frame(maxWidth: .infinity, alignment: .leading)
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
        LAACallSketchScene(connecting: Self.isConnecting(snapshot.phase), height: Self.mascotFrameSize) {
            StaffMascotView(profile: snapshot.context.profile, name: snapshot.context.name, size: Self.mascotSize,
                            activity: snapshot.speaking ? .lively : .resting, surface: .call, level: Self.level(snapshot.audioLevel))
                .frame(width: Self.mascotFrameSize, height: Self.mascotFrameSize)
        }
    }

    static func isConnecting(_ phase: LAAEmployeeCallPhase) -> Bool {
        switch phase {
        case .connecting, .reconnecting: return true
        default: return false
        }
    }

    private func visibleRouteLabel(for snapshot: LAAEmployeeCallSnapshot) -> String? {
        if case .failed = snapshot.phase { return nil }
        guard let route = snapshot.routeLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
              !route.isEmpty else { return nil }
        return route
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
        let label = Self.statusText(snapshot)
        VStack(spacing: 4) {
            Text(verbatim: label)
                .contentTransition(.interpolate)
            if case .failed(let message) = snapshot.phase {
                Text(verbatim: snapshot.failure?.message ?? message)
                    .laaTextStyle(.note)
                    .multilineTextAlignment(.center)
                    .transition(.opacity)
            }
        }
        .animation(LAAGlassMotion.spring(.soft, reduceMotion: effectiveReduceMotion), value: label)
    }

    static func statusText(_ snapshot: LAAEmployeeCallSnapshot) -> String {
        switch snapshot.phase {
        case .connecting: return "Connecting"
        case .reconnecting: return "Reconnecting"
        case .connected:
            if snapshot.activity != .thinking {
                if snapshot.muted { return "Muted" }
                if snapshot.microphoneMode == .waiting { return "Hold to talk" }
            }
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
        // One single-level LAAKit Liquid Glass cluster for the call dock.
        LAAGlassClusterScope(spacing: LAASpace.s12) {
            HStack(alignment: .top, spacing: 16) {
                CallGlassButton(title: Self.controlTitles[0],
                                symbol: snapshot.muted ? "mic.slash.fill" : "mic.fill",
                                identifier: "laa.call.mute", accessibilityTitle: snapshot.muted ? "Unmute" : "Mute", selected: snapshot.muted,
                                glassID: "call.mute", namespace: callControlsGlass,
                                action: calls.toggleMute)
                    .disabled(!snapshot.phase.isOngoing)
                if snapshot.usesSystemRoutePicker {
                    let visual = LAAType.iconButton.visual * LAAType.platformScale
                    VStack(spacing: LAASpacing.x2) {
                        LAAAudioRoutePicker()
                            .frame(width: visual, height: visual)
                            .modifier(CallGlassCircle(selected: false, destructive: false,
                                                      glassID: "call.speaker", namespace: callControlsGlass))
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
                                    selected: snapshot.speaker,
                                    glassID: "call.speaker", namespace: callControlsGlass,
                                    action: calls.toggleSpeaker)
                        .disabled(!snapshot.phase.isOngoing)
                }
                CallGlassButton(title: Self.controlTitles[2], symbol: "bubble.left.fill",
                                identifier: "laa.call.chat",
                                glassID: "call.chat", namespace: callControlsGlass,
                                action: calls.showChat)
                    .disabled(!snapshot.phase.isOngoing)
                CallGlassButton(title: Self.controlTitles[3], symbol: "phone.down.fill", identifier: "laa.call.end",
                                destructive: true,
                                glassID: "call.end", namespace: callControlsGlass,
                                action: calls.end)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

/// Shared by the call and its own chat. A released or cancelled gesture
/// closes only the input; the assistant and in-flight work keep running.
private struct LAACallInputControls: View {
    @ObservedObject var calls: LAAEmployeeCallCoordinator
    let snapshot: LAAEmployeeCallSnapshot
    @Environment(\.scenePhase) private var scenePhase
    @GestureState private var pressing = false
    @FocusState private var holdFocused: Bool

    var body: some View {
        if snapshot.phase == .connected, let mode = snapshot.microphoneMode {
            VStack(spacing: LAASpacing.x2) {
                Picker("Microphone", selection: Binding(
                    get: { mode != .handsFree },
                    set: { setMode($0 ? .waiting : .handsFree) }
                )) {
                    Text("Hands-free calls").tag(false)
                    Text("Hold to talk").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(mode == .held)
                .accessibilityIdentifier("laa.call.input-mode")
                if mode != .handsFree {
                    let held = mode == .held
                    Label {
                        Text(verbatim: AppLocalization.string(snapshot.muted ? "Microphone muted" : held ? "Listening" : "Hold to talk"))
                    } icon: {
                        LAASymbol(snapshot.muted ? "mic.slash.fill" : "mic.fill")
                    }
                    .laaTextStyle(.secondary)
                    .foregroundStyle(held ? LAAColor.link : LAAColor.text)
                    .frame(maxWidth: .infinity, minHeight: LAASpacing.minimumTouchTarget)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).updating($pressing) { _, down, _ in down = true })
                    .onChange(of: pressing) { _, down in
                        if down {
                            calls.holdDown(.gesture, callID: snapshot.context.id, sceneActive: scenePhase == .active)
                        } else {
                            calls.holdUp(.gesture, callID: snapshot.context.id)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(Text(verbatim: AppLocalization.string(snapshot.muted ? "Microphone muted" : held ? "Mute microphone" : "Start talking")))
                    .accessibilityAction {
                        if held {
                            calls.cancelHold(callID: snapshot.context.id)
                        } else {
                            calls.holdDown(.accessibility, callID: snapshot.context.id, sceneActive: scenePhase == .active)
                        }
                    }
                    .accessibilityIdentifier("laa.call.hold")
                    .disabled(snapshot.muted)
                    .focusable(!snapshot.muted)
                    .focused($holdFocused)
                    .onKeyPress(.space, phases: [.down, .up, .repeat]) { press in
                        handleKey(press, mode: mode)
                    }
                    .onChange(of: holdFocused) { _, focused in
                        if !focused { calls.holdUp(.key, callID: snapshot.context.id) }
                    }
                    .onChange(of: scenePhase) { _, phase in
                        if phase != .active { calls.cancelHold(callID: snapshot.context.id) }
                    }
                    .onDisappear { calls.cancelHold(callID: snapshot.context.id) }
                    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
                        .receive(on: RunLoop.main)) { note in
                        let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                        if raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:)) == .began {
                            calls.cancelHold(callID: snapshot.context.id)
                        }
                    }
                }
            }
            .id(snapshot.context.id)
        }
    }

    private func setMode(_ mode: LiveMicrophoneMode) {
        guard scenePhase == .active else { return }
        calls.setMicrophoneMode(mode, callID: snapshot.context.id)
    }

    private func handleKey(_ press: KeyPress, mode: LiveMicrophoneMode) -> KeyPress.Result {
        guard holdFocused, scenePhase == .active, snapshot.phase == .connected,
              !snapshot.muted, mode != .handsFree else { return .ignored }
        if press.phase == .down {
            guard press.modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return .ignored }
            calls.holdDown(.key, callID: snapshot.context.id, sceneActive: true)
            return .handled
        }
        if press.phase == .up {
            calls.holdUp(.key, callID: snapshot.context.id)
            return .handled
        }
        if press.phase == .repeat {
            return .handled
        }
        return .ignored
    }
}

private struct CallGlassButton: View {
    let title: String
    let symbol: String
    let identifier: String
    var accessibilityTitle: String? = nil
    var selected = false
    var destructive = false
    var glassID: String? = nil
    var namespace: Namespace.ID? = nil
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion

    private var effectiveReduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    var body: some View {
        let visual = LAAType.iconButton.visual * LAAType.platformScale
        let iconSize = LAAType.iconButton.icon * LAAType.platformScale
        Button(action: action) {
            VStack(spacing: LAASpacing.x2) {
                Image(systemName: symbol)
                    .font(.system(size: iconSize, weight: .regular))
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffectsRemoved(effectiveReduceMotion)
                    .frame(width: visual, height: visual)
                    .modifier(CallGlassCircle(selected: selected, destructive: destructive,
                                              glassID: glassID, namespace: namespace))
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
    @Environment(\.laaPalette) private var palette
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.laaForceReduceTransparency) private var forceReduceTransparency
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    let selected: Bool
    let destructive: Bool
    var glassID: String? = nil
    var namespace: Namespace.ID? = nil

    private var reduceTransparency: Bool { systemReduceTransparency || forceReduceTransparency }
    private var reduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    /// `regular`, not `clear`: the call screen sits on the app's paper, where
    /// clear would leave the symbols floating on a flat colour. Only the
    /// selected control and the end button carry a tint.
    private var tint: Color? {
        destructive ? LAAColor.end : (selected ? LAAColor.selectionFill : nil)
    }

    private var fill: Color {
        destructive ? LAAColor.end : (selected ? LAAColor.selectionFill : palette.surface)
    }

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !reduceTransparency {
            if let glassID, let namespace {
                styled(content)
                    .glassEffect(.regular.tint(tint).interactive(), in: Circle())
                    .glassEffectID(reduceMotion ? nil : glassID, in: namespace)
                    .glassEffectTransition(reduceMotion ? .materialize : .matchedGeometry)
                    .overlay { if contrast == .increased { glassBorder } }
                    .animation(LAAGlassMotion.spring(.snappy, reduceMotion: reduceMotion), value: selected)
            } else {
                styled(content)
                    .glassEffect(.regular.tint(tint).interactive(), in: Circle())
                    .overlay { if contrast == .increased { glassBorder } }
                    .animation(LAAGlassMotion.spring(.snappy, reduceMotion: reduceMotion), value: selected)
            }
        } else {
            styled(content)
                .background(fill, in: Circle())
                .overlay(fallbackBorder)
                .animation(LAAGlassMotion.spring(.snappy, reduceMotion: reduceMotion), value: selected)
        }
    }

    private func styled(_ content: Content) -> some View {
        content.foregroundStyle(destructive ? LAAColor.filledButtonText : LAAColor.link)
    }

    private var glassBorder: some View {
        Circle().strokeBorder(LAAColor.text, lineWidth: LAAStroke.rule)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var fallbackBorder: some View {
        Circle().strokeBorder(LAAColor.separator, lineWidth: LAAStroke.rule)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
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
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.laaForceReduceMotion) private var forceReduceMotion
    @Namespace private var inCallBarGlass

    private var effectiveReduceMotion: Bool { systemReduceMotion || forceReduceMotion }

    var body: some View {
        if let snapshot = calls.snapshot,
           !calls.isShowingCall,
           snapshot.context.profile == profile,
           snapshot.context.conversationID == conversationID {
            VStack(spacing: LAASpacing.x1) {
                LAACallInputControls(calls: calls, snapshot: snapshot)
                    .padding(.horizontal, LAASpacing.horizontal)
                returnButton(snapshot)
            }
            .transition(effectiveReduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            .animation(LAAGlassMotion.spring(.bar, reduceMotion: effectiveReduceMotion), value: calls.isShowingCall)
        }
    }

    private func returnButton(_ snapshot: LAAEmployeeCallSnapshot) -> some View {
        LAAGlassClusterScope(spacing: LAASpace.s8) {
                Button(action: calls.showCall) {
                    HStack(spacing: LAASpacing.x2) {
                        LAASymbol("phone.fill")
                            .font(.system(size: LAAIconSize.inline * LAAType.platformScale, weight: .regular))
                            .foregroundStyle(LAAColor.link)
                        if case .failed = snapshot.phase {
                            Text(verbatim: "通話を確認してください")
                        } else {
                            Text(verbatim: "\(snapshot.context.name) と通話中")
                        }
                        Spacer()
                        Text(verbatim: LAACopy.callReturn)
                            .foregroundStyle(LAAColor.link)
                    }
                    .laaTextStyle(.secondary).fontWeight(.semibold)
                    .padding(.horizontal, LAASpacing.x4)
                    .padding(.vertical, LAASpacing.x2)
                    .frame(minHeight: LAASpacing.minimumTouchTarget)
                    .foregroundStyle(LAAColor.text)
                    .laaInteractiveGlass(in: Capsule(), interactive: true, tinted: true, glassID: effectiveReduceMotion ? nil : "call.in-bar", namespace: inCallBarGlass) // laa-design:allow pill Live active-call return banner uses iOS 26 interactive Liquid Glass capsule.
                    .contentShape(Capsule()) // laa-design:allow pill Hit shape matches Liquid Glass capsule contour.
                }
                .buttonStyle(LAATactilePressButtonStyle())
                .padding(.horizontal, LAASpacing.horizontal)
                .padding(.vertical, LAASpacing.x1)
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
