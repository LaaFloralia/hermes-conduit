#if LAA_BUILD
import XCTest
@testable import Conduit

/// The chat composer's model · effort chip reads what Hermes reports for the
/// running agent (`session.info`), in the shapes it really sends, and says
/// 「不明」 for anything missing.
final class LAAChatRuntimeTests: XCTestCase {
    private func report(_ object: [String: AnyCodable], for session: String, into runtime: inout LAAChatRuntime) {
        let snapshot = SessionRuntimeSnapshot(object: object)
        runtime.apply(sessionID: session, model: snapshot.model, provider: snapshot.provider,
                      effort: snapshot.reasoningEffort)
    }

    func testAstraOffersOnlySupportedRouteEffortsAfterSwitch() {
        XCTAssertEqual(LAAChatModelCatalog.efforts(current: "high", model: "gpt-6-astra", provider: "openai-codex"),
                       ["low", "medium", "high", "xhigh", "max"])
        XCTAssertEqual(LAAChatModelCatalog.efforts(current: "high", model: "claude-mythos-5-2", provider: "claude"), LAAEffort.order)
    }

    func testModelAndEffortAsHermesReportsThem() {
        var runtime = LAAChatRuntime()
        report(["model": .string("deepseek-v4.1-flash"), "provider": .string("laa-dsh"),
                "reasoning_effort": .string("high"), "running": .bool(false)], for: "a", into: &runtime)
        XCTAssertEqual(runtime.shown(for: ["a"]),
                       .init(model: "deepseek-v4.1-flash", provider: "laa-dsh", effort: "high",
                             modelReported: true, effortReported: true))
    }

    /// Hermes sends `"reasoning_effort": ""` when the agent has no level of
    /// its own (the provider's default): that is unknown, not a guess.
    func testAModelWithoutAnEffortShowsUnknownEffort() {
        var runtime = LAAChatRuntime()
        report(["model": .string("claude-opus-5-5"), "provider": .string("claude"),
                "reasoning_effort": .string("")], for: "a", into: &runtime)
        XCTAssertEqual(runtime.shown(for: ["a"]),
                       .init(model: "claude-opus-5-5", provider: "claude", effort: nil,
                             modelReported: true, effortReported: true))
    }

    /// A dormant chat's info carries neither.
    func testNeitherReportedShowsUnknownForBoth() {
        var runtime = LAAChatRuntime()
        report(["model": .string(""), "provider": .string(""), "reasoning_effort": .string("")], for: "a", into: &runtime)
        XCTAssertEqual(runtime.shown(for: ["a"]),
                       .init(model: nil, provider: nil, effort: nil, modelReported: true, effortReported: true))
        var silent = LAAChatRuntime()
        report(["running": .bool(true)], for: "a", into: &silent)
        XCTAssertEqual(silent.shown(for: ["a"]), .init(model: nil, provider: nil, effort: nil))
    }

    /// Another employee's chat never shows the previous chat's values, and
    /// a later report (a model switch mid-chat) replaces them.
    func testValuesFollowTheChatAndItsChanges() {
        var runtime = LAAChatRuntime()
        report(["model": .string("claude-opus-5-5"), "provider": .string("claude"),
                "reasoning_effort": .string("high")], for: "monet", into: &runtime)
        XCTAssertEqual(runtime.shown(for: ["ada"]), .init(model: nil, provider: nil, effort: nil))
        report(["model": .string("deepseek-v4.1-flash"), "provider": .string("laa-dsh"),
                "reasoning_effort": .string("high")], for: "ada", into: &runtime)
        XCTAssertEqual(runtime.shown(for: ["ada"]).model, "deepseek-v4.1-flash")
        // A status without the model keeps the model and takes the effort.
        report(["reasoning_effort": .string("xhigh")], for: "ada", into: &runtime)
        XCTAssertEqual(runtime.shown(for: ["ada"]),
                       .init(model: "deepseek-v4.1-flash", provider: "laa-dsh", effort: "xhigh",
                             modelReported: true, effortReported: true))
        // Known by any of the chat's ids (runtime and stored).
        XCTAssertEqual(runtime.shown(for: ["stored-ada", "ada"]).effort, "xhigh")
    }

