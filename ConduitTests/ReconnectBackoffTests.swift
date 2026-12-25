//
//  ReconnectBackoffTests.swift
//  Conduit
//
//  A dropped chat socket reconnects on an exponential backoff with full
//  jitter off screen (capped at 60 s) and a fast upper-half curve on screen
//  (0.3 s to 4 s), and waits for a usable network path instead of retrying
//  into nothing; a path change reconnects at once. An extension
//  of CarPlayTransportRecoveryTests: the hosted planner's lanes are full,
//  so a new class would need another lane.
//

import Combine
import XCTest
@testable import Conduit

private final class BackoffRecorder {
    var delays: [TimeInterval] = []
    var operations: [@MainActor () async -> Void] = []
    var cancelled = 0
    var executed = 0
}

extension CarPlayTransportRecoveryTests {
    private func makeBackoffAppState(
        _ recorder: BackoffRecorder,
        conditions: @escaping @MainActor () -> DeviceConditions = { DeviceConditions() },
        jitter: Double = 1,
        updates: AnyPublisher<DeviceConditions, Never> = Empty().eraseToAnyPublisher()
    ) -> AppState {
        let defaults = makeScratchDefaults("ReconnectBackoffTests")
        let appState = AppState(
            defaults: defaults,
            loadSavedConnection: false,
            reconnectScheduler: { delay, operation in
                recorder.delays.append(delay)
                recorder.operations.append(operation)
                return { recorder.cancelled += 1 }
            },
            reconnectExecutor: { _ in recorder.executed += 1 },
            deviceConditionsUpdates: updates
        )
        appState.connection = HermesConnection(baseUrl: "https://example.com", ticket: "test-ticket")
        appState.isConnected = false
        appState.isConnecting = false
        appState.reconnectJitter = { jitter }
        appState.deviceConditions = conditions
        return appState
    }

    func testOnScreenTheBackoffStopsAtFourSecondsInTheUpperHalf() {
        XCTAssertEqual(PollCadence.reconnectDelay(attempt: 0, random: 1, onScreen: true), 0.3)
        XCTAssertEqual(PollCadence.reconnectDelay(attempt: 3, random: 1, onScreen: true), 2.4)
        XCTAssertEqual(PollCadence.reconnectDelay(attempt: 9, random: 1, onScreen: true), 4)
        XCTAssertEqual(PollCadence.reconnectDelay(attempt: 9, random: 0, onScreen: true), 2)
        XCTAssertEqual(PollCadence.reconnectDelay(attempt: 0, random: 0, onScreen: true), 0.15)
    }

    func testTheReadinessProbeCountsAnyAnswerButAProxysDownPage() {
        XCTAssertTrue(GatewayReadinessProbe.answered(status: 200))
        XCTAssertTrue(GatewayReadinessProbe.answered(status: 302), "A sign-in redirect is a gateway that answers")
        XCTAssertTrue(GatewayReadinessProbe.answered(status: 405), "HEAD refused is still an answer")
        XCTAssertTrue(GatewayReadinessProbe.answered(status: 401))
        XCTAssertFalse(GatewayReadinessProbe.answered(status: 502))
        XCTAssertFalse(GatewayReadinessProbe.answered(status: 503))
        XCTAssertFalse(GatewayReadinessProbe.answered(status: 504))
        for status in [520, 521, 522, 523, 524, 530] {
            XCTAssertFalse(GatewayReadinessProbe.answered(status: status), "Cloudflare's origin-down \(status)")
        }
    }

    func testOnScreenAGatewayThatDoesntAnswerCostsOnlyAProbe() async {
        let recorder = BackoffRecorder()
        let appState = makeBackoffAppState(recorder)
        var probes = 0
        var answers = false
        appState.gatewayReadinessProbe = { _ in probes += 1; return answers }
        appState.scheduleReconnect()
        for _ in 0..<5 { await recorder.operations.last?() }
        XCTAssertEqual(probes, 5)
        XCTAssertEqual(recorder.executed, 0, "No full reconnect while the gateway doesn't answer")
        XCTAssertEqual(recorder.delays, [0.3, 0.6, 1.2, 2.4, 4, 4], "Each unanswered probe is a step")

        answers = true
        await recorder.operations.last?()
        XCTAssertEqual(probes, 6)
        XCTAssertEqual(recorder.executed, 1, "The gateway back: the full reconnect runs at that step")
    }

