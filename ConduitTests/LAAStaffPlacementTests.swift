#if LAA_BUILD
import XCTest
@testable import Conduit

/// Chat's placement (owner, 2026-11-23): Monet at the top, the employees,
/// then the groups; the contractors (Muse, Monet（Dots）) left Chat on
/// 2026-11-26. A new Session always goes into a project.
final class LAAStaffPlacementTests: XCTestCase {
    private func person(_ staff: LAAStaff, available: Bool = true) -> LAAChatsPerson {
        LAAChatsPerson(profile: "laa-\(staff.rawValue)", name: staff.name, role: staff.role, available: available)
    }

    func testEveryPersonHasOnePlaceInTheListsOrder() {
        XCTAssertEqual(LAAStaff.members(of: .monet), [.monet, .monetUncensored])
        XCTAssertEqual(LAAStaff.members(of: .employee), [.argus, .cfo, .cio, .cos, .cso, .cto, .researcher, .design])
        XCTAssertEqual(LAAStaff.members(of: .contractor), [.soap])
        XCTAssertEqual(LAAStaff.Placement.allCases.flatMap(LAAStaff.members(of:)).count, LAAStaff.allCases.count)

        let people = LAAStaff.allCases.map { person($0) }
        XCTAssertEqual(LAAChatsPlacement.monet(people)?.staff, .monet)
        XCTAssertEqual(LAAChatsPlacement.monetVariants(people).map(\.staff), [.monetUncensored],
                       "Dots left Monet's variants; the uncensored Monet stays")
        XCTAssertEqual(LAAChatsPlacement.people(people, in: .employee).map(\.staff), [.argus, .cfo, .cio, .cos, .cso, .cto, .researcher, .design])
        XCTAssertEqual(LAAChatsPlacement.people(people, in: .contractor).map(\.staff), [.soap])
        XCTAssertEqual(LAAStaff.Placement.allCases, [.monet, .employee, .contractor])
    }

    /// One staff list (owner, 2026-11-29; contractor Soap restored 2026-12-07):
    /// Monet first, seated employees, dispatch contractor Soap, then uncensored Monet last;
    /// retired/unknown profiles (such as Dots) stay out.
    func testTheStaffListPutsMonetFirstAndTheUncensoredMonetLast() {
        let people = LAAStaff.allCases.reversed().map { person($0) }
            + [LAAChatsPerson(profile: "laa-monet-dots", name: "Monet（Dots）", role: "", available: true)]
        XCTAssertEqual(LAAChatsPlacement.staff(people).map(\.staff),
                       [.monet, .design, .researcher, .cto, .cso, .cos, .cio, .cfo, .argus, .soap, .monetUncensored])
        let ordered = LAAStaff.allCases.map { person($0) }
        XCTAssertEqual(LAAChatsPlacement.staff(ordered).map(\.staff),
                       [.monet, .argus, .cfo, .cio, .cos, .cso, .cto, .researcher, .design, .soap, .monetUncensored])
    }

    /// The profile IDs decide the place (Hermes names no group). Soap is restored
    /// as a dispatch contractor; retired Dots/Duet stay hidden.
    func testTheProfileIDDecidesThePlace() {
        XCTAssertEqual(LAAStaff(profile: "laa-monet")?.placement, .monet)
        XCTAssertEqual(LAAStaff(profile: "laa-cto")?.placement, .employee)
        XCTAssertEqual(LAAStaff(profile: "laa-soap")?.placement, .contractor)
        XCTAssertFalse(LAAStaff.isHidden(profile: "laa-soap"))
        for profile in ["laa-monet-dots", "laa-duet"] {
            XCTAssertNil(LAAStaff(profile: profile), profile)
            XCTAssertNil(LAAChatsPerson(profile: profile, name: "", role: "", available: true).placement, profile)
            XCTAssertTrue(LAAStaff.isHidden(profile: profile), profile)
        }
        for profile in ["laa-monet", "laa-monet-uncensored", "laa-soap", "default", "research"] {
            XCTAssertFalse(LAAStaff.isHidden(profile: profile), profile)
        }
    }

