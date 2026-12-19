# iPhone voice operator (PoKI-based design, first slice)

Date: 2026-12-19. Status: first implementation; loopback runner not yet installed on the owner's iPhone.

## Goal

Keep the existing iPhone control path (`laa-phone`, RoamRun/device-control) intact, and let
Hortensia's live voice call (Monet's agent) operate the iPhone **from the phone itself** by voice,
with no Mac or outside host in the loop.

## Reference

PoKI (`JosssphZhou/poki`, AGPL-3.0-only, Swift). Relevant pieces:

- `PokiCore` (look/do/approvals) and the in-process iOS 27 automation path.
- `PokiLauncher` (Rust) launches and keeps a WebDriverAgent runner alive; `PokiTunnel` exposes the
  phone's developer services on loopback `127.0.0.1:8100`.
- Physical-iPhone verification in PoKI is limited (Chinese UI portrait, some dropped taps,
  bottom-bar taps failing 4/4); drag/pinch not measured.
- PoKI uses private XCTest/testmanagerd interfaces and needs a sideload/development-signed build;
  it is not a TestFlight/App Store path. No PoKI code is copied into Conduit here.

## Access path chosen for the first slice

```
Hortensia live voice tool (operate_iphone)
        │  on-device only
        ▼
LAAIPhoneOperatorClient ── HTTP loopback http://127.0.0.1:8100 ──▶ WebDriverAgent-compatible runner
        │                                                           (separate sideloaded app on this iPhone)
        └─ refuses any host other than 127.0.0.1:8100
```

- The client accepts only `http://127.0.0.1:8100` (failable init).
- `look` reads WDA `/source`, parses visible elements (type, label, value, frame), omits values of
  secure text fields, and reads `/wda/activeAppInfo`.
- `do` supports `tap` (x/y or visible label), `type`, `swipe`, `launch`, `home`.
- The tool is offered only on iPhone (`UIDevice` idiom phone, not Mac Catalyst) and only after the
  owner turns it on in Settings > Calendar & phone > iPhoneの音声操作 (default off, persisted in
  `UserDefaults` key `laa.iphoneOperator.enabled`). The settings section has a connection check
  that probes only the loopback runner.
- Each action requires a non-empty last spoken user turn in the current call.

## Safety boundary

Refused in `LAAIPhoneOperatorPolicy` before any runner request:

- passwords/passcodes/OTP/2FA/CVV, Face ID/Touch ID, sign out, erase/reset;
- payments, purchases, transfers, banking, card/account numbers;
- deletion, publishing/posting/sending, contracts/cancellation, legal actions;
- launching wallet/banking/authenticator/password-manager apps;
- text over 400 characters, unknown actions, swipe duration over 2 seconds.

These actions need the owner's own hands. The policy is fail-closed and unit-tested.

## Verification

- `ConduitTests/LAAIPhoneOperatorTests.swift` covers loopback-only URL validation, probe, XML
  parsing and secure-value hiding, policy refusals, and tool look/tap/type guards against a stubbed
  loopback runner.
- Existing `laa-phone` path is untouched.
- Not yet verified: a real on-device WDA runner, because it requires a separate sideloaded
  development-signed runner app. PoKI's own physical-iPhone results are partial; expect dropped
  taps and verify on the owner's phone before relying on it.
