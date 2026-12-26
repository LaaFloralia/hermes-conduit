# Track B — Chat photo and Liquid Glass review

Reviewer: Iris role, `pi-gpt-6.3-astra-xhigh`, 2026-12-26 JST. Capture only on cloud VMs. No live conversations or personal photos.

**VERDICT: PASS — photo legibility, Glass sender distinction and opaque fallback on the captured surfaces.** This is not release approval or a post-fix Mac spacing verdict.

| Capture | Evidence | Review |
| --- | --- | --- |
| iPhone 16 Pro Max, iOS 27.2, 440×956 pt | `59df85390af7`, `f0ef3e141`, 16 PNGs, 1320×2868 each | Both senders, header, roles, times, receipt, reactions, text and composer remain readable. The final Standard frames show the corrected reaction gap and a single title outline. |
| Mac Catalyst, 1280 pt class | `c37f3f278310`, `de748d028`, 16 matrix and 3 supplemental captures; actual content PNGs 2560 or 2562 × 1540 | Read both sides of each conversation, plus typing, routine notices and the group digest. Glass and reduction work in both themes. Earlier Standard reactions touched the owner bubble and the role had an extra header outline. The shared fix was rechecked on iPhone only. |

Both sets use bright/dark patterned wallpaper through the photo store × light/dark appearance × Standard/Glass × normal/forced Reduce Transparency. Compared against the Chat light/dark specimens. Owner and employee plates are subtly different, with alignment and speaker labels independent of hue. Glass admits faint detail rather than raw texture; Standard protects the text and reduction removes the photo entirely. In the final iPhone PNGs, green-channel standard deviation in empty owner/employee plate regions was 0.89–2.52 for normal Glass, 0 for Standard and reduced. In reduced mode, light owner and employee RGB were (243,239,231)/(242,245,240); dark (27,43,44)/(34,57,58). These are measurements, not design tokens.

The UI test reads stored exposure and verifies both sender frames, selected style, theme, reduction, image dimensions and a single build. Initial run `0e4dea04e4db` rejected a mixed JPEG. After allowing for compression in the fixture, `af6c2c711c2a` provided the iPhone before set. The final iPhone run passed all 27 selected tests. The 14 changed paths match the integration at `12d3e31a2`. The nine specified source checks passed with zero errors and warnings. Wider app preflight passed with existing design warnings, including paper heuristics on patterned captures. No live approval, clarification or input action was exercised; those cards were audited in source.

Local evidence: `~/work/hortensia-track-b-20261226/{REVIEW.md,gate-shots,iphone-final,mac,pixel-samples.json,specified-final.log,pre-recheck2.log}` and `~/.local/state/laa-vm-offload/artifacts/<run-id>/`. Compare the original PNGs and manifests, not only the reduced review sheets.
