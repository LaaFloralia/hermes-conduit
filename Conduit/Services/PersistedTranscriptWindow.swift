import Foundation

extension ChatMessage {
    /// Hermes' `display_kind` for a notice the runtime put in the chat.
    static let internalNotificationDisplayKind = "internal_notification"

    /// A cron job's report shown in the chat: a system card, never the
    /// owner's words, drawn folded with the reports beside it.
    var isCronReport: Bool {
        role == .system
            && displayKind == Self.internalNotificationDisplayKind
            && MessageNormalizer.isCronReportNote(content)
    }
}

/// Bounded persisted-history hydration for the active conversation, mirroring
/// Hermes Desktop's transcript window: `session.resume` stays compact and the
/// persisted transcript arrives as tail-anchored pages of
/// `GET /api/sessions/{id}/messages` instead of one unbounded payload.
enum PersistedTranscriptPagination {
    /// Small tail pages keep tool-heavy employee chats inexpensive to reopen.
    /// Older rows stay available through explicit backfill.
    static let pageSize = 40

    /// LAA Chat can extend the initial 40 rows to 120 after layout, with one
    /// optional request. Keep these budgets separate from foreground checks,
    /// delivery verification and manual pagination.
    static let recentHistoryExtraRows = 80
    static let recentHistoryMaxResponseBytes = 512 * 1024
    static let recentHistoryTimeoutMilliseconds = 1_500

    static func recentHistoryLimit(coveredRows: Int, heldRows: Int, cap: Int) -> Int {
        min(recentHistoryExtraRows, max(0, cap - max(coveredRows, heldRows)))
    }

    /// Most transcript rows held for display at once: the live transcript
    /// plus any detached earlier history. Older rows beyond it stay on the
    /// server and come back through backfill.
    static let maxHeldRows = 200

    /// Live rows kept when backfill first passes `maxHeldRows` and the
    /// loaded history detaches from the live transcript.
    static let liveTailKeep = 80

    /// Query for one tail-anchored page. The backend measures `offset` back
    /// from the NEWEST persisted row and still returns the selected page in
    /// chronological order. `include_compacted=true` keeps compaction-
    /// preserved display rows reachable; without them the transcript
    /// silently ends at the compaction boundary. `inline_images=false`
    /// leaves out the copy of every picture Hermes stores inside a message
    /// (#652: 16 MB for one chat), writing an `[image]` stand-in instead;
    /// a picture is fetched on its own when its bubble shows. A Hermes
    /// without the flag ignores it.
    static func tailQuery(offset: Int, limit: Int = PersistedTranscriptPagination.pageSize) -> String {
        "?limit=\(limit)&offset=\(offset)&order=latest&include_compacted=true&inline_images=false"
    }

    /// Extra pages an open reads, past the first, to reach the last
    /// exchange between the owner and the employee when the newest page
    /// holds only cron reports, system notices, and tool rows (D-25: Monet's
    /// chat opened to cards alone). Each holds `ownerTurnWalkPageSize` rows,
    /// so an open reads at most `pageSize + 8 * 120 = 1000` rows on demand.
    static let ownerTurnWalkPages = 8
    static let ownerTurnWalkPageSize = 120

    /// Legacy one-shot request: no paging parameters. Older Hermes builds
    /// answer it with the complete transcript, exactly as pre-pagination
    /// Conduit read them.
    static let legacyQuery = ""

    /// Pagination echo of one `/messages` response. Absent means the backend
    /// served the legacy one-shot full transcript.
    struct PageInfo: Equatable {
        let limit: Int?
        let offset: Int?
        let order: String?
        let returned: Int
        /// Rows actually present in the response — the offset bookkeeping
        /// source of truth. The echoed `returned` is retained for parity
        /// with the server's view but never trusted over the row array.
        let rawReturned: Int
        /// Set when a page walked past the first came back short or empty:
        /// the beginning of the conversation is held, whatever the total.
        var reachedOldest: Bool = false

        /// True only when the backend honored the tail-anchored contract by
        /// echoing the `order=latest` paging mode. Older dashboard builds
        /// that page from the OLDEST end also return a pagination object —
        /// without the order echo — so their echo must never be read as
        /// tail-truncation evidence.
        var honorsTailContract: Bool { order == "latest" }

        /// A full page means older history may still exist; a short (or
        /// empty) page means the beginning has been reached. Trusts the
        /// echoed `limit` as the backend's real page size — a lying echo
        /// only costs bounded extra no-op taps before a short or empty
        /// page retires the affordance.
        func mayHaveOlderRows(fetchedRowCount: Int) -> Bool {
            !reachedOldest && honorsTailContract && fetchedRowCount >= (limit ?? PersistedTranscriptPagination.pageSize)
        }
    }

    /// Parses the response's pagination echo. `rawRowCount` backs the
    /// `returned` field when a backend omits it — the row array itself is
    /// the direct evidence of how much was fetched.
    static func parse(_ payload: [String: Any], rawRowCount: Int) -> PageInfo? {
        guard let raw = payload["pagination"] as? [String: Any] else { return nil }
        let returned = Self.integerValue(raw["returned"])
        return PageInfo(
            limit: Self.integerValue(raw["limit"]),
            offset: Self.integerValue(raw["offset"]),
            order: raw["order"] as? String,
            returned: returned ?? rawRowCount,
            rawReturned: rawRowCount
        )
    }

