#if LAA_BUILD
import UIKit
import XCTest
@testable import Conduit

/// Model and effort are chosen apart (owner, 2026-11-12): another model keeps
/// the effort when it has it, else High, else the nearest; nothing is
/// guessed when a value or the choices are unknown.
final class LAAModelEffortSelectionTests: XCTestCase {
    private func profile(_ id: String, _ provider: String, _ model: String, _ label: String, _ effort: String,
                         fast: Bool = false) -> LAAWorkSessionOptions.Profile {
        .init(id: id, label: label, provider: provider, model: model, effort: effort, fast: fast)
    }

    private var options: LAAWorkSessionOptions {
        .init(profiles: [
            profile("opus-high", "claude", "claude-opus-5-5", "Claude Opus 5.5", "high", fast: true),
            profile("opus-xhigh", "claude", "claude-opus-5-5", "Claude Opus 5.5", "xhigh", fast: true),
            profile("mythos-high", "claude", "claude-mythos-5-2", "Claude Mythos 5.2", "high"),
            profile("astra-max", "codex", "gpt-6-astra", "GPT-6 Astra", "max", fast: true),
            profile("astra-xhigh", "codex", "gpt-6-astra", "GPT-6 Astra", "xhigh", fast: true),
            profile("dsh-low", "dsh", "deepseek-v4.1-flash", "DeepSeek V4.1 Flash", "low"),
        ], defaultProfile: "opus-high", defaultMode: "bypass")
    }

    func testCarriedEffort() {
        XCTAssertEqual(LAAEffort.carried("xhigh", into: ["high", "xhigh"]), "xhigh", "the same effort stays")
        XCTAssertEqual(LAAEffort.carried("xhigh", into: ["low", "high"]), "high", "else High")
        XCTAssertEqual(LAAEffort.carried("high", into: ["xhigh", "max"]), "xhigh", "else the nearest")
        XCTAssertEqual(LAAEffort.carried("low", into: ["medium", "max"]), "medium")
        XCTAssertEqual(LAAEffort.carried("high", into: ["medium", "xhigh"]), "medium", "a tie takes the lower")
        XCTAssertEqual(LAAEffort.carried(nil, into: ["max", "medium"]), "medium", "unknown counts as High")
        XCTAssertEqual(LAAEffort.carried("minimal", into: ["low", "max"]), "low")
        XCTAssertNil(LAAEffort.carried("high", into: []), "no effort offered, none chosen")
        // Effort Max is forbidden: never carried into, even when a stale list names it.
        XCTAssertNil(LAAEffort.carried("high", into: ["max"]))
        XCTAssertNil(LAAEffort.carried("max", into: ["max"]))
        XCTAssertEqual(LAAEffort.carried("max", into: ["high", "max"]), "high")
        XCTAssertEqual(LAAEffort.carried("max", into: ["xhigh", "max"]), "xhigh")
        XCTAssertEqual(LAAEffort.order, ["low", "medium", "high", "xhigh"])
        for effort in ["low", "medium", "high", "xhigh"] {
            XCTAssertEqual(LAAEffort.carried(effort, into: LAAEffort.order), effort)
        }
    }

    func testColabDisplayNamesKeepHardwareAndDistinguishWireIDsFromPaths() {
        let label = "Huihui Qwen 4 35B-A3B Abliterated（Colab A100/L4・商用可）"
        XCTAssertEqual(LAAWorkSessionStyle.displayModel(label), label)
        XCTAssertEqual(LAAWorkSessionStyle.displayModel("laa-colab-open-llm-qwen4-huihui"), "Huihui Qwen 4 35B-A3B Abliterated")
        XCTAssertEqual(LAAWorkSessionStyle.displayModel("laa-colab-open-llm-qwen4-std"), "Qwen 4 35B-A3B")
        XCTAssertEqual(LAAWorkSessionStyle.displayModel("/private/not-a-model"), "AI")
    }

    func testModelsGroupTheProfilesInTableOrder() {
        let models = LAAWorkModelSelection.models(options)
        XCTAssertEqual(models.map(\.label), ["Opus 5.5", "Mythos 5.2", "GPT-6 Astra", "DeepSeek V4.1 Flash"])
        XCTAssertEqual(models[2].efforts, ["xhigh"], "Max profile is never selectable")
        XCTAssertFalse(models[2].efforts.contains("max"))
        XCTAssertFalse(models[2].profiles.contains { $0.id == "astra-max" })
        XCTAssertEqual(LAAWorkModelSelection.providers(models).map(\.name), ["Claude", "GPT", "DeepSeek"])
        XCTAssertTrue(LAAWorkModelSelection.models(nil).isEmpty)
    }

    func testSwitchingModelKeepsTheProfileIdShape() throws {
        let models = LAAWorkModelSelection.models(options)
        let opusXHigh = options.profiles[1]
        XCTAssertEqual(LAAWorkModelSelection.profile(switchingTo: models[2], from: opusXHigh)?.id, "astra-xhigh")
        XCTAssertEqual(LAAWorkModelSelection.profile(switchingTo: models[1], from: opusXHigh)?.id, "mythos-high")
        XCTAssertEqual(LAAWorkModelSelection.profile(switchingTo: models[3], from: opusXHigh)?.id, "dsh-low",
                       "a model with one effort takes it")
        XCTAssertEqual(LAAWorkModelSelection.profile(switchingTo: models[0], from: nil)?.id, "opus-high")
        XCTAssertEqual(LAAWorkModelSelection.profile(effort: "xhigh", of: "opus-high", in: options)?.id, "opus-xhigh")
        XCTAssertNil(LAAWorkModelSelection.profile(effort: "max", of: "opus-high", in: options))
        XCTAssertNil(LAAWorkModelSelection.profile(effort: "max", of: "astra-xhigh", in: options))
        XCTAssertNil(LAAWorkModelSelection.model(of: "gone", in: options))
    }

    func testChatChoicesFollowHermesAndTheHiddenModels() {
        let providers = [
            ProviderInfo(name: "claude", models: [ModelInfo(id: "claude-opus-5-5", label: nil, reasoningCapable: true),
                                                  ModelInfo(id: "claude-mythos-5-2", label: nil, reasoningCapable: true),
                                                  ModelInfo(id: "local-tts", label: "Voice", reasoningCapable: false)],
                         displayName: "Claude"),
            ProviderInfo(name: "hidden-provider", models: [ModelInfo(id: "uncensored", label: "Uncensored", reasoningCapable: false)]),
        ]
        var hidden = ModelVisibility()
        hidden.hiddenModels = ["claude\u{1F}claude-mythos-5-2"]
        hidden.hiddenProviders = ["hidden-provider"]
        let choices = LAAChatModelCatalog.choices(providers, visibility: hidden,
                                                  runningModel: "claude-opus-5-5", runningProvider: "claude")
        XCTAssertEqual(choices.map(\.label), ["Opus 5.5"])
        XCTAssertEqual(choices.filter(\.current).map(\.model), ["claude-opus-5-5"])
        XCTAssertEqual(LAAChatModelCatalog.sections(choices).map(\.name), ["Claude"])
        let all = LAAChatModelCatalog.choices(providers, visibility: ModelVisibility(), runningModel: nil, runningProvider: nil)
        // Clearing user visibility cannot restore a policy-hidden local voice route.
        XCTAssertEqual(all.map(\.label), ["Opus 5.5", "Mythos 5.2", "Uncensored"])
        XCTAssertFalse(all.contains { $0.model == "local-tts" })
        XCTAssertTrue(all.allSatisfy { !$0.current }, "nothing is checked when Hermes reported no model")
    }

    /// The Claude CLI's picker, where Hermes reads the subscription's models,
    /// does not name Mythos yet; Hermes switches to it by id. Fable is no
    /// longer added (owner, 2026-11-23: Mythos takes its part).
    func testTheClaudeSubscriptionOffersMythosAheadOfItsListedModels() {
        let slug = "claude-subscription-directsdk-experimental"
        let listed = [ModelInfo(id: "claude-opus-5-5[1m]", label: nil, reasoningCapable: true),
                      ModelInfo(id: "claude-fable-5-1[1m]", label: nil, reasoningCapable: true)]
        let providers = [ProviderInfo(name: slug, models: listed, displayName: "Claude Subscription"),
                         ProviderInfo(name: "anthropic", models: [ModelInfo(id: "claude-opus-5-5", label: nil, reasoningCapable: true)])]
        let choices = LAAChatModelCatalog.choices(providers, visibility: ModelVisibility(),
                                                  runningModel: "claude-mythos-5-2", runningProvider: slug)
        XCTAssertEqual(choices.map(\.label), ["Mythos 5.2", "Opus 5.5", "Fable 5.1", "Opus 5.5"])
        XCTAssertEqual(choices.first?.model, "claude-mythos-5-2")
        XCTAssertFalse(choices.contains { $0.model == "claude-fable-5-2" }, "Fable is not added")
        XCTAssertEqual(choices.filter(\.current).map(\.model), ["claude-mythos-5-2"], "the running model is checked though unlisted")
        XCTAssertTrue(choices.prefix(1).allSatisfy { $0.provider == slug && $0.reasoning })
        // Once the picker names one, or the owner hides one, it is not added again.
        let named = [ProviderInfo(name: slug, models: listed + [ModelInfo(id: "claude-mythos-5-2[1m]", label: nil, reasoningCapable: true)])]
        XCTAssertEqual(LAAChatModelCatalog.choices(named, visibility: ModelVisibility(), runningModel: nil, runningProvider: nil).map(\.model),
                       ["claude-opus-5-5[1m]", "claude-fable-5-1[1m]", "claude-mythos-5-2[1m]"])
        var hidden = ModelVisibility()
        hidden.hiddenModels = ["\(slug)\u{1F}claude-mythos-5-2"]
        XCTAssertEqual(LAAChatModelCatalog.choices(providers, visibility: hidden, runningModel: nil, runningProvider: nil).map(\.model),
                       ["claude-opus-5-5[1m]", "claude-fable-5-1[1m]", "claude-opus-5-5"])
    }