    func testOffScreenTheBackoffStillGoesToAMinuteWithoutProbes() async {
        let recorder = BackoffRecorder()
        let appState = makeBackoffAppState(recorder)
        var probes = 0
        appState.gatewayReadinessProbe = { _ in probes += 1; return false }
        appState.handleScenePhase(.background)
        appState.isNativeHermesCallActive = true
        for _ in 0..<8 {
            appState.scheduleReconnect()
            await recorder.operations.last?()
        }
        XCTAssertEqual(recorder.delays, [1, 2, 4, 8, 16, 32, 60, 60])
        XCTAssertEqual(probes, 0)
        XCTAssertEqual(recorder.executed, 8)
    }

    func testReconnectBackoffDoublesToAMinuteWithFullJitter() {
        XCTAssertEqual(PollCadence.reconnectDelay(attempt: 0, random: 1), 1)
        XCTAssertEqual(PollCadence.reconnectDelay(attempt: 3, random: 1), 8)
        XCTAssertEqual(PollCadence.reconnectDelay(attempt: 6, random: 1), 60)
        XCTAssertEqual(PollCadence.reconnectDelay(attempt: 40, random: 1), 60, "Capped, and no overflow")
        XCTAssertEqual(PollCadence.reconnectDelay(attempt: 6, random: 0.5), 30)
        XCTAssertEqual(PollCadence.reconnectDelay(attempt: 6, random: 0), 0.5, "Never a tight loop")
        XCTAssertEqual(PollCadence.reconnectDelay(attempt: -1, random: 1), 1)
    }

    func testOnScreenRepeatedFailuresBackOffToFourSeconds() async {
        let recorder = BackoffRecorder()
        let appState = makeBackoffAppState(recorder)
        for _ in 0..<8 {
            appState.scheduleReconnect()
            await recorder.operations.last?()
        }
        XCTAssertEqual(recorder.delays, [0.3, 0.6, 1.2, 2.4, 4, 4, 4, 4])
        XCTAssertEqual(recorder.executed, 8, "No probe in tests that bring their own executor")
    }

    func testWithoutANetworkTheReconnectWaitsForTheNetworkToComeBack() async {
        let recorder = BackoffRecorder()
        var conditions = DeviceConditions(pathSatisfied: false)
        let appState = makeBackoffAppState(recorder, conditions: { conditions })
        appState.scheduleReconnect()
        XCTAssertEqual(recorder.delays, [60], "Only a fallback timer while offline")

        // A path that isn't usable yet changes nothing.
        appState.networkPathChanged(satisfied: false)
        XCTAssertEqual(recorder.delays, [60])

        conditions.pathSatisfied = true
        appState.networkPathChanged(satisfied: true)
        XCTAssertEqual(recorder.cancelled, 1, "The fallback timer goes")
        XCTAssertEqual(recorder.delays.last ?? 0, 0.1, accuracy: 0.001, "The network back reconnects at once")
        await recorder.operations.last?()
        XCTAssertEqual(recorder.executed, 1)
    }

    /// A socket that drops mid-reply reconnects at once, but only with a
    /// network to reconnect over: offline it waits for the path like any
    /// other drop.
    func testADropMidReplyWaitsForTheNetworkLikeAnyOther() {
        for (pathSatisfied, expected) in [(false, 60.0), (true, 0.1)] {
            let recorder = BackoffRecorder()
            let appState = makeBackoffAppState(recorder, conditions: { DeviceConditions(pathSatisfied: pathSatisfied) })
            appState.activeSessionId = "chat"
            appState.handleStreamEvent(.sessionBusy(sessionId: "chat", busy: true))
            XCTAssertEqual(appState.turnState, .running)
            appState.handleDisconnectForTesting()
            XCTAssertEqual(recorder.delays.count, 1, "path satisfied: \(pathSatisfied)")
            XCTAssertEqual(recorder.delays.first ?? 0, expected, accuracy: 0.001, "path satisfied: \(pathSatisfied)")
        }
    }

    func testAPathChangeSkipsTheRestOfALongBackoff() async {
        let recorder = BackoffRecorder()
        let appState = makeBackoffAppState(recorder)
        for _ in 0..<5 {
            appState.scheduleReconnect()
            await recorder.operations.last?()
        }
        appState.scheduleReconnect()
        XCTAssertEqual(recorder.delays.last, 4)

        appState.networkPathChanged(satisfied: true)
        XCTAssertEqual(recorder.delays.last ?? 0, 0.1, accuracy: 0.001)
        await recorder.operations.last?()
        appState.scheduleReconnect()
        XCTAssertEqual(recorder.delays.last, 0.3, "The backoff starts over after a path change")
    }

    func testAPathChangeWhileConnectedLeavesReconnectAlone() {
        let recorder = BackoffRecorder()
        let appState = makeBackoffAppState(recorder)
        appState.isConnected = true
        appState.networkPathChanged(satisfied: true)
        XCTAssertTrue(recorder.delays.isEmpty)
    }

