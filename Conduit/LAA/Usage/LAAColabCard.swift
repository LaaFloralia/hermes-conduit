#if LAA_BUILD
import SwiftUI
import LAAKit

enum LAAColabTone: Equatable {
    case active, caution, critical, muted
}

/// Unified Colab display combining live Haru runtime state (`provider.colab.status`)
/// with standard Usage CU meter bars across Ultra accounts and Haru's monthly CU cap.
struct LAAColabDisplay: Equatable {
    let connection: String
    let tone: LAAColabTone
    let runtime: String?
    let usage: String?
    let windows: [LAAUsageCardWindow]

    init?(items: [LAAUsageItem], now: Date) {
        guard let item = items.first(where: {
            $0.id == "provider.colab.status" && $0.kind == "status" && $0.source == "bridge-haru"
        }) else { return nil }

        let accountMeters = Self.accountColabWindows(in: items, now: now)

        guard item.availability == "available", !LAAUsageFreshness.isStale(item, at: now),
              let detail = item.detail, let state = detail.status else {
            connection = LAAWidgetUsageBuilder.notFetched
            tone = .muted
            runtime = nil
            usage = nil
            windows = accountMeters + [
                LAAUsageCardWindow(id: "colab.haru", label: "Haru 月次枠", remainingPercent: nil, resetsAt: nil)
            ]
            return
        }

        switch state {
        case "ready" where item.value == 1:
            connection = "接続中"
            tone = .active
        case "starting":
            connection = "準備中"
            tone = .caution
        case "stopped":
            connection = "停止中"
            tone = .muted
        case "expired":
            connection = "接続期限切れ"
            tone = .caution
        case "failed":
            connection = "起動失敗"
            tone = .critical
        case "cu_cap":
            connection = "CU上限"
            tone = .critical
        default:
            connection = LAAWidgetUsageBuilder.notFetched
            tone = .muted
        }

        let model = ["haru-122b": "Haru 122B", "haru-4b": "Haru 4B"][detail.haruModel ?? ""]
        let gpu = ["A100": "A100", "L4": "L4"][detail.gpu ?? ""]
        let account = ["ultra1": "Ultra 1", "ultra2": "Ultra 2"][detail.activeAccount ?? ""]
        runtime = state == "starting" || (state == "ready" && item.value == 1)
            ? [model ?? "Haru", gpu, account].compactMap { $0 }.joined(separator: " · ") : nil

        let haruWindow: LAAUsageCardWindow
        if let used = detail.monthCU, let cap = detail.monthlyCapCU,
           used.isFinite, used >= 0, cap.isFinite, cap > 0 {
            let locale = Locale(identifier: "ja_JP")
            let amount = used.formatted(.number.locale(locale).precision(.fractionLength(1)))
            let capText = cap.formatted(.number.locale(locale))
            usage = "Haru 今月の概算 \(amount) / \(capText) CU"
            let remaining = max(0, cap - used)
            let remainingPercent = min(100, max(0, (remaining / cap) * 100))
            haruWindow = LAAUsageCardWindow(
                id: "colab.haru",
                label: "Haru 月次枠",
                remainingPercent: remainingPercent,
                resetsAt: nil,
                note: "使用 \(amount) / \(capText) CU"
            )
        } else {
            usage = nil
            haruWindow = LAAUsageCardWindow(
                id: "colab.haru",
                label: "Haru 月次枠",
                remainingPercent: nil,
                resetsAt: nil
            )
        }

        windows = accountMeters + [haruWindow]
    }

    private static func accountColabWindows(in items: [LAAUsageItem], now: Date) -> [LAAUsageCardWindow] {
        let seats = ([1] + LAAUsageCardModel.additionalBenefitSeats(items))
        return seats.compactMap { seat -> LAAUsageCardWindow? in
            let group = LAAWidgetUsageBuilder.benefitsGroup(seat: seat)
            guard let item = items.first(where: {
                $0.id == "provider.\(group).colab" && $0.source == "codexbar-usage-proxy"
            }) else { return nil }
            let label = seat == 1 ? "Ultra 1 CU" : "Ultra \(seat) CU"
            let lapsed = item.isExpired(now: now)
            let value = lapsed ? nil : item.availableValue
            let cap = item.detail?.grantedAmount ?? LAAUsageCardModel.benefitMonthlyMax["colab"] ?? 2_000
            let unit = item.detail?.creditUnit ?? item.unit
            let amountText = LAAUsageValueText.text(value, unit: unit)
            let fraction = LAAUsageMeterRule.grantFraction(remaining: value, granted: cap)
            let stale = amountText != nil && LAAUsageCardModel.isStaleReading(item, now: now)
            var noteParts: [String] = []
            if let remaining = value, cap > 0,
               let capText = LAAUsageValueText.text(cap, unit: unit) {
                let pct = min(100, max(0, (remaining / cap) * 100))
                noteParts.append("\(LAAEmployeeUsageText.percent(pct)) · 上限 \(capText)")
            }
            if stale, let age = LAAUsageCardModel.fetched(item, now: now) {
                noteParts.append("\(LAACopy.Usage.stale) · \(age)")
            }
            if amountText == nil {
                if lapsed {
                    noteParts.append(LAACopy.Usage.lapsed)
                } else if let hint = LAAUsageCardModel.unreadHint(item) {
                    noteParts.append(hint)
                }
            }
            return LAAUsageCardWindow(
                id: "colab.ultra\(seat)",
                label: label,
                remainingPercent: nil,
                resetsAt: nil,
                amount: amountText,
                amountFraction: amountText == nil ? nil : fraction,
                note: noteParts.isEmpty ? nil : noteParts.joined(separator: " · "),
                isStale: stale,
                unreadLabel: amountText == nil && !lapsed ? LAAUsageCardModel.unreadLabel(item) : nil
            )
        }
    }
}

/// Colab unified into the standard Usage meter card (`LAAUsageProviderCard` +
/// `LAAUsageWindowGrid`) with CU bars and an active runtime status badge.
struct LAAColabCard: View {
    let display: LAAColabDisplay
    let now: Date
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        LAAUsageProviderCard(
            provider: "colab",
            name: "Colab",
            windows: display.windows,
            note: typeSize.isAccessibilitySize ? nil : display.runtime,
            now: now
        ) {
            statusBadge
        } extra: {
            if typeSize.isAccessibilitySize, let runtime = display.runtime {
                Text(verbatim: runtime)
                    .laaTextStyle(.note)
                    .foregroundStyle(LAAColor.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var statusBadge: some View {
        HStack(spacing: LAASpace.s4) {
            Circle().fill(statusColor).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(verbatim: display.connection)
                .laaTextStyle(.note)
                .fontWeight(.medium)
                .foregroundStyle(statusColor)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("laa.usage.colab.status")
    }

    private var statusColor: Color {
        switch display.tone {
        case .active: LAAColor.link
        case .caution: LAAColor.caution
        case .critical: LAAColor.critical
        case .muted: LAAColor.secondaryText
        }
    }
}
#endif
