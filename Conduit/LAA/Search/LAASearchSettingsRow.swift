#if LAA_BUILD
import LAAKit
import SwiftUI

struct LAASearchSettingsRow: View {
    @State private var enabled = LAASpotlightIndexer.isEnabled()

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x1) {
            Toggle(isOn: $enabled) {
                Label {
                    Text(verbatim: LAASearchCopy.systemIndexing)
                        .laaTextStyle(.body)
                        .foregroundStyle(LAAColor.text)
                } icon: {
                    Image(systemName: "sparkle.magnifyingglass")
                        .foregroundStyle(LAAColor.link)
                }
            }
            .toggleStyle(.laaLiquidGlass)
            .accessibilityIdentifier("settings.search.systemIndexing")
            .onChange(of: enabled) { _, value in
                LAASpotlightIndexer.setEnabled(value)
            }
            Text(verbatim: LAASearchCopy.systemIndexingFooter)
                .laaTextStyle(.note)
                .foregroundStyle(LAAColor.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
#endif
