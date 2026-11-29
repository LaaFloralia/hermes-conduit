#if LAA_BUILD
import Foundation

/// Owner-facing search must never expose internal AI/tool turns. Keep every
/// branch byte-for-byte equivalent to bridge/src/search/internal-filter.mjs.
enum LAASearchInternalFilter {
    private static let internalTokens = [
        "[laa-internal]", "[monet-inbox]", "[session-return]", "[session-dispatch]",
        "<laa-work-directive>", "</laa-work-directive>",
    ]
    private static let internalKinds: Set<String> = [
        "internal", "hidden", "internal_notification", "laa_internal", "monet_inbox",
        "supervisor_prompt", "supervisor_job", "session_return", "session_dispatch",
    ]
    private static let slipSecondaryKeys = ["REQUEST:", "CHANGED:", "VERIFIED:", "RESIDUAL:", "NEEDS_OWNER:"]

    static func isInternalText(_ text: String, displayKind: String? = nil, audience: String? = nil) -> Bool {
        if let audience = audience?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           audience == "internal" {
            return true
        }
        let kind = (displayKind ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if internalKinds.contains(kind) { return true }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return false }
        let lower = body.lowercased()
        if internalTokens.contains(where: { lower.contains($0) }) { return true }
        if body.contains("Origin / owner: laa-bridge") || body.contains("Client request ID: laa-bridge-") { return true }
        if body.contains("You are Monet running an autonomous supervisor job turn") || body.contains("## Event Packet") { return true }
        if body.contains("laa.design.v1") || body.contains("\"kind\":\"session.returned\"") || body.contains("\"kind\": \"session.returned\"") { return true }
        if lineExists(body, prefix: "<system-reminder") || lineExists(body, prefix: "<supervisor") || lineExists(body, prefix: "<laa-supervisor") { return true }
        if lineExists(body, prefix: "supervisor prompt:") || lineExists(body, prefix: "session dispatch prompt:") || lineExists(body, prefix: "session return prompt:") { return true }
        if body.contains("RESULT:") && slipSecondaryKeys.contains(where: { body.contains($0) }) {
            return true
        }
        return false
    }

    private static func lineExists(_ text: String, prefix: String) -> Bool {
        text.components(separatedBy: .newlines).contains { line in
            var value = line.trimmingCharacters(in: .whitespaces).lowercased()
            while value.hasPrefix(" ") { value.removeFirst() }
            return value.hasPrefix(prefix)
        }
    }
}
#endif
