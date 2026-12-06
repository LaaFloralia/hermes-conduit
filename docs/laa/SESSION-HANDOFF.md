# LAAアプリ：引継ぎ

最初に読む入口。社長の呼び名は「AIアプリ」「LAAアプリ」。ここには現行の進め方と状態だけを置き、経緯はgit logとLinearに任せる。古くなった記述は書き足さずに置き換える。

最終更新: 2026-12-06（通話予熱 `laa.voice.prepare` ゲート・非汚染回帰試験 `LAACallVoiceRouteTests`・Haru/Local Live `LiveCallTrace` 開始区間計測を追加。前配信版は製品・gate `43772a2203cc`、iPhone TestFlight `2612060325`・Mac `2612060347`）

## 位置づけ

- LAAアプリ（LaaFloralia/hermes-conduit のmaster。Conduitのフォーク）は社長の主窓口。裏側はMac miniのHermes（会話・通話・通知）とLAA Bridge（`bridge/`。仕事・Brain・素材・Usage）。
- Brain・HQの閲覧・編集はDocへ移行済み。Paseo・Google Drive・Linear・Grok Botの残る操作を、道具ごとの [ROADMAP](ROADMAP.md) の移行ゲートに従ってLAAへ集約する。Paseoは移行完了まで実行エンジンとして使い、2026-11-15の社長判断で独自のセッションハーネスへ段階移行して、ROADMAPの移行ゲートに合格した後に削除する。
- iPhone版（社長の端末はiPhone 16 Pro Max）とMac版（MacBook・Mac mini。Mac Catalyst、Developer ID署名・公証のDMG）を同じmasterから作る。資料作成はLAAアプリから依頼し、実行はLAA Studio（Mac専用の別アプリ）が担う。

## 始め方

1. `/Users/laa/AGENTS.md`、`/Users/laa/dev/PROJECT-RULES.md`、このrepoの [PROJECT-RULES](../../PROJECT-RULES.md) を読む。
2. Linearのプロジェクト「LAAアプリ」で、未完了の指摘と判断待ちを見る。
3. 計画と各タスクの受入条件は [ROADMAP](ROADMAP.md)、画面の仕様は [DESIGN](DESIGN.md)、Bridgeの契約は [BRIDGE](BRIDGE.md) と `bridge/README.md` を読む。

## 体制

モデル・推論・分担の正本はHQ `guide/models.md`。このrepoでの配置だけを置く。

| 役 | モデル・経路 | 担当 |
|---|---|---|
| 親 | 社長が選んだモデル（その時点の指定を維持する） | 担当端末の指摘の登録、分担、統合、検証、署名・配信（秘密を扱うため各担当の親だけ） |
| 実装・試験・調査 | 公式DSHのDeepSeek V4.1 Flash（High／Max） | 担当ごとに `git worktree` を分け、アプリ・Bridge・スクリプトの実装から単体・UI試験、CLI検証まで持つ（シミュレーターは2026-11-27に廃止） |
| デザイン | design-worker（Opus High） | 外観・Studioの視覚案 |

通常の分担は公式DSHのDeepSeekを第一候補にする（2026-11-02 社長指示）。社長が指定したモデル・提供元・推論は変えない。Terraは単純で結果を直接照合できる代替だけに使う。Claudeのサブエージェントはdesign-workerだけ。独立レビューは原則行わない（2026-11-02 社長指示）。記録の上書き・削除、認証・秘密、お金に関わる部分だけ、親が必要と判断した時に親・実装者と別系統で行う。

現在の担当（2026-11-03 社長訂正）: Astraの引継ぎセッションはiPhoneの指摘修正とTestFlight配信を最優先にする。MacBook・PC版のLAAは別セッションのOpusが担当し、Macの操作・導入確認をiPhone配信の待ち条件にしない。共有コードとxcodebuild枠だけを両親で調整する。

担当は再委譲しない。起動はHQ `tools/PASEO-HERMES.md` の「サブエージェントの統一起動」に従い、親のIDを保ったまま同じワークスペースのサブエージェントへ置く。子専用ワークスペース・detach・画面に出ない独立CLI workerは使わない。作業ファイルだけを `git worktree add` で分ける。起動例:

```sh
# 担当は /Users/laa/work/<作業>-<日付> に branch laa/<作業> のworktreeを作る
paseo run --background --json --provider dsh --model '["opencode-go","deepseek-v4.1-flash"]' --thinking high \
  --title "子｜LAAアプリ｜<作業>" --cwd /Users/laa "$(cat <指示ファイル>)"
```

起動後は `paseo inspect <id> --json` で実際のモデル・推論・親IDを照合する。待つ時は `scripts/laa/wait-agents.sh any|all <id>…` を使う。

## 指摘の回し方

1. 社長の指摘は1件1課題でLinear「LAAアプリ」に登録する。担当なし・Todo、題名に番号を付けず、画面（会話・仕事・Brain・素材・Usage・通話・ウィジェット・設定）が分かる短い文にする。指摘はエージェントが直す作業なので、共通指示の「社長の新規タスク」とは扱いを分ける。社長の判断や本人操作が要るものだけLAA担当にする。登録は接続済みのLinear MCP（`save_issue`、team `LAA`、project `LAAアプリ`）で行う。
2. 親は同じ画面の指摘を束ね、所有ファイルが重ならない単位で担当へ並行に渡す。指示は下の「worker共通指示」に、課題ID・対象・所有ファイル・完了条件を足す。
3. 候補は1件ずつ下のゲートを通してmasterへ入れる。親は統合のたびにTestFlightへ出し（まとめて待たない。社長の指摘 2026-11-01）、社長が実機で確かめてから課題を閉じる。

## ビルドとMacの負荷

