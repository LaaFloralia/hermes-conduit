#if LAA_BUILD && DEBUG
import Combine
import SwiftUI
#if targetEnvironment(simulator)
import CryptoKit

/// Bound to the app under test, never the runner or a later build product.
/// Computed once per launch. The test pairs this with the actual PNG at capture.
struct FixtureCaptureIdentity: View {
    private static let identity: String = {
        func hash(_ url: URL) throws -> String {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard !data.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        guard let exe = Bundle.main.executableURL,
              let bundle = Bundle.main.bundleIdentifier,
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return "missing" }
        let payload = exe.appendingPathExtension("debug.dylib")
        do {
            let launcher = try hash(exe)
            let debug = FileManager.default.fileExists(atPath: payload.path) ? try hash(payload) : "absent"
            return "exe=\(launcher);debug=\(debug);bundle=\(bundle);build=\(build);launch=\(UUID().uuidString);sampled=\(Date().timeIntervalSince1970)"
        } catch { return "unreadable" }
    }()

    var body: some View {
        Color.clear.frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityIdentifier("fixture.capture.binary")
            .accessibilityLabel(Text(verbatim: Self.identity + ";size=" + UIApplication.shared.preferredContentSizeCategory.rawValue))
            .allowsHitTesting(false)
    }
}
#endif

/// Observe the actual executor dispatch, not a tap, redraw or simulated success.
/// AppState.reconnect() must reset the recovery clock itself.
@MainActor
fileprivate final class FixtureReconnectProbe: ObservableObject {
    @Published var purposes: [ChatResumeSyncPurpose] = []
    var resumeTool: (@MainActor () -> Void)?
}

private struct ReconnectReadout: View {
    @ObservedObject var app: AppState
    @ObservedObject var probe: FixtureReconnectProbe

    var body: some View {
        let calls = probe.purposes
        let value = "path=\(app.networkPathUsable ? "up" : "down");repair=\(app.showsConnectionRepair ? 1 : 0)"
            + ";manual=\(app.laaOffersManualReconnect ? 1 : 0);calls=\(calls.count)"
            + ";preserve=\(calls.filter { $0 == .preserveCurrent }.count)"
        let tool = ChatView.runningTool(in: app.messages)
        let recovered = app.isConnected && !app.isConnecting && app.turnState == .running
        let suffix = probe.resumeTool == nil ? "" : ";running=\(recovered ? 1 : 0);readFile=\(tool?.name == "read_file" ? 1 : 0)"
        Text(verbatim: "Ready").accessibilityValue(Text(verbatim: value + suffix))
    }
}

/// Report the laid-out chat width, inherited appearance and conversation's
/// saved background rather than echoing the launch arguments or shot name.
private struct PhotoMatrixReadout: View {
    let setting: LAABackground

    /// Reuse the busy-photo landmarks. Composite a uniform veil before
    /// import so JPEG ringing cannot push the dark exposure over its bound.
    static func photo(bright: Bool) -> Data? {
        guard let bytes = LAABackgroundFixturePhoto.data(busy: true),
              let source = UIImage(data: bytes) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 1
        let size = CGSize(width: 640, height: 900)
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            let bounds = CGRect(origin: .zero, size: size)
            (bright ? UIColor.white : UIColor.black).setFill()
            context.fill(bounds)
            source.draw(in: bounds, blendMode: .normal, alpha: bright ? 0.35 : 0.20)
        }
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduced
    @Environment(\.laaForceReduceTransparency) private var forced

    // Classify the persisted pixels, not the launch arguments. A stale or
    // mixed image must not pass as either end of the brightness matrix.
    private var exposure: String {
        if (setting.darkestRegion ?? 0) > 0.6 { return "bright" }
        if setting.brightestComponent < 0.4 { return "dark" }
        return "mixed"
    }

    var body: some View {
        GeometryReader { geometry in
            let theme = scheme == .dark ? "dark" : "light"
            let mode = reduced || forced ? "reduce-transparency" : "normal"
            let surface = [String(Int(geometry.size.width.rounded())), theme, setting.kind.rawValue,
                           exposure, setting.bubble.rawValue, mode].joined(separator: "-")
            Color.clear.frame(width: 1, height: 1)
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier("fixture.trackB.surface")
                .accessibilityLabel(Text(verbatim: surface))
                .allowsHitTesting(false)
        }
    }
}

private struct ReconnectSurfaceReadout: View {
    @Environment(\.colorScheme) private var scheme
    let backgroundSetting: LAABackground

    var body: some View {
        GeometryReader { geometry in
            let theme = scheme == .light ? "light" : "dark"
            let surface = "\(Int(geometry.size.width.rounded()))-\(theme)-\(backgroundSetting.kind.rawValue)-\(backgroundSetting.bubble.rawValue)"
            Color.clear.frame(width: 1, height: 1)
                .accessibilityElement()
                .accessibilityLabel(Text(verbatim: surface))
                .accessibilityIdentifier("fixture.reconnect.surface")
        }
        .allowsHitTesting(false)
    }
}

/// Uses real conversation surfaces and pickers with an isolated fake gateway.
@MainActor
final class LAABackgroundFixture: ObservableObject {
    let state: AppState
    fileprivate let reconnectProbe: FixtureReconnectProbe?
    let room: GroupRoom
    let bots: [BotProfile]
    let conversationID: String
    @Published var createdName: String?

