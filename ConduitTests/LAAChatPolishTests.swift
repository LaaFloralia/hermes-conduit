#if LAA_BUILD && DEBUG
import LAAKit
import SwiftUI
import UIKit
import XCTest
@testable import Conduit

/// The owner's 2026-11-11 round: the model menu, the stop control, the
/// resizable follow-up field, model faces, message actions and Usage's refresh.
@MainActor
final class LAAChatPolishTests: XCTestCase {
    private let options = """
    {"profiles":[
     {"id":"opus-high","label":"Claude Opus 5.5","provider":"claude","model":"claude-opus-5-5","effort":"high","fast":true},
     {"id":"opus-xhigh","label":"Claude Opus 5.5","provider":"claude","model":"claude-opus-5-5","effort":"xhigh","fast":true},
     {"id":"sonnet-high","label":"Claude Sonnet 5.5","provider":"claude","model":"claude-sonnet-5-5","effort":"high","fast":false},
     {"id":"sol-high","label":"GPT-6.1 Sol","provider":"codex","model":"gpt-6.1-sol","effort":"high","fast":true}
    ],"defaultProfile":"opus-high","defaultMode":"bypass"}
    """

    private func session(provider: String = "claude", model: String = "claude-opus-5-5", effort: String = "high",
                         phase: String = "running", capabilities: String = #"{"effort":true,"fast":true,"model":true}"#,
                         name: String = "実行中の会話", colabJSON: String? = nil)
        throws -> LAAWorkSession {
        let colabField = colabJSON.map { ",\"colab\":\($0)" } ?? ""
        let json = """
        {"id":"ses_5555555555555555","name":"\(name)","requestId":"r","workspaceId":"w","profile":"opus-high",
         "requested":{"provider":"\(provider)","model":"\(model)","effort":"\(effort)"},
         "observed":{"provider":"\(provider)","model":"\(model)","effort":"\(effort)"},
         "runtimeVerified":true,"observedFast":false,"capabilities":\(capabilities),"phase":"\(phase)",
         "createdAt":"2026-11-06T00:00:00Z","updatedAt":"2026-11-06T00:00:00Z",
         "events":{"lastSeq":1,"oldestSeq":1,"cursor":"c"},"observation":{"available":true,"code":null}\(colabField)}
        """
        return try JSONDecoder().decode(LAAWorkSession.self, from: Data(json.utf8))
    }

