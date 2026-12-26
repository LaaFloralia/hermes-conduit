#if LAA_BUILD
import AVFoundation
import ImageIO
import XCTest
import AVFAudio
import Combine
@testable import Conduit

@MainActor
final class LAAStaffCallTests: XCTestCase {
    func testCallAndChatReleaseHoldsWithoutSwitchingSessionsOrOverridingMute() throws {
        let control = FakeControl()
        let calls = LAAEmployeeCallCoordinator(control: control)
        calls.start(profile: "laa-cto", name: "Ada", conversationID: "original")
        let context = try XCTUnwrap(control.context)
        func publish(_ mode: LiveMicrophoneMode, muted: Bool = false) {
            control.onUpdate?(.init(context: context, phase: .connected, muted: muted, microphoneMode: mode,
                                    activity: .thinking))
        }
        publish(.handsFree)
        calls.setMicrophoneMode(.waiting, callID: context.id)
        publish(.waiting)
        calls.setMicrophoneMode(.held, callID: UUID())
        publish(.waiting, muted: true)
        calls.setMicrophoneMode(.held, callID: context.id)
        XCTAssertEqual(control.modes, [.waiting])
        publish(.waiting)
        calls.setMicrophoneMode(.held, callID: context.id)
        publish(.held)
        calls.showChat()
        XCTAssertFalse(calls.isShowingCall)
        publish(.waiting)
        calls.setMicrophoneMode(.held, callID: context.id)
        publish(.held)
        calls.showCall()
        XCTAssertEqual(control.modes, [.waiting, .held, .waiting, .held, .waiting])
        XCTAssertNil(control.requestedMute)
        XCTAssertEqual(calls.snapshot?.context, context)
        XCTAssertEqual(control.endCount, 0)
    }

    func testHoldInputGateTracksInterleavedSourcesAndStaleReleases() {
        let context = LAAEmployeeCallContext(profile: "laa-cto", name: "Ada", conversationID: nil)
        let snapshot = LAAEmployeeCallSnapshot(context: context, phase: .connected, microphoneMode: .waiting)
        var gate = LAAHoldInputGate()
        XCTAssertEqual(gate.begin(callID: context.id, source: .gesture, snapshot: snapshot, sceneActive: true), .engage)
        XCTAssertEqual(gate.begin(callID: context.id, source: .key, snapshot: snapshot, sceneActive: true), .none)
        XCTAssertEqual(gate.end(callID: context.id, source: .gesture), .none)
        XCTAssertEqual(gate.end(callID: context.id, source: .key), .release)
        XCTAssertEqual(gate.end(callID: context.id, source: .key), .none)
        XCTAssertEqual(gate.begin(callID: context.id, source: .key, snapshot: snapshot, sceneActive: false), .none)
        XCTAssertEqual(gate.begin(callID: context.id, source: .key, snapshot: snapshot, sceneActive: true), .engage)
        XCTAssertEqual(gate.cancel(callID: UUID()), .none)
        XCTAssertEqual(gate.cancel(callID: context.id), .release)
        XCTAssertEqual(gate.end(callID: context.id, source: .key), .none)
    }

    func testHoldGateKeepsHeldAcrossInterleavedGestureAndKeyUntilLastRelease() throws {
        let control = FakeControl()
        let calls = LAAEmployeeCallCoordinator(control: control)
        calls.start(profile: "laa-cto", name: "Ada", conversationID: "interleaved")
        let context = try XCTUnwrap(control.context)
        control.publish(mode: .waiting)

        calls.holdDown(.gesture, callID: context.id)
        XCTAssertEqual(control.modes, [.held])
        control.publish(mode: .held)

        calls.holdDown(.key, callID: context.id)
        XCTAssertEqual(control.modes, [.held])

        calls.holdUp(.gesture, callID: context.id)
        XCTAssertEqual(control.modes, [.held])

        calls.holdUp(.key, callID: context.id)
        XCTAssertEqual(control.modes, [.held, .waiting])
        control.publish(mode: .waiting)

        calls.holdDown(.key, callID: context.id)
        control.publish(mode: .held)
        calls.holdDown(.gesture, callID: context.id)
        calls.holdUp(.key, callID: context.id)
        XCTAssertEqual(control.modes, [.held, .waiting, .held])
        calls.holdUp(.gesture, callID: context.id)
        XCTAssertEqual(control.modes, [.held, .waiting, .held, .waiting])
    }

    func testHoldGateDropsStaleReleasesAndDoesNotReopenAfterCancel() throws {
        let control = FakeControl()
        let calls = LAAEmployeeCallCoordinator(control: control)
        calls.start(profile: "laa-cto", name: "Ada", conversationID: "stale")
        let context = try XCTUnwrap(control.context)
        control.publish(mode: .waiting)

        calls.holdDown(.key, callID: context.id)
        control.publish(mode: .held)
        XCTAssertEqual(control.modes, [.held])

        calls.holdUp(.key, callID: UUID())
        XCTAssertEqual(control.modes, [.held])

        calls.holdDown(.key, callID: context.id)
        XCTAssertEqual(control.modes, [.held])

        calls.cancelHold(callID: context.id)
        XCTAssertEqual(control.modes, [.held, .waiting])
        control.publish(mode: .waiting)

        calls.holdUp(.key, callID: context.id)
        XCTAssertEqual(control.modes, [.held, .waiting])

        calls.holdDown(.key, callID: context.id)
        XCTAssertEqual(control.modes, [.held, .waiting, .held])
        control.publish(mode: .held)
        calls.holdUp(.key, callID: context.id)
        XCTAssertEqual(control.modes, [.held, .waiting, .held, .waiting])
    }

    func testHoldGateCancelsOnSceneBackgroundFocusLossInterruptionAndDisconnect() throws {
        let control = FakeControl()
        let calls = LAAEmployeeCallCoordinator(control: control)
        calls.start(profile: "laa-cto", name: "Ada", conversationID: "cancel")
        let context = try XCTUnwrap(control.context)
        control.publish(mode: .waiting)

        calls.holdDown(.key, callID: context.id, sceneActive: false)
        XCTAssertEqual(control.modes, [])

        calls.holdDown(.gesture, callID: context.id)
        control.publish(mode: .held)
        calls.holdDown(.key, callID: context.id)
        XCTAssertEqual(control.modes, [.held])

        calls.holdUp(.key, callID: context.id)
        XCTAssertEqual(control.modes, [.held])

        calls.cancelHold(callID: context.id)
        XCTAssertEqual(control.modes, [.held, .waiting])
        control.publish(mode: .waiting)
        calls.holdUp(.gesture, callID: context.id)
        XCTAssertEqual(control.modes, [.held, .waiting])

        calls.holdDown(.gesture, callID: context.id)
        control.publish(mode: .held)
        XCTAssertEqual(control.modes, [.held, .waiting, .held])
        control.publish(mode: .waiting)
        XCTAssertEqual(control.modes, [.held, .waiting, .held, .waiting])
        calls.holdUp(.gesture, callID: context.id)
        XCTAssertEqual(control.modes, [.held, .waiting, .held, .waiting])

        calls.holdDown(.key, callID: context.id)
        control.publish(mode: .held)
        XCTAssertEqual(control.modes, [.held, .waiting, .held, .waiting, .held])
        control.publish(mode: .held, muted: true)
        XCTAssertEqual(control.modes, [.held, .waiting, .held, .waiting, .held, .waiting])
        calls.holdUp(.key, callID: context.id)
        XCTAssertEqual(control.modes, [.held, .waiting, .held, .waiting, .held, .waiting])

        control.publish(mode: .waiting, muted: false)
        calls.holdDown(.key, callID: context.id)
        control.publish(mode: .held)
        XCTAssertEqual(control.modes, [.held, .waiting, .held, .waiting, .held, .waiting, .held])
        control.publish(mode: .held, phase: .failed("disconnected"))
        XCTAssertEqual(control.modes, [.held, .waiting, .held, .waiting, .held, .waiting, .held, .waiting])
        calls.holdUp(.key, callID: context.id)
        XCTAssertEqual(control.modes, [.held, .waiting, .held, .waiting, .held, .waiting, .held, .waiting])
    }