    /// The app's one JSON integer reading: a JSON boolean is no count.
    private static func integerValue(_ value: Any?) -> Int? {
        AppState.integerValue(value)
    }
}

/// Forward-delta cursor for the persisted transcript tail. A gateway that
/// advertises the delta contract answers a tail read with `last_row_id`,
/// `transcript_revision` and `compaction_epoch`; a later read asks for rows
/// after `last_row_id` under the same revision and epoch. A gateway without
/// the contract ignores the extra query parameters and answers the ordinary
/// tail page, which the caller already handles.
struct PersistedTranscriptDeltaCursor: Codable, Equatable {
    let lastRowID: String
    let revision: String?
    let compactionEpoch: String?
    var hasMore: Bool = false
    var nextCursor: String? = nil

    /// A cached cursor is usable only with the exact durable tail that produced it.
    func anchors(_ id: String?) -> Bool {
        guard let id, let last = Int(lastRowID), last > 0, revision?.isEmpty == false else { return false }
        return id == lastRowID || id == "\(last).0"
    }
}

enum PersistedTranscriptDeltaOutcome: Equatable {
    /// Rows strictly after the cursor, in chronological order, and the
    /// cursor the response advanced to.
    case appended(rows: [ChatMessage], cursor: PersistedTranscriptDeltaCursor)
    /// The gateway could not serve a delta (compaction changed the epoch,
    /// the revision rotated, or it said `resync_required`): the caller must
    /// replace the tail with the bounded authoritative page.
    case resyncRequired
    /// The response carries no delta contract: treat it as the ordinary
    /// tail page.
    case unsupported
}

enum PersistedTranscriptDelta {
    /// Query for rows after `cursor`. Only sent when a cursor exists; a
    /// gateway without the delta contract ignores the extra parameters and
    /// answers the ordinary tail page.
    static func query(
        cursor: PersistedTranscriptDeltaCursor,
        limit: Int = PersistedTranscriptPagination.pageSize
    ) -> String {
        var parts = [
            "limit=\(limit)",
            "order=oldest",
            "include_compacted=true",
            "inline_images=false",
            "after_row_id=\(escape(cursor.lastRowID))",
        ]
        if let revision = cursor.revision, !revision.isEmpty {
            parts.append("since_revision=\(escape(revision))")
        }
        if let epoch = cursor.compactionEpoch, !epoch.isEmpty {
            parts.append("compaction_epoch=\(escape(epoch))")
        }
        return "?" + parts.joined(separator: "&")
    }

    /// The cursor a tail or delta response advances to, when it carries the
    /// delta contract (`last_row_id`). Nil for a gateway without it.
    static func cursor(from payload: [String: Any]) -> PersistedTranscriptDeltaCursor? {
        let nested = payload["transcript_cursor"] as? [String: Any]
        let fields = nested ?? payload
        func scalar(_ value: Any?) -> String? {
            if let number = value as? NSNumber, !AnyCodable.isBoolean(number),
               let id = Int(number.stringValue), id >= 0 { return String(id) }
            if let text = value as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text
            }
            return nil
        }
        guard let last = scalar(fields["last_row_id"]) else { return nil }
        let revision = fields["transcript_revision"] as? String
        let epoch = scalar(fields["compaction_epoch"])
        if nested != nil {
            guard let id = Int(last), id >= 0, revision?.isEmpty == false,
                  let epoch, let generation = Int(epoch), generation >= 0,
                  fields["has_more"] as? Bool != nil else { return nil }
        }
        return PersistedTranscriptDeltaCursor(
            lastRowID: last, revision: revision, compactionEpoch: epoch,
            hasMore: fields["has_more"] as? Bool ?? false, nextCursor: fields["next_cursor"] as? String
        )
    }

    /// Classifies a delta response against the cursor it was asked with.
    /// `rows` are the already-normalized rows of the response.
    static func outcome(
        payload: [String: Any],
        rows: [ChatMessage],
        cursor: PersistedTranscriptDeltaCursor
    ) -> PersistedTranscriptDeltaOutcome {
        if payload["resync_required"] as? Bool == true { return .resyncRequired }
        guard let next = Self.cursor(from: payload) else { return .unsupported }
        if let epoch = next.compactionEpoch, let previous = cursor.compactionEpoch, epoch != previous {
            return .resyncRequired
        }
        if payload["transcript_cursor"] != nil {
            // Hermes stamps a new revision on *every append*. Only an explicit
            // continuity verdict allows a changed revision to advance the cursor.
            guard payload["delta"] as? Bool == true, payload["resync_required"] as? Bool == false,
                  let oldID = Int(cursor.lastRowID), let newID = Int(next.lastRowID), newID >= oldID,
                  newID > oldID || next.revision == cursor.revision else { return .unsupported }
        } else if let revision = next.revision, let previous = cursor.revision, revision != previous {
            return .resyncRequired
        }
        return .appended(rows: rows, cursor: next)
    }

    /// Validate raw SQLite keys, not normalized display IDs (which may be
    /// rewritten or dropped). Never accept an overlapping or regressing page.
    static func validates(_ rows: [Any], after cursor: PersistedTranscriptDeltaCursor,
                          through next: PersistedTranscriptDeltaCursor) -> Bool {
        guard var previous = Int(cursor.lastRowID), let last = Int(next.lastRowID),
              rows.count <= PersistedTranscriptPagination.maxHeldRows else { return false }
        for row in rows {
            guard let raw = row as? [String: Any], let value = raw["id"],
                  !((value as? NSNumber).map(AnyCodable.isBoolean) ?? false),
                  let id = Int(String(describing: value)), id > previous, id <= last else { return false }
            previous = id
        }
        return previous == last
    }

    /// Replaces the tail of `held` with the bounded authoritative `page`
    /// after a `resync_required`: the held prefix before the first row the
    /// page overlaps stays, and everything from there on is the page. A page
    /// that overlaps nothing replaces the whole held transcript. Bounded to
    /// `cap` rows from the newest end.
    static func replacingTail(
        _ held: [ChatMessage],
        with page: [ChatMessage],
        cap: Int = PersistedTranscriptPagination.maxHeldRows
    ) -> [ChatMessage] {
        guard !page.isEmpty else { return held }
        let pageIDs = Set(page.map(\.id))
        let cut = held.firstIndex { pageIDs.contains($0.id) } ?? 0
        var merged = Array(held[..<cut])
        var seen = Set(merged.map(\.id))
        for row in page where seen.insert(row.id).inserted { merged.append(row) }
        if merged.count > cap { merged = Array(merged.suffix(cap)) }
        return merged
    }

    private static func escape(_ value: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return value.addingPercentEncoding(withAllowedCharacters: safe) ?? ""
    }
}

