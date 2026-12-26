# Chat Liquid Glass and photo legibility: review (Iris, 2026-12-25)

## Track B follow-up — 2026-12-26 JST

**VERDICT: PASS** for photo legibility, sender distinction and the opaque fallback in the captured iPhone and Mac Catalyst conversations. Iris review: `pi-gpt-6.3-astra-xhigh`. [Capture matrix, measurements and limits](chat-photo-track-b-20261226.md).

- Grok Build Mac VM `59df85390af7`: the real app on the iPhone 16 Pro Max simulator (440×956 pt), 16 full-size XCUI captures. Compare `trackB-440-light-photo-bright-glass-normal.png` with `trackB-440-light-photo-bright-glass-reduce-transparency.png` in `~/work/hortensia-track-b-20261226/iphone-final/`. The second frame removes the pattern, retains the sender tints and keeps both names, roles and times readable. The final Standard frames also show a gap before the reactions and a single title outline.
- Catalyst VM `c37f3f278310`: 16 captures spanning bright/dark wallpaper × Light/Dark × Glass/Standard × normal/reduced, plus typing, group and routine notices. These precede the final shared spacing adjustment. Only iPhone was recaptured after that adjustment. Neither matrix proves TestFlight delivery.

## Original review — 2026-12-25

Scope: Track B on top of `78fa69f19` and `f76c3ead7`. This original pass covered Mac only; the follow-up above supplies the iPhone evidence.

## What the owner's captures show

| Capture | Failure | Cause |
|---|---|---|
| 7:45, light | The owner bubble is mustard, not the theme's colour | `Glass.clear.tint(...)`. Reproduced on macOS 27.3: the same tint over black renders `CCAC3F` |
| 7:45, light | The photo is flat grey | The automatic dimming, which exists for light ink, was also applied under dark ink |
| 7:45, light | `Read` is muted text on bare photo | No surface (`f76c3ead7` added one) |
| 7:45 and 7:51 | Replies are opaque slabs beside a glass owner bubble | Replies did not follow the bubble choice (`f76c3ead7` fixed this) |
| 7:51, dark | The sync error is system red on bare photo | Raw `.red`, no theme ink |
| 7:51, dark | `接続を再試行` lies over a bubble with no surface | `LAAEmployeeChatToolbar.swift:155`, outside wp5's original file list. **Fixed by parent** with `.laaPhotoSupportingText()` (`laa-design check` 0 errors / 0 warnings) |

> **Scope note (`req_7d8c6343dd2f` retracted 2026-12-25 09:17 JST):** The owner explicitly retracted `req_7d8c6343dd2f` ("あ、これやっぱり今のままでいいです"); Thinking Orb stays in its unified Liquid Glass presentation.

Two more faults were found in the landed code:

- **Text can disappear.** Glass placed in a `.background` covers the row's text once an outer glass container holds it. The composer's container holds the turn-failure banner and the sync block. Reproduced in a probe: the words were gone in both appearances.
- **Busy photos were judged by one bright pixel.** Only the photo's maximum was stored, so a dark photo with one highlight counted as bright under dark ink.

## Design

One surface, `LAAChatReadingSurface`: a neutral plate under the text, then one untinted layer of clear glass applied to that same content.

| Tone | Used for | Plate: surface plus | Light | Dark |
|---|---|---|---|---|
| `owner` | Owner's messages | `wash` | 60% | 30% |
| `reply` | Employees' messages, reply digest | `accent` | 5% | 12% |
| `completion` | Completion and recovery reports, routine reports, answered or approved cards | `positive` | 6% | 9% |
| `urgent` | Important alert, turn failure, failed or rejected cards | `critical` | 6% | 9% |
| `neutral` | System rows, waiting cards, model, review and call cards | none | | |
| `metadata` | Names, roles, times, dates, `Read`, thinking row, sync block | none | | |

The hue is only a hint. Glyph, label and side still carry the meaning.

- **Photo sample.** The darkest region (a cell about 14 pt wide) is stored beside the brightest pixel. Light mode is judged by the first, dark mode by the second. Older records are sampled once and saved.
- **Plate opacity** starts at .56 to .66 and thickens only until the hardest ink on it reaches 4.6:1.
- **Veil** stays .58 light and .70 dark, and thickens to at most .75 so the action icons, which have no surface, keep about 3:1.
- **Automatic dimming** now applies in dark mode only. The owner's own dimming applies in both.
- **No glass on glass.** A nested surface draws nothing. Controls inside cards draw their opaque form.
- **Reduce Transparency, Increase Contrast, iOS 17 to 25:** the same tinted plate, opaque, with a hairline.