    func testThePathMonitorCountsChangesAfterItsFirstReport() {
        let monitor = DeviceConditionsMonitor(processInfo: .processInfo, notificationCenter: NotificationCenter())
        monitor.notePath(constrained: false, expensive: false, satisfied: true)
        XCTAssertEqual(monitor.current.pathGeneration, 0, "The first report is the current path, not a change")
        monitor.notePath(constrained: false, expensive: true, satisfied: true)
        XCTAssertEqual(monitor.current.pathGeneration, 1)
        XCTAssertTrue(monitor.current.expensivePath)
        monitor.notePath(constrained: true, expensive: true, satisfied: false)
        XCTAssertEqual(monitor.current.pathGeneration, 2)
        XCTAssertFalse(monitor.current.pathSatisfied)
        XCTAssertEqual(monitor.current.pollStretch, 2)
    }

    func testThePathMonitorDrivesReconnectAndTheNetworkState() async {
        let recorder = BackoffRecorder()
        let updates = PassthroughSubject<DeviceConditions, Never>()
        var conditions = DeviceConditions()
        let appState = makeBackoffAppState(recorder, conditions: { conditions }, updates: updates.eraseToAnyPublisher())
        appState.scheduleReconnect()
        XCTAssertTrue(appState.networkPathUsable)

        // The network goes: the status says so at once, and nothing retries
        // but the fallback timer.
        conditions = DeviceConditions(pathSatisfied: false, pathGeneration: 1)
        updates.send(conditions)
        XCTAssertFalse(appState.networkPathUsable, "The status words read offline, not reconnecting")
        await recorder.operations.last?()
        appState.scheduleReconnect()
        XCTAssertEqual(recorder.delays.last, 60)

        // It comes back: an immediate reconnect.
        conditions = DeviceConditions(pathSatisfied: true, pathGeneration: 2)
        updates.send(conditions)
        XCTAssertTrue(appState.networkPathUsable)
        XCTAssertEqual(recorder.delays.last ?? 0, 0.1, accuracy: 0.001)
    }

    func testAnUnchangedPathReportDoesNothing() {
        let recorder = BackoffRecorder()
        let updates = PassthroughSubject<DeviceConditions, Never>()
        let appState = makeBackoffAppState(recorder, updates: updates.eraseToAnyPublisher())
        appState.scheduleReconnect()
        // The same generation (a Low Power change, a replay) is no path change.
        updates.send(DeviceConditions(lowPowerMode: true))
        XCTAssertEqual(recorder.delays, [0.3])
        XCTAssertEqual(recorder.cancelled, 0)
    }

    func testAChurnyNetworkRestartsTheBackoffAtMostEveryThirtySeconds() async {
        let recorder = BackoffRecorder()
        let appState = makeBackoffAppState(recorder)
        let start = Date(timeIntervalSince1970: 1_000_000)
        for _ in 0..<4 {
            appState.scheduleReconnect()
            await recorder.operations.last?()
        }
        appState.scheduleReconnect()
        appState.networkPathChanged(satisfied: true, now: start)
        XCTAssertEqual(recorder.delays.last ?? 0, 0.1, accuracy: 0.001)
        await recorder.operations.last?()
        for _ in 0..<3 {
            appState.scheduleReconnect()
            await recorder.operations.last?()
        }
        appState.scheduleReconnect()
        let armed = recorder.delays.count
        appState.networkPathChanged(satisfied: true, now: start.addingTimeInterval(10))
        XCTAssertEqual(recorder.delays.count, armed, "A handover 10 s later leaves the backoff alone")
        appState.networkPathChanged(satisfied: true, cameBack: true, now: start.addingTimeInterval(12))
        XCTAssertEqual(recorder.delays.last ?? 0, 0.1, accuracy: 0.001, "The network coming back always reconnects")
    }

    func testAPathChangeDuringAConnectLeavesItAlone() {
        let recorder = BackoffRecorder()
        let appState = makeBackoffAppState(recorder)
        appState.scheduleReconnect()
        appState.isConnecting = true
        appState.networkPathChanged(satisfied: true)
        XCTAssertEqual(recorder.delays, [0.3])
        XCTAssertEqual(recorder.cancelled, 0)
    }

    // MARK: - Repair waits for the retries (LAA, 2026-12-09)