/// Identity-safe per-active-session state of the loaded persisted-transcript
/// window. One value describes "how much of this conversation's persisted
/// history is on screen and whether older pages remain" — the pagination
/// counterpart of the compact resume's runtime state, never mixed into it.
struct PersistedTranscriptWindowState: Equatable {
    /// Session ID the window was hydrated for (as requested). The resolved
    /// stored ID and the runtime ID are tracked separately because the
    /// endpoint may re-home a runtime alias and `session.resume` may answer
    /// with a fresh runtime ID.
    let requestedSessionID: String
    let profile: String
    let pageSize: Int
    /// Stored session ID the accepted hydration's `/messages` response
    /// echoed (`session_id`), when the backend supplied one — the durable
    /// identity of the persisted rows and the ID older-page requests
    /// continue against.
    var resolvedSessionID: String?
    /// Runtime session ID the same accepted `session.resume` returned —
    /// the identity `applyChatResume` made active.
    var runtimeSessionID: String?
    /// Number of newest persisted rows the local transcript already covers.
    /// Advances by the fetched row count of every page, which self-corrects
    /// the offset drift that live rows create under `order=latest` paging.
    /// Network coverage only — never used as evidence about what the visible
    /// transcript contains.
    var nextOffset: Int
    var canLoadEarlier: Bool
    // Identifies the specific in-flight request, including A → B → A with
    // the same IDs and offset. A replaced window must never accept its page.
    var earlierRequestID: UUID?
    var isLoadingEarlier: Bool { earlierRequestID != nil }
    /// The visible transcript starts with rows loaded through backfill.
    /// Explicit state because the reconnect graft must keep preserving that
    /// prefix across REPEATED reconciles, while the network coverage reset
    /// below erases the offset evidence after the first one. Set when a
    /// backfill prepends; kept by a reconcile that grafts onto the prefix;
    /// cleared when a refreshed tail is authoritative (no safe anchor).
    var hasBackfilledPrefix = false
    /// Proven persisted IDs retained by the automatic prefix, separate from
    /// the latest tail's ordering frontier. They are not unconfirmed sends.
    var recentHistoryDurableIDs: Set<String> = []
    /// Earlier history shown above the live transcript once backfill passed
    /// `maxHeldRows`: chronological, older than every live row (its newest
    /// rows are evicted first, so a gap can sit between it and the live
    /// rows), and never part of `messages`, so the offline copy, sends, streaming
    /// and reconcile only ever see the live suffix. Bounded by evicting its
    /// newest rows; cleared with the window, on send and on jump to latest.
    var detachedEarlier: [ChatMessage] = []

    /// Every session identity the accepted hydration/resume transaction
    /// vouched for together: the requested ID, the persisted stored ID, and
    /// the runtime ID. Trusted as one conversation because they arrived in
    /// the SAME accepted transaction after the transcript ownership
    /// validation — never reconstructed from a later catalog refresh, whose
    /// freshness must not gate backfill (the production no-op regression).
    var trustedSessionIDs: Set<String> {
        PersistedTranscriptWindow.normalizingSessionIDs([
            requestedSessionID, resolvedSessionID, runtimeSessionID
        ])
    }
}

/// A legacy one-shot transcript that exceeded the client's safe response
/// bound. Distinguished from the bridge's generic oversized-response error
/// so the transcript layer can surface the compatibility copy — an old
/// backend attempting the entire transcript — without that copy leaking
/// into unrelated oversized dashboard operations.
struct LegacyTranscriptOversizedError: LocalizedError {
    let limit: Int

