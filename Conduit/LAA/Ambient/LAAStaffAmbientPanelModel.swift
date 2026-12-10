#if LAA_BUILD
import Foundation

/// What the Mac's right panel shows for the selected employee (HO-26): the
/// mascot, the role, the model the open chat runs on and the last activity.
/// Nothing else: no new information types (HO-11). The employee's routines
/// live in Alstroemeria › Digital › Routines (one home per feature,
/// 2026-12-10); their reports arrive in Chat's 定期実行 group.
struct LAAStaffAmbientPanelModel: Equatable {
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

    /// Nil for a profile that is not an LAA employee (the panel stays away).
    static func make(profile: String, model: String?, lastActivity: Date?, now: Date = Date()) -> LAAStaffAmbientPanelModel? {
        guard let staff = LAAStaff(profile: profile) else { return nil }
        let shownModel = model.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        return LAAStaffAmbientPanelModel(
            profile: profile, name: staff.name, role: staff.role,
            model: shownModel.map(LAAWorkSessionStyle.displayModel),
            lastActivity: lastActivity.map { LAADateText.relative($0, now: now) })
    }
}
#endif
