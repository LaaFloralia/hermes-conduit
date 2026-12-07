#if LAA_BUILD
import XCTest
@testable import Conduit

/// An employee calls the owner when asked. Calling on its own judgment and
/// calling about approvals stay off unless the owner turns them on, and the
/// Mac's own notifications are chosen kind by kind.
@MainActor
final class LAACallPolicyTests: XCTestCase {
    func testAnEmployeeCallsOnlyWhenAskedUnlessTheOwnerSaysOtherwise() {
        let settings = HermesCallSettings()
        XCTAssertTrue(settings.whenAsked)
        XCTAssertNil(settings.decides)
        XCTAssertNil(settings.alerts)
        // Saving the defaults never turns either on at the host.
        XCTAssertNil(settings.payload["decides"])
        XCTAssertNil(settings.payload["alerts"])
    }

    func testTheHostsOffSwitchesSurviveAReadAndASave() throws {
        let host: [String: Any] = ["enabled": true, "when_asked": true, "decides": false, "alerts": false,
                                   "min_gap_s": 120, "per_hour": 6, "per_day": 20]
        let settings = try XCTUnwrap(HermesCallSettings(json: host))
        XCTAssertEqual(settings.payload["decides"] as? Bool, false)
        XCTAssertEqual(settings.payload["alerts"] as? Bool, false)
        XCTAssertEqual(settings.payload["when_asked"] as? Bool, true)
        // With those off, a call the owner asked for is still available.
        let status = try XCTUnwrap(HermesCallsStatus.parse(["ok": true, "paired": true, "settings": host]))
        XCTAssertEqual(status.callbackAvailability, .available)
        var off = host
        off["when_asked"] = false
        XCTAssertEqual(HermesCallsStatus.parse(["ok": true, "paired": true, "settings": off])?.callbackAvailability, .whenAskedOff)
    }

    // MARK: Which of the Mac's notifications arrive

    func testPreferencesDecodeAndAnUnknownLevelIsNeverSilence() throws {
        let decoded = try JSONDecoder().decode(LAAWorkNotificationPreferences.self, from: Data("""
        { "kinds": { "all_staff": "alert", "routine": "quiet", "decision": "alert",
                     "calendar": "later", "atelier": "off" }, "updatedAt": null }
        """.utf8))
        XCTAssertEqual(decoded.level("routine"), .quiet)
        XCTAssertEqual(decoded.level("atelier"), .off)
        XCTAssertEqual(decoded.level("calendar"), .alert)
        XCTAssertEqual(decoded.level("missing"), .alert)
    }

    func testWhatTheOwnerMustAnswerCannotBeTurnedOff() {
        let kinds = LAAWorkNotificationPreferences.kinds
        XCTAssertEqual(kinds.map(\.id), ["all_staff", "routine", "decision", "calendar", "atelier"])
        for kind in kinds where kind.id == "decision" {
            XCTAssertEqual(kind.levels, [.alert, .quiet])
        }
        for kind in kinds where kind.id != "decision" {
            XCTAssertEqual(kind.levels, [.alert, .quiet, .off])
        }
    }

    /// Fixed 5-category notification allowlist (owner, 2026-12-07).
    func testFixedFiveCategoriesFollowTheMacAndKeepOwnersChoices() throws {
        let fresh = try JSONDecoder().decode(LAAWorkNotificationPreferences.self, from: Data("""
        { "kinds": { "all_staff": "alert", "routine": "alert", "decision": "alert",
                     "calendar": "alert", "atelier": "alert" }, "updatedAt": null }
        """.utf8))
        XCTAssertEqual(fresh.shownKinds.map(\.id), ["all_staff", "routine", "decision", "calendar", "atelier"])
        XCTAssertEqual(fresh.level("all_staff"), .alert)
        XCTAssertEqual(fresh.level("routine"), .alert)
        XCTAssertEqual(fresh.level("atelier"), .alert)
        XCTAssertEqual(fresh.shownKinds.first { $0.id == "all_staff" }?.title, "All Staff")
        XCTAssertEqual(fresh.shownKinds.first { $0.id == "routine" }?.title, "定期実行")
        XCTAssertEqual(fresh.shownKinds.first { $0.id == "decision" }?.title, "判断ボード")
        XCTAssertEqual(fresh.shownKinds.first { $0.id == "calendar" }?.title, "カレンダー予定")
        XCTAssertEqual(fresh.shownKinds.first { $0.id == "atelier" }?.title, "Atelier依頼完成")
        XCTAssertTrue(fresh.canChange("all_staff", to: .quiet))
        XCTAssertTrue(fresh.canChange("routine", to: .off))
        XCTAssertTrue(fresh.canChange("calendar", to: .off))
        XCTAssertTrue(fresh.canChange("atelier", to: .quiet))

        let chosen = try JSONDecoder().decode(LAAWorkNotificationPreferences.self, from: Data("""
        { "kinds": { "all_staff": "quiet", "routine": "off", "decision": "quiet",
                     "calendar": "alert", "atelier": "off" }, "updatedAt": "2026-12-07T08:00:00.000Z" }
        """.utf8))
        XCTAssertEqual(chosen.level("all_staff"), .quiet)
        XCTAssertEqual(chosen.level("routine"), .off)
        XCTAssertEqual(chosen.level("decision"), .quiet)
        XCTAssertEqual(chosen.level("atelier"), .off)
        XCTAssertFalse(chosen.canChange("decision", to: .off))
    }

    /// An older Bridge does not list `atelier` and rejects it: no row, no change sent.
    func testAnOlderMacHidesUnsupportedKindsAndAcceptsNoUnsupportedChange() throws {
        let legacy = try JSONDecoder().decode(LAAWorkNotificationPreferences.self, from: Data("""
        { "kinds": { "decision": "alert", "calendar": "alert" }, "updatedAt": null }
        """.utf8))
        XCTAssertEqual(legacy.shownKinds.map(\.id), ["decision", "calendar"])
        XCTAssertFalse(legacy.canChange("atelier", to: .off))
        XCTAssertTrue(legacy.canChange("calendar", to: .off))
        XCTAssertEqual(legacy.level("calendar"), .alert)
        XCTAssertFalse(legacy.canChange("unknown", to: .alert))
    }

    func testAnUnsupportedChangeNeverReachesTheMac() async {
        let model = LAAWorkNotificationSettingsModel()
        model.setForTesting(.init(kinds: ["decision": .alert, "calendar": .alert]))
        // "Paired" without credentials: any request would fail and move the phase
        // off `.loaded`, so an unchanged model shows none was attempted.
        await model.set("atelier", to: .off, bridge: LAABridgeSession(statusForTesting: .paired))
        XCTAssertEqual(model.phase, .loaded)
        XCTAssertNil(model.preferences.kinds["atelier"])
        XCTAssertNil(model.saving)
    }

    func testOneChangeSendsOnlyThatKind() throws {
        let body = try XCTUnwrap(JSONSerialization.jsonObject(
            with: LAAWorkNotificationSettingsModel.body(kind: "atelier", level: .off)) as? [String: Any])
        XCTAssertEqual(body["kinds"] as? [String: String], ["atelier": "off"])
        XCTAssertEqual(body.count, 1)
    }
}
#endif
