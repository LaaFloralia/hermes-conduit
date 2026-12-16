# Apple-hosted Background Assets (up to 200 GB)

Owner request `req_028fc1e87242` item 2 (2026-12-15): use Apple Developer
Program Apple-hosted Background Assets (up to 200 GB) to separate delivery of
heavy assets and voice models for Hortensia, Campanula and Journal.

## What is implemented here (Hortensia)

1. **Hosted pack registry** — `Shared/Assets/LAAHostedAssetPackIDs.swift`
   (`LAAHostedAssetPackID.hortensiaStaffMotion`,
   `LAAHostedAssetPackID.hortensiaVoiceJapanese`).
2. **Downloader extension** — target `ConduitBackgroundAssets`
   (`ConduitBackgroundAssets/BackgroundDownloadHandler.swift`) is an
   ExtensionKit extension using StoreKit's `StoreDownloaderExtension`
   (Apple-hosted variant; never implements inherited `BADownloaderExtension`
   methods). `shouldDownload` accepts only IDs in `LAAHostedAssetPackID`.
   Embedded at `Hortensia.app/Extensions/HortensiaBackgroundAssets.appex`
   (iOS) and the same extension folder in the Catalyst app.
   `scripts/laa/BackgroundAssets-Info.plist` uses
   `EXExtensionPointIdentifier = com.apple.background-asset-downloader-extension`;
   `scripts/laa/entitlements/HortensiaBackgroundAssets.entitlements` carries
   only the shared App Group `group.com.laa-inc.laa.launcher`.
3. **App client** — `Conduit/LAA/Assets/LAAAssetPackClient.swift`
   - `LAAAssetPackBootstrap.activateIfNeeded()` touches
     `AssetPackManager.shared` at app shell appearance (iOS/macOS 26+), which
     opts the app into automatic essential/prefetch management.
   - `LAAAssetPackClient` (iOS/macOS 26.4+) lists Apple-hosted packs
     (`manifest.assetPacks` on 27+, `allAssetPacks` on 26.4),
     checks `assetPackIsAvailableLocally`, calls
     `ensureLocalAvailability(of:requireLatestVersion:)` for on-demand packs,
     and reads pack files via `contents(at:searchingInAssetPackWithID:)` or
     `url(for:)`. Older OS versions degrade to bundled assets.
4. **Asset lookup integration with fallback** — `StaffAssetResolver` in
   `Conduit/LAA/Staff/StaffAssets.swift` resolves `staff/<name>/*` from the
   app bundle first; if a bundled file is absent (the post-upload cleanup
   step), it resolves the same relative path from a downloaded asset pack
   (`AssetPackManager.shared.url(for:)`). This lets the bundled copies be
   removed in the release where the pack goes live without breaking older OS
   versions or offline bundles. Tests and unsigned hosts skip
   `AssetPackManager` because it requires a team ID.
5. **Pack manifest** — `scripts/laa/asset-packs/hortensia-staff-motion.json`
   packages `docs/laa/assets/staff` (65.4 MB source: 20 MB staff `.mov` loops +
   PNG/HEIC stills; destination `staff`, platform iOS only in the v2 manifest, policy
   `prefetch` on `firstInstallation` and `subsequentUpdate`) under
   `HortensiaStaffMotion`. Apple asset pack identifiers must be dot-free
   developer names (App Store Connect rejects dotted identifiers such as
   `com.laa-inc...` as invalid URL parameter values). `sourceRoot` is relative
   to the manifest (`../../..`). Validate with:

   ```sh
   xcrun ba-package evaluate scripts/laa/asset-packs/hortensia-staff-motion.json
   xcrun ba-package package scripts/laa/asset-packs/hortensia-staff-motion.json \
     --output-path /Users/laa/work/hortensia-background-assets-$(date +%Y%m%d)/hortensia-staff-motion.aar
   ```

   Verified 2026-12-15: evaluate lists all 96 files; package writes a 62 MB
   `.aar`.

6. **Packaging script** — `scripts/laa/package-background-assets.sh` evaluates
   and packages every `scripts/laa/asset-packs/<name>.json` (excluding
   `registry.json`) into an output directory (default
   `work/background-assets-<YYYYMMDD>/`).

## Apple-hosted vs self-hosted

- Apple-hosted packs are associated with the app's App ID and uploaded as
  `.aar` archives to App Store Connect; the system downloads and manages them
  (200 GB per app entitlement/asset catalog per the request; the system may
  evict and re-download). The app never hosts a manifest server.
- Self-hosted packs would use `BADownloaderExtension` with
  `downloadsForRequest:manifestURL:extensionInfo:` and a `BAManifestURL`
  Info.plist key plus `ba-package download-manifest`; not chosen here because
  the requirement is Apple-hosted.
- Pack IDs are per App ID: a pack uploaded under `com.laa-inc.laa` is visible
  only to Hortensia and its extensions. Campanula and Journal (different App
  IDs) must each add their own `StoreDownloaderExtension` target and upload
  packs under their own app record; they can reuse the manifest format,
  packaging script and `AssetPackManager` client pattern, not Hortensia's pack
  IDs. Their manifests/registry entries are documented below and are not
  embedded in Hortensia.

## Registry and other apps

`scripts/laa/asset-packs/registry.json` lists all planned packs and their
owning app record. For reference, the separation plan is:

| App | Pack ID | Policy | Contents / source | Status |
|---|---|---|---|---|
| Hortensia (`com.laa-inc.laa`) | `HortensiaStaffMotion` | prefetch | `docs/laa/assets/staff` (65.4 MB, 96 files: staff motion loops + stills) | v2 (iOS-only, version UUID `9da3e8af-1c42-44aa-9076-a24b55c92ba0`) `READY_FOR_TESTING`, supersedes v1 (`ITMS-91148` removed). Runtime readback verified on iPhone 16 Pro Max TestFlight `0.1.15 (2612160528)` (`2026-12-16T09:46:35Z`) |
| Hortensia (`com.laa-inc.laa`) | `HortensiaVoiceJapanese` | on-demand | Japanese TTS/STT weights if bundled (currently Qwen3-TTS/Whisper run on the Mac host, not in the iOS app) | ID reserved; no manifest until weights ship in-app |
| Campanula (own App ID) | `CampanulaVoiceJapanese` | on-demand | Campanula voice/model resources | separate app record; add its own extension |
| Journal (own App ID) | `JournalMedia` | on-demand | Journal heavy media / exports | separate app record; add its own extension |

## Upload and release steps (requires ASC credentials)

1. Build the archive:
   ```sh
   xcrun ba-package package scripts/laa/asset-packs/hortensia-staff-motion.json \
     --output-path /tmp/hortensia-staff-motion.aar
   ```
2. Upload under the Hortensia App ID `6828276003` with Xcode's `altool`
   (supports asset packs in Xcode 27):
   ```sh
   xcrun altool --upload-asset-pack /tmp/hortensia-staff-motion.aar --apple-id 6828276003 <auth flags>
   xcrun altool --asset-pack-status --apple-id 6828276003 \
     --asset-pack-identifier HortensiaStaffMotion --version <version>
   ```
   Authentication flags come from the existing ASC key flow (never echo keys).
3. Wait for the asset pack to process and be associated with the app version
   in App Store Connect; then archive the app with the extension (already in
   `project-laa.yml`) and verify on a device that the pack downloads
   (`LAAAssetPackClient.availablePacks()` / `assetPackIsAvailableLocally`).
4. Keep `docs/laa/assets/staff` bundled for Developer ID Macs and older OS
   versions. Before excluding files for any supported App Store target, verify
   `assetPackIsAvailableLocally` and read a known file explicitly from the pack.
   Staff animation alone is not proof: `StaffAssetResolver` prefers bundled files.
5. For a future on-demand pack (voice models), call
   `try await LAAAssetPackClient.shared.ensureLocalAvailability(of: .hortensiaVoiceJapanese)`
   before first use and read files with `contents(at:in:)` / `url(at:in:)`.

## Known limits / residual

- `HortensiaStaffMotion` v1 was uploaded and reached `READY_FOR_TESTING`.
  On TestFlight **2612151055**, the app group's accessible
  `Library/Caches/com.apple.BackgroundAssets` directory had zero entries
  before and after foreground use. This view cannot establish the state of
  system-managed storage. No pack-specific runtime read has been observed.
- v2 was re-packaged after the iOS-only manifest change (the app is iOS
  TestFlight + Developer ID Catalyst; macOS asset packs are not delivered to
  Developer ID builds) and reached `READY_FOR_TESTING` as iOS-only,
  superseding v1 (`ITMS-91148` platform-discrepancy warning).
- TestFlight **2612160326** (and later builds **2612160359** / **2612160528**)
  includes the probe plus a compact proof line in the WeatherKit detail sheet
  (`laa.weather.assetpack.proof`), recording `availableBefore`/`availableAfter`,
  `manifestPackIDs`, `ensureResult`/`ensureError`, `packContentsBytes`,
  `packContentsPrefixHex`, `packURL` and `isInsideBundle`.
- Verified real-device readback (2026-12-16): copied
  `Library/Caches/laa-asset-pack-runtime.json` from iPhone 16 Pro Max
  (iOS `27.2.1 (24B156)`, TestFlight `0.1.15 (2612160528)`) via `devicectl`:
  `timestamp: "2026-12-16T09:46:35Z"`, `availableBefore: true`,
  `availableAfter: true`, `manifestPackIDs: ["HortensiaStaffMotion"]`,
  `packFileExists: true`, `isInsideBundle: false` (read from
  `InternalDaemon` staging for `staff/monet/monet-idle-512.mov`),
  `packContentsBytes: 385966`, and
  `packContentsPrefixHex: "00000014667479707174202000000200"` — exact size and
  16-byte header match against `docs/laa/assets/staff/monet/monet-idle-512.mov`.
  Bundled copies remain intentionally retained for Developer ID Mac Catalyst
  builds and older OS versions (< iOS 26).
- A Developer ID signature is not an App Store receipt. Since `4392de4e6`,
  receipt-less Mac Catalyst builds skip the manager to avoid a validation trap.
- The app writes its runtime probe to App Group
  `Library/Caches/laa-asset-pack-runtime.json` on launch (and on App Group
  copies via `xcrun devicectl device copy from --domain-type
  appGroupDataContainer --domain-identifier group.com.laa-inc.laa.launcher`).
  The report records `availableBefore`/`after`, the manifest pack IDs,
  `ensureResult`/`ensureError`, a pack-scoped read of
  `staff/monet/monet-idle-512.mov` (`packContentsBytes`) and whether that URL
  is inside the app bundle. `ensureLocalAvailability` is attempted when the
  prefetched pack is not yet local; remove the probe after the TestFlight
  device proof if a persistent diagnostic is not wanted.
- `AssetPackManager` requires a signed team ID; unsigned local test hosts
  skip it (guarded by `XCTestConfigurationFilePath`/`XCTestBundlePath`).
- `AssetPackManager` APIs are iOS/macOS 26+, so `project-laa.yml` keeps the
  iOS 17 / macOS 14 deployment baseline with `@available` guards and bundled
  fallback.