    var errorDescription: String? {
        AppLocalization.string("This conversation is too large to load safely with this Hermes version. Update Hermes to enable paginated conversation history.")
    }
}

/// Pure algebra for older-page backfill: row merging, reconnect grafting,
/// tool-boundary reconstruction, and conversation-identity ownership.
enum PersistedTranscriptWindow {
    /// Whether a persisted-history window belongs to a conversation — the
    /// ONE identity rule shared by the backfill action, stale-response
    /// validation, the ChatView affordance, and the reconnect graft gate.
    ///
    /// Primary truth is explicit overlap between the window's
    /// transaction-captured IDs (`trustedSessionIDs`: requested + resolved
    /// stored + runtime) and the checked conversation's IDs. Catalog alias
    /// knowledge — pre-expanded by the caller into the alias sets — remains
    /// a secondary compatibility source, but its freshness is never
    /// required: a resume re-homes `activeSessionId` to the runtime ID long
    /// before (sometimes never before) the catalog learns the alias, and
    /// requiring it silently disabled "Load earlier messages".
    static func ownershipHolds(
        window: PersistedTranscriptWindowState,
        conversationSessionIds: Set<String>,
        profile: String,
        windowAliasIds: Set<String>,
        conversationAliasIds: Set<String>
    ) -> Bool {
        guard window.profile == profile else { return false }
        let windowIDs = window.trustedSessionIDs
        if !windowIDs.isDisjoint(with: conversationSessionIds) { return true }
        if !windowIDs.isDisjoint(with: conversationAliasIds) { return true }
        if !conversationSessionIds.isDisjoint(with: windowAliasIds) { return true }
        return false
    }

    /// Session-ID candidates reduced to a trusted identity set: nil and
    /// whitespace-only entries are dropped, everything else is kept as-is.
    /// One normalization rule for every identity set compared by
    /// `ownershipHolds`.
    static func normalizingSessionIDs(_ candidates: [String?]) -> Set<String> {
        var ids: Set<String> = []
        for candidate in candidates {
            guard let candidate,
                  !candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            ids.insert(candidate)
        }
        return ids
    }

    /// Keep delivery proof for rows actually retained by a refresh, without
    /// promoting old rows into the newest tail's ordering frontier.
    static func carryingRecentHistoryProof(
        from window: PersistedTranscriptWindowState?,
        held: [ChatMessage],
        previousTailIDs: Set<String>,
        refreshedTailIDs: Set<String>
    ) -> Set<String> {
        guard let recent = window?.recentHistoryDurableIDs, !recent.isEmpty else { return [] }
        return Set(held.suffix(PersistedTranscriptPagination.maxHeldRows).lazy.map(\.id).filter { id in
            !refreshedTailIDs.contains(id) && (recent.contains(id) || previousTailIDs.contains(id))
        })
    }

    /// Prepends an older page onto the loaded transcript, dropping rows the
    /// transcript already holds. Offset drift under `order=latest` paging
    /// (rows persisted while the conversation is open shift the origin) makes
    /// overlap normal, so pages are never assumed disjoint. Deduplication
    /// keys on the durable message identity — `ChatMessage.id`, which for
    /// persisted rows is the database row id carried by the payload — never
    /// on visible text. (Rows without any payload id would fall back to a
    /// positional identity and defeat dedup; unreachable with Hermes, whose
    /// persisted rows always carry their SQLite row id.)
    ///
    /// Only the strictly-older region of the page is prepended: everything
    /// from the first already-held row onward is either duplicate or
    /// newer-side content that arrived outside the window, and prepending
    /// the latter would land it ABOVE older held rows. Newer-side rows
    /// reach the transcript through the live projection and the reconcile
    /// tail graft instead.
    ///
    /// Returns nil when nothing would change: an empty transcript means the
    /// session was swapped or wiped mid-fetch (prepending would paint the
    /// older page as the whole conversation), and a page with no fresh rows
    /// must not publish a redundant transcript replacement.
    static func prepending(
        _ olderPage: [ChatMessage],
        onto existing: [ChatMessage]
    ) -> [ChatMessage]? {
        guard !existing.isEmpty, !olderPage.isEmpty else { return nil }
        let knownIDs = Set(existing.map { $0.id })
        let olderRegion: ArraySlice<ChatMessage>
        if let firstKnown = olderPage.firstIndex(where: { knownIDs.contains($0.id) }) {
            olderRegion = olderPage[..<firstKnown]
        } else {
            olderRegion = olderPage[...]
        }
        var freshIDs = knownIDs
        var fresh: [ChatMessage] = []
        fresh.reserveCapacity(olderRegion.count)
        for message in olderRegion where freshIDs.insert(message.id).inserted {
            fresh.append(message)
        }
        guard !fresh.isEmpty else { return nil }
        return fresh + existing
    }

