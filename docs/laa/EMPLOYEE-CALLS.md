# 社員への電話

Monetを含む9社員（Monet・Argus・Morgan・Shannon・Euler・Talos・Ada・Fermi・Iris）の電話は、LAAの通話画面から始める。通話のエンジンはMacの設定（`~/.config/laa/staff-call-engine.json`）で決まり、切り替えにアプリの配信は要らない。GPT-Liveは使わない（D-42。LAA版では選べず、起動もできない）。Monet · Dotsは2026-11-26にアプリから外れた。アプリ内通話の既定は通常Monet。

## エンジン

| エンジン | 状態 | 動き |
|---|---|---|
| Haru Live（`haru_live`） | 主軸（昇格後。`promoted: true` かつ `order` 先頭） | Mac Bridge（`POST /v1/calls/haru/connect`）から短命の認証付きWSS接続許可を受け、一時Colab GPU上のHaru-122Bへ16kHz/24kHz PCM16で全二重通話する。機密情報・会話履歴・Doc・SOUL・道具は一切送らず、録音・履歴保存もしない（通話中は「機密NG・記録なし」を表示）。`requireStaffVoice`（既定 `true`）と `strict: true` により、社員別の参照音声スロットが `custom_slot` として確認できない場合（Bridgeの `503 haru_voice_slot_unavailable` またはVMの `setup_ack` エラー／スロット・モード不一致）は既定の合成声で続けず、1回だけ標準エンジンへ切り替える。VM停止中に `autoStart: true` の場合はその通話を予備エンジンで開始しつつ、裏で単一実行の `POST /v1/calls/haru/start`（1日30 CU・月300 CUの上限および残高1,000 CU下限ガード付き）を1回だけ送り、準備ができた次の通話からHaruを使う。設定画面から手動起動・停止・スロット準備数（例: 9/9）を確認でき、機密の相談や対象外社員（`excludedStaff`）は通常の通話へ切り替えられる |
| Local Live（`local_live`） | 稼働（オフライン・機密対応の予備、Qwen3-TTSはポート `18766`） | Macの音声サーバー（リアルタイム橋渡し `18765`／Qwen3-TTS `18766`）が聞き取りと読み上げを行い、各発話はその社員のHermesチャットで処理する。社員のモデル・人格・道具をそのまま使い、外部の音声モデルへ送らないので機密の話題とオフライン時の予備を担う |
| Gemini Live（`gemini_live`） | 予備（設定で有効時、`gemini-3.8-live`） | Gemini Live APIへWebSocketで接続する。キーはHermesホストに置き、ホストが接続ごとに使い切りのトークンを発行する（`CONDUIT_GEMINI_LIVE_API_VERSION=v1beta`）。アプリにキーを入れない |

アプリは通話の直前にBridgeの `GET /v1/calls/engine` を読み、`order` の順に、ONで接続できる最初のエンジンを使う（`LAAStaffCallEngine.swift`）。Bridgeに届かない時は最後に受け取った答えを使い、一度も受け取っていなければLocal Live（Haruは古いキャッシュからは接続しない）。待ち時間は2秒まで。

- Haru Liveは `excludedStaff` に含まれる社員では常にスキップし、自動起動も送らない。昇格（`promoted: true`）後は設定と通話バナーから「検証用」の文言を外し、機密NG・記録なしの注意は維持する。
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

声はGemini Liveでは社員ごとの既定音声を使う。Local Liveでは計画が社員profile IDを音声サーバーへ渡し、サーバーが `~/.local/share/laa-voices/staff/<id>/reference.wav` を通話ごとに解決する。アプリに声の設定欄は出さず、参照WAVとその文字起こし `reference.json` はMac側で管理する。社員スロットが無い場合だけ既定の参照音声へ退く。

