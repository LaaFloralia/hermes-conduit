#if LAA_BUILD
import XCTest
@testable import Conduit

/// The harness selector (owner, 2026-11-26): Work's harnesses come from the
/// Bridge's session options, Chat's from the providers Hermes lists; each
/// lists only the models it runs, and what is saved and sent stays the
/// profile id or Hermes' model and provider.
final class LAAHarnessSelectionTests: XCTestCase {
    /// The live options' shape (bridge/src/sessions/options.mjs with the
    /// engine's provider states): codex's new sessions move to Pi, and Fast
    /// keeps them on Codex.
    private func options() throws -> LAAWorkSessionOptions {
        try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(#"""
        {"profiles":[
          {"id":"opus-high","label":"Opus 5.5","provider":"claude","model":"claude-opus-5-5","effort":"high","fast":true,"harness":"claude"},
          {"id":"opus-xhigh","label":"Opus 5.5","provider":"claude","model":"claude-opus-5-5","effort":"xhigh","fast":true,"harness":"claude"},
          {"id":"mythos-high","label":"Mythos 5.2","provider":"claude","model":"claude-mythos-5-2","effort":"high","fast":false,"harness":"claude"},
          {"id":"sol-high","label":"GPT-6.2 Sol","provider":"codex","model":"gpt-6.2-sol","effort":"high","fast":true,"harness":"pi","fastHarness":"codex"},
          {"id":"sol-xhigh","label":"GPT-6.2 Sol","provider":"codex","model":"gpt-6.2-sol","effort":"xhigh","fast":true,"harness":"pi","fastHarness":"codex"},
          {"id":"terra-high","label":"GPT-6.1 Terra","provider":"codex","model":"gpt-6.1-terra","effort":"high","fast":true,"harness":"pi","fastHarness":"codex"},
          {"id":"dsh-high","label":"DeepSeek V4.1 Flash","provider":"dsh","model":"[\"opencode-go\",\"deepseek-v4.1-flash\"]","effort":"high","fast":false,"harness":"dsh"},
          {"id":"neon-high","label":"Gemini 4 Neon","provider":"antigravity","model":"gemini-4-neon","effort":"high","fast":false,"harness":"antigravity"},
          {"id":"opus-api-high","label":"Opus 5.5（API）","provider":"hermes-claude-api","model":"anthropic:claude-opus-5-5","effort":"high","fast":false}
        ],"defaultProfile":"opus-high","defaultMode":"bypass"}
        """#.utf8))
    }

    func testWorkHarnessesComeFromTheOptionsWithOnlyTheirOwnModels() throws {
        let options = try options()
        let groups = LAAWorkModelSelection.harnesses(LAAWorkModelSelection.models(options))
        XCTAssertEqual(groups.map(\.harness.name), ["Claude Code", "Pi", "DeepSeek", "Antigravity", "Hermes", "Codex"])
        XCTAssertEqual(groups.map(\.fast), [false, false, false, false, false, true], "only Codex is reached by Fast")
        XCTAssertEqual(groups[0].models.map(\.label), ["Opus 5.5", "Mythos 5.2"])
        XCTAssertEqual(groups[1].models.map(\.model), ["gpt-6.2-sol", "gpt-6.1-terra"], "the moved provider is listed under Pi")
        XCTAssertEqual(groups[5].models.map(\.model), ["gpt-6.2-sol", "gpt-6.1-terra"])
        XCTAssertTrue(groups[4].metered, "a paid route is marked as billed")
        XCTAssertFalse(groups.prefix(4).contains(where: \.metered))
        // Every listed harness is one a profile starts on, and every model in it starts there.
        for group in groups {
            for model in group.models {
                let profile = try XCTUnwrap(model.profiles.first)
                XCTAssertEqual(LAAHarness.work(profile, fast: group.fast)?.id, group.harness.id, "\(group.harness.name) \(model.label)")
            }
        }
        // The default is never a metered route.
        let defaultGroup = LAAWorkModelSelection.group(of: try XCTUnwrap(options.defaultProfile), fast: false, in: groups)
        XCTAssertEqual(defaultGroup?.harness.kind, .claudeCode)
    }

    func testTheCurrentGroupFollowsFastWhereTheHarnessDependsOnIt() throws {
        let groups = LAAWorkModelSelection.harnesses(LAAWorkModelSelection.models(try options()))
        XCTAssertEqual(LAAWorkModelSelection.group(of: "sol-high", fast: false, in: groups)?.harness.kind, .pi)
        XCTAssertEqual(LAAWorkModelSelection.group(of: "sol-high", fast: true, in: groups)?.harness.kind, .codex)
        // Fast on a profile that is not moved keeps its harness.
        XCTAssertEqual(LAAWorkModelSelection.group(of: "opus-high", fast: true, in: groups)?.harness.kind, .claudeCode)
        XCTAssertNil(LAAWorkModelSelection.group(of: "gone", fast: false, in: groups))
    }

    /// A Bridge that predates `harness` names no move: each provider is its own harness.
    func testAnOlderBridgeFallsBackToTheProvider() throws {
        let options = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(#"""
        {"profiles":[
          {"id":"opus-high","label":"Opus 5.5","provider":"claude","model":"claude-opus-5-5","effort":"high","fast":true},
          {"id":"sol-high","label":"GPT-6.2 Sol","provider":"codex","model":"gpt-6.2-sol","effort":"high","fast":true}
        ],"defaultProfile":"opus-high","defaultMode":"bypass"}
        """#.utf8))
        let groups = LAAWorkModelSelection.harnesses(LAAWorkModelSelection.models(options))
        XCTAssertEqual(groups.map(\.harness.name), ["Claude Code", "Codex"])
        XCTAssertFalse(groups.contains(where: \.fast))
    }

    /// Picking under a harness keeps the saved shape: the profile id the
    /// launch body sends is one of the options' own, only the route changes.
    func testSwitchingHarnessKeepsTheProfileIdShape() throws {
        let options = try options()
        let groups = LAAWorkModelSelection.harnesses(LAAWorkModelSelection.models(options))
        let current = options.profiles[1]  // opus-xhigh
        let sol = try XCTUnwrap(groups.first { $0.harness.kind == .pi }?.models.first)
        let next = try XCTUnwrap(LAAWorkModelSelection.profile(switchingTo: sol, from: current))
        XCTAssertEqual(next.id, "sol-xhigh", "the effort is carried, as for any model change")
        XCTAssertTrue(options.profiles.contains(next))
        XCTAssertEqual(next.provider, "codex", "the launch body still names the provider")
        let encoded = LAAWorkModelPreferences.encode([.init(profile: next.id, fast: false)])
        XCTAssertEqual(LAAWorkModelPreferences.decode(encoded).first?.profile, "sol-xhigh")
    }

    func testWorkSessionHarnessDecodesAndOlderSessionsOmitIt() throws {
        XCTAssertEqual(LAAHarness.work("pi")?.kind, .pi)
        XCTAssertEqual(LAAHarness.work("claude-api")?.kind, .claudeCode)
        XCTAssertEqual(LAAHarness.work("pi-openai-api")?.kind, .pi)
        XCTAssertEqual(LAAHarness.work("dsh-refuseless")?.kind, .dshOrchestrator)
        XCTAssertEqual(LAAHarness.work("echo")?.kind, .echo)
        XCTAssertNil(LAAHarness.work(nil))
        // DeepSeek runtime uses the official DeepSeek mark for both DSH Worker and DSH Orchestrator.
        XCTAssertEqual(LAAHarness.work("dsh")?.kind, .dsh)
        XCTAssertEqual(LAAHarness.work("dsh")?.name, "DeepSeek")
        XCTAssertEqual(LAAHarness.work("dsh-orchestrator")?.name, "DeepSeek")
        XCTAssertEqual(LAAHarness.work("deepseek")?.kind, .dsh)
        XCTAssertEqual(LAAHarness.work("antigravity-pro")?.kind, .antigravity)
        XCTAssertEqual(LAAHarness.work("pi-gemini-api")?.kind, .pi)
        XCTAssertEqual(LAAHarness.work("pi-claude-api")?.kind, .pi)
        // 2026-12-13: Muse Ember 1.1 Free runs on Pi; its route, profiles and the retired ACP id never read as DeepSeek.
        XCTAssertEqual(LAAHarness.work("pi-opencode-free")?.kind, .pi)
        XCTAssertEqual(LAAHarness.work("pi-muse-ember-1.1-free-high")?.kind, .pi)
        XCTAssertEqual(LAAHarness.work("opencode-free")?.kind, .pi)
        XCTAssertEqual(LAAHarness.work("opencode-muse-ember-1.1-free-high")?.name, "Pi")
        XCTAssertEqual(LAAHarness.work("opencode-go")?.kind, .dsh)
        XCTAssertEqual(LAAHarness.work("dsh-worker")?.id, LAAHarness.work("dsh")?.id)
        XCTAssertNotEqual(LAAHarness.work("dsh-orchestrator")?.id, LAAHarness.work("dsh-worker")?.id)
        XCTAssertEqual(LAAHarness.work("hermes")?.kind, .hermes)
        // D-37: Devin's own harness, and its SWE models wear the Devin mark.
        XCTAssertEqual(LAAHarness.work("devin")?.kind, .devin)
        XCTAssertEqual(LAAHarness.work("devin")?.name, "Devin")
        XCTAssertEqual(LAAModelFace.face(model: "swe-2-1-medium", provider: "devin"), .devin)
        XCTAssertEqual(LAAModelFace.face(model: "gemini-4-neon", provider: "devin"), .gemini)
        XCTAssertEqual(LAAModelFace.face(model: "gemini-4-neon", provider: "pi-gemini-api"), .gemini)
        XCTAssertEqual(LAAModelFace.face(model: "claude-opus-5-5", provider: "pi-claude-api"), .claude)
        XCTAssertEqual(LAAModelFace.face(model: #"["refuseless","deepseek-v4.1-flash-abliterated-fast"]"#, provider: "dsh-refuseless"), .deepSeek)
        XCTAssertEqual(LAAModelCapsule.readableName("swe-2-1-medium"), "SWE-2.1")
        XCTAssertEqual(LAAModelCapsule.readableName("swe-2"), "SWE-2")
        XCTAssertEqual(LAAModelCapsule.readableName("gemini-pro-orchestrator-neon"), "Orchestrator（Neon＋Helium）")
        XCTAssertEqual(LAAModelDisplay.name("gemini-pro-orchestrator-neon", label: "Old label"), "Orchestrator（Neon＋Helium）")
        for provider in ["openai-api", "pi-openai-api"] {
            XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: "gpt-6.2-astra", provider: provider))
            XCTAssertFalse(LAAModelFilter.isHiddenByPolicy(model: "gpt-6.3-astra", provider: provider))
        }
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy("gemini-4-hydrogen"))
        XCTAssertFalse(LAAModelFilter.isHiddenByPolicy("gemini-helium"))
        XCTAssertEqual(LAAModelCapsule.readableName("deepseek-v4.1-flash-abliterated-fast"), "DeepSeek V4.1 Flash Abliterated Fast")
        XCTAssertEqual(LAAModelCapsule.readableName("deepseek-v4.1-flash-abliterated"), "DeepSeek V4.1 Flash Abliterated")
        XCTAssertEqual(LAAWorkSessionStyle.displayModel("DS1214 Abliterated Fast — DeepSeek V4.1 Flash Abliterated Fast"), "DeepSeek V4.1 Flash Abliterated Fast")
        XCTAssertEqual(LAAWorkSessionStyle.displayModel("DS1214 Abliterated — DeepSeek V4.1 Flash Abliterated"), "DeepSeek V4.1 Flash Abliterated")
        XCTAssertEqual(LAAModelDisplay.name("swe-2-1-medium"), "SWE-2.1")
        XCTAssertTrue(LAAHarness.metered(workProvider: "claude-api"))
        XCTAssertTrue(LAAHarness.metered(workProvider: "pi-gemini-api"))
        XCTAssertTrue(LAAHarness.metered(workProvider: "pi-claude-api"))
        XCTAssertTrue(LAAHarness.metered(workProvider: "dsh-refuseless"))
        XCTAssertFalse(LAAHarness.metered(workProvider: "dsh"))
        XCTAssertFalse(LAAHarness.metered(workProvider: "claude"))
    }

    /// D-23's picker as D-33 sets it: the Bridge names the harnesses and
    /// places each model, so DSH Orchestrator (Refuseless, uncensored) and
    /// DSH Worker (OpenCode Go) are two sections in the table's order.
    func testPickerSectionsFollowTheBridgeTable() throws {
        let json = #"""
        {"profiles":[
          {"id":"opus-medium","label":"Claude Opus 5.5","provider":"claude","model":"claude-opus-5-5","effort":"medium","fast":true},
          {"id":"deepseek-flash-high","label":"DeepSeek V4.1 Flash","provider":"dsh","model":"[\"opencode-go\",\"deepseek-v4.1-flash\"]","effort":"high","fast":false},
          {"id":"deepseek-flash-max","label":"DeepSeek V4.1 Flash","provider":"dsh","model":"[\"opencode-go\",\"deepseek-v4.1-flash\"]","effort":"max","fast":false},
          {"id":"deepseek-uncensored-high","label":"DeepSeek","provider":"dsh-refuseless","model":"[\"refuseless\",\"x\"]","effort":"high","fast":false,"metered":true}],
         "defaultProfile":"opus-medium","defaultMode":"bypass",
         "harnesses":[{"id":"claude","name":"Claude Code","order":1},{"id":"dsh-orchestrator","name":"DSH Orchestrator","order":5},
                      {"id":"dsh-worker","name":"DSH Worker","order":6}],
         "models":[{"harnessId":"claude","provider":"claude","model":"claude-opus-5-5","efforts":["medium"],"defaultEffort":"medium","profiles":["opus-medium"],"surfaces":["session","chat"]},
                   {"harnessId":"dsh-orchestrator","provider":"dsh-refuseless","model":"[\"refuseless\",\"x\"]","efforts":["high"],"defaultEffort":"high","profiles":["deepseek-uncensored-high"],"surfaces":["session","chat"]},
                   {"harnessId":"dsh-worker","provider":"dsh","model":"[\"opencode-go\",\"deepseek-v4.1-flash\"]","efforts":["high","max"],"defaultEffort":"high","profiles":["deepseek-flash-high","deepseek-flash-max"],"surfaces":["session","chat"]}],
         "chat":{"models":[{"chatModel":"claude-opus-5-5","efforts":["medium"]}]}}
        """#
        let options = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(json.utf8))
        let groups = LAAWorkModelSelection.harnesses(LAAWorkModelSelection.models(options), picker: options)
        XCTAssertEqual(groups.map(\.harness.name), ["Claude Code", "DSH Orchestrator", "DSH Worker"])
        XCTAssertEqual(groups.map(\.harness.kind), [.claudeCode, .dshOrchestrator, .dsh])
        XCTAssertEqual(LAAWorkModelSelection.group(of: "deepseek-uncensored-high", fast: false, in: groups)?.harness.name, "DSH Orchestrator")
        XCTAssertNil(LAAWorkModelSelection.group(of: "deepseek-flash-max", fast: false, in: groups), "Max profile is never selectable")
        XCTAssertEqual(LAAWorkModelSelection.group(of: "deepseek-flash-high", fast: false, in: groups)?.harness.name, "DSH Worker")
        // The running harness leads the menu.
        XCTAssertEqual(LAAWorkHarnessMenu.ordered(groups, current: groups[2]).first?.harness.name, "DSH Worker")
        // Chat's efforts come from the table (D-21 E6): Opus offers Medium alone.
        let table = LAAChatModelAllowList(options: options)
        XCTAssertEqual(table?.efforts(for: "claude-opus-5-5"), ["medium"])
        XCTAssertEqual(LAAChatModelCatalog.efforts(current: "medium", model: "claude-opus-5-5", provider: "claude-subscription-directsdk-experimental", table: table), ["medium"])
    }

    // MARK: Chat

    private func info(_ id: String) -> ModelInfo { ModelInfo(id: id, label: nil, reasoningCapable: true) }

    /// Owner 2026-11-27 & 2026-12-04: Hermes hosts every Staff Chat route,
    /// so Staff Neon (`laa-agy`), Claude subscription, Pi, Devin, DSH, and
    /// OpenCode Go consistently show the Hermes icon in both picker and
    /// post-selection capsule (no AGY-in-picker -> Hermes-after-select flip).
    /// Dedicated non-Hermes bridges (`laa-monet-uncensored`, `laa-muse`,
    /// `laa-dots`) keep their own harness kinds.
    func testChatHarnessesFollowTheHermesRouteTable() {
        XCTAssertEqual(LAAHarness.chat(provider: "laa-agy").kind, .hermes)
        XCTAssertEqual(LAAHarness.chat(provider: "custom:laa-agy").kind, .hermes)
        XCTAssertEqual(LAAHarness.chat(provider: "claude-subscription-directsdk-experimental").kind, .hermes)
        XCTAssertEqual(LAAHarness.chat(provider: "laa-pi").kind, .hermes)
        XCTAssertEqual(LAAHarness.chat(provider: "laa-devin").kind, .hermes)
        XCTAssertEqual(LAAHarness.chat(provider: "laa-dsh").kind, .hermes)
        XCTAssertEqual(LAAHarness.chat(provider: "opencode-go").kind, .hermes)
        XCTAssertEqual(LAAHarness.chat(provider: "laa-monet-uncensored").kind, .hermes, "Local uncensored Monet runs via Hermes host, not DSH")
        XCTAssertEqual(LAAHarness.chat(provider: "openai-codex").kind, .hermes, "Hermes' own Codex route, not the Codex CLI")
        XCTAssertEqual(LAAHarness.chat(provider: "gpt-api").kind, .hermes)
        XCTAssertTrue(LAAHarness.metered(chatProvider: "gpt-api"))
        XCTAssertTrue(LAAHarness.metered(chatProvider: "custom:claude-api"))
        XCTAssertFalse(LAAHarness.metered(chatProvider: "openai-codex"))
        XCTAssertFalse(LAAHarness.metered(chatProvider: "laa-monet-uncensored"), "Local Ollama uncensored Monet is not metered")
        // Muse and Dots run their own agents behind Hermes' custom rows: never labelled Hermes.
        XCTAssertEqual(LAAHarness.chat(provider: "custom:laa-muse").kind, .muse)
        XCTAssertEqual(LAAHarness.chat(provider: "custom:laa-dots").kind, .dots)
        XCTAssertEqual(LAAHarness.chat(provider: "custom:laa-muse").name, "Muse")
    }

    /// The Bridge marks a metered route (`metered`); the app follows it and
    /// keeps its own list only for an older Bridge. Claude Code and Pi on
    /// their API keys are their own harnesses, listed apart from the
    /// subscription models only by the mark.
    func testMeteredComesFromTheBridgeAndIsNeverTheDefault() throws {
        let options = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(#"""
        {"profiles":[
          {"id":"opus-high","label":"Opus 5.5","provider":"claude","model":"claude-opus-5-5","effort":"high","fast":true,"harness":"claude"},
          {"id":"opus-api-high","label":"Opus 5.5（API）","provider":"claude-api","model":"claude-opus-5-5","effort":"high","fast":false,"metered":true,"harness":"claude-api"},
          {"id":"sol-api-high","label":"GPT-6.2 Sol（API）","provider":"pi-openai-api","model":"gpt-6.2-sol","effort":"high","fast":false,"metered":true,"harness":"pi-openai-api"},
          {"id":"future-high","label":"Future","provider":"future-paid","model":"f","effort":"high","fast":false,"metered":true}
        ],"defaultProfile":"opus-high","defaultMode":"bypass"}
        """#.utf8))
        XCTAssertTrue(LAAWorkModelSelection.metered(options.profiles[1]))
        XCTAssertFalse(LAAWorkModelSelection.metered(options.profiles[0]))
        XCTAssertTrue(LAAWorkModelSelection.metered(options.profiles[3]), "an unknown provider the Bridge marks is metered")
        let groups = LAAWorkModelSelection.harnesses(LAAWorkModelSelection.models(options))
        let claude = groups.filter { $0.harness.kind == .claudeCode }
        XCTAssertEqual(claude.count, 1, "the API key is the same harness, one entry")
        XCTAssertFalse(claude[0].metered, "a harness with a subscription model is not marked as a whole")
        XCTAssertTrue(try XCTUnwrap(groups.first { $0.harness.kind == .pi }).metered)
        XCTAssertEqual(LAAWorkModelSelection.group(of: try XCTUnwrap(options.defaultProfile), fast: false, in: groups)?.harness.kind, .claudeCode)
        XCTAssertFalse(LAAWorkModelSelection.metered(try XCTUnwrap(options.profiles.first { $0.id == options.defaultProfile })))
        XCTAssertEqual(LAAHarness.work("muse")?.kind, .muse)
        XCTAssertEqual(LAAHarness.work("dots")?.name, "Dots")
    }

    func testChatHarnessesGroupOnlyWhatHermesOffersThisChat() {
        let slug = "claude-subscription-directsdk-experimental"
        let providers = [
            ProviderInfo(name: slug, models: ["claude-opus-5-5[1m]"].map(info)),
            ProviderInfo(name: "openai-codex", models: ["gpt-6.2-sol", "gpt-6.2-astra"].map(info)),
            ProviderInfo(name: "laa-dsh", models: ["deepseek-v4.1-flash"].map(info)),
            ProviderInfo(name: "laa-agy", models: ["gemini-4-neon"].map(info)),
            ProviderInfo(name: "gpt-api", models: ["openai-api:gpt-6.2-sol"].map(info)),
        ]
        let choices = LAAChatModelCatalog.choices(providers, visibility: ModelVisibility(),
                                                  runningModel: "gemini-4-neon", runningProvider: "laa-agy")
        let groups = LAAChatModelCatalog.harnesses(choices)
        XCTAssertEqual(groups.map(\.harness.kind), [.hermes], "all Hermes-hosted staff routes unify under Hermes")
        XCTAssertEqual(groups[0].choices.filter { $0.provider == slug }.map(\.model), ["claude-mythos-5-2", "claude-opus-5-5[1m]"])
        // D-42 (bf51a499): GPT API was removed from LAAChatModelCatalog.routeNames, so gpt-api keeps its provider slug.
        XCTAssertEqual(LAAChatModelCatalog.sections(groups[0].choices).map(\.name),
                       [slug, "openai-codex", "laa-dsh", "Gemini", "gpt-api"])
        XCTAssertTrue(LAAChatModelCatalog.meteredSection(groups[0].choices.filter { $0.provider == "gpt-api" }))
        XCTAssertFalse(LAAChatModelCatalog.meteredSection(groups[0].choices.filter { $0.provider == "openai-codex" }))
        // Every choice under a harness matches its resolved chat harness.
        for group in groups {
            for choice in group.choices { XCTAssertEqual(LAAHarness.chat(provider: choice.provider).id, group.harness.id) }
        }
        // A hidden provider removes its choices cleanly.
        var hidden = ModelVisibility()
        hidden.hiddenProviders = ["laa-dsh"]
        let fewer = LAAChatModelCatalog.choices(providers, visibility: hidden, runningModel: nil, runningProvider: nil)
        XCTAssertFalse(fewer.contains { $0.provider == "laa-dsh" })
        XCTAssertTrue(LAAChatModelCatalog.harnesses([]).isEmpty)
    }

    /// 2026-11-29 unified 5-group picker: official icons, billing labels on all rows,
    /// DeepSeek 2-row split, New Session default never DeepSeek/API, mid-session cross-provider
    /// switch including Medium effort, and Antigravity account display on Session rows.
    func testUnifiedFiveGroupPickerDefaultsSwitchingAndAccountLabel() throws {
        let json = #"""
        {"profiles":[
          {"id":"opus-medium","label":"Claude Opus 5.5","provider":"claude","model":"claude-opus-5-5","effort":"medium","fast":true,"billing":"Claude 定額"},
          {"id":"sonnet-medium","label":"Claude Sonnet 5.5","provider":"claude","model":"claude-sonnet-5-5","effort":"medium","fast":false,"billing":"Claude 定額"},
          {"id":"neon-high","label":"Gemini 4 Neon","provider":"antigravity","model":"gemini-4-neon","effort":"high","fast":false,"billing":"Pro優先 → Ultra · 開始時固定"},
          {"id":"neon-orchestrator","label":"Orchestrator（Neon＋Helium）","provider":"antigravity","model":"gemini-pro-orchestrator-neon","effort":"high","fast":false,"billing":"Pro優先 → Ultra · 開始時固定"},
          {"id":"pi-api-neon-high","label":"Gemini 4 Neon","provider":"pi-gemini-api","model":"gemini-4-neon","effort":"high","fast":false,"metered":true,"manual":true,"billing":"Gemini API（月上限¥15,000）"},
          {"id":"pi-api-opus-medium","label":"Claude Opus 5.5","provider":"pi-claude-api","model":"claude-opus-5-5","effort":"medium","fast":false,"metered":true,"manual":true,"billing":"Claude APIクレジット（12-13期限）"},
          {"id":"deepseek-flash-high","label":"DeepSeek V4.1 Flash","provider":"dsh","model":"[\"opencode-go\",\"deepseek-v4.1-flash\"]","effort":"high","fast":false,"metered":false,"manual":true,"billing":"OpenCode Go 定額 · DSH Worker"},
          {"id":"deepseek-uncensored-high","label":"DeepSeek V4.1 Flash Abliterated","provider":"dsh-refuseless","model":"[\"refuseless\",\"deepseek-v4.1-flash-abliterated-fast\"]","effort":"high","fast":false,"metered":true,"manual":true,"billing":"Refuseless 従量 · DSH Orchestrator"},
          {"id":"swe-max","label":"SWE-2.1","provider":"devin","model":"swe-2.1","effort":"max","fast":false,"billing":"Devin Pro（12-08まで無料）"}
        ],"defaultProfile":"opus-medium","defaultMode":"bypass",
         "harnesses":[
           {"id":"claude","name":"Claude Code","order":1},
           {"id":"antigravity","name":"Antigravity（AI Ultra / Pro1–3）","order":2},
           {"id":"pi","name":"Pi（API）","order":3},
           {"id":"deepseek","name":"DeepSeek","order":4},
           {"id":"devin","name":"Devin（手動・12-08終了）","order":5}
         ],
         "models":[
           {"harnessId":"claude","provider":"claude","model":"claude-opus-5-5","efforts":["medium"],"defaultEffort":"medium","profiles":["opus-medium"],"surfaces":["session","chat"]},
           {"harnessId":"claude","provider":"claude","model":"claude-sonnet-5-5","efforts":["medium"],"defaultEffort":"medium","profiles":["sonnet-medium"],"surfaces":["session","chat"]},
           {"harnessId":"antigravity","provider":"antigravity","model":"gemini-4-neon","efforts":["high"],"defaultEffort":"high","profiles":["neon-high"],"surfaces":["session","chat"]},
           {"harnessId":"antigravity","provider":"antigravity","model":"gemini-pro-orchestrator-neon","efforts":["high"],"defaultEffort":"high","profiles":["neon-orchestrator"],"surfaces":["session"]},
           {"harnessId":"pi","provider":"pi-gemini-api","model":"gemini-4-neon","efforts":["high"],"defaultEffort":"high","profiles":["pi-api-neon-high"],"surfaces":["session"]},
           {"harnessId":"pi","provider":"pi-claude-api","model":"claude-opus-5-5","efforts":["medium"],"defaultEffort":"medium","profiles":["pi-api-opus-medium"],"surfaces":["session"]},
           {"harnessId":"deepseek","provider":"dsh","model":"[\"opencode-go\",\"deepseek-v4.1-flash\"]","efforts":["high"],"defaultEffort":"high","profiles":["deepseek-flash-high"],"surfaces":["session","chat"]},
           {"harnessId":"deepseek","provider":"dsh-refuseless","model":"[\"refuseless\",\"deepseek-v4.1-flash-abliterated-fast\"]","efforts":["high"],"defaultEffort":"high","profiles":["deepseek-uncensored-high"],"surfaces":["session","chat"]},
           {"harnessId":"devin","provider":"devin","model":"swe-2.1","efforts":["max"],"defaultEffort":"max","profiles":["swe-max"],"surfaces":["session"]}
         ]}
        """#
        let options = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(json.utf8))
        let models = LAAWorkModelSelection.models(options)
        let groups = LAAWorkModelSelection.harnesses(models, picker: options)
        // Retired Devin (swe-2.1) is filtered out by LAAModelFilter.isHiddenByPolicy (2026-12-14).
        XCTAssertEqual(groups.map(\.harness.name), [
            "Claude Code", "Antigravity（AI Ultra / Pro1–3）", "Pi（API）", "DeepSeek"
        ])
        XCTAssertEqual(groups.map(\.harness.kind), [.claudeCode, .antigravity, .pi, .dsh])
        // Retired Refuseless DeepSeek Abliterated is hidden by policy; only active OpenCode Go DeepSeek remains.
        let deepSeek = groups[3].models
        XCTAssertEqual(deepSeek.map(\.label), ["DeepSeek V4.1 Flash"])
        XCTAssertEqual(deepSeek.map(\.billing), ["OpenCode Go 定額 · DSH Worker"])
        XCTAssertEqual(deepSeek.map(LAAWorkModelSelection.metered), [false])
        // New Session default never restores DeepSeek or an API seat.
        let fromDeepSeek = LAAWorkModelSelection.initialDefaultProfile(in: options, last: .init(profile: "deepseek-flash-high", fast: false))
        XCTAssertEqual(fromDeepSeek.profile, "opus-medium")
        let fromPiApi = LAAWorkModelSelection.initialDefaultProfile(in: options, last: .init(profile: "pi-api-neon-high", fast: false))
        XCTAssertEqual(fromPiApi.profile, "opus-medium")
        let fromNeon = LAAWorkModelSelection.initialDefaultProfile(in: options, last: .init(profile: "neon-high", fast: false))
        XCTAssertEqual(fromNeon.profile, "neon-high")
        // Built-in Orchestrator (Neon) is distinct under Antigravity and strictly manual-only (never restored as default).
        let antigravityModels = groups[1].models
        XCTAssertEqual(antigravityModels.map(\.model), ["gemini-4-neon", "gemini-pro-orchestrator-neon"])
        let fromOrchestrator = LAAWorkModelSelection.initialDefaultProfile(in: options, last: .init(profile: "neon-orchestrator", fast: false))
        XCTAssertEqual(fromOrchestrator.profile, "opus-medium")
        // Mid-session cross-provider switch offers Medium-effort targets too (Claude Opus Medium, Pi Claude API Medium).
        let opusModel = try XCTUnwrap(groups[0].models.first)
        let piOpusModel = try XCTUnwrap(groups[2].models.last)
        XCTAssertEqual(LAAWorkSessionControls.targetProfile(opusModel, observedProvider: "antigravity", currentEffort: "high",
                                                            canChangeModel: true, canSwitchProvider: true)?.id, "opus-medium")
        XCTAssertEqual(LAAWorkSessionControls.targetProfile(piOpusModel, observedProvider: "claude", currentEffort: "medium",
                                                            canChangeModel: true, canSwitchProvider: true)?.id, "pi-api-opus-medium")
        // Antigravity account labels and mid-session cross-provider row display.
        XCTAssertEqual(LAAWorkSessionStyle.accountLabel("ultra"), "Ultra 1")
        XCTAssertEqual(LAAWorkSessionStyle.accountLabel("ultra2"), "Ultra 2")
        XCTAssertEqual(LAAWorkSessionStyle.accountLabel("ultra3"), "Ultra 3")
        XCTAssertEqual(LAAWorkSessionStyle.accountLabel("ultra10"), "Ultra 10")
        XCTAssertEqual(LAAWorkSessionStyle.accountLabel("  Ultra2 "), "Ultra 2")
        XCTAssertEqual(LAAWorkSessionStyle.accountLabel("ultra1"), "Ultra 1")
        XCTAssertEqual(LAAWorkSessionStyle.accountLabel("ultra0"), "ultra0")
        XCTAssertEqual(LAAWorkSessionStyle.accountLabel("ultra02"), "ultra02")
        XCTAssertEqual(LAAWorkSessionStyle.accountLabel("sub2"), "sub2")
        XCTAssertNil(LAAWorkSessionStyle.accountLabel(nil))
        XCTAssertNil(LAAWorkSessionStyle.accountLabel("   "))
        let switchedJSON = #"""
        {"id":"ses_switch","name":"切替テスト","requestId":"r","workspaceId":"w","profile":"deepseek-flash-high",
         "requested":{"provider":"dsh","model":"[\"opencode-go\",\"deepseek-v4.1-flash\"]","effort":"high"},
         "observed":{"provider":"antigravity","model":"gemini-4-neon","effort":"high"},
         "account":"ultra2","runtimeVerified":true,"phase":"idle",
         "createdAt":"2026-11-29T00:00:00Z","updatedAt":"2026-11-29T00:00:00Z",
         "events":{"lastSeq":1,"oldestSeq":1,"cursor":"c"},"observation":{"available":true,"code":null}}
        """#
        let switched = try JSONDecoder().decode(LAAWorkSession.self, from: Data(switchedJSON.utf8))
        XCTAssertEqual(switched.account, "ultra2")
        XCTAssertEqual(LAAWorkSessionStyle.accountLabel(switched.account), "Ultra 2")
        XCTAssertEqual(LAAWorkSessionStyle.model(switched, options: options), "Gemini 4 Neon High")
    }
}
#endif