- シミュレーター試験・撮影・計測は2026-11-27に廃止した（社長決定）。端末・実行環境を作らず、`suite.py run`・`capture.py --platform iphone`・`perf.py run`・`watch.py`・`sim-turn.sh` は終了コード64で止まる。完了の判定は `laa-app-gate pre hortensia --src <作業ツリー>`、配信後は `post hortensia`（実機の画面は `laa-phone`）。
- xcodebuildは共有の `build-slot.sh` 経由で同時1本・`-jobs 4`（2026-11-02、Mac miniのメモリ24GBを共有しているため max=1）。1GB超を生成する前に `laa-storage-guard status --quick` と必要量・並行作業を確認し、取得・展開・同時作業・ビルド中のピークを含め80 GiB以上を保つ（`hq/tools/STORAGE.md`）。ほかの担当の未完了の清掃を空きとして見込まない。必要な余裕がなければ新しい生成を始めず、自分の不要物整理・Driveへの退避後に再確認する。他者の参照中データや削除審査で拒否された物には触れない。作業後はDerivedData・xcresult・一時端末を消し、80 GiB以上へ戻す。

## マージとTestFlight

- GitHub CIはmasterへのpushで動いていない（BUS-323）。直るまでは次の代替ゲートを使う。
  1. 候補へ最新のorigin/masterを通常mergeしてpushする。
  2. `laa-app-gate pre hortensia --src <候補の作業ツリー>` が `pass`（iOS・Mac CatalystのRelease実機向けビルド、同梱物、`check-weak-date-ops.sh`、シミュレーターを使わない検査を1回で判定。定義は `hq/harness/app-gate.json`）。既存の結果を読むだけなら `suite.py check`（`docs/laa/LAB.md`「Ratchet」）。「masterと同じ失敗件数」は根拠にしない。
  3. masterをfast-forwardしてpushし、branchを消し、local/remoteのSHA一致を確かめる。
