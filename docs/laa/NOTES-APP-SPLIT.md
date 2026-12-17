# Standalone Notes & Owner Tasks App — Split Architecture & Migration Spec

Status: Proposed architecture and migration plan (2026-12-17).
Scope: Splitting `Doc` (Brain & HQ) out of Hortensia into a dedicated iOS & Mac Catalyst app (`laa-notes`, floral display name TBD), pairing it with the canonical owner-task surface, and safely retiring Hortensia's `Doc` tab afterward.

> **Public-repository note:** This document intentionally omits private URLs, hostnames, device IDs, Apple account identifiers, and live personal task content. Internal project/requirement IDs and live data counts live in the private LAA Bridge store.

---

## 1. Problem Statement & Goals

Using Hortensia today requires leaving an active `Chat` or `Work` screen to browse or edit a Brain/HQ note in `Doc`, because both live inside one tab bar and one app process. Moving notes and owner tasks into a dedicated app solves this while keeping Hortensia focused on real-time communication and agent orchestration:

1. **Parallel use with Hortensia:** Instant 1-swipe switching on iPhone (preserving Chat scroll/composer and note cursor/draft independently) and true side-by-side windows on Mac.
2. **Dual-tab reference vs. editing (`Read` + `Edit`):** Browse `Brain` and `HQ` in a read-only `Read` tab while simultaneously drafting or creating notes in an independent `Edit` tab—including across different roots (`HQ` open in `Read`, `Brain` open in `Edit`).
3. **Dedicated owner tasks (`Tasks`):** Fast capture, triage, and completion of the owner's own tasks backed by the single canonical source of truth (Linear `BUS` via Bridge `/v1/linear-owner-tasks`), without introducing a second task database.
4. **Offline-first, lightweight runtime:** Reuses the existing native Markdown editor, local vault, and crash-safe save journal without bundling WebRTC, CallKit, Watch, HealthKit, WeatherKit, or large Background Assets packs.
5. **Zero premature breakage:** Hortensia's `Doc` tab remains intact until the standalone app is shipped and verified on both iPhone (TestFlight) and Mac mini (notarized DMG).

---

## 2. Key Architectural Decisions

| Topic | Decision | Rationale |
|---|---|---|
| **Runtime & platforms** | Native SwiftUI + UIKit (**iOS 17+ & Mac Catalyst**, `SUPPORTS_MACCATALYST: YES`, `DERIVE_MACCATALYST_PRODUCT_BUNDLE_IDENTIFIER: NO`) | 7 core files in `Conduit/LAA/Brain/` use UIKit directly (`LAAMarkdownTextView`, `LAAMarkdownTableEditor`, `LAABrainRenderedDocument`, `LAAMarkdownEditor`, `LAAMarkdownModel`, `LAAMarkdownStyler`, `LAABrainCreateView`). Mac Catalyst reuses all 29 files (13,658 LOC) and `LAAKit` with native IME/voice-keyboard latency and zero AppKit rewrite. |
| **Repository placement** | Dedicated **private** repo `dev/laa-notes` (not a second target in `dev/hermes-conduit`) | `hermes-conduit` is a public upstream fork of `Conduit`. A separate repo matches the rest of the LAA app portfolio, keeps app code private, isolates upstream merges, avoids rebuilding WebRTC/Watch/extensions for note edits, and grants an independent release cadence and `app-gate.json` entry. |
| **Neutral identifiers vs. display name** | Freeze neutral identifiers; isolate floral display name to a 1-line brand token (`Sources/Brand.swift`) | Prevents breaking signing, TestFlight continuity, Keychain, or deep links when naming or renaming the display brand. |
| **Backend daemon** | **None.** Reuse existing `com.laa.bridge` (localhost / tailnet) + existing Syncthing `brain` and `hq` folders | Zero new launchd service or state file to maintain. |
| **Calendar (`Schedule`)** | **Keep in Hortensia › `Plan`** (do not move into `laa-notes` v1) | `Plan` unifies `Schedule`, `Routine`, `Payments`, and `Goals` on a shared Liquid Glass timeline (`Conduit/LAA/Today/`). Keeping Calendar in `Plan` preserves that triad, keeps Google OAuth calendar scopes out of `laa-notes`, and honors the One-Home Rule (see §6). |
| **Hortensia `Doc` slot** | **Primary: 4 tabs (`Chat`, `Work`, `Plan`, `Astrantia`)**; **Alternative #2: promote `Usage` to 5th tab** for exact iPhone/Mac parity | Avoids filler tabs and follows the design principle of removing rather than backfilling (see §7). |

