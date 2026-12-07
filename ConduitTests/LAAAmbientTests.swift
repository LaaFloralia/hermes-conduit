#if LAA_BUILD
import UIKit
import UserNotifications
import XCTest
@testable import Conduit

/// HO-08 / HO-15 / HO-06 / HO-26: which employee a notification carries,
/// the call card's state and coding, the Watch's Monet plan, and the Mac's
/// staff panel. Pure logic; the drawn cards are in LAAAmbientSnapshotTests.
@MainActor
final class LAAAmbientTests: XCTestCase {
    private func sessionID(_ link: String, _ meta: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys])
        let encoded = data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return "laa-bridge:\(link)#\(encoded)"
    }

    // MARK: Notification mascot (kind → staff → asset)

    func testBridgeKindsSpeakForMonetOrTheAskingEmployee() {
        XCTAssertEqual(LAANotificationStaffArt.staff(kind: "monet.report", profile: "laa-monet", staffHint: nil), .monet)
        XCTAssertEqual(LAANotificationStaffArt.staff(kind: "decision.new", profile: "laa-monet", staffHint: "laa-cfo"), .cfo)
        XCTAssertEqual(LAANotificationStaffArt.staff(kind: "decision.new", profile: "laa-monet", staffHint: nil), .monet)
        // An unknown asker falls back to Monet rather than to no image.
        XCTAssertEqual(LAANotificationStaffArt.staff(kind: "decision.new", profile: nil, staffHint: "laa-nobody"), .monet)
        // Only a decision takes a hint: Monet's report is always Monet's.
        XCTAssertEqual(LAANotificationStaffArt.staff(kind: "monet.report", profile: nil, staffHint: "laa-cto"), .monet)
        XCTAssertEqual(LAANotificationStaffArt.staff(kind: "session.question", profile: "laa-monet", staffHint: nil), .monet)
    }

    func testOtherPushesUseTheirProfile() {
        // A routine's report and a chat reply come from the job's profile.
        XCTAssertEqual(LAANotificationStaffArt.staff(kind: nil, profile: "laa-cio", staffHint: nil), .cio)
        XCTAssertEqual(LAANotificationStaffArt.staff(kind: "", profile: " LAA-CTO ", staffHint: nil), .cto)
        XCTAssertNil(LAANotificationStaffArt.staff(kind: nil, profile: "default", staffHint: nil))
        XCTAssertNil(LAANotificationStaffArt.staff(kind: nil, profile: nil, staffHint: nil))
        XCTAssertNil(LAANotificationStaffArt.staff(kind: nil, profile: "research", staffHint: nil))
    }

    func testAssetNames() {
        XCTAssertEqual(LAANotificationStaffArt.resourceName(.monet), "monet")
        XCTAssertEqual(LAANotificationStaffArt.resourceName(.monetUncensored), "monet-uncensored")
        let root = URL(fileURLWithPath: "/bundle")
        XCTAssertEqual(LAANotificationStaffArt.bundledImage(.cfo, root: root, exists: { _ in true })?.path, "/bundle/staff/cfo.png")
        XCTAssertNil(LAANotificationStaffArt.bundledImage(.cfo, root: root, exists: { _ in false }))
    }

    func testEveryStaffHasABundledStillInTheRepository() throws {
        // The build copies docs/laa/assets/staff/<id>/<id>-avatar-512.png.
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let staffRoot = repo.appendingPathComponent("docs/laa/assets/staff")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: staffRoot.path), "repository not reachable from the simulator")
        for staff in LAAStaff.allCases {
            let name = LAANotificationStaffArt.resourceName(staff)
            XCTAssertTrue(FileManager.default.fileExists(atPath: staffRoot.appendingPathComponent("\(name)/\(name)-avatar-512.png").path), name)
        }
    }

    func testAttachmentIsACopyAndAddedOnce() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("laa-ambient-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("staff"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let png = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { context in
            UIColor(red: 0.5, green: 0.4, blue: 0.8, alpha: 1).setFill(); context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let source = folder.appendingPathComponent("staff/monet.png")
        try png.write(to: source)
        let bundle = try XCTUnwrap(Bundle(url: folder))
        let attachment = try XCTUnwrap(LAANotificationStaffArt.attachment(.monet, bundle: bundle))
        XCTAssertEqual(attachment.identifier, LAANotificationStaffArt.attachmentIdentifier)
        // The bundle's file stays where it was.
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))

        let content = UNMutableNotificationContent()
        LAANotificationStaffArt.decorate(content, kind: "monet.report", profile: "laa-monet", staffHint: nil) { _ in attachment }
        XCTAssertEqual(content.attachments.map(\.identifier), ["laa-staff"])
        var asked = 0
        LAANotificationStaffArt.decorate(content, kind: "monet.report", profile: "laa-monet", staffHint: nil) { _ in asked += 1; return attachment }
        XCTAssertEqual(content.attachments.count, 1)
        XCTAssertEqual(asked, 0)
        XCTAssertNil(LAANotificationStaffArt.attachment(.cto, bundle: bundle), "no still for this employee in the bundle")
    }

    func testMetaReadsTheAskingStaffOnlyWhenWellFormed() {
        let link = "laa://work/decisions/dec_0123456789abcdef"
        let base: [String: Any] = ["v": 1, "k": "decision.new", "id": "dec_0123456789abcdef", "o": ["はい", "いいえ"]]
        XCTAssertEqual(LAANotificationMeta.parse(sessionID(link, base.merging(["st": "laa-cfo"]) { $1 }))?.staff, "laa-cfo")
        XCTAssertNil(LAANotificationMeta.parse(sessionID(link, base.merging(["st": "LAA CFO"]) { $1 }))?.staff)
        XCTAssertNil(LAANotificationMeta.parse(sessionID(link, base.merging(["st": 7]) { $1 }))?.staff)
        let plain = LAANotificationMeta.parse(sessionID(link, base))
        XCTAssertNil(plain?.staff)
        XCTAssertNotNil(plain?.quick, "the answer buttons are unaffected")
    }

    func testReportLedgerKeepsOnlyMonetReportTimes() throws {
        let suite = "laa.ambient.test.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        LAAMonetReportLedger.note(kind: "decision.new", at: Date(timeIntervalSince1970: 100), defaults: defaults)
        XCTAssertNil(LAAMonetReportLedger.lastReport(defaults: defaults))
        LAAMonetReportLedger.note(kind: "monet.report", at: Date(timeIntervalSince1970: 200), defaults: defaults)
        XCTAssertEqual(LAAMonetReportLedger.lastReport(defaults: defaults), Date(timeIntervalSince1970: 200))
        let standard = try XCTUnwrap(UserDefaults(suiteName: suite + ".std"))
        defer { standard.removePersistentDomain(forName: suite + ".std") }
        standard.set(3, forKey: LAAWatchAmbientSource.decisionCountKey)
        XCTAssertEqual(LAAWatchAmbientSource.current(defaults: standard, reports: defaults),
                       LAAWatchAmbient(waiting: 3, reportAt: Date(timeIntervalSince1970: 200)))
    }

    // MARK: Live Activity state and coding

    func testCallContentStateKeysAndOldValues() throws {
        let state = LAAStaffCallAttributes.ContentState(phase: .speaking, connectedAt: Date(timeIntervalSince1970: 1000))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["phase", "connectedAt"])
        XCTAssertEqual(object["phase"] as? String, "speaking")
        XCTAssertEqual(object["connectedAt"] as? Double, 1000)
        let unknown = try JSONDecoder().decode(LAAStaffCallAttributes.ContentState.self, from: Data(#"{"phase":"ringing"}"#.utf8))
        XCTAssertEqual(unknown.callPhase, .listening)
        XCTAssertNil(unknown.connectedDate)
        let attributes = LAAStaffCallAttributes(profile: "laa-cfo", name: "Morgan", link: nil)
        let round = try JSONDecoder().decode(LAAStaffCallAttributes.self, from: JSONEncoder().encode(attributes))
        XCTAssertEqual(round, attributes)
    }

    func testTurnContentStateKeysStayTheRelays() throws {
        // HermesTurnAttributes' doc comment: the relay's content-state keys.
        let state = HermesTurnAttributes.ContentState(phase: .tool, tool: .web, tools: 2, context: 40, endedAt: Date(timeIntervalSince1970: 5))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["phase", "tool", "tools", "context", "endedAt"])
        let relay = try JSONDecoder().decode(HermesTurnAttributes.ContentState.self, from: Data(#"{"phase":"thinking","tools":0}"#.utf8))
        XCTAssertEqual(relay.turnPhase, .thinking)
    }

    func testCallSnapshotMapsToCardPhases() {
        let context = LAAEmployeeCallContext(profile: "laa-cfo", name: "Morgan", conversationID: "s1")
        func phase(_ edit: (inout LAAEmployeeCallSnapshot) -> Void) -> LAAStaffCallPhase {
            var snapshot = LAAEmployeeCallSnapshot(context: context, phase: .connected, connectedAt: Date(timeIntervalSince1970: 10))
            edit(&snapshot)
            return LAAStaffCallActivityState.phase(of: snapshot)
        }
        XCTAssertEqual(phase { _ in }, .listening)
        XCTAssertEqual(phase { $0.speaking = true }, .speaking)
        XCTAssertEqual(phase { $0.activity = .thinking }, .thinking)
        XCTAssertEqual(phase { $0.muted = true; $0.speaking = true }, .muted, "muted outranks the employee speaking")
        XCTAssertEqual(phase { $0.phase = .connecting }, .connecting)
        XCTAssertEqual(phase { $0.phase = .reconnecting }, .connecting)
        XCTAssertEqual(phase { $0.phase = .ending }, .ended)
        XCTAssertEqual(phase { $0.phase = .failed("x") }, .ended)

        let snapshot = LAAEmployeeCallSnapshot(context: context, phase: .connected, connectedAt: Date(timeIntervalSince1970: 10), speaking: true)
        let content = LAAStaffCallActivityState.content(of: snapshot, now: Date(timeIntervalSince1970: 99))
        XCTAssertEqual(content.connectedAt, 10)
        XCTAssertNil(content.endedAt)
        let attributes = LAAStaffCallActivityState.attributes(of: context)
        XCTAssertEqual(attributes.profile, "laa-cfo")
        XCTAssertEqual(LAAWidgetStaffArt.profile(fromLink: try! XCTUnwrap(attributes.link)), "laa-cfo")
    }

    func testCallUpdatesOnlyWhenPhaseOrConnectionChanges() {
        let a = LAAStaffCallAttributes.ContentState(phase: .listening, connectedAt: Date(timeIntervalSince1970: 10))
        XCTAssertTrue(LAAStaffCallActivityState.differs(a, from: nil))
        XCTAssertFalse(LAAStaffCallActivityState.differs(a, from: a))
        XCTAssertTrue(LAAStaffCallActivityState.differs(.init(phase: .speaking, connectedAt: Date(timeIntervalSince1970: 10)), from: a))
        XCTAssertTrue(LAAStaffCallActivityState.differs(.init(phase: .listening, connectedAt: Date(timeIntervalSince1970: 11)), from: a))
        XCTAssertFalse(LAAStaffCallActivityState.differs(.init(phase: .listening, connectedAt: Date(timeIntervalSince1970: 10), endedAt: Date()), from: a))
    }

    func testCallActivityReconciliationEndsStaleAndDuplicateActivities() {
        XCTAssertEqual(
            LAAStaffCallActivityState.activitiesToEnd(activeIDs: ["a1", "a2"], trackedID: "a1", hasActiveCall: false),
            ["a1", "a2"],
            "all call activities end when no call is active"
        )
        XCTAssertEqual(
            LAAStaffCallActivityState.activitiesToEnd(activeIDs: ["a1", "a2"], trackedID: "a1", hasActiveCall: true),
            ["a2"],
            "only stray duplicates end while a tracked call is active"
        )
        XCTAssertEqual(
            LAAStaffCallActivityState.activitiesToEnd(activeIDs: ["a1"], trackedID: nil, hasActiveCall: true),
            ["a1"],
            "untracked leftover cards end even when another call state is active"
        )
        XCTAssertEqual(
            LAAStaffCallActivityState.activitiesToEnd(activeIDs: ["a1"], trackedID: "a1", hasActiveCall: true, enabled: false),
            ["a1"],
            "disabling Live Activities ends the active call card too"
        )
    }

    func testWidgetStillForProfilesAndTurnLinks() {
        XCTAssertEqual(LAAWidgetStaffArt.known, Set(LAAStaff.allCases.map(\.rawValue)))
        XCTAssertEqual(LAAWidgetStaffArt.imageName(profile: "laa-monet"), "LAAStaffAvatar-monet")
        XCTAssertEqual(LAAWidgetStaffArt.imageName(profile: "laa-monet-dots"), "LAAStaffAvatar-monet")
        XCTAssertEqual(LAAWidgetStaffArt.imageName(profile: "LAA-Soap"), "LAAStaffAvatar-soap")
        XCTAssertEqual(LAAWidgetStaffArt.imageName(profile: "laa-researcher"), "LAAStaffAvatar-researcher")
        XCTAssertEqual(LAAWidgetStaffArt.imageName(profile: "laa-design"), "LAAStaffAvatar-design")
        XCTAssertNil(LAAWidgetStaffArt.imageName(profile: "default"))
        XCTAssertNil(LAAWidgetStaffArt.imageName(profile: nil))
        XCTAssertNil(LAAWidgetStaffArt.imageName(profile: "laa-nobody"))
        let link = ConduitAppLink.session(id: "abc", profile: "laa-cto", dashboard: "d1").url
        XCTAssertEqual(LAAWidgetStaffArt.profile(fromLink: link), "laa-cto")
        XCTAssertNil(LAAWidgetStaffArt.profile(fromLink: ConduitAppLink.session(id: "abc").url))
        let bundle = Bundle(for: LAAAmbientTests.self)
        // Every staff profile resolves its bundled widget avatar asset (including Fermi and Iris).
        for staff in LAAStaff.allCases {
            let profile = "laa-\(staff.rawValue)"
            let expectedName = "LAAStaffAvatar-\(staff.rawValue)"
            XCTAssertEqual(LAAWidgetStaffArt.imageName(profile: profile), expectedName, staff.rawValue)
            XCTAssertNotNil(UIImage(named: expectedName, in: bundle, with: nil), expectedName)
        }
        XCTAssertNotNil(UIImage(named: "LAAStaffAvatar-researcher", in: bundle, with: nil))
        XCTAssertNotNil(UIImage(named: "LAAStaffAvatar-design", in: bundle, with: nil))
    }

    func testActiveCallHelperIgnoresLingeringFailedSheet() {
        XCTAssertFalse(
            LAAStaffCallActivityState.hasActiveCall(
                isLiveVoiceCallActive: false,
                hasLiveVoiceSession: false,
                isNativeHermesCallActive: false,
                isCarPlayVoiceSurfaceActive: false,
                isWatchVoiceCallActive: false,
                hasMinimisedLiveVoice: false
            )
        )
        XCTAssertTrue(LAAStaffCallActivityState.hasActiveCall(isLiveVoiceCallActive: true, hasLiveVoiceSession: false, isNativeHermesCallActive: false, isCarPlayVoiceSurfaceActive: false, isWatchVoiceCallActive: false, hasMinimisedLiveVoice: false))
        XCTAssertTrue(LAAStaffCallActivityState.hasActiveCall(isLiveVoiceCallActive: false, hasLiveVoiceSession: true, isNativeHermesCallActive: false, isCarPlayVoiceSurfaceActive: false, isWatchVoiceCallActive: false, hasMinimisedLiveVoice: false))
        XCTAssertTrue(LAAStaffCallActivityState.hasActiveCall(isLiveVoiceCallActive: false, hasLiveVoiceSession: false, isNativeHermesCallActive: true, isCarPlayVoiceSurfaceActive: false, isWatchVoiceCallActive: false, hasMinimisedLiveVoice: false))
        XCTAssertTrue(LAAStaffCallActivityState.hasActiveCall(isLiveVoiceCallActive: false, hasLiveVoiceSession: false, isNativeHermesCallActive: false, isCarPlayVoiceSurfaceActive: true, isWatchVoiceCallActive: false, hasMinimisedLiveVoice: false))
        XCTAssertTrue(LAAStaffCallActivityState.hasActiveCall(isLiveVoiceCallActive: false, hasLiveVoiceSession: false, isNativeHermesCallActive: false, isCarPlayVoiceSurfaceActive: false, isWatchVoiceCallActive: true, hasMinimisedLiveVoice: false))
        XCTAssertTrue(LAAStaffCallActivityState.hasActiveCall(isLiveVoiceCallActive: false, hasLiveVoiceSession: false, isNativeHermesCallActive: false, isCarPlayVoiceSurfaceActive: false, isWatchVoiceCallActive: false, hasMinimisedLiveVoice: true))
        XCTAssertFalse(LAAStaffCallActivityState.hasActiveCall(in: nil))
    }

    // MARK: Live Activity controller lifecycle & serialization

    private func callSnapshot(
        context: LAAEmployeeCallContext = LAAEmployeeCallContext(profile: "laa-researcher", name: "Fermi", conversationID: "s-fermi"),
        phase: LAAEmployeeCallPhase = .connected,
        connectedAt: Date? = Date(timeIntervalSince1970: 1_800_000_000),
        speaking: Bool = false,
        muted: Bool = false,
        activity: LAAEmployeeCallActivity = .ready
    ) -> LAAEmployeeCallSnapshot {
        LAAEmployeeCallSnapshot(
            context: context,
            phase: phase,
            connectedAt: connectedAt,
            muted: muted,
            speaking: speaking,
            activity: activity
        )
    }

    func testControllerManualEndDismissesImmediatelyWithBalancedBackgroundTask() async {
        let backend = FakeLAAStaffCallActivityBackend()
        let controller = LAAStaffCallActivityController(
            backend: backend,
            flushDelay: .milliseconds(15),
            heartbeatInterval: .seconds(60)
        )
        let context = LAAEmployeeCallContext(profile: "laa-researcher", name: "Fermi", conversationID: "s1")

        controller.follow(callSnapshot(context: context, phase: .connected))
        XCTAssertEqual(backend.activeIDs, ["act-1"])

        controller.follow(callSnapshot(context: context, phase: .ending))
        await controller.waitForPendingMutations()

        XCTAssertTrue(backend.activeIDs.isEmpty)
        XCTAssertEqual(backend.endedRecords.map(\.id), ["act-1"])
        XCTAssertEqual(backend.endedRecords.map(\.policy), [.immediate])
        XCTAssertEqual(backend.bgBeginCount, 1)
        XCTAssertEqual(backend.bgEndCount, 1)

        // Starting a second call and ending via nil snapshot also dismisses immediately.
        let context2 = LAAEmployeeCallContext(profile: "laa-design", name: "Iris", conversationID: "s2")
        controller.follow(callSnapshot(context: context2, phase: .connected))
        XCTAssertEqual(backend.activeIDs, ["act-2"])

        controller.follow(nil)
        await controller.waitForPendingMutations()

        XCTAssertTrue(backend.activeIDs.isEmpty)
        XCTAssertEqual(backend.endedRecords.map(\.id), ["act-1", "act-2"])
        XCTAssertEqual(backend.endedRecords.map(\.policy), [.immediate, .immediate])
        XCTAssertEqual(backend.bgBeginCount, 2)
        XCTAssertEqual(backend.bgEndCount, 2)
    }

    func testControllerFailedAndEndedSnapshotsDismissImmediately() async {
        let backend = FakeLAAStaffCallActivityBackend()
        let controller = LAAStaffCallActivityController(
            backend: backend,
            flushDelay: .milliseconds(15),
            heartbeatInterval: .seconds(60)
        )
        let ctx1 = LAAEmployeeCallContext(profile: "laa-researcher", name: "Fermi", conversationID: "s1")
        controller.follow(callSnapshot(context: ctx1, phase: .connected))
        controller.follow(callSnapshot(context: ctx1, phase: .failed("remote disconnect")))
        await controller.waitForPendingMutations()

        XCTAssertTrue(backend.activeIDs.isEmpty)
        XCTAssertEqual(backend.endedRecords.map(\.id), ["act-1"])
        XCTAssertEqual(backend.endedRecords.map(\.policy), [.immediate])
        XCTAssertEqual(backend.bgBeginCount, backend.bgEndCount)

        let ctx2 = LAAEmployeeCallContext(profile: "laa-design", name: "Iris", conversationID: "s2")
        controller.follow(callSnapshot(context: ctx2, phase: .connected))
        controller.follow(callSnapshot(context: ctx2, phase: .ended))
        await controller.waitForPendingMutations()

        XCTAssertTrue(backend.activeIDs.isEmpty)
        XCTAssertEqual(backend.endedRecords.map(\.id), ["act-1", "act-2"])
        XCTAssertEqual(backend.endedRecords.map(\.policy), [.immediate, .immediate])
        XCTAssertEqual(backend.bgBeginCount, backend.bgEndCount)
    }

    func testControllerDisabledSettingEndsActiveAndRefusesNewActivities() async {
        let backend = FakeLAAStaffCallActivityBackend()
        let controller = LAAStaffCallActivityController(
            backend: backend,
            flushDelay: .milliseconds(15),
            heartbeatInterval: .seconds(60)
        )
        let ctx = LAAEmployeeCallContext(profile: "laa-cfo", name: "Morgan", conversationID: "s1")
        controller.follow(callSnapshot(context: ctx, phase: .connected))
        XCTAssertEqual(backend.activeIDs, ["act-1"])

        backend.isLiveActivitiesSettingEnabled = false
        controller.follow(callSnapshot(context: ctx, phase: .connected, speaking: true))
        await controller.waitForPendingMutations()

        XCTAssertTrue(backend.activeIDs.isEmpty)
        XCTAssertEqual(backend.endedRecords.map(\.id), ["act-1"])
        XCTAssertEqual(backend.endedRecords.map(\.policy), [.immediate])

        // Reconcile while disabled also sweeps any pre-existing OS orphan.
        backend.seedOrphan(id: "orphan-disabled", phase: .listening)
        controller.reconcile(hasActiveCall: true)
        await controller.waitForPendingMutations()

        XCTAssertTrue(backend.activeIDs.isEmpty)
        XCTAssertEqual(backend.endedRecords.map(\.id), ["act-1", "orphan-disabled"])
        XCTAssertEqual(backend.bgBeginCount, backend.bgEndCount)
    }

    func testControllerLifecycleObserversSweepOrphansAcrossLaunchForegroundBackgroundAndTerminate() async {
        let backend = FakeLAAStaffCallActivityBackend()
        let center = NotificationCenter()
        var callActive = false
        let controller = LAAStaffCallActivityController(
            backend: backend,
            flushDelay: .milliseconds(15),
            heartbeatInterval: .seconds(60),
            notificationCenter: center,
            activeCallProvider: { callActive }
        )
        controller.installLifecycleObservers()
        defer { controller.uninstallLifecycleObservers() }

        // Cold-launch orphan sweep.
        backend.seedOrphan(id: "orphan-launch-1", phase: .listening)
        backend.seedOrphan(id: "orphan-launch-2", phase: .speaking)
        controller.reconcile(hasActiveCall: false)
        await controller.waitForPendingMutations()
        XCTAssertTrue(backend.activeIDs.isEmpty)
        XCTAssertEqual(backend.endedRecords.map(\.id), ["orphan-launch-1", "orphan-launch-2"])
        XCTAssertEqual(backend.endedRecords.map(\.policy), [.immediate, .immediate])

        // Foreground orphan sweep when no call is active (e.g. failed call sheet lingering).
        backend.seedOrphan(id: "orphan-fg", phase: .listening)
        callActive = false
        center.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        await controller.waitForPendingMutations()
        XCTAssertTrue(backend.activeIDs.isEmpty)
        XCTAssertTrue(backend.endedRecords.contains { $0.id == "orphan-fg" && $0.policy == .immediate })

        // Background sweep when no call is active wraps dismissal in a background task.
        backend.seedOrphan(id: "orphan-bg", phase: .listening)
        let bgBefore = backend.bgBeginCount
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        XCTAssertEqual(backend.bgBeginCount, bgBefore + 1, "background task must start synchronously on didEnterBackground")
        await controller.waitForPendingMutations()
        XCTAssertTrue(backend.activeIDs.isEmpty)
        XCTAssertTrue(backend.endedRecords.contains { $0.id == "orphan-bg" && $0.policy == .immediate })
        XCTAssertEqual(backend.bgBeginCount, backend.bgEndCount)

        // Backgrounding while a call IS active keeps the tracked call alive.
        let ctx = LAAEmployeeCallContext(profile: "laa-researcher", name: "Fermi", conversationID: "s-live")
        controller.follow(callSnapshot(context: ctx, phase: .connected))
        callActive = true
        center.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        await controller.waitForPendingMutations()
        XCTAssertEqual(backend.activeIDs, ["act-1"])

        // Termination synchronously triggers endAll() without hopping through a nested Task.
        let termBgBefore = backend.bgBeginCount
        center.post(name: UIApplication.willTerminateNotification, object: nil)
        XCTAssertEqual(backend.bgBeginCount, termBgBefore + 1, "willTerminate must synchronously begin endAll() on main actor")
        await controller.waitForPendingMutations()
        XCTAssertTrue(backend.activeIDs.isEmpty)
        XCTAssertTrue(backend.endedRecords.contains { $0.id == "act-1" && $0.policy == .immediate })
        XCTAssertEqual(backend.bgBeginCount, backend.bgEndCount)
    }

    func testControllerStrayDuplicateCleanupPreservesActiveTrackedCall() async {
        let backend = FakeLAAStaffCallActivityBackend()
        let controller = LAAStaffCallActivityController(
            backend: backend,
            flushDelay: .milliseconds(15),
            heartbeatInterval: .seconds(60)
        )
        let ctx = LAAEmployeeCallContext(profile: "laa-design", name: "Iris", conversationID: "s-iris")
        controller.follow(callSnapshot(context: ctx, phase: .connected))
        backend.seedOrphan(id: "stray-dup-1", phase: .listening)
        backend.seedOrphan(id: "stray-dup-2", phase: .speaking)

        controller.reconcile(hasActiveCall: true)
        await controller.waitForPendingMutations()

        XCTAssertEqual(backend.activeIDs, ["act-1"])
        XCTAssertEqual(backend.endedRecords.map(\.id), ["stray-dup-1", "stray-dup-2"])
        XCTAssertEqual(backend.endedRecords.map(\.policy), [.immediate, .immediate])
        XCTAssertEqual(backend.bgBeginCount, backend.bgEndCount)
    }

    func testControllerSerializesInFlightFlushBeforeEndImmediate() async {
        let backend = FakeLAAStaffCallActivityBackend()
        var entered = false
        var updateEntered: CheckedContinuation<Void, Never>?
        var releaseUpdate: CheckedContinuation<Void, Never>?
        backend.onUpdate = { _, _ in
            entered = true
            updateEntered?.resume()
            updateEntered = nil
            await withCheckedContinuation { cont in
                releaseUpdate = cont
            }
        }
        let controller = LAAStaffCallActivityController(
            backend: backend,
            flushDelay: .milliseconds(10),
            heartbeatInterval: .seconds(60)
        )
        let ctx = LAAEmployeeCallContext(profile: "laa-researcher", name: "Fermi", conversationID: "s-flush-race")
        controller.follow(callSnapshot(context: ctx, phase: .connected))
        controller.follow(callSnapshot(context: ctx, phase: .connected, speaking: true))

        if !entered {
            await withCheckedContinuation { cont in
                updateEntered = cont
            }
        }

        // Trigger endAll() while the flush update is mid-flight.
        controller.endAll()
        await Task.yield()
        XCTAssertTrue(backend.endedRecords.isEmpty, "end() must wait for in-flight flush update to finish")

        releaseUpdate?.resume()
        releaseUpdate = nil
        await controller.waitForPendingMutations()

        let updateFinishIdx = backend.events.firstIndex(of: .updateFinish(id: "act-1", phase: .speaking))
        let endStartIdx = backend.events.firstIndex(of: .endStart(id: "act-1", phase: .ended, policy: .immediate))
        XCTAssertNotNil(updateFinishIdx)
        XCTAssertNotNil(endStartIdx)
        if let u = updateFinishIdx, let e = endStartIdx {
            XCTAssertLessThan(u, e, "in-flight flush update must finish strictly before end()")
        }
        let updatesAfterEnd = backend.events.dropFirst((endStartIdx ?? 0) + 1).filter {
            if case .updateStart = $0 { return true }
            return false
        }
        XCTAssertTrue(updatesAfterEnd.isEmpty, "no update may fire after end()")
        XCTAssertEqual(backend.bgBeginCount, backend.bgEndCount)
    }

    func testControllerSerializesInFlightHeartbeatBeforeEndImmediate() async {
        let backend = FakeLAAStaffCallActivityBackend()
        var entered = false
        var heartbeatEntered: CheckedContinuation<Void, Never>?
        var releaseHeartbeat: CheckedContinuation<Void, Never>?
        var gateConsumed = false
        backend.onUpdate = { _, _ in
            guard !gateConsumed else { return }
            gateConsumed = true
            entered = true
            heartbeatEntered?.resume()
            heartbeatEntered = nil
            await withCheckedContinuation { cont in
                releaseHeartbeat = cont
            }
        }
        let controller = LAAStaffCallActivityController(
            backend: backend,
            flushDelay: .seconds(60),
            heartbeatInterval: .milliseconds(15)
        )
        let ctx = LAAEmployeeCallContext(profile: "laa-researcher", name: "Fermi", conversationID: "s-hb-race")
        controller.follow(callSnapshot(context: ctx, phase: .connected))

        if !entered {
            await withCheckedContinuation { cont in
                heartbeatEntered = cont
            }
        }

        // End while heartbeat update is suspended in-flight.
        controller.endAll()
        await Task.yield()
        XCTAssertTrue(backend.endedRecords.isEmpty, "end() must wait for in-flight heartbeat update")

        releaseHeartbeat?.resume()
        releaseHeartbeat = nil
        await controller.waitForPendingMutations()

        // Sleep past several heartbeat intervals to confirm heartbeat never resurrects the activity.
        try? await Task.sleep(for: .milliseconds(60))
        await controller.waitForPendingMutations()

        let updateFinishIdx = backend.events.firstIndex(of: .updateFinish(id: "act-1", phase: .listening))
        let endStartIdx = backend.events.firstIndex(of: .endStart(id: "act-1", phase: .ended, policy: .immediate))
        XCTAssertNotNil(updateFinishIdx)
        XCTAssertNotNil(endStartIdx)
        if let u = updateFinishIdx, let e = endStartIdx {
            XCTAssertLessThan(u, e, "in-flight heartbeat update must finish strictly before end()")
        }
        let updatesAfterEnd = backend.events.dropFirst((endStartIdx ?? 0) + 1).filter {
            if case .updateStart = $0 { return true }
            return false
        }
        XCTAssertTrue(updatesAfterEnd.isEmpty, "heartbeat must never update after end()")
        XCTAssertTrue(backend.activeIDs.isEmpty)
        XCTAssertEqual(backend.bgBeginCount, backend.bgEndCount)
    }

    func testControllerCoalescedUpdateDuringInFlightFlushIsRescheduledNotDropped() async {
        let backend = FakeLAAStaffCallActivityBackend()
        var firstEntered = false
        var secondEntered = false
        var firstUpdateEntered: CheckedContinuation<Void, Never>?
        var releaseFirstUpdate: CheckedContinuation<Void, Never>?
        var secondUpdateFinished: CheckedContinuation<Void, Never>?
        var updateCount = 0
        backend.onUpdate = { _, state in
            updateCount += 1
            if updateCount == 1 {
                firstEntered = true
                firstUpdateEntered?.resume()
                firstUpdateEntered = nil
                await withCheckedContinuation { cont in
                    releaseFirstUpdate = cont
                }
            } else if state.callPhase == .muted {
                secondEntered = true
                secondUpdateFinished?.resume()
                secondUpdateFinished = nil
            }
        }
        let controller = LAAStaffCallActivityController(
            backend: backend,
            flushDelay: .milliseconds(15),
            heartbeatInterval: .seconds(60)
        )
        let ctx = LAAEmployeeCallContext(profile: "laa-design", name: "Iris", conversationID: "s-coalesce")
        controller.follow(callSnapshot(context: ctx, phase: .connected))
        controller.follow(callSnapshot(context: ctx, phase: .connected, speaking: true))

        if !firstEntered {
            await withCheckedContinuation { cont in
                firstUpdateEntered = cont
            }
        }

        // Two updates arrive while the first update is suspended in-flight.
        controller.follow(callSnapshot(context: ctx, phase: .connected, activity: .thinking))
        controller.follow(callSnapshot(context: ctx, phase: .connected, muted: true))

        releaseFirstUpdate?.resume()
        releaseFirstUpdate = nil
        if !secondEntered {
            await withCheckedContinuation { cont in
                secondUpdateFinished = cont
            }
        }
        await controller.waitForPendingMutations()

        let updatedPhases: [LAAStaffCallPhase] = backend.events.compactMap {
            if case .updateFinish(_, let phase) = $0 { return phase }
            return nil
        }
        XCTAssertEqual(updatedPhases, [.speaking, .muted], "mid-flight coalesced state must be flushed instead of dropped")

        controller.endAll()
        await controller.waitForPendingMutations()
        XCTAssertEqual(backend.bgBeginCount, backend.bgEndCount)
    }

    // MARK: Watch

    func testWatchPlanPutsDecisionsFirstThenAFreshReport() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let decisions = LAAWatchAmbientPlan.make(LAAWatchAmbient(waiting: 2, reportAt: now), now: now)
        XCTAssertEqual(decisions.kind, .decisions)
        XCTAssertEqual(decisions.line, "2 Pending")
        XCTAssertEqual(decisions.score, 82)
        XCTAssertEqual(LAAWatchAmbientPlan.make(LAAWatchAmbient(waiting: 40, reportAt: nil), now: now).score, 85)

        let hourAgo = now.addingTimeInterval(-3600)
        let report = LAAWatchAmbientPlan.make(LAAWatchAmbient(waiting: 0, reportAt: hourAgo), now: now)
        XCTAssertEqual(report.kind, .report)
        XCTAssertTrue(report.line.hasPrefix("Report "))
        XCTAssertEqual(report.until, hourAgo.addingTimeInterval(LAAWatchAmbientPlan.reportWindow))
        XCTAssertTrue(report.score > 0 && report.score < 80)
        let older = LAAWatchAmbientPlan.make(LAAWatchAmbient(waiting: 0, reportAt: now.addingTimeInterval(-5 * 3600)), now: now)
        XCTAssertLessThan(older.score, report.score, "news fades")

        for ambient in [nil, LAAWatchAmbient(waiting: 0, reportAt: now.addingTimeInterval(-7 * 3600)),
                        LAAWatchAmbient(waiting: 0, reportAt: now.addingTimeInterval(60)), LAAWatchAmbient(waiting: -3, reportAt: nil)] {
            let idle = LAAWatchAmbientPlan.make(ambient, now: now)
            XCTAssertEqual(idle.kind, .idle)
            XCTAssertEqual(idle.score, 0)
            XCTAssertEqual(idle.line, "Talk")
        }
    }

    func testWatchContextCarriesAmbientAndReadsOldContexts() throws {
        var context = WatchPhoneContext(activeDashboardID: "d")
        context.laaAmbient = LAAWatchAmbient(waiting: 1, reportAt: Date(timeIntervalSince1970: 7))
        XCTAssertEqual(WatchPhoneContext.decode(context.encoded())?.laaAmbient, context.laaAmbient)
        let old = try JSONSerialization.data(withJSONObject: ["voices": [:], "callsRing": false])
        XCTAssertNil(WatchPhoneContext.decode([WatchPhoneContext.key: old])?.laaAmbient)
        XCTAssertNotNil(WatchPhoneContext.decode([WatchPhoneContext.key: old]))
    }

    // MARK: Mac staff panel

    func testPanelFiltersRoutinesByStaff() {
        let byDestination = LAAStaffRoutineRow(id: "a", name: "A", destination: "Shannonのチャット")
        let byLegacyDestination = LAAStaffRoutineRow(id: "a2", name: "A2", destination: "Sherlockのチャット")
        let byRole = LAAStaffRoutineRow(id: "b", name: "B", destination: "定期実行", ownerRole: "CIO")
        let otherRole = LAAStaffRoutineRow(id: "c", name: "C", destination: "Shannonのチャット", ownerRole: "cto")
        let monet = LAAStaffRoutineRow(id: "d", name: "D", destination: "Monetのチャット")
        let scheduled = LAAStaffRoutineRow(id: "e", name: "E", destination: "定期実行")
        XCTAssertTrue(LAAStaffAmbientPanelModel.belongs(byDestination, to: .cio))
        XCTAssertTrue(LAAStaffAmbientPanelModel.belongs(byLegacyDestination, to: .cio))
        XCTAssertTrue(LAAStaffAmbientPanelModel.belongs(byRole, to: .cio))
        XCTAssertFalse(LAAStaffAmbientPanelModel.belongs(otherRole, to: .cio), "a role the Bridge names wins over the destination")
        XCTAssertFalse(LAAStaffAmbientPanelModel.belongs(scheduled, to: .cio))
        XCTAssertTrue(LAAStaffAmbientPanelModel.belongs(monet, to: .monet))
        XCTAssertTrue(LAAStaffAmbientPanelModel.belongs(LAAStaffRoutineRow(id: "f", name: "F", receiverRole: "monet"), to: .monetUncensored))
    }

    func testPanelModelOrdersRoutinesAndMarksState() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let iso = ISO8601DateFormatter()
        let rows = [
            LAAStaffRoutineRow(id: "late", name: "週次", schedule: "毎週", nextRunAt: iso.string(from: now.addingTimeInterval(86400 * 3)), state: "scheduled", destination: "Shannonのチャット"),
            LAAStaffRoutineRow(id: "soon", name: "朝", nextRunAt: iso.string(from: now.addingTimeInterval(600)), state: "running", destination: "Shannonのチャット"),
            LAAStaffRoutineRow(id: "broken", name: "壊れた", schedule: "毎日 18:00", state: "error", destination: "Shannonのチャット"),
            LAAStaffRoutineRow(id: "paused", name: "停止", state: "paused", destination: "Shannonのチャット"),
            LAAStaffRoutineRow(id: "other", name: "他", destination: "Adaのチャット"),
        ]
        let model = try XCTUnwrap(LAAStaffAmbientPanelModel.make(profile: "laa-cio", routines: rows, model: "gpt-6.1-sol",
                                                                 lastActivity: now.addingTimeInterval(-120), now: now))
        XCTAssertEqual(model.name, "Shannon")
        XCTAssertEqual(model.role, "市場・情報", "the canonical role (aeb55d923), not the title")
        XCTAssertEqual(model.model, "GPT 6.1 Sol")
        XCTAssertNotNil(model.lastActivity)
        guard case .loaded(let list) = model.routines else { return XCTFail("routines") }
        XCTAssertEqual(list.map(\.id), ["soon", "late", "broken", "paused"])
        XCTAssertEqual(list.map(\.mark), [.normal, .normal, .attention, .unknown])
        XCTAssertTrue(list[0].detail.hasPrefix("次回 "))
        XCTAssertEqual(list[2].detail, "毎日 18:00")

        XCTAssertEqual(LAAStaffAmbientPanelModel.make(profile: "laa-cio", routines: nil, model: nil, lastActivity: nil)?.routines, .loading)
        let failed = LAAStaffAmbientPanelModel.make(profile: "laa-cio", routines: nil, failed: true, model: "  ", lastActivity: nil)
        XCTAssertEqual(failed?.routines, .unavailable)
        XCTAssertNil(failed?.model, "an empty model reads as unknown")
        XCTAssertNil(failed?.lastActivity)
        XCTAssertNil(LAAStaffAmbientPanelModel.make(profile: "default", routines: [], model: nil, lastActivity: nil))
    }

    func testRoutineTimeReadsBothISOFormsWithSharedFormatters() {
        let plain = LAAWorkRoutineTime.date("2026-12-07T09:00:00Z")
        let fractional = LAAWorkRoutineTime.date("2026-12-07T09:00:00.250Z")
        XCTAssertEqual(plain, Date(timeIntervalSince1970: 1_796_634_000))
        XCTAssertEqual(fractional, Date(timeIntervalSince1970: 1_796_634_000.25))
        XCTAssertNil(LAAWorkRoutineTime.date("not a time"))
        XCTAssertNil(LAAWorkRoutineTime.date(nil))
        XCTAssertEqual(LAAWorkRoutineTime.next("not a time"), "時刻未確認")
        let now = Date(timeIntervalSince1970: 1_796_634_000)
        XCTAssertEqual(LAAWorkRoutineTime.next("2026-12-07T09:00:00Z", now: now),
                       LAAWorkRoutineTime.next(now, now: now))
        XCTAssertTrue(LAAWorkRoutineTime.next(now, now: now).hasPrefix("今日 "))
    }
}