- 既知の失敗は `scripts/laa/lab/known-failures.json` だけに置く（試験ID・結果・指紋・分類・理由）。2026-11-24時点で失敗の行は「上流の文言を前提にした単体40件（LAA版では対象外、`upstream` で合格を確認）」だけで、残りは理由つきのスキップ。直したら同じ変更で行を消す。長く続いた `ConnectionSetupUITests` 5件（Login screen did not appear）の原因は、ほかの試験がシミュレーターのKeychainに残した保存済み接続で、試験側で空の登録簿を注入して解消した。`check` が `PASSED ONLY ON RERUN` を出した試験は統合の報告に書き、繰り返すなら直す。
- Mac版の署名と公証は親だけが `scripts/laa/mac-release.sh` で行う。Developer ID証明書（G2、期限2027-11-30）は1PasswordのAgents「LAA Developer ID Application」、テンプレートは `~/.config/laa/mac-release.env.tpl`。Monet（Dots）は2026-11-26にアプリから外れ、テンプレートの `LAA_DOTS_CALL_URL` が残っていてもアプリへ入らない。できたら親が `/Applications` へ入れて起動を確かめ、Mac miniのDockへ追加する（重複させず、既存の項目は動かさない）。更新時は通常終了後のプロセス消滅を待ってから入れ替える。画面の再取得はアプリを起動することがあるため、終了の判定には使わない。
- Bridgeは `/Users/laa/dev/hermes-conduit/bridge` から直接動く。`bridge/` を変えた候補をmasterへ入れたら、親が `launchctl kickstart -k gui/$(id -u)/com.laa.bridge` で再起動し、`/v1/health` の起動時間で反映を確かめる。
- TestFlightは親だけが出す: `cd /Users/laa/dev/hermes-conduit && /Users/laa/.config/laa/op-run-batch.sh /Users/laa/.config/laa/asc.env.tpl scripts/laa/testflight.sh`（スクリプトが外付けのビルド領域と共有枠を取得し、アップロード後は枠を返してApp Store Connectの処理を待つ）。配信済みの最新は iPhone **2611292100**（製品コード `271267f22`、0.1.15、2026-11-29。ASC `VALID`・LAA Internal `READY_FOR_BETA_TESTING`・期限 `2027-02-27`、実機確認は 2026-11-28/29 社長判断により日常利用で実施）および Mac **2611292144**（gate 確定コード `041b0a3db`、製品コード `271267f22` と同一。Developer ID 公証・staple・Gatekeeper、`LAA-2611292144.dmg` SHA-256 `ca538171eede00667b4f9ad67b3e9a21194c0218aba5377c9921757d6b654908`、`verify_mac_release.py` で Mac mini・MacBook 両端末の一致を確認、`laa-app-gate pre/post` 通過 `verdict: pass_pending_device`, `releasable: true`）。主な変更点：Hortensia アプリ内 Drive ディープリンク（`hortensia://drive`・`laa://drive`・`laa://assets` および Chat/Work/判断ボード内の `drive.google.com`/`docs.google.com` リンクの自動アプリ内開通、Workspace/Ultra 両対応）、Drive の「最近（`.recent`）」非表示（`req_fcb5f2a12bb6`）、Mac サイドバー上部重複 `LAA` ヘッダ削除（`req_cc2bb2dae7a2`）とバッジ調整、PC-Work 5種セレクタ・PC-Doc セレクタ/パンくず/SWR 読込改善（`req_9bafa8bc5574`・`req_8134b50a24d7`・`req_1f2c90040883`・`req_004638b13411`）、判断ボード改行整形とリンクホスト安全化、Chat 定期実行ノート可視判定、Usage の「Claude (3p) 5h/7d」表記、LAAKit `0.7.0` 同期、Monet 能動化・通知レーン整理。残件：Mac Catalyst 起動後に Chat 画面で CPU 100%・`Malloc Small` 増加ループが続く既存不具合（`2611291528`・`2611292144` の双方で観測、dSYM 解析済みを **BUS-596** として登録）、`laa-work` `2e758eb3` は待機中エンジンの無停止都合で stage 済み未再起動（`req_72e01b03efad`・`req_8ec28fadcc62` 継続）、`req_b1d33ca43109`（BUS-595 TTFT）は rotation 後スレッド `20261129_193523_b24405` での実測待ち、`req_895738848eba`（`session_not_idle`）および flow 管理中の `req_a2a107c657b4`・`req_059601c04d1d` は未了・引継ぎ対象。それ以前の版として iPhone **2611150925**・Mac **2611150937**（製品コード `d839fb60`、0.1.15、2026-11-15。Work › Campaigns（応募の判断）を追加、BUS-475。直前の 75f25177 は iPhone 2611150856・Mac 2611150907、BUS-470）。その前は 2611141442（製品コード `58c9da2c`、0.1.15、2026-11-14。iPhone・Macとも同じ版で、配信は「LAA・Voice｜表示とモデル選択の修正」の親が実施）。Workの新規会話のモデル候補・手動指定・一覧の読込み、モデル・effortの選択を紫のガラスの広がりへ（社長 2026-11-14 訂正）、LAAビルドではアプリ独自の保存サインインのロックを止める、通信の復旧中も下書きを保ち接続の時刻を端末へ残す、phone-useのトークン更新、Ultra Codeの終了、Bridge（Workとの同期で記録を会話ごとに読み直さない、判断ボードからWorkに無い会話の質問を除く、止まった会話作成を同じキーで再実行、提供元の切替後も切替前の発言を残す、catalogOnlyを実HTTPで有効に）を含む。iPhoneは `VALID`・LAA Internal・`IN_BETA_TESTING` で公開済み、導入版は未読戻し。Mac mini・MacBookとも通常終了→正規配置で導入し、署名・公証・staple・実行ファイルが配布物と一致（実行ファイルのSHA-256 `6ae7f550…50eb1a7`）。両Macとも冷起動でアプリ独自の解除画面は出ず、接続済み・会話本文の表示・Bridgeの応答200を確認（MacBookは社員を切り替えた後の本文が未確認）。実Bridgeで提供元の切替（DeepSeek V4.1 Flash → GPT-6.1 Terra）と会話の継続を、使い捨ての会話で確認済み。証拠は `work/laa-polish-20261114/reports/` と `work/laa-chat-ui-20261113/evidence/next/live-switch/`。`ChatScrollHostedTests` のLAA 6件は未解決（BUS-445）。残件の正本はBUS-444（次の版: 明るい地の球、Mac版Work一覧の定期の読み直し、開始結果が不明な会話の破棄）。直前は **2611141140**（製品コード `70b5fa08`、0.1.15、2026-11-14。`VALID`・LAA Internal・`IN_BETA_TESTING`を正式APIで確認）。入力中・Workの進行行・返信の下の印を粒の球（社長指定の手本。静かな時は暗く芯へ寄る）へ、送信ボタンの縁に反射、モデル・effortの格を色からガラスの縁のタンの線の本数へ（選んだ瞬間は縁を一度巡る光）、Workの会話を別の提供元へ引き継ぐ切替とProjectの既定モデル（Bridgeは確認なしの会話だけ切替を受ける。`4577765a`）、WorkのClaude API区分（BUS-449）を含む。球と選択演出の見た目はデザイン担当の確認票まで（球は条件付き合格、選択演出は「今の設定の目立ち方」が言えず保留）で、社長の実機確認は未了。LAA scheme全7,968件中失敗106件のうち103件は `033ab668` でも同じ失敗、残り3件は単独再実行で2件成功・1件は候補とmasterの両方で順序依存の失敗（退行0件）。`ChatScrollHostedTests` はLAA 6件・既定8件が変更前コードでも失敗（BUS-445）。Bridge 826件成功。Mac版は **2611141100**（同じ製品コード、Developer ID・公証・staple・Gatekeeper、DMGのSHA-256 `c4914cfe…af84ab`）。Mac mini・MacBookとも通常終了→正規配置で導入し、指紋が配布物と一致。MacBookは起動し直すたびに「LAAのロックを解除」（Touch IDかパスワード）が出て、本人の認証待ち（判断ボード J19）。iPhoneの導入版・本人受入は未確認。残件の正本はBUS-444。直前は **2611140332**（製品コード `f6985426`、0.1.15、2026-11-14。`VALID`・LAA Internal・`IN_BETA_TESTING`を正式APIで確認）。Chatトップの3Dの大きさ、会話上部の小型化（本文へ重ねる）、候補行の削除、スクロール規則（読み戻し中は入力開始・キーボード表示で末尾へ飛ばさない）、無応答時にも働く空白画面の検出、判断の「届け待ち」表示、effort・モデルの選択演出、Claude・GPTの公式ロゴ（無改変）を含む。作業中の球体はこの版には含めていない（次の 2611141140 で粒の球として配信）。「入力中に本文が消える」は再現できておらず、修正済みと扱わない。LAA scheme 530件中520成功（`ChatScrollHostedTests` 8件と `LAAChatPolishUITests` 2件は変更前 `dec2d40a` でも同じ失敗。BUS-445）、スモークは候補1903件中1898・master 1898件中1893成功（どちらも既知の接続画面5件）、personal Release成功。Mac版も **2611140332**（同じ製品コード、Developer ID・公証・staple・Gatekeeper、DMGのSHA-256 `d58a322d…6c4133`）。MacBookは通常終了→正規配置で **2611140332** を導入し、指紋が配布物と一致、起動3秒後にBridgeの応答200を確認（HermesへのTouch IDサインインは本人待ち）。Mac miniは旧 **2611130843** が起動中で通常終了が成立せず未導入（強制終了しない）。iPhoneの導入版・本人受入は未確認。残件の正本はBUS-444。統合前の検査をまとめて流す時は各段の終了コードを読む（完了印だけを合格の根拠にしない）。`scripts/laa/check-weak-date-ops.sh` は対象バンドルを引数に取り、配信の根拠は `testflight.sh`・`mac-release.sh` がアーカイブへ行う検査にする。直前は **2611131606**（製品コード `c9734062`、0.1.15、2026-11-13。`VALID`・LAA Internal・`IN_BETA_TESTING`とグループ所属を正式APIで確認）。前版の回答カード・effort候補・Chat操作列の修正に加え、判断の詳細画面で配達済みになっても失敗表示が残る不具合、応答消失時の状態照合、Usageの共有保存が画面を待たせる処理を修正した。受入はAstra/XHighで、現会話の保存値・実ターン `wire=xhigh` を維持。追加ガード52単体、配達回復3UI、Bridge21件、既存単体691件、同条件master/候補UI各8件、personal Release成功。失敗ログ・前後画像は保持。Mac版も **2611131606**（同じ製品コード、Developer ID・公証・staple・Gatekeeper・配布物SHA照合済み）。Mac miniは旧 **2611130843**、MacBookは旧 **2611131408** が起動中。MacBookには新版DMGと照合情報を転送し一致を確認したが未導入。Monetの委任内判断「通常終了できるまで待つ」（本人の停止承認は未取得）に従い、強制終了・稼働中置換・認証の迂回はしない。iPhoneの導入版・本人受入、MacBookのOS認証後の接続、12:34 Usageクラッシュの対象版・診断・原因は未確認。保存処理の応答改善を当該クラッシュの解決とは扱わない。3端末完了とは扱わず、残件の正本はBUS-430、effortはBUS-431。直前のiPhone/Macは **2611131408**（製品コード `0c2b18ce`）。それ以前のiPhoneは **2611131156**、Macは **2611130843**（製品コード `4f2eda58`、Workのアーカイブ修正、BUS-423）。その前は **2611130843**（`3f916810`）、**2611122135**（製品コード `8baf5078`、0.1.15、2026-11-12。`VALID`・LAA Internalを確認。Usageウィジェットの経過表示の廃止とAPI残高のメーター、モデルと推論の別プルダウン、Chatでの会話ごとの切替。配信の正本はBUS-418。iPhone端末への導入は未確認）。build番号は日本時間のYYMMDDHHMMを `CURRENT_PROJECT_VERSION` で渡す（既定のUTCでは前回より小さくなる）。その前は **2611121731**（`7a04f7f3`、BUS-411）、**2611092249**（製品コード `07392664`、0.1.15、2026-11-10。`VALID`・LAA Internal・`IN_BETA_TESTING`を確認。Mac接続画面・設定ウインドウ・検索・Drive操作などを改善。iPhone端末への導入は未確認）。その前は **2611092009**（製品コード `c138fe53`、0.1.15、2026-11-10。`VALID`・LAA Internal。Macの画面寸法・Liquid Glass・文言の監査対応（BUS-389）、キーボードの「入力候補を出す」を含む。直前の **2611091726**（`7b27ff0c`）は、ChatでSettingsを開いて閉じるとiPhoneが固まる不具合を含むので入れない。原因は各タブがメニュー用の `focusedSceneValue` を同時に書いたことで、Macだけに限った）。その前は **2611091529**（製品コード `929532a738b32d40b7fc823f348c096c8eca98eb`＝作成時の本体チェックアウトのHEAD、0.1.15、2026-11-10。`VALID`・LAA Internal・`IN_BETA_TESTING`をASCで確認。判断ボードの自由回答、Workのタスク管理、社長のアイコン、Monet（Dots）電話の移り先、入力予測を含む）。その前は **2611091307**（製品コード `a06a5c1b0d52805c31ae9086fc89f597a7efea67`。社員電話の名乗り（接続直後の短い文脈と「社長、〇〇です。」の第一声）、通話中に画面外でも依頼を再接続して送る、「確認します」だけで委任しない時に依頼を送る。証拠は本体チェックアウトの `build/laa/staff-call-a06a5c1b-20261109/`）、**2611090724**（製品コード `e9cb47ede07aae77540ba7bb3099552f4c9645b4`、0.1.15、2026-11-09。`VALID`・`IN_BETA_TESTING`・LAA Internalを確認。グループの入力欄を社員Chatと同じ形にした（Sendを下の行の右端・36ptのガラス、マイクなし）。証拠は本体チェックアウトの `build/laa/group-composer-7b6a7f87-20261109/`）。その前は **2611090609**（`2d2e20b1`、Macで電話ボタンが会話メニューを開く不具合の修正）、**2611090454**（`4126824a`。社員Chatの入力欄（Sendを下の行の右端へ、マイク・波形ボタンを廃止）、Work一覧から定期実行（`laa-cron`）の会話を除外、Monet（Dots）の電話をChatGPTのDot通話へ渡す変更。配信の正本はBUS-386、証拠は `build/laa/composer-4126824a-20261109/`）。社長のiPhoneは配信時に到達不能で、導入版は未確認。それ以前の版はGit履歴とLinearを参照。署名用秘密はxcodebuildへ引き継がず、終了時にDerivedDataと一時署名ファイルを清掃する。