    /// Reconnects that really run (no executor stub), whose ticket mint
    /// fails with `failure` every time.
    private func makeFailingReconnectAppState(_ recorder: BackoffRecorder, failure: Error) -> AppState {
        var operations = ChatResumeLifecycleOperations()
        operations.mintTicket = { _ in throw failure }
        let appState = AppState(
            defaults: makeScratchDefaults("ReconnectBackoffTests-settling"),
            loadSavedConnection: false,
            reconnectScheduler: { delay, operation in
                recorder.delays.append(delay)
                recorder.operations.append(operation)
                return { recorder.cancelled += 1 }
            },
            chatResumeLifecycleOperations: operations,
            deviceConditionsUpdates: Empty().eraseToAnyPublisher()
        )
        appState.connection = HermesConnection(baseUrl: "https://example.com", ticket: "test-ticket")
        appState.isConnected = false
        appState.isConnecting = false
        appState.showLogin = false
        appState.activeSessionId = "settling-chat"
        appState.reconnectJitter = { 1 }
        appState.deviceConditions = { DeviceConditions() }
        return appState
    }

    func testRepairWaitsWhileTheRetriesWorkThroughAFailureThatClearsOnItsOwn() async {
        let recorder = BackoffRecorder()
        let appState = makeFailingReconnectAppState(recorder, failure: URLError(.timedOut))
        var now = ContinuousClock.now
        appState.recoveryNow = { now }

        await appState.reconnectForRetry(purpose: .preserveCurrent)
        XCTAssertEqual(appState.lastConnectionFailure, .timedOut)
        XCTAssertNotNil(appState.errorMessage, "The failure is still recorded")
        XCTAssertTrue(appState.automaticReconnectArmed)
        XCTAssertTrue(appState.connectionFailureIsSettling)
        XCTAssertTrue(appState.isRecoveringConnection, "The status says Reconnecting…")
        XCTAssertFalse(appState.showsConnectionRepair, "No Repair while a retry is on its way")
        XCTAssertNil(appState.shownErrorMessage, "Nor the red line")

        // Two retries fail the same way: still settling.
        for _ in 0..<2 { await recorder.operations.last?() }
        XCTAssertEqual(recorder.operations.count, 3)
        XCTAssertTrue(appState.connectionFailureIsSettling)
        XCTAssertFalse(appState.showsConnectionRepair)

        // Past the 150 s grace on screen: the retries have given up.
        now = now.advanced(by: .seconds(151))
        await recorder.operations.last?()
        XCTAssertFalse(appState.connectionFailureIsSettling)
        XCTAssertFalse(appState.isRecoveringConnection)
        XCTAssertTrue(appState.showsConnectionRepair)
        XCTAssertEqual(appState.shownErrorMessage, appState.errorMessage)
        XCTAssertNotNil(appState.shownErrorMessage)
    }

    func testRepairShowsAtOnceForAFailureOnlyTheUserCanFix() async {
        let recorder = BackoffRecorder()
        let appState = makeFailingReconnectAppState(recorder, failure: URLError(.serverCertificateUntrusted))

        await appState.reconnectForRetry(purpose: .preserveCurrent)
        XCTAssertEqual(appState.lastConnectionFailure.map(\.clearsOnItsOwn), false)
        XCTAssertTrue(appState.automaticReconnectArmed, "The retries still run")
        XCTAssertFalse(appState.connectionFailureIsSettling)
        XCTAssertTrue(appState.showsConnectionRepair)
        XCTAssertEqual(appState.shownErrorMessage, appState.errorMessage)
    }

    func testRepairShowsOnceAutomaticRecoveryStops() async {
        let recorder = BackoffRecorder()
        let appState = makeFailingReconnectAppState(recorder, failure: URLError(.networkConnectionLost))

        await appState.reconnectForRetry(purpose: .preserveCurrent)
        XCTAssertFalse(appState.showsConnectionRepair)

        // Repair taken over (or dismissed): no retry is on its way any more,
        // so Repair stays reachable instead of hiding behind "Reconnecting…".
        XCTAssertNotNil(appState.beginConnectionRepair())
        XCTAssertEqual(recorder.cancelled, 1)
        XCTAssertFalse(appState.automaticReconnectArmed)
        XCTAssertFalse(appState.connectionFailureIsSettling)
        XCTAssertTrue(appState.showsConnectionRepair)

        // Without a network the retries can't run either.
        let offline = makeFailingReconnectAppState(BackoffRecorder(), failure: URLError(.networkConnectionLost))
        await offline.reconnectForRetry(purpose: .preserveCurrent)
        offline.deviceConditionsChanged(DeviceConditions(pathSatisfied: false))
        XCTAssertFalse(offline.connectionFailureIsSettling)
        XCTAssertTrue(offline.showsConnectionRepair)
    }

