# 社員への電話

Monetを含む10社員（Monet・Argus・Morgan・Shannon・Merlin・Talos・Ada・Fermi・Iris・Veritas）に加え、専用窓口のMonet（無検閲・`laa-monet-uncensored`）もそれぞれの個別チャット通話画面から発信できる（計11音声スロット。Monet（無検閲）はAll Staff等のグループ通話には入らず、通常Monetの私的データ・記憶・端末道具・Web検索・他チャットとは厳格に分離し、**Mac mini Local Live専用（18765 Qwen3-TTS `monet-uncensored` ＋ローカルOllama `qwen3.5-abliterated:4b`）へ恒久固定**してHaru Live・Gemini LiveをクライアントとBridgeの両面で完全遮断する）。通話のエンジンはMacの設定（`~/.config/laa/staff-call-engine.json`）で決まり、切り替えにアプリの配信は要らない。GPT-Liveは使わない（D-42。LAA版では選べず、起動もできない）。Monet · Dotsは2026-11-26にアプリから外れた。アプリ内通話の既定は通常Monet。

## エンジン

| エンジン | 状態 | 動き |
|---|---|---|
| Haru Live（`haru_live`） | 主軸（昇格後。`promoted: true` かつ `order` 先頭） | Mac Bridge（`POST /v1/calls/haru/connect`）から短命の認証付きWSS接続許可を受け、一時Colab GPU上のHaru-122Bへ16kHz/24kHz PCM16で全二重通話する。機密情報・会話履歴・Doc・SOUL・道具は一切送らず、録音・履歴保存もしない（通話中は「機密NG・記録なし」を表示）。`requireStaffVoice`（既定 `true`）と `strict: true` により、社員別の参照音声スロットが `custom_slot` として確認できない場合（Bridgeの `503 haru_voice_slot_unavailable` またはVMの `setup_ack` エラー／スロット・モード不一致）は既定の合成声で続けず、1回だけ標準エンジンへ切り替える。VM停止中に `autoStart: true` の場合はその通話を予備エンジンで開始しつつ、裏で単一実行の `POST /v1/calls/haru/start`（1日30 CU・月300 CUの上限および残高1,000 CU下限ガード付き）を1回だけ送り、準備ができた次の通話からHaruを使う。設定画面から手動起動・停止・スロット準備数（例: 9/9）を確認でき、機密の相談や対象外社員（`excludedStaff`）は通常の通話へ切り替えられる |
| Local Live（`local_live`） | 稼働（オフライン・機密対応の予備、Qwen3-TTSはポート `18766`） | Macの音声サーバー（リアルタイム橋渡し `18765`／Qwen3-TTS `18766`）が聞き取りと読み上げを行い、各発話はその社員のHermesチャットで処理する。社員のモデル・人格・道具をそのまま使い、外部の音声モデルへ送らないので機密の話題とオフライン時の予備を担う |
| Gemini Live（`gemini_live`） | 予備（設定で有効時、`gemini-3.8-live`） | Gemini Live APIへWebSocketで接続する。キーはHermesホストに置き、ホストが接続ごとに使い切りのトークンを発行する（`CONDUIT_GEMINI_LIVE_API_VERSION=v1beta`）。アプリにキーを入れない |

アプリは通話の直前にBridgeの `GET /v1/calls/engine` を読み、`order` の順に、ONで接続できる最初のエンジンを使う（`LAAStaffCallEngine.swift`）。Bridgeに届かない時は最後に受け取った答えを使い、一度も受け取っていなければLocal Live（Haruは古いキャッシュからは接続しない）。待ち時間は2秒まで。

