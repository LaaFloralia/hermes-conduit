#if LAA_BUILD
import Foundation
import XCTest
@testable import Conduit

@MainActor
final class HaruLiveVoiceTests: XCTestCase {
    func testRestoredOptInPromotedAutoStartAndStaleCacheAreInert() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for key in [LAAHaruOptInStore.optInKey, LAAHaruOptInStore.noticeAckKey] { defaults.set(true, forKey: key) }
        let legacy = #"{"order":["haru_live","local_live"],"engines":{"haru_live":{"enabled":true,"promoted":true,"autoStart":true,"runtimeState":"ready"},"local_live":{"enabled":true}}}"#
        defaults.set(Data(legacy.utf8), forKey: LAAStaffCallEngineStore.defaultsKey)
        let store = LAAStaffCallEngineStore(defaults: defaults, read: { throw URLError(.notConnectedToInternet) })
        let cached = await store.refresh(force: true)
        XCTAssertFalse(store.lastRefreshSucceeded)
        XCTAssertEqual(cached.candidates, [.localLive])
        XCTAssertEqual(cached.order, [.localLive])
        XCTAssertEqual(Set(cached.engines.keys), ["local_live"])
        XCTAssertNil(defaults.object(forKey: LAAHaruOptInStore.optInKey))
        XCTAssertNil(defaults.object(forKey: LAAHaruOptInStore.noticeAckKey))
        let data = try XCTUnwrap(defaults.data(forKey: LAAStaffCallEngineStore.defaultsKey))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("haru"))
        for staff in LAAStaff.allCases {
            let profile = "laa-" + staff.rawValue
            XCTAssertNil(LAAEmployeeCallPlan.make(profile: profile, route: .haru(fallback: .localLive), savedVoice: nil))
            XCTAssertEqual(LAAEmployeeCallPlan.make(profile: profile, engine: .localLive, savedVoice: nil)?.voice, profile)
        }
    }
}
#endif
