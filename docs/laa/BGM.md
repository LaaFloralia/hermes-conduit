# Lofi Work-BGM Sources (`Hortensia`)

Hortensia's profile settings card plays free, public, direct HTTPS internet-radio streams (lofi / chillhop / instrumental chillout beats) natively through Apple's `AVPlayer` and `MediaPlayer` frameworks on both iPhone and Mac.

- **Decision**: `dec_454dc89315efc3dc` (`Lofi BGMの音源経路`, option 1 — free public internet-radio direct HTTPS streams played natively in-app).
- **Cost**: **¥0 / $0** — all stations are free public broadcasts funded by their operators (broadcast advertising / GEMA & GVL licensing handled by the operator). No paid subscription, no API key, no user account, and no third-party SDK are used.
- **Public repo safety**: every URL committed to `Conduit/LAA/BGM/LAABGMCatalog.swift` is a public broadcast endpoint published by its operator.
- **Scope of use**: private, personal, non-commercial, non-redistributing playback on the owner's own devices only; Hortensia does not record, cache, re-stream, frame, or strip operator audio.

## Adopted Catalog (Verified 2026-12-06)

Every entry below was verified on `2026-12-06` directly against the operator's own website (legal terms & published stream URLs) and tested live over HTTPS (`HTTP 200`, `audio/mpeg`, stereo 44.1 kHz MP3 validated with macOS CoreAudio `afinfo`).