    func testHoldGateDropsOldCallReleasesAfterEndAndNewCall() throws {
        let control = FakeControl()
        let calls = LAAEmployeeCallCoordinator(control: control)
        calls.start(profile: "laa-cto", name: "Ada", conversationID: "first")
        let first = try XCTUnwrap(control.context)
        control.publish(mode: .waiting)
        calls.holdDown(.key, callID: first.id)
        control.publish(mode: .held)
        XCTAssertEqual(control.modes, [.held])

        control.publish(mode: .held, phase: .ended)
        XCTAssertEqual(control.modes, [.held, .waiting])
        XCTAssertNil(calls.snapshot)
        calls.holdUp(.key, callID: first.id)
        XCTAssertEqual(control.modes, [.held, .waiting])

        calls.start(profile: "laa-cto", name: "Ada", conversationID: "second")
        let second = try XCTUnwrap(control.context)
        XCTAssertNotEqual(first.id, second.id)
        control.publish(mode: .waiting)
        calls.holdDown(.key, callID: first.id)
        XCTAssertEqual(control.modes, [.held, .waiting])
        calls.holdDown(.key, callID: second.id)
        XCTAssertEqual(control.modes, [.held, .waiting, .held])
        control.publish(mode: .held)
        calls.holdUp(.key, callID: first.id)
        XCTAssertEqual(control.modes, [.held, .waiting, .held])
        calls.holdUp(.key, callID: second.id)
        XCTAssertEqual(control.modes, [.held, .waiting, .held, .waiting])
    }

    func testHoldGateReleasesOnChatAndCallSwitchWithoutReopening() throws {
        let control = FakeControl()
        let calls = LAAEmployeeCallCoordinator(control: control)
        calls.start(profile: "laa-cto", name: "Ada", conversationID: "switch")
        let context = try XCTUnwrap(control.context)
        control.publish(mode: .waiting)

        calls.holdDown(.key, callID: context.id)
        control.publish(mode: .held)
        calls.showChat()
        XCTAssertEqual(control.modes, [.held, .waiting])
        XCTAssertFalse(calls.isShowingCall)
        control.publish(mode: .waiting)
        calls.holdUp(.key, callID: context.id)
        XCTAssertEqual(control.modes, [.held, .waiting])

        calls.holdDown(.key, callID: context.id)
        control.publish(mode: .held)
        calls.showCall()
        XCTAssertEqual(control.modes, [.held, .waiting, .held, .waiting])
        XCTAssertTrue(calls.isShowingCall)
        calls.holdUp(.key, callID: context.id)
        XCTAssertEqual(control.modes, [.held, .waiting, .held, .waiting])
    }

    func testDefaultCallIsUnavailableOnlyWhileAnEmployeePlanIsPending() {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.setGeminiLiveEnabled(true)
        app.isConnected = true
        XCTAssertNil(app.phoneVoiceUnavailableReason)
        app.laaStaffCallPlan = app.laaEmployeeCallPlan(profile: "laa-cto")
        XCTAssertEqual(app.phoneVoiceUnavailableReason, LAACopy.otherCallInProgress)
        XCTAssertTrue(LAACopy.dictationDuringCallHint.contains(LAACopy.otherCallInProgress))
        XCTAssertFalse(app.canStartPhoneVoiceConversation)
        app.laaStaffCallPlan = nil
        XCTAssertNil(app.phoneVoiceUnavailableReason)
    }

    func testUnsupportedServerFeaturesDoNotAskForPluginUpdates() {
        XCTAssertEqual(GPTLiveAvailability.pluginMissing.userFacingReason, LAACopy.gptLiveUnavailable)
        XCTAssertEqual(GPTLiveClientError.notAPIKey(nil).errorDescription, LAACopy.gptLiveAPIUnavailable)
        XCTAssertEqual(GeminiLiveAvailability.pluginMissing.userFacingReason, LAACopy.serverFeatureUnavailable)
        XCTAssertEqual(GeminiLiveAvailability.pluginMissing.userFacingReason(for: .qwen), LAACopy.serverFeatureUnavailable)
        XCTAssertEqual(GrokLiveAvailability.pluginMissing.userFacingReason, LAACopy.serverFeatureUnavailable)
        XCTAssertEqual(VoiceSetupIssue.notifierPluginMissing.message, LAACopy.serverFeatureUnavailable)
        XCTAssertEqual(GPTLiveSession.voiceNote(requested: "vale", applied: nil), LAACopy.voiceNotConfirmed)
        XCTAssertEqual(AppState.chatTakeoverFailureMessage(ChatTakeoverError.pluginMissing), LAACopy.serverFeatureUnavailable)
        XCTAssertEqual(AppState.chatTakeoverFailureMessage(ChatTakeoverError.malformed), LAACopy.unreadableServerResponse)
        XCTAssertEqual(WatchGPTLiveSetup.statusUnavailableReason, LAACopy.watchVoiceStatusUnavailable)
        let watchModes: [WatchDirectBroker.AudioGrantMode] = [.gpt, .grok, .local]
        for mode in watchModes {
            XCTAssertEqual(WatchDirectBroker.unavailableGrantReason(mode), LAACopy.watchCallUnavailable)
        }
        XCTAssertEqual(ShortcutLogError.pluginTooOld.message, LAACopy.shortcutEventKept)
        XCTAssertEqual(ShortcutLogError.pluginMissing.message, LAACopy.shortcutEventNotKept)
        XCTAssertEqual(SpeechServerStatus.pluginMissingReason, LAACopy.speechServerUnavailable)
        XCTAssertEqual(SpeechServerVoiceStatus.pluginMissingReason, LAACopy.speechServerUnavailable)
        XCTAssertEqual(LocalLiveProtocol.pluginMissingReason, LAACopy.localLiveUnavailable)
        XCTAssertEqual(VoiceSetupIssue.notifierPluginMissing.carPlayTitleVariants, [LAACopy.serverUnavailableTitle])
        XCTAssertFalse(VoiceCallbackAvailability.unsupported.refusal.lowercased().contains("update"))
        XCTAssertEqual(GroupRoomFilesClient.Failure.malformed.errorDescription, LAACopy.unreadableServerResponse)
        XCTAssertEqual(ReplySourcesClient.Failure.malformed.errorDescription, LAACopy.unreadableServerResponse)
        XCTAssertTrue(PhoneSyncPause.pluginMissing.message.contains("一時停止"))
        XCTAssertTrue(HealthSyncPause.pluginMissing.message.contains("一時停止"))
        XCTAssertTrue(LocationSyncPause.pluginMissing.message.contains("一時停止"))
        for text in [LAACopy.artifactsUnavailable, LAACopy.workspaceActionsUnavailable,
                     LAACopy.groupFilesUnavailable, LAACopy.gptLiveUnavailable] {
            XCTAssertTrue(text.hasPrefix("このMacでは") && text.hasSuffix("を利用できません"))
            XCTAssertFalse(text.lowercased().contains("plugin"))
            XCTAssertFalse(text.contains("更新"))
        }
    }

