# Hortensia Staff 3D Always-Thinking Motion Load Measurement (2026-12-06)

## Verdict

- **PASS — Mac Catalyst keeps verified-silent video playback enabled (`StaffAvatarIdleAudioPolicy.catalystPlaysVerifiedSilent = true`).**
- **CPU delta (60 s video vs 60 s still):** `+0.26` points of one core (`2.36%` vs `2.10%`), well within the `<= +15.0` points limit (5-minute video average `2.59%`, `+0.49` points over still).
- **RSS growth (5 min / 300 s video):** `-45.12 MB` (`204.88 MB` -> `159.75 MB`, peak `204.88 MB`, settled in `159.75–169.06 MB`), well within the `<= +30.0 MB` limit. No memory leak observed.
- **Audio safety (BUS-332):** All 10 bundled `*-thinking-512.mov` clips were verified to contain zero audio tracks (`ffprobe -select_streams a`). On Mac Catalyst, `StaffAvatarLoop.play(_:verifySilent: true)` enforces `player.isMuted = true` and awaits a runtime `AVURLAsset.loadTracks(withMediaType: .audio)` zero-track check before starting playback; any asset with an audio track is rejected and torn down. iOS below 27 remains pinned to the still; iOS 27+ disconnects from system audio via `setDisconnectedFromSystemAudio(true)` prior to playback.

## Environment and Target

