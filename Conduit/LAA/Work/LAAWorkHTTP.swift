#if LAA_BUILD
import Foundation

/// Work-specific policy around the shared Bridge client. Transport, credentials,
/// response decoding and retries remain owned by LAABridgeSession.
enum LAAWorkHTTP {
    enum CompactedResult: Equatable { case succeeded, rejected, unknown }

    static func compactedResult(_ error: LAABridgeHTTPError) -> CompactedResult? {
        guard error.status == 410, error.code == "task_operation_compacted",
              case .object(let details)? = error.details,
              case .bool(true)? = details["tombstone"] else { return nil }
        switch details["result"] {
        case .string("succeeded")?: return .succeeded
        case .string("rejected")?: return .rejected
        default: return .unknown
        }
    }

    static func mayRestoreCompacted(_ error: LAABridgeHTTPError, explicitlyRequested: Bool) -> Bool {
        explicitlyRequested && compactedResult(error) == .rejected
    }

    static func operationNotFound(canRepeat: Bool) -> String {
        canRepeat ? "Macに記録がありません。同じ要求を再試行できます。"
            : "Macに記録がなく、再送期限も過ぎています。タスクを確認してから、送信待ちで破棄してください。"
    }
    @MainActor static func write<T: Decodable>(_ bridge: LAABridgeSession, path: String,
                                               body: Data, key: LAABridgeIdempotencyKey,
                                               method: String = "POST", etag: String? = nil) async throws -> T {
        let response: LAABridgeResponse<T> = try await bridge.request(
            method: method, path: path, jsonBody: body, idempotencyKey: key, ifMatch: etag, timeout: 90)
        return response.data
    }

    /// Same as `write(...)`, preserving exact decode/timeout/transport diagnostics.
    @MainActor static func writeDetailed<T: Decodable>(_ bridge: LAABridgeSession, path: String,
                                                       body: Data, key: LAABridgeIdempotencyKey,
                                                       method: String = "POST", etag: String? = nil) async throws -> T {
        let response: LAABridgeResponse<T> = try await bridge.requestDetailed(
            method: method, path: path, jsonBody: body, idempotencyKey: key, ifMatch: etag, timeout: 90)
        return response.data
    }

    @MainActor static func projectWrite(bridge: LAABridgeSession, id: String?, body: Data,
                                        key: LAABridgeIdempotencyKey, etag: String?) async throws -> LAAWorkProject {
        if let id {
            guard let etag else { throw LAABridgeError.invalidResponse }
            return try await write(bridge, path: "/v1/projects/\(id)", body: body, key: key, method: "PATCH", etag: etag)
        }
        return try await write(bridge, path: "/v1/projects", body: body, key: key)
    }

    @MainActor static func setProjectArchived(_ project: LAAWorkProject, archived: Bool, bridge: LAABridgeSession) async throws {
        struct Change: Encodable { let archived: Bool }
        _ = try await projectWrite(bridge: bridge, id: project.id, body: JSONEncoder().encode(Change(archived: archived)),
                                   key: LAABridgeIdempotencyKey(), etag: project.etag)
    }

    static func isVersionConflict(_ error: LAABridgeHTTPError) -> Bool { error.status == 412 }

    /// A received refusal can restore the draft only when the Bridge confirms
    /// the operation did not run. Delivery and idempotency uncertainty must
    /// keep the original request and key available for reconciliation.
    static func outcomeUnknown(_ error: LAABridgeHTTPError) -> Bool {
        let ambiguous: Set<String> = ["idempotency_key_in_flight", "idempotency_outcome_unknown", "task_operation_compacted",
            "idempotency_key_conflict", "request_id_conflict", "creation_outcome_unknown",
            "send_outcome_unknown", "message_id_conflict", "model_effort_mismatch"]
        if let code = error.code, ambiguous.contains(code) { return true }
        return !(400..<500).contains(error.status)
    }

