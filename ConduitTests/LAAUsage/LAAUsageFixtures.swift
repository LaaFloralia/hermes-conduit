#if LAA_BUILD
import Foundation
@testable import Conduit

/// Bridge `GET /v1/usage` items for the v2 Usage tests, shaped like the live
/// feed of 2026-11-25 (Bridge 21ca970b, proxy bb3b029c) with every timestamp
/// relative to `now`.
enum LAAUsageFixtures {
    /// The current second: the Usage screen evaluates freshness against the
    /// wall clock, so the fixture moves with it.
    static let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))

    static func iso(_ offset: TimeInterval) -> String {
        let formatter = ISO8601DateFormatter()
        return formatter.string(from: now.addingTimeInterval(offset))
    }

    static func window(_ label: String, _ remaining: Double?, minutes: Double?, reset: TimeInterval? = 3600) -> [String: Any] {
        var row: [String: Any] = ["label": label, "remainingPercent": remaining.map { $0 as Any } ?? NSNull()]
        if let minutes { row["windowMinutes"] = minutes }
        row["resetsAt"] = reset.map { iso($0) } ?? NSNull()
        return row
    }

    static func fable(_ remaining: Any, reset: TimeInterval? = 4 * 86_400, id: String = LAAUsageItem.fableWindowID) -> [String: Any] {
        ["id": id, "label": "Fable", "windowMinutes": 10_080, "remainingPercent": remaining,
         "resetsAt": reset.map { iso($0) } ?? NSNull()]
    }

    static func thirdParty(_ fiveHour: Any? = 88.2, _ weekly: Any? = 94.1,
                           fiveReset: TimeInterval? = nil, weeklyReset: TimeInterval? = 5 * 86_400) -> [[String: Any]] {
        var rows: [[String: Any]] = []
        if let fiveHour {
            rows.append(["id": LAAUsageItem.thirdPartyFiveHourID, "label": "Claude (3p) 5h", "windowMinutes": 300,
                         "remainingPercent": fiveHour, "resetsAt": fiveReset.map { iso($0) } ?? NSNull()])
        }
        if let weekly {
            rows.append(["id": LAAUsageItem.thirdPartyWeeklyID, "label": "Claude (3p) 7d", "windowMinutes": 10_080,
                         "remainingPercent": weekly, "resetsAt": weeklyReset.map { iso($0) } ?? NSNull()])
        }
        return rows
    }

    static func quota(_ provider: String, label: String, windows: [[String: Any]], fable: Any? = nil,
                      thirdParty: Any? = nil, available: Bool = true, observed: TimeInterval = -60,
                      group: String? = nil, groupName: String = "Google AI Pro",
                      active: Bool? = nil, reason: String = "fetch_failed") -> [String: Any] {
        var detail: [String: Any] = ["windows": windows, "freshUntil": iso(observed + 600)]
        if let fable { detail["fableWeekly"] = fable }
        if let thirdParty { detail["thirdPartyWindows"] = thirdParty }
        var row: [String: Any] = [
            "id": "provider.\(provider).quota", "kind": "quota", "label": label, "unit": "percent",
            "source": "codexbar-usage-proxy", "stale": false, "estimated": false, "expired": false,
        ]
        if available {
            let lowest = windows.compactMap { $0["remainingPercent"] as? Double }.min() ?? 0
            row.merge(["value": lowest, "observedAt": iso(observed), "availability": "available", "detail": detail]) { _, new in new }
        } else {
            row.merge(["value": NSNull(), "observedAt": NSNull(), "availability": "unavailable", "nullReason": reason]) { _, new in new }
        }
        if let group { row["group"] = group; row["groupName"] = groupName }
        if let active { row["active"] = active }
        return row
    }

    static func google(_ sub: String, active: Bool, fiveHour: Double?, weekly: Double?,
                       available: Bool = true, thirdParty: Any? = nil, label: String? = nil) -> [String: Any] {
        quota("google-ai-pro-\(sub)", label: label ?? "Google \(sub.capitalized)",
              windows: [window("5時間", fiveHour, minutes: 300, reset: 2 * 3600), window("週間", weekly, minutes: 10_080, reset: 3 * 86_400)],
              thirdParty: thirdParty, available: available, group: "google-ai-pro", active: active)
    }

    /// Multi-Ultra feed (2026-12-09): Claude Ultra + primary AI Ultra + AI Ultra 2
    /// (and optional AI Ultra 3 / legacy pool accounts).
    static func multiUltraRows(fable fableValue: Any? = fable(32.0),
                               ultraActive: Bool = true,
                               ultra2Active: Bool = false,
                               ultra2Available: Bool = true,
                               includeUltra3: Bool = false,
                               includeLegacyPool: Bool = false) -> [[String: Any]] {
        var list: [[String: Any]] = [
            quota("claude", label: "Claude", windows: [window("Session", 80, minutes: 300, reset: 7200),
                                                       window("Weekly", 49, minutes: 10_080, reset: 4 * 86_400)],
                  fable: fableValue),
            google("ultra", active: ultraActive, fiveHour: 91, weekly: 88,
                   thirdParty: thirdParty(96.0, 92.5), label: "Gemini primary@example.com"),
            google("ultra2", active: ultra2Active, fiveHour: ultra2Available ? 74 : nil, weekly: ultra2Available ? 62 : nil,
                   available: ultra2Available, thirdParty: ultra2Available ? thirdParty(84.0, 79.5) : nil,
                   label: "Gemini second@example.com"),
        ]
        if includeUltra3 {
            list.append(google("ultra3", active: false, fiveHour: 55, weekly: 44,
                               thirdParty: thirdParty(70.0, 65.0), label: "Gemini third@example.com"))
        }
        if includeLegacyPool {
            list.append(google("sub2", active: false, fiveHour: 83, weekly: 75))
            list.append(google("sub3", active: false, fiveHour: 20, weekly: 30))
        }
        return list
    }

    static func multiUltraItems(fable: Any? = fable(32.0),
                                ultraActive: Bool = true,
                                ultra2Active: Bool = false,
                                ultra2Available: Bool = true,
                                includeUltra3: Bool = false,
                                includeLegacyPool: Bool = false) throws -> [LAAUsageItem] {
        try decode(multiUltraRows(fable: fable, ultraActive: ultraActive, ultra2Active: ultra2Active,
                                  ultra2Available: ultra2Available, includeUltra3: includeUltra3,
                                  includeLegacyPool: includeLegacyPool))
    }

    /// Muse's weekly Free allowance as Bridge passes usage-meters' reading
    /// (no reset time: Muse shows a day only).
    static func muse(_ account: String, active: Bool, weekly: Double?, available: Bool = true,
                     reason: String = "fetch_failed") -> [String: Any] {
        quota("muse-\(account)", label: account, windows: [window("週間", weekly, minutes: 10_080, reset: nil)],
              available: available, group: "muse", groupName: "Muse", active: active, reason: reason)
    }

    /// Codex 7d 66, Claude 5h 80 / 7d 49 / Fable `fable`, Google Ultra
    /// 91 / 88, Sub2 (in use) 83 / 75, Sub3 20 / 30, Sub4 not signed in;
    /// Muse1 (in use) 94, Muse2 unread, Muse3 signed out; OpenCode and a balance.
    static func rows(fable fableValue: Any? = fable(32.0), googleActive: [String: Bool] = ["sub2": true, "sub3": false, "sub4": false]) -> [[String: Any]] {
        [
            quota("codex", label: "Codex", windows: [window("Weekly", 66, minutes: 10_080, reset: 3 * 86_400)]),
            quota("opencode-go", label: "OpenCode", windows: [window("週間", 72, minutes: 10_080)]),
            quota("claude", label: "Claude", windows: [window("Session", 80, minutes: 300, reset: 7200),
                                                       window("Weekly", 49, minutes: 10_080, reset: 4 * 86_400)],
                  fable: fableValue),
            google("ultra", active: googleActive["ultra"] ?? false, fiveHour: 91, weekly: 88),
            google("sub2", active: googleActive["sub2"] ?? false, fiveHour: 83, weekly: 75),
            google("sub3", active: googleActive["sub3"] ?? false, fiveHour: 20, weekly: 30),
            google("sub4", active: googleActive["sub4"] ?? false, fiveHour: nil, weekly: nil, available: false),
            muse("Muse1", active: true, weekly: 94),
            muse("Muse2", active: false, weekly: nil, available: false),
            muse("Muse3", active: false, weekly: nil, available: false, reason: "auth_required"),
            ["id": "provider.venice.balance", "kind": "balance", "label": "Venice", "value": 0, "unit": "usd",
             "source": "codexbar-usage-proxy", "observedAt": iso(-60), "availability": "available",
             "stale": false, "estimated": false, "expired": false, "detail": ["currency": "USD", "freshUntil": iso(540)]],
        ]
    }

    /// AI Ultra (Others) items for one Ultra account as Bridge maps them
    /// (`provider.google-ai-ultra[<N>]-others.<key>`); a nil value is unread.
    static func benefitRows(seat: Int, flow: Double? = 18000, apiCredit: Double? = 17358.03,
                            colab: Double? = nil) -> [[String: Any]] {
        let group = seat == 1 ? "google-ai-ultra-others" : "google-ai-ultra\(seat)-others"
        let name = seat == 1 ? "AI Ultra (Others)" : "AI Ultra \(seat) (Others)"
        func row(_ key: String, _ value: Double?, unit: String, detail: [String: Any] = [:]) -> [String: Any] {
            var item: [String: Any] = ["id": "provider.\(group).\(key)", "kind": "balance", "label": key,
                "unit": unit, "source": "codexbar-usage-proxy", "observedAt": iso(-3600),
                "availability": value == nil ? "unavailable" : "available", "stale": false, "estimated": false,
                "expired": false, "group": group, "groupName": name, "detail": detail]
            item["value"] = value ?? NSNull()
            if value == nil { item["nullReason"] = "not_configured" }
            return item
        }
        return [
            row("api-credit", apiCredit, unit: "jpy", detail: ["grantedAmount": 17393]),
            row("flow", flow, unit: "credits", detail: ["grantedAmount": 25000]),
            row("flow-music", nil, unit: "credits"),
            row("colab", colab ?? (seat == 1 ? 1500 : 2617.52), unit: "CU", detail: ["grantedAmount": 2000]),
            row("storage", 2e10, unit: "bytes", detail: ["totalBytes": 3e13]),
        ]
    }

    static func decode(_ rows: [[String: Any]]) throws -> [LAAUsageItem] {
        try JSONDecoder().decode([LAAUsageItem].self, from: JSONSerialization.data(withJSONObject: rows))
    }

    static func items(fable: Any? = fable(32.0), googleActive: [String: Bool] = ["sub2": true, "sub3": false, "sub4": false]) throws -> [LAAUsageItem] {
        try decode(rows(fable: fable, googleActive: googleActive))
    }
}
#endif