    /// Hermes lists every model its routes know; Chat offers only the ones the
    /// Work catalog names (owner, 2026-11-23: the latest of each tier). The
    /// chat's running model stays, so a chat on an old one carries on.
    func testChatOffersOnlyTheWorkCatalogsLineup() throws {
        let options = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(#"""
        {"profiles":[
          {"id":"opus-high","label":"Opus 5.5","provider":"claude","model":"claude-opus-5-5","effort":"high","fast":false},
          {"id":"mythos-high","label":"Mythos 5.2","provider":"claude","model":"claude-mythos-5-2","effort":"high","fast":false},
          {"id":"sol-high","label":"GPT-6.2 Sol","provider":"codex","model":"gpt-6.2-sol","effort":"high","fast":true},
          {"id":"astra-high","label":"GPT-6.2 Astra","provider":"codex","model":"gpt-6.2-astra","effort":"high","fast":true},
          {"id":"dsh-high","label":"DeepSeek","provider":"dsh","model":"[\"opencode-go\",\"deepseek-v4.1-flash\"]","effort":"high","fast":false},
          {"id":"neon-high","label":"Gemini 4 Neon","provider":"antigravity","model":"gemini-4-neon","effort":"high","fast":false},
          {"id":"gptapi-high","label":"GPT-6.2 Sol（API）","provider":"hermes-openai-api","model":"openai-api:gpt-6.2-sol","effort":"high","fast":false}
        ],"defaultProfile":"opus-high","defaultMode":"bypass"}
        """#.utf8))
        let lineup = try XCTUnwrap(LAAChatModelAllowList(options: options))
        func info(_ id: String) -> ModelInfo { ModelInfo(id: id, label: nil, reasoningCapable: true) }
        let slug = "claude-subscription-directsdk-experimental"
        let providers = [
            ProviderInfo(name: slug, models: ["claude-opus-5-5[1m]", "claude-fable-5-2[1m]", "claude-opus-4-8", "claude-sonnet-4-5-20250929"].map(info)),
            ProviderInfo(name: "openai-codex", models: ["gpt-6.2-sol", "gpt-6.1-sol", "gpt-6-astra", "gpt-6.2-astra", "gpt-5.5"].map(info)),
            ProviderInfo(name: "laa-dsh", models: ["deepseek-v4.1-flash", "deepseek-v4-pro"].map(info)),
            ProviderInfo(name: "laa-agy", models: ["gemini-4-neon-high", "gemini-3-pro"].map(info)),
            ProviderInfo(name: "gpt-api", models: ["openai-api:gpt-6.2-sol", "openai-api:gpt-5.5"].map(info)),
        ]
        let shown = LAAChatModelCatalog.choices(providers, visibility: ModelVisibility(), runningModel: "gpt-6.1-sol",
                                                runningProvider: "openai-codex", allowed: lineup)
        XCTAssertEqual(shown.map(\.model), ["claude-mythos-5-2", "claude-opus-5-5[1m]",
                                             "gpt-6.2-sol", "gpt-6.1-sol", "gpt-6.2-astra",
                                             "deepseek-v4.1-flash", "gemini-4-neon-high", "openai-api:gpt-6.2-sol"])
        XCTAssertEqual(shown.filter(\.current).map(\.model), ["gpt-6.1-sol"], "the chat's old model stays and is checked")
        XCTAssertFalse(shown.contains { $0.label.contains("Fable") })
        // Without a lineup, Hermes' list is shown as it is.
        let unfiltered = LAAChatModelCatalog.choices(providers, visibility: ModelVisibility(), runningModel: nil, runningProvider: nil)
        XCTAssertEqual(unfiltered.count, 1 + providers.map(\.models.count).reduce(0, +))
        // Ids from different routes meet.
        XCTAssertEqual(LAAChatModelAllowList.key(#"["opencode-go","deepseek-v4.1-flash"]"#), "deepseek-v4-1-flash")
        XCTAssertEqual(LAAChatModelAllowList.key("anthropic:claude-opus-5-5"), "claude-opus-5-5")
        XCTAssertEqual(LAAChatModelAllowList.key("claude-opus-5-5[1m]"), "claude-opus-5-5")
        XCTAssertEqual(LAAChatModelAllowList.key("anthropic/claude-opus-5.5"), "claude-opus-5-5")
        XCTAssertEqual(LAAChatModelAllowList.key("claude-sonnet-5-5-20261001"), "claude-sonnet-5-5")
        XCTAssertFalse(lineup.allows("claude-sonnet-4-5-20250929"))
    }

    /// Hermes' real `model.options` for Monet (2026-11-23, C2): the Codex and
    /// Claude subscription rows carry every old model; the lineup keeps the
    /// latest of each tier, and Mythos is added to the subscription.
    func testHermesRealListNarrowsToTheLineup() {
        let catalog = ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", "claude-mythos-5-2",
                       "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna", "gpt-6.2-astra",
                       #"["opencode-go","deepseek-v4.1-flash"]"#, #"["laa-dsh","deepseek-v4-1-flash-1017-uncensored"]"#,
                       "anthropic:claude-opus-5-5", "openai-api:gpt-6.2-sol", "gemini-4-neon", "gemini-helium", "dots"]
        let lineup = LAAChatModelAllowList(keys: Set(catalog.map(LAAChatModelAllowList.key)))
        let rows: [(String, [String])] = [
            ("openai-codex", ["gpt-6.2-sol", "gpt-6.2-astra", "gpt-6.1-terra", "gpt-6.1-sol", "gpt-6.1-sol-900k", "gpt-6-astra", "gpt-6-astra-900k", "gpt-6-sol", "gpt-6-sol-900k", "gpt-6-luna", "gpt-6-luna-900k", "gpt-5.6-sol", "gpt-5.6-sol-900k", "gpt-5.6-terra", "gpt-5.6-terra-900k", "gpt-5.6-luna", "gpt-5.6-luna-900k"]),
            ("laa-agy", ["gemini-4-neon", "gemini-helium"]),
            ("laa-dsh", ["deepseek-v4.1-flash", "deepseek-v4-1-flash-1017-uncensored"]),
            ("claude-subscription-directsdk-experimental", ["claude-sonnet-5-5[1m]", "claude-sonnet-5[1m]", "claude-haiku-5-5[1m]", "claude-haiku-4-5-20251001", "claude-opus-5-5[1m]", "claude-opus-5[1m]", "claude-opus-4-8[1m]", "claude-fable-5-1[1m]", "claude-fable-5-2"]),
            ("gpt-api", ["gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna", "gpt-6.2-astra"]),
            ("claude-api", ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5", "claude-mythos-5-2"])
        ]
        let providers = rows.map { name, ids in
            ProviderInfo(name: name, models: ids.map { ModelInfo(id: $0, label: nil, reasoningCapable: true) })
        }
        let shown = LAAChatModelCatalog.choices(providers, visibility: ModelVisibility(), runningModel: "gemini-4-neon",
                                                runningProvider: "laa-agy", allowed: lineup)
        let byProvider = Dictionary(grouping: shown, by: \.provider).mapValues { $0.map(\.model) }
        XCTAssertEqual(byProvider["openai-codex"], ["gpt-6.2-sol", "gpt-6.2-astra", "gpt-6.1-terra", "gpt-6-luna"])
        XCTAssertEqual(byProvider["claude-subscription-directsdk-experimental"],
                       ["claude-mythos-5-2", "claude-sonnet-5-5[1m]", "claude-haiku-5-5[1m]", "claude-opus-5-5[1m]"])
        XCTAssertEqual(byProvider["gpt-api"]?.count, 3)
        XCTAssertFalse(byProvider["gpt-api"]?.contains("gpt-6.2-astra") == true)
        XCTAssertEqual(byProvider["claude-api"]?.count, 4)
        XCTAssertEqual(byProvider["laa-agy"], ["gemini-4-neon", "gemini-helium"])
        XCTAssertFalse(shown.contains { $0.model.contains("fable") || $0.model.contains("900k") || $0.model.hasPrefix("gpt-5") })
    }

    /// C2's union of the five replies (2026-11-23): Codex still lists older
    /// GPT 5 names; `-900k` is never offered, even with no lineup read or
    /// beside the newest name; the uncensored model only in its own chat.
    /// What is sent stays Hermes' raw id.
    func testOlderCodexNamesLongContextAndUncensoredAreLeftOut() {
        let lineup = LAAChatModelAllowList(keys: Set(["gpt-6.2-sol", "gpt-6.2-sol-900k", "deepseek-v4.1-flash",
                                                      #"["laa-dsh","deepseek-v4-1-flash-1017-uncensored"]"#,
                                                      "claude-opus-5-5"].map(LAAChatModelAllowList.key)))
        let providers = [
            ProviderInfo(name: "openai-codex", models: ["gpt-6.2-sol", "gpt-6.2-sol-900k", "gpt-5.3-codex-spark", "gpt-5.4",
                                                        "gpt-5.4-900k", "gpt-5.4-mini", "gpt-5.5"]
                .map { ModelInfo(id: $0, label: nil, reasoningCapable: true) }),
            ProviderInfo(name: "laa-dsh", models: ["deepseek-v4.1-flash", "deepseek-v4-1-flash-1017-uncensored"]
                .map { ModelInfo(id: $0, label: nil, reasoningCapable: true) }),
            ProviderInfo(name: "claude-subscription-directsdk-experimental",
                         models: [ModelInfo(id: "claude-opus-5-5[1m]", label: nil, reasoningCapable: true)]),
        ]
        func shown(_ allowed: LAAChatModelAllowList?, _ profile: String) -> [String] {
            LAAChatModelCatalog.choices(providers, visibility: ModelVisibility(), runningModel: nil, runningProvider: nil,
                                        allowed: allowed, profile: profile).map(\.model)
        }
        let employee = shown(lineup, "laa-cto")
        XCTAssertEqual(employee.filter { $0.hasPrefix("gpt") }, ["gpt-6.2-sol"])
        XCTAssertFalse(employee.contains { $0.contains("uncensored") })
        XCTAssertTrue(employee.contains("claude-opus-5-5[1m]"), "matched without [1m], sent with it")
        XCTAssertTrue(shown(lineup, "laa-monet-uncensored").contains("deepseek-v4-1-flash-1017-uncensored"))
        XCTAssertFalse(shown(nil, "laa-cto").contains { $0.hasSuffix("-900k") || $0.contains("uncensored") },
                       "with no lineup kept, these two rules still hold")
    }

    /// The lineup read last is kept on the device for when the Bridge cannot
    /// be read; nothing kept means no filter.
    @MainActor func testTheLineupIsKeptOnTheDevice() throws {
        let suite = "laa.test.lineup.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite); LAAChatModelAllowList.resetForTesting() }
        LAAChatModelAllowList.resetForTesting()
        XCTAssertNil(LAAChatModelAllowList.current(defaults))
        let options = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(#"""
        {"profiles":[{"id":"sol-high","label":"GPT-6.2 Sol","provider":"codex","model":"gpt-6.2-sol","effort":"high","fast":true}],
         "defaultProfile":"sol-high","defaultMode":"bypass"}
        """#.utf8))
        LAAChatModelAllowList.record(options, defaults: defaults)
        LAAChatModelAllowList.resetForTesting()
        XCTAssertEqual(LAAChatModelAllowList.current(defaults)?.keys, ["gpt-6-2-sol"], "read back from the device after a restart")
        // An empty catalog does not replace the kept lineup.
        LAAChatModelAllowList.record(try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(#"{"profiles":[],"defaultProfile":null,"defaultMode":null}"#.utf8)),
                                     defaults: defaults)
        XCTAssertEqual(LAAChatModelAllowList.current(defaults)?.keys, ["gpt-6-2-sol"])
    }

    func testChatLocksSayWhy() {
        let one = LAAChatModelCatalog.Choice(model: "dots", provider: "custom", providerName: "Dots", label: "Dots",
                                             reasoning: false, current: true)
        typealias C = LAAChatModelCatalog
        XCTAssertEqual(C.modelLock(sessionID: nil, connected: true, phase: .ready([one, one]), switching: false),
                       "会話を始めると変更できます。")
        XCTAssertEqual(C.modelLock(sessionID: "a", connected: false, phase: .idle, switching: false), "Hermesに接続していません。")
        XCTAssertEqual(C.modelLock(sessionID: "a", connected: true, phase: .failed, switching: false),
                       "モデルの一覧を読み取れませんでした。")
        XCTAssertEqual(C.modelLock(sessionID: "a", connected: true, phase: .ready([one]), switching: false),
                       "この社員で選べるモデルはこれだけです。")
        XCTAssertEqual(C.modelLock(sessionID: "a", connected: true, phase: .ready([]), switching: false), "選べるモデルがありません。")
        XCTAssertNil(C.modelLock(sessionID: "a", connected: true, phase: .ready([one, one]), switching: false))
        XCTAssertEqual(C.effortLock(sessionID: "a", connected: true, current: one, writing: false),
                       "このモデルは推論の強さを変えられません。")
        XCTAssertNil(C.effortLock(sessionID: "a", connected: true, current: nil, writing: false))
        XCTAssertEqual(C.efforts(current: "minimal"), LAAEffort.order + ["minimal"], "a reported level outside the five is listed")
        XCTAssertEqual(C.efforts(current: nil), LAAEffort.order)
    }

    func testStandingIsMarbleByStepWithMythosTheStrongest() {
        XCTAssertEqual(LAAModelRank.of("claude-mythos-5-2").step, .model)
        // Fable left the lineup (owner, 2026-11-23): an old chat on it reads plain.
        XCTAssertEqual(LAAModelRank.of("claude-fable-5-2").step, .plain)
        XCTAssertEqual(LAAModelRank.of("gpt-6.2-astra").step, .model)
        XCTAssertEqual(LAAModelRank.of("claude-opus-5-5").step, .plain, "owner, 2026-11-14 22:00: Opus is plain glass")
        XCTAssertEqual(LAAModelRank.of("gpt-6.1-sol").step, .plain)
        XCTAssertEqual(LAAModelRank.of("deepseek-v4.1-flash").step, .plain)
        XCTAssertEqual(LAAModelRank.of(nil).step, .plain)
        // Gemini 4 Neon wears the model step in the house 青緑 (2026-11-23); Hydrogen is plain.
        XCTAssertEqual(LAAModelRank.of("gemini-4-neon"), .neon)
        XCTAssertEqual(LAAModelRank.of("Gemini 4 Neon"), .neon)
        XCTAssertEqual(LAAModelRank.of("gemini-4-neon").step, .model)
        XCTAssertEqual(LAAModelRank.neon.tone, .neon)
        XCTAssertEqual(LAAModelRank.of("gemini-4-hydrogen").step, .plain)
        XCTAssertNotEqual(LAAVeinTone.neon.tokens, LAAVeinTone.mythos.tokens, "Neon reads apart from Mythos")
        XCTAssertGreaterThan(LAASelectionStyle(tone: .mythos, step: .model).intensity,
                             LAASelectionStyle(tone: .neon, step: .model).intensity, "Mythos stays the strongest")
        XCTAssertEqual(LAAEffort.step("medium"), .plain)
        XCTAssertEqual(LAAEffort.step("high"), .plain, "High and below stay plain")
        XCTAssertEqual(LAAEffort.step("xhigh"), .xhigh)
        XCTAssertEqual(LAAEffort.step("max"), .max)
        XCTAssertEqual(LAAEffort.step("ultracode"), .ultracode)
        XCTAssertEqual(LAAEffort.name("ultracode"), "Ultra Code")
        XCTAssertEqual(LAAModelRank.mythos.tone, .mythos)
        XCTAssertEqual(LAAModelRank.astra.tone, .astra)
        XCTAssertEqual(LAAModelRank.none.tone, .stone)
        // Mythos > Astra = Neon; XHigh < Max < Ultra Code (appSelection).
        let mythos = LAASelectionStyle(tone: .mythos, step: .model)
        let astra = LAASelectionStyle(tone: .astra, step: .model), neon = LAASelectionStyle(tone: .neon, step: .model)
        XCTAssertGreaterThan(mythos.intensity, astra.intensity)
        XCTAssertEqual(astra.intensity, neon.intensity)
        let xhigh = LAASelectionStyle(tone: .stone, step: .xhigh), max = LAASelectionStyle(tone: .stone, step: .max)
        let ultra = LAASelectionStyle(tone: .stone, step: .ultracode)
        XCTAssertLessThan(xhigh.intensity, max.intensity)
        XCTAssertLessThan(max.intensity, ultra.intensity)
        XCTAssertLessThan(ultra.tileSize.width, max.tileSize.width, "the higher step is denser")
        XCTAssertLessThanOrEqual(max.tileSize.width, xhigh.tileSize.width)
        XCTAssertTrue(LAASelectionStyle(tone: .mythos, step: .plain).isPlain)
        for dark in [false, true] {
            XCTAssertEqual(LAAMarbleLook(step: .plain).veinOpacity(dark: dark), 0, "plain glass holds no vein")
            XCTAssertEqual(LAAMarbleLook(step: .plain).glowOpacity(dark: dark), 0)
            XCTAssertGreaterThan(mythos.lightOpacity(dark: dark), astra.lightOpacity(dark: dark))
            XCTAssertGreaterThan(ultra.hairOpacity(dark: dark), xhigh.hairOpacity(dark: dark))
            XCTAssertLessThanOrEqual(ultra.veinOpacity(LAAAppSelectionTokens.mainOpacity, dark: dark), 1)
        }
    }

    /// The label band reaches the chevron and drops the vein under it
    /// (design review 2026-11-15).
    func testTheLabelBandCoversTheChevron() {
        let band = LAAMarble.labelBand(width: 120)
        XCTAssertEqual(band.locations.count, band.opacities.count)
        XCTAssertEqual(band.locations, band.locations.sorted())
        let chevron = Double((120 - 16) / 120.0)
        let index = band.locations.lastIndex { $0 <= chevron } ?? 0
        XCTAssertEqual(band.opacities[index], LAAAppSelectionTokens.labelBandChevron)
        XCTAssertLessThanOrEqual(LAAMarble.driftFrameRate, 24)
    }

    @MainActor
    func testUltraCodeCapsuleKeepsItsRankedStepOutsideTheFiveGeneralEfforts() {
        let capsule = LAAEffortCapsule(effort: "ultracode")
        XCTAssertEqual(capsule.ranked, "ultracode")
        XCTAssertEqual(LAAEffort.step(capsule.ranked), .ultracode)
        XCTAssertFalse(LAAEffort.order.contains("ultracode"))
        XCTAssertNil(LAAEffortCapsule(effort: "unknown").ranked)
    }

    func testAnAppliedChangeSpreadsTheVeinsOnceFromTheLeadingEnd() {
        let d = LAAAppSelectionTokens.selectionSeconds
        let start = LAAMarbleLook(step: .max, elapsed: 0, duration: d)
        let middle = LAAMarbleLook(step: .max, elapsed: d * 0.4, duration: d)
        let end = LAAMarbleLook(step: .max, elapsed: d, duration: d)
        XCTAssertLessThan(start.front!, 0, "the veins spread from beyond the leading end")
        XCTAssertGreaterThan(middle.front!, start.front!)
        XCTAssertEqual(middle.lightAt, middle.front!, "the light rides the front")
        XCTAssertNil(end.front, "once over, every vein shows")
        XCTAssertEqual(end.lightAt, LAAMarble.restLight, "and the light rests")
        XCTAssertEqual(LAAMarbleLook(step: .plain, elapsed: d * 0.4, duration: d).glowOpacity(dark: true), 0,
                       "plain glass holds no light, not even in the front")
        XCTAssertGreaterThan(LAACeremony.duration(rank: .mythos), LAACeremony.duration(rank: .none), "Mythos takes the slow time")
        XCTAssertLessThanOrEqual(LAACeremony.duration(rank: .mythos), LAACeremony.slow)
    }

    /// The capsules wrap whole: a row too narrow for both puts the effort on
    /// the next line rather than cutting the model's name (owner, 2026-11-14).
    func testCapsulesWrapWholeAndTheComposerGivesThemALine() {
        XCTAssertEqual(LAAWrapRow.lines([180, 110, 64], available: nil, spacing: 8), [0, 0, 0])
        XCTAssertEqual(LAAWrapRow.lines([180, 110, 64], available: 340, spacing: 8), [0, 0, 1])
        XCTAssertEqual(LAAWrapRow.lines([180, 110, 64], available: 250, spacing: 8), [0, 1, 1])
        XCTAssertEqual(LAAWrapRow.lines([300, 110], available: 250, spacing: 8), [0, 1], "a capsule wider than the row keeps a line")
        typealias Row = LAAComposerControlsRow
        XCTAssertTrue(Row.oneLine(lead: 36, middle: 220, trail: 80, available: 400, spacing: 8))
        XCTAssertFalse(Row.oneLine(lead: 36, middle: 340, trail: 80, available: 400, spacing: 8))
        XCTAssertTrue(Row.oneLine(lead: 36, middle: 340, trail: 80, available: nil, spacing: 8))
    }

    /// Gemini (Google AI Pro via Antigravity) and the GPT API in Work's menu
    /// (2026-11-23), under their own headings, Neon and Helium by name.
    func testWorkOffersGeminiAndTheGPTAPIUnderTheirRoutes() {
        let options = LAAWorkSessionOptions(profiles: [
            profile("opus-high", "claude", "claude-opus-5-5", "Claude Opus 5.5", "high"),
            profile("neon-high", "antigravity", "gemini-4-neon", "Gemini 4 Neon", "high"),
            profile("neon-low", "antigravity", "gemini-4-neon", "Gemini 4 Neon", "low"),
            profile("helium-xhigh", "antigravity", "gemini-helium", "Gemini Helium", "xhigh"),
            profile("gpt-api-high", "hermes-openai-api", "openai-api:gpt-5.5", "GPT-5.5（API）", "high"),
            profile("opus-api-high", "hermes-claude-api", "anthropic:claude-opus-5-5", "Claude Opus 5.5（API）", "high"),
        ], defaultProfile: "opus-high", defaultMode: "bypass")
        let models = LAAWorkModelSelection.models(options)
        XCTAssertEqual(models.map(\.label), ["Opus 5.5", "Gemini 4 Neon", "Gemini Helium", "GPT-5.5（API）", "Opus 5.5（API）"])
        XCTAssertEqual(models[1].efforts, ["low", "high"])
        XCTAssertEqual(LAAWorkModelSelection.providers(models).map(\.name), ["Claude", "Antigravity", "GPT API", "Claude API"])
        XCTAssertEqual(LAAModelFace.face(model: "gemini-4-hydrogen", provider: "antigravity"), .gemini)
        XCTAssertEqual(LAAModelFace.face(model: "claude-opus-5-5", provider: "antigravity"), .claude)
        XCTAssertEqual(LAAModelFace.face(model: "claude-sonnet-5-5", provider: "antigravity"), .claude)
        XCTAssertEqual(LAAModelFace.face(model: "gpt-oss-120b-medium", provider: "antigravity"), .gpt(.other))
        XCTAssertEqual(LAAModelFace.face(model: "openai-api:o3", provider: "hermes-openai-api"), .gpt(.other))
        XCTAssertEqual(LAAWorkSessionStyle.displayModel("gpt-oss-120b-medium"), "GPT-OSS 120B")
    }

    /// Hermes' providers for Gemini (`laa-agy`), the GPT API (`gpt-api`) and
    /// the Claude API (`claude-api`) read as LAA names them; Gemini offers Low
    /// to XHigh, and Muse and Dots (no Chat model since the contractors left
    /// Chat on 2026-11-26) are offered to no one.
    func testChatReadsGeminiAndTheAPIsAndKeepsMuseAndDotsToTheirEmployees() {
        let providers = [
            ProviderInfo(name: "laa-agy", models: [
                ModelInfo(id: "gemini-4-neon", label: nil, reasoningCapable: true),
                ModelInfo(id: "gemini-helium", label: nil, reasoningCapable: true)], displayName: "laa-agy"),
            ProviderInfo(name: "gpt-api", models: [ModelInfo(id: "gpt-5.5", label: nil, reasoningCapable: true),
                                                   ModelInfo(id: "o3", label: nil, reasoningCapable: true)], displayName: "GPT API"),
            ProviderInfo(name: "claude-api", models: [ModelInfo(id: "claude-opus-5-5", label: nil, reasoningCapable: true)],
                         displayName: "Claude API"),
            ProviderInfo(name: "custom:laa-dots", models: [ModelInfo(id: "dots", label: "Dots", reasoningCapable: false)]),
            ProviderInfo(name: "custom:laa-muse", models: [ModelInfo(id: "muse", label: "Muse", reasoningCapable: false)]),
        ]
        let choices = LAAChatModelCatalog.choices(providers, visibility: ModelVisibility(), runningModel: nil, runningProvider: nil)
        XCTAssertEqual(choices.map(\.label), ["Gemini 4 Neon", "Gemini 4 Helium", "GPT 5.5", "o3", "Opus 5.5"])
        XCTAssertEqual(LAAChatModelCatalog.sections(choices).map(\.name), ["Gemini", "GPT API", "Claude API"])
        // The dedicated employee still sees its own model.
        let dots = LAAChatModelCatalog.choices(providers, visibility: ModelVisibility(), runningModel: "dots", runningProvider: "custom:laa-dots")
        XCTAssertEqual(dots.filter(\.current).map(\.model), ["dots"])
        XCTAssertFalse(dots.contains { $0.model == "muse" })
        XCTAssertEqual(LAAChatModelCatalog.efforts(current: "high", model: "gemini-4-neon", provider: "antigravity"),
                       ["low", "medium", "high", "xhigh"])
        XCTAssertEqual(LAAChatModelCatalog.efforts(current: "max", model: "gemini-4-neon"), ["low", "medium", "high", "xhigh"],
                       "Max is forbidden and never listed")
        XCTAssertEqual(LAAModelCapsule.readableName("gemini-4-neon-high"), "Gemini 4 Neon")
        XCTAssertEqual(LAAModelCapsule.readableName("openai-api:gpt-5.4-mini"), "GPT 5.4 Mini")
        XCTAssertEqual(LAAModelCapsule.readableName("gpt-6.1-sol"), "GPT 6.1 Sol")
        XCTAssertEqual(LAAModelCapsule.displayName(model: "anthropic:claude-opus-5-5", provider: "hermes-claude-api"), "Claude Opus 5.5")
        XCTAssertEqual(LAAModelDisplay.name("openai-api:gpt-5.5"), "GPT-5.5")
        XCTAssertEqual(LAAModelDisplay.name("gemini-4-neon"), "Gemini 4 Neon")
    }

    func testCapsuleNamesAreWholeAndBeginWithTheirMaker() {
        XCTAssertEqual(LAAModelCapsule.text(model: "claude-mythos-5-2", provider: "claude", name: nil, current: true),
                       "Claude Mythos 5.2")
        XCTAssertEqual(LAAModelCapsule.text(model: "claude-opus-5-5", provider: "claude", name: "Opus 5.5", current: true),
                       "Claude Opus 5.5", "a short table label gets its maker")
        XCTAssertEqual(LAAModelCapsule.text(model: "gpt-6-astra", provider: "openai-codex", name: "GPT 6 Astra", current: true),
                       "GPT 6 Astra")
        XCTAssertEqual(LAAModelCapsule.text(model: nil, provider: nil, name: nil, current: false), "不明")
        XCTAssertEqual(LAAModelCapsule.text(model: "gemini-4-neon", provider: "antigravity", name: nil, current: false),
                       "Gemini 4 Neon", "stale values keep the clean model name; only the live finish is withheld")
        XCTAssertEqual(LAAModelCapsule.text(model: nil, provider: nil, name: "モデルを選択", current: true), "モデルを選択")
        XCTAssertEqual(LAAModelCapsule.displayName(model: "laa-monet-local", provider: "claude"), "Claude")
        XCTAssertEqual(LAAModelCapsule.displayName(model: "gpt-6.1-sol", provider: "codex"), "GPT 6.1 Sol")
        XCTAssertEqual(LAAModelCapsule.displayName(model: #"["opencode-go","deepseek-v4.1-flash"]"#, provider: "dsh"),
                       "DeepSeek V4.1 Flash")
        XCTAssertEqual(LAAModelCapsule.displayName(model: "deepseek-v4.1-pro", provider: "dsh"), "DeepSeek V4.1 Pro",
                       "each DeepSeek model by its own name")
        XCTAssertNil(LAAModelCapsule.readableName("laa-monet-local"))
        XCTAssertEqual(LAAModelCapsule.readableName("claude-opus-5-5[1m]"), "Opus 5.5", "the 1M route reads as its model")
        XCTAssertEqual(LAAModelCapsule.displayName(model: "claude-opus-5-5[1m]", provider: "claude"), "Claude Opus 5.5")
    }

    /// Regression for iOS 0x8BADF00D watchdog crash (2026-11-29 15:27 JST, build 2611291446):
    /// inline Swift Regex literals in model-display helpers compiled bytecode repeatedly on the
    /// main thread inside LAAModelEffortPickers.body. Pure string parsing must stay exact and sub-millisecond.
    func testModelDisplayAndAllowListParsersStayExactAndFastWithoutRegexCompile() {
        XCTAssertEqual(LAAWorkSessionStyle.displayModel("claude-opus-4-8"), "Opus 4.8")
        XCTAssertEqual(LAAWorkSessionStyle.displayModel("claude-sonnet-4-5-20250929"), "Sonnet 4.5")
        XCTAssertEqual(LAAWorkSessionStyle.displayModel("claude-mythos-5-2"), "Mythos 5.2")
        XCTAssertEqual(LAAWorkSessionStyle.displayModel("gpt-oss-120b-medium"), "GPT-OSS 120B")
        XCTAssertEqual(LAAModelCapsule.readableName("claude-opus-4-8-20260101"), "Opus 4.8")
        XCTAssertEqual(LAAModelCapsule.readableName("gpt-6.2-sol"), "GPT 6.2 Sol")
        XCTAssertEqual(LAAModelCapsule.readableName("gpt-5.4-mini"), "GPT 5.4 Mini")
        XCTAssertEqual(LAAModelCapsule.readableName("o3"), "o3")
        XCTAssertEqual(LAAModelCapsule.readableName("o4-mini"), "o4 Mini")
        XCTAssertEqual(LAAModelCapsule.readableName("gemini-4-neon-xhigh"), "Gemini 4 Neon")
        XCTAssertEqual(LAAModelCapsule.readableName("swe-2-1-medium"), "SWE-2.1")
        XCTAssertEqual(LAAModelCapsule.readableName("swe-2-high"), "SWE-2")
        XCTAssertEqual(LAAModelDisplay.name("swe-2-1-medium"), "SWE-2.1")
        XCTAssertEqual(LAAChatModelAllowList.key("claude-sonnet-5-5-20261001"), "claude-sonnet-5-5")

        let samples = [
            "claude-opus-5-5", "claude-sonnet-5-5", "claude-mythos-5-2", "claude-opus-4-8-20260101",
            "gpt-6.2-sol", "gpt-oss-120b-medium", "o4-mini", "gemini-4-neon-high", "swe-2-1-medium",
        ]
        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<2_000 {
            for sample in samples {
                _ = LAAWorkSessionStyle.displayModel(sample)
                _ = LAAModelCapsule.readableName(sample)
                _ = LAAModelDisplay.name(sample)
                _ = LAAChatModelAllowList.key(sample)
            }
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertLessThan(elapsed, 1.0, "model display formatting must stay far below the 5s iOS watchdog limit")
    }

    func testModelFilterHidesRegularKimiAndLegacySWE2AndFormatsKimiQwenLocal() throws {
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy("kimi-k2.5"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy("[\"openrouter\",\"moonshotai/kimi-k2.5\"]"))
        // 2026-12-07: Refuseless retired; all Kimi cloud models (including abliterated) are hidden by policy.
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy("kimi-k2.5-abliterated"))
        // 2026-12-14: Devin (swe-*) and Mac mini Local LLM (pi-local / qwen3.5:*) are hidden by policy.
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy("swe-2"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy("swe-2-high"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy("swe-2.1"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy("swe-2-1-medium"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: "devin-pro", provider: "devin"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: "qwen3.5:4b", provider: "pi-local"))

        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy("qwen3:4b"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy("local-qwen-4b"))
        XCTAssertFalse(LAAModelFilter.isHiddenByPolicy("laa-colab-open-llm"))

        XCTAssertEqual(LAAModelCapsule.readableName("kimi-k2.5-abliterated-fast"), "Kimi K2.5 Abliterated")
        XCTAssertEqual(LAAModelCapsule.readableName("laa-colab-open-llm"), "Gemma 4 26B-A4B Abliterated")
        XCTAssertEqual(LAAModelCapsule.readableName("qwen3-coder-plus"), "Qwen3 Coder Plus")
        XCTAssertEqual(LAAModelCapsule.readableName("local-qwen3-coder"), "Local Qwen3 Coder")

        XCTAssertEqual(LAAHarness.work("pi-local")?.kind, .pi)
        XCTAssertEqual(LAAHarness.work("pi-colab-llm")?.kind, .pi)
        XCTAssertEqual(LAAHarness.work("pi-refuseless")?.kind, .pi)
        XCTAssertEqual(LAAHarness.work("local")?.kind, .pi)
        XCTAssertTrue(LAAHarness.metered(workProvider: "pi-refuseless"))
        XCTAssertFalse(LAAHarness.metered(workProvider: "pi-colab-llm"))

        let claudeHarness = try XCTUnwrap(LAAHarness.work("claude"))
        let piGeminiHarness = try XCTUnwrap(LAAHarness.work("pi-gemini-api"))
        let piColabHarness = try XCTUnwrap(LAAHarness.work("pi-colab-llm"))

        XCTAssertEqual(
            LAAModelPickerCategorizer.category(
                harness: piColabHarness,
                model: "laa-colab-open-llm",
                provider: "pi-colab-llm",
                metered: false
            ),
            .uncensoredLocal
        )
        XCTAssertEqual(LAAModelPickerCategory.Kind.uncensoredLocal.heading, "無検閲")

        XCTAssertEqual(
            LAAModelPickerCategorizer.category(
                harness: claudeHarness,
                model: "claude-opus-5-5",
                provider: "claude",
                metered: false
            ),
            .mainSubscription
        )
        XCTAssertEqual(
            LAAModelPickerCategorizer.category(
                harness: piGeminiHarness,
                model: "gemini-4-neon",
                provider: "pi-gemini-api",
                metered: true
            ),
            .piAndApi
        )

        // Pi + ChatGPT Pro OAuth subscription models are active in Pi (2026-12-12) for both Work and Chat.
        let piWorkHarness = try XCTUnwrap(LAAHarness.work("pi"))
        let piChatHarness = LAAHarness.chat(provider: "laa-pi")
        for gptModel in ["gpt-6.3-astra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.1-terra"] {
            XCTAssertEqual(
                LAAModelPickerCategorizer.category(
                    harness: piWorkHarness,
                    model: gptModel,
                    provider: "pi",
                    metered: false
                ),
                .piAndApi
            )
            XCTAssertEqual(
                LAAModelPickerCategorizer.category(
                    harness: piChatHarness,
                    model: gptModel,
                    provider: "laa-pi",
                    metered: false
                ),
                .piAndApi
            )
        }

        // Chat allowlist filters laa-pi to ChatGPT Pro subscription routes while Usage & Widget include ChatGPT Pro.
        let chatAllow = LAAChatModelAllowList(
            keys: ["claude-opus-5-5", "gpt-6-3-astra", "gpt-6-2-astra", "gpt-6-2-sol", "gpt-6-1-terra"],
            providerModels: ["laa-pi": ["gpt-6-3-astra", "gpt-6-2-astra", "gpt-6-2-sol", "gpt-6-1-terra"]]
        )
        XCTAssertTrue(chatAllow.allows("gpt-6.3-astra", provider: "laa-pi"))
        XCTAssertTrue(chatAllow.allows("gpt-6.2-astra", provider: "laa-pi"))
        XCTAssertTrue(chatAllow.allows("gpt-6.2-sol", provider: "laa-pi"))
        XCTAssertTrue(chatAllow.allows("gpt-6.1-terra", provider: "laa-pi"))
        XCTAssertFalse(chatAllow.allows("claude-opus-5-5", provider: "laa-pi"))
        XCTAssertTrue(chatAllow.allows("claude-opus-5-5", provider: "claude-subscription-directsdk-experimental"))

        // When options.chat.models is present, Session-only profiles never leak into LAAChatModelAllowList.keys.
        let chatScopedOptions = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(#"""
        {"profiles":[
          {"id":"swe-high","label":"SWE-2.1","provider":"devin","model":"swe-2.1","effort":"high","fast":false},
          {"id":"neon-high","label":"Gemini 4 Neon","provider":"antigravity","model":"gemini-4-neon","effort":"high","fast":false}
        ],"defaultProfile":"neon-high","defaultMode":"bypass",
         "chat":{"models":[{"chatProvider":"laa-agy","chatModel":"gemini-4-neon","efforts":["high","xhigh"]}]}}
        """#.utf8))
        let chatScopedAllow = try XCTUnwrap(LAAChatModelAllowList(options: chatScopedOptions))
        XCTAssertTrue(chatScopedAllow.allows("gemini-4-neon", provider: "laa-agy"))
        XCTAssertFalse(chatScopedAllow.allows("swe-2.1"))
        XCTAssertFalse(chatScopedAllow.allows("swe-2.1", provider: "devin"))
        XCTAssertTrue(LAAWidgetUsageBuilder.cardSlots.contains { $0.provider == "codex" && $0.name == "ChatGPT Pro" && !$0.isOnHold })
        XCTAssertTrue(LAAWidgetUsageBuilder.widgetSlots.contains { $0.provider == "codex" && $0.name == "ChatGPT Pro" })
    }

    func testSessionHarnessResolutionAndUncensoredDistinction() throws {
        XCTAssertEqual(LAAHarness.hermes.kind, .hermes)
        XCTAssertEqual(LAAHarness.work("pi-refuseless")?.kind, .pi)
        XCTAssertEqual(LAAHarness.work("pi-local")?.kind, .pi)
        XCTAssertEqual(LAAHarness.work("ollama-local")?.kind, .pi)
        XCTAssertEqual(LAAHarness.work("opencode-go")?.kind, .dsh)
        XCTAssertEqual(LAAHarness.work("dsh-refuseless")?.kind, .dshOrchestrator)
        XCTAssertEqual(LAAHarness.work("agy")?.kind, .antigravity)
        XCTAssertEqual(LAAHarness.work("swe-2.1")?.kind, .devin)
        XCTAssertEqual(LAAHarness.work("hermes")?.kind, .hermes)
        XCTAssertEqual(LAAHarness.chat(provider: "laa-pi").kind, .hermes)
        XCTAssertEqual(LAAHarness.chat(provider: "laa-agy").kind, .hermes)
        XCTAssertEqual(LAAHarness.chat(provider: "pi-local").kind, .hermes)

        func makeSession(harness: String?, observedProvider: String?, requestedProvider: String?) throws -> LAAWorkSession {
            var json: [String: Any] = [
                "id": "s1",
                "name": "Session",
                "nameSource": "owner",
                "requestId": "req-1",
                "workspaceId": "ws-1",
                "profile": "p1",
                "phase": "running",
                "createdAt": "2026-12-01T00:00:00Z",
                "updatedAt": "2026-12-01T00:00:00Z",
                "events": ["lastSeq": 1, "oldestSeq": 1, "cursor": "c"],
            ]
            if let harness { json["harness"] = harness }
            if let observedProvider {
                json["observed"] = ["provider": observedProvider, "model": "m", "effort": "high"]
            } else {
                json["observed"] = NSNull()
            }
            if let requestedProvider {
                json["requested"] = ["provider": requestedProvider, "model": "m", "effort": "high"]
            }
            return try JSONDecoder().decode(LAAWorkSession.self, from: JSONSerialization.data(withJSONObject: json))
        }

        // Prefers non-empty session.harness -> profile harness prefix -> observed?.provider -> requested?.provider
        func makeProfileSession(profile: String, harness: String?, observedProvider: String?, requestedProvider: String?) throws -> LAAWorkSession {
            var json: [String: Any] = [
                "id": "s2",
                "name": "Pi Session",
                "nameSource": "owner",
                "requestId": "req-2",
                "workspaceId": "ws-1",
                "profile": profile,
                "phase": "running",
                "createdAt": "2026-12-01T00:00:00Z",
                "updatedAt": "2026-12-01T00:00:00Z",
                "events": ["lastSeq": 1, "oldestSeq": 1, "cursor": "c"],
            ]
            if let harness { json["harness"] = harness }
            if let observedProvider {
                json["observed"] = ["provider": observedProvider, "model": "m", "effort": "high"]
            } else {
                json["observed"] = NSNull()
            }
            if let requestedProvider {
                json["requested"] = ["provider": requestedProvider, "model": "m", "effort": "high"]
            }
            return try JSONDecoder().decode(LAAWorkSession.self, from: JSONSerialization.data(withJSONObject: json))
        }
        XCTAssertEqual(
            LAAHarness.sessionHarness(for: try makeProfileSession(profile: "pi-opus-high", harness: nil, observedProvider: "claude", requestedProvider: "claude"))?.kind,
            .pi
        )
        XCTAssertEqual(
            LAAHarness.sessionHarness(for: try makeSession(harness: "claude", observedProvider: "pi-local", requestedProvider: "codex"))?.kind,
            .claudeCode
        )
        XCTAssertEqual(
            LAAHarness.sessionHarness(for: try makeSession(harness: " ", observedProvider: "pi-refuseless", requestedProvider: "claude"))?.kind,
            .pi
        )
        XCTAssertEqual(
            LAAHarness.sessionHarness(for: try makeSession(harness: nil, observedProvider: nil, requestedProvider: "opencode-go"))?.kind,
            .dsh
        )

        // Uncensored distinction across Kimi, DeepSeek, Gemma (standard vs abliterated/uncensored)
        XCTAssertTrue(LAAModelFilter.isUncensored(model: "kimi-k2.5-abliterated", provider: "pi-refuseless"))
        XCTAssertFalse(LAAModelFilter.isUncensored(model: "kimi-k2.5", provider: "openrouter"))

        XCTAssertTrue(LAAModelFilter.isUncensored(model: "deepseek-v4-1-flash-1017-uncensored", provider: "laa-dsh"))
        XCTAssertTrue(LAAModelFilter.isUncensored(model: "deepseek-v4.1-flash", provider: "dsh-refuseless", harness: LAAHarness.work("dsh-refuseless")))
        XCTAssertFalse(LAAModelFilter.isUncensored(model: "deepseek-v4.1-flash", provider: "dsh", harness: LAAHarness.work("dsh")))

        XCTAssertTrue(LAAModelFilter.isUncensored(model: "gemma-3-27b-abliterated", provider: "pi-local"))
        XCTAssertTrue(LAAModelFilter.isUncensored(model: "laa-colab-open-llm", provider: "pi-colab-llm"))
        XCTAssertTrue(LAAModelFilter.isUncensored(model: "gemma-3-27b-it", provider: "pi-refuseless"))
        XCTAssertFalse(LAAModelFilter.isUncensored(model: "gemma-3-27b-it", provider: "pi-local"))

        XCTAssertTrue(LAAModelFilter.isUncensored(model: nil, provider: "laa-monet-uncensored"))
    }

    /// Owner 2026-12-04 regressions:
    /// 1) MiniMax M4 via Pi formats cleanly, carries non-confidential warning, and never becomes Work default.
    /// 2) Full Session -> Staff Chat model parity across all 18 active routes with per-provider efforts and zero duplicate provider leaks.
    /// 3) Staff Neon and all Hermes-hosted staff routes display Hermes icon consistently in picker and post-selection capsule.
    func testPiMiniMaxM4FullStaffParityAndHermesIconConsistency() throws {
        // 1. MiniMax M4 display naming (pure string parsing, no Regex)
        XCTAssertEqual(LAAModelCapsule.readableName("minimax-m4"), "MiniMax M4")
        XCTAssertEqual(LAAModelDisplay.name("minimax-m4"), "MiniMax M4")
        XCTAssertEqual(LAAWorkSessionStyle.displayModel("minimax-m4"), "MiniMax M4")

        // 2. Full 18-model Bridge options fixture mirroring live HQ models.json
        let json = #"""
        {"profiles":[
          {"id":"opus-medium","label":"Claude Opus 5.5","provider":"claude","model":"claude-opus-5-5","effort":"medium","fast":true,"billing":"Claude 定額"},
          {"id":"pi-minimax-m4-high","label":"MiniMax M4","provider":"pi-opencode-go","model":"minimax-m4","effort":"high","fast":false,"manual":true,"nonConfidential":true,"billing":"OpenCode Go 定額 · Pi（手動・非機密専用）"},
          {"id":"pi-minimax-m4-max","label":"MiniMax M4","provider":"pi-opencode-go","model":"minimax-m4","effort":"max","fast":false,"manual":true,"nonConfidential":true,"billing":"OpenCode Go 定額 · Pi（手動・非機密専用）"}
        ],"defaultProfile":"opus-medium","defaultMode":"bypass",
         "chat":{"models":[
           {"chatProvider":"claude-subscription-directsdk-experimental","chatModel":"claude-opus-5-5","efforts":["medium","high","xhigh","max"],"billing":"Claude 定額"},
           {"chatProvider":"claude-subscription-directsdk-experimental","chatModel":"claude-mythos-5-2","efforts":["high","xhigh","max"],"billing":"Claude 定額","manual":true},
           {"chatProvider":"claude-subscription-directsdk-experimental","chatModel":"claude-sonnet-5-5","efforts":["medium","high"],"billing":"Claude 定額"},
           {"chatProvider":"laa-pi","chatModel":"gpt-6.2-astra","efforts":["high","xhigh","max"],"billing":"ChatGPT 定額 · Pi","manual":true},
           {"chatProvider":"laa-pi","chatModel":"gpt-6.2-sol","efforts":["medium","high","xhigh"],"billing":"ChatGPT 定額 · Pi","manual":true},
           {"chatProvider":"laa-pi","chatModel":"gpt-6.1-terra","efforts":["high","xhigh","max"],"billing":"ChatGPT 定額 · Pi","manual":true},
           {"chatProvider":"laa-pi","chatModel":"claude-opus-5-5","efforts":["medium"],"billing":"Claude APIクレジット（12-13期限）","metered":true,"manual":true},
           {"chatProvider":"laa-pi","chatModel":"claude-mythos-5-2","efforts":["high","xhigh","max"],"billing":"Claude APIクレジット（12-13期限）","metered":true,"manual":true},
           {"chatProvider":"laa-pi","chatModel":"gemini-4-neon","efforts":["high"],"billing":"Gemini API（月上限解除・自動チャージOFF）","metered":true,"manual":true},
           {"chatProvider":"laa-pi","chatModel":"gemini-helium","efforts":["high"],"billing":"Gemini API（月上限解除・自動チャージOFF）","metered":true,"manual":true},
           {"chatProvider":"laa-pi","chatModel":"deepseek-v4.1-flash","efforts":["high","max"],"billing":"OpenCode Go 定額 · Pi（手動・非機密専用）","manual":true,"nonConfidential":true},
           {"chatProvider":"laa-pi","chatModel":"minimax-m4","efforts":["high","xhigh","max"],"billing":"OpenCode Go 定額 · Pi（手動・非機密専用）","manual":true,"nonConfidential":true},
           {"chatProvider":"laa-pi","chatModel":"kimi-k3.1-pro-abliterated","efforts":["high"],"billing":"Refuseless 従量 · Pi（Abliterated）","metered":true,"manual":true,"uncensored":true},
           {"chatProvider":"laa-pi","chatModel":"laa-colab-open-llm","efforts":["medium","high"],"billing":"Colab L4 · Pi（無検閲 / Mildly Routine）","manual":true,"uncensored":true},
           {"chatProvider":"laa-devin","chatModel":"swe-2-1-medium","efforts":["high","xhigh","max"],"billing":"Devin Pro（12-08まで無料）","manual":true},
           {"chatProvider":"laa-agy","chatModel":"gemini-4-neon","efforts":["high","xhigh"],"billing":"Pro優先 → Ultra · 開始時固定"},
           {"chatProvider":"laa-agy","chatModel":"gemini-4-carbon","efforts":["low","medium","high"],"billing":"Pro優先 → Ultra · 開始時固定"},
           {"chatProvider":"laa-agy","chatModel":"gemini-helium","efforts":["low","medium","high","xhigh"],"billing":"Pro優先 → Ultra · 開始時固定"},
           {"chatProvider":"laa-agy","chatModel":"claude-opus-5-5","efforts":["low","medium","high"],"billing":"Pro優先 → Ultra · Claude & GPT別枠"}
         ]}}
        """#
        let options = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(json.utf8))
        // Pi MiniMax M4 is never chosen as Work Session initial default
        XCTAssertEqual(
            LAAWorkModelSelection.initialDefaultProfile(in: options, last: .init(profile: "pi-minimax-m4-high", fast: false)).profile,
            "opus-medium"
        )
        let allow = try XCTUnwrap(LAAChatModelAllowList(options: options))
        // Per-provider efforts keep the 3 Claude Opus routes distinct
        XCTAssertEqual(LAAChatModelCatalog.efforts(current: "medium", model: "claude-opus-5-5[1m]", provider: "claude-subscription-directsdk-experimental", table: allow), ["medium", "high", "xhigh"])
        XCTAssertEqual(LAAChatModelCatalog.efforts(current: "medium", model: "claude-opus-5-5", provider: "laa-agy", table: allow), ["low", "medium", "high"])
        XCTAssertEqual(LAAChatModelCatalog.efforts(current: "medium", model: "claude-opus-5-5", provider: "laa-pi", table: allow), ["medium"])
        XCTAssertEqual(LAAChatModelCatalog.efforts(current: "high", model: "gemini-4-carbon", provider: "laa-agy", table: allow), ["low", "medium", "high"])
        XCTAssertEqual(LAAChatModelCatalog.efforts(current: "high", model: "gemini-4-carbon", provider: "laa-agy", table: nil), ["low", "medium", "high"])
        XCTAssertEqual(LAAChatModelCatalog.efforts(current: "high", model: "gemini-4-neon", provider: "laa-agy", table: nil), ["low", "medium", "high", "xhigh"])
        XCTAssertNotNil(LAAChatModelCatalog.effortCeilingNote(model: "gemini-4-carbon"))
        XCTAssertNil(LAAChatModelCatalog.effortCeilingNote(model: "gemini-4-neon"))
        XCTAssertEqual(LAAChatModelCatalog.efforts(current: "high", model: "minimax-m4", provider: "laa-pi", table: allow), ["high", "xhigh"])

        // Live Hermes providers including legacy duplicate providers (openai-codex, claude-api, laa-dsh)
        func info(_ id: String) -> ModelInfo { ModelInfo(id: id, label: nil, reasoningCapable: true) }
        let providers = [
            ProviderInfo(name: "openai-codex", models: ["gpt-6.2-sol", "gpt-6.2-astra", "gpt-6.1-terra"].map(info)),
            ProviderInfo(name: "laa-agy", models: ["gemini-4-neon", "gemini-helium", "claude-opus-5-5"].map(info)),
            ProviderInfo(name: "laa-devin", models: ["swe-2-1-medium"].map(info)),
            ProviderInfo(name: "laa-dsh", models: ["deepseek-v4.1-flash", "deepseek-v4-1-flash-1017-uncensored"].map(info)),
            ProviderInfo(name: "laa-pi", models: [
                "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.1-terra", "kimi-k3.1-pro-abliterated",
                "deepseek-v4.1-flash", "minimax-m4", "gemini-4-neon", "gemini-helium",
                "claude-opus-5-5", "claude-mythos-5-2", "laa-colab-open-llm",
            ].map(info)),
            ProviderInfo(name: "claude-subscription-directsdk-experimental", models: ["claude-sonnet-5-5[1m]", "claude-opus-5-5[1m]"].map(info)),
            ProviderInfo(name: "claude-api", models: ["claude-opus-5-5", "claude-mythos-5-2"].map(info)),
        ]
        let choices = LAAChatModelCatalog.choices(
            providers,
            visibility: ModelVisibility(),
            runningModel: "gemini-4-neon",
            runningProvider: "laa-agy",
            allowed: allow,
            profile: "laa-monet"
        )
        XCTAssertEqual(choices.count, 15, "15 active non-retired non-uncensored models appear in regular Staff Chat (retired Refuseless Kimi & Devin SWE-2.1 hidden; uncensored Colab isolated to Monet Uncensored)")
        XCTAssertFalse(choices.contains { ["openai-codex", "claude-api", "laa-dsh", "laa-devin"].contains($0.provider) })
        XCTAssertFalse(choices.contains { $0.model == "kimi-k3.1-pro-abliterated" })
        XCTAssertFalse(choices.contains { $0.model == "laa-colab-open-llm" })
        XCTAssertFalse(choices.contains { $0.model == "swe-2-1-medium" })

        let snapshot = LAAChatModelCatalog.pickerSnapshot(
            choices: choices,
            runningHarness: LAAHarness.chat(provider: "laa-agy"),
            currentChoiceID: "laa-agy\u{1F}gemini-4-neon",
            identifier: "composer.runtime"
        ) { _ in }
        let activeItems = snapshot.categories.flatMap(\.items)
        // Owner 2026-12-20: On Hold section and items are completely removed from Model Selection,
        // explanatory subtitles are removed, and headings are `Antigravity` / `Pi`.
        XCTAssertEqual(activeItems.count, 13, "13 active non-held models stay in primary categories while OpenCode Go (DS1214, MiniMax M4) is dropped completely")
        XCTAssertEqual(snapshot.categories.map(\.title), ["Antigravity", "Pi"])
        XCTAssertTrue(activeItems.allSatisfy { $0.subtitle == nil })
        // 3. Every staff picker item (especially Staff Neon on laa-agy) displays Hermes icon — matching post-selection capsule
        for item in activeItems {
            XCTAssertEqual(item.harness.kind, .hermes, "Staff picker item \(item.id) must display Hermes icon")
        }
        let neonItem = try XCTUnwrap(activeItems.first { $0.provider == "laa-agy" && $0.model == "gemini-4-neon" })
        XCTAssertEqual(neonItem.harness.kind, .hermes)
        XCTAssertTrue(neonItem.isCurrent)

        let categoryByID = Dictionary(uniqueKeysWithValues: snapshot.categories.flatMap { cat in
            cat.items.map { ($0.id, cat.id) }
        })
        XCTAssertEqual(categoryByID["hermes|laa-agy\u{1F}gemini-4-neon"], LAAModelPickerCategory.Kind.mainSubscription.rawValue)
        XCTAssertEqual(categoryByID["hermes|laa-agy\u{1F}claude-opus-5-5"], LAAModelPickerCategory.Kind.mainSubscription.rawValue)
        XCTAssertEqual(categoryByID["hermes|laa-pi\u{1F}claude-opus-5-5"], LAAModelPickerCategory.Kind.piAndApi.rawValue)
        XCTAssertEqual(categoryByID["hermes|laa-pi\u{1F}gpt-6.2-astra"], LAAModelPickerCategory.Kind.piAndApi.rawValue)
        XCTAssertEqual(categoryByID["hermes|laa-pi\u{1F}gpt-6.2-sol"], LAAModelPickerCategory.Kind.piAndApi.rawValue)
        XCTAssertEqual(categoryByID["hermes|laa-pi\u{1F}gpt-6.1-terra"], LAAModelPickerCategory.Kind.piAndApi.rawValue)
        XCTAssertNil(categoryByID["hermes|laa-pi\u{1F}deepseek-v4.1-flash"])
        XCTAssertNil(categoryByID["hermes|laa-pi\u{1F}minimax-m4"])
        XCTAssertNil(categoryByID["hermes|laa-pi\u{1F}laa-colab-open-llm"])
        XCTAssertNil(categoryByID["hermes|laa-devin\u{1F}swe-2-1-medium"])

        let uncChoices = LAAChatModelCatalog.choices(
            providers,
            visibility: ModelVisibility(),
            runningModel: "gemini-4-neon",
            runningProvider: "laa-agy",
            allowed: allow,
            profile: "laa-monet-uncensored"
        )
        let uncSnapshot = LAAChatModelCatalog.pickerSnapshot(
            choices: uncChoices,
            runningHarness: LAAHarness.chat(provider: "laa-agy"),
            currentChoiceID: "laa-agy\u{1F}gemini-4-neon",
            identifier: "composer.runtime.uncensored"
        ) { _ in }
        let uncCategoryByID = Dictionary(uniqueKeysWithValues: uncSnapshot.categories.flatMap { cat in
            cat.items.map { ($0.id, cat.id) }
        })
        XCTAssertEqual(uncCategoryByID["hermes|laa-pi\u{1F}laa-colab-open-llm"], LAAModelPickerCategory.Kind.uncensoredLocal.rawValue)

        // Work Session harness icons stay distinct (Antigravity / Claude Code / Pi / Devin)
        XCTAssertEqual(LAAHarness.work("antigravity")?.kind, .antigravity)
        XCTAssertEqual(LAAHarness.work("claude")?.kind, .claudeCode)
        XCTAssertEqual(LAAHarness.work("pi-opencode-go")?.kind, .pi)
        XCTAssertEqual(LAAHarness.work("devin")?.kind, .devin)
    }

    /// Owner 2026-12-05 (fup_3b3bcffa91e2 & fup_cf68d5359595):
    /// 1) Centralized On Hold copy constant (`LAAHeldServicesCopy.sectionTitle`).
    /// 2) Two-tier local/Colab Pi models (`qwen3.5:4b` Mac mini + 4 Colab models) are visible in BOTH
    ///    Work Session and Staff Chat active categories (never hidden by retired `qwen3:4b` filter or On Hold).
    /// 3) OpenCode, Refuseless, and GPT models fold into bottom collapsed `onHoldItems` in BOTH Session and Chat,
    ///    and are excluded from automatic initial default selection.
    func testOnHoldDisclosurePartitionAndTwoTierPiLocalColabModels() throws {
        XCTAssertEqual(LAAHeldServicesCopy.sectionTitle, "On Hold")

        // Colon-preserving normalization keeps `qwen3.5:4b` distinct from `qwen3:4b`;
        // both Mac mini Local LLM families are hidden by policy (2026-12-14).
        XCTAssertEqual(LAAModelFilter.normalizeKey("qwen3.5:4b"), "qwen3-5:4b")
        XCTAssertEqual(LAAModelFilter.normalizeKey("qwen3:4b"), "qwen3:4b")
        XCTAssertEqual(LAAChatModelAllowList.key("qwen3.5:4b"), "qwen3-5:4b")
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy("qwen3.5:4b"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy("qwen3:4b"))

        // Readable names and uncensored flags for Colab models.
        XCTAssertEqual(LAAModelCapsule.readableName("qwen3.5:4b"), "Qwen 3.5 4B")
        XCTAssertEqual(LAAModelCapsule.readableName("laa-colab-open-llm"), "Gemma 4 26B-A4B Abliterated")
        XCTAssertEqual(LAAModelCapsule.readableName("laa-colab-open-llm-qwen36"), "Qwen 3.6 35B-A3B Abliterated")
        XCTAssertEqual(LAAModelCapsule.readableName("laa-colab-open-llm-qwen4"), "Qwen 4 35B-A3B Uncensored")
        XCTAssertEqual(LAAModelCapsule.readableName("laa-colab-open-llm-heavy"), "Qwen 3.5 122B-A10B Abliterated")
        XCTAssertEqual(LAAModelCapsule.readableName("laa-colab-open-llm-qwen4-std"), "Qwen 4 35B-A3B")
        XCTAssertFalse(LAAModelFilter.isUncensored(model: "qwen3.5:4b", provider: "pi-local"))
        XCTAssertTrue(LAAModelFilter.isUncensored(model: "laa-colab-open-llm", provider: "pi-colab-llm"))
        XCTAssertTrue(LAAModelFilter.isUncensored(model: "laa-colab-open-llm-qwen4", provider: "pi-colab-llm"))
        XCTAssertTrue(LAAModelFilter.isUncensored(model: "colab-gemma-4-26b-a4b", provider: "pi-colab-llm"))
        XCTAssertTrue(LAAModelFilter.isUncensored(model: "colab-qwen4-35b-a3b", provider: "pi-colab-llm"))
        // 2026-12-07: standard Qwen 4 is non-uncensored (both explicit Bool and non-blanket fallback); retired Qwen 3.6/3.5 are hidden.
        XCTAssertFalse(LAAModelFilter.isUncensored(model: "laa-colab-open-llm-qwen4-std", provider: "pi-colab-llm"))
        XCTAssertFalse(LAAModelFilter.isUncensored(model: "laa-colab-open-llm-qwen4-std", provider: "pi-colab-llm", explicit: false))
        XCTAssertTrue(LAAModelFilter.isUncensored(model: "laa-colab-open-llm-qwen4-std", provider: "pi-colab-llm", explicit: true))
        XCTAssertFalse(LAAModelFilter.isUncensored(model: "laa-colab-open-llm-qwen4", provider: "pi-colab-llm", explicit: false))
        XCTAssertFalse(LAAModelFilter.isUncensored(model: "colab-qwen4-35b-a3b-std", provider: "pi-colab-llm"))
        XCTAssertFalse(LAAModelFilter.isUncensored(model: "laa-colab-open-llm-future-std", provider: "pi-colab-llm"), "pi-colab-llm must not blanket-flag unknown Colab models as uncensored")
        for retired in ["laa-colab-open-llm-qwen36", "laa-colab-open-llm-heavy", "colab-qwen3.6-35b-a3b", "colab-qwen3.5-122b-a10b", "qwen3.5:4b", "qwen3.5-abliterated:9b", "qwen3.5-abliterated:4b"] {
            XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(retired), retired)
        }
        XCTAssertFalse(LAAModelFilter.isHiddenByPolicy("laa-colab-open-llm-qwen4-std"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy("laa-colab-open-llm-qwen4"))

        let json = #"""
        {"profiles":[
          {"id":"opus-medium","label":"Claude Opus 5.5","provider":"claude","model":"claude-opus-5-5","effort":"medium","fast":true,"billing":"Claude 定額"},
          {"id":"pi-local-medium","label":"Qwen 3.5 4B (Mac mini)","provider":"pi-local","model":"qwen3.5:4b","effort":"medium","fast":false,"manual":true,"billing":"Mac mini ローカル · Pi（私的データ可・従量0）"},
          {"id":"pi-colab-llm-medium","label":"Gemma 4 26B-A4B (Colab L4)","provider":"pi-colab-llm","model":"laa-colab-open-llm","effort":"medium","fast":false,"manual":true,"nonConfidential":true,"uncensored":true,"billing":"Colab L4 · Pi（公開データ専用・無検閲）"},
          {"id":"pi-colab-qwen4-medium","label":"Qwen 4 35B-A3B (Colab A100)","provider":"pi-colab-llm","model":"laa-colab-open-llm-qwen4","effort":"medium","fast":false,"manual":true,"nonConfidential":true,"uncensored":true,"billing":"Colab A100 · Pi（公開データ専用・無検閲）"},
          {"id":"pi-colab-qwen4-std-medium","label":"Qwen 4 35B-A3B (Colab A100)","provider":"pi-colab-llm","model":"laa-colab-open-llm-qwen4-std","effort":"medium","fast":false,"manual":true,"nonConfidential":true,"uncensored":false,"billing":"Colab A100 · Pi（公開データ専用・通常）"},
          {"id":"pi-sol-high","label":"GPT-6.2 Sol","provider":"pi","model":"gpt-6.2-sol","effort":"high","fast":false,"manual":true,"onHold":true,"billing":"ChatGPT 定額 · Pi"},
          {"id":"pi-minimax-m4-high","label":"MiniMax M4","provider":"pi-opencode-go","model":"minimax-m4","effort":"high","fast":false,"manual":true,"nonConfidential":true,"onHold":true,"billing":"OpenCode Go 定額 · Pi（手動・非機密専用）"},
          {"id":"pi-kimi-abliterated-high","label":"Kimi K3.1 Pro Abliterated","provider":"pi-refuseless","model":"kimi-k3.1-pro-abliterated","effort":"high","fast":false,"manual":true,"onHold":true,"billing":"Refuseless 従量 · Pi（Abliterated）"}
        ],"defaultProfile":"opus-medium","defaultMode":"bypass",
         "chat":{"models":[
           {"chatProvider":"claude-subscription-directsdk-experimental","chatModel":"claude-opus-5-5","efforts":["medium","high"],"billing":"Claude 定額"},
           {"chatProvider":"laa-pi","chatModel":"qwen3.5:4b","efforts":["medium","high"],"billing":"Mac mini ローカル · Pi（私的データ可・従量0）","manual":true},
           {"chatProvider":"laa-pi","chatModel":"laa-colab-open-llm","efforts":["medium","high"],"billing":"Colab L4 · Pi（公開データ専用・無検閲）","manual":true,"nonConfidential":true,"uncensored":true},
           {"chatProvider":"laa-pi","chatModel":"laa-colab-open-llm-qwen4","efforts":["medium","high"],"billing":"Colab A100 · Pi（公開データ専用・無検閲）","manual":true,"nonConfidential":true,"uncensored":true},
           {"chatProvider":"laa-pi","chatModel":"laa-colab-open-llm-qwen4-std","efforts":["medium","high"],"billing":"Colab A100 · Pi（公開データ専用・通常）","manual":true,"nonConfidential":true,"uncensored":false},
           {"chatProvider":"laa-pi","chatModel":"gpt-6.2-sol","efforts":["high"],"billing":"ChatGPT 定額 · Pi","manual":true,"onHold":true},
           {"chatProvider":"laa-pi","chatModel":"minimax-m4","efforts":["high"],"billing":"OpenCode Go 定額 · Pi（手動・非機密専用）","manual":true,"nonConfidential":true,"onHold":true},
           {"chatProvider":"laa-pi","chatModel":"kimi-k3.1-pro-abliterated","efforts":["high"],"billing":"Refuseless 従量 · Pi（Abliterated）","manual":true,"uncensored":true,"onHold":true}
         ]}}
        """#
        let decoded = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(json.utf8))

        // Held and local/Colab manual profiles are never auto-selected as initial default.
        for forbiddenDefault in ["pi-local-medium", "pi-colab-llm-medium", "pi-sol-high", "pi-minimax-m4-high", "pi-kimi-abliterated-high"] {
            XCTAssertEqual(
                LAAWorkModelSelection.initialDefaultProfile(in: decoded, last: .init(profile: forbiddenDefault, fast: false)).profile,
                "opus-medium",
                "\(forbiddenDefault) must not become initial default"
            )
        }

        // Work Session picker partition.
        let sessionModels = LAAWorkModelSelection.models(decoded)
        let sessionGroups = LAAWorkModelSelection.harnesses(sessionModels)
        let currentModel = LAAWorkModelSelection.model(of: "opus-medium", in: decoded)
        let currentGroup = LAAWorkModelSelection.group(of: "opus-medium", fast: false, in: sessionGroups)
        let sessionSnapshot = LAAWorkModelSelection.pickerSnapshot(
            groups: sessionGroups,
            current: currentGroup,
            chosen: currentModel,
            identifier: "test.session"
        ) { _, _ in }
        let sessionLocalItems = sessionSnapshot.categories
            .first { $0.id == LAAModelPickerCategory.Kind.uncensoredLocal.rawValue }?
            .items ?? []
        let sessionLocalModels = Set(sessionLocalItems.map(\.model))
        // Retired Qwen cannot return through legacy Work profiles.
        XCTAssertEqual(sessionLocalModels, [
            "laa-colab-open-llm",
            "laa-colab-open-llm-qwen4-std",
        ])
        let sessionLocalByModel = Dictionary(uniqueKeysWithValues: sessionLocalItems.compactMap { item in
            item.model.map { ($0, item) }
        })
        XCTAssertEqual(sessionLocalByModel["laa-colab-open-llm"]?.uncensored, true)
        XCTAssertNil(sessionLocalByModel["laa-colab-open-llm-qwen4"])
        XCTAssertEqual(sessionLocalByModel["laa-colab-open-llm-qwen4-std"]?.uncensored, false)
        XCTAssertNil(sessionLocalByModel["qwen3.5:4b"])
        XCTAssertFalse(LAAModelFilter.isUncensored(
            model: sessionLocalByModel["laa-colab-open-llm-qwen4-std"]?.model,
            provider: sessionLocalByModel["laa-colab-open-llm-qwen4-std"]?.provider,
            harness: sessionLocalByModel["laa-colab-open-llm-qwen4-std"]?.harness,
            explicit: sessionLocalByModel["laa-colab-open-llm-qwen4-std"]?.uncensored
        ))
        XCTAssertTrue(LAAModelFilter.isUncensored(
            model: "laa-colab-open-llm-qwen4", provider: "pi-colab-llm"
        ))
        // Pi overrides stale onHold flags on gpt-6.2-sol; OpenCode Go (minimax-m4) is completely dropped (2026-12-20).
        let sessionPiModels = sessionSnapshot.categories
            .first { $0.id == LAAModelPickerCategory.Kind.piAndApi.rawValue }?.items.compactMap(\.model) ?? []
        XCTAssertTrue(sessionPiModels.contains("gpt-6.2-sol"))
        XCTAssertFalse(sessionPiModels.contains("minimax-m4"))
        XCTAssertFalse(sessionSnapshot.categories.flatMap(\.items).contains { $0.model == "minimax-m4" })
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy("kimi-k3.1-pro-abliterated"))
        XCTAssertFalse(LAAModelFilter.isHiddenByPolicy("deepseek-v4.1-flash-abliterated-fast"))
        XCTAssertFalse(LAAModelFilter.isHiddenByPolicy(model: "deepseek-v4.1-flash-abliterated", provider: "pi-refuseless"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: "deepseek-v4.1-flash-abliterated-fast", provider: "dsh-refuseless"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy("qwen3.5-abliterated:9b"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy("qwen3.5-abliterated:4b"))
        XCTAssertEqual(LAAModelCapsule.readableName("qwen3.5-abliterated:9b"), "Qwen 3.5 9B Abliterated")
        XCTAssertEqual(LAAModelCapsule.readableName("qwen3.5-abliterated:4b"), "Qwen 3.5 4B Abliterated")

        // Staff Chat picker partition.
        let allow = try XCTUnwrap(LAAChatModelAllowList(options: decoded))
        func info(_ id: String) -> ModelInfo { ModelInfo(id: id, label: nil, reasoningCapable: true) }
        let providers = [
            ProviderInfo(name: "claude-subscription-directsdk-experimental", models: [info("claude-opus-5-5[1m]")]),
            ProviderInfo(name: "laa-pi", models: [
                "qwen3.5:4b",
                "laa-colab-open-llm",
                "laa-colab-open-llm-qwen36",
                "laa-colab-open-llm-qwen4",
                "laa-colab-open-llm-qwen4-std",
                "laa-colab-open-llm-heavy",
                "gpt-6.2-sol",
                "minimax-m4",
                "kimi-k3.1-pro-abliterated",
            ].map(info)),
        ]
        let chatChoices = LAAChatModelCatalog.choices(
            providers,
            visibility: ModelVisibility(),
            runningModel: "claude-opus-5-5[1m]",
            runningProvider: "claude-subscription-directsdk-experimental",
            allowed: allow,
            profile: "laa-monet"
        )
        let chatSnapshot = LAAChatModelCatalog.pickerSnapshot(
            choices: chatChoices,
            runningHarness: LAAHarness.chat(provider: "claude-subscription-directsdk-experimental"),
            currentChoiceID: "claude-subscription-directsdk-experimental\u{1F}claude-opus-5-5[1m]",
            identifier: "test.chat"
        ) { _ in }
        let chatLocalItems = chatSnapshot.categories
            .first { $0.id == LAAModelPickerCategory.Kind.uncensoredLocal.rawValue }?
            .items ?? []
        let chatLocalModels = Set(chatLocalItems.map(\.model))
        // Regular Staff Chat hides retired Local LLM & Qwen 3.6/3.5 ids AND isolates uncensored Colab models to Monet(無検閲), keeping standard Qwen 4.
        XCTAssertEqual(chatLocalModels, [
            "laa-colab-open-llm-qwen4-std",
        ])
        let chatLocalByModel = Dictionary(uniqueKeysWithValues: chatLocalItems.compactMap { item in
            item.model.map { ($0, item) }
        })
        XCTAssertNil(chatLocalByModel["laa-colab-open-llm"])
        XCTAssertNil(chatLocalByModel["laa-colab-open-llm-qwen4"])
        XCTAssertEqual(chatLocalByModel["laa-colab-open-llm-qwen4-std"]?.uncensored, false)
        XCTAssertEqual(chatLocalByModel["laa-colab-open-llm-qwen4-std"]?.title, "Qwen 4 35B-A3B")
        XCTAssertNil(chatLocalByModel["qwen3.5:4b"])

        let uncChatChoices = LAAChatModelCatalog.choices(
            providers,
            visibility: ModelVisibility(),
            runningModel: "claude-opus-5-5[1m]",
            runningProvider: "claude-subscription-directsdk-experimental",
            allowed: allow,
            profile: "laa-monet-uncensored"
        )
        let uncChatSnapshot = LAAChatModelCatalog.pickerSnapshot(
            choices: uncChatChoices,
            runningHarness: LAAHarness.chat(provider: "claude-subscription-directsdk-experimental"),
            currentChoiceID: "claude-subscription-directsdk-experimental\u{1F}claude-opus-5-5[1m]",
            identifier: "test.chat.uncensored"
        ) { _ in }
        let uncChatLocalItems = uncChatSnapshot.categories
            .first { $0.id == LAAModelPickerCategory.Kind.uncensoredLocal.rawValue }?
            .items ?? []
        let uncChatLocalByModel = Dictionary(uniqueKeysWithValues: uncChatLocalItems.compactMap { item in
            item.model.map { ($0, item) }
        })
        XCTAssertEqual(uncChatLocalByModel["laa-colab-open-llm"]?.uncensored, true)
        XCTAssertNil(uncChatLocalByModel["laa-colab-open-llm-qwen4"])
        XCTAssertEqual(uncChatLocalByModel["laa-colab-open-llm-qwen4-std"]?.uncensored, false)
        // Staff Chat's laa-pi drops On Hold items (both Sol with explicit hold and OpenCode Go MiniMax M4).
        let chatPiModels = chatSnapshot.categories
            .first { $0.id == LAAModelPickerCategory.Kind.piAndApi.rawValue }?.items.compactMap(\.model) ?? []
        XCTAssertFalse(chatPiModels.contains("minimax-m4"))
        XCTAssertFalse(chatPiModels.contains("gpt-6.2-sol"))
        XCTAssertFalse(chatSnapshot.categories.flatMap(\.items).contains { $0.model == "minimax-m4" || $0.model == "gpt-6.2-sol" })

        // Monet(無検閲) hides retired Mac mini Local LLM rows (`qwen3.5-abliterated:*`) unless currently running.
        let monetUncJson = #"""
        {"profiles":[
          {"id":"opus-medium","label":"Claude Opus 5.5","provider":"claude","model":"claude-opus-5-5","effort":"medium","fast":true,"billing":"Claude 定額"}
        ],"defaultProfile":"opus-medium","defaultMode":"bypass",
         "chat":{"models":[
           {"chatProvider":"laa-monet-uncensored","chatModel":"laa-colab-open-llm","efforts":["medium","high"],"billing":"Colab L4 · Pi（公開データ専用・無検閲）","manual":true,"uncensored":true,"nonConfidential":true},
           {"chatProvider":"laa-monet-uncensored","chatModel":"qwen3.5-abliterated:9b","efforts":["medium","high"],"billing":"Mac mini ローカル · 無検閲（従量0）","manual":true,"uncensored":true}
         ]}}
        """#
        let monetUncDecoded = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(monetUncJson.utf8))
        let monetUncAllow = try XCTUnwrap(LAAChatModelAllowList(options: monetUncDecoded))
        let monetUncProviders = [
            ProviderInfo(name: "laa-monet-uncensored", models: ["laa-colab-open-llm", "qwen3.5-abliterated:9b"].map(info)),
        ]
        let monetUncChoices = LAAChatModelCatalog.choices(
            monetUncProviders,
            visibility: ModelVisibility(),
            runningModel: "laa-colab-open-llm",
            runningProvider: "laa-monet-uncensored",
            allowed: monetUncAllow,
            profile: "laa-monet-uncensored"
        )
        XCTAssertEqual(monetUncChoices.map(\.model), ["laa-colab-open-llm"])
        XCTAssertTrue(monetUncChoices.allSatisfy { !$0.metered })
        let monetUncSnapshot = LAAChatModelCatalog.pickerSnapshot(
            choices: monetUncChoices,
            runningHarness: LAAHarness.chat(provider: "laa-monet-uncensored"),
            currentChoiceID: "laa-monet-uncensored\u{1F}laa-colab-open-llm",
            identifier: "test.monetUnc"
        ) { _ in }
        let monetUncLocal = monetUncSnapshot.categories.first { $0.id == LAAModelPickerCategory.Kind.uncensoredLocal.rawValue }?.items ?? []
        XCTAssertEqual(Set(monetUncLocal.map(\.model)), ["laa-colab-open-llm"])
    }

    func testRetiredUncensoredQwenHistoryDoesNotRestoreSelection() throws {
        XCTAssertEqual(
            LAAModelCapsule.readableName("laa-colab-open-llm-qwen4-ja"),
            "Qwen 4 35B-A3B Uncensored ja-fixed"
        )
        XCTAssertEqual(
            LAAModelCapsule.readableName("colab-qwen4-35b-a3b-ja-fixed"),
            "Qwen 4 35B-A3B Uncensored ja-fixed"
        )
        XCTAssertTrue(LAAModelFilter.isUncensored(model: "laa-colab-open-llm-qwen4-ja", provider: "pi-colab-llm"))
        XCTAssertTrue(LAAModelFilter.nonCommercialModelKeys.contains("laa-colab-open-llm-qwen4-ja"))
        XCTAssertFalse(LAAModelFilter.nonCommercialModelKeys.contains("laa-colab-open-llm-qwen4"))
        XCTAssertFalse(LAAModelFilter.nonCommercialModelKeys.contains("laa-colab-open-llm-qwen4-std"))

        let json = #"""
        {"profiles":[
          {"id":"opus-medium","label":"Claude Opus 5.5","provider":"claude","model":"claude-opus-5-5","effort":"medium","fast":true,"billing":"Claude 定額"},
          {"id":"pi-colab-qwen4-ja-medium","label":"Qwen 4 35B-A3B Uncensored ja-fixed（Colab・非商用専用）","provider":"pi-colab-llm","model":"laa-colab-open-llm-qwen4-ja","effort":"medium","fast":false,"manual":true,"billing":"Colab A100/L4 · Pi（非商用専用 CC-BY-NC-4.0・非機密専用・無検閲）","uncensored":true,"nonConfidential":true,"nonCommercial":true},
          {"id":"pi-colab-qwen4-medium","label":"Qwen 4 35B-A3B Uncensored（Colab A100・Apache-2.0）","provider":"pi-colab-llm","model":"laa-colab-open-llm-qwen4","effort":"medium","fast":false,"manual":true,"billing":"Colab A100/L4 · Pi（Apache-2.0・公開データ専用・無検閲）","uncensored":true,"nonConfidential":true}
        ],"defaultProfile":"opus-medium","defaultMode":"bypass",
         "chat":{"models":[
           {"chatProvider":"laa-monet-uncensored","chatModel":"laa-colab-open-llm-qwen4-ja","efforts":["medium","high"],"billing":"Colab A100/L4 · Pi（非商用専用 CC-BY-NC-4.0・非機密専用・無検閲）","manual":true,"uncensored":true,"nonConfidential":true,"nonCommercial":true},
           {"chatProvider":"laa-monet-uncensored","chatModel":"laa-colab-open-llm-qwen4","efforts":["medium","high"],"billing":"Colab A100/L4 · Pi（Apache-2.0・公開データ専用・無検閲）","manual":true,"uncensored":true,"nonConfidential":true},
           {"chatProvider":"laa-monet-uncensored","chatModel":"qwen3.5-abliterated:9b","efforts":["medium","high"],"billing":"Mac mini ローカル · 無検閲（従量0）","manual":true,"uncensored":true}
         ]}}
        """#
        let decoded = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(json.utf8))
        let workModels = LAAWorkModelSelection.models(decoded)
        XCTAssertFalse(workModels.contains { $0.model.hasPrefix("laa-colab-open-llm-qwen4") })
        XCTAssertFalse(LAAModelFilter.isHiddenByPolicy("laa-colab-open-llm-qwen4-std"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy("colab-qwen4-35b-a3b-ja-fixed"))

        let allow = try XCTUnwrap(LAAChatModelAllowList(options: decoded))
        let info: (String) -> ModelInfo = { ModelInfo(id: $0, label: nil, reasoningCapable: true) }
        let providers = [
            ProviderInfo(name: "laa-monet-uncensored", models: ["laa-colab-open-llm-qwen4-ja", "laa-colab-open-llm-qwen4", "qwen3.5-abliterated:9b"].map(info)),
        ]
        let choices = LAAChatModelCatalog.choices(
            providers,
            visibility: ModelVisibility(),
            runningModel: "laa-colab-open-llm-qwen4-ja",
            runningProvider: "laa-monet-uncensored",
            allowed: allow,
            profile: "laa-monet-uncensored"
        )
        XCTAssertTrue(choices.isEmpty, "A running historical route is not an active choice")

        let snap = LAAChatModelCatalog.pickerSnapshot(
            choices: choices,
            runningHarness: LAAHarness.chat(provider: "laa-monet-uncensored"),
            currentChoiceID: "laa-monet-uncensored\u{1F}laa-colab-open-llm-qwen4-ja",
            identifier: "test.monetUncColab"
        ) { _ in }
        let items = snap.categories.first { $0.id == LAAModelPickerCategory.Kind.uncensoredLocal.rawValue }?.items ?? []
        XCTAssertTrue(items.isEmpty)
        XCTAssertNil(items.first { $0.model == "qwen3.5-abliterated:9b" })
    }

    /// Owner 2026-12-05 (fup_24642ce99de6): Magnific is removed completely from Atelier;
    /// upscale engines unify to Colab GPU (`colab-ultra`) and Local (`local`), even if
    /// an older Astrantia snapshot still advertises `magnific`.
    func testAtelierRemovesMagnificAndUnifiesUpscaleToColabAndLocal() throws {
        let capability = LAAAtelierCapability(
            version: 1,
            projectId: "atelier-202612",
            providers: [],
            aspects: ["1:1", "16:9"],
            stylePacks: [],
            media: [
                .init(
                    kind: "upscale",
                    label: "Upscale",
                    lane: "direct",
                    needsSource: "asset",
                    engines: [
                        .init(id: "magnific", label: "Magnific", readiness: "ready", checkedAt: "2026-12-05T00:00:00Z"),
                        .init(id: "colab-ultra", label: "Colab Ultra", readiness: "ready", checkedAt: "2026-12-05T00:00:00Z"),
                        .init(id: "local", label: "Local", readiness: "ready", checkedAt: "2026-12-05T00:00:00Z"),
                    ]
                )
            ]
        )
        let upscale = try XCTUnwrap(capability.mediaOptions.first { $0.kind == "upscale" })
        XCTAssertEqual(upscale.engines.map(\.id), ["colab-ultra", "local"])
        XCTAssertFalse(upscale.engines.contains { $0.id == "magnific" })

        XCTAssertFalse(capability.permits(.init(kind: "upscale", provider: "magnific", aspect: nil, sourceAssetId: "asset-1", target: "4k")))
        XCTAssertTrue(capability.permits(.init(kind: "upscale", provider: "colab-ultra", aspect: nil, sourceAssetId: "asset-1", target: "4k")))
        XCTAssertTrue(capability.permits(.init(kind: "upscale", provider: "local", aspect: nil, sourceAssetId: "asset-1", target: "4k")))

        let colabCopy = LAAAtelierModelCatalog.engineDisplay(id: "colab-ultra", rawLabel: "Colab Ultra", kind: "upscale")
        XCTAssertEqual(colabCopy.compactLabel, "Colab GPU")
        let localCopy = LAAAtelierModelCatalog.engineDisplay(id: "local", rawLabel: "Local", kind: "upscale")
        XCTAssertEqual(localCopy.compactLabel, "ローカル拡大")
    }

    @MainActor func testDotsIsAlwaysNonConfidentialAndNeverInitialDefault() throws {
        let dotsMax = profile("dots-max", "dots", "dots", "Dots", "max")
        let dots = profile("dots-high", "dots", "dots", "Dots", "high")
        let neon = profile("neon-high", "antigravity", "gemini-4-neon", "Gemini 4 Neon", "high")
        let opts = LAAWorkSessionOptions(profiles: [dotsMax, dots, neon], defaultProfile: "dots-max", defaultMode: "bypass")
        XCTAssertNil(LAAWorkModelSelection.model(of: "dots-max", in: opts), "Max profile is never selectable")
        let dotsModel = try XCTUnwrap(LAAWorkModelSelection.model(of: "dots-high", in: opts))
        XCTAssertTrue(dotsModel.nonConfidential, "Dots must remain non-confidential even without Bridge metadata")
        let groups = LAAWorkModelSelection.harnesses(LAAWorkModelSelection.models(opts), picker: opts)
        var picked: String?
        let sheet = LAAWorkModelSelection.pickerSnapshot(groups: groups, current: nil, chosen: nil,
                                                        identifier: "work.launch.harness") { _, model in
            picked = LAAWorkModelSelection.profile(switchingTo: model, from: neon)?.id
        }
        let row = try XCTUnwrap(sheet.categories.flatMap(\.items).first { $0.model == "dots" })
        XCTAssertFalse(row.isDisabled)
        row.onSelect()
        XCTAssertEqual(picked, "dots-high")
        XCTAssertFalse(LAAWorkModelSelection.isAllowedInitialDefault(dots), "Dots must never be chosen as initial default")
        let initial = LAAWorkModelSelection.initialDefaultProfile(in: opts, last: .init(profile: "dots-max", fast: false))
        XCTAssertEqual(initial.profile, "neon-high")
    }

    /// 2026-12-24 owner policy: Effort Max cannot be selected in Work, Chat or
    /// Staff settings; low/medium/high/xhigh stay selectable and a historical
    /// Max observation renders only as the disabled current value.
    func testEffortMaxIsNeverSelectableInWorkChatOrStaffSettings() throws {
        let opts = options
        let astra = try XCTUnwrap(LAAWorkModelSelection.models(opts).first { $0.model == "gpt-6-astra" })
        XCTAssertEqual(astra.efforts, ["xhigh"])
        XCTAssertFalse(astra.efforts.contains("max"))
        XCTAssertNil(LAAWorkModelSelection.profile(effort: "max", of: "astra-xhigh", in: opts))

        var withMax = opts
        withMax.efforts = [.init(provider: "claude", model: "claude-opus-5-5", efforts: ["low", "medium", "high", "xhigh", "max"])]
        let offered = LAAWorkSessionStyle.offeredEfforts(provider: "claude", model: "claude-opus-5-5", options: withMax)
        XCTAssertEqual(offered, ["low", "medium", "high", "xhigh"])
        XCTAssertFalse(offered.contains("max"))

        func workSession(effort: String) throws -> LAAWorkSession {
            let json: [String: Any] = [
                "id": "s1", "name": "s1", "requestId": "s1", "workspaceId": "ws_test", "profile": "opus-high",
                "requested": ["provider": "claude", "model": "claude-opus-5-5", "effort": effort],
                "observed": ["provider": "claude", "model": "claude-opus-5-5", "effort": effort],
                "phase": "running", "createdAt": "2026-12-24T00:00:00Z", "updatedAt": "2026-12-24T00:00:00Z",
                "events": ["lastSeq": 1, "oldestSeq": 1, "cursor": "c"],
            ]
            return try JSONDecoder().decode(LAAWorkSession.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let highSession = try workSession(effort: "high")
        XCTAssertEqual(LAAWorkSessionStyle.effortChoices(highSession, options: withMax), ["low", "medium", "high", "xhigh"])
        let maxSession = try workSession(effort: "max")
        let maxChoices = LAAWorkSessionStyle.effortChoices(maxSession, options: withMax)
        XCTAssertTrue(maxChoices.contains("max"), "historical current value may still be shown")
        XCTAssertFalse(offered.contains("max"), "but it is never offered or selectable")
        let opusModel = try XCTUnwrap(LAAWorkModelSelection.models(withMax).first { $0.model == "claude-opus-5-5" })
        XCTAssertNotEqual(LAAWorkSessionControls.targetProfile(opusModel, observedProvider: "claude", currentEffort: "max",
                                                              canChangeModel: true, canSwitchProvider: true)?.effort, "max")

        // Chat choices from fallbacks and the Bridge table exclude Max.
        XCTAssertFalse(LAAChatModelCatalog.efforts(current: "max", model: "gemini-4-neon").contains("max"))
        XCTAssertFalse(LAAChatModelCatalog.efforts(current: "high", model: "gpt-6-astra", provider: "openai-codex").contains("max"))
        let chatJSON = #"{"profiles":[],"chat":{"models":[{"chatProvider":"laa-pi","chatModel":"minimax-m4","efforts":["high","xhigh","max"]}]}}"#
        let chatOptions = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(chatJSON.utf8))
        let allow = try XCTUnwrap(LAAChatModelAllowList(options: chatOptions))
        XCTAssertEqual(LAAChatModelCatalog.efforts(current: "high", model: "minimax-m4", provider: "laa-pi", table: allow),
                       ["high", "xhigh"])

        // Staff model settings choices exclude Max too.
        let raw: [[String: Any]] = [[
            "profile": "laa-monet", "revision": "1", "provider": "laa-pi", "model": "gpt-6.3-astra",
            "effort": "high", "fast": false,
            "choices": [["provider": "laa-pi", "model": "gpt-6.3-astra", "efforts": ["high", "max"], "supports_fast": false]],
        ]]
        let setting = try XCTUnwrap(LAAStaffModelSetting.decode(["staff_settings": raw]).first)
        XCTAssertEqual(setting.current?.efforts ?? [], ["high"])
        XCTAssertNotNil(setting.params)
    }

    /// 2026-12-15 owner policy: Refuseless API restored as DS1214 Abliterated
    /// (`pi-refuseless` / `deepseek-v4.1-flash-abliterated`) in Session model
    /// selection and Monet(無検閲) Chat, while ordinary Chat and the retired
    /// DSH Refuseless route stay excluded.
    func testRefuselessDS1214RestoredForSessionAndMonetUncensoredOnly() throws {
        XCTAssertFalse(LAAModelFilter.isHiddenByPolicy("deepseek-v4.1-flash-abliterated"))
        XCTAssertFalse(LAAModelFilter.isHiddenByPolicy(model: "deepseek-v4.1-flash-abliterated", provider: "pi-refuseless"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy(model: "deepseek-v4.1-flash-abliterated-fast", provider: "dsh-refuseless"))
        XCTAssertTrue(LAAModelFilter.isHiddenByPolicy("kimi-k3.1-pro-abliterated"))
        XCTAssertFalse(LAAOnHoldPolicy.isHeldModel(provider: "pi-refuseless", model: "deepseek-v4.1-flash-abliterated"))
        XCTAssertTrue(LAAOnHoldPolicy.isHeldModel(provider: "dsh-refuseless", model: "deepseek-v4.1-flash-abliterated"))
        XCTAssertTrue(LAAOnHoldPolicy.isHeldModel(provider: "pi-opencode-go", model: "deepseek-v4.1-flash"))
        XCTAssertTrue(LAAOnHoldPolicy.isHeldModel(provider: "pi-opencode-go", model: "muse-ember-1.1"))
        XCTAssertFalse(LAAOnHoldPolicy.isHeldModel(provider: "pi-deepinfra", model: "deepseek-ai/DeepSeek-V4.1-Flash-1214"))
        XCTAssertEqual(LAAModelCapsule.readableName("deepseek-v4.1-flash-abliterated"), "DeepSeek V4.1 Flash Abliterated")

        let json = #"""
        {"profiles":[
          {"id":"opus-medium","label":"Claude Opus 5.5","provider":"claude","model":"claude-opus-5-5","effort":"medium","fast":true,"billing":"Claude 定額"},
          {"id":"pi-deepseek-1214-abliterated-high","label":"DS1214 Abliterated — DeepSeek V4.1 Flash Abliterated","provider":"pi-refuseless","model":"deepseek-v4.1-flash-abliterated","effort":"high","fast":false,"manual":true,"metered":true,"uncensored":true,"nonConfidential":true,"billing":"Refuseless API 従量 · Pi（無検閲・非機密専用）"}
        ],"defaultProfile":"opus-medium","defaultMode":"bypass",
         "chat":{"models":[
           {"chatProvider":"claude-subscription-directsdk-experimental","chatModel":"claude-opus-5-5"},
           {"chatProvider":"laa-monet-uncensored","chatModel":"deepseek-v4.1-flash-abliterated","efforts":["high"],"billing":"Refuseless API 従量 · Pi（無検閲・非機密専用）","manual":true,"metered":true,"uncensored":true,"nonConfidential":true}
         ]}}
        """#
        let decoded = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(json.utf8))
        let sessionModels = LAAWorkModelSelection.models(decoded)
        let ref = try XCTUnwrap(sessionModels.first { $0.provider == "pi-refuseless" })
        XCTAssertEqual(ref.model, "deepseek-v4.1-flash-abliterated")
        XCTAssertEqual(ref.uncensored, true)
        XCTAssertTrue(ref.nonConfidential)
        let groups = LAAWorkModelSelection.harnesses(sessionModels, picker: decoded)
        let currentGroup = try XCTUnwrap(LAAWorkModelSelection.group(of: "pi-deepseek-1214-abliterated-high", fast: false, in: groups))
        let snapshot = LAAWorkModelSelection.pickerSnapshot(
            groups: groups, current: currentGroup, chosen: ref, identifier: "test.session.refuseless"
        ) { _, _ in }
        let uncensoredItems = snapshot.categories
            .first { $0.id == LAAModelPickerCategory.Kind.uncensoredLocal.rawValue }?
            .items ?? []
        let refItem = try XCTUnwrap(uncensoredItems.first { $0.model == "deepseek-v4.1-flash-abliterated" })
        XCTAssertEqual(refItem.provider, "pi-refuseless")
        XCTAssertEqual(refItem.uncensored, true)
        XCTAssertTrue(refItem.nonConfidential)
        XCTAssertEqual(
            LAAWorkModelSelection.initialDefaultProfile(in: decoded, last: .init(profile: "pi-deepseek-1214-abliterated-high", fast: false)).profile,
            "opus-medium",
            "Refuseless must never become the automatic default"
        )

        let allow = try XCTUnwrap(LAAChatModelAllowList(options: decoded))
        func info(_ id: String) -> ModelInfo { ModelInfo(id: id, label: nil, reasoningCapable: true) }
        let providers = [
            ProviderInfo(name: "claude-subscription-directsdk-experimental", models: [info("claude-opus-5-5[1m]")]),
            ProviderInfo(name: "laa-monet-uncensored", models: [info("deepseek-v4.1-flash-abliterated")]),
        ]
        let monetUncensored = LAAChatModelCatalog.choices(
            providers, visibility: ModelVisibility(), runningModel: nil, runningProvider: nil,
            allowed: allow, profile: "laa-monet-uncensored"
        )
        XCTAssertEqual(monetUncensored.filter { $0.provider == "laa-monet-uncensored" }.map(\.model),
                       ["deepseek-v4.1-flash-abliterated"])
        XCTAssertEqual(monetUncensored.first { $0.provider == "laa-monet-uncensored" }?.uncensored, true)
        let regular = LAAChatModelCatalog.choices(
            providers, visibility: ModelVisibility(), runningModel: nil, runningProvider: nil,
            allowed: allow, profile: "laa-monet"
        )
        XCTAssertFalse(regular.contains { $0.provider == "laa-monet-uncensored" },
                       "DS1214 Abliterated must stay isolated to Monet(無検閲) in Chat")
    }
}
#endif
