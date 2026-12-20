#if LAA_BUILD
import Foundation

/// One question waiting for the owner on the Work hub's board. Board items are
/// records an agent posted through `laa-bridge decide`; session items are a
/// Paseo conversation's own pending question, answered through the existing
/// session decision endpoints.
struct LAADecision: Codable, Identifiable, Equatable {
    struct Option: Codable, Equatable {
        let label: String
        let detail: String?
        let recommended: Bool
        init(label: String, detail: String? = nil, recommended: Bool = false) {
            self.label = label; self.detail = detail; self.recommended = recommended
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            label = try c.decode(String.self, forKey: .label)
            detail = try c.decodeIfPresent(String.self, forKey: .detail)
            recommended = try c.decodeIfPresent(Bool.self, forKey: .recommended) ?? false
        }
        private enum CodingKeys: String, CodingKey { case label, detail, recommended }
    }
    struct Source: Codable, Equatable {
        let paseoAgentId: String?
        let sessionId: String?
        let name: String?
    }
    struct Answer: Codable, Equatable {
        let optionIndex: Int?
        let label: String
        let note: String?
        let answeredAt: String?
        /// "monet" when Monet answered a delegable item for the owner (stage 3); nil or "owner" otherwise.
        var answeredBy: String? = nil
        /// Monet's one-line reason, present with answeredBy == "monet".
        var reason: String? = nil
    }
    struct Delivery: Codable, Equatable {
        let state: String
        let attempts: Int?
        let deliveredAt: String?
        let error: String?
        /// The conversation was busy: the Bridge holds the answer and delivers
        /// it when that turn ends. Only a pending delivery carries it.
        var waiting: Bool? = nil
    }
    /// A picture the Bridge copied for this decision (D-17). `option` is the
    /// 0-based index into `options` (recommended-first); nil is a general
    /// picture shown under the summary.
    struct Image: Codable, Equatable, Hashable {
        let id: String
        let width: Int
        let height: Int
        let option: Int?
        init(id: String, width: Int, height: Int, option: Int? = nil) {
            self.id = id; self.width = width; self.height = height; self.option = option
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            width = max(0, try c.decodeIfPresent(Int.self, forKey: .width) ?? 0)
            height = max(0, try c.decodeIfPresent(Int.self, forKey: .height) ?? 0)
            option = try c.decodeIfPresent(Int.self, forKey: .option)
        }
        private enum CodingKeys: String, CodingKey { case id, width, height, option }
        /// Width over height; 4:3 when the record has no size.
        var aspect: CGFloat {
            guard width > 0, height > 0 else { return 4.0 / 3.0 }
            return CGFloat(width) / CGFloat(height)
        }
        /// Only an id the Bridge's route accepts is ever put into a path.
        static func validID(_ id: String) -> Bool {
            id.range(of: #"^img_[0-9a-f]{12}$"#, options: .regularExpression) != nil
        }
    }
    /// A followup stopped on this decision (Bridge `relatedFollowups`, read-only).
    struct RelatedFollowup: Codable, Equatable, Hashable {
        let id: String
        let title: String
        let status: String?
        init(id: String, title: String, status: String? = nil) {
            self.id = id; self.title = title; self.status = status
        }
    }
    enum Kind: String, Codable { case board, session }

    let kind: Kind
    let id: String
    let ref: String?
    let status: String
    let title: String
    let summary: String
    let options: [Option]
    let allowOther: Bool
    let impact: String?
    let deadline: String?
    let source: Source?
    let sourceRef: String?
    let createdAt: String?
    let category: String?
    /// Bridge audience ("owner" or "monet"); absent on an older Bridge.
    let audience: String?
    let answer: Answer?
    let delivery: Delivery?
    /// Session items only: the Bridge session that holds the native question.
    let sessionId: String?
    /// Pictures in the record's order; missing on older records.
    let images: [Image]
    /// The owner chose again after Monet answered (an overturn); false on older records.
    let overturned: Bool
    /// Monet's earlier answer, kept by the Bridge beside an overturn.
    let monetAnswer: Answer?
    /// Requests stopped until this is answered; empty on an older Bridge.
    let relatedFollowups: [RelatedFollowup]

