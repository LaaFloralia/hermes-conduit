# 2026-12-06 Hortensia 通話「Disconnected」張り付き調査・対処記録

## 1. 事象と事実・推論の分離

### 事実（ログ・コード確認済み）

1. `/Users/laa/Library/Logs/laa-hermes-voice.log` にて、2026-12-06 に `LAA_VOICE_EXIT ... code=255 signal=TERM` が 10 回（13:37 時点で 9 回、13:41 に追加 1 回）記録されている。直後に `LAA_VOICE_START` が走り、`speech backend ready` まで **8,489〜19,005 ms**（2026-12-05 の記録を含めると **8,489〜23,396 ms**）を要している。
2. これらはクラッシュではなく、同時稼働していた音声調整セッションによる `/Users/laa/hq/harness/hermes-personal-voice.py` の編集に伴う再読込（`SIGTERM`）である。
3. 根拠ログ抜粋（`/Users/laa/Library/Logs/laa-hermes-voice.log` 原文引用）:

```text
LAA_VOICE_EXIT 2026-12-05T22:44:05+0900 wrapper=1310 code=255 signal=TERM
LAA_VOICE_START 2026-12-05T22:44:05+0900 wrapper=39816
2026-12-05 22:44:31,318 INFO laa.voice speech backend ready pid=39832 startup_ms=23396
...
LAA_VOICE_EXIT 2026-12-06T09:46:46+0900 wrapper=31071 code=255 signal=TERM
LAA_VOICE_START 2026-12-06T09:46:46+0900 wrapper=63496
2026-12-06 09:46:56,627 INFO laa.voice speech backend ready pid=63513 startup_ms=8489
...
LAA_VOICE_EXIT 2026-12-06T13:22:52+0900 wrapper=65062 code=255 signal=TERM
LAA_VOICE_START 2026-12-06T13:22:52+0900 wrapper=67464
2026-12-06 13:23:12,653 INFO laa.voice speech backend ready pid=67477 startup_ms=19005
LAA_VOICE_EXIT 2026-12-06T13:28:39+0900 wrapper=67464 code=255 signal=TERM
LAA_VOICE_START 2026-12-06T13:28:39+0900 wrapper=82472
2026-12-06 13:28:51,686 INFO laa.voice speech backend ready pid=82502 startup_ms=10527
LAA_VOICE_EXIT 2026-12-06T13:32:35+0900 wrapper=82472 code=255 signal=TERM
LAA_VOICE_START 2026-12-06T13:32:35+0900 wrapper=92648
2026-12-06 13:32:46,913 INFO laa.voice speech backend ready pid=92689 startup_ms=9503
LAA_VOICE_EXIT 2026-12-06T13:37:35+0900 wrapper=92648 code=255 signal=TERM
LAA_VOICE_START 2026-12-06T13:37:35+0900 wrapper=97059
2026-12-06 13:37:51,604 INFO laa.voice speech backend ready pid=97093 startup_ms=13612
LAA_VOICE_EXIT 2026-12-06T13:41:54+0900 wrapper=97059 code=255 signal=TERM
LAA_VOICE_START 2026-12-06T13:41:54+0900 wrapper=5676
2026-12-06 13:42:07,596 INFO laa.voice speech backend ready pid=5697 startup_ms=11121
```

### 推論

- 社長が 2026-12-06 13:28 JST 頃に Monet へ発信して「Disconnected」になった事象は、上記の `13:28:39`〜`13:28:51`（`startup_ms=10527`）の起動窓に Local Live 経路の発信が重なったことによるもの、と時刻一致から推論している。

## 2. アプリ側の欠陥（6 点）