    init(chatFixtureOverride: String? = nil, defaultsSuiteName: String = "LAABackgroundUITestFixture",
         conversationID: String = "fixture-chat") {
        self.conversationID = conversationID
        let chaired = ProcessInfo.processInfo.arguments.contains("-LAA_FIXTURE_CHAIRED_MEETING")
        var members = [
            GroupMember(memberID: "laa-monet", profile: "laa-monet", handle: "monet", displayName: "Monet", target: nil, extra: [:]),
            GroupMember(memberID: "laa-cto", profile: "laa-cto", handle: "ada", displayName: "Ada", target: nil, extra: [:]),
        ]
        if chaired {
            members.append(GroupMember(memberID: "laa-cpo", profile: "laa-cpo", handle: "cpo", displayName: "Kepler", target: nil, extra: [:]))
        }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-LAA_FIXTURE_ROOM_MANY_MEMBERS") {
            members.append(contentsOf: [
                GroupMember(memberID: "laa-cpo", profile: "laa-cpo", handle: "kepler", displayName: "Kepler", target: nil, extra: [:]),
                GroupMember(memberID: "laa-design", profile: "laa-design", handle: "iris", displayName: "Iris", target: nil, extra: [:]),
                GroupMember(memberID: "laa-qa", profile: "laa-qa", handle: "veritas", displayName: "Veritas", target: nil, extra: [:]),
                GroupMember(memberID: "laa-cfo", profile: "laa-cfo", handle: "morgan", displayName: "Morgan", target: nil, extra: [:]),
                GroupMember(memberID: "laa-ops", profile: "laa-ops", handle: "talos", displayName: "Talos", target: nil, extra: [:])
            ])
        }
        #endif
        let room = GroupRoom(roomID: "fixture-room", name: LAALabCaptureFixture.expanded("企画チーム"), members: members,
                             authorityGatewayID: "fixture", authorityEpoch: 1, revision: 1,
                             createdAt: 1, updatedAt: 1, disbandedAt: nil, latestSeq: chaired ? 5 : 2,
                             chair: chaired ? "laa-monet" : nil, policy: chaired ? .standard : nil,
                             confidential: chaired ? true : nil)
        self.room = room
        let bots = LAAWidgetEmployee.allCases.map { employee in
            BotProfile(name: employee.profile, botTitle: nil, displayName: employee.name, profileDescription: "", model: nil,
                       provider: nil, hasAvatar: false, isPinned: false, isHiddenByMeta: false, appearanceColor: nil,
                       canonicalSession: nil, lastActive: nil, lastPreview: nil)
        }
        let args = ProcessInfo.processInfo.arguments
        let mode = args.firstIndex(of: "-LAA_GROUPS_STATE").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        let chatFixture = chatFixtureOverride ?? args.firstIndex(of: "-LAA_V2_CHAT_FIXTURE").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        let now = Date().timeIntervalSince1970
        var events = [
            GroupEvent(roomID: room.roomID, seq: 1, eventID: "one", kind: "message.user",
                       actor: GroupActor(kind: "user", id: "user", profile: nil, displayName: nil, connectionID: nil),
                       authorityEpoch: 1, payload: ["text": .string("今日の予定を教えてください。"), "thread_id": .string("main")], createdAt: 1),
            GroupEvent(roomID: room.roomID, seq: 2, eventID: "two", kind: "message.member",
                       actor: GroupActor(kind: "member", id: "laa-monet", profile: "laa-monet", displayName: "Monet", connectionID: nil),
                       authorityEpoch: 1, payload: ["text": .string("是。予定を確認して、必要な情報をお伝えします。"), "thread_id": .string("main")], createdAt: 2),
        ]
        if chatFixture != nil {
            events = [
                GroupEvent(roomID: room.roomID, seq: 1, eventID: "one", kind: "message.user",
                           actor: GroupActor(kind: "user", id: "user", profile: nil, displayName: nil, connectionID: nil),
                           authorityEpoch: 1, payload: ["text": .string("今日の予定を整理して、次の一手を教えて。")], createdAt: now - 60),
                GroupEvent(roomID: room.roomID, seq: 2, eventID: "two", kind: "message.member",
                           actor: GroupActor(kind: "member", id: "laa-monet", profile: "laa-monet", displayName: "Monet", connectionID: nil),
                           authorityEpoch: 1, payload: ["text": .string(Self.captureReply)], createdAt: now),
            ]
        }
        if chatFixture == "empty" { events = [] }
        if chatFixture == "simple" {
            events = [
                GroupEvent(roomID: room.roomID, seq: 1, eventID: "one", kind: "message.user",
                    actor: GroupActor(kind: "user", id: "user", profile: nil, displayName: nil, connectionID: nil),
                    authorityEpoch: 1, payload: ["text": .string("今日の予定を整理して。")], createdAt: now - 120),
                GroupEvent(roomID: room.roomID, seq: 2, eventID: "two", kind: "message.member",
                    actor: GroupActor(kind: "member", id: "laa-monet", profile: "laa-monet", displayName: "Monet", connectionID: nil),
                    authorityEpoch: 1, payload: ["text": .string("午前は予定を確認しましょう。")], createdAt: now - 60),
                GroupEvent(roomID: room.roomID, seq: 3, eventID: "three", kind: "message.member",
                    actor: GroupActor(kind: "member", id: "laa-cto", profile: "laa-cto", displayName: "Ada", connectionID: nil),
                    authorityEpoch: 1, payload: ["text": .string("午後の資料は私が用意します。")], createdAt: now)
            ]
        }
        if chaired {
            let seed = GroupEvent(roomID: room.roomID, seq: 1, eventID: "fixture-topic", kind: "message.user",
                actor: GroupActor(kind: "user", id: "user", profile: nil, displayName: nil, connectionID: nil),
                authorityEpoch: 1, payload: ["text": .string("資料の方針を決めて。"), "thread_id": .string("main")], createdAt: now - 120)
            let lines = [
                ("laa-monet", "agenda", "構成と順番について意見を集めます。"),
                ("laa-cto", "staff", "POSITION: Start with a one-page outline."),
                ("laa-cpo", "staff", "POSITION: Collect the supporting figures first."),
                ("laa-monet", "conclusion", "資料は1ページにまとめます。先に数値をそろえ、構成案と一緒に確認します。"),
            ]
            events = [seed] + lines.enumerated().map { index, line in
                GroupEvent(roomID: room.roomID, seq: index + 2, eventID: "fixture-meeting-\(index)", kind: "message.member",
                    actor: GroupActor(kind: "member", id: line.0, profile: line.0, displayName: nil, connectionID: nil),
                    authorityEpoch: 1, payload: ["text": .string(line.2), "member_id": .string(line.0), "thread_id": .string("main"),
                        "discussion_event_id": .string(seed.id), "meeting_phase": .string(line.1)], createdAt: now - 30 + Double(index))
            }
        }
        let operations = GroupChatLifecycleOperations(
            capabilities: { _ in
                if mode == "error" { throw URLError(.cannotConnectToHost) }
                return GroupCapabilities(protocolVersion: 2, driverReady: true, authorityGatewayID: "fixture",
                    features: chaired ? ["room_chair", "room_confidential"] : [],
                    methods: GroupWire.requiredMethods.union(["groups.rename"]), maxLogLimit: 500)
            },
            list: { _ in (mode == "empty" ? [] : [room], nil) }, state: { _, _ in (room, nil) },
            log: { _, _, since, _ in GroupLogPage(events: events.filter { $0.seq > since }, cursor: events.count,
                latestSeq: events.count, hasMore: false, authorityGatewayID: "fixture", authorityEpoch: 1) },
            send: { _, roomID, eventID, text, threadID in
                let event = GroupEvent(roomID: roomID, seq: events.count + 1, eventID: eventID, kind: "message.user",
                    actor: GroupActor(kind: "user", id: "user", profile: nil, displayName: nil, connectionID: nil),
                    authorityEpoch: 1, payload: ["text": .string(text), "thread_id": .string(threadID)], createdAt: Date().timeIntervalSince1970)
                events.append(event)
                return GroupSendResult(event: event, accepted: true, driverStarted: false)
            }
        )
        let defaults = UserDefaults(suiteName: defaultsSuiteName)!
        // Another employee's chat: "-LAA_FIXTURE_PROFILE laa-cto".
        let employee = args.firstIndex(of: "-LAA_FIXTURE_PROFILE")
            .flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil } ?? "laa-monet"
        defaults.set(employee, forKey: "conduit.activeProfile")
        let reconnect = args.firstIndex(of: "-LAA_FIXTURE_RECONNECT").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        let executor: ChatResumeReconnectExecutor?
        let reconnectProbe: FixtureReconnectProbe?
        if reconnect != nil {
            let probe = FixtureReconnectProbe()
            reconnectProbe = probe
            executor = { purpose in
                probe.purposes.append(purpose)
                if purpose == .preserveCurrent { probe.resumeTool?() }
            }
        } else {
            reconnectProbe = nil
            executor = nil
        }
        self.reconnectProbe = reconnectProbe
        // Do not let a host path update undo the offline fixture or trigger a retry.
        let updates = reconnect == nil ? nil : Empty<DeviceConditions, Never>().eraseToAnyPublisher()
        let app = AppState(defaults: defaults, loadSavedConnection: false,
                           clearSessionPresentationCache: {}, reconnectExecutor: executor,
                           chatResumeLifecycleOperations: ChatResumeLifecycleOperations(botRoster: { _ in
                               BotRosterSnapshot(bots: bots, supportsBotProtocol: true)
                           }), groupChatOperations: operations, deviceConditionsUpdates: updates)
        app.client = HermesClient(connection: HermesConnection(baseUrl: "https://background-ui-test.invalid", ticket: "fixture"), profile: employee)
        app.isConnected = mode != "offline"
        _ = app.adoptDashboard(forNormalizedURL: "https://background-ui-test.invalid")
        app.activeSessionId = conversationID
        app.messages = [
            ChatMessage(id: "user", role: .user, content: "今日の予定を教えてください。", timestamp: "1"),
            ChatMessage(id: "assistant", role: .assistant, content: "是。予定を確認して、必要な情報をお伝えします。", timestamp: "2")
        ]
        if let chatFixture {
            if chatFixture == "doclinks" {
                // Chat → Doc file links: Brain/HQ notes, a Markdown link to
                // one, a staff mention and a web page side by side.
                app.messages = [
                    ChatMessage(id: "user", role: .user, content: "Harnessの調査結果と配信手順はどこ？", timestamp: String(now - 60), rowId: 1),
                    ChatMessage(id: "assistant", role: .assistant, content: Self.docLinksReply, timestamp: String(now), rowId: 2),
                ]
            } else if chatFixture == "media" {
                app.messages = [ChatMessage(id: "assistant", role: .assistant,
                    content: "# 素材をまとめました\n\n画像とファイルをこの会話から開けます。\n\nMEDIA: /fixtures/monet.png\n\nMEDIA: /fixtures/design-notes.pdf",
                    timestamp: String(now))]
                if let dashboard = app.activeDashboardID,
                   let hero = StaffAssetResolver.bundled.resolve(profile: "laa-monet").hero,
                   let data = try? Data(contentsOf: hero) {
                    let key = TranscriptImageCache.key(dashboard: dashboard.uuidString, profile: "laa-monet", path: "/fixtures/monet.png")
                    TranscriptImageCache.store(data, fileExtension: "png", for: key)
                }
            } else if chatFixture == "owner-fix" {
                // The owner-fix capture: the day separator, an owner turn with
                // Read, Administration, a time and both reaction chips (the
                // owner's 👍 and the staff-only ✨), and a staff reply with its
                // role, 完了報告 tag, time and the full action bar (like on,
                // read, handoff where the chat offers it).
                var reply = ChatMessage(id: "assistant", role: .assistant,
                    content: "午前の予定を確認し、午後は資料を仕上げます。判断待ちは2件です。",
                    timestamp: String(now), rowId: 2,
                    reactions: [MessageReaction(emoji: "👍", author: MessageReaction.userAuthor, at: now - 10)])
                reply.laaSourceKind = .workReport
                reply.laaSpeaker = employee
                app.messages = [
                    ChatMessage(id: "user", role: .user, content: "今日の予定を整理して、次の一手を教えて。",
                                timestamp: String(now - 60), rowId: 1,
                                reactions: [MessageReaction(emoji: "👍", author: MessageReaction.userAuthor, at: now - 30),
                                            MessageReaction(emoji: "✨", author: MessageReaction.agentAuthor, at: now - 20)]),
                    reply,
                ]
            } else if chatFixture == "owner-fix-full" {
                // The full owner-fix capture for Ada (laa-cto): an owner turn,
                // a steer message (the same shape SteerBubble renders), and an
                // Ada reply with its role, 完了報告 tag, read-aloud and handoff
                // controls.
                var reply = ChatMessage(id: "assistant", role: .assistant,
                    content: "午前の予定を確認し、午後は資料を仕上げます。判断待ちは2件です。",
                    timestamp: String(now), rowId: 3,
                    reactions: [MessageReaction(emoji: "👍", author: MessageReaction.userAuthor, at: now - 10)])
                reply.laaSourceKind = .workReport
                reply.laaSpeaker = employee
                app.messages = [
                    ChatMessage(id: "user", role: .user, content: "今日の予定を整理して、次の一手を教えて。",
                                timestamp: String(now - 120), rowId: 1,
                                reactions: [MessageReaction(emoji: "👍", author: MessageReaction.userAuthor, at: now - 90),
                                            MessageReaction(emoji: "✨", author: MessageReaction.agentAuthor, at: now - 80)]),
                    ChatMessage(id: "steer", role: .user, content: "資料は先に共有して。",
                                timestamp: String(now - 60), displayKind: ChatMessage.steerDisplayKind, rowId: 2),
                    reply,
                ]
                // Read aloud and handoff need a connected, voice-capable
                // profile; install the post-connect state without a dashboard
                // round trip.
                app.connection = HermesConnection(baseUrl: "https://background-ui-test.invalid", ticket: "fixture")
                app.installVoiceCapabilityStateForTesting(
                    bridge: DashboardTicketBridge(baseURL: "https://background-ui-test.invalid"),
                    snapshot: VoiceCapabilitySnapshot(isGatewayConnected: true, supportsTranscription: true,
                                                      supportsSpeech: true, unavailableReason: nil),
                    isVoiceEnabled: true)
            } else {
                app.messages = [
                    ChatMessage(id: "user", role: .user, content: "今日の予定を整理して、次の一手を教えて。", timestamp: String(now - 60), rowId: 1),
                    ChatMessage(id: "assistant", role: .assistant, content: Self.captureReply, timestamp: String(now),
                                rowId: 2, reactions: [MessageReaction(emoji: "❤️", author: "user", at: now)])
                ]
            }
        }
        if chatFixture == "simple" || chatFixture == "typing" || chatFixture == "empty" {
            app.messages = chatFixture == "empty" ? [] : [
                ChatMessage(id: "user", role: .user, content: "今日の予定を整理して。", timestamp: String(now - 60), rowId: 1),
                ChatMessage(id: "assistant", role: .assistant, content: "午前は予定を確認し、午後は資料を仕上げましょう。", timestamp: String(now), rowId: 2)
            ]
            app.messageReactionSender = { _, _, emoji in
                MessageReactionResult(rowId: 2, reactions: emoji.map { [MessageReaction(emoji: $0, author: "user", at: now)] } ?? [])
            }
            if chatFixture == "typing" {
                app.messages.removeLast()
                app.messages.append(ChatMessage(id: "reason", role: .reasoning, content: "予定を確認しています。", timestamp: String(now)))
                app.handleStreamEvent(.sessionBusy(sessionId: conversationID, busy: true))
                // The working capsule with agents: "-LAA_FIXTURE_WORKING_AGENTS <n>" (D-21 C).
                for agent in LAAWorkingCaptureFixture.agents(args) {
                    app.handleStreamEvent(.delegateAgent(sessionId: conversationID, activity: agent))
                }
            }
        }
        if chatFixture == "owner-fix" || chatFixture == "owner-fix-full" {
            // Toggle the tapped emoji on the target row, as Hermes'
            // message.react does: the same emoji again retracts it, a
            // different one replaces it.
            let replyRowId = chatFixture == "owner-fix-full" ? 3 : 2
            var reactions = [MessageReaction(emoji: "👍", author: MessageReaction.userAuthor, at: now - 10)]
            app.messageReactionSender = { _, target, emoji in
                let rowId: Int
                if case .row(let id) = target { rowId = id } else { rowId = replyRowId }
                reactions = MessageReaction.applying(emoji, author: MessageReaction.userAuthor, to: reactions, at: now)
                return MessageReactionResult(rowId: rowId, reactions: reactions)
            }
        }
        // Two waits in a row, for the employee's thinking word
        // (LAAStaffThinking): the first runs 16 s, the reply lands, and the
        // second starts 6 s later (past the resume grace), so it picks
        // again. With "-LAA_FIXTURE_STAFF_THINKING -LAA_FIXTURE_THINKING_SEED
        // <n>" the words are the owner's table and the picks fixed.
        if chatFixture == "typing", args.contains("-LAA_FIXTURE_WAIT_CYCLE") {
            Task { @MainActor [weak app] in
                try? await Task.sleep(for: .seconds(16))
                guard let app else { return }
                app.handleStreamEvent(.messageComplete(sessionId: conversationID, messageId: "fixture-first",
                                                       content: "午前は予定を確認し、午後は資料を仕上げましょう。", reasoning: nil))
                app.handleStreamEvent(.sessionBusy(sessionId: conversationID, busy: false))
                try? await Task.sleep(for: .seconds(6))
                app.messages.append(ChatMessage(id: "user-second", role: .user, content: "資料の順番も決めて。",
                                                timestamp: String(Date().timeIntervalSince1970), rowId: 3))
                app.handleStreamEvent(.sessionBusy(sessionId: conversationID, busy: true))
            }
        }
        // A reply streamed a few seconds after the chat opens, for the glass
        // bubbles' updates while the text grows: "-LAA_FIXTURE_STREAM".
        if args.contains("-LAA_FIXTURE_STREAM") {
            Task { @MainActor [weak app] in
                try? await Task.sleep(for: .seconds(4))
                guard let app else { return }
                app.handleStreamEvent(.sessionBusy(sessionId: conversationID, busy: true))
                app.handleStreamEvent(.messageStart(sessionId: conversationID))
                for _ in 0..<6 {
                    for word in ["午前は", "予定を", "確認し、", "午後は", "資料を", "仕上げましょう。"] {
                        try? await Task.sleep(for: .milliseconds(120))
                        app.handleStreamEvent(.messageDelta(sessionId: conversationID, text: word))
                    }
                }
                try? await Task.sleep(for: .milliseconds(300))
                app.handleStreamEvent(.messageComplete(sessionId: conversationID, messageId: "fixture-streamed", content: nil, reasoning: nil))
                app.handleStreamEvent(.sessionBusy(sessionId: conversationID, busy: false))
            }
        }
        // What Hermes reports for the chat's running agent: "model,provider,effort[,fast]".
        if let runtime = args.firstIndex(of: "-LAA_FIXTURE_RUNTIME").flatMap({ args.indices.contains($0 + 1) ? args[$0 + 1] : nil }) {
            let parts = runtime.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            var info: [String: AnyCodable] = [:]
            if parts.count > 0 { info["model"] = .string(parts[0]) }
            if parts.count > 1 { info["provider"] = .string(parts[1]) }
            if parts.count > 2 { info["reasoning_effort"] = .string(parts[2]) }
            if parts.count > 3, parts[3] == "fast" { info["fast"] = .bool(true) }
            app.handleStreamEvent(.sessionInfo(sessionId: conversationID, snapshot: SessionRuntimeSnapshot(object: info)))
        }
        // Hermes' model calls for the composer's pickers: "several" offers
        // three Claude models (Mythos asks to confirm first), "single" one.
        if let models = args.firstIndex(of: "-LAA_FIXTURE_CHAT_MODELS").flatMap({ args.indices.contains($0 + 1) ? args[$0 + 1] : nil }) {
            app.laaChatModelOperationsForTesting = LAAChatModelFixture(variant: models, session: conversationID, app: app).operations
        }
        // A connected client whose gateway accepts every call (steer,
        // prompt.submit…), for sending into a running turn without a server.
        if args.contains("-LAA_FIXTURE_CONNECTED"), !args.contains("-LAA_FIXTURE_CLARIFY") {
            let transport = LAAClarifyFixtureTransport()
            let connection = HermesConnection(baseUrl: "https://fixture.invalid", ticket: "synthetic")
            let client = HermesClient(connection: connection, profile: app.activeProfile, transportFactory: { transport }, keepaliveInterval: nil, monitorsPath: false)
            app.connection = connection; app.client = client
            client.onEvent = { [weak app] event in app?.handleStreamEvent(event) }
            Task { @MainActor in
                try? await client.connect()
                app.handleStreamEvent(.sessionBusy(sessionId: conversationID, busy: true))
            }
        }
        if args.contains("-LAA_FIXTURE_CLARIFY") {
            let transport = LAAClarifyFixtureTransport()
            let connection = HermesConnection(baseUrl: "https://fixture.invalid", ticket: "synthetic")
            let client = HermesClient(connection: connection, profile: app.activeProfile, transportFactory: { transport }, keepaliveInterval: nil, monitorsPath: false)
            app.connection = connection; app.client = client
            client.onEvent = { [weak app] event in app?.handleStreamEvent(event) }
            transport.socket.onAnswer = { [weak app] id, answer in
                guard id == "srq-fixture-budget" else { return }
                app?.handleStreamEvent(.messageInterim(sessionId: conversationID, text: "同じ質問への回答を受領：" + answer, alreadyStreamed: false))
                app?.handleStreamEvent(.sessionBusy(sessionId: conversationID, busy: false))
            }
            Task { @MainActor in
                try? await client.connect()
                app.handleStreamEvent(.toolStart(sessionId: conversationID, toolName: "clarify", toolInput: "{}", toolID: "call-fixture-budget"))
                transport.socket.deliver(["jsonrpc": "2.0", "id": "srq-fixture-budget", "method": "clarify", "params": ["session_id": conversationID, "question": "試験用の予算上限は？"]])
                if let end = args.firstIndex(of: "-LAA_FIXTURE_CLARIFY_END").flatMap({ args.indices.contains($0 + 1) ? args[$0 + 1] : nil }) {
                    try? await Task.sleep(for: .seconds(1))
                    if end == "timeout" {
                        app.handleStreamEvent(.toolComplete(sessionId: conversationID, toolName: "clarify", toolOutput: #"{"outcome":"timed_out","responses":[{"question":"試験用の予算上限は？","status":"unanswered"}]}"#, toolID: "call-fixture-budget"))
                    } else {
                        transport.socket.deliver(["jsonrpc": "2.0", "method": "event", "params": ["session_id": conversationID, "type": "request.cancel", "payload": ["id": "srq-fixture-budget", "method": "clarify", "reason": end == "cancelled" ? "interrupted" : end]]])
                    }
                }
            }
        }
        if chatFixture == "long" {
            // Taller than the screen, so a send can start scrolled up.
            app.messages = (1...24).map { index in
                ChatMessage(id: "long-\(index)", role: index.isMultiple(of: 2) ? .assistant : .user,
                            content: "長い会話の\(index)件目。予定と資料の確認を続けています。",
                            timestamp: String(now - Double(240 - index)), rowId: index)
            }
        }
        if chatFixture == "long120" {
            // Many screens of rows of uneven height: where the chat opens is
            // decided before most of them have been measured.
            app.messages = (1...120).map { index in
                ChatMessage(id: "long-\(index)", role: index.isMultiple(of: 2) ? .assistant : .user,
                            content: "長い会話の\(index)件目。" + String(repeating: "予定と資料の確認を続けています。", count: 1 + index % 6),
                            timestamp: String(now - Double(1200 - index)), rowId: index)
            }
        }
        if chatFixture == "routines" {
            // A conversation with five routine reports among its rows,
            // drawn as report cards in the transcript.
            app.messages = Self.routineFixtureMessages(now: now)
        }
        if args.contains("-LAA_FIXTURE_PREVIEW_FAILED"), let dashboardID = app.activeDashboardID {
            let reference = WidgetConversationReference(kind: .dashboard, scopeProfile: employee, botName: nil,
                                                        botLabel: nil, sessionID: conversationID, isUnverified: false)
            let link = WidgetLaunchLink(action: .employeeChat, workspace: .init(dashboardID: dashboardID, profile: employee), reference: reference)!
            app.widgetLaunchPendingLinkChanged(link)
            app.laaEmployeeChatLaunchEnded(link, outcome: .failed("fixture unavailable"))
        }
        if args.contains("-LAA_FIXTURE_TURN_FAILURE") {
            app.laaRecordTurnFailure("送信を完了できませんでした。接続を確認して再送してください。", sessionIDs: [conversationID])
        }
        if args.contains("-LAA_FIXTURE_SYNC_BLOCK") {
            app.setTurnStateForTesting(.synchronizing)
            app.errorMessage = AppLocalization.string("Unable to refresh this conversation. Try again.")
        }
        #if DEBUG
        // `-LAA_FIXTURE_RECONNECT <state>`: deterministic reconnect/repair
        // surfaces for capture (reconnecting, slow, offline, signin, repair,
        // midreply).
        if let reconnect {
            app.laaFixtureSetNetworkPathUsable(reconnect != "offline")
            let fixtureConnection = HermesConnection(baseUrl: "https://background-ui-test.invalid", ticket: "fixture")
            switch reconnect {
            case "reconnecting":
                app.connection = fixtureConnection
                app.isConnected = false
                app.isConnecting = true
                app.showLogin = false
                app.setTurnStateForTesting(.reconnecting)
            case "slow":
                app.connection = fixtureConnection
                app.isConnected = false
                app.isConnecting = false
                app.showLogin = false
                app.setTurnStateForTesting(.reconnecting)
                app.laaFixtureSetRecoveryStartedAt(ContinuousClock.now)
                app.recoveryNow = { ContinuousClock.now + .seconds(200) }
            case "offline":
                app.connection = fixtureConnection
                app.isConnected = false
                app.isConnecting = false
                app.showLogin = false
                app.setTurnStateForTesting(.reconnecting)
            case "signin":
                app.connection = fixtureConnection
                app.isConnected = false
                app.isConnecting = false
                app.showLogin = true
                app.laaFixtureSetLastConnectionFailure(.loginRequired)
            case "repair":
                app.connection = fixtureConnection
                app.isConnected = false
                app.isConnecting = false
                app.showLogin = false
                app.setTurnStateForTesting(.reconnecting)
                app.laaFixtureSetLastConnectionFailure(.authenticationRejected)
                app.laaFixtureSetRecoveryStartedAt(ContinuousClock.now)
                app.recoveryNow = { ContinuousClock.now + .seconds(200) }
            case "midreply", "resume-tool":
                app.connection = fixtureConnection
                app.isConnected = false
                app.isConnecting = reconnect == "midreply"
                app.showLogin = false
                app.setTurnStateForTesting(.reconnecting)
                app.messages.append(ChatMessage(
                    id: "assistant-midreply",
                    role: .assistant,
                    content: "午前の予定を確認しています。まず判断待ちの2件を",
                    timestamp: String(now)))
                app.messages.append(ChatMessage(
                    id: "midreply-tool",
                    role: .tool,
                    content: "",
                    timestamp: String(now),
                    tool: ToolActivity(id: "midreply-tool", name: "read_file",
                                       input: "{\"path\":\"hq/owner/calendar.md\"}", output: nil, status: .running)))
                if reconnect == "resume-tool" {
                    // Only the real Retry action's preserve-current dispatch may
                    // deliver a synthetic busy event for this same conversation.
                    app.laaFixtureSetRecoveryStartedAt(ContinuousClock.now)
                    app.recoveryNow = { ContinuousClock.now + .seconds(200) }
                    reconnectProbe?.resumeTool = { [weak app] in
                        guard let app, app.activeSessionId == conversationID else { return }
                        app.isConnecting = false
                        app.isConnected = true
                        app.handleStreamEvent(.sessionBusy(sessionId: conversationID, busy: true))
                    }
                }
            default:
                break
            }
        }
        // `-LAA_FIXTURE_PENDING_SEND`: a waiting message on the open chat so
        // PendingComposerSendBubble renders in ChatView.
        if args.contains("-LAA_FIXTURE_PENDING_SEND"), let dashboardID = app.activeDashboardID {
            app.pendingComposerSend = PendingComposerSend(
                queuedDuringReconnect: reconnect != nil,
                draftText: "午後の確認事項をまとめておきました。",
                replyReference: nil,
                dashboardID: dashboardID,
                profile: employee,
                sessionIDs: [conversationID],
                draftSessionID: conversationID,
                isNewChat: false,
                title: "Fixture"
            )
        }
        #endif
        self.state = app
        self.bots = bots
    }

    /// `-LAA_V2_CHAT_FIXTURE routines`: the owner's exchange with five
    /// routine reports between and after its rows (synthetic text only).
    static func routineFixtureMessages(now: TimeInterval) -> [ChatMessage] {
        func stamp(_ hoursAgo: Double) -> String {
            ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: now - hoursAgo * 3600))
        }
        func report(_ id: String, _ name: String, _ body: String, _ hoursAgo: Double) -> ChatMessage {
            ChatMessage(id: id, role: .system,
                        content: "[Cron job \"\(name)\" report: shown in the chat, no reply asked for]\n\n\(body)",
                        timestamp: stamp(hoursAgo), displayKind: ChatMessage.internalNotificationDisplayKind)
        }
        return [
            report("routine-1", "朝の確認", "今日の予定は3件です。午前に打ち合わせが1件あります。", 30),
            report("routine-2", "市場メモ", "主要指数は小動きでした。気になる動きはありません。", 26),
            ChatMessage(id: "owner-1", role: .user, content: "今日の予定を整理して。", timestamp: stamp(5)),
            ChatMessage(id: "reply-1", role: .assistant, content: "午前は打ち合わせ、午後は資料の確認です。", timestamp: stamp(4.9)),
            report("routine-3", "経理の確認", "## 今週の支出\n\n- 交通費 2件\n- 書籍 1件\n\n領収書はすべて揃っています。", 3),
            report("routine-4", "学習の記録", "昨日は英語を30分、読書を20分でした。", 2),
            report("routine-5", "夜の点検", "バックアップと同期は正常に終わりました。", 0.5),
        ]
    }

    static let docLinksReply = """
    調査結果は Brain/Inbox/Harness調査.md#結論 にまとめました。
    配信手順は `HQ/tools/APP-RELEASE.md`、過去の決定は [決定の索引](Brain/Memory/decisions.md) です。
    @Ada にも共有済みです。公式の資料は https://developer.apple.com/testflight/ です。
    """

    private static var captureReply: String {
        guard LAALabCaptureFixture.longJapanese else { return richMessage }
        return "# " + LAALabCaptureFixture.name + "\n\n" + LAALabCaptureFixture.paragraph + "\n\n" + richMessage
    }

    private static let richMessage = """
    # 今日の進め方

    優先することを3つにまとめました。

    1. 午前の予定を確認
    2. 進行中の作業を整理
    3. 判断待ちをまとめる

    > 判断が必要なものから順に確認します。

    ```
    next_step: review
    ```

    [詳しいメモを開く](https://example.com/notes)
    """

    func openGroup() async {
        await state.refreshGroupChatSupport()
        await state.openGroupRoom(room)
    }
}