## 現在の状態（2026-11-08）

- 通知から回答（2026-11-14、BUS-384）: 判断ボード・会話の質問（1要求1問・2〜6択）・承認（全文が通知に収まる1件だけ）に、iPhoneとApple Watchの通知ボタンで回答できる。メタはBridgeが `session_id` の `#` 以降へ入れ、通知拡張が動的カテゴリを登録する。封印を検証できた通知だけが対象で、同じ判断ID／要求ハッシュ、通知1件1回答、期限後は不可、圏外は端末に保存して最長24時間・期限内で再送する。設定＞通知「Work」で種類ごとに「知らせる／静かに／届けない」（判断・質問・承認は届けないを選べない。既定は手番の終了だけ静かに）。社員の自律発信（`decides`）は既定OFFで、`scripts/laa/check-call-policy.py` が検査する。検証はBridge 859/859、LAA関連192/192、通話・Watchの既定scheme 1026/1026（masterと同じ）、既定schemeのsmokeは候補・masterとも697/702（既知の接続画面5件のみ）、personal Release・Date検査が成功。証跡は `work/watch-calls-20261114/`。実機（Watchのボタン・圏外再送・通話）は社長の一括確認でBUS-384に残す。

- 判断ボードの自由回答とWorkのタスク管理をmaster `27d3c93c` へ統合した（2026-11-10、BUS-386）。判断は選択肢の下に自由回答欄を常に出し、Bridge経由で元の会話へ届ける。タスクの一覧は既定で社長が作成か担当の課題を出し、「自分に関係／自分が作成／自分が担当」で絞る。作成時に担当（AI社員か自分）とモデル・effortを選ぶ。AI担当はBridgeが作成時の依頼文を固定して記録し（`task-runs.json`）、Monetが会話を作って完了まで進める。状態は「取得待ち／実施中（S#）／判断待（S#）／完了（S#）」で、完了ボタンは課題を外し、会話をPaseoでアーカイブしてワークスペースのピンも外す（Bridgeの5分ごとの掃除で件数のずれも直す）。AI担当の作成・完了には端末の `sessions:write` が要る。完了した課題の控えはHQ `logs/linear`（`laa-agent cleanup --done-only`）。Monetの手順はHQ `roles/Monet/SOUL.md`「社長のタスクを引き受けた時」、起動はHQ `tools/RUNTIME.md`「タスクから起動する会話」。社長の発言はアイコン・名前「LAA」・「Administration」で表示し、アイコンは設定から登録してBridge（`/v1/owner/avatar`）で全端末に揃える。試験：Bridge 754/754、LAA固有165/165、smoke 694/699（既知の接続画面5件のみ失敗、単独の再試験で5/5）、personal Release・Date弱リンク検査成功。

