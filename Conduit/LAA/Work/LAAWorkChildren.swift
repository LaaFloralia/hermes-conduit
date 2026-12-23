#if LAA_BUILD
import Foundation

/// A Work Session's children (sessions whose `parentId` is this one) for the
/// working pill and the inline subagent cards: one card per spawn batch, set
/// in the transcript after the message it followed.
enum LAAWorkChildren {
    /// Children started within this many seconds of one another are one batch.
    static let batchWindow: TimeInterval = 120

    static func child(_ session: LAAWorkSession, options: LAAWorkSessionOptions?) -> LAAWorkingChild {
        let state: LAAWorkingChild.State
        let label: String
        if session.isArchived {
            // An archived child is finished whatever stale phase it still carries.
            let failed = session.phase == "error"
            state = failed ? .failed : .done
            label = failed ? LAAWorkPresentation.phase("error") : LAAWorkPresentation.phase("closed")
        } else {
            switch session.phase {
            case "running": state = .running
            case "created", "awaiting_review", "idle": state = .waiting
            case "awaiting_decision", "stop_unconfirmed": state = .attention
            case "error": state = .failed
            default: state = .done
            }
            label = LAAWorkPresentation.phase(session.phase)
        }
        let asked = LAAWorkSessionStyle.asked(session)
        let observedModel = session.observed?.model
        let modelName = LAAWorkSessionStyle.modelName(
            observedModel,
            provider: session.observed?.provider ?? session.requested?.provider,
            options: options
        ) ?? LAAWorkSessionStyle.modelName(
            asked.model,
            provider: session.requested?.provider,
            options: options
        )
        let model = LAAWorkSessionStyle.appliedModel(session, options: options)
            ?? [modelName, LAAWorkSessionStyle.effort(session.observed?.effort ?? asked.effort)]
                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return LAAWorkingChild(
            id: session.id,
            title: session.name,
            state: state,
            meta: model.isEmpty ? nil : model,
            preview: nil,
            startedAt: state == .running ? date(session.createdAt) : nil,
            resolvable: true,
            label: label
        )
    }

    /// Children in spawn order, cut where more than `batchWindow` passed.
    static func batches(_ children: [LAAWorkSession]) -> [[LAAWorkSession]] {
        guard !children.isEmpty else { return [] }
        let ordered = children
            .map { (session: $0, ts: interval($0.createdAt)) }
            .sorted { $0.ts < $1.ts }
        var result: [[LAAWorkSession]] = []
        var previousTs: TimeInterval = 0
        for entry in ordered {
            if !result.isEmpty, entry.ts - previousTs <= batchWindow {
                result[result.count - 1].append(entry.session)
            } else {
                result.append([entry.session])
            }
            previousTs = entry.ts
        }
        return result
    }

    /// Where each batch sits: after the last message sent before it started
    /// (`nil`: before the first message shown).
    struct Placement: Equatable {
        let afterMessageID: String?
        let children: [LAAWorkSession]
        var id: String { children.first?.id ?? "" }
    }

    static func placements(_ children: [LAAWorkSession], messages: [LAAWorkConversationMessage]) -> [Placement] {
        guard !children.isEmpty else { return [] }
        let grouped = batches(children)
        let timedMessages: [(id: String, ts: TimeInterval)] = messages.compactMap { message in
            guard let stamp = message.timestamp else { return nil }
            return (id: message.id, ts: interval(stamp))
        }
        let fallbackID = messages.last?.id
        return grouped.map { batch in
            guard !timedMessages.isEmpty else {
                return Placement(afterMessageID: fallbackID, children: batch)
            }
            let start = interval(batch.first?.createdAt)
            var anchorID: String?
            for entry in timedMessages where entry.ts <= start {
                anchorID = entry.id
            }
            return Placement(afterMessageID: anchorID, children: batch)
        }
    }

    /// The running turn's start: the owner's last message.
    static func turnStart(_ messages: [LAAWorkConversationMessage]) -> Date? {
        messages.last { $0.role == "user" }.flatMap { $0.timestamp }.flatMap(date)
    }

    static func date(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        return MessageTimestampFormatter.date(from: raw)
    }

    private static func interval(_ raw: String?) -> TimeInterval {
        date(raw)?.timeIntervalSinceReferenceDate ?? 0
    }
}
#endif
