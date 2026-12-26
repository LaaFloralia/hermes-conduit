#if LAA_BUILD
import Foundation
import XCTest
@testable import Conduit

/// Build lanes at the bottom of Usage (2026-12-26): Xcode Cloud's 25-hour
/// month and Grok Build Mac VM's shared weekly share, from Bridge's standard
/// quota items. Missing or unusable readings stay unknown, never 0.
@MainActor
final class LAABuildMeterTests: XCTestCase {
    private typealias F = LAAUsageFixtures
    private typealias M = LAABuildMeterModel
    private let now = LAAUsageFixtures.now

    private func build(_ provider: String, value: Double?, reset: TimeInterval? = 5 * 86_400,
                       observedAt: Any? = nil, estimated: Any? = nil, additional: Any? = nil,
                       topLevelEstimated: Bool = false, available: Bool = true,
                       reason: String = "fetch_failed", source: String = "bridge-build") -> [String: Any] {
        var detail: [String: Any] = [
            "windows": [["label": "Monthly", "remainingPercent": value.map { $0 as Any } ?? NSNull(),
                         "resetsAt": reset.map { F.iso($0) as Any } ?? NSNull()]],
            "freshUntil": F.iso(540),
        ]
        if let observedAt { detail["buildObservedAt"] = observedAt }
        if let estimated { detail["buildEstimated"] = estimated }
        if let additional { detail["additionalUsageUsd"] = additional }
        var row: [String: Any] = [
            "id": "provider.\(provider).quota", "kind": "quota", "label": "feed label", "unit": "percent",
            "source": source, "stale": false, "estimated": topLevelEstimated, "expired": false,
        ]
        if available {
            row.merge(["value": value.map { $0 as Any } ?? NSNull(), "observedAt": F.iso(-60),
                       "availability": "available", "detail": detail]) { _, new in new }
        } else {
            row.merge(["value": NSNull(), "observedAt": NSNull(), "availability": "unavailable",
                       "nullReason": reason]) { _, new in new }
        }
        return row
    }

    private func rows(_ feed: [[String: Any]]) throws -> [LAABuildMeterRow] {
        M.rows(try F.decode(feed), now: now)
    }

    private func jst(_ offset: TimeInterval) -> String { M.jst(now.addingTimeInterval(offset)) }

    // MARK: Wire

    func testBuildDetailFieldsDecodeAndMalformedValuesReadAsAbsent() throws {
        let items = try F.decode([
            build("xcode-cloud", value: 85.12345, observedAt: F.iso(-3600), estimated: false),
            build("grok-build-vm", value: 40, observedAt: 42, estimated: "yes", additional: "free"),
        ])
        XCTAssertEqual(items.count, 2, "a malformed build field never drops the item")
        XCTAssertEqual(items[0].detail?.buildEstimated?.value, false)
        XCTAssertEqual(items[0].detail?.buildObservedAt?.value, F.iso(-3600))
        XCTAssertNil(items[0].detail?.additionalUsageUsd?.value)
        XCTAssertNil(items[1].detail?.buildObservedAt?.value)
        XCTAssertNil(items[1].detail?.buildEstimated?.value)
        XCTAssertNil(items[1].detail?.additionalUsageUsd?.value)
        // An older Bridge sends none of them.
        let old = try F.decode([F.quota("grok-bot", label: "Grok", windows: [F.window("Weekly", 27.5, minutes: 10_080)])])
        XCTAssertNil(old[0].detail?.buildObservedAt)
        XCTAssertNil(old[0].detail?.buildEstimated)
        XCTAssertNil(old[0].detail?.additionalUsageUsd)
    }

    // MARK: Xcode Cloud

