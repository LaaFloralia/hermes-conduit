#if LAA_BUILD
import Foundation
#if DEBUG
import UIKit
#endif

extension LAACopy {
    enum Studio {
        static let works = "Projects"
        static let requests = "Request"
        static let requestDetail = "Request"
        static let newRequest = "Request Project"
        static let newWork = "New"
        static let work = "Projects"
        static let existingWork = "Existing Projects"
        static let title = "Title"
        static let prompt = "Request"
        static let principle = "Principles"
        static let none = "None"
        static let choose = "Select"
        static let yes = "Yes"
        static let no = "No"
        static let send = "Send Request"
        static let retry = "Retry"
        static let refresh = "Refresh"
        static let check = "Check Status"
        static let stop = "Stop"
        static let cancel = "Cancel"
        static let allow = "Allow"
        static let deny = "Deny"
        static let persist = "この依頼で許可"
        static let askAgain = "Request Revision"
        static let active = "In Progress"
        static let finished = "Completed"
        static let queued = "Accepted"
        static let notReceived = "Pending"
        static let accepted = "Accepted"
        static let running = "In Production"
        static let needsApproval = "Awaiting Review"
        static let completed = "Done"
        static let failed = "Failed"
        static let stopped = "Stopped"
        static let interrupted = "Interrupted"
        static let unknownStatus = "Unknown"
        static let deliverables = "Delivery"
        static let assets = "Assets"
        static let pages = "Page"
        static let disconnected = "Astrantiaに接続できません"
        static let notAccepting = "Astrantiaは制作中です"
        static let workBusy = "Astrantiaが使用中です。少し待ってから送り直してください。"
        static let permission = "この端末にはAstrantiaの権限がありません。Macで権限を追加してください。"
        static let draft = "下書きはこの端末に保存されています。まだ送信していません。"
        static let uncertain = "送信結果を確認できていません。同じ依頼を照合してください。"
        static let missing = "Astrantiaに依頼が見つかりません。同じ内容で再送できます。"
        static let pendingAction = "操作の結果を確認中です。自動では再送しません。"
        static let retryAction = "状態が変わらないため、同じ内容を再試行できます。"
        static let reenterAction = "操作が実行済みの可能性があります。状態を確認してから入力し直してください。"
        static let actionInFlight = "元の操作を確認中です。少し待ってから再試行してください。"
        static let actionDisconnected = "Astrantiaに接続できません。操作が受け付け済みの可能性があります。接続後に状態を確認してください。"
        static let stopping = "Astrantiaは停止処理中です。状態が変わるまでお待ちください。"
        static let reenter = "入力し直す"
        static let saveFailed = "下書きを保存できません。保存できるまで送信しません。"
        static let pageUnsupported = "このページはアプリでプレビューできません。Astrantiaで開いてください。"
        static let unsupported = "この形式はアプリでプレビューできません。Astrantiaで開いてください。"
        static let approvalOnMac = "この確認はMacで操作してください。有料生成や認証情報はアプリから回答できません。"
        static let emptyWorks = "まだ作品がありません。"
        static let emptyRequests = "まだ依頼がありません。"
        static let unreceived = "Astrantiaはまだ依頼を受け取っていません。自動では再実行しません。Astrantiaで状態を確認してください。"
        static let invalid = "必須項目と入力内容を確認してください。"
        static let tooLong = "依頼文は10,000字以内にしてください。"
    }
}

extension Notification.Name { static let laaStudioChanged = Notification.Name("laa.studio.changed") }

enum LAAStudioData {
    #if DEBUG
    static var snapshotFixture: String?
    static var fixture: String? {
        if let snapshotFixture { return snapshotFixture }
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-laa-studio-fixture"), index + 1 < args.count else { return nil }
        return args[index + 1]
    }
    static var fixtureRecords: [String: LAAStudioRecord] = [:]
    #endif
    @MainActor static func available(_ bridge: LAABridgeSession) -> Bool {
        #if DEBUG
        if let fixture { return fixture != "unpaired" }
        #endif
        return bridge.status == .paired && !bridge.studioAuthorizationRevoked
    }
    enum SnapshotFetch: Equatable {
        case updated(LAAStudioSnapshot, etag: String?)
        case notModified(etag: String?)
    }