    /// The new group's member choice offers Monet and the seated employees
    /// only: dispatch staff (派遣社員) have no meeting seat (contract C-1.4,
    /// Wave 3), and Monet's uncensored variant stays out as before.
    @MainActor func testTheGroupPickerUsesTheSamePlacement() {
        XCTAssertEqual(LAAGroupCandidates.sections.map(\.title),
                       [LAACopy.groupSelectEmployees, LAACopy.chatsEmployees])
        XCTAssertEqual(LAAGroupCandidates.all, [.monet, .argus, .cfo, .cio, .cos, .cso, .cto, .researcher, .design])
        XCTAssertFalse(LAAGroupCandidates.all.contains(.monetUncensored))
    }

    // MARK: Sessions inside projects

    private func projects() throws -> [LAAWorkProject] {
        try JSONDecoder().decode([LAAWorkProject].self, from: Data(#"""
        [{"id":"prj_000000000000","name":"未分類"},
         {"id":"prj_aaaaaaaaaaaa","name":"LAAアプリ"},
         {"id":"prj_bbbbbbbbbbbb","name":"旧案件","archivedAt":"2026-11-01T00:00:00Z"},
         {"id":"prj_cccccccccccc","name":"Studio"}]
        """#.utf8))
    }

    func testANewSessionStartsInTheProjectItWasOpenedFromElseTheLastElseAsks() throws {
        let all = try projects()
        typealias P = LAAWorkSessionProjects
        XCTAssertEqual(P.choices(all).map(\.id), ["prj_aaaaaaaaaaaa", "prj_cccccccccccc", "prj_000000000000"],
                       "archived ones are not offered, 未分類 comes last")
        XCTAssertEqual(P.initialID(given: "prj_cccccccccccc", last: "prj_aaaaaaaaaaaa", in: all), "prj_cccccccccccc")
        XCTAssertEqual(P.initialID(given: "", last: "prj_aaaaaaaaaaaa", in: all), "prj_aaaaaaaaaaaa")
        XCTAssertEqual(P.initialID(given: "", last: "prj_bbbbbbbbbbbb", in: all), "", "an archived last project is not chosen")
        XCTAssertEqual(P.initialID(given: "", last: "", in: all), "", "with nothing to go on, the owner chooses")
        let made = try JSONDecoder().decode(LAAWorkProject.self, from: Data(#"{"id":"prj_dddddddddddd","name":"新規"}"#.utf8))
        XCTAssertEqual(P.created(before: all, after: all + [made])?.id, "prj_dddddddddddd")
        XCTAssertNil(P.created(before: all, after: all))
    }

    func testTheLastOpenedProjectIsRemembered() throws {
        let suite = "laa.test.project.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        LAAWorkSessionProjects.noteOpened("prj_aaaaaaaaaaaa", defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: LAAWorkSessionProjects.lastKey), "prj_aaaaaaaaaaaa")
        LAAWorkSessionProjects.noteOpened("", defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: LAAWorkSessionProjects.lastKey), "prj_aaaaaaaaaaaa", "an empty id is ignored")
    }

    /// The move sends `projectId` alone (C3's contract), and an older Bridge's
    /// refusal reads as an update to make, not a failure of the project.
    func testAMoveSendsOnlyTheProjectAndReadsAnOlderBridge() throws {
        let body = try JSONEncoder().encode(LAAWorkSessionProjects.Move(projectId: "prj_aaaaaaaaaaaa"))
        XCTAssertEqual(String(decoding: body, as: UTF8.self), #"{"projectId":"prj_aaaaaaaaaaaa"}"#)
        func error(_ status: Int, _ message: String?) -> LAABridgeHTTPError {
            LAABridgeHTTPError(status: status, code: "payload_invalid", message: message, retryable: false,
                               details: nil, requestId: nil, currentETag: nil)
        }
        XCTAssertTrue(LAAWorkSessionProjects.isOlderBridge(error(400, "favorite, archived, name, model, effort or fast is required")))
        XCTAssertFalse(LAAWorkSessionProjects.isOlderBridge(error(400, "supply projectId alone as a valid project ID")))
        XCTAssertFalse(LAAWorkSessionProjects.isOlderBridge(error(409, "a child cannot be moved away from its parent")))
        XCTAssertEqual(LAAWorkSessionProjects.failure(error(400, "favorite, archived, name, model, effort or fast is required")),
                       "MacのLAAアプリを最新にすると使えます。")
    }
}
#endif
