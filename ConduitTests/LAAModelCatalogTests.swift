#if LAA_BUILD
import XCTest
@testable import Conduit

/// Verifies canonical model-catalog identity, policy filtering, effort dedupe,
/// disabled-reason propagation, and staff-settings reconciliation helpers.
final class LAAModelCatalogTests: XCTestCase {
    private func profile(
        _ id: String,
        _ provider: String,
        _ model: String,
        _ label: String,
        _ effort: String,
        fast: Bool = false,
        available: Bool? = nil,
        manual: Bool? = nil,
        nonConfidential: Bool? = nil,
        uncensored: Bool? = nil
    ) -> LAAWorkSessionOptions.Profile {
        .init(
            id: id,
            label: label,
            provider: provider,
            model: model,
            effort: effort,
            fast: fast,
            available: available,
            manual: manual,
            nonConfidential: nonConfidential,
            uncensored: uncensored
        )
    }

    func testPolicyFilterHidesRetiredLocalLLMsAndEmberFreeButKeepsEmberGoAndRefuseless() {
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: "muse-ember-1.1-free", provider: "laa-pi"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: "muse-ember-1.1", provider: "pi-opencode-free"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: "llama3", provider: "ollama"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: "qwen3:8b", provider: "ollama-local"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: "qwen", provider: "lmstudio"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: "ollama:qwen3", provider: "laa-pi"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: "lmstudio:llama", provider: "laa-pi"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: "qwen3-4b", provider: "laa-pi"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: "qwen3:4b", provider: "laa-pi"))

        XCTAssertFalse(LAAModelFilter.isHiddenByPolicy(model: "muse-ember-1.1", provider: "pi-opencode-go"))
        XCTAssertFalse(LAAModelFilter.isHiddenByPolicy(model: "deepseek-v4.1-flash-fast", provider: "pi-opencode-go"))
        XCTAssertFalse(LAAModelFilter.isHiddenByPolicy(model: "deepseek-v4.1-flash-abliterated", provider: "pi-refuseless"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: "deepseek-v4.1-flash-abliterated", provider: "dsh-refuseless"))
    }

    func testReadableNameAndOnHoldPolicyForEmberAndDS1214Variants() {
        XCTAssertEqual(LAAModelCapsule.readableName("muse-ember-1.1"), "Ember 1.1")
        XCTAssertEqual(LAAModelCapsule.readableName("deepseek-ai/DeepSeek-V4.1-Flash-1214"), "DeepSeek V4.1 Flash")
        XCTAssertFalse(LAAModelCapsule.readableName("deepseek-ai/DeepSeek-V4.1-Flash-1214")?.contains("DeepInfra") ?? true)
        XCTAssertEqual(LAAWorkSessionStyle.displayModel("DS1214 — DeepSeek V4.1 Flash 1214 (DeepInfra Direct ZDR)"), "DeepSeek V4.1 Flash")
        XCTAssertEqual(LAAWorkSessionStyle.displayModel("DS1214 — DeepSeek V4.1 Flash 1214 (Direct ZDR)"), "DeepSeek V4.1 Flash")
        XCTAssertFalse(LAAWorkSessionStyle.displayModel("DS1214 — DeepSeek V4.1 Flash 1214 (Direct ZDR)").contains("DeepInfra"))
        XCTAssertTrue(LAAOnHoldPolicy.isHeldModel(provider: "laa-pi", model: "muse-ember-1.1"))
        XCTAssertTrue(LAAOnHoldPolicy.isHeldModel(provider: "laa-pi", model: "deepseek-v4.1-flash-fast"))
        XCTAssertFalse(LAAOnHoldPolicy.isHeldModel(provider: "pi-deepinfra", model: "deepseek-ai/DeepSeek-V4.1-Flash-1214"))
        XCTAssertFalse(LAAOnHoldPolicy.isHeldModel(provider: "opencode-free", model: "deepseek-v4.1-flash-free"))
    }

    func testNewSessionUsesPromotedDirectHighOnlyWhenAvailable() {
        let key = "pi-deepinfra-deepseek-flash-high"
        for available in [true, false] {
            let direct = profile(key, "pi-deepinfra", "deepseek-ai/DeepSeek-V4.1-Flash-1214",
                                 "DS1214", "high", available: available, manual: true)
            let options = LAAWorkSessionOptions(profiles: [direct], defaultProfile: key, defaultMode: "bypass")
            let choice = LAAWorkModelSelection.initialDefaultProfile(in: options, last: nil)
            XCTAssertEqual(choice.profile, available ? key : "")
            XCTAssertFalse(choice.fast)
        }
    }

    func testWorkModelSelectionPreservesFastLabelDedupesEffortsAndBlocksForbiddenDefaults() throws {
        let fastUnavail = profile("ds-fast-high-1", "pi-opencode-go", "deepseek-v4.1-flash-fast",
                                  "DS1214 Fast — DeepSeek V4.1 Flash 1214 Fast", "high", available: false, manual: true, nonConfidential: true)
        let fastAvail = profile("ds-fast-high-2", "pi-opencode-go", "deepseek-v4.1-flash-fast",
                                "DS1214 Fast — DeepSeek V4.1 Flash 1214 Fast", "HIGH", available: true, manual: true, nonConfidential: true)
        let fastMax = profile("ds-fast-max", "pi-opencode-go", "deepseek-v4.1-flash-fast",
                              "DS1214 Fast — DeepSeek V4.1 Flash 1214 Fast", "max", manual: true, nonConfidential: true)
        let retired = profile("ember-free", "pi-opencode-free", "muse-ember-1.1-free", "Ember Free", "high", manual: true)
        let opts = LAAWorkSessionOptions(profiles: [fastUnavail, fastAvail, fastMax, retired], defaultProfile: nil, defaultMode: "bypass")

        let listed = LAAWorkModelSelection.models(opts)
        XCTAssertEqual(listed.count, 1)
        let model = try XCTUnwrap(listed.first)
        XCTAssertEqual(model.profiles.count, 2, "duplicate effort profile must be collapsed")
        XCTAssertEqual(model.profiles.map(\.id), ["ds-fast-max", "ds-fast-high-2"], "efforts sort high-to-low and available duplicate replaces unavailable one")
        XCTAssertEqual(model.profiles.first(where: { $0.effort.lowercased() == "high" })?.id, "ds-fast-high-2", "available duplicate replaces unavailable one")
        XCTAssertTrue(model.label.lowercased().contains("fast"), "Fast suffix must be preserved: \(model.label)")

        let uncensored = profile("unc", "antigravity", "custom-unc", "Unc", "high", uncensored: true)
        let ollama = profile("oll", "ollama", "qwen", "Qwen", "high")
        let ocFree = profile("ocf", "opencode-free", "opencode/deepseek-v4.1-flash-free", "DS Free", "high")
        XCTAssertFalse(LAAWorkModelSelection.isAllowedInitialDefault(uncensored))
        XCTAssertFalse(LAAWorkModelSelection.isAllowedInitialDefault(ollama))
        XCTAssertFalse(LAAWorkModelSelection.isAllowedInitialDefault(ocFree))
        XCTAssertFalse(LAAWorkModelSelection.isAllowedInitialDefault(retired))

        let savedRetired = LAAWorkLaunchChoices.Model(retired, fast: false, harness: nil)
        XCTAssertFalse(savedRetired.matches(retired))
    }

    func testSwitchDisabledReasonsCoverCapabilitiesPersistentChildAndConfidential() throws {
        let astra = profile("pi-astra", "pi", "gpt-6.3-astra", "GPT 6.3 Astra", "high")
        let ref = profile("pi-ref", "pi-refuseless", "deepseek-v4.1-flash-abliterated", "DS1214 Abliterated", "high", manual: true, nonConfidential: true, uncensored: true)
        let ember = profile("pi-ember", "pi-opencode-go", "muse-ember-1.1", "Ember 1.1", "high", manual: true, nonConfidential: true)
        let dsStd = profile("pi-ds", "pi-opencode-go", "deepseek-v4.1-flash", "DS1214", "high", manual: true, nonConfidential: true)
        let opts = LAAWorkSessionOptions(profiles: [astra, ref, ember, dsStd], defaultProfile: nil, defaultMode: "bypass")
        let byID = Dictionary(uniqueKeysWithValues: LAAWorkModelSelection.models(opts).map { ($0.model, $0) })

        let astraModel = try XCTUnwrap(byID["gpt-6.3-astra"])
        let refModel = try XCTUnwrap(byID["deepseek-v4.1-flash-abliterated"])
        let emberModel = try XCTUnwrap(byID["muse-ember-1.1"])
        let dsStdModel = try XCTUnwrap(byID["deepseek-v4.1-flash"])

        XCTAssertNotNil(LAAWorkSessionControls.switchDisabledReason(
            for: astraModel, observedProvider: "antigravity",
            canChangeModel: true, canSwitchProvider: false,
            persistent: false, isChild: false, confidential: false
        ))
        XCTAssertNotNil(LAAWorkSessionControls.switchDisabledReason(
            for: astraModel, observedProvider: "pi",
            canChangeModel: false, canSwitchProvider: true,
            persistent: false, isChild: false, confidential: false
        ))
        XCTAssertNotNil(LAAWorkSessionControls.switchDisabledReason(
            for: astraModel, observedProvider: "pi",
            canChangeModel: true, canSwitchProvider: true,
            persistent: true, isChild: false, confidential: false
        ))
        XCTAssertNotNil(LAAWorkSessionControls.switchDisabledReason(
            for: refModel, observedProvider: "antigravity",
            canChangeModel: true, canSwitchProvider: true,
            persistent: false, isChild: true, confidential: false
        ))
        XCTAssertNotNil(LAAWorkSessionControls.switchDisabledReason(
            for: emberModel, observedProvider: "antigravity",
            canChangeModel: true, canSwitchProvider: true,
            persistent: false, isChild: false, confidential: true
        ))
        XCTAssertNotNil(LAAWorkSessionControls.switchDisabledReason(
            for: dsStdModel, observedProvider: "antigravity",
            canChangeModel: true, canSwitchProvider: true,
            persistent: false, isChild: false, confidential: false
        ))
        XCTAssertNil(LAAWorkSessionControls.switchDisabledReason(
            for: refModel, observedProvider: "antigravity",
            canChangeModel: true, canSwitchProvider: true,
            persistent: false, isChild: false, confidential: false
        ))
    }

    func testChatAllowListFiltersStaleCacheDedupesEffortsAndCollapsesEffortVariants() throws {
        let stale = LAAChatModelAllowList(
            keys: ["muse-ember-1-1-free", "gemini-4-neon"],
            efforts: ["gemini-4-neon": ["high", "LOW", "high", "medium"]],
            providerModels: ["laa-pi": ["muse-ember-1-1-free", "gemini-4-neon"]],
            strictProviders: true
        )
        XCTAssertFalse(stale.allows("muse-ember-1.1-free", provider: "laa-pi"))
        XCTAssertFalse(stale.allows("qwen3:8b", provider: "ollama"))
        XCTAssertTrue(stale.allows("gemini-4-neon", provider: "laa-pi"))
        XCTAssertEqual(stale.efforts(for: "gemini-4-neon", provider: "laa-pi"), ["low", "medium", "high"])

        let providers = [
            ProviderInfo(name: "laa-agy", models: [
                ModelInfo(id: "gemini-4-neon-high", label: nil, reasoningCapable: true),
                ModelInfo(id: "gemini-4-neon", label: nil, reasoningCapable: true),
                ModelInfo(id: "deepseek-v4.1-flash", label: nil, reasoningCapable: true),
                ModelInfo(id: "deepseek-v4.1-flash-fast", label: nil, reasoningCapable: true),
            ]),
        ]
        let choices = LAAChatModelCatalog.choices(providers, visibility: ModelVisibility(), runningModel: nil, runningProvider: nil)
        XCTAssertEqual(choices.map(\.model), ["gemini-4-neon", "deepseek-v4.1-flash", "deepseek-v4.1-flash-fast"])

        let opts = LAAWorkSessionOptions(
            profiles: [],
            defaultProfile: nil,
            defaultMode: nil,
            chat: .init(models: [
                .init(chatModel: "muse-ember-1.1-free", chatProvider: "laa-pi", provider: "pi-opencode-free"),
                .init(chatModel: "muse-ember-1.1", chatProvider: "laa-pi", provider: "pi-opencode-go", label: "Ember 1.1", efforts: ["high", "xhigh"]),
            ])
        )
        let fresh = try XCTUnwrap(LAAChatModelAllowList(options: opts))
        XCTAssertEqual(fresh.chatEntries?.count, 1)
        XCTAssertEqual(fresh.chatEntries?.first?.chatModel, "muse-ember-1.1")
    }

    func testWorkSessionDecodesConfidentialFieldResiliently() throws {
        let json = #"{"id":"ses_0123456789abcdef","confidential":true}"#.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(LAAWorkSession.self, from: json)
        XCTAssertEqual(decoded.confidential, true)
    }

    func testStaffModelSettingFiltersDedupesAndReportsExcludedFromCommon() throws {
        let raw: [String: Any] = [
            "staff_settings": [
                [
                    "profile": "laa-monet", "revision": "1", "provider": "laa-pi", "model": "gemini-4-neon", "effort": "high", "fast": false,
                    "choices": [
                        ["provider": "laa-pi", "model": "gemini-4-neon", "efforts": ["high", "HIGH", "low"], "supports_fast": false],
                        ["provider": "laa-pi", "model": "muse-ember-1.1-free", "efforts": ["high"], "supports_fast": false],
                        ["provider": "laa-pi", "model": "gpt-6.3-astra", "efforts": ["high"], "supports_fast": true],
                    ],
                ],
                [
                    "profile": "laa-cto", "revision": "1", "provider": "laa-pi", "model": "gemini-4-neon", "effort": "high", "fast": false,
                    "choices": [
                        ["provider": "laa-pi", "model": "gemini-4-neon", "efforts": ["low", "high"], "supports_fast": false],
                    ],
                ],
            ],
        ]
        let decoded = try LAAStaffModelSetting.decode(raw)
        XCTAssertEqual(decoded[0].choices[0].efforts, ["high", "low"])
        let filtered = decoded.map { row in
            row.filteringChoices { !LAAModelFilter.isHiddenByPolicy(model: $0.model, provider: $0.provider) }
        }
        XCTAssertFalse(filtered[0].choices.contains { $0.model == "muse-ember-1.1-free" })
        let excluded = LAAStaffModelSetting.excludedFromCommon(filtered)
        XCTAssertEqual(excluded.map(\.model), ["gpt-6.3-astra"])
        XCTAssertTrue(excluded[0].reason.contains("1名"))
    }

    func testUnifiedModelPickerHeadingsFamilySortingApiNamingAndChatParity() throws {
        // 1) Explicit Pi API prefixes stay distinct in allow-list keys and display `(API)` cleanly.
        XCTAssertEqual(LAAChatModelAllowList.key("gpt-6.3-astra"), "gpt-6-3-astra")
        XCTAssertEqual(LAAChatModelAllowList.key("pi-openai-api/gpt-6.3-astra"), "pi-openai-api/gpt-6-3-astra")
        XCTAssertEqual(LAAChatModelAllowList.key("gemini-4-neon"), "gemini-4-neon")
        XCTAssertEqual(LAAChatModelAllowList.key("pi-gemini-api/gemini-4-neon"), "pi-gemini-api/gemini-4-neon")
        XCTAssertEqual(LAAChatModelAllowList.key("pi-gemini-api/gemini-helium"), "pi-gemini-api/gemini-helium")
        XCTAssertEqual(LAAModelCapsule.readableName("gemini-helium"), "Gemini 4 Helium")
        XCTAssertEqual(LAAModelCapsule.readableName("pi-openai-api/gpt-6.3-astra"), "GPT 6.3 Astra (API)")
        XCTAssertEqual(LAAModelCapsule.readableName("pi-gemini-api/gemini-4-neon"), "Gemini 4 Neon (API)")
        XCTAssertEqual(LAAModelCapsule.readableName("pi-gemini-api/gemini-helium"), "Gemini 4 Helium (API)")
        XCTAssertEqual(LAAModelCapsule.displayName(model: "gpt-6.3-astra", provider: "pi-openai-api"), "GPT 6.3 Astra (API)")
        XCTAssertEqual(LAAModelCapsule.displayName(model: "gemini-helium", provider: "pi-gemini-api"), "Gemini 4 Helium (API)")

        // 2) Category headings use `Antigravity` and `Pi`, and Pi sorts cleanly by model family (GPT -> Gemini -> DeepSeek).
        let shuffledChatChoices: [LAAChatModelCatalog.Choice] = [
            .init(model: "deepseek-ai/DeepSeek-V4.1-Flash-1214", provider: "laa-pi", providerName: "Pi", label: "DeepSeek V4.1 Flash", reasoning: true, current: false),
            .init(model: "pi-gemini-api/gemini-helium", provider: "laa-pi", providerName: "Pi", label: "Gemini 4 Helium (API)", reasoning: true, current: false, metered: true),
            .init(model: "pi-openai-api/gpt-6.3-astra", provider: "laa-pi", providerName: "Pi", label: "GPT 6.3 Astra (API)", reasoning: true, current: false, metered: true),
            .init(model: "claude-opus-5-5", provider: "laa-agy", providerName: "Antigravity", label: "Opus 5.5", reasoning: true, current: false),
            .init(model: "pi-gemini-api/gemini-4-neon", provider: "laa-pi", providerName: "Pi", label: "Gemini 4 Neon (API)", reasoning: true, current: false, metered: true),
            .init(model: "gemini-helium", provider: "laa-agy", providerName: "Antigravity", label: "Gemini 4 Helium", reasoning: true, current: true),
            .init(model: "gpt-6.3-astra", provider: "laa-pi", providerName: "Pi", label: "GPT 6.3 Astra", reasoning: true, current: false),
            .init(model: "gemini-4-neon", provider: "laa-pi", providerName: "Pi", label: "Gemini 4 Neon", reasoning: true, current: false),
            .init(model: "gemini-4-neon", provider: "laa-agy", providerName: "Antigravity", label: "Gemini 4 Neon", reasoning: true, current: false),
            .init(model: "gemini-4-carbon", provider: "laa-agy", providerName: "Antigravity", label: "Gemini 4 Carbon", reasoning: true, current: false),
        ]
        let snap = LAAChatModelCatalog.pickerSnapshot(
            choices: shuffledChatChoices,
            runningHarness: .hermes,
            currentChoiceID: "laa-agy\u{1F}gemini-helium",
            identifier: "test.unified"
        ) { _ in }
        XCTAssertEqual(snap.categories.map(\.title), ["Antigravity", "Pi"])
        XCTAssertEqual(snap.categories[0].items.map(\.model), [
            "gemini-4-neon", "gemini-4-carbon", "gemini-helium", "claude-opus-5-5",
        ])
        XCTAssertEqual(snap.categories[1].items.map(\.model), [
            "gpt-6.3-astra",
            "pi-openai-api/gpt-6.3-astra",
            "gemini-4-neon",
            "pi-gemini-api/gemini-4-neon",
            "pi-gemini-api/gemini-helium",
            "deepseek-ai/DeepSeek-V4.1-Flash-1214",
        ])
        XCTAssertTrue(snap.categories.flatMap(\.items).allSatisfy { $0.subtitle == nil && $0.harness.kind == .hermes })
    }
}
#endif