    func testStaffProfilesAndUnknownProfile() {
        let expected: [String: String] = ["monet": "Monet", "cmo": "Flora", "cfo": "Morgan",
                                          "cpo": "Kepler", "cto": "Ada", "clo": "Solon",
                                          "cso": "Talos", "design": "Iris", "researcher": "Fermi",
                                          "reviewer": "Veritas", "argus": "Argus", "cro": "Shannon",
                                          "monet-uncensored": "Monet（無検閲）"]
        for (id, name) in expected {
            XCTAssertEqual(LAAStaff(profile: "laa-\(id)")?.name, name)
        }
        XCTAssertNil(LAAStaff(profile: "default"))
        XCTAssertNil(LAAStaff(profile: "laa-other"))
        // Retired / backend-only profiles stay hidden from Chat.
        for retired in ["laa-ciel", "laa-ciel-uncensored", "laa-cos", "laa-cio", "laa-duet", "laa-soap"] {
            XCTAssertNil(LAAStaff(profile: retired))
        }
    }

    func testFermiAndIrisHaveIndependentGeminiCallVoicesAndPlans() {
        XCTAssertTrue(LAAStaff.researcher.supportsCalls)
        XCTAssertTrue(LAAStaff.design.supportsCalls)
        XCTAssertTrue(LAAStaff.reviewer.supportsCalls)
        XCTAssertEqual(LAAStaff.researcher.defaultCallVoice(engine: .geminiLive), "Sadaltager")
        XCTAssertEqual(LAAStaff.design.defaultCallVoice(engine: .geminiLive), "Aoede")
        XCTAssertEqual(LAAStaff.reviewer.defaultCallVoice(engine: .geminiLive), "Erinome")
        for staff in [LAAStaff.researcher, .design, .reviewer] {
            let plan = LAAEmployeeCallPlan.make(profile: "laa-\(staff.rawValue)", engine: .geminiLive, savedVoice: nil)
            XCTAssertEqual(plan?.profile, "laa-\(staff.rawValue)")
            XCTAssertEqual(plan?.voice, staff.defaultCallVoice(engine: .geminiLive))
        }
    }

    /// Dots (派遣社員) is retired from Hortensia (owner, 2026-12-14): like Soap it has no
    /// chat link, call or employee widget even while Hermes keeps its profile folder.
    func testDotsRetiredAndSoapBackendOnly() {
        let dots = WidgetWorkspaceID(dashboardID: UUID(), profile: "laa-monet-dots")
        XCTAssertNil(WidgetLaunchLink(action: .employeeChat, workspace: dots, reference: nil))
        XCTAssertNil(LAAStaff(profile: "laa-monet-dots"))
        XCTAssertNil(LAAWidgetEmployee.forProfile("laa-monet-dots"))
        XCTAssertNil(LAAEmployeeCallPlan.make(profile: "laa-monet-dots", engine: .localLive, savedVoice: nil))
        XCTAssertTrue(LAAStaff.isHidden(profile: "laa-monet-dots"))

        let soap = WidgetWorkspaceID(dashboardID: UUID(), profile: "laa-soap")
        XCTAssertNil(WidgetLaunchLink(action: .employeeChat, workspace: soap, reference: nil))
        XCTAssertNil(LAAWidgetEmployee.forProfile("laa-soap"))
        XCTAssertNil(LAAEmployeeCallPlan.make(profile: "laa-soap", engine: .localLive, savedVoice: nil))
        XCTAssertNil(LAAEmployeeCallPlan.make(profile: "laa-soap", engine: .geminiLive, savedVoice: nil))
        XCTAssertTrue(LAAStaff.isHidden(profile: "laa-soap"))
    }