    func testXcodeCloudReadsHoursUsedAndLeftFromThePercentage() throws {
        let row = try XCTUnwrap(rows([build("xcode-cloud", value: 85.12345, observedAt: F.iso(-3600), estimated: false)]).first)
        XCTAssertEqual(row.id, M.xcodeCloudID)
        XCTAssertEqual(row.name, "Xcode Cloud")
        XCTAssertEqual(row.remainingPercent, 85.12345)
        // 1500 min × 85.12345% = 1276.85 → 1277 left, 223 used.
        XCTAssertEqual(row.remainingMinutes, 1277)
        XCTAssertEqual(row.usedMinutes, 223)
        XCTAssertEqual(try XCTUnwrap(row.usedPercent), 14.87655, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(row.usedFraction), 0.1487655, accuracy: 1e-9)
        XCTAssertEqual(row.basis, .calibrated)
        XCTAssertEqual(M.result(row), "21h 17m Left")
        XCTAssertEqual(M.noteLines(row), [
            "Used 3h 43m / 25h · 14.88%",
            "Reset \(jst(5 * 86_400)) · Calibrated \(jst(-3600))",
        ])
        XCTAssertNil(row.additionalText, "Xcode Cloud has no additional usage line")
    }

    func testXcodeCloudLabelsAnEstimateAndNamesResetInJST() throws {
        let estimate = try XCTUnwrap(rows([build("xcode-cloud", value: 100, observedAt: F.iso(-7200), estimated: true)]).first)
        XCTAssertEqual(estimate.basis, .estimate)
        XCTAssertEqual(M.result(estimate), "25h Left")
        XCTAssertEqual(M.noteLines(estimate).first, "Used 0m / 25h · 0%")
        XCTAssertEqual(M.basisText(estimate), "Estimate \(jst(-7200))")
        // The top-level estimate flag stands in when the detail does not say.
        let fallback = try XCTUnwrap(rows([build("xcode-cloud", value: 50, topLevelEstimated: true)]).first)
        XCTAssertEqual(fallback.basis, .estimate)
        XCTAssertEqual(M.basisText(fallback), "Estimate")
        // Nothing said either way: no claim of calibration.
        let silent = try XCTUnwrap(rows([build("xcode-cloud", value: 50)]).first)
        XCTAssertNil(silent.basis)
        XCTAssertNil(M.basisText(silent))
        XCTAssertEqual(M.result(silent), "12h 30m Left")
        // A fixed instant: 2027-01-01T00:00:00+09:00 reads as 1/1 0:00 JST.
        XCTAssertEqual(M.jst(try XCTUnwrap(LAAUsageItem.date("2026-12-31T15:00:00Z"))), "1/1 0:00 JST")
    }

    func testXcodeCloudFullyUsedIsAMeasuredZeroNotUnknown() throws {
        let row = try XCTUnwrap(rows([build("xcode-cloud", value: 0, estimated: false)]).first)
        XCTAssertEqual(row.remainingPercent, 0)
        XCTAssertEqual(row.remainingMinutes, 0)
        XCTAssertEqual(row.usedMinutes, 1500)
        XCTAssertEqual(row.usedFraction, 1)
        XCTAssertEqual(M.result(row), "0m Left")
    }

    // MARK: Grok Build Mac VM

    func testGrokBuildVMReadsSharedWeeklyUsedAndAdditionalZeroOnlyForNumericZero() throws {
        let row = try XCTUnwrap(rows([build("grok-build-vm", value: 72.5, reset: 3 * 86_400, additional: 0)]).last)
        XCTAssertEqual(row.id, M.grokBuildVMID)
        XCTAssertEqual(row.name, "Grok Build Mac VM")
        XCTAssertNil(row.remainingMinutes, "Grok has no hour allowance")
        XCTAssertEqual(row.usedPercent, 27.5)
        XCTAssertEqual(M.result(row), "Used 27.5%")
        XCTAssertEqual(row.additionalText, "$0")
        XCTAssertEqual(M.noteLines(row), ["Shared weekly", "Reset \(jst(3 * 86_400))", "Additional $0"])
        XCTAssertEqual(M.additionalText(1.25), "$1.25")
        for value in [nil, -1, "0"] as [Any?] {
            let other = try XCTUnwrap(rows([build("grok-build-vm", value: 72.5, additional: value)]).last)
            XCTAssertEqual(other.additionalText, LAAWidgetUsageBuilder.notFetched, "\(String(describing: value))")
            XCTAssertEqual(M.noteLines(other).last, "Additional 未取得")
        }
        let null = try XCTUnwrap(rows([build("grok-build-vm", value: 72.5, additional: NSNull())]).last)
        XCTAssertEqual(null.additionalText, LAAWidgetUsageBuilder.notFetched)
    }