- **Host:** Mac mini (Apple Silicon, local Mac Catalyst Debug build via `scripts/laa/mac-screens.sh --build-only`, bundle id `com.laa-inc.laa.macdev`, ad-hoc signed, isolated `CFFIXED_USER_HOME`).
- **Worktree / Branch:** `/Users/laa/work/hortensia-call-3d-20261206/wt-motion` (`laa/staff-always-thinking-20261206`, based on `9c3d4e8e7` from `flw_432b43d28cba`).
- **Screen under test:** Employee chat header visible (`laa-monet`, Monet's `monet-thinking-512.mov`, 512×512, 24 fps, 3.96 s HEVC with alpha, no audio track) in a `1280×820` light-mode Catalyst window using fixtures only (no production Bridge or Hermes).
- **UI verification:** `laa-nav ui_observe` confirmed `button 'Monetの紹介'` (the employee chat header) visible on screen; `lsof -p <pid>` confirmed `monet-thinking-512.mov` remained open throughout both the 60 s and 300 s video-ON runs and was absent (`no staff .mov open`) during the still-only baseline run.

## Commands

Build (run once with `catalystPlaysVerifiedSilent = true`, and once with `catalystPlaysVerifiedSilent = false` for the still baseline):

```sh
cd /Users/laa/work/hortensia-call-3d-20261206/wt-motion
scripts/laa/mac-screens.sh --build-only \
  --out /Users/laa/work/hortensia-call-3d-20261206/mac-load \
  --build-log /Users/laa/work/hortensia-call-3d-20261206/mac-load-build.log
```

Launch (fixtures only, isolated home, Monet employee chat header visible):

```sh
CFFIXED_USER_HOME=/Users/laa/work/hortensia-call-3d-20261206/mac-load/home-video \
CONDUIT_UITEST=1 \
  /Users/laa/work/hortensia-call-3d-20261206/wt-motion/.deriveddata-macdev/Build/Products/Debug-maccatalyst/Hortensia.app/Contents/MacOS/Hortensia \
  -LAA_MAC_CHAT_FIXTURE -LAA_CAPTURE_SURFACE chat -LAA_FIXTURE_PUSH_CHAT \
  -LAA_FIXTURE_PROFILE laa-monet -laa-mac-section chats -laa-mac-window 1280x820 \
  -conduit.themePreference light
```

Sample (`ps -p <pid> -o %cpu=,rss=` every 2 s):

```sh
scripts/laa/staff-motion-load.sh <pid> 60
scripts/laa/staff-motion-load.sh <pid> 300
```

## Measurements

| Run | `catalystPlaysVerifiedSilent` | Duration | Samples (2 s) | Avg CPU (%) | Min–Max CPU (%) | RSS Start (MB) | RSS End (MB) | RSS Peak (MB) | RSS Delta (MB) | Staff `.mov` Open (`lsof`) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| Still baseline | `false` | 60 s | 31 | `2.10` | `0.90–3.10` | `226.64` | `169.38` | `226.64` | `-57.27` | none |
| Video ON (60 s) | `true` | 60 s | 31 | `2.36` | `1.40–3.50` | `241.97` | `204.89` | `242.11` | `-37.08` | `monet-thinking-512.mov` |
| Video ON (5 min RSS) | `true` | 300 s | 151 | `2.59` | `0.80–4.10` | `204.88` | `159.75` | `204.88` | `-45.12` | `monet-thinking-512.mov` |

### Threshold Check

- **CPU limit (`video <= still + 15.0` points of 1 core):**
  - 60 s window: `2.36 - 2.10 = +0.26` points (`<= 15.0`) -> **PASS**
  - 300 s window vs 60 s still: `2.59 - 2.10 = +0.49` points (`<= 15.0`) -> **PASS**
- **RSS growth limit (`<= +30.0 MB` over 5 min):**
  - 300 s window: `-45.12 MB` (`204.88 MB` -> `159.75 MB`, steady-state plateau `159.75–169.06 MB` over `t = 126–300 s`) -> **PASS**

### Note on BUS-596 (Separate Mac Chat CPU Loop)

BUS-596 tracks a separate Mac Catalyst Chat 100% CPU / `Malloc Small` growth loop observed on live sessions (`2611291528` / `2611292144`). Under this isolated fixture-only Chat screen, the still baseline averaged `2.10%` CPU (`0.90–3.10%`) and `169.38 MB` settled RSS, showing BUS-596 did not reproduce under the fixture and that verified-silent HEVC mascot playback adds `< 0.5` points of one core above the still baseline.

## iPhone Load Argument

On iPhone (iOS 27+), always playing the thinking loop does **not** increase steady-state playback load over today's implementation:

1. **Same single hardware-decoded player as today's idle loop:** Previously, every visible non-compact avatar already ran one `AVQueuePlayer` + `AVPlayerLooper` playing a 512×512 24 fps HEVC-with-alpha `.mov` (`*-idle-512.mov`, or 768 px on call). Resolving all eight `LAAStaffMotionState` cases to `*-thinking-512.mov` at `playbackRate = 1.0` keeps the exact same single 512 px 24 fps hardware decoder per visible avatar.
2. **Zero extra players or rate mutations on state transitions:** Because `LAAStaffMotionMachine.resolve` returns an identical `LAAStaffMotionDecision` across all eight states (`.idle`, `.thinking`, `.researching`, `.tool`, `.speaking`, `.listening`, `.done`, `.error`), transitioning between idle, thinking, researching, tool, speaking, listening, done, and error never spins up the standby crossfade slot (`secondaryLoop`), never reloads an `AVPlayerItem`, and never mutates `player.rate`. Previously, each transition between idle, thinking, research, and done instantiated the second slot for crossfading and restarted the player.
3. **Strict lifecycle gates unchanged:** Playback stops immediately and tears down both players whenever the avatar is hidden/offscreen (`visible == false`), the app is backgrounded or inactive (`scenePhase != .active`), Reduce Motion is enabled, Low Power Mode is enabled, the list is scrolling (`scrolling == true`), the surface is `.compact`, or the view disappears/is obscured.
4. **Known limit (280 pt call screen):** Because `*-thinking-768.mov` clips do not yet exist (`StaffAssets.thinkingLargeLoop == nil`), the 280 pt call screen enlarges the 512 px thinking clip (~2× on 3× displays) and appears slightly softer than the former 768 px idle clip; `wp4` tracks follow-up 768 px thinking assets.
