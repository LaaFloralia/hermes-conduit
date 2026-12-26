# Hortensia Track A + Track B Combined Release Record (2026-12-25)

Scope: `fup_cae0b4cb952f` (`req_ea763c88d95b`, `req_a61da9ba344f`, `req_b594f9f8487c`; `req_7d8c6343dd2f` retracted by owner 2026-12-25 09:17 JST) combined atop `fup_d4becbfcb5bc` (`req_f6d7f09a5609`, `req_41fbdb1583b5`, `LAAKit 0.12.4` `48413a7`).

## Component Commits

- **wp1 (Hermes v1.1.1 forward-delta cursor, `client_turn_id` dedupe, `session.events.since` ownership)**: `/Users/laa/hq` `9888304b` (`origin/master`). Verified: `hermes_patch_manifest.py validate` (`{"ok": true, "errors": []}`), `pytest` `49 passed`, `laa-service-reload com.laa.hermes-personal` `ok (verified)`.
- **wp2 (Bridge `GET /v1/usage` non-blocking SWR)**: `/Users/laa/dev/hermes-conduit` `edfd70032` (`origin/master`). Verified: `usage.test.mjs` + `ultra2-usage.test.mjs` `26/26 PASS`, `usage-sources` + `google-pools` `58/58 PASS`, `laa-service-reload com.laa.bridge` `ok (verified)`, `npm run smoke:stability` `8/8 PASS`.
- **wp3 + wp5**: `71fe02377` combined the first Swift delta client, `client_turn_id` queue, keepalive and protected presentation store with Chat photo and Liquid Glass changes. Its gate was pre-only. The first complete descendant receipt verified for this record is `45f4ba105e87048e637994f9c1b9b71fe2a87ff2` (build `2612250346`).

## Verification & Release Train

- **Iris Visual Sign-Off**: `docs/laa/reviews/chat-liquid-glass-iris-20261225.md` (`VERDICT: PASS`, Claude Opus 5.6 XHigh across 14 real WindowServer Mac Catalyst captures).
- **Pre-release gate**: `laa-app-gate pre hortensia --src /Users/laa/dev/hermes-conduit --shots /Users/laa/work/chat-liquid-glass-iris-20261225/shots-v2 --release` (`verdict: pass`, `dirtyPre: false`).
- **Build route**: Audited local fallback (`LAA_LOCAL_BUILD_FALLBACK_REASON=xcc_quota_exhausted`; Xcode Cloud Dec 2026 free quota `0.0/1500` min; Grok Build Mac VM weekly pool `84.0% >= 80%` cap until Dec 26 UTC).
- **Interim baseline (`f76c3ead7`)**: iPhone TestFlight `0.1.15 (2612242346)` (`VALID` / `IN_BETA_TESTING` on `LAA Internal`), Mac mini `0.1.15 (2612250023)`.
- **Receipt lookup**: use the immutable product commit, not the current documentation HEAD, in `~/.local/state/laa-app-gate/hortensia/<commit>.json`. The release stage records `post.release.status`; the combined verdict is top-level `verdict`, `complete` and `releasable`.

## Track A interoperability follow-up (2026-12-26)

Product sha: 72f030755911843ed2f5dfb4fa3ef303e32d1aeb

The 20:38 JST evidence is **preflight only**, not a release. The clean `macbook+mini` macOS archive receipt at `receipts/72f030755911843ed2f5dfb4fa3ef303e32d1aeb-macos.json` confirms compilation. The notarization command did not confirm acceptance. There was no matching TestFlight readback, Mac mini installation proof or successful post gate. Use the combined delivery receipt for the SHA above or its verified successor before declaring the fix shipped.

- Hermes v1.1.1: HQ `b809f8bf`. Desktop tails and latest-page REST responses now produce matching row-bound revisions; forward reads return ordered appends or an authoritative replacement after invalidation. Both gateway and dashboard reloads were verified. The 35,000-row, access-control and turn-ID acceptance selection passed (18 tests), as did the REST selection (9 tests).
- Conduit `633c9ff23` integrated at `98a42926f` with preflight on `72f030755`. The client reads the nested numeric cursor, requests oldest-first forward pages, stores the checkpoint with its protected snapshot, and never appends an invalidated prefix. No production picker or routing change in Track A.
- Remote MacBook: 426 Catalyst tests passed, including disconnect, duplicate, cache notification and lifecycle cases. Generic iOS build passed. Bridge: 1,975 passed, one skipped, no failures. The cloud simulator handoff did not start; no local simulator ran. These checks alone do not demonstrate distribution.
