#if LAA_BUILD
import SwiftUI
import LAAKit

struct LAAColabDisplay {
    let connection: String
    let runtime: String?
    let usage: String?

    init?(items: [LAAUsageItem], now: Date) {
        guard let item = items.first(where: {
            $0.id == "provider.colab.status" && $0.kind == "status" && $0.source == "bridge-haru"
        }) else { return nil }
        guard item.availability == "available", !LAAUsageFreshness.isStale(item, at: now),
              let detail = item.detail, let state = detail.status else {
            connection = "未取得"
            runtime = nil
            usage = nil
            return
        }
        switch state {
        case "ready" where item.value == 1: connection = "接続中"
        case "starting": connection = "準備中"
        case "stopped": connection = "停止中"
        case "expired": connection = "接続期限切れ"
        case "failed": connection = "起動失敗"
        case "cu_cap": connection = "CU上限"
        default: connection = "未取得"
        }
        let model = ["haru-122b": "Haru 122B", "haru-4b": "Haru 4B"][detail.haruModel ?? ""]
        let gpu = ["A100": "A100", "L4": "L4"][detail.gpu ?? ""]
        let account = ["ultra1": "Ultra 1", "ultra2": "Ultra 2"][detail.activeAccount ?? ""]
        runtime = state == "starting" || (state == "ready" && item.value == 1)
            ? [model ?? "Haru", gpu, account].compactMap { $0 }.joined(separator: " · ") : nil
        if let used = detail.monthCU, let cap = detail.monthlyCapCU, used.isFinite, used >= 0, cap.isFinite, cap > 0 {
            let amount = used.formatted(.number.precision(.fractionLength(1)))
            usage = "Haru 今月の概算 \(amount) / \(cap.formatted(.number)) CU"
        } else {
            usage = nil
        }
    }
}

struct LAAColabCard: View {
    let display: LAAColabDisplay

    var body: some View {
        let tokens = LAAComponentToken.ProviderCard.self
        VStack(alignment: .leading, spacing: tokens.gap) {
            HStack(alignment: .firstTextBaseline, spacing: LAASpace.s8) {
                Text(verbatim: "Colab")
                    .laaFont(tokens.headerName, weight: .medium)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: LAASpace.s4)
                Text(verbatim: display.connection)
                    .laaFont(tokens.windowValue, weight: .medium)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let runtime = display.runtime {
                Text(verbatim: runtime).laaFont(tokens.windowLabel)
            }
            if let usage = display.usage {
                Text(verbatim: usage).laaFont(tokens.windowLabel).monospacedDigit()
                    .foregroundStyle(LAAColor.secondaryText)
            }
        }
        .foregroundStyle(LAAColor.text)
        .padding(tokens.padding)
        .background(LAAColor.surface, in: RoundedRectangle(cornerRadius: tokens.radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: tokens.radius, style: .continuous)
                .strokeBorder(LAAColor.separator, lineWidth: tokens.outline)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("laa.usage.card.colab")
    }
}
#endif