    @MainActor static func snapshot(_ bridge: LAABridgeSession) async throws -> LAAStudioSnapshot {
        switch try await snapshot(bridge, ifNoneMatch: nil) {
        case .updated(let snapshot, _):
            return snapshot
        case .notModified:
            throw LAABridgeError.invalidResponse
        }
    }

    @MainActor static func snapshot(_ bridge: LAABridgeSession, ifNoneMatch: String?) async throws -> SnapshotFetch {
        #if DEBUG
        if let fixture {
            let snapshot = try sample(fixture)
            guard snapshot.supportsAtelier, !fixtureRecords.isEmpty else { return .updated(snapshot, etag: nil) }
            let merged = LAAStudioSnapshot(online: snapshot.online, accepting: snapshot.accepting, lastSeen: snapshot.lastSeen,
                                           projects: snapshot.projects, principles: snapshot.principles,
                                           requests: snapshot.requests.filter { fixtureRecords[$0.id] == nil } + fixtureRecords.values,
                                           contract: snapshot.contract, atelier: snapshot.atelier)
            return .updated(merged, etag: nil)
        }
        #endif
        do {
            let result: LAABridgeResponse<LAAStudioSnapshot> = try await bridge.request(
                method: "GET",
                path: "/v1/studio/snapshot",
                ifNoneMatch: ifNoneMatch,
                timeout: 15
            )
            return .updated(result.data, etag: result.etag)
        } catch let error as LAABridgeHTTPError where error.status == 304 {
            return .notModified(etag: error.currentETag ?? ifNoneMatch)
        }
    }
    @MainActor static func requestID(_ bridge: LAABridgeSession) async throws -> String {
        #if DEBUG
        if fixture != nil { return UUID().uuidString.lowercased() }
        #endif
        struct Result: Decodable { let id: String }
        let result: LAABridgeResponse<Result> = try await bridge.request(method: "GET", path: "/v1/studio/request-id")
        guard UUID(uuidString: result.data.id) != nil else { throw LAABridgeError.invalidResponse }
        return result.data.id.lowercased()
    }
    @MainActor static func record(_ id: String, bridge: LAABridgeSession) async throws -> LAAStudioRecord {
        guard UUID(uuidString: id) != nil else { throw LAABridgeError.invalidResponse }
        #if DEBUG
        if let fixture {
            if let record = fixtureRecords[id] { return record }
            guard let record = try sample(fixture).requests.first(where: { $0.id == id }) else {
                throw LAABridgeHTTPError(status: 404, code: "studio_request_missing", message: nil, retryable: false, details: nil, requestId: nil, currentETag: nil)
            }
            return record
        }
        #endif
        let response: LAABridgeResponse<LAAStudioRecord> = try await bridge.request(method: "GET", path: "/v1/studio/requests/\(id)")
        return response.data
    }
    @MainActor static func submit(_ request: LAAStudioRequest, body: Data, key: LAABridgeIdempotencyKey, bridge: LAABridgeSession) async throws -> LAAStudioRecord {
        #if DEBUG
        if fixture != nil {
            let record = LAAStudioRecord(request: request, status: request.generate == nil ? "queued" : "running", bootId: nil,
                                         updatedAt: ISO8601DateFormatter().string(from: .now), report: nil)
            fixtureRecords[request.id] = record
            return record
        }
        #endif
        let response: LAABridgeResponse<LAAStudioRecord> = try await bridge.request(method: "POST", path: "/v1/studio/requests", jsonBody: body, idempotencyKey: key, timeout: 30)
        return response.data
    }
    @MainActor static func action(_ action: LAAStudioAction, body: Data, key: LAABridgeIdempotencyKey, bridge: LAABridgeSession) async throws -> LAAStudioRecord {
        #if DEBUG
        if fixture != nil {
            let previous = try await record(action.id, bridge: bridge)
            let changed = LAAStudioRecord(request: previous.request, status: action.action == "stop" ? "stopped" : "running", bootId: previous.bootId, updatedAt: previous.updatedAt, report: previous.report)
            fixtureRecords[action.id] = changed
            return changed
        }
        #endif
        let response: LAABridgeResponse<LAAStudioRecord> = try await bridge.request(method: "POST", path: "/v1/studio/action", jsonBody: body, idempotencyKey: key, timeout: 30)
        return response.data
    }
    static func message(_ error: Error) -> String {
        if let error = error as? LAABridgeHTTPError {
            switch error.code {
            case "studio_not_connected": return LAACopy.Studio.disconnected
            case "studio_not_accepting": return LAACopy.Studio.notAccepting
            case "studio_work_busy": return LAACopy.Studio.workBusy
            case "studio_queue_dispatching": return "Astrantiaへ渡しています。状態が更新されてからもう一度お試しください。"
            case "studio_queue_full": return "Astrantiaの順番待ちがいっぱいです。時間をおいてもう一度お試しください。"
            case "studio_queue_unavailable": return "Astrantiaの順番待ちを保存できませんでした。"
            case "studio_payload_invalid": return "Macのアプリを更新してください"
            case "insufficient_scope": return LAACopy.Studio.permission
            case "studio_request_missing": return LAACopy.Studio.missing
            case "studio_revision_changed": return "作品の版が変わりました。作品一覧を更新してください。"
            case "studio_principle_changed": return "原則の版が変わりました。原則一覧を更新してください。"
            case "studio_request_id_conflict": return "依頼IDが別の内容に使われています。Macで確認してください。"
            case "studio_project_missing": return "作品が見つかりません。作品一覧を更新してください。"
            case "studio_review_target_missing": return "講評の対象が見つかりません。作品を更新してください。"
            case "studio_review_id_conflict": return "講評IDが別の内容に使われています。Macで確認してください。"
            case "studio_revision_unknown": return "作品の版を確認できません。作品を更新してください。"
            case "studio_approval_on_mac", "studio_approval_expired": return LAACopy.Studio.approvalOnMac
            case "idempotency_key_in_flight": return LAACopy.Studio.actionInFlight
            case "studio_stopping": return LAACopy.Studio.stopping
            case "studio_response_invalid": return "MacのAstrantiaの応答を一時的に読み取れませんでした。再試行してください。"
            case "invalid_request": return LAACopy.Studio.invalid
            case "payload_too_large": return LAACopy.Studio.tooLong
            case "not_found": return "対象の項目が見つかりませんでした。一覧を更新してください。"
            default:
                if error.status == 503 { return LAACopy.Studio.disconnected }
                if [500, 502, 504].contains(error.status) {
                    return "MacのAstrantiaへ一時的に接続できませんでした。少し待って再試行してください。"
                }
                return error.legacyError.japaneseText
            }
        }
        return (error as? LAABridgeError)?.japaneseText ?? LAABridgeError.invalidResponse.japaneseText
    }
    static func isTransportInterruption(_ error: Error) -> Bool {
        if let bridgeError = error as? LAABridgeError {
            return bridgeError == .networkUnreachable || bridgeError == .unavailable
        }
        if let failure = error as? LAABridgeHTTPError {
            if failure.retryable == true { return true }
            if [500, 502, 503, 504].contains(failure.status) { return true }
            if ["studio_not_connected", "studio_not_accepting", "studio_response_invalid"].contains(failure.code ?? "") {
                return true
            }
        }
        return false
    }
    static func isAuthorizationFailure(_ error: Error) -> Bool {
        if let failure = error as? LAABridgeHTTPError { return [401, 403].contains(failure.status) }
        guard let failure = error as? LAABridgeError else { return false }
        return [.unauthorized, .revoked, .forbidden, .keychain].contains(failure)
    }
    #if DEBUG
    private static let fixtureProjectID = "70175325-5cf4-421f-8a6f-95beae8fca92"
    private static func fixtureCoverPath(_ variant: String) -> String {
        "/v1/studio/media/\(fixtureProjectID)/\(String(repeating: variant, count: 64)).png"
    }