| ID | Station Name | Operator | Direct HTTPS Stream URL | Operator Terms & Stream Policy URL | Check Date | Terms Confirmation Summary |
|---|---|---|---|---|---|---|
| `fluxfm-chillhop` | FluxFM ChillHop | Plattform für regionale Musikwirtschaft GmbH (FluxFM, Berlin) | `https://streams.fluxfm.de/Chillhop/mp3-128/streams.fluxfm.de/` | [Nutzungsbedingungen](https://www.fluxfm.de/nutzungsbedingungen/) / [Empfang & Streams](https://www.fluxfm.de/empfang/) / [Stream Directory](https://streams.fluxfm.de/) | 2026-12-06 | `empfang/` explicitly invites listening via external players using the published `streams.fluxfm.de` URLs; `nutzungsbedingungen/` §3 permits free private personal use (non-commercial, no redistribution/framing). |
| `fluxfm-electronic-chillout` | FluxFM Chillout | Plattform für regionale Musikwirtschaft GmbH (FluxFM, Berlin) | `https://streams.fluxfm.de/klubradio/mp3-128/streams.fluxfm.de/` | [Nutzungsbedingungen](https://www.fluxfm.de/nutzungsbedingungen/) / [Empfang & Streams](https://www.fluxfm.de/empfang/) / [Stream Directory](https://streams.fluxfm.de/) | 2026-12-06 | Same FluxFM external-player invitation (`empfang/`) and private-use terms (`nutzungsbedingungen/` §3); reduced-BPM electronic chillout channel. |
| `ilovemusic-chillhop` | I Love Chillhop | I Love Music (Jan-Christian Zeller, Köln) | `https://play.ilovemusic.de/ilm_ilovechillhop/mp3-192/` | [Impressum / Urheberrecht](https://ilovemusic.de/impressum/) / [Stream-URLs](https://ilovemusic.de/streams/) | 2026-12-06 | `streams/` explicitly publishes MP3 stream addresses for external players and speakers; `impressum/` permits private non-commercial use and prohibits public playback, copying, or embedding in third-party public platforms. |
| `ilovemusic-chillout-beats` | I Love Chillout Beats | I Love Music (Jan-Christian Zeller, Köln) | `https://play.ilovemusic.de/ilm-ichillout_beats/mp3-192/` | [Impressum / Urheberrecht](https://ilovemusic.de/impressum/) / [Stream-URLs](https://ilovemusic.de/streams/) | 2026-12-06 | Same I Love Music external-player stream list (`streams/`) and private-use terms (`impressum/`); lounge & chill beats channel. |
| `lautfm-lofi` | laut.fm Lofi | laut.ag (Konstanz) | `https://lofi.stream.laut.fm/lofi` | [Nutzungsbedingungen](https://laut.fm/pages/terms_and_conditions) / [Station](https://laut.fm/lofi) | 2026-12-06 | `terms_and_conditions` §2 covers free listening with GEMA/GVL paid by laut.ag; §6 limits use to private, non-commercial purposes and prohibits embedding streams on third-party websites. Direct `AVPlayer` playback for private personal listening preserves the stream unmodified. |
| `lautfm-lofi-beats` | laut.fm Lofi Beats | laut.ag (Konstanz) | `https://lofi-beats.stream.laut.fm/lofi-beats` | [Nutzungsbedingungen](https://laut.fm/pages/terms_and_conditions) / [Station](https://laut.fm/lofi-beats) | 2026-12-06 | Same laut.ag private-use terms (`terms_and_conditions` §2, §6); 24/7 instrumental lofi hip-hop and jazz chords for study/focus. |
| `lautfm-lofi-radio` | laut.fm Lofi Radio | laut.ag (Konstanz) | `https://lofi-radio.stream.laut.fm/lofi-radio` | [Nutzungsbedingungen](https://laut.fm/pages/terms_and_conditions) / [Station](https://laut.fm/lofi-radio) | 2026-12-06 | Same laut.ag private-use terms (`terms_and_conditions` §2, §6); continuous instrumental jazz/chillhop/ambient stream. |

## Excluded / Dropped Candidates (2026-12-06)

- **SomaFM** (`somafm.com`): explicitly excluded after checking `https://somafm.com/contact/tos.html` (updated Sep 4, 2026), which states: *"We can't grant permission for third-party SomaFM clients or applications, even noncommercial ones."*
- **Ambient Sleeping Pill** (`ambientsleepingpill.com`): direct stream links are HTTP-only (`http://radio.stereoscenic.com/...`) without published HTTPS/legal terms.
- **Nightride FM** (`nightride.fm`), **RauteMusik** (`rm.fm`), **bigFM** (`bigfm.de`), **Chillsky** (`chillsky.com`): dropped because complete operator terms permitting direct HTTPS playback in a private external app could not be confirmed on the operator's own site (SPA/403/missing terms or no published direct HTTPS stream URL).
- **Local CLI wrappers / video extractors**: excluded per `dec_454dc89315efc3dc` (Mac-only and outside official playback paths).

## Architecture & Audio Exclusivity

- **Catalog**: `Conduit/LAA/BGM/LAABGMCatalog.swift` holds the static list of 7 stations above.
- **Player**: `Conduit/LAA/BGM/LAABGMPlayer.swift` (`@MainActor ObservableObject`) drives `AVPlayer` behind `LAABGMPlaybackEngine`, publishes `MPNowPlayingInfoCenter` metadata, and handles `MPRemoteCommandCenter` play, pause, stop, toggle, and next-track commands. Never autoplays at launch.
- **Failure handling**: On stream failure or startup timeout, `LAABGMPlayer` skips to another unattempted random station (each station tried at most once per user action) and settles in `.failed` if none succeed (no retry loop).
- **Voice/Call exclusivity**: `VoiceAudioSessionCoordinator` ranks `.backgroundMusic` just above `.wakeListening` and below `.standalonePlayback`, `.conversationPlayback`, and `.conversationCapture`. Whenever any voice conversation, Haru/Local/Gemini/Classic call, CallKit native call, Read Aloud, dictation, or voice-message recording acquires audio (or an `AVAudioSession` interruption begins), BGM immediately pauses (`.pausedForVoice`), clears Now Playing, and releases its lease. When audio ownership returns to free (and after `interruptionEnded` with `.shouldResume` for external interruptions), BGM waits ~1.5 s before resuming — and never resumes if the user manually stopped it.
