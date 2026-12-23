#if LAA_BUILD
import Foundation

/// Decode machine fields only. In particular, neither gateway prose nor
/// assistant content is searched for failure markers.
enum HermesChatFailure {
    static func terminal(type: String, payload: [String: AnyCodable]) -> ChatRuntimeFailure? {
        switch type {
        case "message.interrupted", "session.interrupted": return failure(payload, fallback: .interrupted)
        case "error": return failure(payload)
        case "message.complete":
            switch payload["status"]?.stringValue {
            case "interrupted", "cancelled": return failure(payload, fallback: .interrupted)
            case "error", "failed": return failure(payload)
            default:
                if payload["error"]?.stringValue?.isEmpty == false || payload["error"]?.objectValue != nil {
                    return failure(payload)
                }
                return nil
            }
        default: return nil
        }
    }

    static func failure(_ error: Error) -> ChatRuntimeFailure {
        if let error = error as? ChatRuntimeFailure { return error }
        if let error = error as? RpcError {
            var fields = error.chatFailureFields
            if let reason = error.reason { fields["reason"] = .string(reason) }
            if let code = error.code { fields["code"] = .number(Double(code)) }
            return failure(fields)
        }
        if let error = error as? HermesError {
            switch error {
            case .timeout: return .init(.timeout)
            case .connectionClosed, .notConnected, .invalidUrl: return .init(.runtimeUnavailable)
            case .steerRejected: return .init(.rejected)
            case .invalidResponse: return .init(.internal)
            }
        }
        if let error = error as? URLError {
            switch error.code {
            case .timedOut: return .init(.timeout)
            case .cancelled: return .init(.interrupted)
            default: return .init(.runtimeUnavailable)
            }
        }
        if let posix = error as? POSIXError {
            return .init(posix.code == .ETIMEDOUT ? .timeout : .runtimeUnavailable)
        }
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain {
            return .init(nsError.code == Int(POSIXErrorCode.ETIMEDOUT.rawValue) ? .timeout : .runtimeUnavailable)
        }
        if let bridgeError = error as? DashboardTicketBridgeError {
            switch bridgeError {
            case .signInRequired:
                return .init(.rejected)
            case .http(let status, _):
                return .init(CodeMap.number(status) ?? .runtimeUnavailable)
            case .notReady, .answeredAfterSwitch, .requestFailed, .oversizedResponse:
                return .init(.runtimeUnavailable)
            }
        }
        return .init(error is CancellationError ? .interrupted : .internal)
    }

    static func failure(_ payload: [String: AnyCodable], fallback: ChatRuntimeFailure.Code = .internal) -> ChatRuntimeFailure {
        var nested = ["error", "error_surface", "data", "billing", "quota"].compactMap { payload[$0]?.objectValue }
        if let displayMetadata = decodeObject(payload["display_metadata"]) {
            nested.append(displayMetadata)
            if let surface = displayMetadata["error_surface"]?.objectValue {
                nested.append(surface)
            }
        }
        let fields = [payload] + nested
        let retryAt = fields.lazy.compactMap {
            parseDate($0["retry_at"] ?? $0["retry_at_ms"] ?? $0["reset_at"] ?? $0["resets_at"])
        }.first
        if fields.contains(where: { $0["quota_exhausted"]?.boolValue == true })
            || payload["quota"]?.objectValue?["exhausted"]?.boolValue == true {
            return .init(.quotaExhausted, retryAt: retryAt)
        }
        for key in ["failure_class", "provider_failure_class", "error_type", "failure_reason", "reason", "code", "type", "status"] {
            for input in fields {
                if let raw = input[key]?.stringValue?.lowercased(), let code = CodeMap.string(raw) {
                    return .init(code, retryAt: retryAt)
                }
            }
        }
        for input in fields {
            if let raw = input["code"]?.intValue ?? input["status_code"]?.intValue, let code = CodeMap.number(raw) {
                return .init(code, retryAt: retryAt)
            }
        }
        return .init(fallback, retryAt: retryAt)
    }

