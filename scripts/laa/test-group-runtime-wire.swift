#if LAA_BUILD
// swiftc -D LAA_BUILD Conduit/LAA/Groups/LAAGroupRuntimeWire.swift scripts/laa/test-group-runtime-wire.swift -o /tmp/lgrw && /tmp/lgrw
import Foundation

@main struct GroupRuntimeWireFixture {
    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
    }

    static func main() {
        checkCanonicalStaffArray()
        checkLegacyTopLevelFallback()
        checkMixedAndEmptyEntries()
        checkMemberOptionsNestedAndFlat()
        checkReportProvider()
        print("LAAGroupRuntimeWire: all canonical, legacy fallback, mixed/empty, member_options, and reportProvider checks passed")
    }

    private static func checkCanonicalStaffArray() {
        let listing: [String: Any] = [
            "groups": [],
            "direct": ["laa-monet": "s-direct"],
            "staff": [
                [
                    "profile": " laa-monet ",
                    "name": "Monet",
                    "role": "秘書",
                    "runtime": [
                        "provider": " laa-agy ",
                        "model": " gemini-4-neon ",
                        "effort": " high "
                    ]
                ],
                [
                    "profile": "laa-cto",
                    "name": "Ada",
                    "role": "CTO",
                    "runtime": [
                        "provider": "claude-subscription-directsdk-experimental",
                        "model": "claude-opus-5-5",
                        "effort": ""
                    ]
                ]
            ],
            "caps": ["staff_turns": 3, "depth": 2]
        ]

        let runtimes = LAAGroupRuntimeWire.staffRuntimes(listing: listing)
        expect(runtimes.count == 2, "expected 2 canonical staff runtimes, got \(runtimes.count)")
        expect(runtimes["laa-monet"] == .init(provider: "laa-agy", model: "gemini-4-neon", effort: "high"),
               "trimmed canonical monet runtime")
        expect(runtimes["laa-cto"] == .init(provider: "claude-subscription-directsdk-experimental", model: "claude-opus-5-5", effort: nil),
               "empty effort normalizes to nil")
    }

    private static func checkLegacyTopLevelFallback() {
        let listing: [String: Any] = [
            "groups": [],
            "runtime": [
                "laa-cfo": [
                    "provider": "claude",
                    "model": "claude-sonnet-5-5",
                    "effort": "medium"
                ]
            ]
        ]

        let runtimes = LAAGroupRuntimeWire.staffRuntimes(listing: listing)
        expect(runtimes.count == 1, "expected 1 legacy runtime, got \(runtimes.count)")
        expect(runtimes["laa-cfo"] == .init(provider: "claude", model: "claude-sonnet-5-5", effort: "medium"),
               "legacy top-level runtime map decoded")
    }

    private static func checkMixedAndEmptyEntries() {
        let listing: [String: Any] = [
            "staff": [
                [
                    "profile": "laa-monet",
                    "runtime": [
                        "provider": "laa-agy",
                        "model": "gemini-4-neon",
                        "effort": "xhigh"
                    ]
                ],
                [
                    "profile": "laa-cio",
                    "runtime": [
                        "provider": "   ",
                        "model": "",
                        "effort": "\n"
                    ]
                ],
                [
                    "profile": "laa-cso",
                    "runtime": NSNull()
                ],
                [
                    "profile": "   ",
                    "runtime": ["provider": "laa-agy", "model": "gemini-4-neon", "effort": "high"]
                ],
                "malformed-entry"
            ],
            "runtime": [
                "laa-monet": [
                    "provider": "stale-provider",
                    "model": "stale-model",
                    "effort": "low"
                ],
                "laa-cto": [
                    "provider": "laa-pi",
                    "model": "gpt-6.2-sol",
                    "effort": "high"
                ],
                "laa-cio": [
                    "provider": "",
                    "model": " ",
                    "effort": ""
                ],
                "   ": [
                    "provider": "laa-pi",
                    "model": "gpt-6.2-sol",
                    "effort": "medium"
                ]
            ]
        ]

        let runtimes = LAAGroupRuntimeWire.staffRuntimes(listing: listing)
        expect(runtimes.count == 2, "expected 2 non-empty runtimes in mixed payload, got \(runtimes)")
        expect(runtimes["laa-monet"] == .init(provider: "laa-agy", model: "gemini-4-neon", effort: "xhigh"),
               "canonical staff[] wins over legacy top-level runtime for same profile")
        expect(runtimes["laa-cto"] == .init(provider: "laa-pi", model: "gpt-6.2-sol", effort: "high"),
               "legacy top-level runtime fills profile absent from staff[]")
        expect(runtimes["laa-cio"] == nil, "all-empty runtime dropped")
        expect(runtimes["laa-cso"] == nil, "null runtime dropped")
    }

    private static func checkMemberOptionsNestedAndFlat() {
        let nestedPayload: [String: Any] = [
            "profile": "laa-cto",
            "runtime": [
                "provider": " laa-agy ",
                "model": " gemini-4-neon ",
                "effort": " high "
            ],
            "providers": []
        ]
        expect(LAAGroupRuntimeWire.memberOptionsRuntime(nestedPayload)
               == .init(provider: "laa-agy", model: "gemini-4-neon", effort: "high"),
               "canonical nested member_options runtime")

        let flatPayload: [String: Any] = [
            "profile": "laa-cto",
            "provider": "claude",
            "model": "claude-opus-5-5",
            "effort": "medium",
            "providers": []
        ]
        expect(LAAGroupRuntimeWire.memberOptionsRuntime(flatPayload)
               == .init(provider: "claude", model: "claude-opus-5-5", effort: "medium"),
               "legacy flat member_options fallback")

        let nestedPreferredPayload: [String: Any] = [
            "profile": "laa-cto",
            "runtime": [
                "provider": "laa-agy",
                "model": "gemini-4-neon",
                "effort": ""
            ],
            "provider": "stale-flat",
            "model": "stale-model",
            "effort": "stale-effort"
        ]
        expect(LAAGroupRuntimeWire.memberOptionsRuntime(nestedPreferredPayload)
               == .init(provider: "laa-agy", model: "gemini-4-neon", effort: nil),
               "non-empty nested runtime takes precedence over legacy flat keys without mixing stale effort")

        let emptyNestedWithFlatFallback: [String: Any] = [
            "profile": "laa-cto",
            "runtime": ["provider": "", "model": " ", "effort": ""],
            "provider": "laa-pi",
            "model": "gpt-6.2-sol",
            "effort": "high"
        ]
        expect(LAAGroupRuntimeWire.memberOptionsRuntime(emptyNestedWithFlatFallback)
               == .init(provider: "laa-pi", model: "gpt-6.2-sol", effort: "high"),
               "empty nested runtime falls back to flat keys")

        let allEmpty = LAAGroupRuntimeWire.memberOptionsRuntime([
            "profile": "laa-cto",
            "runtime": ["provider": "", "model": "", "effort": ""]
        ])
        expect(allEmpty.isEmpty, "all-empty member_options runtime yields empty Runtime")
    }

    private static func checkReportProvider() {
        // Same session + same model + omitted/empty provider keeps previous non-empty provider.
        expect(LAAGroupRuntimeWire.reportProvider(
            previousSessionID: "s-monet",
            previousModel: "gemini-4-neon",
            previousProvider: "laa-agy",
            sessionID: "s-monet",
            model: "gemini-4-neon",
            provider: nil
        ) == "laa-agy", "keeps previous provider when incoming provider is nil")

        expect(LAAGroupRuntimeWire.reportProvider(
            previousSessionID: "s-monet",
            previousModel: "gemini-4-neon",
            previousProvider: " laa-agy ",
            sessionID: "s-monet",
            model: " gemini-4-neon ",
            provider: "   "
        ) == "laa-agy", "keeps trimmed previous provider when incoming provider is blank")

        // Incoming non-empty provider always wins.
        expect(LAAGroupRuntimeWire.reportProvider(
            previousSessionID: "s-monet",
            previousModel: "gemini-4-neon",
            previousProvider: "laa-agy",
            sessionID: "s-monet",
            model: "gemini-4-neon",
            provider: " laa-pi "
        ) == "laa-pi", "incoming non-empty provider replaces previous")

        // Different model must NOT inherit previous provider.
        expect(LAAGroupRuntimeWire.reportProvider(
            previousSessionID: "s-monet",
            previousModel: "gemini-4-neon",
            previousProvider: "laa-agy",
            sessionID: "s-monet",
            model: "claude-opus-5-5",
            provider: nil
        ) == nil, "different model drops previous provider when incoming omits it")

        // Different session must NOT inherit previous provider.
        expect(LAAGroupRuntimeWire.reportProvider(
            previousSessionID: "s-direct",
            previousModel: "gemini-4-neon",
            previousProvider: "laa-agy",
            sessionID: "s-all-staff",
            model: "gemini-4-neon",
            provider: nil
        ) == nil, "different session drops previous provider when incoming omits it")

        // Empty model must NOT inherit previous provider.
        expect(LAAGroupRuntimeWire.reportProvider(
            previousSessionID: "s-monet",
            previousModel: "gemini-4-neon",
            previousProvider: "laa-agy",
            sessionID: "s-monet",
            model: "",
            provider: ""
        ) == nil, "empty model yields nil provider")

        // Empty previous provider yields nil.
        expect(LAAGroupRuntimeWire.reportProvider(
            previousSessionID: "s-monet",
            previousModel: "gemini-4-neon",
            previousProvider: "   ",
            sessionID: "s-monet",
            model: "gemini-4-neon",
            provider: nil
        ) == nil, "blank previous provider yields nil")

        // First report with provider returns trimmed provider.
        expect(LAAGroupRuntimeWire.reportProvider(
            previousSessionID: nil,
            previousModel: nil,
            previousProvider: nil,
            sessionID: "s-monet",
            model: "gemini-4-neon",
            provider: " laa-agy "
        ) == "laa-agy", "first report keeps incoming provider")
    }
}
#endif
