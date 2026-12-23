#if LAA_BUILD && DEBUG
import LAAKit
import SwiftUI
import XCTest
@testable import Conduit

/// Pure data-model tests for the Settings six items: auto ME policy/store,
/// session MSA matrix, staff character catalog, and chat typography keys.
@MainActor
final class LAASettingsSixItemsTests: XCTestCase {

    // MARK: - LAAChatAutoMEStore

    func testAutoMEStoreDefaultsOffAndPersistsToggleInIsolatedSuite() throws {
        let suite = "laa.settings-test.autome.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(LAAChatAutoMEStore.defaultsKey, "laa.chat.autoME.enabled")

        let store = LAAChatAutoMEStore(defaults: defaults)
        XCTAssertFalse(store.enabled)
        XCTAssertFalse(LAAChatAutoMEStore.storedEnabled(in: defaults))

        store.setEnabled(true)
        XCTAssertTrue(store.enabled)
        XCTAssertTrue(LAAChatAutoMEStore.storedEnabled(in: defaults))

        let reloaded = LAAChatAutoMEStore(defaults: defaults)
        XCTAssertTrue(reloaded.enabled)

        reloaded.setEnabled(false)
        XCTAssertFalse(reloaded.enabled)
        XCTAssertFalse(LAAChatAutoMEStore.storedEnabled(in: defaults))

        defaults.set(true, forKey: LAAChatAutoMEStore.defaultsKey)
        reloaded.reload()
        XCTAssertTrue(reloaded.enabled)
    }

    // MARK: - LAAChatAutoMEPolicy

    func testAutoMEPolicyRulesCoverAllNineCategories() {
        XCTAssertEqual(LAAChatAutoMEPolicy.policyRules.count, 9)
        XCTAssertEqual(LAAChatAutoMEPolicy.policyRules.map(\.category), LAAChatAutoMEPolicy.TaskCategory.allCases)
        XCTAssertTrue(LAAChatAutoMEPolicy.manualOverrideWins)
        XCTAssertFalse(LAAChatAutoMEPolicy.manualOverrideNote.isEmpty)
    }

    func testAutoMEPolicyClassifiesDesignAndReviewToAstra() {
        let design = LAAChatAutoMEPolicy.classify("ロゴと配色のデザインを直して")
        XCTAssertEqual(design.category, .design)
        XCTAssertEqual(design.model, "gpt-6.3-astra")
        XCTAssertEqual(design.provider, "pi")
        XCTAssertEqual(design.effort, "high")

        let majorDesign = LAAChatAutoMEPolicy.classify("ブランドの3Dモデルを作って")
        XCTAssertEqual(majorDesign.category, .design)
        XCTAssertEqual(majorDesign.model, "gpt-6.3-astra")
        XCTAssertEqual(majorDesign.effort, "max")

        let review = LAAChatAutoMEPolicy.classify("この変更をレビューして監査して")
        XCTAssertEqual(review.category, .review)
        XCTAssertEqual(review.model, "gpt-6.3-astra")
        XCTAssertEqual(review.provider, "pi")
        XCTAssertEqual(review.effort, "high")
    }

    func testAutoMEPolicyClassifiesTradingToCarbon() {
        let trading = LAAChatAutoMEPolicy.classify("Gazaniaの売買ロジックをbacktestして")
        XCTAssertEqual(trading.category, .trading)
        XCTAssertEqual(trading.model, "gemini-4-carbon")
        XCTAssertEqual(trading.provider, "antigravity")
        XCTAssertEqual(trading.effort, "high")
    }

    func testAutoMEPolicyClassifiesSecurityToNeon() {
        let security = LAAChatAutoMEPolicy.classify("認証と権限の脆弱性を点検して")
        XCTAssertEqual(security.category, .security)
        XCTAssertEqual(security.model, "gemini-4-neon")
        XCTAssertEqual(security.provider, "antigravity")
        XCTAssertEqual(security.effort, "high")

        let critical = LAAChatAutoMEPolicy.classify("secretの漏洩が重大か確認して")
        XCTAssertEqual(critical.category, .security)
        XCTAssertEqual(critical.model, "gemini-4-neon")
        XCTAssertEqual(critical.effort, "xhigh")
    }