1. `GeminiLiveConversationController.start()` は `availability()` が非利用または例外を返すと即 `.failed` に入り、音声サービスの起動完了を待たない。
2. `LocalLiveSession.maximumReconnectAttempts` が `3`（バックオフ合計 `1 + 2 + 4 = 7` 秒）で、音声バックエンド起動時間（最大 23.4 秒）に届かない。
3. `LAAEmployeeVoiceHost.livePhase` が `.failed` と未予約 `.idle` をすべて単一の汎用文言「音声に接続できませんでした」に潰していた。
4. `LAAEmployeeCallCoordinator.receive(_:)` が `.failed` 後の非失敗更新を無視するため、一度失敗すると画面が「Disconnected」に固定された。
5. `LAAEmployeeCallView` の失敗画面には「End」しかなく、1 タップ再接続ができなかった。
6. `HaruLiveSession` の既定 `handshakeTimeout` が 5 秒で短すぎた。

## 3. サーバー無変更の判断と対処方針

- **サーバー無変更の判断**: `com.laa.hermes-personal-voice`（`hq/harness/hermes-personal-voice.py`）および `conduit_push` プラグインは別作業（音声調整）の所有範囲であり、再読込による 10〜24 秒の起動時間自体は運用上今後も起こり得る。したがってサーバー側・launchd 構成には一切手を触れず、クライアント（Hortensia）側で起動待ち・原因分類・自動再試行・1 タップ再接続を完結させる。
- **生サーバー文言の非露出**: すべての失敗は `LAACallFailureCause` の固定日本語文言 9 種へ分類し、サーバーや例外の生メッセージは画面へ出さない。
- **CallKit 安全性**: Local Live の自動インプレース再試行（最大 1 回）は、`app.localLiveController.$phase` の同期監視で失敗を捕捉し、`voicePlacedCalls.canStartVoice(callStart)` を確認した上で既存の `app.laaCallHandoff` をピン留めする（`laaHaruCallFailed` と同じ仕組み）。これにより再試行の起動待ち中も `isLiveVoiceCallActive` / `isPhoneVoiceCallRunning` が維持され、CallKit が途中で切断されない。また CallKit の終了・音声無効化やユーザーによる End 時は即座に中断・解除される。

## 4. 全失敗分岐の一覧