- Haru Liveは `excludedStaff` に含まれる社員では常にスキップし、自動起動も送らない。昇格（`promoted: true`）後は設定と通話バナーから「検証用」の文言を外し、機密NG・記録なしの注意は維持する。
- **Monet（無検閲・`laa-monet-uncensored`）の恒久Local Live固定**: Monet（無検閲）はMac mini Local Live（18765 Qwen3-TTS `monet-uncensored` ＋ローカルOllama `qwen3.5-abliterated:4b`）へ恒久固定され、クライアント（`LAAEmployeeCallPlan.make` が `.geminiLive`・`.haru` を拒否、`LAAStaffCallEngine` がHaru/Geminiを無条件除外し `local_live` 無効時は `nil` でフェイルクローズ、`LAAEmployeeVoiceControl` がGemini同意をスキップ、`AppState` が音声ピッカー `nil`・`laa.voice.prepare` スキップ・`localLiveTurns` の `laa-monet-uncensored` 厳格固定を強制）とBridge（`haru_live.excludedStaff` への `monet-uncensored` 強制適用およびHaru接続要求の403拒否）の両面でHaru Live・Gemini Liveを完全遮断する。`local_live` がOFFの時は他エンジンへ逃がさず「通話の接続先がありません」で停止する。
- Gemini LiveがONでも、Hermesホストの状態確認が「使えない」と返す間、または社長がGemini Liveへの送信をまだ許可していない間は、その通話をLocal Liveで始める。同意は次の通話の前に尋ねる。
- どのエンジンもONでなければ通話を始めず「通話の接続先がありません」と表示する。別のエンジンへは切り替えない。

## Gemini Liveへ切り替える手順（契約とキーが揃ってから）

1. Gemini APIキーを1Passwordに保存し、`~/.config/laa/hermes-personal.env.tpl` に `GEMINI_API_KEY` の参照行を足す。値は書かない。
2. Hermesホストに `CONDUIT_GEMINI_LIVE_API_VERSION=v1beta` を設定する。使い切りトークンは `v1beta` でしか発行できない。
3. `~/.config/laa/staff-call-engine.json` に `{"gemini_live": {"enabled": true}}` を書く。順番を変える時は `order` を足す。
4. Hermesを再起動する。Bridgeは読むたびにファイルを見るので再起動は要らない。

スイッチと参照行のどちらかが欠けている間、Bridgeは `gemini_live` をOFFとし、理由（`waiting_for_contract`・`key_reference_missing`）を返す。Bridge側の詳細は `bridge/README.md`。

## 通話の中身

接続前に社員profile・声・エンジンを計画（`LAAEmployeeCallPlan`）として固定する。開いているチャットのワークスペースが変わっても、通話中の社員は変わらない。計画は自分のエンジンの通話が終わる時だけ消える。

指示の先頭に社員の名前・一人称「私」・呼称「社長」を入れる（`LAAStaff.callIdentity`、全エンジン共通で、モデル名や製品名を含まない）。Gemini Liveでは同じprofileのSOULを取得できない限り通話を始めない。絵文字と顔文字は読み上げない。通話は「社長、（社員名）です。」で始まり、社長がそのprofileに設定した挨拶があればそちらを使う。

開いている同じチャットの直近8発言を、社長と社員の両方から最大4,000文字取り込む。道具・思考・システムの行を除き、引用した会話データとして渡す。別チャットの内容は混ぜない。依頼は `VoiceBackgroundJobSupervisor.liveThread` が示す社員の通常会話へ送り、結果は同じ会話に残る。

Local Liveで社員が作業中の間に話した言葉（2026-12-09、req_6fac9cf7a12e）: 返答の途中の言い直しは、その返答の同じ手順（モデル1回分）へ2回まで加える（Hermesは1手順に4回以上の割込みで返答を打ち切り英語の失敗文を残すため）。それを超えた言葉と、チャットが別の作業（打ち込んだ依頼など）で埋まっている間の言葉は、その会話の次の手番として音声経路のまま並べ（`prompt.submit` の `queued: true`）、「前の作業が終わり次第、続けてお答えします。」と伝えて、その手番の返答を読み上げる。言い直しを加えた返答が失敗した時はHermesが続けて走らせる手番を4秒待って追い、来なければ「うまく処理できませんでした。もう一度お話しください。」と言う。`NO_REPLY`・`[SILENT]` 等の沈黙マーカーは読み上げない。音声サーバーは社員の返答を95秒まで待ち、応答できない時も日本語で伝える（英語の定型文に切り替わらない）。