    func testAutoMEPolicyClassifiesImplementationToHeliumWithDS1214Note() {
        let implementation = LAAChatAutoMEPolicy.classify("このバグを修正してテストを足して")
        XCTAssertEqual(implementation.category, .implementation)
        XCTAssertEqual(implementation.model, "gemini-helium")
        XCTAssertEqual(implementation.provider, "antigravity")
        XCTAssertEqual(implementation.effort, "high")
        XCTAssertTrue(implementation.reason.contains("DS1214"))
        XCTAssertTrue(implementation.reason.contains("Helium"))
    }

    func testAutoMEPolicyFallsBackToHeliumForJapaneseAndEmptyInput() {
        let japanese = LAAChatAutoMEPolicy.classify("この原稿を推敲して翻訳もして")
        XCTAssertEqual(japanese.category, .japanese)
        XCTAssertEqual(japanese.model, "gemini-helium")
        XCTAssertEqual(japanese.provider, "antigravity")
        XCTAssertEqual(japanese.effort, "high")

        let empty = LAAChatAutoMEPolicy.classify("   \n ")
        XCTAssertEqual(empty.category, .quick)
        XCTAssertEqual(empty.model, "gemini-helium")
        XCTAssertEqual(empty.provider, "antigravity")
        XCTAssertEqual(empty.effort, "high")

        let quick = LAAChatAutoMEPolicy.classify("こんにちは")
        XCTAssertEqual(quick.category, .quick)
        XCTAssertEqual(quick.model, "gemini-helium")
    }

    // MARK: - LAASessionMSAMatrix

    /// Values are the `planRoute` outcomes for each grade, with Google available and exhausted.
    func testSessionMSAMatrixSeatsMatchAutomaticRouter() {
        typealias Seat = (id: String, route: LAASessionMSARoute, tier: String, main: String, sub: String, adviser: String, preset: String)
        let expected: [Seat] = [
            ("standard", .normal, "S / M / L", "Neon High", "DS1214 High", "—", "preset-neon-ds1214"),
            ("security", .normal, "S / M / L", "Neon High", "DS1214 High", "—", "preset-neon-ds1214"),
            ("critical", .normal, "Hard / Critical", "Neon XHigh", "DS1214 High", "Astra XHigh", "preset-neon-astra-helium"),
            ("trading", .normal, "全Tier", "Neon XHigh", "DS1214 High", "Astra XHigh", "preset-neon-astra-helium"),
            ("exhausted-standard", .googleExhausted, "S / M", "Opus 5.6 Medium", "DS1214 Medium", "Astra XHigh", "preset-opus-ds1214-medium"),
            ("exhausted-hard", .googleExhausted, "L / Hard（セキュリティは S から）", "Opus 5.6 High", "DS1214 High", "Astra XHigh", "preset-opus-ds1214-high"),
            ("exhausted-critical", .googleExhausted, "Critical（トレードは全Tier）", "Opus 5.6 XHigh", "DS1214 High", "Astra XHigh", "preset-opus-work-xhigh"),
            ("design", .common, "S / M", "Opus 5.6 Medium", "DS1214 Medium", "Astra XHigh", "preset-opus-ds1214-medium"),
            ("design-hard", .common, "L / Hard（セキュリティを含めば S から）", "Opus 5.6 High", "DS1214 High", "Astra XHigh", "preset-opus-ds1214-high"),
            ("design-critical", .common, "Critical（重要な3D・トレードを含めば全Tier）", "Opus 5.6 XHigh", "DS1214 High", "Astra XHigh", "preset-opus56-xhigh"),
            ("review", .common, "S / M", "Astra High", "—", "—", "—"),
            ("review-hard", .common, "L / Hard / Critical", "Astra XHigh", "—", "—", "—"),
            ("routine", .common, "M", "Hydrogen Medium", "—", "—", "—"),
            ("routine-large", .common, "L", "Hydrogen High", "—", "—", "—"),
        ]
        XCTAssertEqual(LAASessionMSAMatrix.rows.map(\.id), expected.map(\.id))
        for (row, seat) in zip(LAASessionMSAMatrix.rows, expected) {
            XCTAssertEqual(row.route, seat.route, seat.id)
            XCTAssertEqual(row.tier, seat.tier, seat.id)
            XCTAssertEqual(row.mainSeat, seat.main, seat.id)
            XCTAssertEqual(row.subSeat, seat.sub, seat.id)
            XCTAssertEqual(row.adviserSeat, seat.adviser, seat.id)
            XCTAssertEqual(row.preset, seat.preset, seat.id)
        }
        // The screen lists rows route by route; no row may be dropped or reordered by the grouping.
        XCTAssertEqual(LAASessionMSARoute.allCases.flatMap { LAASessionMSAMatrix.rows(for: $0) }, LAASessionMSAMatrix.rows)
    }