    init(kind: Kind = .board, id: String, ref: String? = nil, status: String = "open", title: String, summary: String,
         options: [Option] = [], allowOther: Bool = true, impact: String? = nil, deadline: String? = nil,
         source: Source? = nil, sourceRef: String? = nil, createdAt: String? = nil,
         answer: Answer? = nil, delivery: Delivery? = nil, sessionId: String? = nil, category: String? = nil,
         audience: String? = nil,
         images: [Image] = [], overturned: Bool = false, monetAnswer: Answer? = nil,
         relatedFollowups: [RelatedFollowup] = []) {
        self.kind = kind; self.id = id; self.ref = ref; self.status = status; self.title = title; self.summary = summary
        self.options = options; self.allowOther = allowOther; self.impact = impact; self.deadline = deadline
        self.source = source; self.sourceRef = sourceRef; self.createdAt = createdAt
        self.answer = answer; self.delivery = delivery; self.sessionId = sessionId; self.category = category
        self.audience = audience
        self.images = images; self.overturned = overturned; self.monetAnswer = monetAnswer
        self.relatedFollowups = relatedFollowups
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // A record read from `GET /v1/decisions/:id` carries no kind.
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .board
        sessionId = try c.decodeIfPresent(String.self, forKey: .sessionId)
        if kind == .session {
            guard let sessionId else {
                throw DecodingError.keyNotFound(CodingKeys.sessionId, .init(codingPath: c.codingPath, debugDescription: "session item"))
            }
            id = sessionId
        } else {
            id = try c.decode(String.self, forKey: .id)
        }
        ref = try c.decodeIfPresent(String.self, forKey: .ref)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "open"
        title = try c.decode(String.self, forKey: .title)
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        // Board records are stored recommended-first; keep that promise on
        // the client too, so an older or hand-written record reads the same.
        let raw = try c.decodeIfPresent([Option].self, forKey: .options) ?? []
        let order = raw.indices.filter { raw[$0].recommended } + raw.indices.filter { !raw[$0].recommended }
        options = order.map { raw[$0] }
        allowOther = try c.decodeIfPresent(Bool.self, forKey: .allowOther) ?? true
        impact = try c.decodeIfPresent(String.self, forKey: .impact)
        deadline = try c.decodeIfPresent(String.self, forKey: .deadline)
        source = try c.decodeIfPresent(Source.self, forKey: .source)
        sourceRef = try c.decodeIfPresent(String.self, forKey: .sourceRef)
        createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt)
        category = try c.decodeIfPresent(String.self, forKey: .category)
        audience = try c.decodeIfPresent(String.self, forKey: .audience)
        answer = try c.decodeIfPresent(Answer.self, forKey: .answer)
        delivery = try c.decodeIfPresent(Delivery.self, forKey: .delivery)
        overturned = (try? c.decodeIfPresent(Bool.self, forKey: .overturned)) ?? false
        monetAnswer = try? c.decodeIfPresent(Answer.self, forKey: .monetAnswer)
        relatedFollowups = ((try? c.decodeIfPresent([RelatedFollowup].self, forKey: .relatedFollowups)) ?? [])
            .filter { !$0.id.isEmpty }
        // An image's option index follows its option through the reorder
        // above; an index the record does not have makes it a general picture.
        let moved = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element, $0.offset) })
        let stored = (try? c.decodeIfPresent([Image].self, forKey: .images)) ?? []
        images = stored.filter { Image.validID($0.id) }.map { image in
            .init(id: image.id, width: image.width, height: image.height, option: image.option.flatMap { moved[$0] })
        }
    }
    private enum CodingKeys: String, CodingKey {
        case kind, id, ref, status, title, summary, options, allowOther, impact, deadline, source, sourceRef
        case createdAt, category, audience, answer, delivery, sessionId, images, overturned, monetAnswer, relatedFollowups
    }

    /// General pictures, then each option's picture in option order: the
    /// order the full-screen viewer pages through.
    var viewerImages: [Image] {
        images.filter { $0.option == nil } + images.filter { $0.option != nil }.sorted { $0.option! < $1.option! }
    }
    var generalImages: [Image] { images.filter { $0.option == nil } }
    /// The first picture attached to an option.
    func image(forOption index: Int) -> Image? { images.first { $0.option == index } }

    var isMonetQueue: Bool { category == "delegable" || category == "unmarked" }
    /// Unsettled Monet-lane items never appear on the owner's board (phone or Mac),
    /// even when received from an older Bridge or restored from a cached snapshot.
    /// An explicit `audience` from the Bridge wins over `category`.
    var hidesFromOwnerBoard: Bool {
        let isMonet: Bool
        if let audience, !audience.isEmpty {
            isMonet = audience == "monet"
        } else {
            isMonet = isMonetQueue
        }
        return isMonet && !isSettled
    }
    var canOverturn: Bool { kind == .board && answer?.answeredBy == "monet" && !isGone }
    var recommended: Option? { options.first(where: \.recommended) }
    /// Monet answered it for the owner; the owner may still choose again (an overturn).
    var answeredByMonet: Bool { answer?.answeredBy == "monet" }
    var deliveryFailed: Bool { delivery?.state == "failed" }
    /// The asker is gone (archived, deleted, past its deadline) or the
    /// decision was withdrawn: it no longer belongs on the board.
    var isGone: Bool { status == "withdrawn" || delivery?.state == "gone" }
    /// Something the owner still has to do: an open question, or an answer
    /// that did not arrive. An answer on its way (waiting, pending) is shown
    /// quietly among the answered rows and never counted (2026-11-26).
    /// Monet's queue (delegable, unmarked) is Monet's to answer, not the owner's.
    var needsOwner: Bool { !isGone && !isMonetQueue && (answer == nil || deliveryFailed) }
    var countsTowardBadge: Bool {
        kind == .board && category == "owner" && status == "open"
    }

    /// The owner answered it (an older Bridge sends no `answeredBy`).
    var answeredByOwner: Bool { answer != nil && (answer?.answeredBy == nil || answer?.answeredBy == "owner") }
    /// Answered and done: nothing failed, nothing is still on its way, and the
    /// asker is still there. Only these go under 回答済み; a failed or pending
    /// delivery keeps its place on the board.
    var isSettled: Bool {
        kind == .board && answer != nil && !isGone && !deliveryFailed && delivery?.state != "pending"
    }
    /// The answer was recorded less than `window` ago. A record without a
    /// readable time is not shown, since its age cannot be told.
    func answered(within window: TimeInterval = LAADecisionSettled.window, now: Date = Date()) -> Bool {
        guard let date = LAAWorkFreshness.date(answer?.answeredAt) else { return false }
        return now.timeIntervalSince(date) < window
    }

    /// Answered, and the Bridge delivers it by itself once the conversation is free.
    var deliveryWaiting: Bool { delivery?.state == "pending" && delivery?.waiting == true }
    /// The board's original option order is recommended-first; the answer's
    /// optionIndex refers to the stored order, which is the same.
    func index(of option: Option) -> Int? { options.firstIndex(of: option) }

    /// `S5 · 会話名`, the name alone, or nil. Refs are filled in later by the
    /// Bridge, so a null ref must read naturally.
    var sourceLine: String? {
        // A session item's own name is its title; only its ref is extra.
        let name = kind == .session ? nil : source?.name?
            .replacingOccurrences(of: #"\s*｜\s*"#, with: " · ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = [kind == .session ? ref : sourceRef, name].compactMap { $0?.isEmpty == false ? $0 : nil }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// The board's 回答済み section: settled answers of the last 24 hours, closed
/// at first on the phone and the Mac.
enum LAADecisionSettled {
    static let window: TimeInterval = 24 * 60 * 60
    static let expandedByDefault = false
    /// The same English label as the board's other section (batch3, work-good).
    static var title: String { LAADecisionCopy.answeredSection }
    static let monetMark = "Monetの回答"
    static let overturnedMark = "社長が変更"

    /// The Bridge's settled rows within the window, then this device's own
    /// copies (just answered, or opened from a link) that the Bridge does not
    /// list yet; newest answer first. A link's record stays whatever its age
    /// while it is the one opened. Rows still on the board are left out.
    static func rows(board: [LAADecision], local: [LAADecision], linkedOnly: Set<String>,
                     onBoard: Set<String>, now: Date = Date()) -> [LAADecision] {
        var seen = onBoard
        let kept = (board + local).filter { item in
            guard seen.insert(item.id).inserted else { return false }
            return linkedOnly.contains(item.id) || (item.isSettled && item.answered(now: now))
        }
        return kept.enumerated().sorted { lhs, rhs in
            let a = LAAWorkFreshness.date(lhs.element.answer?.answeredAt) ?? .distantPast
            let b = LAAWorkFreshness.date(rhs.element.answer?.answeredAt) ?? .distantPast
            if a != b { return a > b }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }

    /// The row's quiet line: `Monetの回答 · <label>`, `社長が変更 · <label>`,
    /// or the label alone for the owner's own answer.
    static func mark(_ item: LAADecision) -> String? {
        if item.answeredByMonet { return monetMark }
        if item.overturned { return overturnedMark }
        return nil
    }
}

struct LAADecisionPage: Codable {
    let items: [LAADecision]
    let fetchedAt: String?
}

/// The answer endpoint's envelope.
struct LAADecisionAnswerResult: Codable {
    let decision: LAADecision
    var ownerBadgeCount: Int? = nil
}

enum LAADecisionOrder {
    /// The Bridge's order, applied again so a merged or cached list reads the
    /// same: failed delivery, then deadline (soonest first, none last), then
    /// newest.
    static func sorted(_ items: [LAADecision]) -> [LAADecision] {
        items.enumerated().sorted { lhs, rhs in
            let a = lhs.element, b = rhs.element
            if a.deliveryFailed != b.deliveryFailed { return a.deliveryFailed }
            let da = LAAWorkFreshness.date(a.deadline), db = LAAWorkFreshness.date(b.deadline)
            switch (da, db) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default: break
            }
            let ca = LAAWorkFreshness.date(a.createdAt) ?? .distantPast
            let cb = LAAWorkFreshness.date(b.createdAt) ?? .distantPast
            if ca != cb { return ca > cb }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }
}

enum LAADecisionDeadline {
    /// Relative Japanese text and whether it falls within 24 hours (or has passed).
    static func describe(_ value: String?, now: Date = Date()) -> (text: String, urgent: Bool)? {
        guard let date = LAAWorkFreshness.date(value) else { return nil }
        let seconds = date.timeIntervalSince(now)
        if seconds <= 0 { return ("期限を過ぎています", true) }
        let minutes = Int(seconds / 60)
        if minutes < 60 { return ("あと\(max(minutes, 1))分", true) }
        let hours = minutes / 60
        if hours < 24 { return ("あと\(hours)時間", true) }
        let days = hours / 24
        if days < 7 { return ("あと\(days)日", false) }
        return (LAADateText.string(date, .monthDay) + "まで", false)
    }
}

enum LAADecisionCopy {
    /// Section labels, in English like the sibling Work lists (Active, Recent).
    static let openSection = "Open"
    static let answeredSection = "Answered"
    static let monetPendingNotice = "Monet担当（自動対応待ち）"
    static let recommended = "推奨"
    static let otherTitle = "選択肢以外で答える"
    static let notDelivered = "届いていません"
    /// Why a decision left the board on its own.
    static func gone(_ item: LAADecision) -> String {
        if item.status == "withdrawn" {
            return "この判断は取り下げられたため、一覧から外しました。"
        }
        switch item.delivery?.error {
        case "owner_dismissed":
            return "この判断を一覧から外しました。回答は記録に残っています。"
        case "invalid_target":
            return "依頼元の宛先IDが無効だったため、この判断を一覧から外しました。回答は記録に残っています。"
        default:
            return "依頼元の会話がもうないため、この判断は一覧から外しました。回答は記録に残っています。"
        }
    }
    /// An answer held for a busy conversation; nothing for the owner to do.
    static let waiting = "会話が空き次第、自動で届けます"
    static let waitingDetail = "回答は保存済みです。依頼元の会話が処理中のため、届け直す必要はありません。"
    static let pendingDetail = "回答は保存済みです。配達結果を確認しています。"
    /// What a pending delivery tells the owner.
    static func pending(_ item: LAADecision) -> String { item.deliveryWaiting ? waitingDetail : pendingDetail }
    /// The one line an answered decision shows, with the time it went back.
    static let replied = "返答済み"
    /// The same line when the answer was stored, not delivered.
    static let recorded = "記録済み"
    static let empty = "No Pending Decisions"
    static let imagesAttached = "画像あり"
    static let unsupported = "Macのアップデート待ち"
    static let unsupportedDetail = "判断ボードを使うには、MacのLAAアプリを最新にしてください。"

    /// VoiceOver: 「判断、<title>、推奨 <label>」.
    static func accessibilityLabel(_ item: LAADecision, now: Date = Date()) -> String {
        var parts = ["判断"]
        if item.kind == .board, let ref = LAAWorkRef.display(item.ref) { parts.append(ref) }
        parts.append(item.title)
        if let mark = LAADecisionSettled.mark(item) { parts.append(mark) }
        if let answer = item.answer {
            parts.append("回答 \(answer.label)")
            if item.answeredByMonet, let reason = answer.reason, !reason.isEmpty { parts.append(reason) }
        } else if let label = item.recommended?.label {
            parts.append("推奨 \(label)")
        }
        if item.deliveryFailed { parts.append(notDelivered) }
        if item.deliveryWaiting { parts.append(waiting) }
        if !item.images.isEmpty { parts.append(imagesAttached) }
        if let deadline = LAADecisionDeadline.describe(item.deadline, now: now) { parts.append(deadline.text) }
        if let source = item.sourceLine { parts.append(source) }
        return parts.joined(separator: "、")
    }

    /// Why a delivery failed, in the owner's words. Codes come from the Bridge.
    static func deliveryError(_ code: String?) -> String {
        switch code {
        case "session_busy": return "依頼元の会話が処理中です。回答は保存済みです。"
        case "session_stopped": return "依頼元の会話は停止しています。再開してから届け直してください。"
        case "engine_draining": return "Workエンジンが再起動準備中です。完了後に自動で届けます。"
        case "delegation_unavailable": return "Workの実行経路に接続できませんでした。少し待ってから届け直してください。"
        case "delegation_busy": return "Workの実行経路が混み合っています。少し待ってから届け直してください。"
        case "delegation_failed": return "Workの実行経路で配達に失敗しました。"
        case "agent_archived": return "依頼元の会話はアーカイブされています。"
        case "pending_decision_requires_reply": return "依頼元の会話が別の確認を待っています。その確認に答えてから届け直してください。"
        case "paseo_unavailable": return LAABridgeError.response(status: 503, code: "paseo_unavailable").japaneseText
        case "delivery_unconfirmed": return "送りましたが、会話が再開したことを確認できませんでした。"
        case "not_found": return "依頼元の会話が見つかりません。"
        case "invalid_target": return "依頼元の宛先IDが無効なため、届けられませんでした。"
        case "owner_dismissed": return "一覧から外しました。回答は記録に残っています。"
        case "delivery_wait_expired": return "依頼元の会話が長く処理中のままで、届けられませんでした。"
        default: return "依頼元の会話へ届けられませんでした。"
        }
    }

    /// The longest free answer the Bridge takes, in Unicode code points
    /// (bridge/src/decisions/store.mjs ANSWER_NOTE_LIMIT).
    static let noteLimit = 8000
    /// The count starts to show this close to the limit.
    static let noteCountFrom = 7600

    static func noteLength(_ note: String) -> Int { note.unicodeScalars.count }

    /// Under the field: the room left near the limit, the excess past it, else nil.
    static func noteCount(_ note: String) -> (text: String, over: Bool)? {
        let length = noteLength(note)
        guard length >= noteCountFrom else { return nil }
        if length > noteLimit { return ("\(length - noteLimit)字多すぎます（\(noteLimit)字まで）", true) }
        return ("残り\(noteLimit - length)字", false)
    }

    /// Why an answer was not taken. A refusal (4xx) is about the answer, never
    /// the connection (owner, 2026-11-23: a 1,000-character answer read as
    /// "Macと接続できない"): the Bridge's own sentence when it wrote one, and
    /// the typed answer stays in the field to send again.
    static func answerError(_ error: Error) -> String {
        if let error = error as? LAABridgeHTTPError {
            switch error.code {
            case "decision_closed": return "この判断はすでに回答済みか、取り下げられています。"
            case "not_found", "decision_not_found": return "この判断は見つかりません。取り下げられた可能性があります。"
            case "decision_note_too_long":
                return japanese(error.message) ?? "回答は\(noteLimit)文字以内で入力してください。"
            default:
                guard (400..<500).contains(error.status), !LAAWorkHTTP.outcomeUnknown(error),
                      ![401, 403, 404, 409, 410, 429].contains(error.status) else { return LAAWorkHTTP.message(error) }
                if let sentence = japanese(error.message) { return sentence }
                if (error.message ?? "").localizedCaseInsensitiveContains("note") {
                    return "回答が長すぎるか、使えない文字が含まれています。短くしてから送ってください。"
                }
                return "回答を受け付けられませんでした。内容を確認して送り直してください。"
            }
        }
        if let error = error as? LAABridgeError { return error.japaneseText }
        return "送信の結果を確認できません。読み直してください。"
    }

    /// The Bridge's message when it is written for the owner (Japanese).
    private static func japanese(_ message: String?) -> String? {
        guard let message = message?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty,
              message.unicodeScalars.contains(where: { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) })
        else { return nil }
        return message
    }
}
#endif