    @MainActor static func fixtureCover(path original: String) -> UIImage? {
        let path = LAAStudioMedia.bridgePath(original) ?? original
        let colors: (UIColor, UIColor)
        if path == fixtureCoverPath("c") || path == fixtureCoverPath("d") {
            return atelierFixtureCover(wide: path == fixtureCoverPath("c"))
        }
        switch path {
        case fixtureCoverPath("a"): colors = (UIColor(LAAColor.filledButton), UIColor(LAAColor.selectionFill))
        case fixtureCoverPath("b"): colors = (UIColor(LAAColor.attention), UIColor(LAAColor.decorativeTan))
        default: return nil
        }
        let size = CGSize(width: 400, height: 533)
        return UIGraphicsImageRenderer(size: size).image { context in
            colors.0.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            colors.1.setFill()
            UIBezierPath(ovalIn: CGRect(x: 85, y: 188, width: 294, height: 294)).fill()
            colors.0.setStroke()
            let line = UIBezierPath()
            line.move(to: CGPoint(x: 100, y: 458)); line.addLine(to: CGPoint(x: 361, y: 218)); line.lineWidth = 1
            line.stroke()
            ("サービス紹介資料" as NSString).draw(at: CGPoint(x: 28, y: 44), withAttributes: [
                .font: UIFont.systemFont(ofSize: 34, weight: .semibold), .foregroundColor: UIColor(LAAColor.ivory)
            ])
        }
    }

