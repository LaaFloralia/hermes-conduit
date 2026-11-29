#if LAA_BUILD
import XCTest
@testable import Conduit

@MainActor
final class LAAPerfSignpostTests: XCTestCase {
    private final class BodyLog: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [Data] = []
        var bodies: [Data] { lock.lock(); defer { lock.unlock() }; return storage }
        func append(_ body: Data) { lock.lock(); storage.append(body); lock.unlock() }
    }

    private func items(_ bodies: [Data]) throws -> [[String: Any]] {
        try bodies.flatMap { body in
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            return try XCTUnwrap(object["items"] as? [[String: Any]])
        }
    }

    func testSurfaceRawValuesAreThePerfSchemaNames() {
        XCTAssertEqual(LAAPerfSurface.workFMP.rawValue, "hortensia.work.fmp")
        XCTAssertEqual(LAAPerfSurface.workHistory.rawValue, "hortensia.work.history")
        XCTAssertEqual(LAAPerfSurface.staffSwitch.rawValue, "hortensia.staff.switch")
        XCTAssertEqual(LAAPerfSurface.inputReady.rawValue, "hortensia.input.ready")
        XCTAssertEqual(LAAPerfSurface.macColdLaunch.rawValue, "hortensia.mac.cold_launch")
        XCTAssertEqual(Set(LAAPerfSurface.allCases).count, 5)
    }

    func testUploadedEventHasExactlyTheSchemaFields() async throws {
        let log = BodyLog()
        let signposts = LAAPerfSignpost(transport: { body in log.append(body) })
        signposts.record(.workFMP, durationMs: 12.5, outcome: "ok")
        await signposts.flush()

        let item = try XCTUnwrap(items(log.bodies).first)
        XCTAssertEqual(Set(item.keys), ["ts", "app", "surface", "duration_ms", "platform", "outcome"])
        XCTAssertEqual(item["app"] as? String, "hortensia")
        XCTAssertEqual(item["surface"] as? String, "hortensia.work.fmp")
        XCTAssertEqual(item["duration_ms"] as? Double, 12.5)
        #if targetEnvironment(macCatalyst)
        XCTAssertEqual(item["platform"] as? String, "macos")
        #else
        XCTAssertEqual(item["platform"] as? String, "ios")
        #endif
        XCTAssertEqual(item["outcome"] as? String, "ok")
        let ts = try XCTUnwrap(item["ts"] as? String)
        XCTAssertTrue(ts.hasSuffix("Z"))
        XCTAssertNotNil(ts.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z$"#, options: .regularExpression))
    }

    func testRingBufferKeepsAtMost64Events() async throws {
        let log = BodyLog()
        let signposts = LAAPerfSignpost(transport: { body in log.append(body) })
        for _ in 0..<70 { signposts.record(.workHistory, durationMs: 1) }
        await signposts.flush()

        let uploaded = try items(log.bodies)
        XCTAssertEqual(uploaded.count, 64)
        XCTAssertTrue(uploaded.allSatisfy { $0["surface"] as? String == "hortensia.work.history" })
    }

    func testOutcomeAllowlistAndDurationSanitizing() async throws {
        let log = BodyLog()
        let signposts = LAAPerfSignpost(transport: { body in log.append(body) })
        signposts.record(.inputReady, durationMs: -2, outcome: "unexpected")
        signposts.record(.staffSwitch, durationMs: .nan, outcome: "error")
        signposts.record(.workHistory, durationMs: 4, outcome: "cancelled")
        signposts.record(.macColdLaunch, durationMs: 3, outcome: "ok")
        await signposts.flush()

        let uploaded = try items(log.bodies)
        XCTAssertEqual(uploaded.compactMap { $0["outcome"] as? String }, ["error", "error", "cancelled", "ok"])
        XCTAssertEqual(uploaded.compactMap { $0["duration_ms"] as? Double }, [0, 0, 4, 3])
    }

    func testIntervalEndRecordsANonnegativeDuration() async throws {
        let log = BodyLog()
        let signposts = LAAPerfSignpost(transport: { body in log.append(body) })
        var interval: LAAPerfSignpost.Interval? = signposts.begin(.workFMP)
        try await Task.sleep(for: .milliseconds(2))
        signposts.end(&interval)
        await signposts.flush()

        let item = try XCTUnwrap(items(log.bodies).first)
        XCTAssertEqual(item["surface"] as? String, "hortensia.work.fmp")
        XCTAssertGreaterThanOrEqual(item["duration_ms"] as? Double ?? -1, 0)
        XCTAssertNil(interval)
    }
}
#endif
