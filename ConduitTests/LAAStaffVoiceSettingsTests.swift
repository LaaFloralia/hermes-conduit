#if LAA_BUILD && DEBUG
import SwiftUI
import XCTest
@testable import Conduit

@MainActor
final class LAAStaffVoiceSettingsTests: XCTestCase {
    func testBridgeEnvelopeAndErrorsStayScopedToThePairedMac() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SpeechResponse.self]
        let local = URLSession(configuration: config)
        defer { local.invalidateAndCancel() }
        let session = LAABridgeSession(client: LAABridgeClient(session: local), readCredentials: {
            .init(baseURL: URL(string: "https://fixture.invalid")!, deviceID: "test", token: "fixture")
        })
        let settings = try await session.staffVoice()
        XCTAssertEqual(settings.tts.saved, .qwen3)
        XCTAssertEqual(settings.stt.next, .haas)
        XCTAssertFalse(settings.canStart(.cto))
        do {
            _ = try await session.staffVoice(.init(revision: settings.revision, tts: .irodori, stt: nil))
            XCTFail("A stale revision must not succeed")
        } catch {
            XCTAssertEqual(error as? LAABridgeError, .conflict)
        }
        do {
            _ = try await LAABridgeSession(statusForTesting: .unpaired).staffVoice()
            XCTFail("No device credentials")
        } catch {
            XCTAssertEqual(error as? LAABridgeError, .unauthorized)
        }
    }

    func testSeparatePatchesAndActiveCallReadback() throws {
        for tts in [LAAStaffVoiceSettings.Engine.irodori, .qwen3] {
            for stt in [LAAStaffVoiceSettings.Engine.whisper, .haas] {
                let value = LAAStaffVoiceFixture.sample(tts: tts, stt: stt)
                XCTAssertEqual(value.tts.saved, tts)
                XCTAssertEqual(value.stt.next, stt)
                XCTAssertEqual(value.tts.observed, .qwen3)
                XCTAssertEqual(value.stt.observed, .whisper)
                XCTAssertEqual(value.stt.state == .pending, stt == .haas)
                XCTAssertTrue(value.canStart(.monet))
                XCTAssertFalse(value.canStart(.cto))
                XCTAssertTrue(value.tts.summary(ready: true, inCall: true).contains(tts.modelName))
                for change in [LAAStaffVoiceSettings.Change(revision: value.revision, tts: tts, stt: nil),
                               .init(revision: value.revision, tts: nil, stt: stt)] {
                    let data = try JSONEncoder().encode(change)
                    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
                    XCTAssertEqual(object.count, 2)
                    XCTAssertEqual(object["revision"], value.revision)
                    XCTAssertEqual(object["stt"], change.stt?.rawValue)
                    XCTAssertEqual(object["tts"], change.tts?.rawValue)
                }
            }
        }
    }

    func testUnavailableAndFallbackDoNotEnableCalls() {
        let invalid = LAAStaffVoiceSettings.Channel(saved: .haas, effective: .whisper, next: .whisper,
            runtime: .whisper, active: nil, state: .fallback, verified: false, fallback: true, override: false,
            reason: "model_not_installed", capabilities: [.init(id: .haas, available: false, reason: "model_not_installed")])
        XCTAssertFalse(invalid.usable)
        let summary = invalid.summary(ready: false, inCall: false)
        XCTAssertTrue(summary.contains("モデル未導入"))
        XCTAssertTrue(summary.contains("代替"))
        XCTAssertFalse(summary.contains("稼働："))
    }

    func testEngineStoreSetModeUpdatesModeAndPersistsConfig() async throws {
        let store = LAAStaffCallEngineStore(defaults: UserDefaults(suiteName: "test.staffCallMode.\(UUID().uuidString)")!)
        store.persists = false
        let initial = LAAStaffCallEngineConfig(
            order: [.localLive],
            engines: [
                LAAStaffCallEngineName.localLive.rawValue: .init(enabled: true),
                LAAStaffCallEngineName.gptLiveAPI.rawValue: .init(enabled: true, model: "gpt-live-1.2", voice: "marin", dailyCalls: 20),
            ],
            mode: .localLive
        )
        store.adopt(initial)
        XCTAssertEqual(store.config.mode, .localLive)
        XCTAssertEqual(store.engine, .localLive)

        var recorded: [LAAStaffCallEngineName] = []
        store.writeMode = { nextMode in
            recorded.append(nextMode)
            var updated = initial
            updated.mode = nextMode
            return updated
        }
        let switched = try await store.setMode(.gptLiveAPI)
        XCTAssertEqual(switched.mode, .gptLiveAPI)
        XCTAssertEqual(store.engine, .gptLive)
        let back = try await store.setMode(.localLive)
        XCTAssertEqual(back.mode, .localLive)
        XCTAssertEqual(store.engine, .localLive)
        XCTAssertEqual(recorded, [.gptLiveAPI, .localLive])
    }
}

private final class SpeechResponse: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.absoluteString == "https://fixture.invalid/v1/calls/voice-settings",
              request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture" else {
            client?.urlProtocol(self, didFailWithError: URLError(.userAuthenticationRequired))
            return
        }
        let write = request.httpMethod == "PATCH"
        let response = HTTPURLResponse(url: url, statusCode: write ? 409 : 200, httpVersion: nil, headerFields: nil)!
        let body = write ? #"{"error":{"code":"config_conflict"},"requestId":"fixture"}"# : #"""
        {"requestId":"fixture","data":{"revision":"v1:empty","activeCall":true,"ready":true,"warning":false,"missing":["cto"],
        "tts":{"saved":"qwen3","effective":"qwen3","next":"qwen3","runtime":"qwen3","active":"qwen3","state":"active","verified":false,"fallback":false,"override":false,"capabilities":[{"id":"qwen3","available":true},{"id":"irodori","available":true}]},
        "stt":{"saved":"haas","effective":"whisper","next":"haas","runtime":"whisper","active":"whisper","state":"pending","verified":true,"fallback":false,"override":false,"capabilities":[{"id":"haas","available":true},{"id":"whisper","available":true}]}}}
        """#
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
#endif
