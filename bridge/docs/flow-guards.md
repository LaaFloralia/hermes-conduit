# Requirement Flow Guards & Completion Report Delivery

This document describes the thin ETRIEL-derived guards added to the requirement flow and the delivery hardening for `monet.report` completion notifications.

## 1. Configuration & Fixed Limits

Shipped defaults live in `bridge/src/flow/requirement-flow.json` under `guards`. Both flow guards ship **disabled** (`enabled: false`) so rollback is a single config toggle with zero code change.

```json
"guards": {
  "failureIndex": {
    "enabled": false,
    "maxEntries": 200,
    "maxAgeDays": 30,
    "maxPerPrompt": 3
  },
  "multiStageVerify": {
    "enabled": false
  },
  "limits": {
    "maxRunningPackages": 3,
    "maxRework": 2,
    "maxWaitMinutes": 60,
    "scope": "owned-files-only",
    "permissions": "unchanged"
  }
}
```

### Hard Clamping Rules (`bridge/src/flow/config.mjs`)

No HQ override, runtime path, or model output can raise limits above the shipped ceilings (`SHIPPED_LIMITS`):

| Field | Shipped ceiling / fixed value | Override above ceiling |
| --- | --- | --- |
| `maxRunningPackages` / `guards.limits.maxRunningPackages` | `3` | Clamped to `3` |
| `maxRework` / `guards.limits.maxRework` | `2` | Clamped to `2` |
| `guards.limits.maxWaitMinutes` | `60` | Clamped to `60` |
| `guards.limits.scope` | `"owned-files-only"` | Clamped to `"owned-files-only"` |
| `guards.limits.permissions` | `"unchanged"` | Clamped to `"unchanged"` |
| `guards.failureIndex.maxEntries` | `200` | Clamped to `200` |
| `guards.failureIndex.maxAgeDays` | `30` | Clamped to `30` |
| `guards.failureIndex.maxPerPrompt` | `3` | Clamped to `3` |

Lowering numeric limits below the shipped ceiling (for example `maxRework: 1`) remains permitted. No 40-agent parallelism and no self-modification of prompts, config, code, or limits exist anywhere in the flow.

## 2. Failure Index (`bridge/src/flow/failure-index.mjs`)

- **Storage**: `<Bridge state dir>/flow-failure-index.json` (mode `0600`, atomic locked JSON via `createJsonFile`).
- **Triggers**: Recorded on each rework verdict, failed package (`dispatch:*` / stopped flow), and failed `laa-verify` gate when `guards.failureIndex.enabled` is `true`.
- **Entry shape**: `{ id, at, firstAt, count, flowId, packageId, repo, kind, signature, signatureKey, preconditions, preconditionHash, refutation, evidence, byPackage }`.
- **Hygiene**: Secrets (tokens, API keys, Bearer headers, JWTs, private keys) are redacted and owner texts (`title`, `details`, `ownerText`) are scrubbed before persistence. Bounded by count (`<= 200`) and age (`<= 30` days), deduplicated by normalized `signature`.
- **Prompt injection**: On package dispatch and rework, at most 3 matching entries (`maxPerPrompt <= 3`) are included in the prompt as `known failure / precondition / how to refute`.
- **Identical-retry guard**: Blocks **only** an identical retry (same `packageId`, same normalized `signature`, unchanged `preconditions`). Blocked retries do not resend the same follow-up; they escalate through the existing delegable Decision Board path (`【任せられる】`). If preconditions change (for example a new commit in `CHANGED`), retry proceeds.
- **Improvement proposals**: Repeated or blocked failures emit an idempotent proposal (`flow-failure-proposal:<signatureKey>`) to the existing `findings` store only. Prompts, config, code, and limits are never edited automatically.

## 3. Multi-Stage Verification (`bridge/src/flow/verify-stages.mjs`)

When `guards.multiStageVerify.enabled` is `true`, a `verified` verdict on a session event is accepted **only** when all three stages are recorded:

1. **Stage 1 (`stage1_laa_verify`)**: Existing `laa-verify` gate pass (or explicit `stages.stage1` with `status: "passed"` and concrete automated check evidence). When `laa-verify` passes mechanically on a flow package while `multiStageVerify` is enabled, it hands back to Monet (`state: "stage1_passed"`) instead of auto-completing so Stages 2 and 3 run.
2. **Stage 2 (`stage2_original_question_match`)**: Verifier checks each verbatim owner item (`ownerText` / acceptance / linked `ownerItems`) against observed artifacts/outputs, never against the session summary alone (`basis: "summary"` is rejected).
3. **Stage 3 (`stage3_independent_lineage`)**: Verifier route must belong to a different model family from the package's implementing profile (`google` vs `anthropic` vs `lab`), choosing between `verifier.route` and `verifier.fallbackRoute`. If neither configured route differs in family, a deterministic command check (`stage3.deterministicCheck: true`, `stage3.command`) is required **and** must be stated in the verdict `note`.

If any stage is missing or invalid, `verified` is downgraded to `rework` naming the missing stage(s). `parseVerdict` (`bridge/src/flow/parse.mjs`) stays backwards-compatible and adds one optional `stages` object.

## 4. Completion Report Delivery (`bridge/src/notify/report-delivery.mjs`, `bridge/src/notify/completion-report.mjs`)

- **JST night-quiet (22:00–07:00 JST)**: Uses the same JST quiet window and existing `LAA_BRIDGE_PROACTIVE_NIGHT_BEHAVIOR` preference (`quiet` vs `defer`, default `defer`) as `notify/proactive.mjs`.
  - `quiet`: Sends silently (`lv: "p"`).
  - `defer`: Defers until `07:00 JST` (`deliverAfter`), sending zero pushes during night hours.
- **Duplicate suppression**: Identical reports within the 6-hour dedupe window (and permanently via `owner-notifications.json` `reports` ledger) are suppressed and recorded in `monet-report-delivery.json` (`suppressions`) plus structured logs.
- **Single resend path**: Both undelivered daytime reports and night-deferred reports are routed through the **one existing resend path**: `owner-notifications.json` `pending` flushed by the existing `flushOwnerNotifications` 30-second loop (`bridge/src/routes/index.mjs`). No second queue and no new resend timer are added.
- **Why `all-staff-report-debt.mjs` is not used as the push queue**: `all-staff-report-debt.mjs` is a pure zero-I/O detector over All Staff follow-up items (`fup_*`) rather than a push delivery transport, and routine completion reports are kept separate from All Staff chat display (2026-12-05 22:54 JST owner directive).

## 5. Activation & Rollback

### Enable (HQ override)
Set `guards.failureIndex.enabled` and `guards.multiStageVerify.enabled` to `true` in `/Users/laa/hq/harness/requirement-flow.json`. `flowConfigReader` reloads on mtime change, and restarting Bridge applies it cleanly across open flows.

### Instant Rollback
Set both flags back to `false` in `/Users/laa/hq/harness/requirement-flow.json`:

```json
"guards": {
  "failureIndex": { "enabled": false },
  "multiStageVerify": { "enabled": false }
}
```

No code revert, data migration, or state deletion is required.