    func testSessionMSAMatrixPresetTitlesMatchRegistryLabels() {
        XCTAssertEqual(LAASessionMSAMatrix.presetTitles, [
            "preset-neon-ds1214": "Pro: Neon + V4.1 Flash (H)",
            "preset-neon-astra-helium": "Flagship: Neon + Astra + V4.1 Flash",
            "preset-opus-ds1214-medium": "Claude · Opus 5.6 + V4.1 Flash (M)",
            "preset-opus-ds1214-high": "Claude · Opus 5.6 + V4.1 Flash (H)",
            "preset-opus-work-xhigh": "Claude · Opus 5.6 XHigh + V4.1 Flash (H)",
            "preset-opus56-xhigh": "Claude · Opus 5.6 XHigh + V4.1 Flash (Iris design)",
        ])
        let used = Set(LAASessionMSAMatrix.rows.map(\.preset)).subtracting([LAASessionMSARow.none])
        XCTAssertEqual(used, Set(LAASessionMSAMatrix.presetTitles.keys))
    }

    func testSessionMSAMatrixNotesAndInvariants() {
        XCTAssertEqual(LAASessionMSAMatrix.policyVersion, "bridge-subscriptions-v2 (2026-12-22)")

        // The Opus route must read as conditional, and the fixed rows as shared.
        XCTAssertEqual(LAASessionMSARoute.googleExhausted.routeTitle, "Google枠切れ時")
        XCTAssertTrue(LAASessionMSARoute.googleExhausted.condition.contains("切れている間だけ"))
        XCTAssertTrue(LAASessionMSARoute.common.condition.contains("枠に関係なく"))

        let workers = LAASessionMSAMatrix.workersNote
        for text in ["DS1214", "通常版", "Medium / High", "pi-fireworks", "pi-deepinfra", "UltraFast は手動専用"] {
            XCTAssertTrue(workers.contains(text), text)
        }
        let colab = LAASessionMSAMatrix.colabNote
        for text in ["Muse Glimmer 1.5 30B", "Colab L4", "公開・合成データのみ", "CHiPS-Abliterated は手動専用"] {
            XCTAssertTrue(colab.contains(text), text)
        }
        XCTAssertEqual(LAASessionMSAMatrix.invariants.count, 5)
        let invariants = LAASessionMSAMatrix.invariants.joined(separator: "\n")
        for text in ["Claude Opus 5.6", "Google枠切れ時だけ", "Maxは手動のみ", "GPT-6.3 Astra", "Gemini Helium / Carbon",
                     "自動選定では使わない", "定期作業", "pi-openai-api", "停止中"] {
            XCTAssertTrue(invariants.contains(text), text)
        }

        for row in LAASessionMSAMatrix.rows {
            for seat in [row.mainSeat, row.subSeat, row.adviserSeat] {
                XCTAssertFalse(seat.contains("Helium") || seat.contains("Carbon"), "retired automatic seat: \(row.id)")
                XCTAssertFalse(seat.contains(" Max"), "Max is never automatic: \(row.id)")
            }
            XCTAssertFalse(row.mainSeat.contains("DS1214"), "DS1214 is never an automatic parent: \(row.id)")
            XCTAssertFalse(row.subSeat.contains("Astra"), "Astra is not an implementation worker: \(row.id)")
        }
    }

    // MARK: - LAAStaffModelComparison

