#if LAA_BUILD
import LAAKit
import SwiftUI

struct LAASearchSettingsRow: View {
    @State private var enabled = LAASpotlightIndexer.isEnabled()

    var body: some View {
        VStack(alignment: .leading, spacing: LAASpacing.x1) {
            Toggle(isOn: $enabled) {
                HStack(spacing: LAASpace.s8 * LAAType.platformScale) {
                    LAASymbol("sparkle.magnifyingglass")
                        .foregroundStyle(LAAColor.link)
                        .frame(minWidth: 24 * LAAType.platformScale)
                        .accessibilityHidden(true)
                    Text(verbatim: LAASearchCopy.systemIndexing)
                        .laaTextStyle(.body)
                        .foregroundStyle(LAAColor.text)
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