| ファイル | シンボル | 発火条件（トリガー） | 旧挙動 | 新挙動 |
|---|---|---|---|---|
| `Conduit/LAA/Call/LAAStaffCallEngine.swift` | `LAAStaffCallEngineStore.refresh()` / `AppState.laaStaffCallRoute(profile:surface:)` | Bridge `GET /v1/calls/engine` が 2 秒超タイムアウト・到達不能・404 | 前回キャッシュまたは `.fallback`（Local Live）へフォールバック。Haru は古いキャッシュからは使わない | 維持（全エンジン OFF で `nil` 時は `LAAEmployeeVoiceHost.prepareOpen` が `.failedCause(.noEngine)` を返し、非再試行の「通話の接続先がありません」を表示） |
| `Conduit/LAA/Call/LAAEmployeeVoiceControl.swift` | `LAAEmployeeVoiceControl.start(_:)` / `waitForLocalReadiness` / `LAAEmployeeVoiceHost.checkLocalReadiness` | `local_live` 計画で発信時、`app.localLiveClient.status()` が `available == false` または一時例外（502/503/504・接続拒否・オフライン・Mac 未接続） | 起動待ちせず `openVoiceConversation` → `localLiveController.start()` で即 `.failed("音声に接続できませんでした")` | 最大 35 秒・1.5 秒間隔でポーリング。`.connecting` と `voiceNote = "音声サービスを起動しています…"` を維持し、準備完了で発信。35 秒超過で原因別 `.failed`（再試行可）。`pluginMissing` や非一時原因（認証拒否など）は即失敗。`end()` で即キャンセル。Haru 計画は待たない |
| `Conduit/LAA/Call/LAAEmployeeVoiceControl.swift` | `LAAEmployeeVoiceHost.livePhase` / `LAAEmployeeVoiceControl.refresh()` | 表示中ライブコントローラが未予約 `.idle`（`scheduled == false`） | 即 `.failed("音声に接続できませんでした")` | `open` から 2 秒以内または自動再試行中は `.connecting` を維持し、2 秒経過後も `.idle` なら原因分類した `.failed`（`adopt()` 時は従来どおり即時 `.failed` で閉じられる） |
| `Conduit/LAA/Call/LAAEmployeeVoiceControl.swift` | `LAAEmployeeVoiceHost.livePhase` / `classifyLiveControllerFailure` | Local Live / Gemini Live / Qwen Live / Grok Live / Haru Live の各シートが `.failed(raw)` へ遷移 | すべて汎用文言「音声に接続できませんでした」に潰す | `awaitingConsent` → `.consentNeeded`、`hostIssue == .pluginMissing` → `.noEngine`、`Local Live` の `hostIssue == .notSetUp` → `.serviceStarting`、Haru 失敗コード・HTTP ステータス・`URLError`・文言種別から 9 種の `LAACallFailureCause` へ分類し固定日本語文言を表示 |
| `Conduit/LAA/Call/LAAEmployeeVoiceControl.swift` | `LAAEmployeeVoiceControl.maybeStartAutoRestart` / `observeLocalLiveFailure` / `restartLocalLive` | 表示中の Local Live（Haru フォールバック後を含む）が起動予算内（35 秒未満）に一時原因で `.failed`、自動再試行未使用（0/1）、`voicePlacedCalls.canStartVoice(callStart)` が成立 | `.failed` で固定され回復しない | 同期的に `laaCallHandoff` をピン留めして `.reconnecting` + 起動中注記を表示、準備完了を待ってから `localLiveController.start()` を 1 回だけ再実行。2 回目の失敗や予算超過・非一時原因・CallKit 終了済みは再試行せず `.failed` を表示 |
| `Conduit/LAA/Call/LAACallModel.swift` | `LAAEmployeeCallCoordinator.receive(_:)` / `retry()` | `.failed` 画面からユーザーが「再接続」をタップ | 失敗画面に End のみ。`.failed` 後の更新もすべて無視 | `failure?.retryable == true` の時のみ新 `context.id` で同一社員・同一会話のまま即 `.connecting` に切替（旧コンテキストの `.ended` は ID 不一致で無視）、`control.end()` 後に `unavailableReason == nil` を最大 3 秒待って同意プロンプト無しで `control.start(new)`。非再試行原因（マイク拒否・同意待ち・接続先なし）では無操作 |
| `Conduit/LAA/Call/LAAEmployeeCallView.swift` | `LAAEmployeeCallView.body` / `status(_:)` | `.failed` 状態での画面表示 | 「Disconnected」下に汎用文言、下部 4 ボタンは End のみ有効 | 「Disconnected」下に `cause.message` を表示。`failure?.retryable == true` の時は状態と操作ボタンの間に標準 LAA ボタン「再接続」（`laa.call.retry`）を表示。接続中・再接続中は注記を表示。マスコット 3D は `mascotSize = 280` / 枠 `288` / `surface: .call` |
| `Shared/LocalLive/LocalLiveSession.swift` | `LocalLiveSession.maximumReconnectAttempts` / `retry(after:error:)` | 通話開始・通話中の WebSocket 切断またはアップグレード失敗（非拒否） | `maximumReconnectAttempts = 3`（バックオフ合計 7 秒）で諦めて `.failed` | `#if LAA_BUILD` で `maximumReconnectAttempts = 6`（`1+2+4+8+8+8 = 31` 秒、非 LAA は `3` を維持） |
| `Shared/LocalLive/LocalLiveSession.swift` | `LocalLiveSession.handle(_:connection:)` / `refusalMessage(_:)` | `session.update` 拒否・HTTP 404（plugin missing）・readiness check タイムアウト（90 秒）・Hermes 未経由応答 | 即 `.failed(message)`（リトライ対象外） | 維持。`LAAEmployeeVoiceControl` 側で `noEngine` / `serviceStarting` / `unknown` へ分類して固定文言を表示 |
| `Conduit/LAA/Call/HaruLive/HaruLiveSession.swift` | `HaruLiveSession.init` / `performHandshake` / `classifyHandshakeClose` / `handleMidCallDrop` | Haru ハンドシェイク遅延、HTTP 401/403/404/409、WS クローズコード `1008`/`4001`/`4002`/`4003`/`4004`、通話中切断 | `handshakeTimeout` 既定 5 秒。HTTP 401 は 1 回再取得、409/`4004` は `.busy`、403/404/`1008`/`4001`〜`4003` は `.authRejected`、通話中切断は 1 回回復後 `.connectionLost`、致命失敗時に `onFatalFailure` で標準エンジンへ 1 回フォールバック | 既定 `handshakeTimeout` を 15 秒へ延長。フォールバック先が無いまま Haru の `.failed(kind.rawValue)` が露出した場合も `haruFailureCode` で `.busy` / `.authRejected` / `.serviceStarting` / `.unknown` へ分類 |
| `Conduit/LAA/Call/AppState+LAAHaruCall.swift` | `AppState.laaHaruCallFailed(_:)` | Haru 致命失敗時の Local Live / Gemini Live へのフォールバック | `laaCallHandoff` で CallKit を維持して `openLocalLiveConversation` を呼ぶが、その直後に Local Live が音声サービス起動中で落ちると回復できない | フォールバック後の `showLocalLiveSheet` も `LAAEmployeeVoiceControl` の自動インプレース再試行（D）対象となり、起動待ち後に `localLiveController.start()` を 1 回再実行 |
| `Conduit/LAA/Call/LAAEmployeeVoiceControl.swift` + `Conduit/Voice/VoiceConversationController.swift` | `LAAEmployeeVoiceHost.status(_:audio:)` / `failedForAudioInterruption` | Classic Voice の `.failed(raw)`（マイク拒否・ゲートウェイ障害・音声割り込み） | `failedForAudioInterruption == true` は `.connected` 扱い、それ以外の `.failed` は汎用文言「音声に接続できませんでした」 | `failedForAudioInterruption == true` は従来どおり割り込み復帰待ち（`.connected`）を維持。その他の `.failed(raw)` は `LAACallFailureCause.classify` でマイク拒否・Mac 未接続・オフライン・認証・不明へ分類 |
| `Conduit/Voice/GeminiLive/GeminiLiveConversationController.swift` | `captureInterrupted()` / `Phase.paused` | ライブ通話中の音声割り込み（他通話・アラーム・Siri） | `.paused` へ移行し、`livePhase` が `.connected` として扱い、割り込み終了後に自動再開 | 維持（失敗扱いしない） |