    /// Re-anchors a refreshed tail onto a transcript with backfilled older
    /// pages. A re-reconciliation re-reads only the newest page; replacing
    /// the transcript with it outright would silently drop everything
    /// "Load earlier messages" already loaded. The refreshed tail's first
    /// row locates where it begins inside the previous transcript and the
    /// older prefix is kept. When no anchor is found (compaction rewrite,
    /// session identity change) the refreshed tail is authoritative.
    ///
    /// Returns whether the graft applied, so the caller can carry the
    /// backfilled-prefix fact into the refreshed window and keep preserving
    /// the prefix across repeated reconciles.
    static func grafting(
        refreshedTail: [ChatMessage],
        ontoBackfilled previous: [ChatMessage],
        window: PersistedTranscriptWindowState?
    ) -> (messages: [ChatMessage], grafted: Bool) {
        #if LAA_BUILD
        guard let window, window.hasBackfilledPrefix,
              !previous.isEmpty, !refreshedTail.isEmpty,
              let anchor = laaGraftAnchor(refreshedTail: refreshedTail, in: previous),
              anchor > 0 else {
            return (refreshedTail, false)
        }
        // A tail row an earlier merge moved up to its own time sits in the
        // prefix; the refreshed copy replaces it.
        let tailIDs = Set(refreshedTail.map(\.id))
        let prefix = previous[..<anchor].filter { !tailIDs.contains($0.id) }
        return (laaChronological(prefix + refreshedTail), true)
        #else
        guard let window, window.hasBackfilledPrefix,
              !previous.isEmpty, !refreshedTail.isEmpty,
              let first = refreshedTail.first,
              let anchor = previous.firstIndex(where: { $0.id == first.id }),
              anchor > 0 else {
            return (refreshedTail, false)
        }
        return (Array(previous[..<anchor]) + refreshedTail, true)
        #endif
    }

    /// Reconciles a tool call/result pair that a page boundary split apart.
    /// The initial tail and each older page are normalized independently, so
    /// when a call row is the last row of an older page and its result row
    /// is the first row of the already-held newer page, the call normalizes
    /// to an unanswered call card and the result to a standalone result card
    /// — one logical tool run rendered as two. Both sides carry the durable
    /// tool-call identity (`ToolActivity.id` = Hermes `tool_call_id`), so
    /// the result is folded back into its call card by ID, never by visible
    /// text, and the duplicate standalone card is dropped from the held
    /// prefix.
    ///
    /// Returns the adjusted older page and how many leading held messages
    /// were folded into it. The caller must only drop those held rows when
    /// the prepend actually publishes (an empty held side means the session
    /// was swapped mid-fetch and nothing may be dropped).
    static func reconcilingToolCallsAcrossBoundary(
        olderPage: [ChatMessage],
        held: [ChatMessage]
    ) -> (olderPage: [ChatMessage], foldedFromHeld: Int) {
        var adjusted = olderPage
        var folded = 0
        // Bounded by the loaded inputs, with no arbitrary pair ceiling — a
        // single assistant turn can carry any number of tool calls. Each
        // iteration consumes exactly one held row and stops at the first
        // held row that is not a foldable result, so the scan covers only
        // the contiguous boundary region (at most the held transcript's
        // length; call cards and their results are matched by durable ID,
        // never by position or name).
        while folded < held.count {
            let heldIndex = folded
            guard held[heldIndex].role == .tool,
                  let resultTool = held[heldIndex].tool,
                  resultTool.status == .complete,
                  let callID = resultTool.id, !callID.isEmpty,
                  let callIndex = adjusted.lastIndex(where: { message in
                      guard message.role == .tool, let tool = message.tool else { return false }
                      return tool.id == callID && (tool.output?.isEmpty ?? true)
                  }),
                  adjusted[callIndex].id != held[heldIndex].id else {
                break
            }
            adjusted[callIndex].tool?.output = resultTool.output
            adjusted[callIndex].tool?.status = .complete
            folded += 1
        }
        return (adjusted, folded)
    }

    /// Paginated-contract pages are deduplicated and grafted by durable row
    /// identity, so every row must carry one. Real Hermes persisted rows
    /// always carry their SQLite `id`; a page without durable identity means
    /// normalization would fall back to page-local positional IDs that
    /// cannot survive across pages — reject it before it can silently
    /// corrupt overlap dedup.
    nonisolated static func rowsHaveDurableIdentity(_ rows: [Any]) -> Bool {
        rows.allSatisfy { row in
            guard let dict = row as? [String: Any] else { return false }
            for key in ["id", "message_id"] {
                switch dict[key] {
                case let string as String where !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
                    return true
                case let number as NSNumber where number.doubleValue != 0:
                    // SQLite AUTOINCREMENT ids start at 1; zero is never a
                    // real persisted row id.
                    return true
                default:
                    continue
                }
            }
            return false
        }
    }

    // MARK: - Bounded display window

    /// Prepends an older page onto `held`: folds a tool call/result pair the
    /// page boundary split, then deduplicates by durable row identity. The
    /// same algebra the live transcript's backfill uses, so a page lands the
    /// same way on the live transcript and on detached history. Returns the
    /// new rows and how many of their leading rows came from the page, or
    /// nil when nothing would change.
    static func mergingOlderPage(
        _ page: [ChatMessage],
        onto held: [ChatMessage]
    ) -> (rows: [ChatMessage], pageCount: Int)? {
        guard !held.isEmpty, !page.isEmpty else { return nil }
        let (olderPage, folded) = reconcilingToolCallsAcrossBoundary(olderPage: page, held: held)
        if folded > 0 {
            let remaining = Array(held.dropFirst(folded))
            if remaining.isEmpty {
                // Every held row folded into the page: the folded page is
                // the whole transcript, never the unfolded duplicate.
                if !olderPage.isEmpty { return (olderPage, olderPage.count) }
            } else if let merged = prepending(olderPage, onto: remaining) {
                return landedPage(merged, pageCount: merged.count - remaining.count)
            }
        }
        guard let plain = prepending(page, onto: held) else { return nil }
        return landedPage(plain, pageCount: plain.count - held.count)
    }