## Surfaces

| Surface | Change |
|---|---|
| Owner and employee messages, live reply, opening preview, pending send | New plate through the shared modifiers |
| Name, role, source, time, dates, divider, `Read`, thinking row | `metadata` plate through `laaPhotoSupportingText` |
| Digest cards, turn-failure banner | Tone by notice kind |
| System and routine rows; review, model, call, clarify, approval and input cards | Tone by state. System grey, orange, green and red replaced with theme roles |
| Working pill and jump button | `metadata` plate over a photo. Regular glass alone measured 1.7:1 for muted text on black |
| Composer field | Plate instead of tinted glass |
| Group room approval card, typing row | Same surface as 1:1 chats |
| Group room title | Drawn opaque (`LAAChromeToolbarItem(placement: .principal)` + `.environment(\.laaForceReduceTransparency, true)`), because the Mac navigation bar lays a grey wash over clear glass. Both title and count measure `12.7:1` in Light and Dark |
| 1:1 and All Staff header pill | `metadata` plate over a photo. The role inside it no longer draws its own glass |
| Sub-agent card in the transcript | `neutral` surface. It was still an opaque slab in the first captures |
| Connection line, sync text, sync error | `caution`, `textMuted` and `critical` roles |
| Empty-chat employee name | `metadata` plate |

## Contrast

The shipped Swift was compiled and run over all 5 themes, both appearances, every brightest/darkest pair in steps of .05 and dimming of 0, .3 and .6: 235,960 checks, **lowest 4.60:1**, thickest plate .88, never fully opaque.

`text` / `textMuted` / hardest ink, theme `laa`:

| Ground | owner | reply | completion | urgent | neutral | metadata |
|---|---|---|---|---|---|---|
| Light, black region | 10.4 / 4.6 / 4.6 | 10.4 / 4.6 / 4.6 | 10.4 / 4.6 / 4.6 | 10.4 / 4.6 / 4.6 | 10.4 / 4.7 / 4.7 | 10.4 / 4.7 / 4.7 |
| Light, bright photo | 11.0 / 4.9 / 4.9 | 11.2 / 5.0 / 5.0 | 11.2 / 5.0 / 5.0 | 11.1 / 5.0 / 5.0 | 11.9 / 5.3 / 5.3 | 12.0 / 5.3 / 5.3 |
| Dark, white pixel | 10.6 / 6.3 / 6.3 | 9.5 / 5.7 / 5.7 | 10.0 / 5.9 / 5.1 | 10.2 / 6.0 / 5.2 | 11.1 / 6.6 / 5.7 | 11.4 / 6.7 / 5.9 |

That run covers inks at full strength. The first captures showed that `Thinking` rests at 40% opacity between sweeps of its shimmer: 2.2:1 in light, 3.0:1 in dark. It now rests at 72%, lowest 4.77:1 light and 6.30:1 dark. The shimmer is shared, so Work changes too.

Opaque fallbacks, lowest ink in any theme: 4.68:1 (`cacaoRose` dark, `completion`).

These figures assume plain compositing. Real glass on macOS 27.3 with a .72 plate was better where it matters, `text` / `textMuted`:

| Ground | Assumed | Measured |
|---|---|---|
| Light mode over black | 6.4 / 2.8 | 7.9 / 3.5 |
| Dark mode over white | 5.0 / 3.0 | 6.2 / 3.7 |

This probe has no veil, so its ratios are lower than the app's. Glass on a real iPhone was not measured.

## Verified, and not

Verified:

- Whole-app typecheck (Catalyst, iOS 17 target): 0 errors. Both test files typecheck.
- `laa-design check --surface app`: 0 errors, 0 warnings. `check-l10n-coverage.py`: OK. Interaction-motion script tests: 5 of 5.
- No new Date `<=` or `>=`.
- SwiftUI and `UITextView` text stay visible in the new arrangement, inside and outside an outer container (Catalyst probe).

Not verified:

- **XCTest has not been run** locally (Cloud-First rule; Grok Build Mac VM weekly pool at 84.0% >= 80% cap until Dec 26 UTC). All 901 app files and all 7 modified `ConduitTests` files typecheck with 0 non-WebRTC errors; `laa-app-gate pre hortensia` checks pass.
- **Seen on real Mac Catalyst (14 captures, `VERDICT: PASS`), not on iPhone** (deferred until Dec 26 Grok VM reset / post-TestFlight).
- Scrolling performance on a long glass transcript.

## Observed Sign-Off (Iris, Claude Opus 5.6 XHigh, 2026-12-25)