- Monet continuation (2026-11-13): decision delivery is reconciled by read-only GET after an unknown response and while its detail is active. Saved/failed/pending/delivered are distinct; a successful detail retry clears the prior error and action. Retry checks the current record before writing, and known answered records cannot be answered again. Synthetic J4 fixtures cover accepted-response loss, later delivery after three attempts, and explicit retry without a second answer. Production answers and tickets were not replayed. Usage Keychain/file-lock work now runs outside MainActor; controlled contention reproduced a 0.862s UI delay on the baseline and 0.022s on the candidate. This does not establish the cause of the reported 12:34 crash: the target build and Apple crash log are unavailable (two official queries returned no submissions). Final local gates: 52 targeted units, 3 delivery-recovery UI tests, Bridge 21 tests, selected default units 691/691, fresh master/candidate UI 8/8 each, and personal iOS Release exit 0. Failed baseline/interim runs and images remain in the request evidence folder. Delivery status and the unresolved crash remain on BUS-430; Astra/XHigh acceptance and the existing device/authentication boundaries are unchanged.
- Usageの **2611080958** は配信済み。Usage関連46/46、Bridge 675/675、既定schemeの候補698/698、personal Releaseが成功した（比較masterは693/698、既知の接続画面5件だけ失敗）。19:23のBridge再起動後、MacBookのみ常駐環境で1Password CLIが見つからず取得不能だったため、取得子プロセスのPATH・USER・HOMEを補う修正 `6d3603a4` を合流した。Bridge 676/676と最小環境での実SSH読取が成功し、継続承認に基づく19:28の反映再起動後、認証付き本番HTTPで容量5指標の最新値とiCloud未対応を確認した。確認用端末は直後に失効済み。iPhoneの見え方は社長の受入待ち（BUS-333）。証跡はHQ `logs/2026-11-08-usage/verification.json` と `evidence.zip`。

- 判断ボードはmaster `4038f19b` へ統合済み（2026-11-08）。Work「判断」にCLI投稿とnative質問を集め、選択を元の会話へ届けて読み戻す。判断はJ、依頼元は表示時のS番号。LAA関連76成功・0失敗・既存の実Bridgeペアリング2件は除外、比較smokeは候補698/698、masterは既知の接続画面5件だけ失敗、personal Releaseと最終Bridge665/665が成功。証跡はHQ `logs/2026-11-08-decision-board/verification.json` と同フォルダの `evidence.zip`。HQ規則は `09e4e38` に保存済み。TestFlight **2611080958**（master `b5d5eb6c`）で配信済み。Bridge実適用は「LAA｜番号での管理」（2c9436d4）が、Voiceの新worker実配置/self-test完了を確かめてから1回行う（社長承認は2026-11-08に済み）。既存の `LAA_VOICE_WORKER` 設定は維持する。実機での通知→判断→回答→元会話の再開は未確認。

- DocでCRLF文書とコードフェンス内への表挿入が既存内容を壊さない修正を **2611060608** へ配信。対象の編集テスト43/43、既定scheme回帰698/698、personal Releaseが成功。未閉鎖のコードフェンス内では内容を保つため挿入しない。表内の参照リンクは矢印を幅に含めず折り返していたため、列幅の修正を **2611060706** へ配信。シミュレーターで修正前63pt・2行、修正後76pt・1行、LAA関連20/20、既定schemeの現行版・候補再試験とも717/717、personal Release成功。候補初回は接続画面UI 5件が失敗し、再試験で成功したが原因は未確定（BUS-373）。iPhoneでの編集は未確認（BUS-366）。ログは `work/laa-doc-bug-evidence-20261106/` と `work/laa-md-ref-link-evidence-20261106/`。