    /// A merged run and how many of its leading rows are the page's. In the
    /// LAA app a held reply older than the page's newest owner message moves
    /// up to its own time, so the page region grows by the rows it takes in.
    private static func landedPage(_ rows: [ChatMessage], pageCount: Int) -> (rows: [ChatMessage], pageCount: Int) {
        #if LAA_BUILD
        let ordered = laaChronological(rows)
        guard ordered != rows else { return (rows, pageCount) }
        let pageIDs = Set(rows[..<pageCount].map(\.id))
        let end = ordered.lastIndex { pageIDs.contains($0.id) }.map { $0 + 1 } ?? 0
        return (ordered, end)
        #else
        return (rows, pageCount)
        #endif
    }

    #if LAA_BUILD
    // MARK: - Chronological order across merges

    /// How much older than an earlier owner message a reply must be before it
    /// counts as misplaced (`MessageNormalizer` uses the same tolerance).
    static let laaInversionTolerance: Double = 30

    /// `rows` with each message shown once, at its own time.
    ///
    /// The normalizer orders the rows of one response; transcripts are also
    /// joined from separate responses (an older page, a refreshed tail, rows
    /// appended on foreground). Compaction re-inserts kept rows under new
    /// ids, so a join can hold the same reply twice, or put an old reply
    /// under a newer owner message. A repeated `message_uid` keeps its first
    /// place and takes the newest copy; a persisted reply more than
    /// `laaInversionTolerance` older than an owner message above it moves up,
    /// with its reasoning and tool rows, to before the first newer row.
    /// Live rows never move: their times come from this device's clock.
    static func laaChronological(_ rows: [ChatMessage]) -> [ChatMessage] {
        var unique: [ChatMessage] = []
        unique.reserveCapacity(rows.count)
        var places: [String: Int] = [:]
        for row in rows {
            if let key = laaCopyKey(row), let place = places[key] {
                // Two rows of one response never share a key, so this is a
                // later generation of the row already placed.
                var copy = row
                if copy.tool?.output?.isEmpty != false, let output = unique[place].tool?.output {
                    copy.tool?.output = output
                    copy.tool?.status = unique[place].tool?.status ?? .complete
                }
                unique[place] = copy
                continue
            }
            if let key = laaCopyKey(row) { places[key] = unique.count }
            unique.append(row)
        }

        var ordered: [ChatMessage] = []
        ordered.reserveCapacity(unique.count)
        // Seconds of each placed durable row; nil rows are never a landmark.
        var times: [Double?] = []
        times.reserveCapacity(unique.count)
        var newestOwner: Double?
        var index = 0
        while index < unique.count {
            var end = index + 1
            let unit = laaUnitKey(unique[index])
            while end < unique.count, laaUnitKey(unique[end]) == unit { end += 1 }
            let block = unique[index..<end]
            index = end
            let time = laaDurableTime(block)
            if let time, let newestOwner, time + laaInversionTolerance < newestOwner,
               block.contains(where: { $0.role == .assistant || $0.role == .tool || $0.role == .reasoning }),
               let place = times.firstIndex(where: { $0.map { time < $0 } ?? false }) {
                ordered.insert(contentsOf: block, at: place)
                times.insert(contentsOf: Array(repeating: time, count: block.count), at: place)
                continue
            }
            if let time, block.first?.role == .user { newestOwner = max(newestOwner ?? time, time) }
            ordered.append(contentsOf: block)
            times.append(contentsOf: Array(repeating: time, count: block.count))
        }
        return ordered
    }

    /// Where a refreshed tail begins in `previous`. A tail row that a merge
    /// moved up is not the start: held owner messages newer than it, and
    /// absent from the tail, stand between it and the next tail row.
    /// Anchoring there would drop them.
    private static func laaGraftAnchor(refreshedTail: [ChatMessage], in previous: [ChatMessage]) -> Int? {
        let tailIDs = Set(refreshedTail.map(\.id))
        var places: [String: Int] = [:]
        for (index, row) in previous.enumerated() where places[row.id] == nil { places[row.id] = index }
        guard let first = refreshedTail.first, var anchor = places[first.id] else { return nil }
        var last = anchor
        for row in refreshedTail.dropFirst() {
            guard let place = places[row.id], place > last else { continue }
            if let time = laaDurableTime([previous[last]]),
               previous[last..<place].contains(where: { held in
                   held.role == .user && !tailIDs.contains(held.id)
                       && (laaDurableTime([held]).map { time + laaInversionTolerance < $0 } ?? false)
               }) {
                anchor = place
            }
            last = place
        }
        return anchor
    }