    static func message(_ error: LAABridgeHTTPError) -> String {
        switch error.code {
        case "delegation_busy": return "開始処理が混み合っています。同じ依頼を再試行できます。"
        case "delegation_failed": return "Macの開始処理が失敗しました。同じ依頼を再試行できます。"
        case "quota_exhausted":
            if case .object(let details)? = error.details {
                switch details["kind"] {
                case .string("probe_unavailable")?:
                    return "利用枠を読み取れませんでした。少し待ってから再試行してください。"
                case .string("route_refused")?:
                    return "この設定ではこのモデルを開始できません。モデル一覧を確認してください。"
                default:
                    break
                }
            }
            return "このモデルの利用枠が尽きています。別のモデルを選んでください。"
        case "creation_lifecycle_required": return "Macの開始処理が対応していません。開始要求は保存しています。"
        case "pending_decision_requires_reply": return "判断待ちのため追加送信できません。判断内容を確認してください。"
        case "session_stopped": return "停止済みまたは停止確認中です。停止が確認できた後、後継セッションを開始できます。"
        case "session_busy": return "セッションは実行中です。完了してから追加指示を送れます。"
        case "session_running": return "実行中または判断待ちのセッションがあります。止めてからアーカイブしてください。"
        case "session_pinned": return "ピン留め中のセッションはそのままアーカイブできません。ピン留めを解除してアーカイブしてください。"
        case "message_limit_reached": return "このセッションは追加指示の上限に達しました。"
        // The Bridge's own limits (images at most 4 MiB in all, a body at
        // most 6 MiB): the app sends pictures well within them, so this is
        // a long text or an older app's picture.
        case "payload_too_large": return "送信内容が大きすぎます（画像は合計4MBまで）。画像の枚数か文章を減らしてください。"
        case "message_id_conflict": return "送信IDが別の内容と衝突しました。ログと送信状況を確認してください。"
        case "model_effort_mismatch": return "要求したモデル・推論設定と実際の状態が一致しません。実行状況を確認してください。"
        case "session_not_stopped": return "停止を確認できていないため再開できません。"
        case "stop_unconfirmed": return "停止要求は届きましたが、停止を確認できていません。"
        case "idempotency_key_in_flight": return "前の要求は処理中です。状態を確認してください。"
        case "paseo_unavailable": return "Workエンジンが応答していません。少し待ってから同じIDで再送できます。"
        case "queue_delivering": return "送信中のため取り消せません。"
        case "message_sent": return "送信済みのため取り消せません。"
        case "task_operation_compacted":
            switch compactedResult(error) {
            case .succeeded: return "前の要求は反映済みです。タスクを確認してから、送信待ちで破棄してください。"
            case .rejected: return "前の要求は反映されていません。送信待ちから下書きに戻せます。"
            default: return "前の要求の結果が残っていません。タスクを確認してから、送信待ちで破棄してください。"
            }
        case "idempotency_outcome_unknown", "creation_outcome_unknown", "send_outcome_unknown":
            return "前の要求の結果を確認できません。同じIDの状態を確認してください。"
        case "profile_unsupported": return "このAI社員は利用できません。名前を確認してください。"
        case "model_switch_busy": return "実行中のため、完了してからモデルを変更できます。"
        case "model_switch_children_busy": return "子の会話が実行中または判断待ちです。完了してから変更できます。"
        case "model_switch_pending": return "モデルの引継ぎを確認中です。少し待って状態を読み直してください。"
        case "model_switch_workspace": return "元の作業先を確認できないため引き継げません。"
        case "model_switch_failed": return "新しいモデルの応答を確認できませんでした。元の会話の状態を読み直してください。"
        case "model_choice_invalid", "project_default_unavailable": return "このモデル・推論は選べません。モデル一覧を読み直してください。"
        case "effort_unsupported": return "このMacでは推論設定を開始後に変更できません。"
        case "effort_rejected": return "推論設定を変更できませんでした。Workの状態を確認してください。"
        case "effort_not_applied": return "推論設定の変更を確認できませんでした。現在値を読み直してください。"
        case "fast_unsupported": return "このモデルはFastを切り替えられません。"
        case "fast_rejected": return "Fastを変更できませんでした。Workの状態を確認してください。"
        case "fast_not_applied": return "Fastの切替を確認できませんでした。"
        case "request_id_conflict", "idempotency_key_conflict": return "要求IDが別の内容と衝突しました。状態を確認してください。"
        default: return error.legacyError.japaneseText
        }
    }
}
#endif