---

## 3. Identifiers, Entitlements & Pairing Contract

All internal identifiers stay neutral and are registered in the frozen-identifier table when provisioned:

- **Repository:** `dev/laa-notes` (private)
- **Target / Product Name (internal):** `Notes` (display name injected from `Sources/Brand.swift`)
- **Bundle ID (iOS & Mac Catalyst):** `com.laa-inc.notes` (SKU: `laa-notes`)
- **URL Scheme:** `laanotes`
  - `laanotes://doc?root=brain|hq&path=<nfc-relative-path>[#<heading>]` → opens in `Read` tab (does not clobber active draft in `Edit`)
  - `laanotes://edit?root=brain|hq&path=<nfc-relative-path>[#<heading>]` → opens/focuses in `Edit` tab
  - `laanotes://daily` → opens or exclusively creates today's `daily journal/YYYY-MM/YYYY-MM-DD.md` in `Edit`
  - `laanotes://tasks` → switches to `Tasks` tab
  - `laanotes://tasks/<uuid>` → opens task detail in `Tasks` tab
- **Keychain Services (app-private):**
  - `com.laa.notes.bridge` — Bridge base URL, device ID, bearer token
  - `com.laa.notes.brain-create-pending` — `ThisDeviceOnly` queue for ambiguous remote create writes (never dropped on guess)