@MainActor
struct LAABackgroundUITestFixtureScreen: View {
    private enum FixtureSheet: String, Identifiable {
        case create, settings, groupList, pairing
        var id: String { rawValue }
    }

    @StateObject private var fake = LAABackgroundFixture()
    @StateObject private var fixtureCalls = LAAStaffCallFixture.makeCoordinator()
    @StateObject private var pairedBridge = LAABridgeSession(statusForTesting: .paired)
    @StateObject private var workDrafts = ComposerDraftStore()
    @State private var sheet: FixtureSheet?
    @State private var bridgeResult = "未確認"
    @State private var captureReady = false
    @State private var pushesChat = ProcessInfo.processInfo.arguments.contains("-LAA_FIXTURE_PUSH_CHAT")
    @EnvironmentObject private var bridge: LAABridgeSession
    @EnvironmentObject private var calls: LAAEmployeeCallCoordinator
    @EnvironmentObject private var rootState: AppState
    @Environment(\.colorScheme) private var inheritedColorScheme
    private var appState: AppState { fake.state }
    private let previousThemeKey = "laa.fixture.previousTheme"

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !ProcessInfo.processInfo.arguments.contains("-LAA_CAPTURE_SURFACE") {
                    HStack {
                        Button(String("社員")) { fake.state.closeGroupRoom() }.accessibilityIdentifier("fixture.chat")
                        Button(String("グループ")) { Task { await fake.openGroup() } }.accessibilityIdentifier("fixture.group")
                        Button(String("作成")) { sheet = .create }.accessibilityIdentifier("fixture.create")
                        Button(String("設定")) { sheet = .settings }.accessibilityIdentifier("fixture.settings")
                        Button(String("接続")) { sheet = .pairing }.accessibilityIdentifier("fixture.bridge")
                        Button(String("一覧")) { sheet = .groupList }.accessibilityIdentifier("fixture.groups.list")
                    }.font(.caption).padding(4)
                    // The employee's mascot reaches up into the navigation
                    // row by design; the test controls stay above it.
                    .zIndex(1)
                }
                if ProcessInfo.processInfo.arguments.contains("-LAA_UI_TEST_REAL_BRIDGE") {
                    HStack {
                        Text(verbatim: bridge.status == .unpaired ? "未接続" : "登録済み")
                            .accessibilityIdentifier("fixture.bridge.status")
                        Button(String("接続確認")) {
                            Task {
                                do { try await bridge.verify(); bridgeResult = "接続確認済み" }
                                catch { bridgeResult = bridge.status == .revoked ? "失効を確認" : "接続確認に失敗" }
                            }
                        }.accessibilityIdentifier("fixture.bridge.verify")
                        Text(bridgeResult).accessibilityIdentifier("fixture.bridge.result")
                    }
                    .zIndex(1)
                }
                if let name = fake.createdName { Text(verbatim: "作成済み：\(name)").accessibilityIdentifier("fixture.created") }
                conversationScreen.environmentObject(fake.state)
            }
            .navigationTitle(pushesChat ? AppLocalization.string("Chats") : "")
            .navigationDestination(isPresented: $pushesChat) {
                conversationScreen.environmentObject(fake.state)
                    .transformEnvironment(\.v2Shell) { $0.isRootCovered = true }
            }
            .sheet(item: $sheet) { selected in
                switch selected {
                case .create:
                    NavigationStack {
                        LAAGroupCreateView(roster: fake.bots, capabilities: appState.groupCapabilities) { name, bots, _, _ in
                            guard (2...6).contains(bots.count) else { return false }
                            fake.createdName = name
                            sheet = nil
                            return true
                        }
                    }
                case .pairing:
                    LAAPairingView().environmentObject(bridge)
                case .groupList:
                    LAAGroupListView().environmentObject(appState)
                case .settings:
                    NavigationStack {
                        LAAGroupSettingsContent(room: fake.room, canRename: true) { name, _ in
                            fake.createdName = name
                            return true
                        }
                    }
                }
            }
        }
        .environmentObject(fake.state)
        .preferredColorScheme(fixtureColorScheme)
        .environment(\.colorScheme, fixtureColorScheme ?? inheritedColorScheme)
        .transformEnvironment(\.dynamicTypeSize) { size in
            if let override = fixtureDynamicTypeSize { size = override }
        }
        .laaChromeMeasureReadout()
        .overlay(alignment: .topLeading) {
            if ProcessInfo.processInfo.arguments.contains("-LAA_CAPTURE_INCREASE_CONTRAST") {
                LAAIncreaseContrastWindowOverride()
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .topLeading) {
            if let category = fixtureContentSizeCategory {
                LAADynamicTypeWindowOverride(category: category)
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .topLeading) {
            if captureReady {
                // Fixed size: The nearly invisible test marker must not change the screenshot layout.
                Group {
                    if let probe = fake.reconnectProbe {
                        ReconnectReadout(app: fake.state, probe: probe)
                    } else {
                        Text(verbatim: "Ready")
                    }
                }
                .font(.system(size: 1))
                .opacity(0.02)
                .accessibilityIdentifier("fixture.capture.ready")
                .allowsHitTesting(false)
            }
        }
        .task {
            let args = ProcessInfo.processInfo.arguments
            func argument(_ name: String) -> String? {
                guard let i = args.firstIndex(of: name), args.indices.contains(i + 1) else { return nil }
                return args[i + 1]
            }
            if args.contains("-LAA_V2_RESTORE_APPEARANCE") {
                if let raw = UserDefaults.standard.string(forKey: previousThemeKey), let previous = ThemePreference(rawValue: raw) {
                    rootState.themePreference = previous
                    UserDefaults.standard.removeObject(forKey: previousThemeKey)
                }
                captureReady = true
                return
            }
            if argument("-LAA_CAPTURE_SURFACE") != nil && !LAALabCaptureFixture.enabled {
                if UserDefaults.standard.string(forKey: previousThemeKey) == nil {
                    UserDefaults.standard.set(rootState.themePreference.rawValue, forKey: previousThemeKey)
                }
                rootState.themePreference = args.contains("-LAA_V2_DARK") ? .dark : .light
            }
            if argument("-LAA_CAPTURE_SURFACE") == "group" || args.contains("-LAA_FIXTURE_PUSH_GROUP") {
                await fake.openGroup()
                // "-LAA_FIXTURE_ROOM_RECIPIENT monet" picks one member in the
                // room's To row and leaves the rest unpicked.
                if let handle = argument("-LAA_FIXTURE_ROOM_RECIPIENT") {
                    fake.state.mentionInRoomComposer(handle: handle)
                }
                // "-LAA_FIXTURE_ROOM_DRAFT @" seeds the room's draft and
                // focuses the composer so the @ mention list renders open.
                if let draft = argument("-LAA_FIXTURE_ROOM_DRAFT") {
                    if let surface = fake.state.activeRoomSurface {
                        _ = fake.state.appendToRoomDraft(draft, dashboardID: surface.dashboardID, roomID: surface.room.roomID)
                    }
                    if argument("-LAA_FIXTURE_ROOM_RECIPIENT") == nil {
                        fake.state.mentionInRoomComposer(handle: "monet")
                    }
                }
            }
            if argument("-LAA_CAPTURE_SURFACE") == "work-sessions"
                || argument("-LAA_CAPTURE_SURFACE") == "work-desktop" { captureReady = true }
            if LAALabCaptureFixture.enabled { captureReady = true }
            if args.contains("-LAA_TRACK_B_MATRIX") {
                guard argument("-LAA_CAPTURE_KIND") == "photo",
                      let key = LAAConversationScope.current(fake.state),
                      let exposure = argument("-LAA_CAPTURE_PHOTO"), ["bright", "dark"].contains(exposure),
                      let choice = argument("-LAA_CAPTURE_BUBBLE").flatMap(LAABackground.Bubble.init(rawValue:)),
                      let data = PhotoMatrixReadout.photo(bright: exposure == "bright") else { return }
                do {
                    try LAABackgroundStore.shared.savePhoto(data, for: key, dim: 0, blur: 0)
                    var saved = LAABackgroundStore.shared.setting(for: key)
                    saved.bubbleChoice = choice
                    try LAABackgroundStore.shared.save(saved, for: key)
                    captureReady = true
                } catch { return }
            } else if let raw = argument("-LAA_CAPTURE_KIND") {
                guard let kind = LAABackground.Kind(rawValue: raw), let key = LAAConversationScope.current(fake.state) else { return }
                do {
                    if kind == .photo {
                        // "-LAA_CAPTURE_PHOTO bright|dark|busy|busy-portrait";
                        // the older "-LAA_CAPTURE_WHITE" still means bright.
                        let photo = argument("-LAA_CAPTURE_PHOTO")
                            ?? (args.contains("-LAA_CAPTURE_WHITE") ? "bright" : "dark")
                        let bright = photo == "bright"
                        let portrait = photo == "busy-portrait"
                        let busy = photo == "busy" || portrait
                        guard let data = LAABackgroundFixturePhoto.data(white: bright, busy: busy, portrait: portrait) else { return }
                        try LAABackgroundStore.shared.savePhoto(data, for: key,
                            dim: bright || busy ? 0 : 0.2, blur: bright || busy ? 0 : 8)
                    } else {
                        try LAABackgroundStore.shared.save(LAABackground(kind: kind), for: key)
                    }
                    // "-LAA_CAPTURE_BUBBLE glass" or "standard" chooses the
                    // bubbles; otherwise they follow the background, whatever
                    // an earlier launch saved.
                    var saved = LAABackgroundStore.shared.setting(for: key)
                    saved.bubbleChoice = argument("-LAA_CAPTURE_BUBBLE").flatMap(LAABackground.Bubble.init(rawValue:))
                    try LAABackgroundStore.shared.save(saved, for: key)
                    captureReady = true
                } catch {
                    return
                }
            }
        }
    }

    private var conversationScreen: some View {
        let callable = ProcessInfo.processInfo.arguments.contains("-LAA_FIXTURE_CALLABLE")
        let forceOpaque = ProcessInfo.processInfo.arguments.contains("-LAA_CAPTURE_REDUCE_TRANSPARENCY")
        return baseConversationScreen
            .environment(\.laaForceReduceTransparency, forceOpaque)
            .environmentObject(callable ? pairedBridge : bridge)
            .environmentObject(callable ? fixtureCalls : calls)
    }

    @ViewBuilder private var baseConversationScreen: some View {
        if ProcessInfo.processInfo.arguments.contains("-LAA_FIXTURE_PREVIEW_FAILED") {
            LAAConversationRoute()
                .overlay(alignment: .topTrailing) {
                    Button {
                        // The fixture performs the same successful launch handoff,
                        // with no credentials or live employee state.
                        if let workspace = fake.state.laaEmployeeChatPreview.workspace {
                            let reference = WidgetConversationReference(kind: .dashboard, scopeProfile: workspace.profile, botName: nil,
                                                                        botLabel: nil, sessionID: fake.conversationID, isUnverified: false)
                            if let link = WidgetLaunchLink(action: .employeeChat, workspace: workspace, reference: reference) {
                                fake.state.laaEmployeeChatLaunchEnded(link, outcome: .handled)
                            }
                        }
                    } label: { Text(verbatim: "接続を復元") }.accessibilityIdentifier("fixture.preview.recover")
                }
        } else if captureSurface == "work-sessions" {
            NavigationStack {
                LAAWorkSessionsSection(drafts: workDrafts, refreshID: 0, scrollsInternally: true)
                    .environment(\.laaDesktop, false)
                    .environment(\.horizontalSizeClass, .compact)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(LAAColor.background.ignoresSafeArea())
            }
            .environment(\.laaDesktop, false)
            .environment(\.horizontalSizeClass, .compact)
            .frame(width: chatCaptureWidth ?? 390)
            .clipped()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LAAColor.background.ignoresSafeArea())
        } else if captureSurface == "work-desktop" {
            LAAWorkDesktopSessionsView(drafts: workDrafts, refreshID: 0)
                .environment(\.laaDesktop, true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(LAAColor.background.ignoresSafeArea())
        } else if let width = chatCaptureWidth {
            V2ConversationScreen()
                .frame(width: width)
                .overlay {
                    if captureReady, let key = LAAConversationScope.current(fake.state) {
                        if fake.reconnectProbe != nil {
                            ReconnectSurfaceReadout(backgroundSetting: LAABackgroundStore.shared.setting(for: key))
                        }
                        if ProcessInfo.processInfo.arguments.contains("-LAA_TRACK_B_MATRIX") {
                            PhotoMatrixReadout(setting: LAABackgroundStore.shared.setting(for: key))
                        }
                    }
                }
                .environment(\.horizontalSizeClass, .compact)
        } else {
            V2ConversationScreen()
        }
    }

    /// "-LAA_CAPTURE_SURFACE work-sessions" renders the Work Sessions list
    /// instead of the conversation screen.
    private var captureSurface: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-LAA_CAPTURE_SURFACE"), args.indices.contains(i + 1) else { return nil }
        return args[i + 1]
    }

    /// "-LAA_CHAT_CAPTURE_WIDTH 390" pins the compact chat to an exact width;
    /// "-LAA_FORCE_COMPACT_CHAT" alone keeps the 440 pt default.
    private var chatCaptureWidth: CGFloat? {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-LAA_CHAT_CAPTURE_WIDTH"), args.indices.contains(i + 1),
           let width = Double(args[i + 1]), width > 0 { return CGFloat(width) }
        return args.contains("-LAA_FORCE_COMPACT_CHAT") ? 440 : nil
    }

    private var fixtureColorScheme: ColorScheme? {
        if LAALabCaptureFixture.enabled { return nil }
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-LAA_V2_DARK") { return .dark }
        return args.contains("-LAA_V2_CHAT_FIXTURE") ? .light : nil
    }

    private func captureArgument(_ name: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: name), args.indices.contains(i + 1) else { return nil }
        return args[i + 1]
    }

    /// "-LAA_CAPTURE_DYNAMIC_TYPE extraLarge|accessibility2" scales SwiftUI
    /// text through the environment; the window override below scales UIKit
    /// text too, so Catalyst captures show the real Dynamic Type layout.
    private var fixtureDynamicTypeSize: DynamicTypeSize? {
        switch captureArgument("-LAA_CAPTURE_DYNAMIC_TYPE") {
        case "extraSmall": return .xSmall
        case "small": return .small
        case "medium": return .medium
        case "large": return .large
        case "extraLarge": return .xLarge
        case "extraExtraLarge": return .xxLarge
        case "extraExtraExtraLarge": return .xxxLarge
        case "accessibility1": return .accessibility1
        case "accessibility2": return .accessibility2
        case "accessibility3": return .accessibility3
        case "accessibility4": return .accessibility4
        case "accessibility5": return .accessibility5
        default: return nil
        }
    }

    private var fixtureContentSizeCategory: UIContentSizeCategory? {
        switch captureArgument("-LAA_CAPTURE_DYNAMIC_TYPE") {
        case "extraSmall": return .extraSmall
        case "small": return .small
        case "medium": return .medium
        case "large": return .large
        case "extraLarge": return .extraLarge
        case "extraExtraLarge": return .extraExtraLarge
        case "extraExtraExtraLarge": return .extraExtraExtraLarge
        case "accessibility1": return .accessibilityMedium
        case "accessibility2": return .accessibilityLarge
        case "accessibility3": return .accessibilityExtraLarge
        case "accessibility4": return .accessibilityExtraExtraLarge
        case "accessibility5": return .accessibilityExtraExtraExtraLarge
        default: return nil
        }
    }
}

