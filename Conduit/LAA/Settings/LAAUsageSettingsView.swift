#if LAA_BUILD
import SwiftUI

/// Use the same Usage scaffold and feed states (loading, reconnecting and
/// cached content) from Settings, without a second set of controls or copy.
struct LAAUsageSettingsView: View {
    @StateObject private var state = LAAUsageState()
    var body: some View {
        LAAUsageView(state: state)
    }
}
#endif