    func testSettlingHoldsBackOnlyTheRetriedFailuresWords() async {
        let recorder = BackoffRecorder()
        let appState = makeFailingReconnectAppState(recorder, failure: URLError(.timedOut))
        await appState.reconnectForRetry(purpose: .preserveCurrent)
        XCTAssertNil(appState.shownErrorMessage)

        let other = "Reconnect to Hermes to start voice."
        appState.errorMessage = other
        XCTAssertTrue(appState.connectionFailureIsSettling)
        XCTAssertEqual(appState.shownErrorMessage, other, "Another error is never held back")
    }

    // MARK: - An attempt that stops early hands the connection back (LAA, 2026-12-23)

    /// Reconnects that really run, with the ticket and the socket given.
    private func makeReconnectingAppState(
        _ recorder: BackoffRecorder,
        mintTicket: @escaping @MainActor () async throws -> String,
        connectClient: @escaping @MainActor () async throws -> Void = {}
    ) -> AppState {
        var operations = ChatResumeLifecycleOperations()
        operations.mintTicket = { _ in try await mintTicket() }
        operations.connectClient = { _ in try await connectClient() }
        let appState = AppState(
            defaults: makeScratchDefaults("ReconnectBackoffTests-abandoned"),
            loadSavedConnection: false,
            reconnectScheduler: { delay, operation in
                recorder.delays.append(delay)
                recorder.operations.append(operation)
                return { recorder.cancelled += 1 }
            },
            chatResumeLifecycleOperations: operations,
            deviceConditionsUpdates: Empty().eraseToAnyPublisher()
        )
        appState.connection = HermesConnection(baseUrl: "https://example.com", ticket: "test-ticket")
        appState.isConnected = false
        appState.isConnecting = false
        appState.showLogin = false
        appState.activeSessionId = "abandoned-chat"
        appState.reconnectJitter = { 1 }
        appState.deviceConditions = { DeviceConditions() }
        appState.gatewayReadinessProbe = nil
        return appState
    }

    func testACancelledTicketOrSocketRetriesOnTheBackoff() async {
        for cancellation: Error in [CancellationError(), URLError(.cancelled)] {
            for cancelsSocket in [false, true] {
                let recorder = BackoffRecorder()
                let appState = makeReconnectingAppState(
                    recorder,
                    mintTicket: {
                        if !cancelsSocket { throw cancellation }
                        return "fresh-ticket"
                    },
                    connectClient: { throw cancellation }
                )

                await appState.reconnectForRetry(purpose: .preserveCurrent)

                XCTAssertFalse(appState.isConnecting, "Nothing is connecting any more")
                XCTAssertEqual(appState.turnState, .reconnecting)
                XCTAssertTrue(appState.automaticReconnectArmed, "A retry is on its way")
                XCTAssertEqual(recorder.delays, [0.3])
                XCTAssertNil(appState.errorMessage, "A cancellation is no failure to show")
                XCTAssertNil(appState.lastConnectionFailure)

                // Cancelled again and again: one retry at a time, backed off.
                await recorder.operations.last?()
                await recorder.operations.last?()
                XCTAssertEqual(recorder.delays, [0.3, 0.6, 1.2])
                XCTAssertFalse(appState.isConnecting)
            }
        }
    }

    /// `Task.isCancelled` is what the scene's own reconnect sees when it is
    /// ended: the ticket may even arrive, and nothing goes on with it.
    func testACancelledReconnectTaskStillLeavesARetry() async {
        for purpose: ChatResumeSyncPurpose in [.preserveCurrent, .automaticReturn] {
            let recorder = BackoffRecorder()
            let gate = ControlledSuspension()
            var connects = 0
            let appState = makeReconnectingAppState(
                recorder,
                mintTicket: { await gate.suspend(); return "late-ticket" },
                connectClient: { connects += 1 }
            )

            let reconnect = Task { @MainActor in await appState.reconnectForRetry(purpose: purpose) }
            await gate.waitUntilSuspended()
            XCTAssertTrue(appState.isConnecting)
            reconnect.cancel()
            gate.resume()
            await reconnect.value

            XCTAssertEqual(connects, 0)
            XCTAssertFalse(appState.isConnecting)
            XCTAssertEqual(appState.turnState, .reconnecting)
            XCTAssertEqual(recorder.delays, [0.3])
        }
    }