通話画面はマスコット（280pt・枠288pt、`surface: .call`）と4操作の配置を維持する。状態は「接続中…」「話せます」「再接続中…」「切れました」。操作は「消音・スピーカー・チャット・終了」。出力先はVoiceOverで確認でき、消音中は解除操作として読み上げる。失敗の内部メッセージは表に出さず、9種の原因（起動待ち超過・Mac未接続・オフライン・認証・マイク・送信同意・別通話・接続先なし・不明）の固定文言で表示する。「聞いています」「考えています」の表示はGPT-Live専用の実装だったため、今は出ない。

## 起動待ち・自動回復・再接続

- **Local Live 起動待ち**: `local_live` 計画で発信する際、`localLiveClient.status()` が一時的に未準備・接続失敗を返す間は最大35秒（1.5秒間隔）まで「接続中…」と「音声サービスを起動しています…」の表示を保って準備完了を待ち、完了後に発信する。`pluginMissing` や認証拒否など非一時的な原因は待たずに失敗する。Haru 計画は起動待ちで遅延させない。
- **未予約 `.idle` 猶予と自動再試行**: 発信直後2秒以内または自動再試行中の未予約 `.idle` は即失敗にせず「接続中…」を保つ。表示中の Local Live（Haru からのフォールバック後を含む）が起動予算内に一時原因で失敗した場合は、CallKit の `laaCallHandoff` を維持したまま「再接続中…」で準備完了を待ち、`localLiveController.start()` を1回だけ自動でやり直す。
- **セッション側の耐性**: LAA ビルドでは `LocalLiveSession.maximumReconnectAttempts` を `6`（再接続バックオフ合計31秒、非LAAは `3`）、`HaruLiveSession` の既定 `handshakeTimeout` を15秒としている。
- **失敗画面の1タップ再接続**: 再試行可能な原因（マイク・送信同意・接続先なし以外）で失敗した時は、状態と操作ボタンの間に「再接続」ボタン（`laa.call.retry`）を出す。1回押すと同じ社員・同じ会話のまま新しい通話コンテキストで接続中へ戻り、旧試行の終了を無視して再同意なしで再発信する。詳細調査は `docs/laa/findings/2026-12-06-call-disconnect-audit.md`。

## Apple Watch

Watchの社員通話は `bridgeStartFor`（エンジン名 `staff`、社員profile）をiPhoneへ送る。iPhoneがMacの設定からエンジンを決め、Gemini Liveの接続情報かLocal Liveの接続情報を返す。Watchは返ってきた種類で通話する。iPhoneとWatchは同じ版に揃える：古いWatchが `gpt_live` を指定した開始は拒否される。

## 確認

`LAAEmployeeCallPlanTests` は、計画と声、エンジン設定の読み取りと保持、Gemini Liveが使えない時のLocal Liveへの切替、社員の範囲と道具、人格の取得、CallKitからLocal Liveまでの開始経路、CarPlay・ウィジェット・同意との競合を確認する。`LAAEmployeeCallRecoveryTests` と `scripts/laa/test-call-recovery.swift` は、9種の失敗原因分類・35秒起動待ち・未予約 `.idle` 猶予・自動インプレース再試行・失敗画面からの1タップ再接続を確認する。`LAAEmployeeCallContinuityTests` は名乗りと同じチャットの文脈、`HaruLiveVoiceTests` はHaruの厳格スロット拒否（`haru_voice_slot_unavailable`・`setup_ack` エラーおよびスロット／モード不一致）による1回限りのフォールバック、`excludedStaff` 除外、`autoStart` 単一起動とクールダウン、既定15秒ハンドシェイク待ち、昇格後コピー・設定行状態・9/9スロット数表示を確認する。Bridge側は `bridge/test/calls-haru.test.mjs` と `bridge/test/calls.test.mjs` で単一起動・CU上限（429）・厳格スロット拒否（503）・設定サニタイズを確認する。`LAAStaffCallUITests` は通話からチャットへ戻る操作、消音、ライト・ダーク、出力先、失敗画面からの再接続を確認する。