    private var decodedOptions: LAAWorkSessionOptions {
        get throws { try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(options.utf8)) }
    }

    // MARK: - 1. The running session's model menu

    func testModelChoicesStayWithinTheProviderAndTheCapabilityDecodes() throws {
        let running = try session()
        XCTAssertEqual(running.capabilities?.model, true)
        let choices = LAAWorkSessionStyle.modelChoices(running, options: try decodedOptions)
        XCTAssertEqual(choices.map(\.model), ["claude-opus-5-5", "claude-sonnet-5-5"],
                       "one row per model, no GPT model for a Claude session")
        XCTAssertEqual(choices.map(\.label), ["Opus 5.5", "Sonnet 5.5"])
        let gpt = try session(provider: "codex", model: "gpt-6.1-sol")
        XCTAssertEqual(LAAWorkSessionStyle.modelChoices(gpt, options: try decodedOptions).map(\.model), ["gpt-6.1-sol"])
        // An older Bridge says nothing about model changes.
        let old = try session(capabilities: #"{"effort":true}"#)
        XCTAssertNil(old.capabilities?.model)
    }

    func testListRowNamesTheModelTheOwnerSwitchedTo() throws {
        let switched = try session(model: "claude-sonnet-5-5")
        XCTAssertEqual(LAAWorkSessionStyle.model(switched, options: try decodedOptions), "Sonnet 5.5 High")
        let same = try session()
        XCTAssertEqual(LAAWorkSessionStyle.model(same, options: try decodedOptions), "Opus 5.5 High")
    }

    // MARK: - Session heading and First Prompt

    func testSessionHeaderShowsTheSameTitleAndHarnessWhileRunningAndWaiting() throws {
        let running = try session()
        let waiting = try session(phase: "awaiting_review")
        for size in [DynamicTypeSize.large, .accessibility3] {
            @MainActor func rendered(_ session: LAAWorkSession) throws -> (Int, Int, [UInt8]) {
                let pill = LAAWorkSessionHeaderPill(session: session)
                    .frame(width: 196)
                    .environment(\.dynamicTypeSize, size)
                    .environment(\.laaForceReduceTransparency, true)
                let image = try XCTUnwrap(ImageRenderer(content: pill).cgImage)
                var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
                let ctx = try XCTUnwrap(CGContext(
                    data: &pixels, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: image.width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                return (image.width, image.height, pixels)
            }
            let a = try rendered(running)
            let b = try rendered(waiting)
            XCTAssertEqual(a.0, b.0)
            XCTAssertEqual(a.1, b.1)
            XCTAssertEqual(a.2.count, b.2.count)
            let maxDiff = zip(a.2, b.2).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
            XCTAssertLessThanOrEqual(maxDiff, 1, "rendered pill pixels must match while running and waiting")
        }
    }

    func testSessionColabStatusDecodesAndFailsClosedWhenIdleStaleOrUnknown() throws {
        let now = try XCTUnwrap(LAAWorkSession.ColabStatus.parseISO8601("2026-12-20T13:35:00.000Z"))
        let accountActive = try session(colabJSON: """
            {"state":"active","scope":"account","activeCount":5,"concurrencyLimit":10,"gpu":null,
             "updatedAt":"2026-12-20T13:31:00.000Z","freshUntil":"2026-12-20T14:01:00.000Z"}
            """)
        XCTAssertEqual(accountActive.colab?.isActive(at: now), true)
        XCTAssertEqual(accountActive.colab?.inlineText(at: now), "Colab 5")
        XCTAssertEqual(accountActive.colab?.accessibilityDescription(at: now), "Colab稼働中（アカウント全体 5/10）")
        XCTAssertEqual(
            LAAWorkSessionHeaderPill.accessibilityLabel(session: accountActive, phase: "running", now: now),
            "実行中の会話、Running、Colab稼働中（アカウント全体 5/10）"
        )

        let sessionLinked = try session(provider: "pi-colab-llm", colabJSON: """
            {"state":"active","scope":"session","activeCount":1,"concurrencyLimit":10,"gpu":"L4",
             "updatedAt":"2026-12-20T13:31:00.000Z","freshUntil":"2026-12-20T14:01:00.000Z"}
            """)
        XCTAssertEqual(sessionLinked.colab?.isActive(at: now), true)
        XCTAssertEqual(sessionLinked.colab?.inlineText(at: now), "Colab")
        XCTAssertEqual(sessionLinked.colab?.accessibilityDescription(at: now), "Colab稼働中（このセッション・L4）")

        // Stale freshUntil fails closed even if cached state said "active".
        let expired = try XCTUnwrap(LAAWorkSession.ColabStatus.parseISO8601("2026-12-20T14:01:00.000Z"))
        XCTAssertEqual(accountActive.colab?.isActive(at: expired), false)
        XCTAssertNil(accountActive.colab?.inlineText(at: expired))
        XCTAssertEqual(
            LAAWorkSessionHeaderPill.accessibilityLabel(session: accountActive, phase: "running", now: expired),
            "実行中の会話、Running"
        )

        // Idle, zero-count account, missing freshUntil, and unrecognized states all fail closed.
        for raw in [
            #"{"state":"idle","scope":"account","activeCount":0,"concurrencyLimit":10,"freshUntil":"2026-12-20T14:01:00.000Z"}"#,
            #"{"state":"active","scope":"account","activeCount":0,"concurrencyLimit":10,"freshUntil":"2026-12-20T14:01:00.000Z"}"#,
            #"{"state":"active","scope":"account","activeCount":5,"concurrencyLimit":10}"#,
            #"{"state":"stale","scope":"unknown","activeCount":null,"concurrencyLimit":10}"#,
            #"{"state":"unavailable","scope":"unknown"}"#,
            #"{"state":"future_state","scope":"future_scope","activeCount":2,"freshUntil":"2026-12-20T14:01:00.000Z"}"#,
        ] {
            let decoded = try session(colabJSON: raw)
            XCTAssertEqual(decoded.colab?.isActive(at: now), false, "must fail closed for \(raw)")
            XCTAssertNil(decoded.colab?.inlineText(at: now))
        }
    }

    func testSessionHeaderColabBadgeRendersInlineWithoutExtraHeightAndHidesWhenStaleOrIdle() throws {
        let now = try XCTUnwrap(LAAWorkSession.ColabStatus.parseISO8601("2026-12-20T13:35:00.000Z"))
        let width = try XCTUnwrap(LAAConversationHeaderLayout.nameWidth(screenWidth: 440))
        let plain = try session(name: "HP｜公開準備")
        let idle = try session(name: "HP｜公開準備", colabJSON: """
            {"state":"idle","scope":"account","activeCount":0,"concurrencyLimit":10,"freshUntil":"2026-12-20T14:01:00.000Z"}
            """)
        let stale = try session(name: "HP｜公開準備", colabJSON: """
            {"state":"active","scope":"account","activeCount":5,"concurrencyLimit":10,"freshUntil":"2026-12-20T13:34:00.000Z"}
            """)
        let accountActive = try session(name: "HP｜公開準備", colabJSON: """
            {"state":"active","scope":"account","activeCount":5,"concurrencyLimit":10,"freshUntil":"2026-12-20T14:01:00.000Z"}
            """)
        let sessionActive = try session(name: "HP｜公開準備", colabJSON: """
            {"state":"active","scope":"session","activeCount":1,"concurrencyLimit":10,"gpu":"L4","freshUntil":"2026-12-20T14:01:00.000Z"}
            """)

        for scheme in [ColorScheme.light, .dark] {
            @MainActor func rendered(_ row: LAAWorkSession) throws -> (Int, Int, [UInt8]) {
                let pill = LAAWorkSessionHeaderPill(session: row, now: now)
                    .frame(maxWidth: width)
                    .environment(\.colorScheme, scheme)
                    .environment(\.laaForceReduceTransparency, true)
                let image = try XCTUnwrap(ImageRenderer(content: pill).cgImage)
                var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
                let ctx = try XCTUnwrap(CGContext(
                    data: &pixels, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: image.width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ))
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                return (image.width, image.height, pixels)
            }

            let base = try rendered(plain)
            for hidden in [idle, stale] {
                let other = try rendered(hidden)
                XCTAssertEqual(base.0, other.0)
                XCTAssertEqual(base.1, other.1)
                let maxDiff = zip(base.2, other.2).reduce(0) { max($0, abs(Int($1.0) - Int($1.1))) }
                XCTAssertLessThanOrEqual(maxDiff, 1, "idle/stale Colab status must render identically to nil")
            }

            for active in [accountActive, sessionActive] {
                let shown = try rendered(active)
                XCTAssertEqual(shown.1, base.1, "inline Colab badge must add ZERO vertical height to header pill")
                XCTAssertGreaterThan(shown.0, base.0, "inline Colab badge must sit horizontally beside the title")
            }
        }

        // Two-line title also keeps identical height with inline Colab badge.
        let twoLineName = "Hortensia｜Sessionヘッダー表示確認"
        let twoLinePlain = try session(name: twoLineName)
        let twoLineColab = try session(name: twoLineName, colabJSON: """
            {"state":"active","scope":"account","activeCount":5,"concurrencyLimit":10,"freshUntil":"2026-12-20T14:01:00.000Z"}
            """)
        let hPlain = UIHostingController(rootView: LAAWorkSessionHeaderPill(session: twoLinePlain, now: now))
            .sizeThatFits(in: CGSize(width: width, height: 200)).height
        let hColab = UIHostingController(rootView: LAAWorkSessionHeaderPill(session: twoLineColab, now: now))
            .sizeThatFits(in: CGSize(width: width, height: 200)).height
        XCTAssertEqual(hColab, hPlain, accuracy: 1.0, "2-line header pill height must stay unchanged with inline Colab badge")

        #if !targetEnvironment(macCatalyst)
        XCTAssertGreaterThanOrEqual(LAAButtonMetrics.chromeSurfaceHit, 44, "iPhone header button tap target must stay >= 44pt")
        #endif
    }

    func testSessionHeaderPillExpandsDownwardForThinkingMatchingChatAndPreservingColab() throws {
        let now = try XCTUnwrap(LAAWorkSession.ColabStatus.parseISO8601("2026-12-20T13:35:00.000Z"))
        let start = now.addingTimeInterval(-42)
        let width = try XCTUnwrap(LAAConversationHeaderLayout.nameWidth(screenWidth: 440))
        let plain = try session(name: "HP｜公開準備")
        let withColab = try session(name: "HP｜公開準備", colabJSON: """
            {"state":"active","scope":"account","activeCount":5,"concurrencyLimit":10,"freshUntil":"2026-12-20T14:01:00.000Z"}
            """)
        let runningStatus = LAAWorkingStatus(word: "Running", startedAt: start, orb: .thinking)
        let fanoutStatus = LAAWorkingStatus(
            word: "Running",
            startedAt: nil,
            orb: .thinking,
            children: [LAAWorkingChild(id: "c1", title: "Sub", state: .running)]
        )
        let compactingStatus = LAAWorkingStatus(word: "Compacting", startedAt: start, orb: .thinking)

        for row in [plain, withColab] {
            for type in [DynamicTypeSize.large, .accessibility3] {
                for fallback in [false, true] {
                    @MainActor func measure(_ status: LAAWorkingStatus?) -> CGSize {
                        let view = LAAWorkSessionHeaderPill(session: row, working: status, obscured: false, now: now)
                            .environment(\.dynamicTypeSize, type)
                            .environment(\.laaForceReduceTransparency, fallback)
                            .environment(\.laaForceReduceMotion, fallback)
                        return UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 300))
                    }
                    let idle = measure(nil)
                    let running = measure(runningStatus)
                    let fanout = measure(fanoutStatus)
                    let compacting = measure(compactingStatus)
                    XCTAssertLessThanOrEqual(running.width, width + 0.5)
                    XCTAssertEqual(running.height - idle.height, LAAHeaderActivityLayout.height(type), accuracy: 1.0)
                    XCTAssertEqual(fanout.height, running.height, accuracy: 0.5)
                    XCTAssertEqual(compacting.height, running.height, accuracy: 0.5)
                    XCTAssertEqual(fanout.width, running.width, accuracy: 0.5)
                }
            }
        }
    }

    func testFirstPromptPeelsCompleteDeliveryBlocksAtEitherEdgeOnly() {
        for tag in ["project_instructions", "project_files", "orchestrator_preset", "initial_instruction",
                    "paseo-system", "session_interaction", "Session Interaction"] {
            let block = "<\(tag.uppercased()) source=\"work\">\nsetup\n</\(tag)>"
            let request = "Keep this example:\n\(block)\n\n  Preserve my indentation."
            XCTAssertEqual(LAAWorkInitialInstruction.cleanText("\(block)\n\n\(request)\n\n\(block)"), request)
            XCTAssertEqual(LAAWorkInitialInstruction.cleanText(request), request)
        }
        let nested = "<project_files>a<project_files>b</project_files>c</project_files>"
        XCTAssertEqual(LAAWorkInitialInstruction.cleanText("\(nested)\nPrompt\n\n\(nested)"), "Prompt")
        let inlineEnd = "Here is an example: <paseo-system>foo</paseo-system>"
        XCTAssertEqual(LAAWorkInitialInstruction.cleanText(inlineEnd), inlineEnd)
        let inlineStart = "<orchestrator_preset>x</orchestrator_preset> is an XML tag."
        XCTAssertEqual(LAAWorkInitialInstruction.cleanText(inlineStart), inlineStart)
        let wrappedInteraction = "<Session Interaction>\nbody inside\n</Session Interaction>"
        XCTAssertEqual(LAAWorkInitialInstruction.cleanText(wrappedInteraction), "body inside")
        let wrappedLowerInteraction = "<session_interaction>hello world</session_interaction>"
        XCTAssertEqual(LAAWorkInitialInstruction.cleanText(wrappedLowerInteraction), "hello world")
    }

    func testFirstPromptUnwrapsBridgePreamblesAndUserRequestOnceForDisplayAndCopy() throws {
        let request = "Review café\n\n  Working directory: keep this example."
        let raw = "Origin / owner: laa-bridge\r\nClient request ID: laa-bridge-demo\r\n\r\n"
            + "Working directory: /tmp — use this absolute path for files and commands.\r\n\r\n"
            + "<project_files>setup</project_files>\r\n<USER_REQUEST>\r\n\(request)\r\n</USER_REQUEST>\r\n"
            + "<Session Interaction>routing</Session Interaction>"
        let data = try JSONEncoder().encode(["text": raw, "source": "Bridge", "createdAt": "now"])
        let instruction = try JSONDecoder().decode(LAAWorkInitialInstruction.Instruction.self, from: data)
        XCTAssertEqual(instruction.prompt, request)
        XCTAssertEqual(LAAWorkInitialInstruction.cleanText(
            "Working directory: /tmp — use this absolute path for files and commands.\n\n\(request)"), request)
        XCTAssertEqual(LAAWorkInitialInstruction.cleanText("<user_request>\(request)</user_request>"), request)
    }

    func testFirstPromptPreservesRawTextWhenUnwrappedIncompleteOrEmptyAfterCleaning() {
        for raw in ["", "  \n\t", "  Keep\tthis\n\n  indentation.\r\n", "<project_files>unclosed",
                    "<user_request>one</user_request> and <user_request>two</user_request>",
                    "<user_request>\nA\n</USER_REQUEST>",
                    "<user_request>body</user_request >",
                    "<session_interaction>body</session_interaction >",
                    "Quote <USER_REQUEST>literally</USER_REQUEST>", "Origin / owner: laa-bridge-example\n  details",
                    "<paseo-system>\nonly wrapper\n</paseo-system>",
                    "<project_instructions>only setup</project_instructions>\n<user_request>  </user_request>\n",
                    "<Session Interaction>\n   \n</Session Interaction>",
                    "Working directory: /tmp\nExplain this"] {
            XCTAssertEqual(LAAWorkInitialInstruction.cleanText(raw), raw)
        }
    }

    // MARK: - 4. Model faces

    func testEachModelFamilyGetsItsOwnFace() {
        XCTAssertEqual(LAAModelFace.face(model: "claude-opus-5-5", provider: "claude"), .claude)
        XCTAssertEqual(LAAModelFace.face(model: "claude-sonnet-5-5", provider: "claude"), .claude)
        XCTAssertEqual(LAAModelFace.face(model: "claude-haiku-5-5", provider: "claude"), .claude)
        XCTAssertEqual(LAAModelFace.face(model: "claude-mythos-5-2", provider: nil), .claude)
        XCTAssertEqual(LAAModelFace.face(model: "claude-fable-5-2", provider: nil), .claude)
        XCTAssertEqual(LAAModelFace.face(model: "gpt-6.1-sol", provider: "codex"), .gpt(.sol))
        XCTAssertEqual(LAAModelFace.face(model: "gpt-6.1-terra", provider: "codex"), .gpt(.terra))
        XCTAssertEqual(LAAModelFace.face(model: "gpt-6-luna", provider: "codex"), .gpt(.luna))
        XCTAssertEqual(LAAModelFace.face(model: "gpt-6-astra", provider: "codex"), .gpt(.astra))
        XCTAssertEqual(LAAModelFace.face(model: "gpt-5", provider: nil), .gpt(.other))
        XCTAssertEqual(LAAModelFace.face(model: #"["opencode-go","deepseek-v4.1-flash"]"#, provider: "dsh"), .deepSeek)
        XCTAssertEqual(LAAModelFace.face(model: "gemini-3-pro", provider: nil), .gemini)
        XCTAssertEqual(LAAModelFace.face(model: "grok-5", provider: nil), .grok)
        XCTAssertEqual(LAAModelFace.face(model: "laa-router", provider: "other"), .unknown)
        XCTAssertEqual(LAAModelFace.face(model: nil, provider: nil), .unknown)
    }

    /// The model menu keeps its readable label; model rank belongs to the
    /// selected glass control and adds no ring ornaments to menu rows.
    func testMenuRowsDoNotAddModelRankOrnaments() throws {
        for scheme in [ColorScheme.light, .dark] {
            func rendered(_ model: String?) throws -> Data {
                let row = LAAModelMenu.Name(label: "Same label", model: model)
                    .environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: row)
                renderer.scale = 2
                return try XCTUnwrap(UIImage(cgImage: XCTUnwrap(renderer.cgImage)).pngData())
            }
            let plain = try rendered(nil)
            for model in ["claude-opus-5-5", "claude-mythos-5-2", "claude-fable-5-2", "gpt-6-astra"] {
                XCTAssertEqual(try rendered(model), plain)
            }
        }
    }

    // MARK: - 5. Quote and good

    func testQuoteIsAMarkdownBlockAddedAfterTheDraft() {
        XCTAssertEqual(LAAWorkQuoteRequest.markdown("一行目\n\n二行目"), "> 一行目\n>\n> 二行目\n\n")
        XCTAssertEqual(LAAWorkQuoteRequest.markdown("   "), "")
        let long = LAAWorkQuoteRequest.markdown(String(repeating: "あ", count: 500), limit: 10)
        XCTAssertEqual(long, "> " + String(repeating: "あ", count: 10) + "…\n\n")
        XCTAssertEqual(LAAWorkQuoteRequest.inserting("> q\n\n", into: ""), "> q\n\n")
        XCTAssertEqual(LAAWorkQuoteRequest.inserting("> q\n\n", into: "書きかけ"), "書きかけ\n\n> q\n\n",
                       "a draft in progress is kept, the quote goes after it")
        XCTAssertEqual(LAAWorkQuoteRequest.inserting("> q\n\n", into: "a\n\n"), "a\n\n> q\n\n")
    }

    func testGoodMarksToggleAndKeepTheNewestWithinCapacity() {
        let key = LAAWorkLikes.key(session: "s", message: "m")
        let on = LAAWorkLikes.toggled("", key: key)
        XCTAssertEqual(LAAWorkLikes.decode(on), ["s/m"])
        XCTAssertEqual(LAAWorkLikes.decode(LAAWorkLikes.toggled(on, key: key)), [])
        var raw = ""
        for index in 0..<(LAAWorkLikes.capacity + 3) { raw = LAAWorkLikes.toggled(raw, key: "s/\(index)") }
        let kept = LAAWorkLikes.decode(raw)
        XCTAssertEqual(kept.count, LAAWorkLikes.capacity)
        XCTAssertEqual(kept.first, "s/3")
        XCTAssertEqual(kept.last, "s/\(LAAWorkLikes.capacity + 2)")
    }

    // MARK: - Pictures (440 × 956, light and dark)

    func testShotsOfTheFollowUpRowTranscriptAndFaces() throws {
        let running = try session()
        let opts = try decodedOptions
        let store = ComposerDraftStore(capacity: 10, fileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("laa-polish-\(UUID().uuidString).json"))
        let likes = UserDefaults.standard.string(forKey: LAAWorkLikes.storageKey)
        UserDefaults.standard.set(LAAWorkLikes.key(session: running.id, message: "a2"), forKey: LAAWorkLikes.storageKey)
        defer { UserDefaults.standard.set(likes, forKey: LAAWorkLikes.storageKey) }
        let messages: [LAAWorkConversationMessage] = [
            .init(id: "u1", role: "user", text: "見積りの比較表を作って、安い順に並べてください。", timestamp: "2026-11-11T01:00:00Z"),
            .init(id: "a1", role: "assistant", text: "3社の見積りを比較しました。最安はB社で、納期はA社が最短です。", timestamp: "2026-11-11T01:01:00Z"),
            .init(id: "u2", role: "user", text: "B社の条件をもう少し詳しく。", timestamp: "2026-11-11T01:02:00Z"),
            .init(id: "a2", role: "assistant", text: "B社は前払い50%、納期は3週間です。", timestamp: "2026-11-11T01:03:00Z"),
        ]
        for style in [UIUserInterfaceStyle.light, .dark] {
            let suffix = style == .dark ? "dark" : "light"
            let page = VStack(alignment: .leading, spacing: LAASpacing.x4) {
                LAAWorkSessionHeaderPill(session: running)
                    .frame(maxWidth: .infinity)
                ForEach(Array(messages.enumerated()), id: \.element.id) { _, message in
                    LAAWorkMessageRow(message: message, sessionID: running.id, agentName: "Opus 5.5 · High",
                                      continues: false, responseSize: ChatTypography.defaultSize.rawValue,
                                      model: running.observed, onQuote: { _ in })
                }
                Spacer(minLength: 0)
                LAAWorkMessageForm(
                    sessionID: running.id, readiness: .send, drafts: store,
                    settingsRow: AnyView(LAAWorkSessionControls(session: running, options: opts,
                                                                changing: .constant(false), changingFast: .constant(false),
                                                                notice: .constant(nil)) {}),
                    interrupt: AnyView(stopReplica), onCheckState: {}, onDecision: {}
                ) { _ in }
            }
            .padding(.horizontal, LAASpacing.horizontal).padding(.vertical, LAASpace.s48)
            try capture(page, style: style, name: "before-work-session-polish-\(suffix)")

            let runningWithColab = try session(colabJSON: """
                {"state":"active","scope":"account","activeCount":5,"concurrencyLimit":10,"gpu":null,
                 "updatedAt":"2026-12-20T13:31:00.000Z","freshUntil":"2099-12-31T23:59:59.000Z"}
                """)
            let pageColab = VStack(alignment: .leading, spacing: LAASpacing.x4) {
                LAAWorkSessionHeaderPill(session: runningWithColab)
                    .frame(maxWidth: .infinity)
                ForEach(Array(messages.enumerated()), id: \.element.id) { _, message in
                    LAAWorkMessageRow(message: message, sessionID: runningWithColab.id, agentName: "Opus 5.5 · High",
                                      continues: false, responseSize: ChatTypography.defaultSize.rawValue,
                                      model: runningWithColab.observed, onQuote: { _ in })
                }
                Spacer(minLength: 0)
                LAAWorkMessageForm(
                    sessionID: runningWithColab.id, readiness: .send, drafts: store,
                    settingsRow: AnyView(LAAWorkSessionControls(session: runningWithColab, options: opts,
                                                                changing: .constant(false), changingFast: .constant(false),
                                                                notice: .constant(nil)) {}),
                    interrupt: AnyView(stopReplica), onCheckState: {}, onDecision: {}
                ) { _ in }
            }
            .padding(.horizontal, LAASpacing.horizontal).padding(.vertical, LAASpace.s48)
            try capture(pageColab, style: style, name: "after-work-session-colab-\(suffix)")

            let faces = VStack(alignment: .leading, spacing: LAASpace.s12) {
                ForEach(Self.faceSamples, id: \.0) { sample in
                    HStack(spacing: 12) {
                        LAAModelMark(model: sample.1, provider: sample.2, size: 40)
                        LAAModelMark(model: sample.1, provider: sample.2, size: 22)
                        Text(verbatim: sample.0).font(.body).foregroundStyle(LAAColor.text)
                    }
                }
            }.padding(LAASpace.s32).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            try capture(faces, style: style, name: "model-faces-\(suffix)")
        }
    }

    static let faceSamples: [(String, String?, String?)] = [
        ("Opus 5.5", "claude-opus-5-5", "claude"), ("Sonnet 5.5", "claude-sonnet-5-5", "claude"),
        ("Haiku 5.5", "claude-haiku-5-5", "claude"), ("Mythos 5.2", "claude-mythos-5-2", "claude"),
        ("Fable 5.2", "claude-fable-5-2", "claude"), ("GPT-6.1 Sol", "gpt-6.1-sol", "codex"),
        ("GPT-6.1 Terra", "gpt-6.1-terra", "codex"), ("GPT-6 Luna", "gpt-6-luna", "codex"),
        ("GPT-6 Astra", "gpt-6-astra", "codex"), ("DeepSeek V4.1 Flash", #"["opencode-go","deepseek-v4.1-flash"]"#, "dsh"),
        ("Gemini", "gemini-3-pro", nil), ("Grok", "grok-5", nil), ("その他", "laa-router", "other"),
    ]

    /// The detail's stop control is private to it; this is the same drawing.
    private var stopReplica: some View {
        Image(systemName: "stop.fill")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(LAAColor.end)
            .frame(width: 36, height: 36)
            .conduitGlassControl(cornerRadius: 18, tint: LAAColor.end.opacity(0.10), interactive: true)
    }

    private func capture<V: View>(_ view: V, style: UIUserInterfaceStyle, name: String) throws {
        let bridge = LAABridgeSession(statusForTesting: .paired)
        let screen = ZStack { LAAColor.background.ignoresSafeArea(); view }
            .environmentObject(bridge)
            .environment(\.locale, Locale(identifier: "ja_JP"))
            .preferredColorScheme(style == .dark ? .dark : .light)
        let host = UIHostingController(rootView: screen)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let previous = scenes.flatMap(\.windows).first(where: \.isKeyWindow)
        let scene = try XCTUnwrap(previous?.windowScene ?? scenes.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 440, height: 956)
        window.traitOverrides.horizontalSizeClass = .compact
        window.traitOverrides.verticalSizeClass = .regular
        window.traitOverrides.userInterfaceStyle = style
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKeyAndVisible() }
        host.view.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let format = UIGraphicsImageRendererFormat(); format.scale = 2; format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["LAA_CAPTURE_SHOTS_DIR"], !dir.isEmpty,
           name.hasPrefix("before-") || name.hasPrefix("after-"),
           let png = image.pngData() {
            let outURL = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
            try? png.write(to: outURL, options: .atomic)
        }
    }
}
#endif