    func testASupersededReconnectLeavesTheNewerOneAlone() async {
        let recorder = BackoffRecorder()
        let first = ControlledSuspension()
        let second = ControlledSuspension()
        var mints = 0
        let appState = makeReconnectingAppState(recorder, mintTicket: {
            mints += 1
            await (mints == 1 ? first : second).suspend()
            throw CancellationError()
        })

        let older = Task { @MainActor in await appState.reconnectForRetry(purpose: .preserveCurrent) }
        await first.waitUntilSuspended()
        let newer = Task { @MainActor in await appState.reconnectForRetry(purpose: .preserveCurrent) }
        await second.waitUntilSuspended()

        first.resume()
        await older.value
        XCTAssertTrue(appState.isConnecting, "The newer attempt still connects")
        XCTAssertTrue(recorder.delays.isEmpty, "and the older one arms nothing beside it")

        second.resume()
        await newer.value
        XCTAssertFalse(appState.isConnecting)
        XCTAssertEqual(recorder.delays, [0.3])
    }

    /// Control Center over the app and away again while the ticket is asked
    /// for: the reconnect the trip ended left "Reconnecting…" for good.
    func testAQuickTripAwayDuringTheTicketReconnectsOnReturn() async {
        let recorder = BackoffRecorder()
        let first = ControlledSuspension()
        let second = ControlledSuspension()
        var mints = 0
        let appState = makeReconnectingAppState(recorder, mintTicket: {
            mints += 1
            await (mints == 1 ? first : second).suspend()
            throw CancellationError()
        })

        let interrupted = appState.handleScenePhase(.active)
        await first.waitUntilSuspended()
        appState.handleScenePhase(.inactive)
        first.resume()
        await interrupted?.value
        XCTAssertFalse(appState.isConnecting)
        XCTAssertTrue(recorder.delays.isEmpty, "Off screen nothing is armed; coming back reconnects")

        let returned = appState.handleScenePhase(.active)
        await second.waitUntilSuspended()
        XCTAssertTrue(appState.isConnecting)
        second.resume()
        await returned?.value
        XCTAssertFalse(appState.isConnecting)
        XCTAssertEqual(recorder.delays, [0.3])
    }

    #if LAA_BUILD
    /// The same trip while the socket opens: coming back leaves the opening
    /// socket to its own attempt, which the trip had already ended.
    func testAQuickTripAwayWhileTheSocketOpensStillReconnects() async {
        let recorder = BackoffRecorder()
        let gate = ControlledSuspension()
        let appState = makeReconnectingAppState(
            recorder,
            mintTicket: { "fresh-ticket" },
            connectClient: { await gate.suspend() }
        )

        let interrupted = appState.handleScenePhase(.active)
        await gate.waitUntilSuspended()
        appState.handleScenePhase(.inactive)
        XCTAssertNil(appState.handleScenePhase(.active), "No second attempt over an opening socket")
        gate.resume()
        await interrupted?.value

        XCTAssertFalse(appState.isConnecting)
        XCTAssertEqual(appState.turnState, .reconnecting)
        XCTAssertEqual(recorder.delays, [0.3])
    }
    #endif

    func testRepairKeepsTheReconnectItTookOverFromRetrying() async {
        for purpose: ChatResumeSyncPurpose in [.preserveCurrent, .automaticReturn] {
            let recorder = BackoffRecorder()
            let gate = ControlledSuspension()
            let appState = makeReconnectingAppState(recorder, mintTicket: {
                await gate.suspend()
                throw CancellationError()
            })
            let reconnect = Task { @MainActor in await appState.reconnectForRetry(purpose: purpose) }
            await gate.waitUntilSuspended()
            XCTAssertNotNil(appState.beginConnectionRepair())
            gate.resume()
            await reconnect.value

            XCTAssertFalse(appState.isConnecting)
            XCTAssertTrue(recorder.delays.isEmpty, "Repair owns the connection now")
        }
    }

    /// Opening another employee cancels the waiting reconnect; a switch that
    /// then gets no ticket changes nothing, so the reconnect goes on.
    func testAProfileSwitchThatChangesNothingHandsTheReconnectBack() async {
        let recorder = BackoffRecorder()
        let appState = makeReconnectingAppState(recorder, mintTicket: { throw CancellationError() })
        await appState.reconnectForRetry(purpose: .preserveCurrent)
        XCTAssertEqual(recorder.delays, [0.3])

        await appState.switchProfile(to: "work")

        XCTAssertNotEqual(appState.activeProfile, "work")
        XCTAssertFalse(appState.isProfileSwitching)
        XCTAssertEqual(appState.turnState, .reconnecting)
        XCTAssertEqual(recorder.cancelled, 1, "The switch cancelled the armed retry")
        XCTAssertEqual(recorder.delays, [0.3, 0.3], "and armed it again at the same step")
        XCTAssertTrue(appState.automaticReconnectArmed)
    }

