#if LAA_BUILD
import XCTest
@testable import Conduit

/// New Session closes itself after a confirmed start (owner, 2026-12-10).
final class LAAWorkLauncherClosingTests: XCTestCase {
    func testPersistentRequiresBothExactAstraAndCapablePiBridge() throws {
        func supports(_ provider: String, _ model: String, advertised: Bool = true) throws -> Bool {
            var fields: [String: Any] = ["id": "p", "label": "A", "provider": provider, "model": model,
                                         "effort": "high", "fast": true]
            if advertised { fields["persistent"] = true }
            let data = try JSONSerialization.data(withJSONObject: fields)
            return try JSONDecoder().decode(LAAWorkSessionOptions.Profile.self, from: data).supportsPersistent
        }
        XCTAssertTrue(try supports("pi", "gpt-6.3-astra"))
        XCTAssertFalse(try supports("pi", "gpt-6.3-astra", advertised: false))
        XCTAssertFalse(try supports("pi", "gpt-6.2-astra"))
        XCTAssertFalse(try supports("pi-openai-api", "gpt-6.3-astra"))
        XCTAssertFalse(try supports("pi-google", "gemini-4-neon"))
    }

    func testConfirmedStartClosesAtOnceAndOnlyOnce() {
        var closing = LAAWorkLauncherClosing()
        XCTAssertTrue(closing.requestClose())
        XCTAssertFalse(closing.requestClose())
        XCTAssertFalse(closing.editorDismissed())
    }

    func testStartFromFullEditorWaitsForEditorToFinishClosing() {
        var closing = LAAWorkLauncherClosing()
        closing.editorOpened()
        XCTAssertFalse(closing.requestClose(), "Closing mid-transition is dropped by UIKit")
        XCTAssertTrue(closing.waitingForEditor)
        XCTAssertTrue(closing.editorDismissed())
        XCTAssertTrue(closing.closed)
        XCTAssertFalse(closing.requestClose())
    }

    func testEditorClosedWithoutStartDoesNotCloseLauncher() {
        var closing = LAAWorkLauncherClosing()
        closing.editorOpened()
        XCTAssertFalse(closing.editorDismissed())
        XCTAssertFalse(closing.closed)
        XCTAssertTrue(closing.requestClose())
    }

    func testDraftRestoresExplicitModelProjectFastAndModeOnlyForThePairedDevice() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var seat = LAAWorkSessionOptions.Profile(id: "p", label: "A", provider: "pi", model: "a", effort: "max", fast: true)
        seat.manual = true; seat.metered = false
        let saved = LAAWorkLaunchChoices(project: "manual", model: .init(seat, fast: true, harness: "pi"), bypass: false)
        saved.save("one", in: defaults)
        let reopened = LAAWorkLaunchChoices.load("one", in: defaults)
        XCTAssertEqual(reopened, saved)
        XCTAssertEqual(reopened.projectID(openedFrom: ""), "manual")
        XCTAssertEqual(reopened.projectID(openedFrom: "explicit"), "explicit")
        XCTAssertTrue(reopened.model?.matches(seat) == true)
        XCTAssertTrue(LAAWorkLaunchChoices.load("two", in: defaults).bypass)
        XCTAssertFalse(LAAWorkModelSelection.isAllowedInitialDefault(seat))
        seat.metered = true
        XCTAssertFalse(reopened.model?.matches(seat) == true)
        seat.metered = false; seat.available = false
        XCTAssertFalse(reopened.model?.matches(seat) == true)
        seat.available = true
        // Descriptive billing text changes on the same unmetered seat do not invalidate a saved pick,
        // while stricter constraints (nonConfidential/nonCommercial/onHold false -> true) still reject.
        seat.billing = "ChatGPT Pro 定額 · Pi"
        XCTAssertTrue(reopened.model?.matches(seat) == true)
        seat.nonConfidential = true
        XCTAssertFalse(reopened.model?.matches(seat) == true)
        seat.nonConfidential = false; seat.onHold = true
        XCTAssertFalse(reopened.model?.matches(seat) == true)
        seat.onHold = false
        var newer = saved; newer.project = "other"; newer.save("one", in: defaults)
        saved.consume("one", in: defaults)
        XCTAssertEqual(LAAWorkLaunchChoices.load("one", in: defaults), newer)
        newer.consume("one", in: defaults)
        let fresh = LAAWorkLaunchChoices.load("one", in: defaults)
        XCTAssertTrue(fresh.bypass)
        XCTAssertEqual(fresh.projectID(openedFrom: ""), "")
        XCTAssertNil(fresh.model)
    }

    func testPromotedPiGoogleDefaultAndExplicitNonConfidentialFalseAreRespected() throws {
        let json = #"""
        {"profiles":[
          {"id":"neon-high","label":"Gemini 4 Neon","provider":"antigravity","model":"gemini-4-neon","effort":"high","fast":false,"billing":"Pro優先 → Ultra · 開始時固定"},
          {"id":"pi-neon-high","label":"Gemini 4 Neon","provider":"pi-google","model":"gemini-4-neon","effort":"high","fast":false,"manual":true,"metered":false,"nonConfidential":false,"billing":"Google AI Ultra · Pi（最優先・Ultra1→Ultra2自動ローテ・枯渇時Antigravityへ）"}
        ],"defaultProfile":"pi-neon-high","defaultMode":"bypass"}
        """#
        let options = try JSONDecoder().decode(LAAWorkSessionOptions.self, from: Data(json.utf8))
        let piModel = try XCTUnwrap(LAAWorkModelSelection.model(of: "pi-neon-high", in: options))
        XCTAssertFalse(piModel.nonConfidential, "explicit nonConfidential=false overrides hardcoded pi-google fallback")
        XCTAssertEqual(LAAWorkModelSelection.initialDefaultProfile(in: options, last: nil).profile, "pi-neon-high")
    }

    func testStartTitleFollowsPhase() {
        XCTAssertEqual(LAAWorkLaunchStartBar.title(for: nil), "開始")
        XCTAssertEqual(LAAWorkLaunchStartBar.title(for: .submitting), "開始しています…")
        XCTAssertEqual(LAAWorkLaunchStartBar.title(for: .reconciling), "Macの記録を確認しています…")
    }
}
#endif