## 5. 未検証事項

- 実機（iPhone TestFlight / Mac mini 導入版）での `com.laa.hermes-personal-voice` 再起動窓（`LAA_VOICE_START`〜`speech backend ready`）に合わせた発信・自動回復・失敗画面「再接続」タップの確認は、本作業パッケージ（wp1）の範囲外であり、統合・配信パッケージ（wp4）の実機検証（`evidence/call-live.md`）で実施する。
- シミュレータ実行は 2026-11-27 方針により廃止されているため、`ConduitTests/LAAEmployeeCallRecoveryTests.swift`・`HaruLiveVoiceTests.swift`・`HermesVoiceGatewayTimeoutTests+LocalLive.swift`・`ConduitUITests/LAAStaffCallUITests.swift` は `laa-app-gate pre hortensia` の iOS/Catalyst Release ビルドと `scripts/laa/test-call-recovery.swift` の単体実行、`plan-tests.py validate` により検証している。
- `ConduitTests/LAAEmployeeCallPlanTests.swift`（本パッケージ所有外）の `testHeaderUsesCallKitThenLocalLiveForBotChatWithoutSwitchingWorkspace` は `offlineLocalLive(app)` で `available: false` を返すモックを使用しており、35 秒の起動待ち導入に伴い将来 XCTest を直接走らせる際は同テストのモック調整が必要。