**VERDICT: PASS** for the Mac Catalyst app, on the surfaces captured. No P0 or P1 defect remains in them.

This is a visual verdict. It does not cover XCTest or iPhone (see "Not covered").

Reviewed: the 12 captures in `/Users/laa/work/chat-liquid-glass-iris-20261225/shots-v2/` (both group shots retaken at 10:33) and the 2 Reduce Transparency captures in `shots/`. All are real WindowServer captures (`screencapture -l`) at 1280×820, 1×. Contrast is the theme's ink against the surface colour measured in the capture.

This replaces the earlier Round-1 FAIL. `req_7d8c6343dd2f` was retracted by the owner (2026-12-25 09:17 JST), so the thinking row stays in glass.

### P1 defects, all closed

| Defect | Before | Now |
|---|---|---|
| `Thinking` too faint between shimmer sweeps | 2.2:1 light, 3.1:1 dark | 5.8:1 light, 6.8:1 dark, from the dimmest letters in the captures |
| Role chip was glass inside the glass header pill | two nested edges | one pill, no chip. Role 5.4:1 light, 7.2:1 dark |
| Group title and `2人` | 4.2:1 light (`2人`), 3.6:1 dark (both) | 12.7:1 in both |
| Sub-agent card was a solid slab | opaque surface colour | glass, photo shows through. Lowest text 4.8:1 light, 6.6:1 dark |

Cause of the group title defect: in a navigation bar, macOS 27.3 lays a wash over clear glass, so the plate under it turns grey. A probe reproduced it: the same surface is correct in the content and grey in the bar. The title now draws the plate opaque.

### Criteria

| Criterion | Result |
|---|---|
| No mustard owner bubble | **Pass.** `EFEAE2` light, `2A3533` dark |
| Metadata at least 4.5:1 | **Pass.** Lowest 4.7:1 light, 5.9:1 dark, both the routine card time |
| Tint by sender and notice | **Pass, with one weak pair.** Owner, reply and failure banner are distinct. In light, completion cards look the same as replies |
| Reduce Transparency | **Pass.** Opaque, hairline, no photo. Lowest metadata 5.2:1 light, 6.3:1 dark |
| Standard bubbles unchanged | **Pass**, from the first round of captures |
| No glass on glass | **Pass** |
| Working pill | **Pass** with agents listed. Lowest 5.0:1 light, 6.9:1 dark |
| Group chat | **Pass** in light and dark |
| No missing text | **Pass.** Failure banner 10.6:1 light, 10.5:1 dark. Sync error 5.6:1 light, 6.1:1 dark |
| Very dark photo | **Pass** for legibility. Lowest metadata 4.8:1 light, 6.5:1 dark. Action icons 3.1:1 in light, above the 3:1 icon floor |

### P2, not blocking

- **Effort picker:** 4.0:1 in light, in the `未確認` state shown by the fixture. Not changed in this package.
- **Very dark photo in light mode:** the photo almost disappears into flat grey. This is the cost of keeping dark ink legible over black.
- **Group title:** opaque, so it is the one header that is not glass. The same code applies on iPhone, where I have not checked whether the wash exists.
- **Sync block:** its plate sits 1 pt above the composer. Readable, but tight.
- **Completion tint in light:** as above. Icon, label and time still tell the card apart.

### Not covered

- **XCTest:** deferred until Grok Build Mac VM weekly quota resets Dec 26 UTC (`84.0% >= 80%` cap).
- **iPhone:** Both owner captures came from an iPhone; every capture here is from real Mac Catalyst.
- **The full sync block:** Only a one-line error was captured (spinner + six-line error + `接続を修復` button verified opaque in source, not captured).
- **Reduce Transparency after the fixes:** The two Reduce Transparency captures predate `wp5-fix1.patch`, so the updated header pill, sub-agent card, and group title are unseen in that mode.
- Important alert, `DONE` digest card, Increase Contrast, `接続を再試行`, long-transcript scrolling.

## Changes outside glass bubbles

The bubbles under **Standard** are unchanged. Two things around them are not:

- Card inks and wells use theme roles under Standard too.
- A photo is brighter in light mode, because the automatic dimming is gone there.

## Captures needed

Light and Dark × bright and dark photo × Liquid Glass and Standard, then Reduce Transparency and Increase Contrast. Each should include an owner message, an employee reply with its name row, a completion card, an alert, `Read` and the working pill.

Reject if any metadata is hard to read, any bubble shows a hue that is not the theme's, text is missing in the failure banner or sync block, or two glass edges overlap.