    private func staffSetting(
        profile: String,
        revision: String,
        model: String = "gemini-4-neon",
        provider: String = "laa-pi",
        effort: String = "high",
        fast: Bool = false
    ) throws -> LAAStaffModelSetting {
        let choices: [[String: Any]] = [
            ["provider": "laa-pi", "model": "gemini-4-neon", "efforts": ["medium", "high", "xhigh"], "supports_fast": false],
            ["provider": "laa-pi", "model": "gpt-6.3-astra", "efforts": ["high", "max"], "supports_fast": true],
            ["provider": "laa-agy", "model": "gpt-6.3-astra", "efforts": ["high", "max"], "supports_fast": true],
        ]
        let raw: [[String: Any]] = [[
            "profile": profile,
            "revision": revision,
            "provider": provider,
            "model": model,
            "effort": effort,
            "fast": fast,
            "choices": choices,
        ]]
        return try XCTUnwrap(LAAStaffModelSetting.decode(["staff_settings": raw]).first)
    }

    private var staffProfileOrder: [String] {
        ([LAAStaff.monet] + LAAStaff.members(of: .employee) + [.monetUncensored]).map { "laa-\($0.rawValue)" }
    }

    private func completeStaffRows(scope: String) throws -> [LAAStaffModelSetting] {
        let prefix: String
        switch scope {
        case "default_chat": prefix = "default_chat:"
        case "voice": prefix = "voice:"
        case "default_voice": prefix = "default_voice:"
        default: prefix = ""
        }
        let raw: [[String: Any]] = staffProfileOrder.map { profile in
            [
                "profile": profile,
                "revision": prefix + "1",
                "provider": "laa-pi",
                "model": "gemini-4-neon",
                "effort": "high",
                "fast": false,
                "choices": [
                    ["provider": "laa-pi", "model": "gemini-4-neon", "efforts": ["medium", "high", "xhigh"], "supports_fast": false],
                ],
            ]
        }
        return try LAAStaffModelSetting.decode(["staff_settings": raw])
    }

    func testStaffModelComparisonSiblingScopes() {
        XCTAssertEqual(LAAStaffModelComparison.siblingScope(for: "chat"), "default_chat")
        XCTAssertEqual(LAAStaffModelComparison.siblingScope(for: "default_chat"), "chat")
        XCTAssertEqual(LAAStaffModelComparison.siblingScope(for: "voice"), "default_voice")
        XCTAssertEqual(LAAStaffModelComparison.siblingScope(for: "default_voice"), "voice")
    }

    func testStaffModelComparisonRevisionShapes() throws {
        let chat = try staffSetting(profile: "laa-monet", revision: "7")
        let defaultChat = try staffSetting(profile: "laa-monet", revision: "default_chat:7")
        let voice = try staffSetting(profile: "laa-monet", revision: "voice:7")
        let defaultVoice = try staffSetting(profile: "laa-monet", revision: "default_voice:7")

        XCTAssertTrue(LAAStaffModelComparison.revisionsValid([chat], scope: "chat"))
        XCTAssertTrue(LAAStaffModelComparison.revisionsValid([defaultChat], scope: "default_chat"))
        XCTAssertFalse(LAAStaffModelComparison.revisionsValid([chat], scope: "default_chat"))
        XCTAssertTrue(LAAStaffModelComparison.revisionsValid([voice], scope: "voice"))
        XCTAssertFalse(LAAStaffModelComparison.revisionsValid([chat], scope: "voice"))
        XCTAssertTrue(LAAStaffModelComparison.revisionsValid([defaultVoice], scope: "default_voice"))
        XCTAssertFalse(LAAStaffModelComparison.revisionsValid([voice], scope: "default_voice"))
        XCTAssertFalse(LAAStaffModelComparison.revisionsValid([chat], scope: "unknown"))
    }