@MainActor
private final class FakeLAAStaffCallActivityBackend: LAAStaffCallActivityBackend {
    enum Event: Equatable {
        case request(id: String, profile: String, phase: LAAStaffCallPhase)
        case updateStart(id: String, phase: LAAStaffCallPhase)
        case updateFinish(id: String, phase: LAAStaffCallPhase)
        case endStart(id: String, phase: LAAStaffCallPhase, policy: LAAStaffCallActivityDismissalPolicy)
        case endFinish(id: String, phase: LAAStaffCallPhase, policy: LAAStaffCallActivityDismissalPolicy)
        case bgBegin(name: String)
        case bgEnd(name: String)
    }

    struct EndedRecord: Equatable {
        let id: String
        let state: LAAStaffCallAttributes.ContentState
        let policy: LAAStaffCallActivityDismissalPolicy
    }

    var isLiveActivitiesSettingEnabled = true
    var areActivitiesEnabled = true
    var onUpdate: (@MainActor (String, LAAStaffCallAttributes.ContentState) async -> Void)?

    private var nextID = 0
    private var records: [LAAStaffCallActivityRecord] = []
    private(set) var events: [Event] = []
    private(set) var endedRecords: [EndedRecord] = []
    private(set) var bgBeginCount = 0
    private(set) var bgEndCount = 0