- Chat入場時のグループ一覧の二重取得を1回に削減し、**2611060528** へ配信。失敗時の既存一覧保持・切替・キャンセルを検証し、既定scheme回帰1523件とpersonal Releaseが成功。前版と同じ範囲は1517件成功。iPhoneでの体感速度と改善への寄与は未確認（BUS-370）。ログは `work/laa-chat-performance-evidence-20261106/`。

- 社長は **2611060152** でも複数社員のChatを開く際にエラーが残ると報告。社員切替中の再選択で同じ表示を再現し、切替完了待ちと元の接続保持を **2611060421** に追加した。LAA対象55件、既定scheme回帰1517件、personal Releaseが成功。社長のiPhoneでの確認と実際の発生条件の一致は未確認（BUS-365）。ログは `work/laa-chat-switch-evidence-20261106/`。

- iPhone指摘修正をコードmaster `3590f6ee`へ統合し、Bridgeを再起動してhealthを確認した。Chat遷移・引用・一覧の負荷、定期実行の取得状態、DocのMarkdown編集、Work詳細の題名・画像・設定表示・末尾表示、社員ウィジェットを修正。Bridge **625/625**、LAA統合 **365/365**、既定schemeのunit **1685/1685**・UI再試験 **8/8**、personal Releaseが成功。既定schemeの初回UIはランナー起動待ちで中断したため再試験した。保存ログは `work/laa-app-fixes-20261106/`。実機の日本語入力・ウィジェット・Chatの体感速度と、修正後の定期通知到達は未確認（BUS-357、363〜371）。COS・CTOは配送待ちを30分に延長したが、過去の配送未達4件は再送していない。11/6のメール確認1件は3回失敗しproviderの詳細理由は未確定。両社員の次の定期実行は11/7 03:00で、未達だったCTOの環境点検自体は11/13 02:30。

- 社員の見た目は独自の8体のマスコット。Monetは藤色の花、Argusは孔雀（2026-11-08のMonet統合）。全員、通話と社員の詳細で指で360度回せる（`Conduit/LAA/Staff/StaffMascotView.swift`。Klingの周回動画から作った60コマで、3Dモデルではない）。チャット上部は54ptで名前のガラスの外へ出し、通話の円と外周リングは外した。処理中の行や一覧もHermesの画像ではなく同梱のマスコットを使う（`profileAvatarURL`）。制作手順は `docs/laa/DESIGN.md`、素材は `docs/laa/assets/staff/README.md`。実機の回り心地は社長の確認待ち。
- Workの詳細は見出しを名前だけのLiquid Glassにし、中断を `ぁあ` の左へ移した。LAAアプリ発の本人の会話は `plainPrompt` で入力文だけを届け、一覧の名前はPaseoがワークスペースへ付けた題名へ追従する（本人の命名は保持）。UsageはAIの利用枠・使用額と、Mac mini/MacBookのメモリ・SSD、Google共有容量を扱う。容量の取得時刻・未取得・期限切れを区別し、iCloudは未対応とする。現行の契約は [Usage](USAGE.md) を参照する。見出しの `Weekly` を外し、単独枠はカード内の枠名も出さず、複数枠は `週間` と表示する。表示順はVeniceを最後へ移した。
- Workのアーカイブは親子ごとPaseoへ反映する（master `12287615`）。実行中・判断待ちを含む親子は `session_running` で拒否する（Paseoのアーカイブは実行中のターンを中断し、ラベル付きの子も閉じるため）。空になったワークスペースもPaseoでアーカイブするが、worktreeは実ファイルを消すので対象外。戻すは選んだ行だけで、子はアーカイブに残す。LAAだけでアーカイブされていた14件と空のワークスペース2件は、Paseo実機へ反映済み（戻す→再アーカイブの往復も確認）。プロジェクトのアーカイブはBridge内だけで、属するセッションは変えない。子エージェントは親の下に畳み、隠れた判断待ちは親へ出す。Bridge 613/613、LAA単体・UI 31/31＋追加UI 2/2、スモーク695/695（masterも同数成功）、personal Release成功。実機とMac版への配信は未了。