    static func sample(_ mode: String) throws -> LAAStudioSnapshot {
        if mode == "offline" { throw LAABridgeError.networkUnreachable }
        if mode == "disconnected" || mode == "error" {
            throw LAABridgeHTTPError(status: 503, code: mode == "disconnected" ? "studio_not_connected" : "failure", message: nil, retryable: false, details: nil, requestId: nil, currentETag: nil)
        }
        let requestID = "0f6b1c2e-6f1a-4c55-9d43-0d5f6f3b8a11"
        let projectID = fixtureProjectID
        let questionID = "5e2c1c2e-6f1a-4c55-9d43-0d5f6f3b8a11"
        let text = mode == "long" ? String(repeating: "制作の進捗を確認しています。", count: 150) : "資料の構成を確認しています。"
        let fields = [LAAStudioApproval.Field(name: "format", title: "Format", type: "string", required: true, options: ["PDF", "Slides"]),
                      LAAStudioApproval.Field(name: "copies", title: "Page Count", type: "integer", required: true, options: nil)]
        let approval = LAAStudioApproval(id: questionID, message: mode == "unsupported" ? "有料生成の確認が必要です。" : "出力形式を選んでください。", supported: mode != "unsupported", allowSession: true, fields: fields)
        let report = LAAStudioReport(id: requestID, bootId: projectID, sequence: 2, status: "approval", text: text, revision: nil, approvals: [approval], computerCalls: nil)
        let request = LAAStudioRequest(id: requestID, projectId: projectID, expectedRevision: 3, prompt: "新しい紹介資料を作ってください。", create: nil, principle: nil)
        let record = LAAStudioRecord(request: request, status: mode == "v2-completed" ? "completed" : "approval", bootId: projectID, updatedAt: "2026-10-31T09:00:00Z", report: mode == "v2-completed" ? nil : report)
        let pages: [LAAStudioPage] = mode.hasPrefix("v2") ? [
            .init(id: "page1", name: "Option A", preview: fixtureCoverPath("a")),
            .init(id: "page2", name: "Option B", preview: fixtureCoverPath("b"))
        ] : [.init(id: "page1", name: "Cover", preview: nil)]
        let project = LAAStudioProject(id: projectID, title: "サービス紹介資料", revision: 3,
                                       pages: pages, assets: [], syncedAt: "2026-10-31T09:00:00Z", driveUrl: "https://drive.google.com/file/d/1234567890/view", deliveredRevision: 3)
        let principle = LAAStudioPrinciple(id: "principle1", name: "LAA", version: "6", revision: 3, status: "adopted")
        if mode == "grouped" {
            let mockProjects = ["image", "motion", "video", "model3d", "audio"].map { kind in
                LAAStudioProject(id: "fixture-\(kind)", title: ["image": "表紙写真", "motion": "工程図", "video": "紹介映像",
                    "model3d": "製品モデル", "audio": "Narration"][kind] ?? kind, revision: 1, pages: [],
                    assets: [.init(id: kind, name: kind, kind: kind, url: nil, poster: nil, unavailable: nil, previewOnly: nil)],
                    syncedAt: nil, driveUrl: nil, deliveredRevision: 1)
            }
            return LAAStudioSnapshot(online: true, accepting: true, lastSeen: nil, projects: [project] + mockProjects,
                                     principles: [principle], requests: [], atelier: atelierFixtureCapability)
        }
        var projects = mode == "empty" ? [] : [project]
        var records = mode == "empty" ? [] : [record]
        let hasAtelier = ["v2", "atelier", "atelier-empty"].contains(mode)
        let capability = hasAtelier ? atelierFixtureCapability : nil
        if let capability, mode != "atelier-empty" {
            let stamp = ISO8601DateFormatter()
            let items: [(LAAStudioAsset, LAAStudioRecord)] = ["image", "video"].enumerated().map { index, kind in
                let video = kind == "video"
                let prefix = video ? "15849aa2" : "afe6ca31"
                let path = fixtureCoverPath(video ? "d" : "c")
                let asset = LAAStudioAsset(id: "piece-\(index)", name: "atl-\(prefix).\(video ? "mp4" : "png")",
                                           kind: kind, url: video ? nil : "/api" + path.dropFirst(3), poster: video ? path : nil,
                                           unavailable: nil, previewOnly: nil, width: video ? 1080 : 1536,
                                           height: video ? 1350 : 864, duration: video ? 6 : nil, bytes: 910_000)
                let prompt = video ? "薄い布に朝の光が揺れる短い映像" : "窓辺の光を受ける、一輪の菖蒲"
                let request = LAAStudioRequest(id: "\(prefix)-6f1a-4c55-9d43-0d5f6f3b8a11", projectId: capability.projectId,
                                               expectedRevision: index, prompt: prompt, create: nil, principle: nil,
                                               generate: .init(kind: kind, provider: video ? "colab-ultra" : "google-ultra",
                                                               aspect: video ? "4:5" : "16:9", stylePack: video ? nil : "paper-light"))
                return (asset, LAAStudioRecord(request: request, status: "completed", bootId: nil,
                                               updatedAt: stamp.string(from: .now.addingTimeInterval(video ? -4800 : -180)), report: nil))
            }
            projects.append(.init(id: capability.projectId, title: "Atelier · December", revision: items.count,
                                  pages: [], assets: items.map(\.0), syncedAt: items.first?.1.updatedAt, driveUrl: nil, deliveredRevision: nil))
            records += items.map(\.1)
        }
        return .init(online: true, accepting: true, lastSeen: nil, projects: projects, principles: [principle],
                     requests: records, contract: mode.hasPrefix("v2") || hasAtelier ? 2 : nil, atelier: capability)
    }