    func testEveryStaffProfileSupportsEmployeeChatAndURLRoundTrip() throws {
        let dashboardID = UUID()
        for staff in LAAStaff.allCases {
            let workspace = WidgetWorkspaceID(dashboardID: dashboardID, profile: "laa-\(staff.rawValue)")
            let link = try XCTUnwrap(
                WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: nil),
                "Employee chat must allow \(workspace.profile)")
            XCTAssertEqual(link.workspace, workspace)
            XCTAssertEqual(link.action, .employeeChat)
            XCTAssertEqual(WidgetLaunchLink(url: link.url), link, "URL must preserve \(workspace.profile)")
        }
        XCTAssertNil(WidgetLaunchLink(action: .employeeChat,
            workspace: WidgetWorkspaceID(dashboardID: dashboardID, profile: "laa-unknown"), reference: nil))
    }

    func testCallKitPresentationUsesBundledIconAndStaffNames() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "callkit-icon-template-120", withExtension: "png"))
        let configuration = LAACallKitPresentation.configuration()
        XCTAssertEqual(configuration.iconTemplateImageData, try Data(contentsOf: url))
        XCTAssertEqual(LAACallKitPresentation.localizedName, "LAA")
        for staff in LAAStaff.allCases {
            XCTAssertEqual(LAACallKitPresentation.callerName(profile: "laa-\(staff.rawValue)", fallback: "original"), staff.name)
        }
        XCTAssertEqual(LAACallKitPresentation.callerName(profile: "default", fallback: "original"), "original")
        XCTAssertEqual(LAACallKitPresentation.outgoingUpdate(name: "Talos").localizedCallerName, "Talos")
    }

    func testLegacyDefaultCallerNameKeepsNamedProfilesAndUsesMonetFallback() {
        XCTAssertEqual(HermesCallerName.name(profile: nil, mainName: nil), "Monet")
        XCTAssertEqual(HermesCallerName.name(profile: "default", mainName: "Hermes"), "Monet")
        XCTAssertEqual(HermesCallerName.name(profile: "default", mainName: "Hermes", profileName: "Ada"), "Ada")
        XCTAssertEqual(HermesCallerName.name(profile: "default", mainName: "Morgan", profileName: "Ada"), "Morgan")
        XCTAssertEqual(HermesCallCopy.missedCallTitle(from: "Hermes"), HermesCallCopy.missedCallTitle(from: "Monet"))
    }

    func testPlacedCallNameFollowsConversationAndKeepsDefaultName() {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let appState = harness.appState
        appState.setActiveProfileForTesting("default")
        let defaultName = HermesCallerName.name(profile: "default", mainName: appState.profileDisplayName("default"))
        XCTAssertEqual(appState.placedCallName, defaultName)

        appState.noteBotChatSessionForTesting("staff-chat", profile: "laa-cso")
        appState.activeSessionId = "staff-chat"
        XCTAssertEqual(appState.placedCallName, "Talos")

        appState.setActiveProfileForTesting("laa-cfo")
        XCTAssertEqual(appState.placedCallName, "Talos")
        appState.laaStaffCallPlan = appState.laaEmployeeCallPlan(profile: "laa-cto")
        XCTAssertEqual(appState.placedCallName, "Ada", "a widget call names its selected employee")
        appState.laaStaffCallPlan = nil
        appState.activeSessionId = nil
        XCTAssertEqual(appState.placedCallName, "Morgan")
    }

    func testProviderConsentStartsOnlyAfterAcceptedSheetDismisses() {
        let control = FakeControl()
        control.consent = .geminiLive
        let calls = LAAEmployeeCallCoordinator(control: control)
        calls.start(profile: "laa-monet", name: "Monet", conversationID: "chat-one")
        XCTAssertEqual(calls.consentRequest?.mode, .geminiLive)
        XCTAssertNil(calls.snapshot)
        calls.answerConsent(false)
        calls.consentDidDismiss()
        XCTAssertNil(control.context)
        XCTAssertNil(control.grantedConsent)

        calls.start(profile: "laa-monet", name: "Monet", conversationID: "chat-one")
        calls.answerConsent(true)
        XCTAssertEqual(control.grantedConsent, .geminiLive)
        XCTAssertNil(calls.snapshot)
        calls.consentDidDismiss()
        XCTAssertEqual(control.context?.conversationID, "chat-one")
        XCTAssertTrue(calls.isShowingCall)
    }

    func testComposerCallUsesTheEmployeeConversationAndReturnsToIt() {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.setActiveProfileForTesting("default")
        app.noteBotChatSessionForTesting("morgan-chat", profile: "laa-cfo")
        app.activeSessionId = "morgan-chat"
        let control = FakeControl()
        let calls = LAAEmployeeCallCoordinator(control: control)

        XCTAssertTrue(calls.startEmployeeConversation(app))
        XCTAssertEqual(control.context?.profile, "laa-cfo")
        XCTAssertEqual(control.context?.name, "Morgan")
        XCTAssertEqual(control.context?.conversationID, "morgan-chat")
        XCTAssertEqual(app.activeProfile, "default")
        let first = control.context?.id
        app.laaStaffCallPlan = app.laaEmployeeCallPlan(profile: "laa-cfo")
        calls.showChat()
        XCTAssertNil(LAAEmployeeCallAvailability.reason(appState: app, bridge: .paired, calls: calls))
        XCTAssertTrue(calls.startEmployeeConversation(app))
        XCTAssertTrue(calls.isShowingCall)
        XCTAssertEqual(control.context?.id, first)
        calls.end()
        app.laaStaffCallPlan = nil
        app.activeSessionId = nil
        XCTAssertFalse(calls.startEmployeeConversation(app))
    }

    func testTheUncensoredMonetOnlyHasAnIsolatedLocalCall() {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.setActiveProfileForTesting("default")
        let calls = LAAEmployeeCallCoordinator(control: FakeControl())
        app.noteBotChatSessionForTesting("uncensored-chat", profile: "laa-monet-uncensored")
        app.activeSessionId = "uncensored-chat"
        XCTAssertNil(LAAEmployeeCallAvailability.reason(appState: app, bridge: .paired, calls: calls))
        XCTAssertTrue(calls.startEmployeeConversation(app))
        XCTAssertNil(app.laaEmployeeCallPlan(profile: "laa-monet-uncensored", route: .engine(.geminiLive)))
        XCTAssertTrue(app.laaEmployeeCallPlan(profile: "laa-monet-uncensored", route: .engine(.localLive))?.isIsolatedUncensoredCall == true)
    }

    func testBindingVoiceControlRefreshesAvailability() {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let calls = LAAEmployeeCallCoordinator(control: LAAEmployeeVoiceControl())
        XCTAssertEqual(calls.unavailableReason, "通話を準備中です")
        var notifications = 0
        let observer = calls.objectWillChange.sink { _ in notifications += 1 }
        calls.bindVoiceControl(harness.appState)
        XCTAssertEqual(notifications, 1)
        XCTAssertNil(calls.unavailableReason)
        observer.cancel()
    }

    func testVoiceAdapterTracksRealStatusAndExternalEnd() async {
        let fake = FakeVoiceHost()
        fake.voiceStatus = LAAEmployeeVoiceStatus(phase: .connected, muted: true, speaker: false,
                                                   nativeRoute: true, level: 0.4)
        fake.resolvedConversation = "new-chat"
        let control = LAAEmployeeVoiceControl(host: fake.makeHost())
        let connected = expectation(description: "voice connected")
        let updated = expectation(description: "voice updated")
        let ended = expectation(description: "voice ended externally")
        var snapshots: [LAAEmployeeCallSnapshot] = []
        control.onUpdate = { snapshot in
            snapshots.append(snapshot)
            if snapshot.phase == .connected, snapshots.count == 1 { connected.fulfill() }
            else if snapshot.phase == .connected { updated.fulfill() }
            else if snapshot.phase == .ended { ended.fulfill() }
        }
        let context = LAAEmployeeCallContext(profile: "laa-monet", name: "Monet", conversationID: nil)
        control.start(context)
        await fulfillment(of: [connected], timeout: 5)
        XCTAssertEqual(snapshots.last?.context.conversationID, "new-chat")
        XCTAssertEqual(snapshots.last?.audioLevel, 0.4)
        XCTAssertEqual(snapshots.last?.speaking, false)
        XCTAssertEqual(snapshots.last?.usesSystemRoutePicker, true)
        XCTAssertNotNil(snapshots.last?.connectedAt)
        XCTAssertEqual(fake.beginCount, 1)
        control.setMuted(false)
        control.setSpeaker(true)
        XCTAssertEqual(fake.mute, false)
        XCTAssertEqual(fake.speaker, true)
        fake.voiceStatus.muted = false
        fake.voiceStatus.level = nil
        fake.voiceStatus.speaking = true
        fake.voiceStatus.voiceNote = "選んだ声を確認できません"
        fake.changed.send()
        await fulfillment(of: [updated], timeout: 5)
        XCTAssertNil(snapshots.last?.audioLevel)
        XCTAssertEqual(snapshots.last?.speaking, true)
        XCTAssertEqual(snapshots.last?.voiceNote, "選んだ声を確認できません")
        fake.voiceStatus.phase = .ended
        fake.changed.send()
        await fulfillment(of: [ended], timeout: 5)
        XCTAssertEqual(snapshots.last?.phase, .ended)
        XCTAssertEqual(fake.endCount, 0)
    }

    func testVoiceAdapterAdoptsAnExistingCallWithoutOpeningAnother() {
        let fake = FakeVoiceHost()
        fake.canAdopt = true
        fake.voiceStatus = LAAEmployeeVoiceStatus(phase: .connected)
        let control = LAAEmployeeVoiceControl(host: fake.makeHost())
        let context = LAAEmployeeCallContext(profile: "default", name: "Monet", conversationID: nil)
        var updates: [LAAEmployeeCallSnapshot] = []
        control.onUpdate = { updates.append($0) }

        XCTAssertTrue(control.adopt(context))
        XCTAssertFalse(control.adopt(context), "a second entry cannot take over an existing call")
        XCTAssertEqual(fake.openCount, 0)
        XCTAssertEqual(fake.beginCount, 1)
        XCTAssertEqual(updates.last?.phase, .connected)
        control.end()
        XCTAssertEqual(fake.endCount, 1)
        XCTAssertEqual(updates.last?.phase, .ended)
    }

    func testCoordinatorPresentsAnExistingVoiceCallAsMonet() {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.setActiveProfileForTesting("default")
        let calls = LAAEmployeeCallCoordinator(control: LAAEmployeeVoiceControl())
        calls.adoptVoiceIfNeeded(app)
        XCTAssertNil(calls.snapshot)
        app.showVoiceSheet = true
        calls.adoptVoiceIfNeeded(app)
        XCTAssertEqual(calls.snapshot?.context.name, "Monet")
        XCTAssertTrue(calls.isShowingCall)
        let id = calls.snapshot?.context.id
        calls.adoptVoiceIfNeeded(app)
        XCTAssertEqual(calls.snapshot?.context.id, id)
        calls.end()
        XCTAssertNil(calls.snapshot)
    }

    func testAdoptedIdleLiveCallShowsFailureAndCanClose() {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.showGeminiLiveSheet = true
        let calls = LAAEmployeeCallCoordinator(control: LAAEmployeeVoiceControl())
        calls.adoptVoiceIfNeeded(app)
        if case .failed = calls.snapshot?.phase {} else { XCTFail("An idle presented call must remain dismissible") }
        calls.end()
        XCTAssertFalse(app.showGeminiLiveSheet)
        XCTAssertNil(calls.snapshot)
    }

    func testShortcutCallDoesNotInheritAnUnrelatedOpenChat() {
        let fresh = LAAEmployeeCallCoordinator.existingIdentity(
            activeProfile: "default", conversationProfile: "laa-cfo", conversationID: "old-chat",
            employeeProfile: nil, isClassic: false, thread: nil)
        XCTAssertEqual(fresh.profile, "default")
        XCTAssertNil(fresh.conversationID)

        let thread = VoiceThreadTarget(runtimeSessionID: "live-chat", storedSessionID: "saved-chat",
                                       title: "Chat", profile: "laa-cfo")
        let attached = LAAEmployeeCallCoordinator.existingIdentity(
            activeProfile: "default", conversationProfile: "laa-cfo", conversationID: "live-chat",
            employeeProfile: nil, isClassic: false, thread: thread)
        XCTAssertEqual(attached.profile, "laa-cfo")
        XCTAssertEqual(attached.conversationID, "live-chat")
    }

    func testEndingPendingVoiceOpenCannotRestartIt() async {
        let fake = FakeVoiceHost()
        fake.holdOpen = true
        let began = expectation(description: "open waiting")
        fake.didBegin = { began.fulfill() }
        let control = LAAEmployeeVoiceControl(host: fake.makeHost())
        var snapshots: [LAAEmployeeCallSnapshot] = []
        control.onUpdate = { snapshots.append($0) }
        let context = LAAEmployeeCallContext(profile: "laa-monet", name: "Monet", conversationID: "chat")
        control.start(context)
        await fulfillment(of: [began], timeout: 5)
        control.end()
        fake.pendingOpen?.resume(returning: .opened(context))
        fake.pendingOpen = nil
        await Task.yield()
        XCTAssertEqual(fake.endCount, 1)
        XCTAssertEqual(fake.beginCount, 0)
        XCTAssertEqual(snapshots.map(\.phase), [.ended])
    }

    func testVoiceOpenFailureRemainsAvailableToDismiss() async {
        let fake = FakeVoiceHost()
        fake.failOpen = true
        let control = LAAEmployeeVoiceControl(host: fake.makeHost())
        let calls = LAAEmployeeCallCoordinator(control: control)
        let failed = expectation(description: "voice open failed")
        let observation = calls.$snapshot.sink { snapshot in
            if case .failed = snapshot?.phase { failed.fulfill() }
        }
        calls.start(profile: "laa-monet", name: "Monet", conversationID: "chat")
        await fulfillment(of: [failed], timeout: 5)
        calls.showChat()
        calls.showCall()
        XCTAssertTrue(calls.isShowingCall)
        calls.end()
        XCTAssertNil(calls.snapshot)
        XCTAssertEqual(fake.endCount, 1)
        observation.cancel()
    }

    func testDefaultProfileKeepsExistingClassicCallAndChat() async {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        harness.appState.activeSessionId = "session-1"
        let kit = FakePlacedCallKit()
        let placed = makePlacedCallsForTesting(appState: harness.appState, kit: kit)
        let control = LAAEmployeeVoiceControl()
        control.bind(harness.appState)
        let calls = LAAEmployeeCallCoordinator(control: control)
        calls.start(profile: "default", name: "LAA", conversationID: "session-1")
        for _ in 0..<1_000 where !placed.isWaitingForCallAudio { await Task.yield() }
        XCTAssertTrue(placed.isWaitingForCallAudio)
        XCTAssertFalse(harness.appState.showVoiceSheet)
        kit.onPlacedCallStarted?()
        kit.onPlacedCallAudioActivated?()
        for _ in 0..<1_000 where calls.snapshot?.phase != .connected { await Task.yield() }
        XCTAssertTrue(harness.appState.showVoiceSheet)
        XCTAssertTrue(harness.controller.hasLiveVoiceSession)
        XCTAssertEqual(calls.snapshot?.phase, .connected)
        XCTAssertEqual(calls.snapshot?.context.profile, "default")
        XCTAssertEqual(calls.snapshot?.context.conversationID, "session-1")
        calls.showChat()
        XCTAssertFalse(calls.isShowingCall)
        calls.showCall()
        calls.end()
        XCTAssertFalse(harness.appState.showVoiceSheet)
        XCTAssertNil(calls.snapshot)
        XCTAssertEqual(harness.appState.activeSessionId, "session-1")
        XCTAssertEqual(harness.appState.conversationIdentityProfile, "default")
        XCTAssertEqual(kit.endRequests, 1)
        kit.onPlacedCallEnded?(false)
    }

    func testSystemHangupDuringCallKitActivationReturnsToChat() async {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        harness.appState.activeSessionId = "session-1"
        let kit = FakePlacedCallKit()
        let placed = makePlacedCallsForTesting(appState: harness.appState, kit: kit)
        let control = LAAEmployeeVoiceControl()
        control.bind(harness.appState)
        let calls = LAAEmployeeCallCoordinator(control: control)
        calls.start(profile: "default", name: "LAA", conversationID: "session-1")
        for _ in 0..<1_000 where !placed.isWaitingForCallAudio { await Task.yield() }
        XCTAssertTrue(placed.isWaitingForCallAudio)
        kit.onPlacedCallStarted?()
        kit.onPlacedCallEnded?(true)
        for _ in 0..<1_000 where calls.snapshot != nil { await Task.yield() }
        XCTAssertNil(calls.snapshot)
        XCTAssertFalse(calls.isShowingCall)
        XCTAssertEqual(harness.appState.activeSessionId, "session-1")
        XCTAssertFalse(harness.appState.showVoiceSheet)
    }

    #if targetEnvironment(macCatalyst)
    func testReceiptlessMacUsesBundledStaffWithoutManagedAssetValidation() throws {
        if let receipt = Bundle.main.appStoreReceiptURL, FileManager.default.fileExists(atPath: receipt.path) {
            throw XCTSkip("Requires a receiptless Mac host")
        }
        XCTAssertFalse(LAAAssetPackHost.supportsManagedAssetPacks)
        LAAAssetPackBootstrap.activateIfNeeded()
        let avatar = try XCTUnwrap(StaffAssetResolver.bundled.resolve(profile: "laa-monet").avatar)
        XCTAssertTrue(avatar.standardizedFileURL.path.hasPrefix(Bundle.main.bundleURL.standardizedFileURL.path + "/"))
    }
    #endif

    func testBundledAssetsResolveOnlyWhatIsPresent() {
        let root = URL(fileURLWithPath: "/test-bundle", isDirectory: true)
        let paths: Set<String> = ["/test-bundle/staff", "/test-bundle/staff/monet/monet-avatar-512.png",
                                  "/test-bundle/staff/monet/monet-idle-512.mov",
                                  "/test-bundle/staff/monet/monet-turn.heic",
                                  "/test-bundle/callkit-icon-template-120.png"]
        let resolver = StaffAssetResolver(root: root, exists: { paths.contains($0.path) })
        let monet = resolver.resolve(profile: "laa-monet")
        XCTAssertEqual(monet.avatar?.path, "/test-bundle/staff/monet/monet-avatar-512.png")
        XCTAssertNotNil(monet.loop)
        XCTAssertNotNil(monet.turn)
        XCTAssertNil(resolver.resolve(profile: "laa-cfo").turn)
        XCTAssertNil(resolver.resolve(profile: "laa-monet-uncensored").avatar)
        XCTAssertNil(monet.hero)
        XCTAssertNil(resolver.resolve(profile: "laa-cfo").avatar)
        XCTAssertNotNil(resolver.resolve(profile: "default").defaultMark)
        XCTAssertEqual(resolver.resolve(profile: "unknown"), StaffAssets())
    }

    func testAdoptedStaffAssetsAreInTheAppBundle() {
        for staff in LAAStaff.allCases {
            let assets = StaffAssetResolver.bundled.resolve(profile: "laa-\(staff.rawValue)")
            XCTAssertNotNil(assets.avatar, "Missing avatar for \(staff.rawValue)")
            XCTAssertNotNil(assets.hero, "Missing hero for \(staff.rawValue)")
            XCTAssertTrue(staff.hasAdoptedMascotAssets, "Expected adopted mascot assets for \(staff.rawValue)")
            XCTAssertNotNil(assets.loop, "Missing loop for \(staff.rawValue)")
            XCTAssertNotNil(assets.turn, "Missing turn for \(staff.rawValue)")
            if [LAAStaff.cmo, .cpo, .clo].contains(staff) {
                XCTAssertNotNil(assets.thinkingLoop)
                XCTAssertNotNil(assets.researchLoop)
                XCTAssertNotNil(assets.callIdleLoop)
            }
        }
        XCTAssertNotNil(StaffAssetResolver.bundled.resolve(profile: "default").defaultMark)
    }

    func testTheLoopRunsFasterWhileTheEmployeeIsActive() {
        XCTAssertEqual(StaffAvatarActivity.resting.playbackRate, 1)
        XCTAssertGreaterThan(StaffAvatarActivity.lively.playbackRate, StaffAvatarActivity.resting.playbackRate)
    }

    func testEveryMascotTurnsThroughItsWholeSetOfTransparentFrames() throws {
        for staff in LAAStaff.allCases where staff.hasAdoptedMascotAssets {
            let url = try XCTUnwrap(StaffAssetResolver.bundled.resolve(profile: "laa-\(staff.rawValue)").turn)
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            XCTAssertEqual(CGImageSourceGetCount(source), 60, staff.rawValue)
            for index in [0, 30, 59] {
                let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, index, nil))
                XCTAssertEqual(frame.width, 768, staff.rawValue)
                XCTAssertNotEqual(frame.alphaInfo, .none, staff.rawValue)
                XCTAssertNotEqual(frame.alphaInfo, .noneSkipFirst, staff.rawValue)
            }
        }
    }

    /// AVFoundation composites HEVC alpha as premultiplied; straight colour
    /// shows as a white rim around the mascot on a light background.
    func testEveryLoopIsPremultiplied() async throws {
        for staff in LAAStaff.allCases where staff.hasAdoptedMascotAssets {
            let url = try XCTUnwrap(StaffAssetResolver.bundled.resolve(profile: "laa-\(staff.rawValue)").loop)
            let asset = AVURLAsset(url: url)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let track = try XCTUnwrap(tracks.first)
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            ])
            reader.add(output)
            XCTAssertTrue(reader.startReading())
            let sample = try XCTUnwrap(output.copyNextSampleBuffer())
            let buffer = try XCTUnwrap(CMSampleBufferGetImageBuffer(sample))
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
            var edge = 0, brighterThanAlpha = 0
            for y in 0..<CVPixelBufferGetHeight(buffer) {
                let row = base + y * CVPixelBufferGetBytesPerRow(buffer)
                for x in 0..<CVPixelBufferGetWidth(buffer) {
                    let pixel = row + x * 4
                    guard pixel[3] > 20, pixel[3] < 235 else { continue }
                    edge += 1
                    if max(pixel[0], pixel[1], pixel[2]) > pixel[3] &+ 8 { brighterThanAlpha += 1 }
                }
            }
            XCTAssertGreaterThan(edge, 0, staff.rawValue)
            XCTAssertLessThan(Double(brighterThanAlpha) / Double(edge), 0.06, staff.rawValue)
        }
    }

    func testTheMascotTurnsAllTheWayRoundAndComesBackTheShortWay() {
        var spin = StaffTurnSpin()
        spin.drag(dx: 1.1 / StaffTurnSpin.turnsPerPoint)
        XCTAssertGreaterThan(spin.turn, 1)
        XCTAssertEqual(spin.frame(of: 60), 6)
        spin.release(velocityX: 0)
        XCTAssertFalse(spin.isFacingFront)
        for _ in 0..<600 { spin.advance(by: 1.0 / 60) }
        XCTAssertEqual(spin.turn, 1, accuracy: 0.01)
        XCTAssertTrue(spin.isFacingFront)
        XCTAssertEqual(spin.frame(of: 60), 0)
    }

    func testTurningBackwardsKeepsTheFrameInRange() {
        var spin = StaffTurnSpin()
        spin.drag(dx: -0.25 / StaffTurnSpin.turnsPerPoint)
        XCTAssertEqual(spin.frame(of: 60), 45)
        spin.drag(dx: 0.2499 / StaffTurnSpin.turnsPerPoint)
        XCTAssertEqual(spin.frame(of: 60), 0)
    }

    func testAFlickCarriesOnAndNothingMovesWhileHeld() {
        var spin = StaffTurnSpin()
        spin.drag(dx: 10)
        let held = spin.turn
        spin.advance(by: 1)
        XCTAssertEqual(spin.turn, held)
        spin.release(velocityX: 300)
        spin.advance(by: 0.1)
        XCTAssertGreaterThan(spin.turn, held)
    }

    func testAnEmployeeWearsTheMascotWhateverHermesHolds() {
        let resolver = StaffAssetResolver.bundled
        let mascot = try? XCTUnwrap(resolver.resolve(profile: "laa-monet").avatar)
        XCTAssertEqual(AppState().profileAvatarURL(for: "laa-monet"), mascot)
        XCTAssertTrue(mascot.map(resolver.isMascot) ?? false)
        XCTAssertFalse(resolver.isMascot(URL(fileURLWithPath: "/tmp/avatar.png")))
    }

    func testTheStillLeavesOnlyOnceTheVideoIsOnScreen() {
        var policy = StaffAvatarPlaybackPolicy(visible: true, active: true, reduceMotion: false,
                                               lowPower: false, scrolling: false, hasLoop: true)
        XCTAssertTrue(policy.showsStill(videoOnScreen: false))
        XCTAssertFalse(policy.showsStill(videoOnScreen: true))
        policy.scrolling = true
        XCTAssertTrue(policy.showsStill(videoOnScreen: true))
    }

    func testLoopRequiresEveryPlaybackCondition() {
        var policy = StaffAvatarPlaybackPolicy(visible: true, active: true, reduceMotion: false,
                                               lowPower: false, scrolling: false, hasLoop: true)
        XCTAssertTrue(policy.shouldPlay)
        policy.visible = false; XCTAssertFalse(policy.shouldPlay); policy.visible = true
        policy.active = false; XCTAssertFalse(policy.shouldPlay); policy.active = true
        policy.reduceMotion = true; XCTAssertFalse(policy.shouldPlay); policy.reduceMotion = false
        policy.lowPower = true; XCTAssertFalse(policy.shouldPlay); policy.lowPower = false
        policy.scrolling = true; XCTAssertFalse(policy.shouldPlay); policy.scrolling = false
        policy.hasLoop = false; XCTAssertFalse(policy.shouldPlay)
    }

    func testUnavailableVoiceExplainsTheActualSetupIssue() {
        XCTAssertEqual(LAAEmployeeCallAvailability.voiceReason(.voiceOff), "音声をオンにしてください")
        XCTAssertEqual(LAAEmployeeCallAvailability.voiceReason(.speechRecognitionDenied), "音声認識を許可してください")
        XCTAssertEqual(LAAEmployeeCallAvailability.voiceReason(.noSpeechToText(detail: nil)), "音声入力を設定してください")
        XCTAssertEqual(LAAEmployeeCallAvailability.voiceReason(.noTextToSpeech), "音声出力を設定してください")
        XCTAssertNil(LAAEmployeeCallAvailability.voiceReason(profile: "laa-monet", canStart: false, issue: .noTextToSpeech))
        XCTAssertEqual(LAAEmployeeCallAvailability.voiceReason(profile: "default", canStart: false, issue: .noTextToSpeech),
                       "音声出力を設定してください")
    }

    func testPairingFailureExplainsItsState() {
        XCTAssertNil(LAAEmployeeCallAvailability.bridgeReason(.paired))
        XCTAssertEqual(LAAEmployeeCallAvailability.bridgeReason(.unpaired), "端末を接続すると通話できます")
        XCTAssertEqual(LAAEmployeeCallAvailability.bridgeReason(.revoked), "端末を再接続してください")
        XCTAssertEqual(LAAEmployeeCallAvailability.bridgeReason(.unauthorized), "端末を再接続してください")
        XCTAssertEqual(LAAEmployeeCallAvailability.bridgeReason(.keychainError), "接続情報を読み込めません")
    }

    func testCallRetainsConversationAndLateEventsCannotResurrectIt() {
        let control = FakeControl()
        let calls = LAAEmployeeCallCoordinator(control: control)
        calls.start(profile: "laa-monet", name: "Monet", conversationID: "chat-one")
        let initial = try! XCTUnwrap(calls.snapshot)
        XCTAssertEqual(initial.context.conversationID, "chat-one")
        XCTAssertTrue(calls.isShowingCall)
        control.publish(phase: .connected)
        calls.showChat()
        XCTAssertFalse(calls.isShowingCall)
        calls.showCall()
        XCTAssertTrue(calls.isShowingCall)
        calls.toggleMute(); XCTAssertEqual(control.requestedMute, true)
        calls.toggleSpeaker(); XCTAssertEqual(control.requestedSpeaker, true)
        calls.end(); XCTAssertEqual(calls.snapshot?.phase, .ending)
        calls.end(); XCTAssertEqual(control.endCount, 1)
        control.publish(phase: .connected)
        XCTAssertEqual(calls.snapshot?.phase, .ending)
        control.publish(phase: .ended)
        XCTAssertNil(calls.snapshot)
        XCTAssertFalse(calls.isShowingCall)
        control.onUpdate?(initial)
        XCTAssertNil(calls.snapshot)
    }

    func testUnavailableAndOtherCallCannotStartAndFailureCanClose() {
        let control = FakeControl()
        let calls = LAAEmployeeCallCoordinator(control: control)
        control.unavailableReason = "未接続"
        calls.start(profile: "laa-monet", name: "Monet", conversationID: nil)
        XCTAssertNil(calls.snapshot)
        control.unavailableReason = nil
        calls.start(profile: "laa-monet", name: "Monet", conversationID: nil)
        let first = calls.snapshot?.context.id
        calls.start(profile: "laa-cfo", name: "Morgan", conversationID: "other")
        XCTAssertEqual(calls.snapshot?.context.id, first)
        control.publish(phase: .failed("接続できません"))
        control.publish(phase: .connected)
        XCTAssertEqual(calls.snapshot?.phase, .failed("接続できません"))
        calls.end()
        XCTAssertNil(calls.snapshot)
        XCTAssertFalse(calls.isShowingCall)
    }

    func testMeasuredLevelAndElapsedAreBounded() {
        XCTAssertEqual(LAAEmployeeCallView.level(nil), 0)
        XCTAssertEqual(LAAEmployeeCallView.level(.nan), 0)
        XCTAssertEqual(LAAEmployeeCallView.level(-1), 0)
        XCTAssertEqual(LAAEmployeeCallView.level(2), 1)
        let start = Date(timeIntervalSince1970: 100)
        XCTAssertEqual(LAAEmployeeCallView.elapsed(since: start, now: start.addingTimeInterval(61)), "01:01")
        XCTAssertEqual(LAAEmployeeCallView.elapsed(since: start, now: start.addingTimeInterval(-1)), "00:00")
    }

    func testAudioRouteLabelsUseTheActualOutputName() {
        XCTAssertEqual(LAAAudioRouteLabel.labels([]), "No Audio Output")
        XCTAssertEqual(LAAAudioRouteLabel.label(type: .builtInReceiver, name: "Receiver"), "Receiver")
        XCTAssertEqual(LAAAudioRouteLabel.label(type: .builtInSpeaker, name: "Speaker"), "Speaker")
        XCTAssertEqual(LAAAudioRouteLabel.label(type: .bluetoothHFP, name: " Monet’s AirPods "), "Monet’s AirPods")
        XCTAssertEqual(LAAAudioRouteLabel.label(type: .bluetoothA2DP, name: ""), "Bluetooth")
        XCTAssertEqual(LAAAudioRouteLabel.label(type: .headphones, name: "Headphones"), "Headphones")
        XCTAssertEqual(LAAAudioRouteLabel.labels([(.builtInSpeaker, "Speaker"), (.bluetoothLE, "AirPods")]), "Speaker, AirPods")
    }

    func testCoordinatorSurvivesProfileSwitchWhileMinimizedAndReturnsOnShowCall() throws {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.isConnected = true
        app.connection = HermesConnection(baseUrl: "https://example.com", ticket: "test-ticket")
        app.client = HermesClient(connection: app.connection!, profile: "laa-researcher")
        app.setActiveProfileForTesting("laa-researcher")
        app.activeSessionId = "fermi-chat"
        app.laaStaffCallPlan = try XCTUnwrap(app.laaEmployeeCallPlan(profile: "laa-researcher"))
        app.captureVoiceCallScope(engine: .localLive, isHaru: false)
        app.showLocalLiveSheet = true
        defer {
            app.closeLocalLiveConversation()
            app.laaStaffCallPlan = nil
        }

        let control = LAAEmployeeVoiceControl()
        let calls = LAAEmployeeCallCoordinator(control: control)
        calls.adoptVoiceIfNeeded(app)
        XCTAssertEqual(calls.snapshot?.context.profile, "laa-researcher")
        XCTAssertTrue(calls.isShowingCall)

        // Opening a chat from a live call minimizes the LAA call surface without clearing live sheet flags.
        let previousRequest = app.laaMinimizeCallRequest
        XCTAssertTrue(app.openChatFromLiveCall("fermi-archive-1"))
        XCTAssertEqual(app.laaMinimizeCallRequest, previousRequest + 1)
        XCTAssertTrue(app.showLocalLiveSheet, "LAA live sheet flag must stay intact so voice control does not end the call")
        XCTAssertFalse(calls.isShowingCall, "coordinator must minimize to the chat when openChatFromLiveCall runs")
        XCTAssertEqual(calls.snapshot?.context.profile, "laa-researcher")

        // Browsing another employee's chat keeps the call snapshot alive and blocks starting a second call.
        app.setActiveProfileForTesting("laa-cfo")
        app.activeSessionId = "morgan-chat"
        XCTAssertNotNil(calls.snapshot)
        XCTAssertEqual(calls.snapshot?.context.profile, "laa-researcher")
        let availabilityReason = LAAEmployeeCallAvailability.reason(appState: app, bridge: .paired, calls: calls)
        XCTAssertNotNil(availabilityReason, "starting a second call for another employee must remain refused")
        XCTAssertTrue(
            availabilityReason == "別の通話を終了してください" || availabilityReason == "別の会話の通話を確認してください",
            "unexpected refusal copy: \(String(describing: availabilityReason))"
        )

        // Tapping LAAInCallBar invokes showCall() and restores the active call screen.
        calls.showCall()
        XCTAssertTrue(calls.isShowingCall)
        XCTAssertEqual(calls.snapshot?.context.profile, "laa-researcher")
        calls.end()
        XCTAssertNil(calls.snapshot)
        XCTAssertFalse(app.showLocalLiveSheet)
        XCTAssertNil(app.activeVoiceCallScope)
    }

    func testVoiceControlHandlesGPTLiveSheetMinimizedLiveVoiceAndActiveEngineTruth() {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.setActiveProfileForTesting("default")

        // GPT Live sheet must be recognized (not treated as `.ended`) and torn down on `end()`.
        app.showGPTLiveSheet = true
        app.captureVoiceCallScope(engine: .gptLive, isHaru: false)
        XCTAssertTrue(app.isVoiceCallInProgress)
        XCTAssertFalse(app.hasActiveVoiceCallEngine, "idle/failed sheet alone must not count as an active engine for Live Activity reconciliation")

        let gptCalls = LAAEmployeeCallCoordinator(control: LAAEmployeeVoiceControl())
        gptCalls.adoptVoiceIfNeeded(app)
        XCTAssertNotNil(gptCalls.snapshot, "GPT Live sheet must not immediately report .ended")
        gptCalls.end()
        XCTAssertFalse(app.showGPTLiveSheet)
        XCTAssertNil(app.activeVoiceCallScope)
        XCTAssertNil(gptCalls.snapshot)

        // Minimized live voice must remain adoptable and not prematurely report `.ended`.
        app.setMinimisedLiveVoiceForTesting(.localLive)
        app.captureVoiceCallScope(engine: .localLive, isHaru: false)
        let miniCalls = LAAEmployeeCallCoordinator(control: LAAEmployeeVoiceControl())
        miniCalls.adoptVoiceIfNeeded(app)
        XCTAssertNotNil(miniCalls.snapshot, "minimisedLiveVoice must not prematurely report .ended")
        miniCalls.end()
        XCTAssertNil(app.minimisedLiveVoice)
        XCTAssertNil(app.activeVoiceCallScope)
        XCTAssertNil(miniCalls.snapshot)
    }

    func testVoiceControlSurfacesActiveCallRouteLabelForLocalLive() throws {
        let harness = CarPlayVoiceCoordinatorTests.makeSharedHarness()
        addTeardownBlock { [defaults = harness.defaults, suite = harness.defaultsSuiteName] in
            defaults.removePersistentDomain(forName: suite)
        }
        let app = harness.appState
        app.isConnected = true

        // Regular staff Local Live call reports Local Live (Mac mini).
        app.laaStaffCallPlan = try XCTUnwrap(LAAEmployeeCallPlan.make(profile: "laa-monet", engine: .localLive, savedVoice: nil))
        app.showLocalLiveSheet = true
        let localCalls = LAAEmployeeCallCoordinator(control: LAAEmployeeVoiceControl())
        localCalls.adoptVoiceIfNeeded(app)
        XCTAssertEqual(localCalls.snapshot?.routeLabel, LAACallRouteCopy.callRouteLocalLive)
        localCalls.end()

        // Isolated uncensored Monet Local Live call surfaces isolated Mac mini route.
        app.laaStaffCallPlan = try XCTUnwrap(LAAEmployeeCallPlan.make(profile: "laa-monet-uncensored", engine: .localLive, savedVoice: nil))
        app.showLocalLiveSheet = true
        let isolatedCalls = LAAEmployeeCallCoordinator(control: LAAEmployeeVoiceControl())
        isolatedCalls.adoptVoiceIfNeeded(app)
        XCTAssertEqual(isolatedCalls.snapshot?.routeLabel, LAACallRouteCopy.callRouteLocalLiveIsolated)
        isolatedCalls.end()

        XCTAssertNil(LAAEmployeeCallPlan.make(profile: "laa-monet", route: .haru(fallback: .localLive), savedVoice: nil))
    }
}