- Workの一覧で行を左へスワイプすると詳細も開いていた（BUS-358）を直した（master `4c4c34ba`）。行のタップをスワイプ行のジェスチャーへ移し、ドラッグを優先、部分スワイプはピン、通常のタップは詳細、縦スクロールは一覧、を維持する。VoiceOverは1行をボタンとして読み、ピン・アーカイブをアクションに持つ。シミュレーター（LAA 16 Pro Max・iOS 27.0）で `LAAPaseoUITests` 7件と `LAAShellNavigationUITests` 4件が成功。既定スキームのsmokeはmasterと候補が同じ5件（`ConnectionSetupUITests`）だけ失敗し、unit **687/687**、personal iOS Releaseも成功した。詳細から戻った後の下部タブ欠落（BUS-360）はシミュレーターでは再現せず、詳細の戻る・左端スワイプの戻る・スクロール後の戻るの3経路でタブが戻ることを確認した。左スワイプで詳細が開く経路自体を消した。配信後の実機受入は社長が行う（エージェント側の実機確認は行わない）。
- 11/3の候補をmaster `d787a4ba`へ統合した。通知の会話名・本文、人物別未読件数、担当者別の定期実行と次回時刻、Work内のAI Usage、ピン留め上段・左スワイプ、Paseoの固定との同期、Brain索引、Date弱リンクの修正を含む。Bridge **556/556**、LAA単体 **180/180**、personal iOS Release、配信アーカイブの本体・拡張・Watch **6本のDate検査**が成功。master比較スモークは2437件中2432件成功、既知5件から新規失敗なし。FEATURE_MAPは106節/1673パス。UI初回93件は66成功・5失敗・22除外、失敗5件の再試験で3件成功。Shellは画面外ボタンのタップで2回失敗し、効果のなかった471f0d5cは未統合。見えているWork項目を順に選ぶ試験へ置き換え、該当1件が成功（build/test exit 0、xcresult 1成功・0失敗・0除外）。アプリ本体の変更はない。日誌はシート表示後の入力フォーカス失敗で実機確認を残す。高負荷の影響が有力だが合格扱いにはしない。
- Workのタスクは Linear の一覧・本人受信箱・作成/変更・コメント・添付・アーカイブ復元を実装済み。Bridgeへ既存のLinear helperと期待する本人viewer IDを設定し、本番設定から本人受信箱を読めることを確認した。Mac版から既存課題BUS-322の本文を保存し、Linear側の更新を読戻した。iPhoneの操作・通知配送は別の受入確認とする。
- Driveは Studio タブの「Drive」から既存の Assets 画面（Drive/Studio切替）へ入る。5タブは変えていない。設定は全タブで右上の同じ位置（作成系は左上）。
- Mac版の最新は **0.1.15 (2611122135)**（製品コード `8baf5078`、2026-11-12、配信の正本はBUS-418。公証・staple済み、DMGのSHA-256 `d82d315c4a9d0dc75f0c8da808dce43c174c76c2d6501d30c40748c7419b8358`）。mini・MacBookの両方へ導入し、配布物との一致と起動後のBridge応答200を確認。MacBookでの配置は、既定シェルがzshで引数の変数が分割されないため、bashスクリプトにして実行する。その前は **0.1.15 (2611121731)**（`7a04f7f3`、BUS-411、両Macへ導入済み）、**0.1.15 (2611092302)**（製品コード `07392664`、2026-11-10。公証・staple済み、DMGは `build/laa/mac/2611092302/`、SHA-256 `ce4c1561d5fb7ca1ad2a1bd55809616a3835f50ee850d5defc9d47fb8be009ab`）。miniへ導入し、指紋一致と起動後のBridge応答200を確認。MacBookはオフラインで未導入。前版は **0.1.15 (2611092029)**（製品コード `c138fe53`、2026-11-10、配信の正本はBUS-389。公証・staple済み、DMGは本体チェックアウトの `build/laa/mac/2611092029/`、SHA-256 `c425c7f4cf40b840d231d861da513a84ad205c6a094d45dbfc6e7fb910d8c27d`）。前版のminiでは指紋一致、起動後のBridge応答200、Settingsの開閉・節の切替・メニューのSearch/Reloadを確認した。MacBookの最後の導入確認は **2611090712**（`e9cb47ed`）。現在はオフラインで実際の版を再確認できていない。2611090712は `hq/harness/place_mac_release.py` で両Macの `/Applications/LAA.app` を置換し、`verify_mac_release.py` で成果物との一致と両MacのBridge応答200を確認した。miniのグループで入力欄を押すと下の行の右端にSendが出てマイクがなく、キー入力でSendが有効になることを確認した（送信はしない）。laa-navの `type` はMacの入力欄にAXの値だけを書き、下書きとSendに届かないことがあるので、入力の確認にはSystem Eventsのキー入力を使う。2611090507では、Macのツールバーが「電話＋会話メニュー」の1項目をメニュー1つにまとめ、電話を押すと会話メニューが開いていた。Macだけ別項目に分けて直し、miniでMonet（Dots）の電話からChromeでDot画面が開くことを確認した（Dots担当も実測）。Macのボタンはあるかどうかだけでなく、押して結果まで確かめる。Mac UI自動試験は、Mac miniでrunnerがGatekeeperの確認画面で止まることがあるため成功扱いにせず、シミュレーター試験と実アプリの撮影で代える。Docのショートカット（⌃⌥⌘J・メニューバー・物理キー）の発火は未確認（BUS-321）。MacBookの操作は既存の1Password Agents「MacBook」・パスワードSSHを使い、社長の使用中は画面に触らない。登録済み端末を作り直さない。
- AI Usageは収集元の応答が30秒を超えることがあるため、表示サービスの取得待機を65秒へ調整した（devのusage-meters、関連45試験成功）。社長の承認後に表示サービスだけ再起動し、04:08 JSTに8提供元の新しいfeedとMac版の利用枠・API月次値・取得時刻を確認。指標ごとの取得不能は数値を出さない。
- Bridgeの遅い読み取り（routines/Studio/usage）は前回成功値と `fetchedAt` を返す。Work の定期実行は期限切れでも「最新ではない可能性」を出さない（2026-11-11 社長指摘。読み取りの失敗は表示する）。Googleのカレンダー通知は初回有効化時刻を台帳に残し、有効化前の過去分をまとめて送らない（以後の失敗・再起動の追送と重複抑止は維持）。
- 本番BridgeとLAA通知リレーは、社長の対象別承認に従って2026-11-03 09:11 JSTに各1回再起動し、新PIDとhealthを確認した。既存の本人端末の `brain:owner`・`calendar:write`・`media:write` とGoogle通知の初回時刻を保持。既存notifierの自己宛て受入通知は配送成功を返したが、iPhoneの表示・タップ先は未確認。Bridgeの再起動は2026-11-08から社長の承認なしで行ってよい（社長判断）。通知リレーの再起動は従来どおり対象別に承認を得る。
- iPhoneは05:41 JSTにTestFlightでLAA **2611021926**・音声 **2026110301** が「開く」表示で、更新済みを確認した。LAAの5タブ、Todayの11/3「文化の日」、Driveの実動画一覧・サムネイル・再生の進行・10秒送り・PiP表示を実機確認。動画は初回の読み込みが長く、pause/play後に進行した。続きから再開・PiP復帰・AirPlay・音声は未確認（BUS-338）。Brain・HQのSyncTrain移行とiPhoneのObsidian削除はHQ台帳の別作業で確認済みのため、フォルダ選択や削除を重ねて行わない。Brainの編集・復元、Linearの実書込み・通知、PaseoのIME/音声、WidgetKit、通話と音楽の受入は未完了。旧アプリの削除やStudio Webの撤去を配信成功だけで進めない。 09:31には旧2611021926でCielとの2回目のチャット中に入力不能となり、process-exit watchdog（5秒）で終了した。終了時はSwiftUIのレイアウト処理中だが、最初の入力停止原因は未確定（BUS-359）。Chat/Composerの該当実装は最新版と共通のため、配信だけで修正済みとは扱わない。社長が別タスクでiPhoneを使用中のため、実機操作は中断してコード調査を進める。