    private static var atelierFixtureCapability: LAAAtelierCapability {
        let checked = ISO8601DateFormatter().string(from: .now)
        return .init(version: 1, projectId: "atelier-202612", providers: [
            .init(id: "google-ultra", label: "Google Ultra", kinds: ["image", "video"], readiness: "unknown", checkedAt: checked),
            .init(id: "colab-ultra", label: "Colab Ultra", kinds: ["image", "video"], readiness: "ready", checkedAt: checked,
                  note: "セッションの使用量に応じて Colab の枠を消費します。")
        ], aspects: LAAAtelierGenerate.aspects, stylePacks: [.init(id: "paper-light", name: "Paper Light", kinds: ["image"])])
    }

    @MainActor private static func atelierFixtureCover(wide: Bool) -> UIImage {
        let size = wide ? CGSize(width: 960, height: 540) : CGSize(width: 540, height: 675)
        return UIGraphicsImageRenderer(size: size).image { context in
            let cg = context.cgContext
            cg.scaleBy(x: size.width / 960, y: size.height / 540)
            UIColor(LAAColor.subtleSurface).setFill()
            cg.fill(CGRect(x: 0, y: 0, width: 960, height: 540))
            UIColor(LAAColor.surface).setFill()
            cg.fill(CGRect(x: 90, y: 0, width: 490, height: 540))
            cg.setStrokeColor(UIColor(LAAColor.filledButton).cgColor)
            cg.setLineWidth(4)
            cg.move(to: CGPoint(x: 550, y: 530))
            cg.addQuadCurve(to: CGPoint(x: 494, y: 203), control: CGPoint(x: 460, y: 370))
            cg.move(to: CGPoint(x: 515, y: 460))
            cg.addQuadCurve(to: CGPoint(x: 340, y: 325), control: CGPoint(x: 450, y: 370))
            cg.strokePath()
            for (angle, x, y) in [(0.45, 463.0, 185.0), (-0.7, 520.0, 176.0), (1.15, 493.0, 215.0)] {
                cg.saveGState()
                cg.translateBy(x: CGFloat(x), y: CGFloat(y)); cg.rotate(by: CGFloat(angle))
                UIColor(wide ? LAAColor.attention : LAAColor.decorativeTan).withAlphaComponent(0.72).setFill()
                cg.fillEllipse(in: CGRect(x: -48, y: -70, width: 96, height: 140))
                cg.restoreGState()
            }
        }
    }
    #endif
}

