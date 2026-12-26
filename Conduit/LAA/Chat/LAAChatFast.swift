#if LAA_BUILD
import LAAKit
import SwiftUI

/// A chat whose model, effort and speed are fixed to a dedicated runtime (Muse 1
/// for contractor 薬用石鹸, restored 2026-12-07). Other employees cannot switch to it.
struct LAAChatFixedRuntime: Equatable {
    let model: String
    let provider: String
    let name: String
    let effort: String
    let speed: ModelSpeed
    let reason: String

    static let muse = LAAChatFixedRuntime(
        model: "muse", provider: "custom:laa-muse", name: "Muse", effort: "",
        speed: .normal, reason: "薬用石鹸はMuseで動きます。モデルは選べません。"
    )

    /// No seated Chat profile is fixed today: Dots (派遣社員) was retired from Hortensia
    /// (owner, 2026-12-14); ChatGPT.app reaches it directly through the local dots-bridge.
    static func of(profile: String) -> LAAChatFixedRuntime? { nil }
}

/// The Fast capsule's face, shared by Work's session row:
/// the bolt and its word on the same 36 pt glass as the model and effort.
struct LAAFastCapsuleLabel: View {
    let on: Bool
    var word = "Fast"
    var changing = false
    var pressable = true

    var body: some View {
        HStack(spacing: LAASpacing.x1) {
            if changing { Text(verbatim: "Changing").laaTextStyle(.note) }
            LAAMotionActionIcon(
                spec: LAAMotionActionSpec(kind: .fast, selected: on),
                size: LAAIconSize.inline * LAAType.platformScale
            )
            Text(verbatim: word)
        }
        .laaTextStyle(.secondary)
        .foregroundStyle(on ? LAAColor.link : LAAColor.secondaryText)
        .padding(.horizontal, LAASpacing.x3)
        .frame(minHeight: LAAButtonMetrics.chromeIcon.visual)
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .conduitGlassControl(cornerRadius: LAAButtonMetrics.chromeIcon.visual / 2,
                             tint: pressable ? LAAColor.link.opacity(0.06) : .clear,
                             interactive: pressable)
    }
}

#endif