声はGemini Liveでは社員ごとの既定音声を使う（Monet（無検閲）はGemini Live非対応のため既定音声もピッカーも `nil`）。Local Liveでは計画が社員profile IDを音声サーバーへ渡し、サーバーが `~/.local/share/laa-voices/staff/<id>/reference.wav` を通話ごとに解決する。アプリに声の設定欄は出さず、参照WAVとその文字起こし `reference.json` はMac側で管理する。通常社員はスロットが無い場合だけ既定の参照音声へ退くが、`monet-uncensored` は欠損時に既定／通常Monet音声へ退かずフェイルクローズする。

通話画面はマスコット（280pt・枠288pt、`surface: .call`）と4操作の配置を維持する。状態は「接続中…」「話せます」「再接続中…」「切れました」。操作は「消音・スピーカー・チャット・終了」。出力先はVoiceOverで確認でき、消音中は解除操作として読み上げる。失敗の内部メッセージは表に出さず、9種の原因（起動待ち超過・Mac未接続・オフライン・認証・マイク・送信同意・別通話・接続先なし・不明）の固定文言で表示する。「聞いています」「考えています」の表示はGPT-Live専用の実装だったため、今は出ない。

## 起動待ち・自動回復・再接続

- **Local Live 起動待ち**: `local_live` 計画で発信する際、`localLiveClient.status()` が一時的に未準備・接続失敗を返す間は最大35秒（1.5秒間隔）まで「接続中…」と「音声サービスを起動しています…」の表示を保って準備完了を待ち、完了後に発信する。`pluginMissing` や認証拒否など非一時的な原因は待たずに失敗する。Haru 計画は起動待ちで遅延させない。
- **未予約 `.idle` 猶予と自動再試行**: 発信直後2秒以内または自動再試行中の未予約 `.idle` は即失敗にせず「接続中…」を保つ。表示中の Local Live（Haru からのフォールバック後を含む）が起動予算内に一時原因で失敗した場合は、CallKit の `laaCallHandoff` を維持したまま「再接続中…」で準備完了を待ち、`localLiveController.start()` を1回だけ自動でやり直す。
- **セッション側の耐性**: LAA ビルドでは `LocalLiveSession.maximumReconnectAttempts` を `6`（再接続バックオフ合計31秒、非LAAは `3`）、`HaruLiveSession` の既定 `handshakeTimeout` を15秒としている。
- **失敗画面の1タップ再接続**: 再試行可能な原因（マイク・送信同意・接続先なし以外）で失敗した時は、状態と操作ボタンの間に「再接続」ボタン（`laa.call.retry`）を出す。1回押すと同じ社員・同じ会話のまま新しい通話コンテキストで接続中へ戻り、旧試行の終了を無視して再同意なしで再発信する。詳細調査は `docs/laa/findings/2026-12-06-call-disconnect-audit.md`。

## Apple Watch

Watchの社員通話は `bridgeStartFor`（エンジン名 `staff`、社員profile）をiPhoneへ送る。iPhoneがMacの設定からエンジンを決め、Gemini Liveの接続情報かLocal Liveの接続情報を返す。Watchは返ってきた種類で通話する。iPhoneとWatchは同じ版に揃える：古いWatchが `gpt_live` を指定した開始は拒否される。

## 通話LLMの選択と予熱（Prewarm）

通話に使うLLMはエンジンごとに分かれる。アプリの配信なしでMac側の設定から切り替えられる。

