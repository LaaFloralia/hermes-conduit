// Host-side fixture for the real Studio data and Bridge client, without Xcode or a simulator.
// From the repo root, compile with:
// swiftc -D LAA_BUILD Conduit/LAA/LAABridgeClient.swift Conduit/LAA/Studio/{LAAStudioModels,LAAStudioData,LAAStudioV2Models,LAAStudioV2Data,LAAStudioCache,LAAAtelierSession}.swift scripts/laa/test-studio-v2-client.swift -o /tmp/test-studio-v2-client
// /tmp/test-studio-v2-client
import Foundation

enum LAACopy {}

// The app's formatter lives in ChatView, which imports UIKit. Use its two
// ISO 8601 wire formats in the Foundation-only host harness.
enum MessageTimestampFormatter {
    static func date(from value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = .withInternetDateTime
        return formatter.date(from: value)
    }
}

enum LAADateText {
    static func relative(_ date: Date, now: Date) -> String {
        RelativeDateTimeFormatter().localizedString(for: date, relativeTo: now)
    }
}

// The session only supplies fixture credentials and forwards to the real Bridge client.
@MainActor final class LAABridgeSession {
    enum Status { case paired }
    let status: Status = .paired
    let credentials: LAABridgeCredentials
    let client: LAABridgeClient
    var deviceID: String? { credentials.deviceID }
    var address: String { credentials.baseURL.absoluteString }
    var studioAuthorizationRevoked = false
    var revision = 0

    init(credentials: LAABridgeCredentials, client: LAABridgeClient) {
        self.credentials = credentials
        self.client = client
    }
    func request<T: Decodable>(method: String, path: String, jsonBody: Data? = nil,
                               idempotencyKey: LAABridgeIdempotencyKey? = nil, ifMatch: String? = nil,
                               ifNoneMatch: String? = nil, timeout: TimeInterval? = nil) async throws -> LAABridgeResponse<T> {
        try await client.request(method: method, path: path, jsonBody: jsonBody, credentials: credentials,
                                 idempotencyKey: idempotencyKey, ifMatch: ifMatch, ifNoneMatch: ifNoneMatch, timeout: timeout)
    }
}