- **Keychain Access Group (shared owner profile):** `$(AppIdentifierPrefix)com.laa-inc.shared` (matches Hortensia and Campanula so `LAAOwnerProfileStore` renders the owner's profile picture in the right capsule of `LAAGlassTabBar` without needing an unprovisioned shared App Group).
- **App Group (Phase 2 widgets / Share Extension only):** `group.com.laa-inc.notes`
- **App Lock Policy:** Match the LAA-wide policy (no app-owned launch/resume lock; OS, Keychain, and Bridge authentication remain the boundaries).
- **Least-Privilege Bridge Pairing (per device, once):**
  ```sh
  laa-bridge pair --name "<device> (Notes)" \
    --scopes tasks:read,tasks:write,brain:read,brain:create,brain:owner
  ```
  - Explicitly **excluded:** `sessions:*`, `decisions:*`, `studio:*`, `calendar:read`, `calendar:write`, `media:write`, `voice:transcribe`, `gui:operate`, `brain:write`.

---

## 4. Information Architecture & UX Specification

### 4.1 iPhone (440 × 956 pt baseline, iPhone 16 Pro Max)

Uses `LAAKit`'s `LAAGlassTabBar` inside a single `GlassEffectContainer`:
- **Left glass capsule:** **3 icon-only tabs** (24 pt icon, `fill` + `accent` when selected, `regular` + `textMuted` when unselected, short English `accessibilityLabel`, slide-to-switch across the bar; no horizontal swipe across page body).
  - Recommended consistent Phosphor icon set (single icon family per bar): `article` (`Read`), `pencil-simple` (`Edit`), `check-circle` (`Tasks`). *(Optional exception if the owner prefers retaining the former `Doc` glyph: verify `doc.text` rule in `hq/design/DESIGN.md` before mixing icon families.)*
- **Right glass capsule:** Shared owner profile circle opening `LAAOwnerProfileSettingsCard` + `Settings` (vault folder setup, Bridge pairing status, theme set, appearance). No gear icons inside tab screens.

#### Tab 1: `Read` (Reference & Library — read-only)
- **Independent state:** Own `NavigationStack`, root filter (`All` / `Brain` / `HQ`), search query, pinned notes, recents, expanded folders, and `LAABrainReadingPosition` scroll offsets.
- **Safety:** Tapping body text selects/copies only; never summons the keyboard or opens a write snapshot. Protects `Brain/` and `HQ/` (including `old/` archive notes) from accidental edits.
- **Top chrome (`LAAChromeIconButton`, 36 pt visual / 44 pt hit):** Root switcher, `Search` (local `LAABrainIndex` instant search + Bridge `/v1/brain/search` fallback when local vault is unavailable).
- **Inside a note:** Heading outline sheet (`Outline`), `Copy Link` (`laanotes://doc?...`), and **`Edit` handoff button** (loads that note + anchor into the `Edit` tab and switches there, without losing `Read`'s navigation stack).
- **Incoming links:** All `laanotes://doc?...` links (including citations forwarded from Hortensia `Chat` and `Unified Search`) land in `Read` so the active draft in `Edit` is never disturbed.

#### Tab 2: `Edit` (Focused Writing & Creation)
- **Independent state:** Own active document, cursor/selection, undo stack, formatting bar, and draft-recovery store (`LAABrainDraftStore`).
- **Fast note ergonomics:**
  - `Today` action: 1-tap open/exclusive-create of today's daily note (`LAABrainDailyNote.open`), jumping to the end (plus optional timestamped `## HH:mm` insert).
  - `New` (`+`) action: create Markdown note in the chosen `Brain` or `HQ` folder (default `Inbox` or current folder).
  - Compact **open-drafts switcher** in the header menu (recent active editing notes, avoiding cluttered browser tab strips).
  - Subtle 1-line `label`-tier breadcrumb (`BRAIN / DAILY JOURNAL` or `HQ / TOOLS`) so the edit target is always unambiguous; show a quiet plum `▲` indicator if viewing a read-only conflict copy (`*.sync-conflict-*`) or when only remote `brain:create` fallback is active (no local vault mounted).
  - Editor: reuses `LAAMarkdownTextView`, `LAAMarkdownFormatBar` (headings, lists, `- [ ]` toggle, quote, code, table, image attachment), and `LAAMarkdownTableEditor`.

#### Tab 3: `Tasks` (Owner Task Management)
- **Badge:** `LAANotificationBadge` on the `Tasks` tab showing count of overdue + due-today open tasks (hidden at `0`).
- **Internal 3-segment selector** (matching `LAATodaySectionSelector` / `LAAWorkSectionSelector` interactive Liquid Glass track on iPhone; crisp underline bar on Mac):
  - `Today` — Overdue (plum `▲`, never filled background) → Due Today → Upcoming (next 7 days).
  - `All` — All open owner tasks (grouped by `Date`, `Priority`, or `Genre` reusing `LAATaskGenre`).
  - `Done` — Completed / archived tasks (with `Restore`).
- **Quick capture:** Inline or floating `+` `LAAChromeIconButton` supporting title, quick due-date choices (`Today` / `Tomorrow` / `Next Week` / custom date), priority (`1–4`), Markdown description, and optional link to the currently open `Read`/`Edit` note.
- **List rows:** Direct ruled rows on paper (`1 px` bottom `rule`, no nested cards, no glass per row, no trailing `>`):
  - Left check circle (`44 pt` hit area; optimistic complete with brief undo banner).
  - Japanese title (`operating` body) + single compact metadata line (`tabular-nums` due date, short ref `T12` / `BUS-…`, priority mark if set, linked-note indicator tapping straight to `Read`).
- **Task detail (swipe-down sheet on iPhone; inspector/detail column on Mac):** Edit title, Markdown description (reusing `LAAMarkdownEditor`), due date, priority, `Complete` / `Archive`, and when an agent execution run is attached, `Open in Hortensia ↗` (`hortensia://work/...`).

### 4.2 Mac Catalyst (Desktop)

- **`NavigationSplitView`:** Left sidebar with `Read` (`⌘1`), `Edit` (`⌘2`), `Tasks` (`⌘3`), icon + 1-word English label, `LAANotificationBadge` on `Tasks`, pinned notes shortcut, and honest connection status (`Local ready` decoupled from Bridge `Connected` / `Offline`).
- **Side-by-side `Read | Edit` split (`⌘\`):** In a single window, displays `Read` on the left and `Edit` on the right simultaneously.
- **Multi-window (`UIApplicationSupportsMultipleScenes = YES`):** `⌘⇧N` opens an additional independent window (e.g., `Read` or `Tasks` window beside Hortensia `Chat`).
- **Reading measure:** Note body and editor text constrained to **`680 pt` (max `720 pt`), left-aligned** per `DESIGN.md`.
- **Keyboard shortcuts:** `⌘O` Quick Switcher (fuzzy search across Brain & HQ titles/headings), `⌘N` New Note (in `Edit`) / New Task (in `Tasks`), `⌘D` Today's Daily Note, `⌘\` Toggle `Read | Edit` split, `⌘F` Find, `⌘R` Sync tasks / refresh vault.
- **Mac-specific invariants:**
  - Handle initial `scenePhase` on cold launch (not only `onChange`).
  - Separate toolbar items for buttons and menus (never bundle a button + `Menu` in one toolbar item).
  - Publish `focusedSceneValue` **only** under `#if targetEnvironment(macCatalyst)` (prevents iPhone `TabView` redraw freeze).

### 4.3 `laa-design` Compliance Summary

- **Kit:** Pin `Vendor/LAAKit` (`LAATokens`, `LAAFonts`, `LAAKit`, currently `0.9.0`) via `dev/laa-brand-system/scripts/snapshot.py`. Never hand-code palette hex values, font sizes, or radii.
- **Themes:** All 5 `theme.sets` (`laa`, `cacao-rose`, `nympheas`, `ayame`, `encre`), light + dark, default `laa`. Tan (`ruleWarm`) for lines only (never text); plum (`attention`) for text, `▲`, and thin rules only (never filled surfaces).
- **Typography:**
  - `display` (Cormorant Garamond + Shippori Mincho): screen titles and empty-state single line only (max 3 per screen).
  - `reading` (Newsreader + Shippori Mincho): note body, Markdown editor, and task description only (iPhone `17/28`, Mac `16/26`, in-body heading `20/26`, mono `0.88x`, no italic Japanese).
  - `operating` (system font): tabs, labels, buttons, lists; `tabular-nums` for dates, counts, refs.
- **Surface discipline:** Target `>= 90%` background ground (`80%` floor); no shadows, gradients, nested cards, pill badges, emoji in chrome, or glass-on-glass; max **3** `GlassEffectContainer` clusters per screen (top bar, bottom `LAAGlassTabBar`, floating editor format bar / quick-add).
- **Controls & gestures:** `LAAChromeIconButton` / `LAAChromeIconMenu` (`36 pt` visual / `20 pt` icon / `44 pt` hit on iPhone; `28 / 16 / 28` on Mac). Swipe-down dismisses every sheet; left-edge swipe returns from pushed detail screens (disabled while actively editing text).
- **Copy:** 1–2 word English chrome labels; Japanese content, errors, and explanations; never mix JP/EN in a single control.
- **Verification:** Run `laa-design check` on all `.swift` sources and rendered 440 × 956 pt iPhone and Mac screenshots (light + dark).

---

## 5. Data, Sync & Concurrency Architecture

### 5.1 Brain & HQ Storage (Dual-Root Safe Sharing)

- **Mac:** Direct security-scoped bookmarks to `~/Brain` and `~/hq`.
- **iPhone:** Single security-scoped bookmark to the Syncthing parent folder (`On My iPhone/LAA`) containing both `Brain` and `HQ` (both are `sendreceive` Syncthing folders shared across Mac mini, MacBook Pro, and iPhone).
- **Bridge fallback (iPhone when local vault is unmounted):**
  - `GET /v1/brain/files`, `GET /v1/brain/files/{id}`, `GET /v1/brain/search`, `POST /v1/brain/files` (`brain:create`, `O_EXCL` only), `POST /v1/brain/attachments`.
  - **`brain:write` remains disabled** per [BRAIN-WRITE.md](BRAIN-WRITE.md) (no remote overwrite of existing files while Syncthing and `com.laa.vault-git-sync` are active).
  - Note: Bridge `/v1/brain` serves `Brain/` only; `HQ/` access and all in-place editing remain local via `LAABrainLocalVault` + Syncthing.
- **Key upgrade — `LAABrainWorkspaceCoordinator`:**
  - Today `LAABrainLocalVault` holds a single active `location` (`Brain` *or* `HQ`). Upgrade it to hold simultaneous root handles `[LAABrainLocalVault.Location: VaultHandle]` wrapped by a single `@MainActor LAABrainWorkspaceCoordinator` sharing one `LAABrainSaveCoordinator` and `LAABrainSaveJournal`.
  - **Same-file Read/Edit rule:** `Read` never acquires a write snapshot. When `Edit` commits a save for `(vault, path)` via `NSFileCoordinator` + atomic exchange swap, the coordinator publishes `didSave(vault, path, contentHash)` so `Read` refreshes while keeping `LAABrainReadingPosition`. While `Edit` has unsaved changes for the note open in `Read`, `Read` displays a subtle non-blocking status line (`Draft open in Edit`).
  - **Multi-window Mac rule:** Opening the same `(vault, path)` in a second `Edit` window binds to the same active document buffer (or opens read-only with a `Focus active editor` action) so two windows never race on disk.
  - **Syncthing hygiene note:** Both `brain` and `hq` folders currently omit explicit `maxConflicts` (defaulting to 10 in Syncthing). Keep `*.sync-conflict-*` detection read-only in the UI and avoid remote overwrite paths.

### 5.2 Owner Tasks Storage & Single Source of Truth

- **Canonical API:** Bridge `/v1/linear-owner-tasks` (`GET`, `POST`, `PATCH` with `If-Match: updatedAt`, `POST /{id}/complete`, `archive`, `restore`) backed by Linear team `BUS`.
- **Offline resilience:** Local cache + lightweight persistent `TaskOutboxStore` (reusing `LAALinearTaskMutation`, `Idempotency-Key`, and `If-Match` readback reconciliation, **without** depending on Hortensia's `ComposerDraftStore`).
- **Orphaned legacy store cleanup:** In Hortensia today, `LAAWorkHub` renders `LAALinearTasksView` (`/v1/linear-owner-tasks`), while `LAAOwnerTasksView` (`/v1/owner-tasks`, backed by `owner-tasks.json`) is referenced only by `LAAWorkView`, which currently has **zero callers**. `laa-notes` must **not** read/write both stores in parallel. During Phase 1, triage/migrate any remaining open `owner-tasks.json` rows into Linear `BUS` (via a one-time operator migration or explicit single-run import banner) and stop writing to `owner-tasks.json` for owner tasks.
- **No `Date <=` / `Date >=`:** Enforce `check-weak-date-ops.sh` (use `<` comparisons and `LAALinearTask.today()` `YYYY-MM-DD` strings).

### 5.3 Source Extraction & Coupling Audit (`Conduit/LAA/`)

Verified against `hermes-conduit` `HEAD`:
- **`Conduit/LAA/Brain/`:** 29 Swift files, **13,658 LOC**.
  - **Zero dependencies** on `AppState`, `HermesClient`, `WebRTC`, `V2*`, or `ComposerDraftStore`.
  - **54 external symbol references** grouped into 4 tiny adapter boundaries:
    1. Bridge transport & pairing (`LAABridgeSession`, `LAABridgeClient`, `LAABridgeKeychain`, `LAABridgeError`, `LAABridgeHTTPError`, `LAABridgeIdempotencyKey`, `LAABridgeResponse`, `LAAPairingView`, `LAABridgeConnectPrompt`, `LAAReconnectNotice`).
    2. Design & chrome wrappers (`LAAColor`, `LAACopy`, `LAAChromeIconButton`, `LAAChromeIconMenu`, `LAAChromeToolbarItem`, `LAACloseButton`, `LAAListDivider`, `LAAListRow`, `LAALoadingDots`, `LAAMacEmptyDetail`, `LAAMacListDetail`, `LAASearchField`, `LAASectionHeader`, `LAASettings*`, `LAATabHeader*`, `LAATactile*`, `LAAAppActivityState`, `LAADateText`, `LAADeviceCopy`, `LAADesktopMetrics`, `LAASpacing`, `LAASelectedTheme`, plus tokens already in `LAAKit`).
    3. Doc links & search (`LAAChatDocLinks`, `LAAChatDocLinkTouch`, `LAADocTarget`, `LAASearchNormalizer`, `LAASearchRouter`, `LAAMarkdownLiteralBoundary`, `LAAMarkdownLiteralTyping`).
    4. Minimal host shims (`AppLocalization`, `LAAMacSectionCommands`, `LAALabCaptureFixture`).
- **Task files (`Conduit/LAA/Work/`):** 8 active files for Linear owner tasks (`LAALinearTask.swift`, `LAALinearTaskCache.swift`, `LAALinearTaskRoute.swift`, `LAALinearTasksView.swift`, `LAATaskBoard.swift`, `LAATaskRows.swift`, `LAATaskRun.swift`, `LAATaskSessionReferences.swift`). Coupling outside `LAAKit`/`LAABridgeSession` is limited to `ComposerDraftStore`/`LAAWorkDrafts` (replace with `TaskOutboxStore`), `LAAStaff` (replace with lightweight staff display enum or cross-app link), and `LAAWorkSession` (URL handoff to Hortensia).
- **Existing tests to migrate/review:** 33 unit test files in `ConduitTests/` matching `brain|markdown|doc|task`, plus 16 UI test files in `ConduitUITests/` referencing `brain`/`Doc`.
- **Single-copy discipline:** Once `Conduit/LAA/Brain/` is copied into `dev/laa-notes`, place a **feature freeze** (critical bugfixes only) on `hermes-conduit/Conduit/LAA/Brain/` until Phase 3 deletion.

### 5.4 Target Repo Blueprint (`dev/laa-notes`)

```text
dev/laa-notes/
├── AGENTS.md -> ../../AGENTS.md
├── PROJECT-RULES.md
├── SESSION-HANDOFF.md
├── project.yml                  # XcodeGen (iOS 17+ & Mac Catalyst, Swift 6)
├── Vendor/
│   ├── laa-kit.pin.json         # Pinned via laa-brand-system/scripts/snapshot.py
│   └── LAAKit/
├── App/
│   ├── NotesApp.swift           # @main, WindowGroup (multi-scene), openURL (laanotes://)
│   ├── Brand.swift              # Single-line floral display name token
│   ├── Info.plist               # CFBundleURLSchemes: [laanotes], UIApplicationSupportsMultipleScenes
│   ├── Notes-iOS.entitlements   # keychain-access-groups: [$(AppIdentifierPrefix)com.laa-inc.notes, $(AppIdentifierPrefix)com.laa-inc.shared]
│   └── Notes-Mac.entitlements   # Same + Developer ID hardened runtime
├── Sources/
│   ├── Shell/                   # NotesPhoneShell (LAAGlassTabBar), NotesMacShell (NavigationSplitView + Read|Edit split)
│   ├── Bridge/                  # Minimal Bridge client (brain + linear-owner-tasks + pairing)
│   ├── Vault/                   # LAABrainWorkspaceCoordinator (dual-root), LAABrainLocalVault, SaveCoordinator, SaveJournal
│   ├── Brain/                   # Migrated Read & Edit views, Markdown editor/table/styler, DailyIntent, DocLinks
│   ├── Tasks/                   # TasksTabView, LAALinearTask*, LAATaskBoard, LAATaskRows, TaskOutboxStore
│   └── Design/                  # Thin host chrome wrappers referencing LAAKit
├── Tests/                       # Migrated Brain/Markdown/Save/Task unit tests
└── scripts/                     # testflight.sh, mac-release.sh, check-weak-date-ops.sh, check-brand.sh
```

---

## 6. Calendar Inclusion Evaluation

**Decision: Keep Calendar (`Schedule`) inside Hortensia › `Plan`.**

1. **Cohesion of `Plan`:** `Conduit/LAA/Today/` tightly unifies `Schedule`, `Routine`, `Payments`, and `Goals` (shared Liquid Glass timeline, `Now` line, overlap packing, `timeline-category` tints, plus `LAANextEventWidget` in HortensiaWidgets). Extracting only `Schedule` splits the daily/monthly planning view; extracting all four recreates a bloated super-app inside `laa-notes`.
2. **One-Home Rule:** Hortensia › `Plan` is the single Home for *time & commitments*; `laa-notes` is the single Home for *thinking, knowledge & personal tasks*.
3. **Least privilege:** `laa-notes` never requests Google Calendar scopes (`calendar:read` / `calendar:write`) or carries 600+ KB of `Today/` code.
4. **Cross-app bridge:** Tapping a task due date can offer `Open in Plan ↗` (`hortensia://today/schedule?date=YYYY-MM-DD`); Hortensia's `LAATodayView.openBrain` forwards to `laanotes://daily`.
5. **Revisit trigger:** If daily time-blocking later proves frequent friction between `Tasks` and `Schedule`, add a compact **read-only** "Next event / today's count" summary row inside `Tasks › Today` (or time-block via Bridge) rather than duplicating the full calendar UI.

---

## 7. Hortensia Navigation After Removing `Doc`

Current top-level navigation:
- **iPhone (`LAATab.destinations`):** `Chat`, `Work`, `Plan`, **`Doc`**, `Astrantia` (5 tabs; `Usage` is in the Chat header).
- **Mac (`LAAMacSection.allCases`):** `Chat` (`⌘1`), `Work` (`⌘2`), `Plan` (`⌘3`), **`Doc`** (`⌘4`), `Astrantia` (`⌘5`), `Usage` (`⌘6`).

Options for removing `Doc`:

| Option | iPhone Bottom Tabs | Mac Sidebar | Assessment |
|---|---|---|---|
| **A. Keep 4 tabs (Recommended)** | `Chat` · `Work` · `Plan` · `Astrantia` | `Chat` · `Work` · `Plan` · `Astrantia` · `Usage` (`⌘1–⌘5`) | Matches `DESIGN.md` ("do not add; remove when in doubt"), gives `LAAGlassTabBar` cleaner breathing room on 440 pt (`4 × 64 = 256 pt` + `56 pt` profile capsule), keeps `Usage` 1 tap away in Chat header, and avoids filler. |
| **B. Promote `Usage` to 5th tab (Strong #2)** | `Chat` · `Work` · `Plan` · `Astrantia` · `Usage` | Same 5 (`⌘1–⌘5`, **exact parity**) | Best choice if the owner checks AI quota meters constantly and prefers identical top-level nav on iPhone and Mac (also simplifies the Chat header). |
| **C. Split `Drive` out of `Astrantia`** | `Chat` · `Work` · `Plan` · `Drive` · `Astrantia` | 6 items (`⌘1–⌘6`) | Reuses `LAATab.source`, reduces Drive taps by 1, but re-expands Mac sidebar; less urgent since `hortensia://drive?...` links jump directly to files. |
| **D. Launcher tab / scratchpad / `Search`** | — | — | **Reject.** Violates the One-Home Rule, turns a tab into a cross-app jump, or duplicates existing `Search` / `⌘K`. |

Additionally, once `laa-notes` `Tasks` is live, slim Hortensia's `Work` sub-tabs from `Projects / Sessions / Decisions / Tasks` to **`Projects / Sessions / Decisions`** (pure AI orchestration), optionally keeping a single read-only owner-task count link (`laanotes://tasks`) rather than a second task editor.

---

## 8. Cross-App Handoff & Hortensia Cutover Impact (Phase 3)

Files in `hermes-conduit` touched when removing `Doc` (only after Phase 1 is shipped and verified):
- **Navigation & shell:** `Conduit/LAA/LAATab.swift`, `Conduit/LAA/LAAAppShell.swift`, `Conduit/LAA/LAACopy.swift`, `Conduit/LAA/Mac/LAAMacSection.swift`, `Conduit/LAA/Mac/LAAMacShell.swift`, `Conduit/LAA/Mac/LAAMacSidebar.swift`, `Conduit/LAA/Today/LAATodayView.swift` (`openBrain` → `laanotes://daily`).
- **Link forwarding & search:** `Conduit/LAA/Chat/LAAChatDocLinks.swift`, `Conduit/LAA/Search/LAASearchRouter.swift`, `Conduit/LAA/Search/LAASearchEngine.swift`, `Conduit/ConduitApp.swift` — forward `laa://doc`, `laa://brain`, `hortensia://doc`, and `hortensia://brain` to `laanotes://...` with a calm Japanese alert if `laa-notes` is not installed.
- **Pending queue & frozen identifiers:** Drain/migrate any item stored under `LAABrainPendingStore` (`com.laa.hortensia.brain-create-pending` and `com.laa.conduit.brain-create-pending`). Both are **frozen identifiers** in `hq/tools/HARNESS.md`; update the table (with owner confirmation / zero-pending proof) before removing `Conduit/LAA/Brain/LAABrainPendingStore.swift` so `check_frozen_identifiers.py --app Hortensia` passes.
- **Docs & tests:** Remove `Conduit/LAA/Brain/` (29 files) and orphaned `Conduit/LAA/Work/LAAWorkView.swift` / `LAAOwnerTasksView.swift` (once legacy `owner-tasks.json` is retired); update the 6 referencing sections in `docs/FEATURE_MAP.md`, `ConduitTests/`, `ConduitUITests/`, `scripts/test-timings.json`, and HQ docs (`HARNESS.md`, `inventory.yaml`, `APP-RELEASE.md`, Brain guides).
- **Bridge unchanged:** Keep `/v1/brain/*` and `/v1/linear-owner-tasks/*` running unchanged for `laa-notes` and agents.

---

## 9. Phased Execution & Rollback Plan

1. **Phase 0 — Registration & Spec (complete):** Dedicated Bridge project and phased requirements registered; this specification committed; `Conduit/LAA/Brain/` untouched.
2. **Phase 1 — Bootstrap & First Shipping Pair (`dev/laa-notes`):**
   - Resolve decisions: floral display name, Hortensia Doc-slot option (A vs. B), legacy `owner-tasks.json` triage, and private repo / Apple Developer Portal App ID provisioning.
   - Freeze non-critical edits to `hermes-conduit/Conduit/LAA/Brain/`.
   - Scaffold `dev/laa-notes`, migrate `Brain/` (with dual-root `LAABrainWorkspaceCoordinator`) and `Tasks/` (with `TaskOutboxStore`), wire `Read` / `Edit` / `Tasks`, `laanotes://`, `Open Daily Note` AppIntent, and Mac split/multi-window.
   - Pass `laa-design check` (code + 440 × 956 iPhone & Mac light/dark captures), `check-weak-date-ops.sh`, unit tests, and `laa-app-gate pre notes`.
   - Ship **iPhone TestFlight (priority)** + **Mac mini notarized DMG**; verify pairing, Brain/HQ dual-root Read+Edit, and Linear task round-trip.
3. **Phase 2 — Note & Task Craft:** `Read` → `Edit` quote/wikilink insertion, 1-tap promote selection / `- [ ]` to Linear task with backlink, daily-note task strip, widgets, Share Extension, Spotlight indexing.
4. **Phase 3 — Hortensia Cutover:** Apply §8 only after Phase 1 is verified live and `LAABrainPendingStore` is empty. Pass `check_frozen_identifiers.py`, `check-feature-map.py`, `laa-console integrity`, and `laa-app-gate pre hortensia`. Ship paired Hortensia iPhone TestFlight + Mac mini DMG.
5. **Rollback:** Pre-cutover Hortensia TestFlight build (90-day window) and Mac rollback `.app` snapshot stay immediately restorable because Bridge routes and Syncthing `Brain`/`HQ` folders are not destructively altered.
