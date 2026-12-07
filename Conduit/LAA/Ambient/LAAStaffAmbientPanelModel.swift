#if LAA_BUILD
import Foundation

/// One row of the Bridge's `GET /v1/routines`, as the Mac's staff panel
/// reads it. `ownerRole`/`receiverRole` are read when the Bridge sends them
/// (lowercased role ids such as `cio`); today only `destination` names an
/// employee (`Shannonのチャット`), and only for chat-delivered routines.
struct LAAStaffRoutineRow: Decodable, Identifiable, Equatable {
    struct StaffRef: Decodable, Equatable {
        let id: String
        let name: String
    }

    struct RecentRun: Decodable, Equatable, Identifiable {
        let runId: String
        let startedAt: String
        var finishedAt: String? = nil
        let result: String
        var model: String? = nil
        var provider: String? = nil
        var effort: String? = nil

        var id: String { runId }
    }

    let id: String
    let name: String
    var displayName: String? = nil
    var matchNames: [String]? = nil
    var schedule: String? = nil
    var nextRunAt: String? = nil
    var lastRunAt: String? = nil
    var state: String? = nil
    var destination: String? = nil
    var ownerRole: String? = nil
    var receiverRole: String? = nil
    var ref: String? = nil
    var staff: StaffRef? = nil
    var triggerKind: String? = nil
    var delivery: String? = nil
    var scheduledAt: String? = nil
    var expectedRunAt: String? = nil
    var startedAt: String? = nil
    var finishedAt: String? = nil
    var businessStatus: String? = nil
    var notificationStatus: String? = nil
    var result: String? = nil
    var runId: String? = nil
    var reasonCode: String? = nil
    var recentRuns: [RecentRun]? = nil

    init(
        id: String,
        name: String,
        displayName: String? = nil,
        matchNames: [String]? = nil,
        schedule: String? = nil,
        nextRunAt: String? = nil,
        lastRunAt: String? = nil,
        state: String? = nil,
        destination: String? = nil,
        ownerRole: String? = nil,
        receiverRole: String? = nil,
        ref: String? = nil,
        staff: StaffRef? = nil,
        triggerKind: String? = nil,
        delivery: String? = nil,
        scheduledAt: String? = nil,
        expectedRunAt: String? = nil,
        startedAt: String? = nil,
        finishedAt: String? = nil,
        businessStatus: String? = nil,
        notificationStatus: String? = nil,
        result: String? = nil,
        runId: String? = nil,
        reasonCode: String? = nil,
        recentRuns: [RecentRun]? = nil
    ) {
        self.id = id
        self.name = name
        self.displayName = displayName
        self.matchNames = matchNames
        self.schedule = schedule
        self.nextRunAt = nextRunAt
        self.lastRunAt = lastRunAt
        self.state = state
        self.destination = destination
        self.ownerRole = ownerRole
        self.receiverRole = receiverRole
        self.ref = ref
        self.staff = staff
        self.triggerKind = triggerKind
        self.delivery = delivery
        self.scheduledAt = scheduledAt
        self.expectedRunAt = expectedRunAt
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.businessStatus = businessStatus
        self.notificationStatus = notificationStatus
        self.result = result
        self.runId = runId
        self.reasonCode = reasonCode
        self.recentRuns = recentRuns
    }
}

/// What the Mac's right panel shows for the selected employee (HO-26): the
/// mascot, the role, the model the open chat runs on, the last activity and
/// the employee's routines. Nothing else: no new information types (HO-11).
struct LAAStaffAmbientPanelModel: Equatable {
    enum Routines: Equatable {
        case loading
        case unavailable
        case loaded([Routine])
    }

    struct Routine: Equatable, Identifiable {
        let id: String
        let title: String
        /// When it runs next, or its schedule when the Bridge has no time.
        let detail: String
        let mark: Mark
    }

    /// The design's state marks: ● running or scheduled, ▲ needs a look,
    /// ○ paused or unknown. Never color alone.
    enum Mark: String, Equatable {
        case normal = "●", attention = "▲", unknown = "○"
    }

    let profile: String
    let name: String
    let role: String
    let model: String?
    let lastActivity: String?
    let routines: Routines

    /// The role id routines are filed under; the Monet variants share Monet's.
    static func roleKey(_ staff: LAAStaff) -> String {
        switch staff {
        case .monet, .monetUncensored: return "monet"
        default: return staff.rawValue
        }
    }

    static func belongs(_ row: LAAStaffRoutineRow, to staff: LAAStaff) -> Bool {
        let key = roleKey(staff)
        if let sid = row.staff?.id.trimmingCharacters(in: .whitespaces).lowercased(), !sid.isEmpty {
            return sid == key
        }
        let roles = [row.ownerRole, row.receiverRole].compactMap { $0?.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
        if !roles.isEmpty { return roles.contains(key) }
        let name = key == "monet" ? LAAStaff.monet.name : staff.name
        if row.destination == "\(name)のチャット" { return true }
        if key == "cio", row.destination == "Sherlockのチャット" { return true }
        if key == "cos", row.destination == "Merlinのチャット" { return true }
        return false
    }

    static func mark(_ state: String?) -> Mark {
        switch state {
        case "running", "scheduled": return .normal
        case "error": return .attention
        default: return .unknown
        }
    }

    /// Nil for a profile that is not an LAA employee (the panel stays away).
    static func make(profile: String, routines: [LAAStaffRoutineRow]?, failed: Bool = false,
                     model: String?, lastActivity: Date?, now: Date = Date()) -> LAAStaffAmbientPanelModel? {
        guard let staff = LAAStaff(profile: profile) else { return nil }
        let list: Routines
        if let routines {
            // Each next run is parsed once, not inside every comparison;
            // rows without a time sort last, as before.
            let mine = routines.filter { belongs($0, to: staff) }
                .map { (row: $0, next: LAAWorkRoutineTime.date($0.nextRunAt)) }
                .sorted { ($0.next ?? .distantFuture) < ($1.next ?? .distantFuture) }
            list = .loaded(mine.map { row, next in
                let detail = next.map { "次回 " + LAAWorkRoutineTime.next($0, now: now) }
                    ?? (row.schedule ?? "")
                let title = LAARoutineDisplayName.clean(row.name, displayName: row.displayName)
                return Routine(id: row.id, title: title, detail: detail, mark: mark(row.state))
            })
        } else {
            list = failed ? .unavailable : .loading
        }
        let shownModel = model.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        return LAAStaffAmbientPanelModel(
            profile: profile, name: staff.name, role: staff.role,
            model: shownModel.map(LAAWorkSessionStyle.displayModel),
            lastActivity: lastActivity.map { LAADateText.relative($0, now: now) },
            routines: list)
    }
}
#endif
