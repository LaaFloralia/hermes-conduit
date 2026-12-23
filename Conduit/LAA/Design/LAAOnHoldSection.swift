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
/// model pickers (Claude API On Hold in Usage; OpenCode Go On Hold in Model
/// Selection since 2026-12-18 and removed from Usage On Hold on 2026-12-20;
/// DeepInfra and Fireworks DS1214 active; Refuseless API / DS1214 Abliterated
/// active in manual Session and Monet(無検閲) pickers).
enum LAAOnHoldPolicy {
    /// Usage card provider IDs placed inside the bottom collapsed `On Hold` section.
    static let heldUsageProviders: Set<String> = [
        "claude-api",
    ]

    static func isHeldUsageProvider(_ provider: String) -> Bool {
        heldUsageProviders.contains(provider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// True when a Chat or Session model choice belongs in the bottom collapsed
    /// `On Hold` disclosure (OpenCode Go since 2026-12-18, legacy non-Pi Codex, or retired Refuseless routes).
    static func isHeldModel(
        explicitFlag: Bool? = nil,
        provider: String?,
        model: String?,
        harness: LAAHarness? = nil
    ) -> Bool {
        let cleanProvider = (provider ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "custom:", with: "")
        let normalizedModel = model.map(LAAModelFilter.normalizeKey) ?? ""

        // Retired DSH Refuseless and On Hold OpenCode Go routes stay in On Hold (owner, 2026-12-18).
        if cleanProvider == "dsh-refuseless"
            || cleanProvider == "pi-opencode-go"
            || cleanProvider == "opencode-go"
            || cleanProvider == "dsh"
            || cleanProvider == "laa-dsh" {
            return true
        }

        // Active ChatGPT Pro (Pi), DeepInfra direct (pi-deepinfra), Fireworks Nexus (pi-fireworks),
        // Colab Pi, OpenCode Free, and Refuseless API (DS1214 Abliterated) routes are never On Hold.
        if cleanProvider == "pi"
            || cleanProvider == "pi-deepinfra"
            || cleanProvider == "deepinfra"
            || cleanProvider == "pi-fireworks"
            || cleanProvider == "fireworks"
            || cleanProvider == "opencode-free"
            || cleanProvider == "laa-monet-uncensored"
            || cleanProvider == "pi-colab-llm"
            || cleanProvider == "pi-refuseless"
            || normalizedModel.hasPrefix("laa-colab-open-llm")
            || normalizedModel.hasPrefix("colab-")
            || normalizedModel == "deepseek-v4-1-flash-1214"
            || normalizedModel == "deepseek-v4p1-flash-1214"
            || normalizedModel == "deepseek-v4p1-flash-1214-ultrafast"
            || normalizedModel == "deepseek-v4-1-flash-free"
            || normalizedModel == "deepseek-v4-1-flash-abliterated"
            || normalizedModel == "deepseek-v4-1-flash-abliterated-fast" {
            return false
        }
        if let explicitFlag {
            return explicitFlag
        }

        // Held providers: legacy direct codex, retired DSH Refuseless route.
        if harness?.kind == .dshOrchestrator
            || [
                "codex",
                "openai-codex",
            ].contains(cleanProvider) {
            return true
        }

        if cleanProvider == "laa-pi" {
            if normalizedModel.hasPrefix("kimi-k3-1-pro-abliterated")
                || normalizedModel == "deepseek-v4-1-flash"
                || normalizedModel == "deepseek-v4-1-flash-fast"
                || normalizedModel == "muse-ember-1-1"
                || normalizedModel == "minimax-m4" {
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
                    withAnimation(LAAGlassMotion.spring(.bar, reduceMotion: reduceMotion)) {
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
