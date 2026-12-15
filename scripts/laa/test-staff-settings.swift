#if LAA_BUILD
// swiftc -D LAA_BUILD Conduit/LAA/Chats/LAAStaffModelSetting.swift scripts/laa/test-staff-settings.swift -o /tmp/staff-settings
import Foundation

@main struct StaffSettingsChecks {
    static func main() throws {
        let choices: [[String: Any]] = [
            ["provider": "laa-pi", "model": "gemini-4-neon", "efforts": ["medium", "high"], "supports_fast": false],
            ["provider": "laa-pi", "model": "gpt-6.3-astra", "efforts": ["high", "max"], "supports_fast": true]
        ]
        let input: [String: Any] = ["profile": "laa-cto", "choices": choices, "revision": "a",
                                    "provider": "laa-pi", "model": "gpt-6.3-astra", "effort": "max", "fast": true]
        let rows = try LAAStaffModelSetting.decode(["staff_settings": [input]])
        let original = rows[0]
        precondition(original.params?["fast"] as? Bool == true)
        precondition(original.params?["revision"] as? String == "a")
        var next = original.selecting(original.choices[0])!
        precondition(next.effort == "high" && !next.fast && !next.confirms(original))
        next.fast = true
        precondition(next.params == nil)
        next.fast = false
        next.effort = "max"
        precondition(next.params == nil)
        precondition((try? LAAStaffModelSetting.decode(["staff": [input]])) == nil)
        precondition((try? LAAStaffModelSetting.decode(["staff_settings": [input, input]])) == nil)
        let monetRow: [String: Any] = ["profile": "laa-monet", "choices": choices, "revision": "m",
                                       "provider": "laa-pi", "model": "gemini-4-neon", "effort": "high", "fast": false]
        let uncRow: [String: Any] = ["profile": "laa-monet-uncensored", "choices": choices, "revision": "u",
                                     "provider": "laa-pi", "model": "gemini-4-neon", "effort": "high", "fast": false]
        let dotsRow: [String: Any] = ["profile": "laa-monet-dots", "choices": choices, "revision": "d",
                                      "provider": "laa-pi", "model": "gemini-4-neon", "effort": "high", "fast": false]
        let unknownRow: [String: Any] = ["profile": "laa-soap", "choices": choices, "revision": "s",
                                         "provider": "laa-pi", "model": "gemini-4-neon", "effort": "high", "fast": false]
        let unsorted = try LAAStaffModelSetting.decode(["staff_settings": [dotsRow, uncRow, input, monetRow, unknownRow]])
        let sorted = LAAStaffModelSetting.ordered(unsorted, profileOrder: ["laa-monet", "laa-cto", "laa-monet-uncensored", "laa-monet-dots"])
        precondition(sorted.map(\.profile) == ["laa-monet", "laa-cto", "laa-monet-uncensored", "laa-monet-dots"])
        // Identical duplicate choices collapse cleanly.
        let dupRow: [String: Any] = ["profile": "laa-cto", "choices": [choices[0], choices[0], choices[1]], "revision": "dup",
                                     "provider": "laa-pi", "model": "gpt-6.3-astra", "effort": "max", "fast": true]
        let decodedDup = try LAAStaffModelSetting.decode(["staff_settings": [dupRow]])[0]
        precondition(decodedDup.choices.count == 2 && decodedDup.current?.supportsFast == true && decodedDup.params != nil)
        let astraOnly = LAAStaffModelSetting.Choice(model: "gpt-6.3-astra", provider: "laa-pi", efforts: ["high"], supportsFast: false)
        let voice = LAAStaffModelSetting(profile: "laa-test", revision: "voice:1", choices: [astraOnly],
                                         model: astraOnly.model, provider: astraOnly.provider, effort: "high", fast: false)
        let common = LAAStaffModelSetting.commonChoices([rows[0], voice])
        precondition(common == [astraOnly])
        precondition(LAAStaffModelSetting.commonChoices([]).isEmpty)
        precondition(voice.applying(model: astraOnly.model, provider: astraOnly.provider, effort: "max") == nil)
        precondition(voice.applying(model: astraOnly.model, provider: astraOnly.provider, effort: "high", fast: true) == nil)
        precondition(rows[0].applying(model: astraOnly.model, provider: astraOnly.provider, effort: "high")?.revision == rows[0].revision)
        // Conflicting duplicate capabilities for the same (provider, model) are rejected in BOTH orders.
        let fastOn: [String: Any] = ["provider": "laa-pi", "model": "gpt-6.3-astra", "efforts": ["high", "max"], "supports_fast": true]
        let fastOff: [String: Any] = ["provider": "laa-pi", "model": "gpt-6.3-astra", "efforts": ["high", "max"], "supports_fast": false]
        let conflictA: [String: Any] = ["profile": "laa-cto", "choices": [fastOn, fastOff, choices[0]], "revision": "ca",
                                        "provider": "laa-pi", "model": "gpt-6.3-astra", "effort": "max", "fast": true]
        let conflictB: [String: Any] = ["profile": "laa-cto", "choices": [fastOff, fastOn, choices[0]], "revision": "cb",
                                        "provider": "laa-pi", "model": "gpt-6.3-astra", "effort": "max", "fast": true]
        let decodedA = try LAAStaffModelSetting.decode(["staff_settings": [conflictA]])[0]
        let decodedB = try LAAStaffModelSetting.decode(["staff_settings": [conflictB]])[0]
        precondition(decodedA.choices.count == 1 && decodedB.choices.count == 1)
        precondition(decodedA.current == nil && decodedB.current == nil)
        precondition(decodedA.params == nil && decodedB.params == nil)
        precondition(decodedA.selecting(decodedA.choices[0])?.model == "gemini-4-neon")
        // Gemini 4 Carbon on laa-agy offers only true upstream low/medium/high (no fake xhigh);
        // switching from Neon xhigh explicitly selects Carbon's supported ceiling (`high`).
        let carbonChoice: [String: Any] = ["provider": "laa-agy", "model": "gemini-4-carbon", "efforts": ["low", "medium", "high"], "supports_fast": false]
        let neonXHighChoice: [String: Any] = ["provider": "laa-pi", "model": "gemini-4-neon", "efforts": ["medium", "high", "xhigh"], "supports_fast": false]
        let monetCarbonRow: [String: Any] = ["profile": "laa-monet", "choices": [neonXHighChoice, carbonChoice], "revision": "c1",
                                             "provider": "laa-pi", "model": "gemini-4-neon", "effort": "xhigh", "fast": false]
        let decodedMonet = try LAAStaffModelSetting.decode(["staff_settings": [monetCarbonRow]])[0]
        let switchedToCarbon = decodedMonet.selecting(decodedMonet.choices[1])!
        precondition(switchedToCarbon.model == "gemini-4-carbon" && switchedToCarbon.provider == "laa-agy")
        precondition(switchedToCarbon.effort == "high" && switchedToCarbon.params?["effort"] as? String == "high")
        print("staff settings: capabilities, ordering, duplicate/conflict canonicalization, revision, readback, downgrade and malformed/legacy replies passed")
    }
}
#endif