    /// One persisted message's rows share this key and stay together.
    private static func laaUnitKey(_ row: ChatMessage) -> String {
        if let uid = row.laaMessageUID { return "uid:" + uid }
        // The normalizer's ids for the rows it splits from one message.
        switch row.role {
        case .reasoning where row.id.hasSuffix("-reasoning"):
            return "id:" + row.id.dropLast("-reasoning".count)
        case .tool:
            let end = row.id.range(of: "-tool-", options: .backwards)?.lowerBound ?? row.id.endIndex
            return "id:" + row.id[..<end]
        default:
            return "id:" + row.id
        }
    }

    /// The same part of the same message in two generations. Nil for rows
    /// without a uid, which are only ever compared by id.
    private static func laaCopyKey(_ row: ChatMessage) -> String? {
        guard let uid = row.laaMessageUID else { return nil }
        switch row.role {
        case .tool: return row.tool?.id.map { uid + "|tool|" + $0 }
        default: return uid + "|" + row.role.rawValue
        }
    }

    /// Epoch seconds of a persisted block, or nil for a live one.
    private static func laaDurableTime(_ block: some Collection<ChatMessage>) -> Double? {
        guard let row = block.first(where: { $0.laaMessageUID != nil || $0.rowId != nil }) else { return nil }
        return MessageNormalizer.laaParseEpochSeconds(row.timestamp)
    }
    #endif

    // MARK: - Owner exchange and cron reports

    /// Whether `messages` hold one exchange between the owner and the
    /// employee: a row the owner wrote and a reply with text or files.
    /// Steers, cron reports, compaction summaries, tool rows and Hermes'
    /// projected notices are not either side. The open walks older pages
    /// until this holds, so a chat whose newest page is all cron reports
    /// and tool rows still opens to its last real exchange.
    static func containsOwnerExchange(_ messages: [ChatMessage]) -> Bool {
        var owner = false
        var reply = false
        for message in messages {
            if !owner, isOwnerRow(message) { owner = true }
            if !reply, isReplyRow(message) { reply = true }
            if owner && reply { return true }
        }
        return false
    }

    private static func isOwnerRow(_ message: ChatMessage) -> Bool {
        guard message.role == .user, !message.isSteer, message.displayKind == nil else { return false }
        #if LAA_BUILD
        guard LAAChatVisibility.shows(message) else { return false }
        #endif
        if !(message.attachments ?? []).isEmpty { return true }
        let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty
            && !text.hasPrefix("[CONTEXT COMPACTION")
            && !text.hasPrefix("[CONTEXT SUMMARY]")
            && !MessageNormalizer.isCronReportNote(text)
    }