    func testStaffModelComparisonMatchesSiblingRevision() throws {
        let nowChat = try staffSetting(profile: "laa-monet", revision: "7")
        let defaultChat = try staffSetting(profile: "laa-monet", revision: "default_chat:7")
        let staleChat = try staffSetting(profile: "laa-monet", revision: "default_chat:6")
        let bareChat = try staffSetting(profile: "laa-monet", revision: "7")

        XCTAssertTrue(LAAStaffModelComparison.matchesSiblingRevision(now: nowChat, defaultRow: defaultChat, channel: "chat"))
        XCTAssertFalse(LAAStaffModelComparison.matchesSiblingRevision(now: nowChat, defaultRow: staleChat, channel: "chat"))
        XCTAssertFalse(LAAStaffModelComparison.matchesSiblingRevision(now: nowChat, defaultRow: bareChat, channel: "chat"))

        let nowVoice = try staffSetting(profile: "laa-monet", revision: "voice:7")
        let defaultVoice = try staffSetting(profile: "laa-monet", revision: "default_voice:7")
        let staleVoice = try staffSetting(profile: "laa-monet", revision: "default_voice:6")
        let unprefixedVoice = try staffSetting(profile: "laa-monet", revision: "7")

        XCTAssertTrue(LAAStaffModelComparison.matchesSiblingRevision(now: nowVoice, defaultRow: defaultVoice, channel: "voice"))
        XCTAssertFalse(LAAStaffModelComparison.matchesSiblingRevision(now: nowVoice, defaultRow: staleVoice, channel: "voice"))
        XCTAssertFalse(LAAStaffModelComparison.matchesSiblingRevision(now: unprefixedVoice, defaultRow: defaultVoice, channel: "voice"))
        XCTAssertFalse(LAAStaffModelComparison.matchesSiblingRevision(now: nowVoice, defaultRow: defaultChat, channel: "voice"))
        XCTAssertFalse(LAAStaffModelComparison.matchesSiblingRevision(now: nowChat, defaultRow: defaultChat, channel: "unknown"))
    }

    func testStaffModelComparisonVerifiedCounterpartBothDirections() throws {
        let nowChat = try staffSetting(profile: "laa-monet", revision: "3")
        let defaultChat = try staffSetting(profile: "laa-monet", revision: "default_chat:3")
        let staleDefault = try staffSetting(profile: "laa-monet", revision: "default_chat:2")

        let chatMap = [defaultChat.profile: defaultChat]
        XCTAssertEqual(
            LAAStaffModelComparison.verifiedCounterpart(for: nowChat, activeScope: "chat", siblingByProfile: chatMap, siblingAvailable: true),
            defaultChat
        )
        XCTAssertNil(
            LAAStaffModelComparison.verifiedCounterpart(for: nowChat, activeScope: "chat", siblingByProfile: [staleDefault.profile: staleDefault], siblingAvailable: true)
        )
        XCTAssertNil(
            LAAStaffModelComparison.verifiedCounterpart(for: nowChat, activeScope: "chat", siblingByProfile: chatMap, siblingAvailable: false)
        )

        let nowMap = [nowChat.profile: nowChat]
        XCTAssertEqual(
            LAAStaffModelComparison.verifiedCounterpart(for: defaultChat, activeScope: "default_chat", siblingByProfile: nowMap, siblingAvailable: true),
            nowChat
        )

        let nowVoice = try staffSetting(profile: "laa-monet", revision: "voice:3")
        let defaultVoice = try staffSetting(profile: "laa-monet", revision: "default_voice:3")
        XCTAssertEqual(
            LAAStaffModelComparison.verifiedCounterpart(for: nowVoice, activeScope: "voice", siblingByProfile: [defaultVoice.profile: defaultVoice], siblingAvailable: true),
            defaultVoice
        )
        XCTAssertEqual(
            LAAStaffModelComparison.verifiedCounterpart(for: defaultVoice, activeScope: "default_voice", siblingByProfile: [nowVoice.profile: nowVoice], siblingAvailable: true),
            nowVoice
        )
    }

