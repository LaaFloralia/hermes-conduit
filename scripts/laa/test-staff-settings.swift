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
        print("staff settings: capabilities, revision, readback, downgrade and malformed/legacy replies passed")
    }
}
#endif