    func testGrokBuildVMDoesNotReadTheGrokBotItem() throws {
        let items = try F.decode([F.quota("grok-bot", label: "Grok Bot / Build", windows: [F.window("Weekly", 27.5, minutes: 10_080)])])
        let row = try XCTUnwrap(M.rows(items, now: now).last)
        XCTAssertFalse(row.isReported)
        XCTAssertFalse(row.isKnown)
        XCTAssertNil(row.additionalText)
        XCTAssertEqual(LAAUsageCardModel.item("grok-bot", in: items)?.id, "provider.grok-bot.quota",
                       "the Grok Bot card keeps its own item")
    }

    // MARK: Unknown, never zero

    func testMissingUnavailableOutOfRangeAndPastResetReadUnknownNeverZero() throws {
        let missing = try rows([])
        XCTAssertEqual(missing.map(\.id), [M.xcodeCloudID, M.grokBuildVMID])
        for row in missing {
            XCTAssertFalse(row.isReported)
            XCTAssertNil(row.remainingPercent)
            XCTAssertNil(row.usedFraction, "an empty track, not a full or empty meter")
            XCTAssertNil(row.usedMinutes)
            XCTAssertNil(M.result(row))
            XCTAssertEqual(M.noteLines(row), [LAAWidgetUsageBuilder.notFetched])
        }
        let unavailable = try rows([build("xcode-cloud", value: nil, available: false, reason: "auth_required"),
                                    build("grok-build-vm", value: nil, available: false)])
        XCTAssertEqual(unavailable.map(\.unreadLabel), ["要ログイン", nil])
        XCTAssertEqual(M.noteLines(unavailable[0]), ["要ログイン"])
        XCTAssertEqual(M.noteLines(unavailable[1]), [LAAWidgetUsageBuilder.notFetched, "Additional 未取得"])
        XCTAssertTrue(unavailable.allSatisfy { $0.usedFraction == nil && M.result($0) == nil })

        for value in [-0.1, 100.00001] {
            let row = try XCTUnwrap(rows([build("xcode-cloud", value: value)]).first)
            XCTAssertNil(row.remainingPercent, "\(value)")
            XCTAssertNil(row.usedMinutes, "\(value)")
        }
        let nullValue = try XCTUnwrap(rows([build("xcode-cloud", value: nil)]).first)
        XCTAssertTrue(nullValue.isReported)
        XCTAssertNil(nullValue.remainingPercent)

        let pastReset = try XCTUnwrap(rows([build("xcode-cloud", value: 60, reset: -1, estimated: false)]).first)
        XCTAssertNil(pastReset.remainingPercent, "a month past its reset no longer holds that share")
        XCTAssertNil(pastReset.resetsAt)
        XCTAssertEqual(pastReset.unreadLabel, "更新待ち")
        XCTAssertEqual(M.noteLines(pastReset), ["更新待ち", "Calibrated"])

        // No reset from the source: the share stands, with no made-up reset.
        let noReset = try XCTUnwrap(rows([build("grok-build-vm", value: 10, reset: nil)]).last)
        XCTAssertEqual(noReset.usedPercent, 90)
        XCTAssertNil(noReset.resetsAt)
        XCTAssertEqual(M.noteLines(noReset), ["Shared weekly", "Additional 未取得"])
    }

    // MARK: Scope

    func testOnlyTheTwoBuildLanesAreListedAndNotAsServiceCards() throws {
        let items = try F.decode([
            build("xcode-cloud", value: 80), build("grok-build-vm", value: 70),
            build("jev", value: 50), build("google-cloud", value: 50), build("codex-api", value: 50),
        ])
        XCTAssertEqual(M.rows(items, now: now).map(\.name), ["Xcode Cloud", "Grok Build Mac VM"])
        let groups = LAAUsageGroup.displayGroups(items).map(\.id)
        XCTAssertFalse(groups.contains("provider.xcode-cloud"))
        XCTAssertFalse(groups.contains("provider.grok-build-vm"))
        XCTAssertNil(LAAUsageGauge.lowestWeeklyRemaining(items), "build lanes never move Work's gauge")
        XCTAssertEqual(M.duration(minutes: 45), "45m")
        XCTAssertEqual(M.duration(minutes: 60), "1h")
        XCTAssertEqual(M.duration(minutes: -5), "0m")
    }
}
#endif
