# Hortensia Track A + Track B Combined Release Record (2026-12-25)

Scope: `fup_cae0b4cb952f` (`req_ea763c88d95b`, `req_a61da9ba344f`, `req_b594f9f8487c`; `req_7d8c6343dd2f` retracted by owner 2026-12-25 09:17 JST) combined atop `fup_d4becbfcb5bc` (`req_f6d7f09a5609`, `req_41fbdb1583b5`, `LAAKit 0.12.4` `48413a7`).

## Component Commits

- **wp1 (Hermes v1.1.1 forward-delta cursor, `client_turn_id` dedupe, `session.events.since` ownership)**: `/Users/laa/hq` `9888304b` (`origin/master`). Verified: `hermes_patch_manifest.py validate` (`{"ok": true, "errors": []}`), `pytest` `49 passed`, `laa-service-reload com.laa.hermes-personal` `ok (verified)`.
- **wp2 (Bridge `GET /v1/usage` non-blocking SWR)**: `/Users/laa/dev/hermes-conduit` `edfd70032` (`origin/master`). Verified: `usage.test.mjs` + `ultra2-usage.test.mjs` `26/26 PASS`, `usage-sources` + `google-pools` `58/58 PASS`, `laa-service-reload com.laa.bridge` `ok (verified)`, `npm run smoke:stability` `8/8 PASS`.
- **wp3 (Hortensia Swift forward-delta return, `client_turn_id` send queue, quiet-typing keepalive, file-protected `SessionPresentationCache`) + wp5 (Chat photo luminance & full Liquid Glass unification + Iris observed `VERDICT: PASS`)**: Combined directly in the release commit containing this record (`git rev-parse HEAD` matches `~/.local/state/laa-app-gate/hortensia/<HEAD>.json` with `complete=true, releasable=true, post.status='pass'`).

## Verification & Release Train

- **Iris Visual Sign-Off**: `docs/laa/reviews/chat-liquid-glass-iris-20261225.md` (`VERDICT: PASS`, Claude Opus 5.6 XHigh across 14 real WindowServer Mac Catalyst captures).
- **Pre-release gate**: `laa-app-gate pre hortensia --src /Users/laa/dev/hermes-conduit --shots /Users/laa/work/chat-liquid-glass-iris-20261225/shots-v2 --release` (`verdict: pass`, `dirtyPre: false`).
- **Build route**: Audited local fallback (`LAA_LOCAL_BUILD_FALLBACK_REASON=xcc_quota_exhausted`; Xcode Cloud Dec 2026 free quota `0.0/1500` min; Grok Build Mac VM weekly pool `84.0% >= 80%` cap until Dec 26 UTC).
- **Interim baseline (`f76c3ead7`)**: iPhone TestFlight `0.1.15 (2612242346)` (`VALID` / `IN_BETA_TESTING` on `LAA Internal`), Mac mini `0.1.15 (2612250023)`.
- **Combined Track A + Track B build**: Shipped sequentially from this commit via `scripts/laa/testflight.sh` (iPhone-first) + `scripts/laa/mac-release.sh --arm64-only` + `laa-mac-place --app laa --target both --macbook-optional --apply`, with full ASC `VALID`/`IN_BETA_TESTING`/`expirationDate` readback, `verify_mac_release.py --app laa --macbook-auxiliary`, and `laa-app-gate post hortensia` recorded in `~/.local/state/laa-app-gate/hortensia/<HEAD>.json`.