    /// The reconnect stops while the switch waits for its own ticket, which
    /// then doesn't come either: one retry, armed by the switch.
    func testAReconnectCancelledDuringAProfileSwitchIsStillRetried() async {
        let recorder = BackoffRecorder()
        let reconnectGate = ControlledSuspension()
        let switchGate = ControlledSuspension()
        var mints = 0
        let appState = makeReconnectingAppState(recorder, mintTicket: {
            mints += 1
            await (mints == 1 ? reconnectGate : switchGate).suspend()
            throw CancellationError()
        })
        let reconnect = Task { @MainActor in await appState.reconnectForRetry(purpose: .preserveCurrent) }
        await reconnectGate.waitUntilSuspended()
        let switching = Task { @MainActor in await appState.switchProfile(to: "work") }
        await switchGate.waitUntilSuspended()

        reconnectGate.resume()
        await reconnect.value
        XCTAssertFalse(appState.isConnecting)
        XCTAssertTrue(recorder.delays.isEmpty, "Nothing reconnects under a running switch")

        switchGate.resume()
        await switching.value
        XCTAssertEqual(appState.turnState, .reconnecting)
        XCTAssertEqual(recorder.delays, [0.3])
    }

    // MARK: - Quiet-typing keepalive tolerance and orphaned sync settlement (wp3)

    /// A silent socket is only declared dead once it has been quiet for twice
    /// the ping timeout and twice the foreground keepalive interval: a busy
    /// main thread (typing, a long render) must not kill a healthy socket.
    func testTheKeepaliveDeathThresholdToleratesMainThreadJitter() {
        XCTAssertEqual(PollCadence.keepaliveDeadThreshold, 30)
        XCTAssertGreaterThanOrEqual(PollCadence.keepaliveDeadThreshold, HermesClient.keepalivePingTimeout * 2)
        XCTAssertGreaterThanOrEqual(PollCadence.keepaliveDeadThreshold, PollCadence.keepaliveForeground * 2)
        XCTAssertLessThan(PollCadence.keepaliveDeadThreshold, 60, "Still under the proxy's 60 s idle limit")
    }

    /// A `.synchronizing` state no lease owns is settled to `.idle` (stale,
    /// never guessed `.running`) instead of latching the composer.
    func testAnOrphanedSynchronizingStateSettlesWhenNoLeaseOwnsIt() {
        let recorder = BackoffRecorder()
        let appState = makeBackoffAppState(recorder)
        appState.isConnected = true
        appState.setTurnStateForTesting(.synchronizing)
        appState.rearmUnownedTransportRecoveryIfWedged()
        XCTAssertEqual(appState.turnState, .idle)
        XCTAssertTrue(appState.turnStateIsStale, "A settled orphan is stale, never guessed running")
    }

    /// While a lease still owns the sync, the same call leaves it alone.
    func testASynchronizingStateWithAnActiveLeaseIsLeftAlone() {
        let recorder = BackoffRecorder()
        let appState = makeBackoffAppState(recorder)
        appState.isConnected = true
        let lease = appState.beginSynchronizingLease(reason: "test")
        appState.rearmUnownedTransportRecoveryIfWedged()
        XCTAssertEqual(appState.turnState, .synchronizing)
        appState.endSynchronizingLease(lease)
        XCTAssertEqual(appState.turnState, .idle)
    }

    func testOnlyFailuresAnAutomaticRetryGetsPastSettle() {
        let clears: [ConnectionFailure] = [
            .hostNotFound, .unreachable, .connectionRefused, .timedOut, .offline,
            .sessionTicketFailure, .dashboardUnavailable, .unexpectedServerResponse, .unknown
        ]
        let needsTheUser: [ConnectionFailure] = [
            .invalidAddress, .insecureTransport, .tlsUntrusted, .tlsBadDate, .tlsFailure,
            .tlsHostnameMismatch, .tlsNotStandardsCompliant, .authenticationRejected, .rateLimited,
            .loginRequired, .cloudflareTokenRejected, .signInPageFailed
        ]
        for failure in clears { XCTAssertTrue(failure.clearsOnItsOwn, "\(failure)") }
        for failure in needsTheUser { XCTAssertFalse(failure.clearsOnItsOwn, "\(failure)") }
        // The socket's own open timeout is unclassified (.unknown): it settles.
        XCTAssertEqual(ConnectionFailureClassifier.classify(HermesError.timeout("WebSocket connection")), .unknown)
    }

    // MARK: - Time-based recovery grace (D1)