/// Applies a Dynamic Type category to the hosting window only, so a capture
/// can verify scaled text without changing the Mac's system setting.
struct LAADynamicTypeWindowOverride: UIViewRepresentable {
    let category: UIContentSizeCategory

    final class HostView: UIView {
        var category: UIContentSizeCategory = .large
        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.traitOverrides.preferredContentSizeCategory = category
        }
    }

    func makeUIView(context: Context) -> HostView {
        let view = HostView(frame: .zero)
        view.category = category
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: HostView, context: Context) {
        view.category = category
        view.window?.traitOverrides.preferredContentSizeCategory = category
    }
}

/// Applies Increase Contrast to the hosting window only, so a capture can
/// verify high-contrast colours without changing the Mac's system setting.
struct LAAIncreaseContrastWindowOverride: UIViewRepresentable {
    final class HostView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            window?.traitOverrides.accessibilityContrast = .high
        }
    }

    func makeUIView(context: Context) -> HostView {
        let view = HostView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: HostView, context: Context) {
        // The window override is applied once in didMoveToWindow().
    }
}

enum LAABackgroundFixturePhoto {
    /// `white` is the near-white photo, `busy` the fine high-contrast one
    /// (light and dark specks under every name, time and capsule, like the
    /// owner's Rome rooftops); neither is the dark photo. `portrait` selects
    /// the 640x1280 busy variant that fills a 390 pt screen without fitted
    /// margins; it only applies with `busy`.
    static func data(white: Bool = false, busy: Bool = false, portrait: Bool = false) -> Data? {
        if busy { return busyPhoto(portrait: portrait) }
        if white {
            return UIGraphicsImageRenderer(size: CGSize(width: 100, height: 200)).image { context in
                UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 100, height: 200))
            }.pngData()
        }
        let fixture = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("background-fixture.jpg")
        if let data = try? Data(contentsOf: fixture) { return data }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 900)).image { context in
            UIColor(red: 0.85, green: 0.75, blue: 0.58, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 640, height: 900))
            UIColor(red: 0.2, green: 0.38, blue: 0.35, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 500, width: 640, height: 400))
        }
        return image.pngData()
    }

    /// Keep the dense checker as a worst-case contrast test. For a full-bleed
    /// portrait, use narrow eave shadows at the same pitch instead of covering
    /// half the sky in solid black. Both keep the full-size ridges and chimneys
    /// so the photo importer still samples both luminance extremes.
    private static func busyPhoto(portrait: Bool) -> Data? {
        let size = CGSize(width: 640, height: portrait ? 1280 : 900)
        let light = UIColor(white: 0.97, alpha: 1)
        let dark = UIColor(white: 0.04, alpha: 1)
        return UIGraphicsImageRenderer(size: size).image { context in
            let cg = context.cgContext
            light.setFill()
            cg.fill(CGRect(origin: .zero, size: size))
            dark.setFill()
            let tile: CGFloat = 16
            let shadowHeight = portrait ? tile / 4 : tile
            for (row, y) in stride(from: CGFloat.zero, to: size.height, by: tile).enumerated() {
                let first = row.isMultiple(of: 2) ? tile : 0
                for x in stride(from: first, to: size.width, by: 2 * tile) {
                    cg.fill(CGRect(x: x, y: y, width: tile, height: shadowHeight))
                }
            }
            for rect in [CGRect(x: 40, y: 120, width: 96, height: 40), CGRect(x: 300, y: 260, width: 120, height: 44),
                         CGRect(x: 120, y: 520, width: 80, height: 40), CGRect(x: 420, y: 700, width: 150, height: 44)] {
                cg.fill(rect)
            }
            light.setFill()
            for rect in [CGRect(x: 60, y: 300, width: 64, height: 36), CGRect(x: 380, y: 420, width: 80, height: 36),
                         CGRect(x: 200, y: 640, width: 100, height: 36)] {
                cg.fill(rect)
            }
        }.pngData()
    }
}
/// Stands in for Hermes behind the chat's model and effort pickers. It
/// answers as Hermes does: a switch is reported back through
/// `model.options`, not by the picker itself.
@MainActor
private final class LAAChatModelFixture {
    let variant: String
    private let providers: [ProviderInfo]
    private var model: String?
    private var provider: String?