    var activeIDs: [String] {
        records.filter { !$0.isDismissed }.map(\.id)
    }

    func seedOrphan(id: String, phase: LAAStaffCallPhase, connectedAt: Date? = Date(timeIntervalSince1970: 1_800_000_000)) {
        records.append(LAAStaffCallActivityRecord(
            id: id,
            state: LAAStaffCallAttributes.ContentState(phase: phase, connectedAt: connectedAt),
            isDismissed: false
        ))
    }

    func existingActivities() -> [LAAStaffCallActivityRecord] {
        records
    }

    func request(attributes: LAAStaffCallAttributes, state: LAAStaffCallAttributes.ContentState, staleDate: Date?) throws -> String {
        nextID += 1
        let id = "act-\(nextID)"
        records.append(LAAStaffCallActivityRecord(id: id, state: state, isDismissed: false))
        events.append(.request(id: id, profile: attributes.profile, phase: state.callPhase))
        return id
    }

    func update(id: String, state: LAAStaffCallAttributes.ContentState, staleDate: Date?) async {
        events.append(.updateStart(id: id, phase: state.callPhase))
        if let onUpdate {
            await onUpdate(id, state)
        }
        if let idx = records.firstIndex(where: { $0.id == id }) {
            records[idx] = LAAStaffCallActivityRecord(id: id, state: state, isDismissed: records[idx].isDismissed)
        }
        events.append(.updateFinish(id: id, phase: state.callPhase))
    }

    func end(
        id: String,
        state: LAAStaffCallAttributes.ContentState,
        staleDate: Date?,
        dismissalPolicy: LAAStaffCallActivityDismissalPolicy
    ) async {
        events.append(.endStart(id: id, phase: state.callPhase, policy: dismissalPolicy))
        if let idx = records.firstIndex(where: { $0.id == id }) {
            records[idx] = LAAStaffCallActivityRecord(id: id, state: state, isDismissed: true)
        }
        endedRecords.append(EndedRecord(id: id, state: state, policy: dismissalPolicy))
        events.append(.endFinish(id: id, phase: state.callPhase, policy: dismissalPolicy))
    }

    func beginBackgroundTask(name: String) -> @MainActor () -> Void {
        bgBeginCount += 1
        events.append(.bgBegin(name: name))
        var finished = false
        return { [weak self] in
            guard !finished else { return }
            finished = true
            self?.bgEndCount += 1
            self?.events.append(.bgEnd(name: name))
        }
    }
}
#endif