    private static func isReplyRow(_ message: ChatMessage) -> Bool {
        guard message.role == .assistant || message.role == .partial, message.displayKind == nil else { return false }
        #if LAA_BUILD
        guard LAAChatVisibility.shows(message),
              !LAAChatsPreview.isNoReplySentinel(message.content) else { return false }
        #endif
        return !(message.attachments ?? []).isEmpty
            || !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// What makes two cron report rows the same delivery: compaction
    /// re-inserts each note with the same time and text under a new
    /// display order, so Hermes returns both copies.
    static func cronReportKey(_ message: ChatMessage) -> String {
        message.timestamp + "\u{1F}" + message.content
    }

    /// The keys of the cron reports in `rows`.
    static func cronReportKeys(_ rows: [ChatMessage]) -> Set<String> {
        Set(rows.lazy.filter(\.isCronReport).map(cronReportKey))
    }

    /// `rows` with each repeated cron report shown once: the newest copy
    /// stays (the server's own rule), and a report whose key is in
    /// `heldKeys` (already on screen, newer) is dropped. Other rows are
    /// never touched, even with identical text. Read-side only: raw row
    /// counts, offsets and durable ids are left as fetched.
    static func droppingDuplicateCronReports(
        _ rows: [ChatMessage],
        heldKeys: Set<String> = []
    ) -> [ChatMessage] {
        guard rows.contains(where: \.isCronReport) else { return rows }
        var seen = heldKeys
        var kept: [ChatMessage] = []
        kept.reserveCapacity(rows.count)
        for row in rows.reversed() {
            if row.isCronReport, !seen.insert(cronReportKey(row)).inserted { continue }
            kept.append(row)
        }
        return kept.reversed()
    }

    // MARK: - Display cap weight

    /// Rows that count toward the display cap: cron reports draw as one
    /// folded row, so a run of them never pushes the conversation out.
    static func capCount(_ rows: some Collection<ChatMessage>) -> Int {
        rows.reduce(0) { $0 + ($1.isCronReport ? 0 : 1) }
    }

    /// Rows measured against `cap`: the cap weight, or the plain count
    /// once rows reach twice the cap, so a chat of nothing but cron
    /// reports is still bounded.
    static func heldWeight(_ rows: some Collection<ChatMessage>, cap: Int) -> Int {
        rows.count > 2 * max(0, cap) ? rows.count : capCount(rows)
    }

    /// The first index of the longest suffix of `rows` whose cap weight
    /// is at most `keep`.
    static func suffixStart(_ rows: [ChatMessage], keepingWeight keep: Int) -> Int {
        var weight = 0
        var index = rows.count
        while index > 0 {
            let next = weight + (rows[index - 1].isCronReport ? 0 : 1)
            if next > keep { break }
            weight = next
            index -= 1
        }
        return index
    }

    /// The end of the longest prefix of `rows` whose cap weight is at most
    /// `weight`.
    static func prefixEnd(_ rows: [ChatMessage], weight limit: Int) -> Int {
        var weight = 0
        var index = 0
        while index < rows.count {
            let next = weight + (rows[index].isCronReport ? 0 : 1)
            if next > limit { break }
            weight = next
            index += 1
        }
        return index
    }

    /// Where `rows` may be cut so the part from the returned index on keeps
    /// at most `keepingLast` rows — or, when no such cut is safe, the
    /// smallest safe overshoot. A cut lands only at the start of a turn (a
    /// user row that is not a steer), never between a tool call and its
    /// result. Returns 0 when nothing needs cutting or no cut is safe.
    /// Cron reports weigh nothing while `rows` stay under twice `cap`
    /// (by default `keepingLast`); past it every row counts.
    static func safeSplitIndex(_ rows: [ChatMessage], keepingLast keep: Int, cap: Int? = nil) -> Int {
        let keep = max(0, keep)
        let weighted = rows.count <= 2 * max(0, cap ?? keep)
        guard (weighted ? capCount(rows) : rows.count) > keep else { return 0 }
        let target = weighted ? suffixStart(rows, keepingWeight: keep) : rows.count - keep
        for index in target..<rows.count where isSafeSplit(rows, at: index) {
            return index
        }
        var index = target - 1
        while index > 0 {
            if isSafeSplit(rows, at: index) { return index }
            index -= 1
        }
        return 0
    }

    /// A cut before `rows[index]` starts a turn and leaves every tool run
    /// whole on one side.
    static func isSafeSplit(_ rows: [ChatMessage], at index: Int) -> Bool {
        guard index > 0, index < rows.count,
              rows[index].role == .user, !rows[index].isSteer else { return false }
        var before: Set<String> = []
        for row in rows[..<index] where row.role == .tool {
            if let id = row.tool?.id, !id.isEmpty { before.insert(id) }
        }
        guard !before.isEmpty else { return true }
        return !rows[index...].contains { row in
            row.role == .tool && row.tool?.id.map(before.contains) == true
        }
    }

    /// Bounds detached history by dropping its newest rows until it and
    /// `liveCount` live rows (by cap weight) fit in `cap`. The first
    /// `protecting` rows (the page just fetched) always stay, and a cut
    /// prefers a turn start. Cron reports weigh nothing while the detached
    /// rows stay under twice the cap.
    static func evictingNewest(
        _ detached: [ChatMessage],
        protecting: Int,
        liveCount: Int,
        cap: Int
    ) -> [ChatMessage] {
        let protected = min(max(0, protecting), detached.count)
        var cut: Int
        if detached.count <= 2 * max(0, cap) {
            let allowed = max(capCount(detached[..<protected]), cap - liveCount)
            guard capCount(detached) > allowed else { return detached }
            cut = max(protected, prefixEnd(detached, weight: allowed))
        } else {
            let allowed = max(protected, cap - liveCount)
            guard detached.count > allowed else { return detached }
            cut = allowed
        }
        while cut > protected, !isSafeSplit(detached, at: cut) {
            cut -= 1
        }
        return Array(detached[..<cut])
    }

    /// Lands one older page on the held transcript under the display cap.
    /// Below the cap it prepends onto the live rows as before. The first
    /// page that would pass the cap detaches: the live rows keep their last
    /// `liveTailKeep` rows from a safe cut, and the older rows move to
    /// detached history. While detached, pages prepend onto the detached
    /// rows (rows the live transcript holds never re-enter above them) and
    /// its newest rows are evicted, never the page just fetched. Cron
    /// reports do not count toward the cap (`heldWeight`). Nil means
    /// nothing changed.
    static func landingOlderPage(
        _ page: [ChatMessage],
        live: [ChatMessage],
        detached: [ChatMessage],
        cap: Int?,
        liveTailKeep: Int = PersistedTranscriptPagination.liveTailKeep
    ) -> (live: [ChatMessage], detached: [ChatMessage])? {
        guard let cap, !detached.isEmpty else {
            guard let merged = mergingOlderPage(page, onto: live) else { return nil }
            guard let cap, heldWeight(merged.rows, cap: cap) > cap else { return (merged.rows, []) }
            let split = safeSplitIndex(merged.rows, keepingLast: liveTailKeep, cap: cap)
            guard split > 0 else { return (merged.rows, []) }
            let earlier = Array(merged.rows[..<split])
            return (
                Array(merged.rows[split...]),
                evictingNewest(earlier, protecting: merged.pageCount, liveCount: capCount(merged.rows[split...]), cap: cap)
            )
        }
        let liveIDs = Set(live.map(\.id))
        let older = Array(page.prefix { !liveIDs.contains($0.id) })
        guard let merged = mergingOlderPage(older, onto: detached) else { return nil }
        return (live, evictingNewest(merged.rows, protecting: merged.pageCount, liveCount: capCount(live), cap: cap))
    }
}
