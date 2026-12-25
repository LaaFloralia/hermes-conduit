# Iris Phase 3 re-review (R5): Hortensia working tree on `ea6cf9137`

Reviewer: Iris (Design Lead), 2026-12-26. Read-only; no repo file was edited.

## VERDICT: PASS (Mac Catalyst only)

N1, the last blocker, is closed. During a long outage or with no network, the message field stays open and the false `Macと会話を同期中…` line is gone. P2-b is closed too. Nothing left blocks Mac Catalyst.

**Scope: Mac Catalyst only.** This review makes no claim about iOS. The iOS Simulator run stays deferred under `req_a2dad69eb0b3` until the Grok Build Mac VM weekly pool resets on 2026-12-26 UTC.

| R4 "to reach PASS" | R5 result |
|---|---|
| 1. Fix N1 and add the open-chat test | **Done.** Two tests, both pass |
| 2. `.reconnecting` in the `offline` fixture | **Done** |
| 3. Recapture the slow, offline and repair shots | **Done.** 11 shots, including mid-reply |
| 4. Rerun the Catalyst tests | **Done.** 572 of 572 |
| P2-b separate running tool | **Done in the fixture.** See the limit below |

---

## N1: closed

**Code.** `liveChatIsOnItsWay` now returns true for an open chat that is synchronizing or reconnecting (`AppState.swift:7547-7551`). This does not open the field too widely:
- Its only caller, `composerWaitsForChat` (`AppState+PendingSend.swift:85-103`), still requires a connection, a recovery, or a reconnect that is waiting for the network.
- A refused sign-in, the login screen, a removed connection and an unsupported gateway still cannot queue a message.
- The syncing line only shows when `composerWaitsForChat` is false (`ComposerBar.swift:1518-1531`), so the same change removes it.

**Tests.** `testOpenChatKeepsPendingSendAvailableWhileNetworkPathIsDown` and `testOpenChatKeepsPendingSendAvailablePastRecoveryGrace` use an open chat and a real disconnect. Both first assert that `isRecoveringConnection` is false, which is the condition that used to lock the field.

**Expired sign-in cannot bring the lock back.** The `signin` fixture does not set `.reconnecting`, so I checked the real path. `performSignInRequired` sets the turn to idle and `showLogin` to true, which replaces the chat with the login screen.

---

## The 11 shots

I opened all 11 at full size. Contrast is measured from the PNGs.

| Check | R4 | R5 |
|---|---|---|
| Expand icon, 8 slow shots | 2.09–3.06 (locked) | **6.09–7.86 (open)** |
| Expand icon, repair | 2.18 (locked) | **6.98 (open)** |
| Expand icon, offline and mid-reply | 6.98 | 6.98 |
| `Macと会話を同期中…` line | in all 8 slow shots | **in none of the 11** |
| `Macの応答が遅れています` | 7.34–9.60 | 7.34–9.60, complete in all 8 |
| Retry outline, Dark glass and Reduce Transparency | 1.73 | 1.73 |
| `LAA` in the Dark sidebar | 13.33 | 13.33 in all 4 Dark shots |

- **Slow, 8 shots:** the header now gives the only status, and nothing contradicts it. Paper keeps Retry as a plain text link, as designed.
- **Offline:** open field, no syncing line, even with `.reconnecting` and no network.
- **Repair:** `接続を修復` is kept, about 6 Mac pt (8 UIKit pt) above the field, and the two outlines are clearly separate.
- **Mid-reply:** the half-written reply is there, with no stuck Working line and no Retry.
- **Compared with R4:** the header and sidebar did not change in any of the 11.

---

## Evidence

- **Hashes:** all 11 R5 files match `shots-r5-sha256.txt`, and all 19 R4 files match their list. There are no duplicates within or between the two sets.
- **Tests:** one pass over 9 suites, 572 passed, 0 failed, 0 skipped. `LAAChatConnectionTests` 38/38, `OfflineChatCacheTests` 98/98.
- **Build order:** source last edited 01:01:48; `-scheme Conduit` build finished 01:03:06 with one link of the app; shots 01:03:13–01:04:13. The 01:11 test build then replaced that app on disk, so I matched the shots to their build by time and log, not by hash.
- **Changes since R4:** only `AppState.swift`, the fixture and `LAAChatConnectionTests.swift`.
- **Earlier evidence still stands:**
  - The 9 R4 shots.
  - Retry clicks, 4 of 4 (`hit-targets-r4.log`).
  - Copy, 👍 and recipient clicks, 9 of 9 (`hit-targets-r3.log`).
  - The 16 R3 shots stand on my earlier reviews. I did not reopen them, and they have no saved hash list.

### One claim I could not confirm

**"Native JP locale" is not supported by the log.** The test command sets no language, the log names no locale, and this Mac's global language is `en-US`. The two N1 tests check state, not wording, so the verdict does not depend on this. Do not repeat the claim without a run that sets the language.

---

## Follow-ups: do not block

1. **A message sent during an outage says `送信中…`** (`PendingComposerSendBubble.swift:43`), even with no network. The offline header is silent, so nothing in the chat would say why it is waiting.
   - The label is older than this package, but N1 makes it easier to reach in an open chat.
   - I suggest `接続後に送信` while disconnected. **UNVERIFIED on screen:** no shot shows a queued message.
   - After 5 minutes the text returns to the draft with a notice instead of sending. That is existing, safe behaviour.
2. **Repair still gives mixed instructions (P2-a, unchanged).** The header says `再ログインが必要です`, but its button says `接続を再試行`.
3. **The mid-reply shot cannot show the running tool.** The `.tool` message is seeded correctly, but the Working line only appears while the turn is running, and a disconnected turn is not. The shot therefore proves nothing gets stuck. The iOS run should also capture the tool after reconnecting.
4. **Run the other message-field suites before release:** `LAAEmployeeChatDeliveryTests`, `TurnStateTests`, `SessionPresentationCacheTests` and `AppStateWidgetLaunchTests` were not in this pass. I read their message-field assertions and found none that conflicts with the fix.
5. **Known, unchanged:**
   - The `オフラインです` header wording is still a D-15 decision.
   - Grok VM's `未接続` is cut at the column edge.
   - The `@` list has spare space under its last row.
   - The 390-wide S357 detail still needs its iOS capture.

**What would overturn this PASS:** an open chat on Mac Catalyst that loses its connection, without a sign-in refusal, and shows a locked field or `Macと会話を同期中…`.

Signed: Iris, Design Lead, 2026-12-26

**VERDICT: PASS (Mac Catalyst only)**