@MainActor
private final class FakeControl: LAAEmployeeCallControlling {
    var unavailableReason: String?
    var onUpdate: ((LAAEmployeeCallSnapshot) -> Void)?
    var context: LAAEmployeeCallContext?
    var requestedMute: Bool?
    var modes: [LiveMicrophoneMode] = []
    func setMicrophoneMode(_ mode: LiveMicrophoneMode) { modes.append(mode) }
    var requestedSpeaker: Bool?
    var endCount = 0
    var consent: LiveVoiceModeName?
    var grantedConsent: LiveVoiceModeName?
    func requiredConsent(for context: LAAEmployeeCallContext) -> LiveVoiceModeName? { consent }
    func grantConsent(_ mode: LiveVoiceModeName) { grantedConsent = mode }
    func start(_ context: LAAEmployeeCallContext) { self.context = context }
    func setMuted(_ muted: Bool) { requestedMute = muted }
    func setSpeaker(_ speaker: Bool) { requestedSpeaker = speaker }
    func end() { endCount += 1 }
    func publish(phase: LAAEmployeeCallPhase) {
        guard let context else { return }
        onUpdate?(LAAEmployeeCallSnapshot(context: context, phase: phase))
    }
    func publish(mode: LiveMicrophoneMode, muted: Bool = false, phase: LAAEmployeeCallPhase = .connected) {
        guard let context else { return }
        onUpdate?(LAAEmployeeCallSnapshot(context: context, phase: phase, muted: muted, microphoneMode: mode))
    }
}