struct LAAStudioDraft: Codable, Equatable {
    var requestID: String?
    var projectID: String?
    var expectedRevision: Int = 0
    var title: String = ""
    var prompt: String = ""
    var principle: LAAStudioRequest.Principle?
    var pending = false
    var submissionBody: Data?
    var submissionKey: String?
    var kind: String?
    var references: [String]?
    var workBusy: Bool?
    var isNew: Bool { projectID == nil }
    func request() -> LAAStudioRequest? {
        guard let requestID, UUID(uuidString: requestID) != nil,
              !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, composedPrompt.utf16.count <= 10000,
              !isNew || (!title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && title.utf16.count <= 300) else { return nil }
        return LAAStudioRequest(id: requestID, projectId: projectID ?? requestID, expectedRevision: isNew ? 0 : expectedRevision,
                                prompt: composedPrompt,
                                create: isNew ? .init(title: title.trimmingCharacters(in: .whitespacesAndNewlines)) : nil,
                                principle: principle)
    }
    var composedPrompt: String {
        var parts = [prompt.trimmingCharacters(in: .whitespacesAndNewlines)]
        if let kind { parts.append("制作の種類: " + kind) }
        if let references, !references.isEmpty { parts.append("参考資料（Drive）:\n" + references.joined(separator: "\n")) }
        return parts.joined(separator: "\n\n")
    }
    mutating func submission(rotateKey: Bool = false) throws -> (request: LAAStudioRequest, body: Data, key: LAABridgeIdempotencyKey)? {
        guard let request = request() else { return nil }
        let body: Data
        if let submissionBody {
            guard try JSONDecoder().decode(LAAStudioRequest.self, from: submissionBody) == request else { return nil }
            body = submissionBody
        } else {
            body = try JSONEncoder().encode(request)
            submissionBody = body
        }
        if rotateKey || submissionKey == nil { submissionKey = LAABridgeIdempotencyKey().value }
        guard let submissionKey, let key = LAABridgeIdempotencyKey(restoring: submissionKey) else { return nil }
        return (request, body, key)
    }
    mutating func resetSubmission() {
        pending = false; requestID = nil; submissionBody = nil; submissionKey = nil; workBusy = nil
    }
}

enum LAAStudioDraftStore {
    enum LoadResult {
        case missing, loaded(LAAStudioDraft), unreadable
    }
    static func directory() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Studio", isDirectory: true)
    }
    static func file(deviceID: String, draftID: String? = nil, directory: URL = directory()) -> URL? {
        guard !deviceID.isEmpty, deviceID.count <= 100,
              deviceID.unicodeScalars.allSatisfy(CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_").contains),
              draftID.map({ UUID(uuidString: $0) != nil }) ?? true else { return nil }
        let suffix = draftID.map { "-again-\($0.lowercased())" } ?? ""
        return directory.appendingPathComponent("draft-\(deviceID)\(suffix).json")
    }
    static func load(deviceID: String, draftID: String? = nil, directory: URL = directory()) -> LAAStudioDraft? {
        if case .loaded(let draft) = loadResult(deviceID: deviceID, draftID: draftID, directory: directory) { return draft }
        return nil
    }
    static func loadResult(deviceID: String, draftID: String? = nil, directory: URL = directory()) -> LoadResult {
        guard let url = file(deviceID: deviceID, draftID: draftID, directory: directory) else { return .unreadable }
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url), let draft = try? JSONDecoder().decode(LAAStudioDraft.self, from: data) else { return .unreadable }
        return .loaded(draft)
    }
    static func save(_ draft: LAAStudioDraft, deviceID: String, draftID: String? = nil, directory: URL = directory()) -> Bool {
        guard let url = file(deviceID: deviceID, draftID: draftID, directory: directory) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(draft).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch { return false }
    }
    static func clear(deviceID: String, draftID: String? = nil, directory: URL = directory()) -> Bool {
        guard let url = file(deviceID: deviceID, draftID: draftID, directory: directory) else { return false }
        do { if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }; return true }
        catch { return false }
    }
}
#endif