    init(variant: String, session: String, app: AppState) {
        self.variant = variant
        let shown = app.laaChatRuntime.shown(for: [session])
        model = shown.model; provider = shown.provider
        let ids = variant == "single" ? ["claude-opus-5-5"] : ["claude-opus-5-5", "claude-mythos-5-2", "claude-sonnet-5-5"]
        func info(_ id: String) -> ModelInfo { ModelInfo(id: id, label: nil, reasoningCapable: true) }
        if variant == "harness" {
            // Hermes' rows as the gateway names them (hq/logs/refuseless-route-20261126.md §1).
            providers = [
                ProviderInfo(name: "claude-subscription-directsdk-experimental", models: ["claude-opus-5-5"].map(info)),
                ProviderInfo(name: "laa-pi", models: ["gpt-6.2-sol"].map(info)),
                ProviderInfo(name: "pi-fireworks", models: ["deepseek-v4.1-flash"].map(info)),
                ProviderInfo(name: "laa-agy", models: ["gemini-4-neon"].map(info)),
            ]
            return
        }
        providers = [ProviderInfo(name: "claude", models: ids.map(info), displayName: "Claude")]
    }

    var operations: LAAChatModelOperations {
        LAAChatModelOperations(
            options: { [self] _ in
                var rows = providers
                if variant == "astra", let astra = ProviderInfo(from: AnyCodable(jsonObject: ["slug": "laa-pi", "models": ["gpt-6.2-astra"], "capabilities": ["gpt-6.2-astra": ["reasoning": true]]])) { rows.append(astra) }
                return (model, provider, rows)
            },
            setModel: { [self] _, model, provider, confirmed in
                if model.contains("mythos") && !confirmed {
                    return ModelSwitchOutcome(model: model, confirmRequired: true,
                                              confirmMessage: "Mythosは上位のモデルです。この会話を切り替えますか？")
                }
                self.model = model; self.provider = provider
                return ModelSwitchOutcome(model: model)
            },
            setReasoning: { _, _ in },
            setSpeed: { _, _ in })
    }
}
/// Delegate agents for photographing the working capsule's large size:
/// `-LAA_FIXTURE_WORKING_AGENTS <n>` with the `typing` chat fixture. Names
/// carry the `子｜` prefix that the screen drops.
enum LAAWorkingCaptureFixture {
    static func agents(_ args: [String]) -> [DelegateAgentActivity] {
        guard let raw = args.firstIndex(of: "-LAA_FIXTURE_WORKING_AGENTS").flatMap({ args.indices.contains($0 + 1) ? args[$0 + 1] : nil }),
              let count = Int(raw), count > 0 else { return [] }
        let rows: [(String, String, DelegateAgentActivity.Status)] = [
            ("子｜Hortensia｜Session下部の表示を直す", "claude-opus-5-5", .running),
            ("子｜Read the build log and report the failures", "gpt-6.2-sol", .running),
            ("子｜文言の置換表をまとめる", "gemini-4-neon", .queued),
            ("子｜Check the tab bar glass", "gpt-6.2-sol", .failed),
            ("子｜Usage storage text sizes", "deepseek-v4.1-flash", .queued),
            ("子｜Model picker sections", "claude-opus-5-5", .running),
        ]
        return (0..<count).map { index in
            let row = rows[index % rows.count]
            return DelegateAgentActivity(id: "fixture-agent-\(index)", goal: row.0, model: row.1, status: row.2,
                                         taskCount: count, taskIndex: index, currentTool: row.2 == .running ? "read_file" : nil,
                                         summary: nil, stream: [], hasGatewayID: true, sessionId: "fixture", updatedAt: Date())
        }
    }
}
#endif
