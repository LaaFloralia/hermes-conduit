#if LAA_BUILD
import LAAKit
import SwiftUI

/// Single source of truth for the collapsible held/cancelling section label
/// shared by Usage and Chat/Session model pickers.
/// Swap `"On Hold"` <-> `"Paused"` here as a 1-line edit if owner prefers.
enum LAAHeldServicesCopy {
    static let sectionTitle = "On Hold"
}

/// Canonical held-service classification shared across Usage and Chat/Session
/// model pickers (OpenCode, Refuseless, GPT — pending cancellation).
/// Active local (Mac mini `pi-local`) and Colab (`pi-colab-llm`) Pi tiers are
/// never classified as On Hold.
enum LAAOnHoldPolicy {
    /// Usage card provider IDs placed inside the bottom collapsed `On Hold` section.
    static let heldUsageProviders: Set<String> = [
        "codex",
        "opencode-go",
        "claude-api",
        "refuseless",
    ]

    static func isHeldUsageProvider(_ provider: String) -> Bool {
        heldUsageProviders.contains(provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// True when a Chat or Session model choice belongs in the bottom collapsed
    /// `On Hold` disclosure (OpenCode, Refuseless, or GPT).
    static func isHeldModel(
        explicitFlag: Bool? = nil,
        provider: String?,
        model: String?,
        harness: LAAHarness? = nil
    ) -> Bool {
        if let explicitFlag {
            return explicitFlag
        }
        let cleanProvider = (provider ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "custom:", with: "")
        let normalizedModel = model.map(LAAModelFilter.normalizeKey) ?? ""

        // Active Mac mini local (regular + uncensored) & Colab Pi routes are never On Hold.
        if cleanProvider == "pi-local"
            || cleanProvider == "local"
            || cleanProvider == "laa-monet-uncensored"
            || cleanProvider == "pi-colab-llm"
            || normalizedModel.hasPrefix("laa-colab-open-llm")
            || normalizedModel.hasPrefix("colab-")
            || normalizedModel.hasPrefix("qwen3-5:")
            || normalizedModel.hasPrefix("qwen3-5-abliterated")
            || normalizedModel.hasPrefix("local-qwen3-5") {
            return false
        }

        // Held providers: ChatGPT subscription (pi/codex), OpenCode Go, legacy Refuseless.
        if harness?.kind == .dshOrchestrator
            || [
                "pi",
                "codex",
                "openai-codex",
                "pi-opencode-go",
                "opencode-go",
                "dsh",
                "laa-dsh",
                "pi-refuseless",
                "dsh-refuseless",
            ].contains(cleanProvider) {
            return true
        }

        // Chat `laa-pi` hosts both active (API, local, Colab) and held (GPT, OpenCode, Refuseless) models.
        if cleanProvider == "laa-pi" {
            if normalizedModel.hasPrefix("gpt-6")
                || normalizedModel.hasPrefix("gpt-5")
                || normalizedModel == "deepseek-v4-1-flash"
                || normalizedModel == "minimax-m4"
                || normalizedModel.hasPrefix("kimi-k3-1-pro-abliterated")
                || normalizedModel.hasPrefix("deepseek-v4-1-flash-abliterated") {
                return true
            }
        }
        return false
    }
}

/// Editorial disclosure header used at the bottom of Usage and model pickers:
/// concise label, count, and rotating chevron, collapsed by default.
struct LAAOnHoldDisclosureRow: View {
    let count: Int
    @Binding var isExpanded: Bool
    let accessibilityIdentifier: String
    var showTopDivider: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if showTopDivider {
                Rectangle()
                    .fill(LAAColor.separator)
                    .frame(height: 1)
                    .padding(.bottom, LAASpacing.x2)
            }
            Button {
                if reduceMotion {
                    isExpanded.toggle()
                } else {
                    withAnimation(.smooth(duration: 0.25)) {
                        isExpanded.toggle()
                    }
                }
            } label: {
                HStack(spacing: LAASpacing.x2) {
                    Text(verbatim: LAAHeldServicesCopy.sectionTitle)
                        .laaTextStyle(.secondary)
                        .fontWeight(.medium)
                        .foregroundStyle(LAAColor.secondaryText)
                    Spacer(minLength: LAASpacing.x2)
                    Text(verbatim: "\(count)")
                        .laaTextStyle(.note)
                        .monospacedDigit()
                        .foregroundStyle(LAAColor.secondaryText)
                    Image(systemName: "chevron.down")
                        .laaTextStyle(.note)
                        .fontWeight(.semibold)
                        .foregroundStyle(LAAColor.secondaryText)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: LAASpacing.minimumTouchTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: LAAHeldServicesCopy.sectionTitle))
            .accessibilityValue(Text(verbatim: "\(count), \(isExpanded ? LAACopy.Usage.expanded : LAACopy.Usage.collapsed)"))
            .accessibilityIdentifier(accessibilityIdentifier)
        }
    }
}
#endif