    /// What the owner reads for a failed turn: the typed notice, then the
    /// gateway's own reason on a line of its own. The reason is only shown,
    /// never classified; it comes from the machine `error` field of a failed
    /// `message.complete` (the provider's or a guard's message, as
    /// prompt_turn.py sets it) or the `message` of an `error` event, never
    /// from the assistant `text` (which holds the English boilerplate that
    /// the notice replaces). A guard's refusal ("open a new conversation")
    /// is the step the owner has to take; without it the same send failed
    /// five times in a row (Colab chat, 2026-12-08/09).
    static func notice(_ failure: ChatRuntimeFailure, type: String, payload: [String: AnyCodable]) -> String {
        let base = failure.localizedDescription
        guard failure.code != .interrupted, let reason = reason(type: type, payload: payload), reason != base else { return base }
        return base + "\n" + LAAChatRuntimeCopy.failureReason(reason)
    }

    static let reasonLimit = 240

    static func reason(type: String, payload: [String: AnyCodable]) -> String? {
        let raw: String?
        switch type {
        case "error":
            raw = payload["message"]?.stringValue
                ?? payload["error"]?.stringValue
                ?? payload["error"]?.objectValue?["message"]?.stringValue
        default:
            raw = payload["error"]?.stringValue
                ?? payload["error"]?.objectValue?["message"]?.stringValue
        }
        let flat = (raw ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !flat.isEmpty else { return nil }
        return flat.count > reasonLimit ? String(flat.prefix(reasonLimit - 1)) + "…" : flat
    }

    private static func parseDate(_ value: AnyCodable?) -> Date? {
        if let raw = value?.doubleValue, raw.isFinite, raw > 0 {
            return Date(timeIntervalSince1970: raw > 100_000_000_000 ? raw / 1_000 : raw)
        }
        guard let raw = value?.stringValue else { return nil }
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: raw) { return date }
        formatter.formatOptions.insert(.withFractionalSeconds)
        return formatter.date(from: raw)
    }

    private static func decodeObject(_ value: AnyCodable?) -> [String: AnyCodable]? {
        guard let value else { return nil }
        if let object = value.objectValue { return object }
        guard let text = value.stringValue,
              let data = text.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data),
              let object = parsed as? [String: Any] else {
            return nil
        }
        return object.mapValues { AnyCodable.from($0) }
    }

    private enum CodeMap {
        /// Hermes' `FailoverReason` values and site failure codes, plus the
        /// provider codes that reach the app unmapped. Codes that leave the
        /// turn's outcome open (`laa_pi_no_replay`, `server_error`,
        /// `loop_error`, `unknown`) stay `.internal`, whose notice asks the
        /// owner to check for finished actions.
        static func string(_ raw: String) -> ChatRuntimeFailure.Code? {
            if let code = ChatRuntimeFailure.Code(rawValue: raw) { return code }
            switch raw {
            case "rate_limit", "rate_limited", "quota", "insufficient_quota", "resource_exhausted", "billing_blocked", "credits_exhausted",
                 "billing", "upstream_rate_limit", "long_context_tier": return .quotaExhausted
            case "model_not_found", "unsupported_model", "model_access_denied", "model_error",
                 "model_entitlement", "region_blocked", "provider_policy_blocked": return .modelUnavailable
            case "cancelled", "canceled", "interruption", "keyboardinterrupt": return .interrupted
            case "request_timeout", "deadline_exceeded", "timeouterror", "apitimeouterror": return .timeout
            case "context_length_exceeded", "context_window_exceeded", "prompt_too_long", "context_overflow_error",
                 "payload_too_large": return .contextOverflow
            case "tool_error", "tool_execution_failed": return .toolFailed
            case "connection_error", "service_unavailable", "session_not_found", "provider_unavailable", "overloaded",
                 "gateway_connection": return .runtimeUnavailable
            case "owner_reply_withheld": return .replyWithheld
            case "busy", "session_busy", "session_not_owned", "steer_rejected", "invalid_params": return .rejected
            default: return nil
            }
        }

        static func number(_ raw: Int) -> ChatRuntimeFailure.Code? {
            switch raw {
            case 402, 429: return .quotaExhausted
            case 408, 504: return .timeout
            case -32602, 4000, 4009, 4090: return .rejected
            case 4001, 4007, 502, 503: return .runtimeUnavailable
            default: return nil
            }
        }
    }
}
#endif