    func testPosixAndDashboardBridgeErrorsClassifyAsTransportNotInternal() {
        let pipeErr = POSIXError(.EPIPE)
        let resetNS = NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.ECONNRESET.rawValue))
        let timedOutPOSIX = POSIXError(.ETIMEDOUT)

        XCTAssertEqual(HermesChatFailure.failure(pipeErr).code, .runtimeUnavailable)
        XCTAssertEqual(HermesChatFailure.failure(resetNS).code, .runtimeUnavailable)
        XCTAssertEqual(HermesChatFailure.failure(timedOutPOSIX).code, .timeout)
        XCTAssertEqual(HermesChatFailure.failure(DashboardTicketBridgeError.notReady).code, .runtimeUnavailable)
        XCTAssertEqual(HermesChatFailure.failure(DashboardTicketBridgeError.http(status: 504, detail: "gw")).code, .timeout)

        XCTAssertTrue(AppState.isAmbiguousPromptDelivery(pipeErr))
        XCTAssertTrue(AppState.isAmbiguousPromptDelivery(resetNS))
        XCTAssertFalse(AppState.isAmbiguousPromptDelivery(HermesError.notConnected))
    }

    @MainActor
    func testComposerSendIsCheckingClearsWhenDisconnected() {
        let suiteName = "test.composer.sendcheck.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let appState = AppState(defaults: defaults, loadSavedConnection: false)
        appState.isConnected = false
        XCTAssertFalse(appState.composerSendIsChecking)
        appState.isConnected = true
        appState.setTurnStateForTesting(.reconnecting)
        XCTAssertFalse(appState.composerSendIsChecking)
    }

    @MainActor
    func testMonetDirectAndAllStaffShareCanonicalAllowListAndRuntimeSync() throws {
        // 1. Provider kept on a partial same-session, same-model report (and effort omitted keeps its value),
        //    while equivalent session IDs resolve the same live readout.
        var runtime = LAAChatRuntime()
        runtime.apply(sessionID: "s-monet-direct", model: "gemini-4-neon", provider: "laa-agy", effort: "high")
        runtime.apply(sessionID: "s-monet-direct", model: "gemini-4-neon", provider: nil, effort: nil)
        XCTAssertEqual(
            runtime.shown(for: ["s-monet-direct", "s-monet-direct-alias"]),
            .init(model: "gemini-4-neon", provider: "laa-agy", effort: "high", modelReported: true, effortReported: true)
        )
        // A different model on the same session must not inherit the old provider.
        runtime.apply(sessionID: "s-monet-direct", model: "claude-opus-5-5", provider: nil, effort: nil)
        XCTAssertEqual(runtime.shown(for: ["s-monet-direct"]).provider, nil)
        XCTAssertEqual(runtime.shown(for: ["s-monet-direct"]).effort, "high")
        // A different session with the same model must not inherit the previous session's provider.
        runtime.apply(sessionID: "s-all-staff", model: "gemini-4-neon", provider: "laa-agy", effort: "xhigh")
        runtime.apply(sessionID: "s-other-room", model: "gemini-4-neon", provider: nil, effort: nil)
        XCTAssertNil(runtime.shown(for: ["s-other-room"]).provider)

        // 2. Both Monet 1:1 and All Staff compute the exact same filtered choices once the canonical
        //    allowlist is recorded (in either open order), and LAAChatModelAllowList.record posts its notification.
        let allowSuite = "test.monet.allowlist.\(UUID().uuidString)"
        let allowDefaults = try XCTUnwrap(UserDefaults(suiteName: allowSuite))
        defer {
            LAAChatModelAllowList.resetForTesting()
            allowDefaults.removePersistentDomain(forName: allowSuite)
        }
        LAAChatModelAllowList.resetForTesting()
        XCTAssertNil(LAAChatModelAllowList.current(allowDefaults))

        var notifications = 0
        let token = NotificationCenter.default.addObserver(
            forName: LAAChatModelAllowList.didChangeNotification,
            object: nil,
            queue: nil
        ) { _ in
            notifications += 1
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let options = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(#"""
        {"profiles":[
          {"id":"neon-high","label":"Gemini 4 Neon","provider":"antigravity","model":"gemini-4-neon","effort":"high","fast":false},
          {"id":"opus-medium","label":"Opus 5.5","provider":"claude","model":"claude-opus-5-5","effort":"medium","fast":false}
        ],"defaultProfile":"opus-medium","defaultMode":"bypass"}
        """#.utf8))
        LAAChatModelAllowList.record(options, defaults: allowDefaults)
        XCTAssertEqual(notifications, 1, "record posts didChangeNotification when lineup changes")
        let allowList = try XCTUnwrap(LAAChatModelAllowList.current(allowDefaults))

        let info: (String) -> ModelInfo = { ModelInfo(id: $0, label: nil, reasoningCapable: true) }
        let providers = [
            ProviderInfo(name: "laa-agy", models: ["gemini-4-neon", "gemini-3-pro"].map(info)),
            ProviderInfo(name: "claude-subscription-directsdk-experimental", models: ["claude-opus-5-5[1m]", "claude-opus-4-8"].map(info)),
        ]
        let visibility = ModelVisibility()

        // Direct opened first, then All Staff: both see identical canonical filtered choices.
        let directChoices = LAAChatModelCatalog.choices(
            providers,
            visibility: visibility,
            runningModel: "gemini-4-neon",
            runningProvider: "laa-agy",
            allowed: allowList,
            profile: LAAGroup.monet
        )
        let allStaffChoices = LAAChatModelCatalog.choices(
            providers,
            visibility: visibility,
            runningModel: "gemini-4-neon",
            runningProvider: "laa-agy",
            allowed: allowList,
            profile: LAAGroup.monet
        )
        XCTAssertEqual(directChoices, allStaffChoices)
        XCTAssertEqual(directChoices.map(\.model), ["gemini-4-neon", "claude-opus-5-5[1m]"])

        // Reverse open order (All Staff first, then Direct) produces the exact same choices.
        let allStaffFirst = LAAChatModelCatalog.choices(
            providers,
            visibility: visibility,
            runningModel: "claude-opus-5-5[1m]",
            runningProvider: "claude-subscription-directsdk-experimental",
            allowed: allowList,
            profile: LAAGroup.monet
        )
        let directSecond = LAAChatModelCatalog.choices(
            providers,
            visibility: visibility,
            runningModel: "claude-opus-5-5[1m]",
            runningProvider: "claude-subscription-directsdk-experimental",
            allowed: allowList,
            profile: LAAGroup.monet
        )
        XCTAssertEqual(allStaffFirst, directSecond)
        XCTAssertEqual(allStaffFirst.map(\.model), ["gemini-4-neon", "claude-opus-5-5[1m]"])

        // 3. updateMemberRuntime touches only the active profile and preserves other staff.
        let groupsSuite = "test.monet.groups.\(UUID().uuidString)"
        let groupsDefaults = try XCTUnwrap(UserDefaults(suiteName: groupsSuite))
        defer { groupsDefaults.removePersistentDomain(forName: groupsSuite) }
        let store = LAAGroupsStore(defaults: groupsDefaults)
        let dashboardID = UUID()
        let initialListing = LAAGroupsListing(
            groups: [
                LAAGroup(id: LAAGroup.allStaffID, kind: .allStaff, name: "All Staff",
                         members: ["laa-monet", "laa-cto"], main: "laa-monet", context: "", sessionID: "s-all")
            ],
            direct: ["laa-monet": "s-direct"],
            runtime: [
                "laa-monet": LAAGroupMemberRuntime(provider: "laa-agy", model: "gemini-4-neon", effort: "high"),
                "laa-cto": LAAGroupMemberRuntime(provider: "claude", model: "claude-opus-5-5", effort: "medium")
            ]
        )
        store.adopt(initialListing, dashboardID: dashboardID)

        store.updateMemberRuntime(
            profile: "laa-monet",
            model: "claude-opus-5-5",
            provider: "claude-subscription-directsdk-experimental",
            effort: nil,
            dashboardID: dashboardID
        )
        store.updateMemberRuntime(
            profile: "laa-monet",
            model: nil,
            provider: nil,
            effort: "xhigh",
            dashboardID: dashboardID
        )

        XCTAssertEqual(store.listing?.runtime["laa-monet"], LAAGroupMemberRuntime(
            provider: "claude-subscription-directsdk-experimental",
            model: "claude-opus-5-5",
            effort: "xhigh"
        ))
        XCTAssertEqual(store.listing?.runtime["laa-cto"], LAAGroupMemberRuntime(
            provider: "claude",
            model: "claude-opus-5-5",
            effort: "medium"
        ), "updating Monet must never mutate another staff member's runtime")

        let monetCache = try XCTUnwrap(LAAChatRuntimeCache.last(dashboardID: dashboardID, profile: "laa-monet", defaults: groupsDefaults))
        XCTAssertEqual(monetCache.model, "claude-opus-5-5")
        XCTAssertEqual(monetCache.provider, "claude-subscription-directsdk-experimental")
        XCTAssertEqual(monetCache.effort, "xhigh")

        let ctoCache = try XCTUnwrap(LAAChatRuntimeCache.last(dashboardID: dashboardID, profile: "laa-cto", defaults: groupsDefaults))
        XCTAssertEqual(ctoCache.model, "claude-opus-5-5")
        XCTAssertEqual(ctoCache.provider, "claude")
        XCTAssertEqual(ctoCache.effort, "medium")
    }

    func testRegularChatOffersStandardColabQwen4WhileRestrictingUncensoredColabModels() throws {
        XCTAssertFalse(LAAChatModelCatalog.isUncensoredModelID("laa-colab-open-llm-qwen4-std"))
        XCTAssertTrue(LAAChatModelCatalog.isUncensoredModelID("laa-colab-open-llm-qwen4-huihui"))
        XCTAssertTrue(LAAChatModelCatalog.isUncensoredModelID("laa-colab-open-llm-qwen4-ja"))
        XCTAssertTrue(LAAChatModelCatalog.isUncensoredModelID("laa-colab-open-llm"))

        XCTAssertTrue(LAAChatModelCatalog.offered("laa-colab-open-llm-qwen4-std", uncensoredProfile: false))
        XCTAssertFalse(LAAChatModelCatalog.offered("laa-colab-open-llm-qwen4-huihui", uncensoredProfile: false))
        XCTAssertTrue(LAAChatModelCatalog.offered("laa-colab-open-llm-qwen4-huihui", uncensoredProfile: true))

        let info: (String) -> ModelInfo = { ModelInfo(id: $0, label: nil, reasoningCapable: true) }
        let providers = [
            ProviderInfo(
                name: "laa-pi",
                models: [
                    "laa-colab-open-llm-qwen4-std",
                    "laa-colab-open-llm-qwen4-huihui",
                    "laa-colab-open-llm-qwen4-ja",
                    "laa-colab-open-llm",
                ].map(info)
            ),
        ]
        let visibility = ModelVisibility()

        let regularChoices = LAAChatModelCatalog.choices(
            providers,
            visibility: visibility,
            runningModel: nil,
            runningProvider: nil,
            allowed: nil,
            profile: "laa-monet"
        )
        XCTAssertEqual(regularChoices.map(\.model), ["laa-colab-open-llm-qwen4-std"])
        XCTAssertNotEqual(regularChoices.first?.uncensored, true)
        XCTAssertEqual(regularChoices.first?.nonConfidential, true)

        let uncensoredChoices = LAAChatModelCatalog.choices(
            providers,
            visibility: visibility,
            runningModel: nil,
            runningProvider: nil,
            allowed: nil,
            profile: "laa-monet-uncensored"
        )
        XCTAssertEqual(
            uncensoredChoices.map(\.model),
            [
                "laa-colab-open-llm-qwen4-std",
                "laa-colab-open-llm-qwen4-huihui",
                "laa-colab-open-llm-qwen4-ja",
                "laa-colab-open-llm",
            ]
        )
        XCTAssertEqual(uncensoredChoices[1].uncensored, true)
    }
}
#endif
