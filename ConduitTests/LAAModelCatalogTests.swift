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
        uncensored: Bool? = nil,
        preset: Bool? = nil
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
            uncensored: uncensored,
            preset: preset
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
        XCTAssertTrue(LAAOnHoldPolicy.isHeldModel(provider: "pi-opencode-go", model: "deepseek-v4.1-flash"))
        XCTAssertTrue(LAAOnHoldPolicy.isHeldModel(provider: "opencode-go", model: "deepseek-v4.1-flash"))
        for provider in ["pi-deepinfra", "deepinfra", "custom:pi-opencode-free", "opencode-zen-free"] {
            XCTAssertTrue(LAAOnHoldPolicy.isHeldModel(explicitFlag: false, provider: provider, model: "deepseek-ai/DeepSeek-V4.1-Flash-1214"))
        }
        XCTAssertFalse(LAAOnHoldPolicy.isHeldModel(provider: "pi-opengateway", model: "deepseek/deepseek-v4.1-flash-santa"))
        XCTAssertFalse(LAAOnHoldPolicy.isHeldModel(provider: "pi-fireworks", model: "accounts/fireworks/models/deepseek-v4p1-flash-1214"))
        XCTAssertFalse(LAAOnHoldPolicy.isHeldModel(provider: "pi-fireworks", model: "accounts/fireworks/routers/deepseek-v4p1-flash-1214-ultrafast"))
        XCTAssertTrue(LAAOnHoldPolicy.isHeldModel(provider: "opencode-free", model: "deepseek-v4.1-flash-free"))
    }

    func testDeepInfraAndFireworksDS1214ParityInSessionAndChatSelection() {
        // Both DeepInfra and Fireworks DS1214 are metered manual routes and never auto-default parents.
        XCTAssertTrue(LAAHarness.metered(workProvider: "pi-deepinfra"))
        XCTAssertTrue(LAAHarness.metered(workProvider: "pi-fireworks"))

        let deepinfra = profile("pi-deepinfra-deepseek-flash-high", "pi-deepinfra",
                                "deepseek-ai/DeepSeek-V4.1-Flash-1214",
                                "DS1214 — DeepSeek V4.1 Flash 1214 (Direct ZDR)", "high", available: true)
        let fireworksStd = profile("pi-fireworks-deepseek-flash-high", "pi-fireworks",
                                   "accounts/fireworks/models/deepseek-v4p1-flash-1214",
                                   "DS1214 Standard — Fireworks Nexus (ZDR)", "high", available: true)
        let fireworksFast = profile("pi-fireworks-deepseek-flash-ultrafast-high", "pi-fireworks",
                                    "accounts/fireworks/routers/deepseek-v4p1-flash-1214-ultrafast",
                                    "DS1214 UltraFast — Fireworks Nexus (ZDR)", "high", available: true)
        for ds in [deepinfra, fireworksStd, fireworksFast] {
            XCTAssertTrue(LAAWorkModelSelection.metered(ds), "\(ds.provider) must be metered")
            XCTAssertFalse(LAAWorkModelSelection.isAllowedInitialDefault(ds), "\(ds.provider) must never be initial default")
        }

        // Chat catalog ZDR parity: neither DeepInfra nor Fireworks defaults to nonConfidential=true,
        // while OpenCode Go remains nonConfidential=true when Bridge metadata is absent.
        let providers = [
            ProviderInfo(name: "pi-deepinfra", models: [ModelInfo(id: "deepseek-ai/DeepSeek-V4.1-Flash-1214", label: nil, reasoningCapable: true)]),
            ProviderInfo(name: "pi-fireworks", models: [
                ModelInfo(id: "accounts/fireworks/models/deepseek-v4p1-flash-1214", label: nil, reasoningCapable: true),
                ModelInfo(id: "accounts/fireworks/routers/deepseek-v4p1-flash-1214-ultrafast", label: nil, reasoningCapable: true),
            ]),
            ProviderInfo(name: "opencode-go", models: [ModelInfo(id: "deepseek-v4.1-flash", label: nil, reasoningCapable: true)]),
        ]
        let choices = LAAChatModelCatalog.choices(
            providers,
            visibility: ModelVisibility(),
            runningModel: nil,
            runningProvider: nil,
            allowed: nil,
            profile: "laa-monet"
        )
        let byProvider = Dictionary(grouping: choices, by: \.provider)
        XCTAssertEqual(byProvider["pi-deepinfra"]?.map(\.nonConfidential), [false])
        XCTAssertEqual(byProvider["pi-fireworks"]?.map(\.nonConfidential), [false, false])
        XCTAssertEqual(byProvider["opencode-go"]?.map(\.nonConfidential), [true])
    }

    func testSessionCatalogRowsStayVisibleWithoutGrantingParentPermission() {
        let astra = profile("pi-gpt-6.3-astra-high", "pi", "gpt-6.3-astra", "Astra", "high")
        let disabled = [
            ("antigravity", "gemini-4-neon"), ("pi-google", "gemini-4-neon"), ("pi-google", "gemini-4-carbon"),
            ("pi-opengateway", "deepseek/deepseek-v4.1-flash-santa"), ("claude", "claude-opus-5-6"),
            ("pi-claude-api", "claude-opus-5-6"), ("devin-cloud", "devin-cloud")
        ].map { provider, model in
            profile(provider + model, provider, model, model, "high", available: false)
        }
        var options = LAAWorkSessionOptions(profiles: [astra], defaultProfile: astra.id, defaultMode: "bypass")
        options.pickerProfiles = [astra] + disabled
        let sheet = options.parentOptions()
        let models = LAAWorkModelSelection.models(sheet)
        XCTAssertEqual(models.count, disabled.count + 1)
        XCTAssertEqual(models.filter(\.available).map(\.provider), ["pi"])
        XCTAssertEqual(LAAWorkModelSelection.initialDefaultProfile(in: sheet, last: nil).profile, astra.id)
        XCTAssertEqual(options.parentOptions(projectDefault: true).profiles, [astra])
        XCTAssertEqual(options.switchingOptions.profiles, [astra])
    }

    func testNewParentOptionsRejectStaleBindingsAndKeepRunningSwitches() throws {
        let json = #"""
        {"profiles":[
          {"id":"preset-helium-ds1214","label":"Small","provider":"antigravity","model":"preset:helium-ds1214","effort":"high","fast":false,"preset":true,"presetParentProfile":"neon-high"},
          {"id":"preset-uncensored-abliterated","label":"Manual","provider":"pi-refuseless","model":"preset:uncensored-abliterated","effort":"high","fast":false,"preset":true,"presetParentProfile":"pi-deepseek-1214-abliterated-fast-high","manual":true,"nonConfidential":true,"uncensored":true},
          {"id":"opus-high","label":"Opus","provider":"claude","model":"claude-opus-5-6","effort":"high","fast":false}
        ],"defaultProfile":"opus-high","defaultMode":"bypass"}
        """#
        let options = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(json.utf8))
        XCTAssertEqual(options.parentOptions().profiles.map(\.id), ["preset-helium-ds1214", "preset-uncensored-abliterated"])
        XCTAssertEqual(options.parentOptions(projectDefault: true).profiles.map(\.id), ["preset-helium-ds1214"])
        XCTAssertEqual(options.switchingOptions.profiles.count, 3)
        var stale = options.profiles[0]
        stale.presetParentProfile = "helium-high"
        XCTAssertFalse(stale.eligibleWorkParent)
        XCTAssertFalse(LAAWorkModelSelection.isAllowedInitialDefault(options.profiles[1]))
    }

    func testNewSessionRejectsPromotedDirectHighRegardlessOfAvailability() {
        let key = "pi-deepinfra-deepseek-flash-high"
        for available in [true, false] {
            let direct = profile(key, "pi-deepinfra", "deepseek-ai/DeepSeek-V4.1-Flash-1214",
                                 "DS1214", "high", available: available, manual: true)
            let options = LAAWorkSessionOptions(profiles: [direct], defaultProfile: key, defaultMode: "bypass")
            let choice = LAAWorkModelSelection.initialDefaultProfile(in: options, last: nil)
            XCTAssertEqual(choice.profile, "")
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
        XCTAssertEqual(model.profiles.count, 1, "duplicate effort profile is collapsed and Max is never selectable")
        XCTAssertEqual(model.profiles.map(\.id), ["ds-fast-high-2"], "available duplicate replaces unavailable one")
        XCTAssertFalse(model.profiles.contains { $0.effort.lowercased() == "max" }, "Max profile must be excluded")
        XCTAssertEqual(model.profiles.first(where: { $0.effort.lowercased() == "high" })?.id, "ds-fast-high-2", "available duplicate replaces unavailable one")
        XCTAssertFalse(LAAWorkModelSelection.isAllowedInitialDefault(fastMax))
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

    func testWorkSessionProfileDecodesPresetFlagAndDefaultsNil() throws {
        let withPreset = Data(#"{"id":"preset-helium-ds1214","label":"Standard: Helium + DS1214 (H)","provider":"antigravity","model":"preset:helium-ds1214","effort":"high","fast":false,"preset":true}"#.utf8)
        let decoded = try JSONDecoder().decode(LAAWorkSessionOptions.Profile.self, from: withPreset)
        XCTAssertEqual(decoded.preset, true)
        XCTAssertEqual(decoded.model, "preset:helium-ds1214")
        let withoutPreset = Data(#"{"id":"neon-high","label":"Gemini 4 Neon","provider":"antigravity","model":"gemini-4-neon","effort":"high","fast":false}"#.utf8)
        let plain = try JSONDecoder().decode(LAAWorkSessionOptions.Profile.self, from: withoutPreset)
        XCTAssertNil(plain.preset)
    }

    func testWorkModelSelectionPreservesOrchestratorSwarmPresetLabelsVerbatim() throws {
        let legacyAntigravity = [
            "Standard: Helium + DS1214 (H)",
            "Design & Astra: Helium + Astra + DS1214",
            "Pro: Neon + DS1214 (H)",
            "Flagship: Neon + Astra + DS1214",
            "Apex: Carbon + Astra + DS1214",
        ]
        let newAntigravity = [
            "Standard: Helium + V4.1 Flash (H)",
            "Design & Astra: Helium + Astra + V4.1 Flash",
            "Pro: Neon + V4.1 Flash (H)",
            "Flagship: Neon + Astra + V4.1 Flash",
            "Apex: Carbon + Astra + V4.1 Flash",
        ]
        let legacyUncensored = [
            "Uncensored Pro: Abliterated + DS1214 & Astra",
            "Uncensored Pro Fast: Abliterated Fast + DS1214 & Astra",
            "Uncensored Light: Abliterated + DS1214",
            "Uncensored Light Fast: Abliterated Fast + DS1214",
        ]
        let newUncensored = [
            "Uncensored Pro: Abliterated + V4.1 Flash & Astra",
            "Uncensored Pro Fast: Abliterated Fast + V4.1 Flash & Astra",
            "Uncensored Light: Abliterated + V4.1 Flash",
            "Uncensored Light Fast: Abliterated Fast + V4.1 Flash",
        ]
        let groups: [(labels: [String], provider: String, prefix: String)] = [
            (legacyAntigravity, "antigravity", "helium-ds1214"),
            (newAntigravity, "antigravity", "helium-v41"),
            (legacyUncensored, "pi-refuseless", "uncensored-ds1214"),
            (newUncensored, "pi-refuseless", "uncensored-v41"),
        ]
        for group in groups {
            let profiles = group.labels.enumerated().map { index, label in
                profile("\(group.prefix)-\(index)", group.provider, "preset:\(group.prefix)-\(index)", label, "high", preset: true)
            }
            let opts = LAAWorkSessionOptions(profiles: profiles, defaultProfile: nil, defaultMode: "bypass")
            let listed = LAAWorkModelSelection.models(opts)
            XCTAssertEqual(listed.map(\.label), group.labels, "preset labels must stay verbatim and never collapse")
            XCTAssertEqual(Set(listed.map(\.label)).count, group.labels.count)
            XCTAssertEqual(listed.map(\.model), profiles.map(\.model))
        }
    }

    func testDisplayModelPreservesMultiModelPresetLabelsAndNormalizesSingleModels() {
        let labels = [
            "Standard: Helium + DS1214 (H)",
            "Design & Astra: Helium + Astra + DS1214",
            "Pro: Neon + DS1214 (H)",
            "Flagship: Neon + Astra + DS1214",
            "Apex: Carbon + Astra + DS1214",
            "Uncensored Pro: Abliterated + DS1214 & Astra",
            "Uncensored Pro Fast: Abliterated Fast + DS1214 & Astra",
            "Uncensored Light: Abliterated + DS1214",
            "Uncensored Light Fast: Abliterated Fast + DS1214",
            "Standard: Helium + V4.1 Flash (H)",
            "Uncensored Pro: Abliterated + V4.1 Flash & Astra",
        ]
        for label in labels {
            XCTAssertEqual(LAAWorkSessionStyle.displayModel(label), label)
            XCTAssertTrue(LAAWorkSessionStyle.isPresetWireOrLabel(label))
        }
        XCTAssertEqual(LAAWorkSessionStyle.displayModel("preset:helium-ds1214"), "preset:helium-ds1214")
        XCTAssertTrue(LAAWorkSessionStyle.isPresetWireOrLabel("preset:helium-ds1214"))
        XCTAssertEqual(LAAWorkSessionStyle.displayModel("DS1214 — DeepSeek V4.1 Flash 1214 (DeepInfra Direct ZDR)"), "DeepSeek V4.1 Flash")
        XCTAssertEqual(LAAWorkSessionStyle.displayModel("DS1214 Abliterated Fast — DeepSeek V4.1 Flash Abliterated Fast"), "DeepSeek V4.1 Flash Abliterated Fast")
        XCTAssertEqual(LAAWorkSessionStyle.displayModel("[\"opencode-go\",\"deepseek-v4.1-flash\"]"), "DeepSeek V4.1 Flash")
        XCTAssertFalse(LAAWorkSessionStyle.isPresetWireOrLabel("DS1214 — DeepSeek V4.1 Flash 1214 (DeepInfra Direct ZDR)"))
        XCTAssertFalse(LAAWorkSessionStyle.isPresetWireOrLabel("[\"opencode-go\",\"deepseek-v4.1-flash\"]"))
        XCTAssertFalse(LAAWorkSessionStyle.isPresetWireOrLabel("laa-foo: a+b"))
        XCTAssertFalse(LAAWorkSessionStyle.isPresetWireOrLabel("/path: a+b"))
        XCTAssertFalse(LAAWorkSessionStyle.isPresetWireOrLabel("foo: [a+b]"))
    }

    func testWorkSessionStylePreservesPresetLabelsAcrossProfileNameAppliedAndChoices() throws {
        let presetLabel = "Standard: Helium + DS1214 (H)"
        let preset = profile("preset-helium-ds1214", "antigravity", "preset:helium-ds1214", presetLabel, "high", preset: true)
        let legacyBridgePreset = profile("preset-helium-ds1214", "antigravity", "preset:helium-ds1214", presetLabel, "high")
        let neon = profile("neon-high", "antigravity", "gemini-4-neon", "Gemini 4 Neon", "high")
        let options = LAAWorkSessionOptions(profiles: [preset, neon], defaultProfile: nil, defaultMode: "bypass")
        let legacyOptions = LAAWorkSessionOptions(profiles: [legacyBridgePreset, neon], defaultProfile: nil, defaultMode: "bypass")

        XCTAssertEqual(LAAWorkSessionStyle.profileLabel(preset), "\(presetLabel) High")
        XCTAssertEqual(LAAWorkSessionStyle.profileLabel(preset, fast: true), "\(presetLabel) High · Fast")
        XCTAssertEqual(LAAWorkSessionStyle.profileLabel(legacyBridgePreset), "\(presetLabel) High")
        XCTAssertEqual(LAAWorkSessionStyle.modelName("preset:helium-ds1214", provider: "antigravity", options: options), presetLabel)
        XCTAssertEqual(LAAWorkSessionStyle.modelName("preset:helium-ds1214", provider: "antigravity", options: legacyOptions), presetLabel)

        let sessionData = Data(#"{"id":"s","name":"n","requestId":"s","workspaceId":"w","profile":"preset-helium-ds1214","observed":{"provider":"antigravity","model":"preset:helium-ds1214","effort":"high"},"phase":"running","createdAt":"2026-11-06T00:00:00Z","updatedAt":"2026-11-06T00:00:00Z","events":{"lastSeq":1,"oldestSeq":1,"cursor":"c"}}"#.utf8)
        let session = try JSONDecoder().decode(LAAWorkSession.self, from: sessionData)
        XCTAssertEqual(LAAWorkSessionStyle.appliedModel(session, options: options), "\(presetLabel) · High")
        XCTAssertEqual(LAAWorkSessionStyle.appliedModel(session, options: legacyOptions), "\(presetLabel) · High")
        XCTAssertEqual(LAAWorkSessionStyle.modelChoices(session, options: options).map(\.label), [presetLabel, "Gemini 4 Neon"])
        XCTAssertEqual(LAAWorkSessionStyle.modelChoices(session, options: legacyOptions).map(\.label), [presetLabel, "Gemini 4 Neon"])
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

    func testDevinCloudAndOpenGatewayDS1214StayVisibleWhileRetiredRoutesRemainHidden() throws {
        // 2026-12-24: Devin Cloud ("GPT-6.3 Astra (Devin)") is the active manual
        // non-confidential parent route (prepaid ZDR budget). The legacy
        // retired Devin routes stay hidden.
        let devinCloudHarness = LAAHarness.work("devin-cloud")
        XCTAssertEqual(devinCloudHarness?.kind, .devin, "Devin Cloud keeps the Devin harness mark")
        XCTAssertFalse(LAAModelFilter.isHiddenByPolicy(
            model: "devin-cloud", provider: "devin-cloud", harness: devinCloudHarness
        ))
        XCTAssertFalse(LAAModelFilter.isHiddenByPolicy(model: "devin-cloud", provider: "devin-cloud"))
        XCTAssertFalse(LAAModelFilter.isHiddenByPolicy("devin-cloud"))
        XCTAssertFalse(LAAOnHoldPolicy.isHeldModel(provider: "devin-cloud", model: "devin-cloud"))

        // Legacy retired Devin stays hidden.
        for legacy in ["devin", "laa-devin", "devin-pro", "swe-2", "swe-2.1"] {
            XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: legacy, provider: "devin"), "\(legacy) must stay hidden")
            XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: legacy, provider: "laa-devin"), "\(legacy) must stay hidden")
        }
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: "swe-2.1", provider: "devin-cloud"), "retired SWE stays hidden even on devin-cloud")
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: "devin-cloud", provider: "devin"), "legacy devin provider stays hidden")
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: "devin-cloud", provider: "laa-devin"))

        // pi-opengateway DS1214 Santa / Eco are active manual routes.
        let openGatewayHarness = LAAHarness.work("pi-opengateway")
        XCTAssertEqual(openGatewayHarness?.kind, .pi)
        for wire in ["deepseek/deepseek-v4.1-flash-santa", "deepseek/deepseek-v4.1-flash-eco"] {
            XCTAssertFalse(LAAModelFilter.isHiddenByPolicy(model: wire, provider: "pi-opengateway", harness: openGatewayHarness), "\(wire) must stay visible")
            XCTAssertFalse(LAAModelFilter.isHiddenByPolicy(model: wire, provider: "pi-opengateway"))
            XCTAssertFalse(LAAModelFilter.isHiddenByPolicy(model: wire, provider: "laa-pi"))
            XCTAssertFalse(LAAOnHoldPolicy.isHeldModel(provider: "pi-opengateway", model: wire), "\(wire) must not be held")
        }

        // Retired / held routes keep their existing policy.
        for (model, provider) in [
            ("muse-ember-1.1-free", "pi-opencode-free"),
            ("qwen3.5:4b", "pi-local"),
            ("qwen3.5:4b", "ollama"),
            ("kimi-k3.1-pro", "pi"),
            ("laa-colab-open-llm-qwen4", "pi-colab-llm"),
            ("deepseek-v4.1-flash-abliterated", "dsh-refuseless"),
            ("gpt-6.2-astra", "pi-openai-api"),
            ("gemini-4-hydrogen", "pi"),
        ] {
            XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: model, provider: provider), "\(provider)/\(model) must stay hidden")
        }
        // Historical IDs remain readable, but the picker skips cancelled choices.
        XCTAssertFalse(LAAModelFilter.isHiddenByPolicy(model: "deepseek-v4.1-flash", provider: "pi-opencode-go"))
        XCTAssertTrue(LAAOnHoldPolicy.isHeldModel(provider: "pi-opencode-go", model: "deepseek-v4.1-flash"))
        XCTAssertFalse(LAAModelFilter.isHiddenByPolicy(model: "deepseek-ai/DeepSeek-V4.1-Flash-1214", provider: "pi-deepinfra"))
        XCTAssertFalse(LAAModelFilter.isHiddenByPolicy(model: "accounts/fireworks/models/deepseek-v4p1-flash-1214", provider: "pi-fireworks"))
        XCTAssertTrue(LAAOnHoldPolicy.isHeldModel(provider: "pi-deepinfra", model: "deepseek-ai/DeepSeek-V4.1-Flash-1214"))
        XCTAssertFalse(LAAOnHoldPolicy.isHeldModel(provider: "pi-fireworks", model: "accounts/fireworks/models/deepseek-v4p1-flash-1214"))

        // Work picker: devin-cloud-high and pi-opengateway Santa/Eco are listed, selectable, and never auto-default.
        let devinCloud = profile("devin-cloud-high", "devin-cloud", "devin-cloud",
                                 "GPT-6.3 Astra (Devin)", "high", available: true, manual: true,
                                 nonConfidential: true)
        let santa = profile("pi-opengateway-deepseek-flash-santa-high", "pi-opengateway",
                            "deepseek/deepseek-v4.1-flash-santa",
                            "DS1214 Santa — OpenGateway (Sionic AI ZDR)", "high",
                            available: true, manual: true, nonConfidential: true)
        let eco = profile("pi-opengateway-deepseek-flash-eco-high", "pi-opengateway",
                          "deepseek/deepseek-v4.1-flash-eco",
                          "DS1214 Eco — OpenGateway (Sionic AI ZDR)", "high",
                          available: true, manual: true, nonConfidential: true)
        let opts = LAAWorkSessionOptions(profiles: [devinCloud, santa, eco], defaultProfile: nil, defaultMode: "bypass")
        let listed = LAAWorkModelSelection.models(opts)
        XCTAssertEqual(Set(listed.map(\.model)), ["devin-cloud", "deepseek/deepseek-v4.1-flash-santa", "deepseek/deepseek-v4.1-flash-eco"])
        for model in listed {
            XCTAssertTrue(model.available, "\(model.model) must be selectable")
            XCTAssertFalse(model.onHold, "\(model.model) must not be held")
            XCTAssertTrue(model.nonConfidential, "\(model.model) must be non-confidential")
            XCTAssertTrue(model.manual, "\(model.model) must be manual-only")
            XCTAssertFalse(LAAWorkModelSelection.isAllowedInitialDefault(model.profiles[0]), "\(model.model) must never auto-default")
        }
        // Saved launch choice restores the selection.
        for p in [devinCloud, santa, eco] {
            let saved = LAAWorkLaunchChoices.Model(p, fast: false, harness: p.provider)
            XCTAssertTrue(saved.matches(p), "\(p.id) must restore as a saved choice")
        }
        // Picker snapshot places devin-cloud under the Devin Cloud harness and pi-opengateway under Pi.
        let groups = LAAWorkModelSelection.harnesses(listed)
        let snapshot = LAAWorkModelSelection.pickerSnapshot(
            groups: groups, current: nil, chosen: nil, identifier: "test.devincloud"
        ) { _, _ in }
        let items = snapshot.categories.flatMap(\.items)
        XCTAssertTrue(items.contains { $0.model == "devin-cloud" && $0.harness.kind == .devin })
        XCTAssertTrue(items.contains { $0.model == "deepseek/deepseek-v4.1-flash-santa" && $0.harness.kind == .pi })
        XCTAssertTrue(items.contains { $0.model == "deepseek/deepseek-v4.1-flash-eco" && $0.harness.kind == .pi })
        XCTAssertTrue(items.allSatisfy { !$0.isDisabled }, "all three active routes must be selectable")
    }
}
#endif