## 判断待ちと未解決（Linear「LAAアプリ」）

現在の作業・本人判断はLinear「LAAアプリ」を正本とする。接続（BUS-318・342）、BrainのSyncTrain受入（BUS-321）、Mac版（BUS-322）、通話（BUS-317・319）、CI（BUS-323）と各画面の課題を参照し、ここへ課題状態を複製しない。Xcodeの配信拒否（BUS-320）は解決済み。GitHubはフォークのActions利用規模を理由に停止中で、再有効化の判断までは上のローカル代替ゲートを使う。

## 環境の注意

- `xcode-select` はCommandLineToolsを指している。xcrun・xcodebuildには `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` を付ける。
- App Storeの自動更新でXcodeが変わることがある。27.2では `xcodebuild -runFirstLaunch`（`laa-admin` 経由）とMetal Toolchainの追加が必要だった。
- push relay（launchd `com.laa.hortensia-relay`）は本体チェックアウトの `scripts/laa/relay-run.sh` から動く。worktreeから入れない。
- Bridgeの `brain:write`（既存ノートの上書き）は無効を維持する。iPhoneのSyncTrainとLAAは「このiPhone内/LAA」のBrain・HQへ結び付け済み（HQ台帳96101d7）。オフライン編集・移動・.trash・競合検出・保存履歴はこの端末内の経路で、Bridgeの上書きとは区別する。[BRAIN-WRITE §10](BRAIN-WRITE.md#10-iphoneローカルのノート管理と下書き2026-11-02) を参照する。
- Mac CatalystのTextEditorでは、AXの値だけの書換えがSwiftUIの保存内容へ反映されなかった。通常入力の選択範囲を確認して保存し、Linearから本文を読戻す。送信成功だけで入力の一致を確定しない。
- 秘密は親だけが1Password Agents経由で扱い、workerへ渡さない。workerにBrainを読ませない。
- StudioのUI試験（`LAAStudioUITests`）は `scripts/laa/studio-ui-fixture.mjs`（api 19582／control 19583）を先に起動し、アプリへ `LAA_BRIDGE_DEFAULT_ADDRESS=http://127.0.0.1:19582` を渡す（DEBUGのみ有効。simulatorのhttpは127.0.0.1だけ許可）。
- Conduitプラグインの更新は、HQの定期処理（`hq/tools/CONDUIT-UPDATE.md`）が判断する。

## worker共通指示（各指示の先頭に貼る）

```text
plan_id=<受付時のD1計画ID>
Repo: LaaFloralia/hermes-conduit（master = LAA版）。最初に /Users/laa/AGENTS.md、/Users/laa/dev/PROJECT-RULES.md、repoの PROJECT-RULES.md と docs/laa/SESSION-HANDOFF.md を読んで従う。iOS作業は自分で行い、再委譲しない。
仕様: docs/laa/ROADMAP.md（担当タスクの行）、docs/laa/DESIGN.md（v2。Liquid Glass、ナビゲーションと操作ラベルはLAACopyの英語、本文は日本語可）、docs/laa/BRIDGE.md（§9「親の決定」を優先）、bridge/README.md、CONTRIBUTING.md（FEATURE_MAP）。
コード: LAA版だけを変える。Conduit/LAA/<担当領域>/ に置き、LAA_BUILD で囲む。色・余白・角丸・文字は LAATokens から取る。既存のBridgeクライアント、ペアリングとKeychain、エラー対応を再利用し、2つ目のクライアントを作らない。共有ファイル（タブ、project、Localizable）は登録に要る最小行だけ変える。サーバーにない機能は作らず、理由付きで無効表示にする。
ビルド: `xcodegen generate --spec project-laa.yml`。xcrun・xcodebuild には DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer を付ける。署名なしのビルドは `laa-app-gate pre hortensia` に任せる。SwiftPMがログインKeychainで止まる時は -packageAuthorizationProvider netrc と GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/usr/bin/false を使う。Keychainのダイアログには答えず、回避もしない。
検証: 新しいロジックのunit test（ソース）と `laa-app-gate pre hortensia --src <作業ツリー>`。Macの画面は `capture.py --platform mac`。シミュレーターは使わない（2026-11-27廃止）。必要な時は実Bridgeで確かめる（laa-bridge pair で試験端末を作り、終了時に失効させる）。通常・空・エラー・オフライン・未ペアリングを含める。docs/FEATURE_MAP.md を更新し、社長が実機で確かめる項目を挙げる。
マージ: origin/masterから分岐する。親が順番を渡したら最新のorigin/masterを通常mergeし、SESSION-HANDOFFのゲートを通す。fast-forward後にbranchを消し、local/remoteのSHA一致を確かめる。
衛生: プロセス一覧は pgrep -x <name> か ps -o pid,ppid,comm だけ。Brainを読まない。laa-console integrity は走らせない。秘密を出力しない。自分のビルドキャッシュは終了時に消す。親への返答は短い日本語で、結果・SHA・検証・実機確認項目・未解決点。
```