    func testStaffModelSettingConfirmsEqualityAcrossFields() throws {
        let base = try staffSetting(profile: "laa-monet", revision: "1", model: "gpt-6.3-astra", provider: "laa-pi", effort: "high", fast: true)
        let same = try staffSetting(profile: "laa-monet", revision: "2", model: "gpt-6.3-astra", provider: "laa-pi", effort: "high", fast: true)
        XCTAssertTrue(base.confirms(same), "revision alone must not break equality")

        let modelDiff = try staffSetting(profile: "laa-monet", revision: "1", model: "gemini-4-neon", provider: "laa-pi", effort: "high", fast: true)
        let providerDiff = try staffSetting(profile: "laa-monet", revision: "1", model: "gpt-6.3-astra", provider: "laa-agy", effort: "high", fast: true)
        let effortDiff = try staffSetting(profile: "laa-monet", revision: "1", model: "gpt-6.3-astra", provider: "laa-pi", effort: "max", fast: true)
        let fastDiff = try staffSetting(profile: "laa-monet", revision: "1", model: "gpt-6.3-astra", provider: "laa-pi", effort: "high", fast: false)
        let profileDiff = try staffSetting(profile: "laa-cmo", revision: "1", model: "gpt-6.3-astra", provider: "laa-pi", effort: "high", fast: true)

        XCTAssertFalse(base.confirms(modelDiff))
        XCTAssertFalse(base.confirms(providerDiff))
        XCTAssertFalse(base.confirms(effortDiff))
        XCTAssertFalse(base.confirms(fastDiff))
        XCTAssertFalse(base.confirms(profileDiff))
    }

    func testStaffModelComparisonRestoreRequiresCompleteMatchingDefaults() throws {
        let order = staffProfileOrder
        let active = try completeStaffRows(scope: "chat")
        let defaults = try completeStaffRows(scope: "default_chat")
        let defaultMap = Dictionary(uniqueKeysWithValues: defaults.map { ($0.profile, $0) })

        XCTAssertTrue(LAAStaffModelComparison.completeRoster(active, profileOrder: order))
        XCTAssertTrue(LAAStaffModelComparison.restoreAvailable(
            active: active, siblingByProfile: defaultMap, activeScope: "chat", siblingAvailable: true, profileOrder: order
        ))

        // Partial sibling roster: restore stays disabled.
        var partialMap = defaultMap
        partialMap.removeValue(forKey: "laa-cro")
        XCTAssertFalse(LAAStaffModelComparison.restoreAvailable(
            active: active, siblingByProfile: partialMap, activeScope: "chat", siblingAvailable: true, profileOrder: order
        ))

        // Partial active roster: restore stays disabled.
        let partialActive = active.filter { $0.profile != "laa-cro" }
        XCTAssertFalse(LAAStaffModelComparison.completeRoster(partialActive, profileOrder: order))
        XCTAssertFalse(LAAStaffModelComparison.restoreAvailable(
            active: partialActive, siblingByProfile: defaultMap, activeScope: "chat", siblingAvailable: true, profileOrder: order
        ))

        // Stale revision on one regular default: restore stays disabled.
        var staleMap = defaultMap
        staleMap["laa-cro"] = try staffSetting(profile: "laa-cro", revision: "default_chat:2")
        XCTAssertFalse(LAAStaffModelComparison.restoreAvailable(
            active: active, siblingByProfile: staleMap, activeScope: "chat", siblingAvailable: true, profileOrder: order
        ))

        // Sibling unavailable: restore stays disabled.
        XCTAssertFalse(LAAStaffModelComparison.restoreAvailable(
            active: active, siblingByProfile: defaultMap, activeScope: "chat", siblingAvailable: false, profileOrder: order
        ))

        // Restore is only for the current scope.
        XCTAssertFalse(LAAStaffModelComparison.restoreAvailable(
            active: defaults,
            siblingByProfile: Dictionary(uniqueKeysWithValues: active.map { ($0.profile, $0) }),
            activeScope: "default_chat", siblingAvailable: true, profileOrder: order
        ))

        // Voice pair also restores when complete and matching.
        let voice = try completeStaffRows(scope: "voice")
        let defaultVoice = try completeStaffRows(scope: "default_voice")
        XCTAssertTrue(LAAStaffModelComparison.restoreAvailable(
            active: voice,
            siblingByProfile: Dictionary(uniqueKeysWithValues: defaultVoice.map { ($0.profile, $0) }),
            activeScope: "voice", siblingAvailable: true, profileOrder: order
        ))
    }

    // MARK: - LAAStaffCharacterCatalog

