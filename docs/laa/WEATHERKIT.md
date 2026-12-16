# Fukuoka City weather (WeatherKit)

2026-12-15 owner request (`req_028fc1e87242` item 1): show Fukuoka City weather
as an **icon-only** display in the Hortensia Chat tab header and in a widget,
with Apple Weather attribution, entitlements, and timeline refresh, on iPhone
and Mac (Catalyst).

## Surface

| Where | Code | Behaviour |
|---|---|---|
| Chat tab header | `Conduit/LAA/Chats/LAAChatWeatherButton.swift`, inserted in `Conduit/LAA/Chats/LAAChatsContent.swift` (`LAATabHeaderRow` trailing cluster) | One glass chrome icon button (`laa.chats.weather`) next to Usage and Search; no text. Tapping opens the compact detail sheet (`laa.weather.detail`, `laa.weather.attribution`). Cached reading renders immediately; while the first reading loads a muted placeholder keeps the layout stable; on failure the icon stays hidden. |
| Widget | `ConduitWidgets/LAA/LAFukuokaWeatherWidget.swift` (`ConduitWidgetKind.fukuokaWeather = "com.laa-inc.laa.widgets.fukuoka-weather"`), registered in `ConduitWidgets/LauncherWidgets.swift` under `#if LAA_BUILD` | Families: `systemSmall`, `accessoryCircular`, `accessoryRectangular`. Icon only, with the Apple Weather combined mark (or a compact attribution link when the mark image has not downloaded). |
| Shared model/cache | `LAAWeather/LAAFukuokaWeather.swift` | Fukuoka City hall coordinates `33.5902, 130.4017`; `WeatherService.shared.weather(for:including:.current)`; Japanese condition wording for VoiceOver/attribution sheet; App Group file cache; 30-minute cache TTL and a single in-flight refresh per process. |

## Attribution

WeatherKit requires the Apple Weather mark and a link to the legal attribution
page on every surface that shows WeatherKit data:

- The shared refresher fetches `WeatherService.shared.attribution` after each
  successful weather fetch and stores `serviceName`, `legalPageURL`,
  `legalAttributionText`, and downloads `combinedMarkLightURL` /
  `combinedMarkDarkURL` into the App Group container.
- The header's detail sheet (`LAAFukuokaWeatherSheet`) shows the official
  combined mark in the current color scheme, links `Apple Weather` to the
  `legalPageURL`, and prints `legalAttributionText`; while offline it keeps a
  link to `https://weatherkit.apple.com/legal-attribution.html` and the
  fallback line.
- The widget draws the cached combined mark (light/dark by color scheme) and
  falls back to a `Weather` link to the legal page. Both use the official
  mark images rather than drawing a substitute logo.

## Entitlements and signing

`com.apple.developer.weatherkit` is set to `true` in:

- `scripts/laa/entitlements/Hortensia.entitlements` (iOS app; `com.laa-inc.laa`)
- `scripts/laa/entitlements/Hortensia-mac.entitlements` (Mac Catalyst app)
- `scripts/laa/entitlements/HortensiaWidgets.entitlements` (widget; `com.laa-inc.laa.widgets`)

The App Store Connect API `bundleIdCapabilities` endpoint rejects
`WEATHERKIT` with `409 ENTITY_ERROR.ATTRIBUTE.TYPE`; automatic signing under
the LAA team (`PAW258GB42`, `-allowProvisioningUpdates` in
`scripts/laa/testflight.sh` / `scripts/laa/mac-release.sh`) must add the
WeatherKit capability to both App IDs and refresh the profiles. Verify the
exported profiles contain `com.apple.developer.weatherkit` before upload; if
automatic signing cannot add it, enable WeatherKit for `com.laa-inc.laa` and
`com.laa-inc.laa.widgets` in the Apple Developer portal and archive again.
WeatherKit also needs the App Store Connect WeatherKit service accepted for the
app ID; the runtime reports errors through the normal cache fallback, never a
crash.

Runtime root cause and fix (2026-12-15): the `Capabilities` checkbox for
WeatherKit was checked, but the separate **App Services** tab (WeatherKit: "Access the Apple Weather service.") was unchecked on both `com.laa-inc.laa`
(`TFQS8HQ24S`) and `com.laa-inc.laa.widgets` (`H8BMJ8Q2B6`). Mac logs showed
`com.apple.weather:AuthService` `Failed to generate jwt token` and the icon
stayed hidden. After enabling WeatherKit under App Services on both App IDs
(22:05 and 22:10 JST), the existing signed builds fetched WeatherKit without
a rebuild: Mac `2612151132` logged `Stored new JWT token` and `Successfully
created product tuple`, wrote `fukuoka-weather-v1.json` (`くもり`, 9.99°C)
and both attribution marks into `group.com.laa-inc.laa.launcher`, and showed the
accessibility button `福岡市の天気、くもり` in the Chat header (detail sheet
`Apple Weather` link present). iPhone TestFlight `2612151055` showed
`laa.chats.weather` with `福岡市の天気、くもり` and the attribution hint on the
Chat tab. Changing App Services invalidated the old provisioning profiles:
regenerate them before the next archive (Xcode automatic signing for iOS;
`mac-profiles.py` creates a new ACTIVE `MAC_CATALYST_APP_DIRECT` profile when
none is active).

On 2026-12-16 01:32/01:42 UTC, fresh profiles were generated for
`com.laa-inc.laa` and `com.laa-inc.laa.widgets` (store + development) with the
WeatherKit entitlement; TestFlight **2612160142** built with them. On that
build the small **Hortensia weather widget** (`com.laa-inc.laa.widgets.fukuoka-weather`)
was added to the iPhone 16 Pro Max Home Screen; accessibility read back
`福岡市の天気、くもり, 画像` and `Apple Weather, 画像`, and the screenshot
showed only the weather glyph inside the widget with the Apple Weather mark
below. The header icon stays icon-only; attribution is in the detail sheet.
The later builds **2612160326** / **2612160359** include the same widget and
the Background Assets proof line in the detail sheet.

## Refresh and caching

- App header: reads the App Group cache on init; `.task` and scene activation
  call `LAAFukuokaWeatherRefreshCoordinator.refresh(force: false)`, which hits
  WeatherKit only when the cached reading is missing or older than 30 minutes.
  A successful new reading calls `WidgetCenter.reloadTimelines(ofKind:)`.
- Widget: `getTimeline` awaits the same coordinator, reads the attribution and
  mark cache, and schedules the next timeline at `now + 30 minutes`.
- Store files in the App Group container (`group.com.laa-inc.laa.launcher`
  unless `ConduitLauncherAppGroup` overrides): `fukuoka-weather-v1.json`,
  `fukuoka-weather-attribution-v1.json`,
  `fukuoka-weather-mark-light.png`, `fukuoka-weather-mark-dark.png`.

## Tests and debug fixtures

- `ConduitTests/LAAFukuokaWeatherTests.swift`: store round trip, 30-minute
  freshness boundary, attribution URL/cache, mark light/dark separation, and
  a label for every `WeatherCondition.allCases` case.
- `-LAA_UI_TEST_WEATHER` (DEBUG only; launch argument or environment
  `LAA_UI_TEST_WEATHER=1`): seeds a sunny 22° fixture reading without calling
  WeatherKit. Never active in release builds.
- `macOS` Catalyst and iOS Debug/Release compile the same shared file; the
  widget target compiles `LAAWeather/LAAFukuokaWeather.swift` directly.

## Not used

`Conduit/Cards/RichInfoCardViews.swift` has an upstream relay `RichWeatherCard`
that is not WeatherKit and is intentionally untouched.
