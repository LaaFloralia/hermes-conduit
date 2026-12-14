#if LAA_BUILD && os(iOS) && !targetEnvironment(macCatalyst)
import XCTest
@testable import Conduit

@MainActor
final class LAAPhoneUseTokenTests: XCTestCase {
    func testForegroundRefreshRegistersCurrentTokenAfterEarlierSuccess() async {
        var token = Data([0xab])
        var sent: [String] = []
        var clock = Date(timeIntervalSince1970: 1_700_000_000)
        let service = LAAPhoneUseService(
            currentStartToken: { token },
            sendStartToken: { value, _ in
                sent.append(value)
                return true
            },
            reconcileInterval: 3600,
            now: { clock }
        )
        await service.refreshStartToken()
        token = Data([0xcd])
        await service.refreshStartToken()
        // Immediate duplicate foreground refresh with unchanged token is suppressed.
        clock = clock.addingTimeInterval(15)
        await service.refreshStartToken()
        XCTAssertEqual(sent, ["ab", "cd"])

        // After reconcileInterval elapses, foreground refresh reconciles once.
        clock = clock.addingTimeInterval(3600)
        await service.refreshStartToken()
        XCTAssertEqual(sent, ["ab", "cd", "cd"])
    }

    func testFailedRegistrationRetriesWhenAppRunsAgain() async {
        var attempts = 0
        let service = LAAPhoneUseService(currentStartToken: { Data([0xab]) }, sendStartToken: { _, _ in
            attempts += 1
            return attempts > 1
        })
        await service.refreshStartToken()
        XCTAssertEqual(attempts, 1, "a failure must not busy-loop")
        await service.refreshStartToken()
        XCTAssertEqual(attempts, 2)
    }

    func testTemporarilyMissingSnapshotRetainsLastKnownToken() async {
        var token: Data? = Data([0xab])
        var sent: [String] = []
        var clock = Date(timeIntervalSince1970: 1_700_000_000)
        let service = LAAPhoneUseService(
            currentStartToken: { token },
            sendStartToken: { value, _ in
                sent.append(value)
                return true
            },
            reconcileInterval: 3600,
            now: { clock }
        )
        await service.refreshStartToken()
        token = nil
        // Within reconcileInterval, unchanged retained token is suppressed.
        await service.refreshStartToken()
        XCTAssertEqual(sent, ["ab"])
        // Once reconcileInterval passes, the retained last-known token is reconciled.
        clock = clock.addingTimeInterval(3600)
        await service.refreshStartToken()
        XCTAssertEqual(sent, ["ab", "ab"])
    }

    func testWakeTokenArrivalRegistersImmediatelyThenSuppressesDuplicates() async {
        let token = Data([0xab])
        var sent: [(String, String?)] = []
        let clock = Date(timeIntervalSince1970: 1_700_000_000)
        let service = LAAPhoneUseService(
            currentStartToken: { token },
            sendStartToken: { value, wake in
                sent.append((value, wake))
                return true
            },
            reconcileInterval: 3600,
            now: { clock }
        )
        await service.refreshStartToken()
        await service.refreshStartToken()
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent[0].0, "ab")
        XCTAssertNil(sent[0].1)

        service.setWakeToken(Data([0x12]))
        // Let the Task spawned by setWakeToken complete.
        for _ in 0..<20 where sent.count < 2 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent[1].0, "ab")
        XCTAssertEqual(sent[1].1, "12")

        // Subsequent foreground refresh with the confirmed pair is suppressed.
        await service.refreshStartToken()
        XCTAssertEqual(sent.count, 2)
    }

    func testNoTokenDoesNotRegister() async {
        var attempts = 0
        let service = LAAPhoneUseService(currentStartToken: { nil }, sendStartToken: { _, _ in
            attempts += 1
            return true
        })
        await service.refreshStartToken()
        XCTAssertEqual(attempts, 0)
    }

    func testTokenRotationWaitsForOlderWriteThenRegistersNewestToken() async {
        var token = Data([0xab])
        var sent: [(String, String?)] = []
        var resumeFirst: CheckedContinuation<Void, Never>?
        let entered = expectation(description: "first registration started")
        let service = LAAPhoneUseService(currentStartToken: { token }, sendStartToken: { value, wake in
            sent.append((value, wake))
            if sent.count == 1 {
                await withCheckedContinuation { continuation in
                    resumeFirst = continuation
                    entered.fulfill()
                }
            }
            return true
        })
        let first = Task { await service.refreshStartToken() }
        await fulfillment(of: [entered], timeout: 2)
        token = Data([0xcd])
        await service.refreshStartToken()
        XCTAssertEqual(sent.map(\.0), ["ab"], "registration writes must not overlap")
        resumeFirst?.resume()
        await first.value
        XCTAssertEqual(sent.map(\.0), ["ab", "cd"])
    }
}
#endif