    #if LAA_BUILD
    func testARestartInsideTheGraceNeverOffersARetry() async {
        let recorder = BackoffRecorder()
        let appState = makeBackoffAppState(recorder)
        let start = ContinuousClock.now
        var elapsed: Duration = .zero
        var answers = false
        appState.recoveryNow = { start + elapsed }
        appState.gatewayReadinessProbe = { _ in answers }
        appState.handleDisconnectForTesting()
        while elapsed < .seconds(90) {
            let armed = recorder.operations.count
            await recorder.operations.last?()
            XCTAssertEqual(recorder.operations.count, armed + 1, "each unanswered probe arms the next")
            XCTAssertTrue(appState.automaticReconnectArmed)
            XCTAssertTrue(appState.isRecoveringConnection)
            XCTAssertFalse(appState.laaOffersManualReconnect, "at \(elapsed)")
            elapsed += .seconds(recorder.delays.last ?? 1)
        }
        answers = true
        await recorder.operations.last?()
        XCTAssertEqual(recorder.executed, 1, "reconnects with no tap")
    }

    func testPastTheGraceARetryShowsSteadilyWhileTheRetriesGoOn() async {
        let recorder = BackoffRecorder()
        let appState = makeBackoffAppState(recorder)
        let start = ContinuousClock.now
        var elapsed: Duration = .zero
        appState.recoveryNow = { start + elapsed }
        appState.gatewayReadinessProbe = { _ in false }
        appState.handleDisconnectForTesting()
        await recorder.operations.last?()          // starts the clock
        elapsed = .seconds(149)
        XCTAssertFalse(appState.laaOffersManualReconnect)
        elapsed = .seconds(150)
        XCTAssertTrue(appState.laaOffersManualReconnect)
        XCTAssertTrue(appState.automaticReconnectArmed)
        appState.isConnecting = true
        XCTAssertTrue(appState.laaOffersManualReconnect, "no blinking during an attempt")
        appState.isConnecting = false
        await appState.reconnect()                 // a tap starts the grace over
        XCTAssertFalse(appState.laaOffersManualReconnect)
    }

    func testTimeAwayDoesNotCountTowardTheGrace() async {
        let recorder = BackoffRecorder()
        let appState = makeFailingReconnectAppState(recorder, failure: URLError(.timedOut))
        let start = ContinuousClock.now
        var elapsed: Duration = .zero
        appState.recoveryNow = { start + elapsed }
        appState.gatewayReadinessProbe = { _ in true }
        await appState.reconnectForRetry(purpose: .preserveCurrent)
        for _ in 0..<4 { await recorder.operations.last?() }
        _ = appState.handleScenePhase(.background)
        elapsed = .seconds(600)
        await appState.handleScenePhase(.active)?.value
        XCTAssertFalse(appState.laaOffersManualReconnect)
        XCTAssertEqual(recorder.delays.last, 0.3, "the backoff starts over")
    }
    #endif

    /// B7: connected, but the chat's sync failed: the probe's answer still
    /// runs the reconnect.
    func testAFailedSyncOnALiveSocketStillRetries() async {
        let recorder = BackoffRecorder()
        let appState = makeBackoffAppState(recorder)
        appState.gatewayReadinessProbe = { _ in true }
        appState.handleDisconnectForTesting()      // .reconnecting, one retry armed
        appState.isConnected = true
        await recorder.operations.last?()
        XCTAssertEqual(recorder.executed, 1)
    }

    /// B8: a path change while the readiness probe is out retires the probe
    /// and restarts the cycle at once with the purpose it was carrying.
    func testAPathChangeDuringASuspendedProbeRestartsAtOnceAndDropsTheStaleProbe() async {
        let recorder = BackoffRecorder()
        let appState = makeBackoffAppState(recorder)
        let probeGate = ControlledSuspension()
        var probes = 0
        appState.gatewayReadinessProbe = { _ in
            probes += 1
            await probeGate.suspend()
            return true
        }
        appState.scheduleReconnect()
        let stale = Task { @MainActor in await recorder.operations.last?() }
        await probeGate.waitUntilSuspended()
        XCTAssertEqual(probes, 1)

        appState.networkPathChanged(satisfied: true)
        XCTAssertEqual(recorder.delays.last ?? 0, 0.1, accuracy: 0.001, "The path change reconnects at once")
        XCTAssertEqual(recorder.operations.count, 2)

        probeGate.resume()
        await stale.value
        XCTAssertEqual(recorder.executed, 0, "The stale probe's answer is dropped")

        await recorder.operations.last?()
        XCTAssertEqual(recorder.executed, 1, "The immediate cycle runs without another probe")
        XCTAssertEqual(probes, 1)
    }
}