@MainActor
private final class FakeVoiceHost {
    let changed = PassthroughSubject<Void, Never>()
    var voiceStatus = LAAEmployeeVoiceStatus(phase: .connecting)
    var resolvedConversation: String?
    var holdOpen = false
    var failOpen = false
    var pendingOpen: CheckedContinuation<LAAEmployeeVoiceOpenResult, Never>?
    var didBegin: (() -> Void)?
    var beginCount = 0
    var openCount = 0
    var canAdopt = false
    var endCount = 0
    var mute: Bool?
    var speaker: Bool?

    func makeHost() -> LAAEmployeeVoiceHost {
        LAAEmployeeVoiceHost(
            unavailable: { nil }, consent: { _ in nil }, grant: { _ in },
            open: { context in
                self.openCount += 1
                if self.failOpen { return .failed }
                if self.holdOpen {
                    return await withCheckedContinuation { continuation in
                        self.pendingOpen = continuation
                        self.didBegin?()
                    }
                }
                return .opened(LAAEmployeeCallContext(id: context.id, profile: context.profile, name: context.name,
                                                      conversationID: self.resolvedConversation ?? context.conversationID))
            },
            adopt: { self.canAdopt },
            status: { self.voiceStatus },
            observe: { changed in [self.changed.sink { _ in changed() }] },
            beginClassicListening: { self.beginCount += 1 },
            mute: { self.mute = $0 }, speaker: { self.speaker = $0 },
            end: { self.endCount += 1 }
        )
    }
}
#endif
