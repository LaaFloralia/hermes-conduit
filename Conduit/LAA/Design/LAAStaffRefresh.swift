#if LAA_BUILD
import LAAKit
import SwiftUI

extension View {
    /// `refreshable`, shown on iPhone as `staff` dropping out of the Dynamic Island.
    /// Delegates the scene, physics and gesture handling to shared `LAAKit`.
    @ViewBuilder func laaStaffRefreshable(
        _ staff: LAAStaff,
        visiting: Binding<Bool>? = nil,
        action: @escaping @MainActor @Sendable () async -> Void
    ) -> some View {
        if let url = StaffAssetResolver.bundled.resolve(profile: "laa-" + staff.rawValue).avatar {
            laaStaffRefreshable(.fileURL(url), visiting: visiting, action: action)
        } else {
            refreshable { await action() }
        }
    }
}
#endif
