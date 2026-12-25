# Iris Phase 2 review: chat glass and Work counts (second pass)

Reviewer: Iris (Head of Design). 2026-12-25, captures from 18:01–18:09 JST.
This replaces the 17:12 review, which was FAIL on P1-1 to P1-5.

## VERDICT: PASS

**Scope: Mac Catalyst only.** No P0 or P1 remains there. The iOS render is still required; it waits for the Grok VM pool on 2026-12-26 UTC.

| Request | Result |
|---|---|
| Chat glass, plain names and times, square roles (`req_550ee673b055`) | **Pass** on Mac Catalyst |
| Work child counts (`req_459e47088bb7`) | **Pass** on Mac Catalyst. Larger text is not proven (see "Left for the iOS pass") |
| Chat stuck on `接続を再試行` (`req_8a46d2e0247c`, owner P0) | **Not covered.** No captures supplied. This PASS must not be used to close it |

Reviewed state: base `45f4ba105` plus uncommitted changes, `git diff | shasum -a 256` = `a1248bfaa2dcc502…`. The build and all 46 PNGs are newer than the last source change.

## The five P1s

| | Now | Evidence |
|---|---|---|
| P1-1 Dark controls vanish | Fixed | Edge measurements below |
| P1-2 Selected edge missing in glass | Fixed | Accent edge on 👍: 3.04–4.66 Dark, 1.65–2.29 Light. `Monet` recipient chip: 5.62 Dark, 2.80 Light |
| P1-3 Invalid Work shots | Fixed for Mac | Real Mac session list, dated row S51 and Recent card are all in frame |
| P1-4 Reaction chip not clicked | Closed on your report | Hits at centre and ±3 pt are **your result**. I read `test_stamp_offset.swift`, and it does check that the chip goes away, but there is no output log in the folder |
| P1-5 Surfaces not captured | Fixed, except read aloud | Handoff, steer quote and `@` list are shown. Read aloud cannot appear on Mac (below) |

### Edge measurements (contrast against the wallpaper beside the control)

| Shot | Control | Before | Now, top / bottom |
|---|---|---|---|
| `set1-mac1280-dark-busy-glass` | reply bar | 1.03 | 1.59 / 1.61 |
| `set1-mac1280-dark-dark-glass` | reply bar | not listed | 1.65 / 1.67 |
| `set1-mac1280-dark-bright-glass` | reply bar | not listed | 1.36 / 1.36 |
| `set3-390-dark-room-glass` | unselected `Ada` chip | not listed | 1.52 / 1.56 |
| `set1-390-light-bright-glass` | reply bar | 1.04 | 1.35 / 1.37 |

**Some top and bottom edges miss my 1.25 line.** The lowest are 1.18 on the ✨ chip in `set1-mac1280-dark-bright-glass` and 1.21 in `set1-mac1280-dark-dark-glass`; two action bars reach 1.23–1.24. I accept them: in these 1x shots the line falls across two pixels and is diluted, the side edges of the same shots measure 1.31–1.36, and the capsule reads clearly by eye. Check the same chip in the iOS shots.

## Other criteria, all rechecked

- Names, times, `Today` and `Read` have no box.
- Role badges are opaque squares with the same fill on all three photos: `EBE6DC` Light, `243638` Dark.
- No mustard, and no glass on glass in the transcript.
- Reduce Transparency and Increase Contrast show opaque surfaces with firm outlines.
- Thinking orb, bubbles, notices and composer are kept. Paper and Standard still use the old small controls.
- Work counts 11, 20, 67, 103 stay on one line at 390 and on Mac. At 390 the S349 ref now ends level with the others (x 978–979).

## Corrections to the report

1. **The Ada bar has four buttons, not five:** copy, reply, like, handoff. `laaReadAloud` in `ChatView.swift` returns `nil` on Mac Catalyst. That is by design, so it is not a defect, but read aloud has never been captured.
2. **The `ax` shots do not show larger text.** Titles and digits are the same size as in `default`. The pixel difference comes from the layout changing. They do prove that layout: the ref moves under the time, the model is dropped, and nothing overlaps.
3. **393/393 is two runs added together, with one test skipped.**
   - Run 3: 336 tests, 2 failures, both in `HermesClientTests`.
   - Run 4: 221 tests, 0 failures. It reran `HermesClientTests` and `CarPlayTransportRecoveryTests` only.
   - Skipped in run 4: `testLegacyResumeAppliesDisplayProjectionToPersistedRows`. In run 3 it got Japanese text where it expects English. That looks like a test-language issue; I have not confirmed it.
   - `HermesClient.swift` changed at 17:56, after run 3. The chat connection and chat open tests have not run since.

## P2: none block this verdict

**Worth fixing before the iOS pass**

1. **The `@` list has no edge in Dark.** `set8-390-dark-room-mentions.png`: panel `1E2C2C` on `1E2929`, 1.03. Its lower half melts into the wallpaper. The names and tags are easy to read (11.7 and 6.95), so it stays usable. My spec left the edge out here too. Add a `separator` `strokeBorder` at radius 18, inside the glass, as on the capsules.
2. **The model name is cut to a sliver in Work rows.** On Mac it reads `g · Ultra 1`; S51 at 390 shows only a fragment of a letter, and its date is cut to `12月10…`. When the model does not fit, drop it with its separator (`ViewThatFits`: with model, then without). The `ax` layout already does this, and there the date fits in full.
3. **The steer message is not frosted.** In `set8-390-{light,dark}-ada-fullbar-steer.png` the photo's pattern runs straight behind the words, unlike every other bubble. Contrast holds (worst 5.75 Light, 7.30 Dark). This is older code. In glass mode, give it the owner bubble's surface.
4. **The steer time sits against its quote button.** The gap is 2 pt; use 8, as beside `Read`.

**Can wait**

5. The Mac status strip cuts off Grok VM's `未接続` at the column edge (`set7-work-mac1280-{light,dark}-multidigit.png`, x ≈ 783). This package does not touch that file.
6. The `@` list leaves about 10 px empty under its last row on Mac. Rows measure about 40 pt while the list reserves 44 each.
7. Refs in the Mac session list do not form a column, because rows without children have no gutter. Known from the precheck.
8. Still open from the first pass: small recipient names on Mac, recipient chips 4 pt above the field instead of 8, the pill inside the header pill in Standard, and the faint composer buttons in `set6-390-dark-busy-ic.png`.

## Left for the iOS pass

Light and Dark for each:

- Set 1 busy photo with glass, including the ✨ chip's edge.
- Ada's reply with all **five** buttons, including read aloud, at 390.
- Work list at default size, one step up, and an accessibility size with text that is really larger.

## Before the owner's P0 can close

- Capture the reconnect states listed in `/Users/laa/work/chat-reconnect-p0-20261225/iris-precheck.md`.
- Click-test the header Retry. Its touch area is now inside the button label, which I confirmed in code only.
- Run the full test set once on the final code, with the skipped test fixed or explained.