| エンジン | 通話時の処理モデル | 切替スイッチ（Mac側） | 会話モデルの扱い |
|---|---|---|---|
| Haru Live（`haru_live`） | Colab上のHaru-122B音声モデル専用（Hermesターン・道具・会話履歴・SOULを一切送らない） | `~/.config/laa/staff-call-engine.json` | チャットへ一切触れない |
| Local Live（`local_live`） | 通常9社員は発話ターンへ `voice_turn: true`（`surface: "voice-live"`）を付けて社員チャットへ送り、Hermesが `auxiliary.voice_chat`（例: `laa-agy/gemini-4-hydrogen`）で処理した直後にチャットの元モデルへ復帰する。Monet（無検閲・`laa-monet-uncensored`）はMac miniローカルOllama `qwen3.5-abliterated:4b` 専用で処理する | `/Users/laa/hq/harness/models.json` の `employees.voice`（`hydrogen-low`／`hydrogen-medium`／`inherit`。`laa-monet-uncensored` はローカルOllama固定）。`config.set` や `setModel` をアプリから送らない | 通話前後・異常終了後もチャットのモデル・effortは不変 |
| Gemini Live（`gemini_live`） | `gemini-3.8-live`（音声直接接続。Monet（無検閲）は使用不可） | `~/.config/laa/staff-call-engine.json` | チャットモデルを変更しない |

- 旧ゲートウェイが `prompt.submit` の `voice_turn` を `4000` で拒否した時は、1回だけキーを外して再送し（再度のリトライはしない）、同一クライアントの以降の発話では省略する。
- **音声セッション予熱（`laa.voice.prepare`）**: ゲートウェイが `gateway.ready` で `laa_voice_prepare: true` を通知している場合のみ、Local Liveの社員通話開始時に接続済みチャット（`VoiceBackgroundJobSupervisor.liveThread` をランタイムIDへ解決）に対して1回だけ非同期・fire-and-forgetで `laa.voice.prepare`（`{session_id}`）を呼ぶ。通話開始や挨拶を待たせず、結果は無視して `LiveCallTrace` に状態トークンだけを残す。Haru Live・Gemini Live・Monet（無検閲・`plan.isIsolatedUncensoredCall` のローカルOllama経路）・チャット未確定の通話（ウィジェット等）・フラグ未通知のゲートウェイでは一切呼ばない。また `localLiveTurns` は `plan.isIsolatedUncensoredCall` 時に `laa-monet-uncensored` 以外のチャットを一切紐付けず、新規作成も `laa-monet-uncensored` 固定で行う。

## 接続待ちの計測（LiveCallTrace）と採用／見送り判断

`LiveCallTrace` には発言内容・返信本文・トークンを一切含めず、通話開始の区切りだけを記録する（Gateway Diagnosticsの接続タイムラインへ同梱）。

- **Haru Live**: `Engine read done (<ms>, fresh=<bool>)` → `Starting call` → `Haru grant received` → `Haru socket open` → `Haru setup_ack` → `Haru first audio`
- **Local Live**: `Engine read done (<ms>, fresh=<bool>)` → `Starting call` → `Voice prewarm: prepared|skipped(<reason>)|failed` → `Local Live socket open` → `Local Live first transcript` → `Local Live first reply delta` → `Local Live first audio`（挨拶再生後の初回返信音声は `Local Live first reply audio`）

通話開始経路の直列待ちおよび既存定数の検討結果（wp2ベースライン `hq/logs/2026-12-06-call-voice-baseline.md`・wp4実測 `hq/logs/2026-12-06-call-voice-prewarm.md` に基づく）:

| 候補 | 判定 | 根拠 |
|---|---|---|
| Local Live通話開始と `laa.voice.prepare` の並行実行 | **採用** | wp2で初回コールド待ち（`ge_40k` e2e p50 3.571s / p90 9.076s）を確認、wp4実測で `setup_s` 1.840s→0.000s・`first_delta_s` -1.199s・キャッシュ95.5%を実証。接続・挨拶と並行化しクリティカルパスから除外 |
| `GET /v1/calls/engine`（上限2s、p50 59ms / p90 323ms）とCallKit開始の並行化 | **見送り（直列維持）** | 接続前に `LAAEmployeeCallPlan` を固定する原則と、全エンジンOFF時にCallKit発信しない仕様（`testACallWithNoEngineSwitchedOnSaysSoAndPlacesNoCall`）を守るため直列を維持 |
| `GET /v1/calls/engine` と `geminiLiveTokenClient.availability()` の並行化 | **見送り（直列維持）** | 本番で `gemini_live` は無効であり、ベースライン上この区間の待ちは0ms |
| CallKit待機中の `localLiveClient.status()` 先行取得 | **保留（トレース取得後に再判断）** | wp2時点でクライアント側 `LiveCallTrace` の実測が0件（unknown）のため、推測での変更を避け今回追加したトレースで実測してから判断する |
| `HaruLiveSession.handshakeTimeout`（現行15s） | **変更なし** | wp2の2026-12-05コールド検証で9スロット `prepareMs` p50 7.02sを記録後、`master` 側で15sへ引き上げ済み。本件では定数を変えず、`LiveCallTrace` でウォーム時の `setup_ack` 実測を取ってから再評価する |
| `HaruLiveSession.recoveryBudget`（6s）・`uplinkInterval`（20ms）・`HaruSpeechBurstGate` 定数 | **変更なし** | ベースライン・トレース上で短縮根拠がなく、全二重安定性とバージイン品質の退行リスクを避けるため現行値を維持 |

## 確認

`LAAEmployeeCallPlanTests` は、計画と声、Monet（無検閲）のLocal Live恒久固定（`.geminiLive`/`.haru` 計画拒否、`local_live` 無効時のフェイルクローズ、Gemini同意・音声ピッカー・`laa.voice.prepare` スキップ、`localLiveTurns` の `laa-monet-uncensored` 厳格隔離、通常9社員の既存経路維持とAll Staff隔離）、エンジン設定の読み取りと保持、Gemini Liveが使えない時のLocal Liveへの切替、社員の範囲と道具、人格の取得、CallKitからLocal Liveまでの開始経路、CarPlay・ウィジェット・同意との競合を確認する。`LAAEmployeeCallRecoveryTests` と `scripts/laa/test-call-recovery.swift` は、9種の失敗原因分類・35秒起動待ち・未予約 `.idle` 猶予・自動インプレース再試行・失敗画面からの1タップ再接続を確認する。`LAAEmployeeCallContinuityTests` は名乗りと同じチャットの文脈、`HaruLiveVoiceTests` はHaruの厳格スロット拒否（`haru_voice_slot_unavailable`・`setup_ack` エラーおよびスロット／モード不一致）による1回限りのフォールバック、`excludedStaff` 除外、`autoStart` 単一起動とクールダウン、既定15秒ハンドシェイク待ち、昇格後コピー・設定行状態・9/9スロット数表示を確認する。`LAACallVoiceRouteTests` はLocal Liveの両経路（オープンチャット／バックグラウンド）での `voice_turn: true` 付与、テキスト入力での未付与、通話開始・発話・正常終了・異常切断を通じた `config.set` 非発火とチャットモデル／effort不変、`4000` 拒否時の1回限り再送、`laa_voice_prepare` ゲートとHaru／Gemini／チャット未確定時の非発火、および内容を含まない `LiveCallTrace` マークを確認する。Bridge側は `bridge/test/calls-haru.test.mjs` と `bridge/test/calls.test.mjs` で単一起動・CU上限（429）・厳格スロット拒否（503）・設定サニタイズを確認する。`LAAStaffCallUITests` は通話からチャットへ戻る操作、消音、ライト・ダーク、出力先、失敗画面からの再接続を確認する。