    func testStaffCharacterCatalogCoversTwelveRegularStaffAndOneIsolatedChannel() {
        let regular = LAAStaffCharacterCatalog.regularStaff
        let isolated = LAAStaffCharacterCatalog.isolatedStaff

        XCTAssertEqual(regular.count, 12)
        XCTAssertEqual(isolated.count, 1)
        XCTAssertEqual(Set(regular.map(\.id)).count, 12, "no duplicate staff ids")
        XCTAssertEqual(regular.map(\.staff), [
            .monet, .cmo, .cfo, .cpo, .cto, .clo, .cso, .design, .researcher, .reviewer, .argus, .cro,
        ])

        for profile in regular {
            XCTAssertFalse(profile.isIsolatedChannel, "\(profile.id) must not be isolated")
            XCTAssertFalse(profile.voiceArchetype.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertFalse(profile.toneSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertEqual(profile.profileID, "laa-\(profile.staff.rawValue)")
            XCTAssertTrue(profile.localLiveSlot.hasPrefix("laa-"))
            XCTAssertEqual(profile.localLiveSlot, "laa-\(profile.staff.rawValue)")
            XCTAssertEqual(profile.name, profile.staff.name)
            XCTAssertEqual(profile.role, profile.staff.role)
            XCTAssertEqual(profile.motto, LAACopy.staffMotto(profile.staff))
            XCTAssertEqual(profile.duty, LAACopy.staffDuty(profile.staff))
            XCTAssertEqual(profile.geminiDefaultVoice, profile.staff.defaultCallVoice(engine: .geminiLive))
        }

        XCTAssertEqual(isolated.map(\.staff), [.monetUncensored])
        let isolatedProfile = isolated[0]
        XCTAssertTrue(isolatedProfile.isIsolatedChannel)
        XCTAssertEqual(isolatedProfile.profileID, "laa-\(LAAStaff.monetUncensored.rawValue)")
        XCTAssertTrue(isolatedProfile.localLiveSlot.hasPrefix("laa-"))
        XCTAssertFalse(isolatedProfile.voiceArchetype.isEmpty)
        XCTAssertFalse(isolatedProfile.toneSummary.isEmpty)
        XCTAssertNil(isolatedProfile.geminiDefaultVoice)
    }

    // MARK: - ChatTypography

    func testChatTypographyKeysDefaultsAndMonotonicScales() {
        XCTAssertEqual(ChatTypography.preferenceKey, "conduit.chatTextSize")
        XCTAssertEqual(ChatTypography.inputPreferenceKey, "conduit.composerTextSize")
        XCTAssertEqual(ChatTypography.resolve(rawValue: nil), .default)
        XCTAssertEqual(ChatTypography.inputSize(rawValue: 99), ChatTypography.defaultInputSize)

        let scales = ChatTextSize.allCases.map(\.scale)
        XCTAssertEqual(scales.count, 5)
        for index in 1..<scales.count {
            XCTAssertGreaterThan(scales[index], scales[index - 1], "scales must be strictly monotonic")
        }
    }

    func testMarkdownStylerInputScaleDefaultsAndScalesMonotonically() throws {
        let suite = "laa.settings-test.markdowninputscale.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Unset must resolve to the default input size, never 0 (.smallest).
        XCTAssertEqual(LAAMarkdownStyler.storedInputScale(in: defaults), ChatTypography.defaultInputSize.scale, accuracy: 0.0001)
        XCTAssertEqual(LAAMarkdownStyler.storedInputScale(in: defaults), 1.125, accuracy: 0.0001)

        var previous: CGFloat = 0
        for size in ChatTextSize.allCases {
            defaults.set(size.rawValue, forKey: ChatTypography.inputPreferenceKey)
            let scale = LAAMarkdownStyler.storedInputScale(in: defaults)
            XCTAssertEqual(scale, size.scale, accuracy: 0.0001)
            XCTAssertGreaterThan(scale, previous, "scales must be strictly monotonic")
            previous = scale
        }

        // Out-of-range stored values fall back to the default input size.
        defaults.set(99, forKey: ChatTypography.inputPreferenceKey)
        XCTAssertEqual(LAAMarkdownStyler.storedInputScale(in: defaults), ChatTypography.defaultInputSize.scale, accuracy: 0.0001)
    }
}
#endif