private final class StudioFixtureProtocol: URLProtocol {
    static let oldTag = "\"" + String(repeating: "b", count: 64) + "\""
    static let newTag = "\"" + String(repeating: "c", count: 64) + "\""
    static let rotatedTag = "\"" + String(repeating: "d", count: 64) + "\""
    static let projectID = "70175325-5cf4-421f-8a6f-95beae8fca92"
    static let reviewID = "39f51063-201a-40a4-a984-2510d2651e4d"
    static let media = "/api/studio/media/catalog/" + String(repeating: "a", count: 64) + ".pdf"
    static let nextMedia = "/api/studio/media/catalog/" + String(repeating: "9", count: 64) + ".pdf"
    static let oldVersion = String(repeating: "1", count: 64)
    static let newVersion = String(repeating: "2", count: 64)
    static var step = 0
    static let atelierID = "abe14fea-5417-4e19-a52a-73c56631bb00"
    static var submittedBody: Data?
    static var submittedKey: String?
    static var receiptFile: URL?
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock()
        let step = Self.step
        Self.step += 1
        Self.lock.unlock()
        let timeout = step <= 5 ? 45.0 : step <= 9 ? 15 : [11, 14].contains(step) ? 30 : 20
        precondition(request.timeoutInterval == timeout, "Studio operation timeout")
        let status: Int
        let body: Data
        let etag: String?
        switch step {
        case 0, 1, 3:
            precondition(request.url?.path == "/v1/studio/catalog", "catalog path")
            precondition(request.value(forHTTPHeaderField: "If-None-Match") == (step == 0 ? nil : step == 1 ? Self.oldTag : Self.newTag), "catalog validator")
            let tag = step == 0 ? Self.oldTag : step == 1 ? Self.newTag : Self.rotatedTag
            let documents: [[String: Any]] = (1...8).map { index in
                var document: [String: Any] = ["id": "fixture-\(index)", "title": "Fixture \(index)",
                    "category": "Fixture", "detail": "Synthetic document", "format": "PDF",
                    "driveUrl": "https://drive.google.com/file/d/fixture-\(index)/view"]
                if step == 0 { document["unavailable"] = "source_unreadable" }
                else { document["media"] = step == 3 ? Self.nextMedia : Self.media; document["bytes"] = 321 }
                return document
            }
            let catalog: [String: Any] = ["etag": String(tag.dropFirst().dropLast()), "updatedAt": "2026-11-01T00:00:00Z",
                "principles": [], "adoptedPrincipleId": NSNull(), "documents": documents, "capabilities": [], "brief": []]
            body = try! JSONSerialization.data(withJSONObject: ["data": catalog, "requestId": "fixture"])
            status = 200
            etag = tag
        case 2, 4:
            precondition(request.url?.path == "/v1/studio/catalog", "cached catalog path")
            let tag = step == 2 ? Self.newTag : Self.rotatedTag
            precondition(request.value(forHTTPHeaderField: "If-None-Match") == tag, "new catalog validator")
            status = 304
            body = Data()
            etag = tag
        case 5:
            precondition(request.value(forHTTPHeaderField: "If-None-Match") == Self.rotatedTag, "offline catalog validator")
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        case 6, 7:
            precondition(request.url?.path == "/v1/studio/projects/\(Self.projectID)", "project path")
            let project: [String: Any] = ["id": Self.projectID, "title": "Fixture", "revision": 2, "pages": [],
                "assets": [["id": "pending", "name": "Pending video", "kind": "video", "preparing": true]]]
            let versionID = step == 6 ? Self.oldVersion : Self.newVersion
            var version: [String: Any] = ["id": versionID, "revision": 2, "kind": "video", "name": "fixture.mp4",
                "createdAt": "2026-11-01T00:00:00Z", "bytes": 321,
                "media": "/api/studio/media/\(Self.projectID)/\(versionID).mp4"]
            if step == 7 { version["width"] = 1280; version["height"] = 720; version["duration"] = 12 }
            let preparing: [String: Any] = ["id": String(repeating: "3", count: 64), "revision": 2, "kind": "video",
                "name": "preparing.mp4", "createdAt": "2026-11-01T00:00:00Z", "bytes": 100, "preparing": true]
            let detail: [String: Any] = ["project": project, "versions": [version, preparing], "delivery": NSNull(), "reviews": []]
            body = try! JSONSerialization.data(withJSONObject: ["data": detail, "requestId": "fixture"])
            status = 200
            etag = nil
        case 8:
            precondition(request.url?.path == "/v1/studio/snapshot", "snapshot path")
            let atelier: [String: Any] = ["version": 1, "projectId": "atelier-202612", "aspects": ["1:1", "4:5", "16:9", "9:16"],
                "providers": [
                    ["id": "google-ultra", "label": "Google Ultra", "kinds": ["image", "video"], "readiness": "unknown", "checkedAt": "2026-12-03T00:00:00Z"],
                    ["id": "colab-ultra", "label": "Colab Ultra", "kinds": ["video"], "readiness": "blocked", "note": "Lease in use", "checkedAt": "2026-12-03T00:00:00Z"],
                    ["id": "unsafe-fixture", "label": "Unsafe fixture", "kinds": ["image"], "readiness": "ready", "checkedAt": "2026-12-03T00:00:00Z"]
                ], "stylePacks": [["id": "paper-light", "name": "Paper light", "kinds": ["image"]]]]
            let snapshot: [String: Any] = ["online": true, "accepting": true, "contract": 2, "projects": [], "principles": [], "requests": [], "atelier": atelier]
            body = try! JSONSerialization.data(withJSONObject: ["data": snapshot, "requestId": "fixture"])
            status = 200
            etag = nil
        case 9:
            precondition(request.url?.path == "/v1/studio/reviews" && request.httpMethod == "POST", "review path")
            precondition(request.value(forHTTPHeaderField: "Idempotency-Key") != nil, "review key")
            let review: [String: Any] = ["id": Self.reviewID, "projectId": Self.projectID, "revision": 2,
                "target": ["kind": "project"], "verdict": "adopt", "createdAt": "2026-11-01T00:00:00Z"]
            body = try! JSONSerialization.data(withJSONObject: ["data": review, "requestId": "fixture"])
            status = 201
            etag = nil
        case 10:
            precondition(request.url?.path == "/v1/studio/request-id")
            body = try! JSONSerialization.data(withJSONObject: ["data": ["id": Self.atelierID], "requestId": "fixture"])
            status = 200; etag = nil
        case 11, 14:
            precondition(request.httpMethod == "POST" && request.url?.path == "/v1/studio/requests")
            let key = request.value(forHTTPHeaderField: "Idempotency-Key")!
            let received: Data
            if let body = request.httpBody { received = body }
            else {
                let stream = request.httpBodyStream!
                stream.open(); defer { stream.close() }
                var data = Data(), bytes = [UInt8](repeating: 0, count: 1024)
                while true {
                    let size = stream.read(&bytes, maxLength: bytes.count)
                    precondition(size >= 0)
                    if size == 0 { break }
                    data.append(contentsOf: bytes.prefix(size))
                }
                received = data
            }
            let durable = try! JSONDecoder().decode(LAAAtelierReceipt.self, from: Data(contentsOf: Self.receiptFile!))
            precondition(durable.key == key && durable.body == received && durable.request.id == Self.atelierID)
            if step == 11 {
                Self.submittedKey = key; Self.submittedBody = received
                client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return
            }
            precondition(Self.submittedKey != key && Self.submittedBody == received)
            let requestObject = try! JSONSerialization.jsonObject(with: received)
            body = try! JSONSerialization.data(withJSONObject: ["data": ["request": requestObject, "status": "queued", "updatedAt": "2026-12-03T00:00:00Z"], "requestId": "fixture"])
            status = 201; etag = nil
        case 12, 13:
            precondition(request.httpMethod == "GET" && request.url?.path == "/v1/studio/requests/\(Self.atelierID)")
            status = step == 12 ? 503 : 404; etag = nil
            body = try! JSONSerialization.data(withJSONObject: ["error": ["code": step == 12 ? "studio_not_connected" : "studio_request_missing"], "requestId": "fixture"])
        default:
            preconditionFailure("Unexpected fixture request at step \(step)")
        }
        let headers = etag.map { ["ETag": $0] } ?? [:]
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main struct StudioV2ClientTests {
    @MainActor static func main() async throws {
        let deviceID = "fixture-" + UUID().uuidString
        let cache = LAAStudioDraftStore.file(deviceID: deviceID)!.deletingLastPathComponent()
            .appendingPathComponent("catalog-\(deviceID).json")
        defer { try? FileManager.default.removeItem(at: cache) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StudioFixtureProtocol.self]
        let client = LAABridgeClient(session: URLSession(configuration: config))
        let credentials = LAABridgeCredentials(baseURL: URL(string: "https://fixture.ts.net:8445")!, deviceID: deviceID, token: "fixture")
        let bridge = LAABridgeSession(credentials: credentials, client: client)

        let old = try await LAAStudioData.catalog(bridge)
        precondition(!old.stale && old.catalog.documents.count == 8 && old.catalog.documents.allSatisfy { $0.unavailable == "source_unreadable" && $0.media == nil })
        let updated = try await LAAStudioData.catalog(bridge)
        precondition(!updated.stale && updated.catalog.documents.count == 8 && updated.catalog.documents.allSatisfy { $0.media == StudioFixtureProtocol.media && $0.bytes == 321 && $0.unavailable == nil })
        let unchanged = try await LAAStudioData.catalog(bridge)
        precondition(!unchanged.stale && unchanged.catalog.etag == updated.catalog.etag && unchanged.catalog.documents.allSatisfy { $0.bytes == 321 })
        let rotated = try await LAAStudioData.catalog(bridge)
        precondition(!rotated.stale && rotated.catalog.etag != updated.catalog.etag && rotated.catalog.documents.allSatisfy { $0.media == StudioFixtureProtocol.nextMedia })
        let unchangedAgain = try await LAAStudioData.catalog(bridge)
        precondition(unchangedAgain.catalog.etag == rotated.catalog.etag && unchangedAgain.catalog.documents.allSatisfy { $0.media == StudioFixtureProtocol.nextMedia })
        let offline = try await LAAStudioData.catalog(bridge)
        precondition(offline.stale && offline.catalog.etag == rotated.catalog.etag)
        let project = try await LAAStudioData.project(StudioFixtureProtocol.projectID, bridge: bridge)
        precondition(project.project.revision == 2 && project.versions[0].id == StudioFixtureProtocol.oldVersion)
        precondition(project.versions[0].poster == nil && project.versions[0].width == nil &&
                     project.versions[0].height == nil && project.versions[0].duration == nil)
        precondition(project.versions[1].preparing == true && project.versions[1].media == nil &&
                     project.versions[1].poster == nil && project.project.assets?.first?.preparing == true)
        let projectAfter = try await LAAStudioData.project(StudioFixtureProtocol.projectID, bridge: bridge)
        precondition(projectAfter.versions[0].id == StudioFixtureProtocol.newVersion && projectAfter.versions[0].width == 1280 &&
                     projectAfter.versions[0].height == 720 && projectAfter.versions[0].duration == 12 && StudioFixtureProtocol.step == 8)
        let oldPath = LAAStudioMedia.bridgePath(project.versions[0].media, allowed: ["mp4"])
        let newPath = LAAStudioMedia.bridgePath(projectAfter.versions[0].media, allowed: ["mp4"])
        precondition(oldPath != nil && newPath != nil && oldPath != newPath && newPath!.contains(StudioFixtureProtocol.newVersion))
        let snapshot = try await LAAStudioData.snapshot(bridge)
        precondition(snapshot.supportsV2 && snapshot.supportsAtelier)
        try checkAtelier(snapshot)
        try checkAdditiveMedia(snapshot)
        let review = LAAStudioReview(id: StudioFixtureProtocol.reviewID, projectId: StudioFixtureProtocol.projectID,
                                     revision: 2, target: .project, verdict: "adopt", comment: nil)
        let saved = try await LAAStudioData.review(review, body: JSONEncoder().encode(review), key: .init(), bridge: bridge)
        precondition(saved.sameSubmission(as: review) && saved.createdAt != nil && StudioFixtureProtocol.step == 10)
        try checkDraftRecovery(deviceID: deviceID)
        try await checkAtelierReceipts(snapshot, bridge: bridge)
        precondition(StudioFixtureProtocol.step == 15)
        print("Astrantia v2 client: 15 HTTP fixture requests; revision routing, gallery join/order, preview disclosure, and draft/receipt recovery passed")
    }

    private static func checkAtelier(_ snapshot: LAAStudioSnapshot) throws {
        guard let capability = snapshot.atelier else { preconditionFailure("missing capability") }
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        let decoded = try decoder.decode(LAAAtelierCapability.self, from: encoder.encode(capability))
        precondition(decoded == capability)
        let media = capability.mediaOptions
        precondition(capability.media == nil && media.map(\.id) == ["image", "video"])
        precondition(media[0].engines.map(\.id) == ["google-ultra"])
        precondition(media[0].engines[0].selectable && !media[1].engines[1].selectable && media[1].engines[1].note == "Lease in use")
        let image = LAAAtelierGenerate(kind: "image", provider: "google-ultra", aspect: "16:9", stylePack: "paper-light")
        let video = LAAAtelierGenerate(kind: "video", provider: "google-ultra", aspect: "9:16")
        precondition(capability.permits(image) && capability.permits(video))
        precondition(!capability.permits(.init(kind: "video", provider: "colab-ultra", aspect: "16:9")))
        precondition(!capability.permits(.init(kind: "image", provider: "unsafe-fixture", aspect: "16:9")))
        precondition(!capability.permits(.init(kind: "video", provider: "google-ultra", aspect: "16:9", stylePack: "paper-light")))
        let samples = try [image, video].enumerated().map { index, generate in
            let prefix = index == 0 ? "abe14fea" : "12345678"
            let id = "\(prefix)-5417-4e19-a52a-73c56631bb00"
            let projectID = index == 0 ? "atelier-202611" : "atelier-202612"
            let request = LAAStudioRequest(id: id, projectId: projectID, expectedRevision: 1, prompt: "First line\nDetails", create: nil,
                                           principle: nil, generate: generate)
            let data = try encoder.encode(request)
            let roundTrip = try decoder.decode(LAAStudioRequest.self, from: data)
            let wire = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let generation = wire?["generate"] as? [String: String]
            precondition(roundTrip == request && generation?["stylePack"] == generate.stylePack)
            precondition(generation?.count == (generate.stylePack == nil ? 3 : 4) && wire?["create"] == nil)
            let asset = LAAStudioAsset(id: prefix, name: "ATL-\(prefix).\(index == 0 ? "PNG" : "MP4")", kind: generate.kind, url: nil, poster: nil,
                                       unavailable: nil, previewOnly: nil, width: 768, height: 1024, duration: index == 0 ? nil : 6,
                                       requestId: index == 1 ? id : nil)
            let stamp = index == 0 ? "2026-11-30T09:00:00Z" : "2026-12-01T00:00:01.123Z"
            let project = LAAStudioProject(id: projectID, title: "Fixture", revision: 2, pages: [], assets: [asset], syncedAt: stamp,
                                           driveUrl: nil, deliveredRevision: nil)
            let record = LAAStudioRecord(request: request, status: "completed", bootId: nil, updatedAt: stamp, report: nil)
            return (project, record)
        }
        let ignored = LAAStudioProject(id: "atelier-December", title: "Ignore", revision: 2, pages: [], assets: samples[0].0.assets,
                                       syncedAt: nil, driveUrl: nil, deliveredRevision: nil)
        let gallery = LAAStudioSnapshot(online: true, accepting: true, lastSeen: nil, projects: samples.map(\.0) + [ignored],
                                        principles: [], requests: samples.map(\.1), atelier: capability)
        let items = LAAAtelierWorkItem.collect(gallery, records: gallery.requests)
        precondition(items.map(\.projectID) == ["atelier-202612", "atelier-202611"])
        precondition(items[0].isVideo && items[0].record?.request.generate == video && items[0].firstLine == "First line")
        precondition(items[0].dimensions == "768 × 1024" && items[0].duration == "6 s" && items[1].duration == nil)
        let legacy = try decoder.decode(LAAStudioSnapshot.self, from: Data(#"{"online":true,"accepting":true,"projects":[],"principles":[],"requests":[]}"#.utf8))
        let prior = samples[0].1
        precondition(prior.revisionRoute(in: legacy) == .unavailable && prior.revisionRoute(in: nil) == .unavailable)
        precondition(prior.revisionRoute(in: gallery) == .atelier && prior.atelierRevision(id: prior.id, in: gallery) == nil)
        let retry = prior.atelierRevision(id: UUID().uuidString.lowercased(), in: gallery)!
        precondition(retry.generate == prior.request.generate && retry.id != prior.id && retry.create == nil)
        precondition(retry.projectId == "atelier-202612" && retry.expectedRevision == 2)
        let unreceived = LAAStudioRecord(request: retry, status: "unreceived", bootId: nil, updatedAt: prior.updatedAt, report: nil)
        precondition(unreceived.awaitingAtelierRecovery && !unreceived.active && unreceived.canRequestAgain)

        let root = "/api/studio/media/atelier-202612/" + String(repeating: "a", count: 64)
        let preview = LAAStudioAsset(id: "preview", name: "unrelated-name.webp", kind: "image", url: root + ".webp", poster: nil,
                                     unavailable: nil, previewOnly: true, width: 4096, height: 4096, requestId: prior.id)
        var original = preview
        original.originalUrl = root + ".png"
        original.createdAt = "2026-12-02T01:00:00Z"
        precondition(preview.exportsPreview && preview.exportPath?.hasSuffix(".webp") == true)
        precondition(preview.previewExportDisclosure(dimensions: "1024 × 1024") == "WEBP preview · 1024 × 1024")
        precondition(!original.exportsPreview && original.exportPath?.hasSuffix(".png") == true && original.previewExportDisclosure(dimensions: nil) == nil)
        var decoy = preview; decoy.requestId = nil
        let orphan = LAAStudioAsset(id: "orphan", name: "atl-98765432.jpg", kind: "image", url: nil, poster: nil, unavailable: nil, previewOnly: nil)
        var doesNotFallBack = samples[0].0.assets!.first!
        doesNotFallBack.requestId = "11111111-1111-4111-8111-111111111111"
        let projectWithMixedAssets = LAAStudioProject(id: "atelier-202612", title: "Mixed", revision: 3, pages: [],
            assets: [decoy, original, orphan, doesNotFallBack] + samples[1].0.assets!, syncedAt: "2027-01-01T00:00:00Z", driveUrl: nil, deliveredRevision: nil)
        let mixed = LAAStudioSnapshot(online: true, accepting: true, lastSeen: nil, projects: [projectWithMixedAssets, ignored],
                                       principles: [], requests: [prior, samples[1].1], atelier: capability)
        let ordered = LAAAtelierWorkItem.collect(mixed, records: mixed.requests)
        precondition(ordered.map { $0.asset.id } == [original.id, samples[1].0.assets!.first!.id, doesNotFallBack.id, orphan.id])
        precondition(ordered.first?.record?.id == prior.id && ordered[2].record == nil && ordered[2].stamp == nil && ordered.last?.stamp == nil)
        let legacyProject = LAAStudioProject(id: "atelier-202610", title: "Legacy", revision: 1, pages: [],
            assets: samples[0].0.assets, syncedAt: nil, driveUrl: nil, deliveredRevision: nil)
        let crossMonth = LAAStudioSnapshot(online: true, accepting: true, lastSeen: nil, projects: [legacyProject],
                                           principles: [], requests: [prior], atelier: capability)
        let collision = LAAStudioRecord(request: .init(id: "abe14fea-aaaa-4aaa-aaaa-aaaaaaaaaaaa", projectId: "atelier-202609",
            expectedRevision: 0, prompt: "Unrelated", create: nil, principle: nil, generate: image), status: "completed", bootId: nil, updatedAt: prior.updatedAt, report: nil)
        precondition(LAAAtelierWorkItem.collect(crossMonth, records: [prior]).first?.record == prior)
        precondition(LAAAtelierWorkItem.collect(crossMonth, records: [prior, collision]).first?.record == nil)
        precondition(LAAAtelierWorkItem.collect(gallery, records: gallery.requests + [collision]).last?.record == prior)
    }

    @MainActor private static func checkAdditiveMedia(_ snapshot: LAAStudioSnapshot) throws {
        let json = #"""
          {"version":1,"projectId":"atelier-202612","aspects":["1:1","4:5","16:9","9:16"],"stylePacks":[],"providers":[],"media":[
            {"kind":"image","label":"Image","lane":"direct","engines":[
              {"id":"google-ultra","label":"Ultra","readiness":"unknown","checkedAt":"x","models":[{"id":"banana","label":"Nano Banana","selectable":false}],"cost":{"unit":"subscription"}},
              {"id":"colab-ultra","label":"Colab","readiness":"ready","checkedAt":"x","models":[{"id":"chroma1-hd","label":"Chroma1 HD","selectable":true}],"cost":{"unit":"cu"}}]},
            {"kind":"upscale","label":"Upscale","lane":"direct","needsSource":"image-or-video","engines":[
              {"id":"magnific","label":"Magnific","readiness":"ready","checkedAt":"x","models":[],"cost":{"unit":"credits","balance":999,"balanceSource":"live"}},
              {"id":"local","label":"Local","readiness":"blocked","checkedAt":"x","models":[],"note":"Unavailable","cost":{"unit":"none"}}]},
            {"kind":"audio","label":"Audio","lane":"direct","engines":[{"id":"google-ultra","label":"Ultra","readiness":"unknown","checkedAt":"x","models":[],"cost":{"unit":"subscription"}}]},
            {"kind":"document","label":"Document","lane":"studio","engines":[{"id":"astrantia-mac","label":"Astrantia (Mac)","readiness":"ready","checkedAt":"x","models":[],"cost":{"unit":"none"}}]}
          ]}
          """#
        let capability = try JSONDecoder().decode(LAAAtelierCapability.self, from: Data(json.utf8))
        precondition(capability.mediaOptions.map(\.id) == ["image", "upscale", "audio", "document"])
        let upscale = capability.mediaOptions[1]
        precondition(upscale.needsSource == "image-or-video" && upscale.engines.map(\.mark) == ["●", "▲"])
        let magnific = upscale.engines[0]
        precondition(magnific.balance(snapshotCached: false) == .init(credits: 999, isLive: true) && !upscale.engines[1].selectable)
        precondition(magnific.balance(snapshotCached: true) == .init(credits: 999, isLive: false))
        var staleJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as! [String: Any]
        staleJSON["stale"] = true; staleJSON["fetchedAt"] = "2026-12-01T10:00:00Z"
        let stale = try JSONDecoder().decode(LAAStudioSnapshot.self, from: JSONSerialization.data(withJSONObject: staleJSON))
        precondition(stale.atelierChecksAreCached && stale.fetchedAt != nil && !snapshot.atelierChecksAreCached)
        let auto = LAAAtelierGenerate(kind: "image", provider: "google-ultra", aspect: nil)
        let wire = try JSONSerialization.jsonObject(with: JSONEncoder().encode(auto)) as? [String: String]
        precondition(wire?.keys.count == 2 && capability.permits(auto))
        precondition(capability.aspects == LAAAtelierGenerate.aspects)
        precondition(capability.permits(.init(kind: "image", provider: "colab-ultra", aspect: "4:5", model: "chroma1-hd")))
        precondition(!capability.permits(.init(kind: "image", provider: "colab-ultra", aspect: "4:3", model: "chroma1-hd")))
        precondition(!capability.permits(.init(kind: "image", provider: "google-ultra", aspect: nil, model: "banana")))
        precondition(capability.permits(.init(kind: "audio", provider: "google-ultra", aspect: nil)))
        precondition(!capability.permits(.init(kind: "audio", provider: "google-ultra", aspect: "1:1")))
        precondition(capability.permits(.init(kind: "upscale", provider: "magnific", aspect: nil, sourceAssetId: "asset-1", target: "4k")))
        var current = snapshot; current.atelier = capability
        let id = UUID().uuidString, request = current.atelierCreation(id: id, prompt: "Brand brief", kind: "document")
        precondition(request?.projectId == id && request?.expectedRevision == 0 && request?.create?.intent == "document")
        precondition(request?.prompt.hasSuffix("\n\nBrand brief") == true && request?.generate == nil)
        precondition(current.atelierCreation(id: id, prompt: "Brand brief", kind: "web") == nil)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("engine-test-\(UUID())")
        defer { try? FileManager.default.removeItem(at: temp) }
        let session = LAAAtelierSession(store: .init(directory: temp))
        session.connect("fixture"); session.prompt = "Image"
        session.chooseEngine("google-ultra")
        precondition(session.canSubmit(current))
        let colab = capability.mediaOptions[0].engines[1]
        var refreshed = capability
        refreshed.media = [.init(kind: "image", label: "Image", lane: "direct", engines: [colab])]
        current.atelier = refreshed
        session.updateCapability(refreshed)
        precondition(session.provider == "google-ultra" && session.engineWasChosen && !session.canSubmit(current))
        session.chooseEngine(colab.id, model: colab.models[0].id)
        precondition(session.canSubmit(current))
        current.atelier?.media = []
        precondition(current.atelier?.mediaOptions.isEmpty == true)
        try checkCraftPhases()
    }

    private static func checkCraftPhases() throws {
        let reports = [
            #"{"id":"a","bootId":"fixture","sequence":1,"status":"accepted","text":"","approvals":[]}"#,
            #"{"id":"a","bootId":"fixture","sequence":2,"status":"running","text":"","approvals":[]}"#,
            #"{"id":"a","bootId":"fixture","sequence":3,"status":"running","text":"","approvals":[],"phase":"importing"}"#,
        ]
        let phase = try reports.map { json in
            let report = try JSONDecoder().decode(LAAStudioReport.self, from: Data(json.utf8))
            return LAAAtelierCraftPhase(status: report.status, phase: report.phase)
        }
        precondition(phase == [.drafting, .composing, .refining])
    }

    @MainActor private static func checkAtelierReceipts(_ snapshot: LAAStudioSnapshot, bridge: LAABridgeSession) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("atelier-fixture-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let scope = LAAStudioCache.scope(bridge)
        var allowClear = false
        var store = LAAAtelierReceiptStore(directory: dir)
        store.clearOverride = { scope in allowClear && LAAAtelierReceiptStore(directory: dir).clear(scope: scope) }
        let file = store.file(scope: scope)
        StudioFixtureProtocol.receiptFile = file
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("unreadable".utf8).write(to: file)
        let atelier = LAAAtelierSession(store: store)
        atelier.connect(scope)
        atelier.prompt = "First attempt"
        precondition(atelier.storageFailure && atelier.blocksStart && !atelier.canSubmit(snapshot))
        await atelier.submit(snapshot, bridge: bridge)
        precondition(StudioFixtureProtocol.step == 10, "Unreadable receipt must block POST before even requesting an ID")
        LAAStudioCache.saveSnapshot(snapshot, scope: scope, directory: dir)
        LAAStudioCache.invalidateDisplay(scope: scope, directory: dir)
        precondition(LAAStudioCache.loadSnapshot(scope: scope, directory: dir) == nil)
        guard case .unreadable = store.load(scope: scope) else { preconditionFailure("Display invalidation must not destroy receipt") }
        allowClear = true
        atelier.recoverStorage(discardAfterCheckingMac: true)
        guard case .missing = store.load(scope: scope) else { preconditionFailure("Explicit recovery did not clear receipt") }
        let request = snapshot.atelierRequest(id: UUID().uuidString, prompt: atelier.prompt,
                                              generate: atelier.generation(in: snapshot.atelier!))!
        let retry = LAAStudioRecord(request: request, status: "failed", bootId: nil, updatedAt: "", report: nil)
        var stale = snapshot
        stale.stale = true
        precondition(stale.online && retry.canRequestAgain && retry.revisionRoute(in: stale) == .atelier && !atelier.blocksStart)
        await atelier.submit(stale, retry: retry, bridge: bridge)
        precondition(StudioFixtureProtocol.step == 10 && atelier.pendingID == nil && !atelier.blocksStart,
                     "An online but stale snapshot must not request a new Retry ID or POST")
        await atelier.submit(snapshot, bridge: bridge)
        precondition(atelier.pendingID == StudioFixtureProtocol.atelierID && !atelier.knownMissing && atelier.blocksStart,
                     "Timeout must retain receipt; step=\(StudioFixtureProtocol.step) notice=\(atelier.notice ?? "none")")
        _ = await atelier.reconcile(StudioFixtureProtocol.atelierID, bridge: bridge)
        precondition(!atelier.knownMissing)
        await atelier.resend(snapshot, bridge: bridge)
        precondition(StudioFixtureProtocol.step == 13, "Ambiguous 503 must not resend")
        guard case .loaded(let unresolved) = store.load(scope: scope) else { preconditionFailure("Missing unresolved receipt") }
        precondition(unresolved.key == StudioFixtureProtocol.submittedKey)
        _ = await atelier.reconcile(StudioFixtureProtocol.atelierID, bridge: bridge)
        precondition(atelier.knownMissing)
        allowClear = false
        await atelier.resend(snapshot, bridge: bridge)
        precondition(atelier.storageFailure && atelier.pendingID == unresolved.request.id && atelier.blocksStart)
        guard case .loaded(let resent) = store.load(scope: scope) else { preconditionFailure("Failed clear discarded the pending guard") }
        precondition(resent.body == unresolved.body && resent.key != unresolved.key && resent.request == unresolved.request)
        await atelier.submit(snapshot, bridge: bridge)
        precondition(StudioFixtureProtocol.step == 15, "Failed clear must block new POST")
        allowClear = true
        atelier.recoverStorage()
        precondition(!atelier.blocksStart && atelier.pendingID == nil)
    }

    private static func checkDraftRecovery(deviceID: String) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("studio-review-fixture-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let projectID = StudioFixtureProtocol.projectID
        let old = LAAStudioReview.Target.version(StudioFixtureProtocol.oldVersion)
        let new = LAAStudioReview.Target.version(StudioFixtureProtocol.newVersion)
        var state = LAAStudioReviewEditorState()
        state.comment = "旧版への講評"; state.verdict = "revise"
        precondition(LAAStudioReviewStore.save(state, deviceID: deviceID, projectID: projectID, target: old,
                                              targetName: "fixture.mp4", revision: 2, directory: directory))
        guard case .missing = LAAStudioReviewStore.load(deviceID: deviceID, projectID: projectID, target: new, directory: directory) else {
            preconditionFailure("must not transfer a draft to a new key")
        }
        var lost = LAAStudioReviewStore.displaced(deviceID: deviceID, projectID: projectID,
                                                 listedVersionIDs: [StudioFixtureProtocol.newVersion], directory: directory)
        precondition(lost.count == 1 && lost[0].target == old && lost[0].targetName == "fixture.mp4" &&
                     lost[0].revision == 2 && lost[0].state == state)
        precondition(LAAStudioReviewStore.displaced(deviceID: "other-device", projectID: projectID, listedVersionIDs: [], directory: directory).isEmpty)
        precondition(LAAStudioReviewStore.displaced(deviceID: deviceID, projectID: projectID, listedVersionIDs: [StudioFixtureProtocol.oldVersion], directory: directory).isEmpty)

        let review = LAAStudioReview(id: UUID().uuidString.lowercased(), projectId: projectID, revision: 2,
                                     target: old, verdict: state.verdict, comment: state.comment)
        var draft = try LAAStudioReviewDraft(review: review); draft.pending = true
        state.pending = draft
        precondition(LAAStudioReviewStore.save(state, deviceID: deviceID, projectID: projectID, target: old,
                                              targetName: "fixture.mp4", revision: 2, directory: directory))
        lost = LAAStudioReviewStore.displaced(deviceID: deviceID, projectID: projectID, listedVersionIDs: [], directory: directory)
        guard lost.count == 1, var retry = lost[0].state.pending else { preconditionFailure("uncertain draft missing") }
        let body = retry.body, previousKey = retry.key
        retry.rotateKey()
        precondition(retry.body == body && retry.review.id == review.id && retry.review.target == old && retry.key != previousKey)

        let legacyTarget = LAAStudioReview.Target.version(String(repeating: "3", count: 64))
        let legacyReview = LAAStudioReview(id: UUID().uuidString.lowercased(), projectId: projectID, revision: 2,
                                           target: legacyTarget, verdict: nil, comment: "Legacy pending")
        var legacy = LAAStudioReviewEditorState(); legacy.comment = "Legacy pending"
        legacy.pending = try LAAStudioReviewDraft(review: legacyReview)
        let legacyFile = LAAStudioReviewStore.file(deviceID: deviceID, projectID: projectID, target: legacyTarget, directory: directory)!
        try JSONEncoder().encode(legacy).write(to: legacyFile)
        guard case .loaded(let loadedLegacy) = LAAStudioReviewStore.load(deviceID: deviceID, projectID: projectID,
                                                                         target: legacyTarget, directory: directory) else {
            preconditionFailure("legacy draft must still load")
        }
        precondition(loadedLegacy == legacy)
        precondition(LAAStudioReviewStore.displaced(deviceID: deviceID, projectID: projectID, listedVersionIDs: [], directory: directory)
            .contains { $0.target == legacyTarget && $0.state == legacy })
        precondition(LAAStudioReviewStore.upgradeLegacy(deviceID: deviceID, projectID: projectID, target: legacyTarget,
                                                       targetName: "legacy.mp4", revision: 2, directory: directory))
        precondition(LAAStudioReviewStore.displaced(deviceID: deviceID, projectID: projectID, listedVersionIDs: [], directory: directory)
            .contains { $0.target == legacyTarget && $0.targetName == "legacy.mp4" && $0.state == legacy })

        let unsentTarget = LAAStudioReview.Target.version(String(repeating: "4", count: 64))
        var unsent = LAAStudioReviewEditorState(); unsent.comment = "Legacy unsent"
        let unsentFile = LAAStudioReviewStore.file(deviceID: deviceID, projectID: projectID, target: unsentTarget, directory: directory)!
        try JSONEncoder().encode(unsent).write(to: unsentFile)
        precondition(LAAStudioReviewStore.upgradeLegacy(deviceID: deviceID, projectID: projectID, target: unsentTarget,
                                                       targetName: "unsent.mp4", revision: 2, directory: directory))
        precondition(LAAStudioReviewStore.displaced(deviceID: deviceID, projectID: projectID, listedVersionIDs: [], directory: directory)
            .contains { $0.target == unsentTarget && $0.targetName == "unsent.mp4" && $0.state == unsent })
        let invalidTarget = LAAStudioReview.Target.version(String(repeating: "5", count: 64))
        let invalidFile = LAAStudioReviewStore.file(deviceID: deviceID, projectID: projectID, target: invalidTarget, directory: directory)!
        let invalidData = Data("unreadable".utf8); try invalidData.write(to: invalidFile)
        precondition(!LAAStudioReviewStore.upgradeLegacy(deviceID: deviceID, projectID: projectID, target: invalidTarget,
                                                        targetName: "invalid.mp4", revision: 2, directory: directory))
        let preserved = try Data(contentsOf: invalidFile)
        precondition(preserved == invalidData)
        for (status, code, editable) in [(404, "studio_review_target_missing", true), (409, "studio_revision_unknown", true),
                                         (409, "studio_review_id_conflict", false), (503, "studio_not_connected", false)] {
            let error = LAABridgeHTTPError(status: status, code: code, message: nil, retryable: false, details: nil, requestId: nil, currentETag: nil)
            precondition(LAAStudioReviewDraft.definitelyRejected(error) == editable)
        }
    }
}
