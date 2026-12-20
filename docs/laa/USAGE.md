# Usage・Mac状態のデータ契約

2026-11-29 — Usage cards（AI Ultra・AI Ultra (Others)）. 2026-11-25 — Chat / Usage integration.UsageはAI利用量と端末・Google共有容量の自動取得値を扱う。認証情報や上流の請求データ本文は返さない。応答例は [fixtures/usage/](fixtures/usage/) にある。

## 1. 指標と取得元

| 指標 | 取得元・単位 | 欠測時 |
|---|---|---|
| 各サービスの利用枠 | CodexBar → ローカルproxy `/widget`、残り% | 数値なし |
| 自動取得可能な残高 | 同proxy、USD・クレジット | 数値なし |
| AI Ultra（複数Ultraアカウント：`ultra`・`ultra2`・将来の`ultra<N>`。旧Pro Sub2〜4は2026-12-05終了済で自動省略） | `laa-agy-pool usage` の `agy -p /usage`（モデルを呼ばない）→ usage-meters → 同proxy（`source: agy-usage`）。各アカウントの5時間・週の残り%と3p（Claude/GPT）枠 | アカウントごとに数値なし。サインイン切れは `auth_required` |
| Muse（Muse1・Muse2・Muse3） | Museの常駐が設定のUsage欄を読んだ記録 `~/.local/state/laa-muse/accounts.json` → usage-meters `muse_usage.py` → 同proxy（`source: muse-usage`）。Free枠の週の残り%（アプリを開かない） | アカウントごとに数値なし。サインイン切れは `auth_required` |
| GPT API・Claude APIの残高 | 請求画面で確かめた残高（HQ `catalog.verifiedMoney`、確認日時付き）。usage-metersが `balance` として渡す。両社とも残高のAPIを公開していない（2026-11-11確認：AnthropicのAdmin API・OpenAIのCosts APIは使用額だけ、ダッシュボードの請求経路はブラウザのセッション専用） | `not_auto`・数値なし。使用額で代用しない |
| nanoGPT | 表示しない（2026-11-11に社長が解約）。proxyが行を送ってもBridgeは読まない | — |
| Codex・GPT API | 表示しない（2026-11-28、GPT解約 D-42）。Bridgeの `USAGE_PROVIDERS` から外し、proxyが行を送っても読まない。以下のGPT API・OpenAIの記述は解約前の経路の記録 | — |
| DeepSeek API・Liquid AI | 表示しない（2026-11-29 社長）。アプリの枠から外し、Bridgeも読まない | — |
| AI Ultra (Others)・AI Ultra 2 (Others) | HQ `harness/benefits.json` の `meters`（Ultra1）と `peers.ultra<N>.meters`（Ultra2以降、2026-12-09）。毎日06:00の定期取得 `laa-usage-daily` が書く → usage-meters の `google-ai-ultra-others`・`google-ai-ultra<N>-others` 行 → 同proxy（`source: benefits`）。API開発クレジット残・期限、Prepay残高、今月の使用額と月次上限、Flow・Flow Music・Colab・ストレージ | 項目ごとに `unavailable` と理由（本人認証が要る物は `auth_required`）。0で埋めない |
| Claude API使用額 | Anthropic従来Cost API、今日・今月のUSD | Admin key未設定・認証失敗・取得失敗を区別 |
| GPT API使用額 | OpenAI Costs API、今日・今月のUSD | 同上 |
| Jev・Google Cloud・Google Flow | 取得も表示もしない（2026-11-01に廃止。古い保存値は表示しない） | — |
| CPU・メモリ | Bridge内サンプラ、percent・bytes、10秒キャッシュ | nullと理由 |
| Mac空き容量 | `laa-storage-guard` 状態ファイルのGB、`checked_at` | 読取失敗はnull。26時間超はstale |

Claude・GPTの費用は日単位で、今日・今月の区切りをUTC、取得時刻を日本時間で示す。`observedAt` は取得時刻であり、上流の反映済み時刻ではない。Anthropicの従来Cost APIは現在も提供され、`amount` は米セント、反映は通常5分程度だが、個々の反映済み時刻や最大遅延は示されない。新規統合に推奨されるAnalytics APIは通常4時間、最大24時間の遅れなので、鮮度を優先して従来APIを使う。従来APIが停止すれば `fetch_failed` となり、保存済みの古い金額は表示しない。Analyticsへの移行は、遅延を受け入れる判断か上流の鮮度改善を条件とし、`data_refreshed_at` を基準にする。根拠: [Anthropic従来API](https://platform.claude.com/docs/en/manage-claude/usage-cost-api)、[Anthropic Analytics API](https://platform.claude.com/docs/en/manage-claude/usage-cost-analytics-api)。

OpenAI Costs APIの `amount.value` は返された通貨単位（USDならドル）で、反映遅延の上限は確認できない。両社の費用とも取得から10分未満に限るが、取得の鮮度は上流への反映完了を保証しない。費用は返った日次バケットだけを数え、欠けた日を0で補わない。今日（UTC）の金額は、応答に今日のバケットがあるときだけ出す。無ければ今日の項目だけ `freshness_unknown`（数値なし）とする。今月（UTC）は返ったバケットの合計で、今日のバケットが無くても過去のバケットがあれば金額を出す。バケットが1件も無い応答は確認できた金額が無いため `freshness_unknown` とし、0を出さない。使用ゼロの日が `results` の空のバケットとして返り、それが今日なら0を出す。Priority Tier費用は従来Cost APIに含まれない。

[OpenAI Costs API](https://developers.openai.com/api/reference/resources/admin/subresources/organization/subresources/usage/methods/costs)は空の日の扱いを公式に明記していない。2026-10-22〜11-01の実応答では、使用ゼロの日も `results` が空のバケットとして毎日返り、最終ページは `has_more: false`・`next_page: null` だった。全ページの終端と日付範囲・昇順・重複なしを確認する。これはその期間の観測であり、公式保証ではない。

Anthropicの従来Cost API（`/v1/organizations/cost_report`）が使用ゼロの日を空バケットで返すかは、[従来Cost APIの資料](https://platform.claude.com/docs/en/manage-claude/usage-cost-api)からは確認できていない。そのためOpenAIと同じく返ったバケットだけを数え、月初から当日までの全日が揃うことを要求しない。実応答は§6で確認する。

CodexBar 0.74.0の `serve` はproviderごとのエラーを返す場合があり、proxyは `error` を持つ行を無効にする。一方、同一アカウントの一部失敗では、CodexBarがエラー行を最後の正常行そのもので置き換えるため、エラーは見えず `usage.updatedAt` もその行の時刻のままになる。proxyはその時刻を使い10分で消す。各providerの内部取得経路すべてが元の観測時刻を正しく保持することまでは未確認。値が同じことだけでは期限切れにしない。根拠: [CodexBar 0.74.0のserve実装](https://github.com/steipete/CodexBar/blob/v0.74.0/Sources/CodexBarCLI/CLIServeCommand.swift)。

以前の `clef` は自動取得の数値ではなく、ローカルhealthからの「主系／予備／一時停止」という文字の接続状態だった。Usageの数値一覧には該当する表示項目がないため、今回のfeedには含めない。

## 2. 実装前の実測

2026-10-29のproxyとConsoleの状態、dashboard analyticsの401、storage-guardの走査約50秒という調査結果は、当時の状態であり現在の稼働確認ではない。Consoleの古いsnapshotを値の正本にしない。再起動・実環境確認は統合担当が行う。

## 3. 取得と保存

proxyとBridgeはバックグラウンドで取得し、要求時に上流を待たない。Bridgeは一度に一つだけ取得し、表示用payloadをメモリに保持する。取得失敗時は消し、再起動時も新しい取得を待つ。以前の `usage-feed.json` は読まず、更新もしない。proxyの `/health` は最終成功時刻、表示可能なprovider数、feedの期限状態を返す。

## 4. 契約

`GET /v1/usage` はscope `usage:read` を要求し、`{data:{items,nextCursor,fetchedAt},requestId}` を返す。`fetchedAt` は表示中のfeedを受け取った時刻（未取得はnull）で、要求はその読み取りを待たない。個々のitemは `{id,kind,label,value,unit,source,observedAt,availability,stale,estimated,expired,nullReason?,detail?}`。欠測・期限超過・失敗・手動確認のみの項目は `availability:unavailable`、`value:null`、理由を返し、数値を含むdetailを返さない。0は正常に取得した値が0の場合だけ。

- 自動取得項目の期限 `detail.freshUntil` はproviderの `updatedAt`、feedの `fetchedAt`、受信時刻の最も早い時刻から10分以内。provider側の期限がさらに早ければそちらを採用する。期限ちょうどからBridge応答の数値はnullにする。端末の前回値は後述の表示契約に従う。時計差のため未来120秒まで許容し、期限の起点は受信時刻を超えない。時刻の欠落・120秒超の未来・不正は取得失敗とする。
- `verified` や手動確認だけの値は自動取得なしとし、数値を返さない。quotaのいずれかのresetが経過した場合も値を消す。付帯クレジットの取得時刻は別に評価する。手動reset passは返さない。
- API費用のIDは `provider.openai-api.cost-today` / `cost-month`、`provider.claude-api.cost-today` / `cost-month`。`detail.periodTimezone` は `UTC`、`detail.sourceLag` はAnthropic `typical-5m`、OpenAI `undisclosed`。反映済み時刻を推測して作らない。応答に今日（UTC）のバケットが無い場合、費用取得処理は `todayAmount` を返さず、Bridgeは `cost-today` だけ `freshness_unknown`（数値なし）、`cost-month` は返ったバケットの合計を出す。この4件は「使用額」であり、残高ではない。
- API残高のIDは `provider.openai-api.balance` / `provider.claude-api.balance`。同じprovider行の `amount`（`currency` は `USD`、無指定もUSD）が10分以内に自動取得できた時だけ `available` と数値を返す。上流行に `amount` が無い時は `not_auto`、`amount` はあるが数値でない時は `fetch_failed` とし、いずれも `value:null`・数値を含むdetailなしで返す。上流行に請求画面の確認値 `balance: {amount, confirmedAt}` がある時は、その金額（負も可）を `available`・`observedAt: confirmedAt`・`detail.sourceKind: verified` で返す。これは確認時点の値で、10分の期限の対象外だが現在値ではない。アプリは経過時間・「請求画面の確認値」と確認日時を添え、0以下は「残高なし」と示す。Costの金額をこのIDへ写さない。両社とも残高のAPIを公開していないため、自動取得の残高は無く、更新は請求画面の確認（定期確認を含む）による。
- `nullReason` は `not_configured` / `auth_required` / `not_auto` / `freshness_unknown` / `fetch_failed` / `unsupported`。原文エラー、鍵、cookieは渡さない。
- 古いBridgeの応答に `freshUntil` がない場合、アプリは観測時刻と受信時刻の早い方から10分を上限にする。同じ観測時刻を再受信しても期限は延ばさない。ただし旧Bridgeはfeedの取得時刻を渡さないため、この代用だけでfeed側の期限は再現できない。更新後のBridgeを使う。

- AI Ultra（2026-11-29 社長 / 2026-12-09 複数Ultra対応）: Googleの群は `group: google-ai-pro`・`groupName: Google AI`（導入済みウィジェットのSlot互換で維持）。主枠 `provider.google-ai-pro-ultra.quota`（必須、Bridgeラベル `Google AI Ultra`）に続き、上流feedに存在する追加Ultra枠 `provider.google-ai-pro-ultra<N>.quota`（`N >= 2`、例: `provider.google-ai-pro-ultra2.quota`・将来の `ultra3` 等、正規表現 `/^google-ai-pro-ultra([2-9]|[1-9]\d+)$/`）を数値昇順で動的に配置する（`optional: true`、Bridgeラベルはコード所有の `Google AI Ultra <N>`）。旧 `provider.google-ai-pro-sub2|sub3|sub4.quota` は `optional: true` のまま維持し、2026-12-05のプラン終了後は上流feedから消えるため自動省略される。アプリは行IDを基準に `provider.google-ai-pro-ultra.quota` を「AI Ultra」、`provider.google-ai-pro-ultra2.quota` を「AI Ultra 2」（将来の `ultra<N>` は「AI Ultra <N>」）、Work Session行では「Ultra 2」のようにコードで名付け、上流ラベル・メールアドレス・アカウント名・「Gemini」・生エラーは出さない。各Ultra行は独立して10分鮮度・reset期限・`active`・`detail.thirdPartyWindows`・`detail.active3p`・重複拒否（`duplicate_provider`）・`nullReason` 無害化を適用し、`available: false`（`auth_required` 等）でも上流に存在する限り出力する。`provider.google-ai-pro-ultra2.quota` は `business/ultra.mjs` の1枠目プレフィックス `provider.google-ai-pro-ultra.` とは衝突しない。
- Muse（2026-11-26 社長）: IDは `provider.muse-Muse1.quota`・`-Muse2`・`-Muse3`。全状態で `group: muse`・`groupName: Muse` を持ち、`active` はハーネスが送る常駐のアカウント。windowsは「週間」（10080分）の1枠だけで、Museは曜日しか示さないため `resetsAt` はnull。上流の `needs_owner_login` は `auth_required` に、それ以外の未知の理由は `fetch_failed` にする。端末名・状態・Additional残高はアプリへ渡さない。Museの常駐は仕事の前後にしか読まず、週の残りは使った時だけ動くため、usage-meters は観測から24時間 `freshUntil` を付ける（2026-11-27）。Bridgeは `source: muse-usage` で `freshUntil` がある行に限り、観測時刻の上限を24時間とし、feedの `fetchedAt` と受信時刻からの10分、上流の `freshUntil` はそのまま守る。`freshUntil` の無いMuse行と他のproviderは10分のまま。アプリは古い観測の数値を経過時間つきで出す。Usage画面はGoogleの下にMuseのカードを置き、閉じた状態は使用中アカウントの7d、開くと3アカウントを出す。ウィジェットの6行とWorkの計器には入れない。
- 名前（2026-11-29）: Usageのカードとウィジェットは Claude を「Claude Ultra」、Googleの群を「AI Ultra」と出す（feedのラベルは変えない）。値を取れない枠は0%ではなく「未取得」と空のメーターで出す。
- Usage shows every active service as a card, in this order (2026-12-09): AI Ultra, AI Ultra 2, AI Ultra (Others), AI Ultra 2 (Others), Muse; then Storage; then the collapsed On Hold disclosure (Claude Ultra, ChatGPT (Pi), OpenCode, Claude API, Refuseless; since 2026-12-11 only those the feed lists). There is no folded Others section (2026-11-29). AI Ultra (Others) opens to its rows; each shows the value, the expiry when there is one and the fetch age, or 未取得 over an empty bar. Month spend reads `spent / cap` and its bar is what the cap has left. The title row shows observation age and a refresh button for the feed; there is no per-card refresh.
- Claude's optional `detail.fableWeekly` (`claude-weekly-scoped-fable`) is a separate display-only weekly reading, not an ordinary Claude window, headline value, alert source or Work gauge input. A missing, malformed or reset-expired value is unknown; a measured 0% remains 0%.
- The medium Employee widget keeps the selected employee and Call/Chat actions on the left and quota rows on the right. Since 2026-12-09 (owner) it shows the two AI Ultra accounts only: `AI Ultra` (`5h`, `7d`) then `AI Ultra 2` (`5h`, `7d`), keyed by provider ID (`provider.google-ai-pro.quota.*`, `provider.google-ai-pro-ultra2.quota.*`); a later account the feed reports (`ultra3`, ...) adds its own two rows after them. Ultra2's rows stand even before the feed reports it (未取得). Claude Ultra is On Hold and has no row; a snapshot an older build saved keeps its Claude rows' bytes but never draws them. OpenCode, Magnific and balances stay in Usage. Each row shows the period, a 4 pt bar and a tabular value; weekly rows show their reset time when space permits. A missing reading shows 未取得 and an empty track. The bar keeps its length on tinted and clear Home Screens and in vibrant modes (StandBy, Lock Screen, a background Mac desktop): there the track is faint white and the fill solid white, because those modes keep only opacity or brightness (2026-11-26). The widget shows no visual observation age. Room runs short in this order: the reset shortens, then goes, then the provider name truncates, then every account's `5h` row drops at once (`+N`), so the accounts always show the same rows. The `7d` rows never drop, so every Ultra account stays visible on every medium widget (2026-12-09).
- メーターは値に連動する。行が現れると値まで伸び、更新のたびに新しい値へ滑らかに移る（視差効果を減らす設定では即時）。利用枠とクレジットは残りを表し、残り2割未満で要確認の色にする。容量は使用量を表し、9割以上か警告水準で要確認の色にする。Magnificは付与量（`grantedAmount`、なければ `monthlyGrantedAmount`）に対する残りを描き、補助行に付与量と残りの割合を出す。残高（Claude API・Refuseless）は、最後に補充した直後の額（`grantedAmount`）に対する残りを描き、補助行に「補充後 $X · 残り N%」を出す（2026-11-12 社長指摘）。補充後の額はどの提供元も返さないため、usage-metersが残高の増加を観測して `~/.local/state/laa-usage/balance-marks.json` に記録する（最初に見た正の残高、以後は前回より増えた時の残高）。残高が0以下なら空のメーター、補充を一度も観測していない正の残高はメーターを描かない。請求画面が付与額を示すクレジット（`catalog.verifiedMoney` の `creditComponents`）は、その付与額を分母にする。同じ内訳に期限があれば `detail.expiresOnUtc`（請求画面の日付、UTC）として渡し、Usage画面は補助行に「期限 12月13日」を出して、その日を過ぎたら「期限切れ」にする（2026-11-13 社長指摘。ウィジェットには出さない）。WorkのUsageボタンの計器も、一覧の週間枠で最も残りが少ない値を指す。2026-12-09からOn Holdのサービス（Claude Ultra等）は計器に入れず、AI Ultraの各アカウントは順に使う1つのプール（Ultra1→Ultra2）として、残りが最も多いアカウントの週間値で数える。
- GPT API・Claude APIは残高だけを表示する。残高が未取得でも行を残し、「未取得」と「自動取得できる残高がありません」を出す。補助行は請求画面へのリンクを兼ねる。今日・今月の費用を残高に代用しない。App Groupに残った旧 `provider.<id>.cost-month` は描画も前回値の代用もしない。
- アプリは起動・復帰・Usageを開いた時（60秒の重複抑止）・明示更新で取得し、前面では120秒ごとにも取得する。Usage自身も表示中の取得を持ち、別の状態を持つWorkから開いても止まらない。画面を離れるかアプリが非アクティブになると画面側の取得を止める。値を取得した時刻と、更新を試みた時刻を分ける。表示の鮮度は毎分判定する。
- **表示の期限は数値の削除期限ではない。** アプリとウィジェットは、最後に正常取得した数値と元の観測時刻を保持する。10分超・取得失敗・一部欠測でも「更新待ち」に置き換えない。アプリのUsage画面は古い値の横に「12分前」のように経過を出す（ウィジェットは出さない）。未取得は0で埋めず「未取得」。既知の取得失敗・認証不足は理由を1行だけ添える。Bridgeが返すunavailable/nullは新たな観測値ではなく、クライアントに保存した前回値を消す指示にはしない。
- The new provider cards and medium widget show ○ when a displayed window reaches its reset, rather than displaying the prior percentage or assuming 100%. The saved observation is not erased; the next successful observation replaces it.
- アプリとウィジェットはApp Groupのlauncher-v1.jsonで要約を共有する。アプリの表示用項目は同Groupのusage-items-v1.jsonに保存し、再起動時も前回値を読める。これらのJSONには認証情報を入れない。ウィジェットはタイムラインの再読込時に、認証付きのGET /v1/usageを直接実行する（要求8秒、全体10秒、リダイレクトなし、ディスクキャッシュなし）。接続情報は既存App GroupのKeychainに端末限定・初回ロック解除後で共有する。端末の既存トークンとusage:readの権限判定を使い、Tailscaleを認証の代わりにはしない。
- 接続解除・接続先変更・401・403では、表示用キャッシュと共有接続情報を消す。飛行中のウィジェット取得は接続情報を読戻してから保存し、接続が変わっていたら破棄する。アプリとウィジェットの共有JSONの書込はプロセス間ロックで直列化する。Magnificの単位はAI creditsで、USDに換算しない。
- Jev・Google Cloud・Google Flow は取得も表示もしない（2026-11-01に廃止）。端末に古い保存値が残っていても落ちず、描画しない。

`GET /v1/mac/status` は従来どおり `host.cpu`・`host.memory`・`host.disk` を返す。usageと別のホスト状態であり、diskの26時間判定を変更しない。

### AI Ultra (Others) の契約（2026-11-29、加算のみ）

usage-meters の `/widget` は `{id: "google-ai-ultra-others", kind: "benefits", source: "benefits", updatedAt, meters: [{key, amount, unit, grantedAmount?, totalBytes?, expiresOn?, fetchedAt, status, reason?}]}` を1行で送る。`key` は `api-credit`（JPY、Developer Programの月次クレジットの残りの合計、`grantedAmount` は付与額、`expiresOn` は最も早い失効日）・`prepaid`（JPY）・`month-spend`（JPY、`grantedAmount` は月次上限）・`flow`・`flow-music`（credits）・`colab`（CU）・`storage`（bytes、`totalBytes` 付き）。Bridgeはコードで持つ同じ鍵だけを `provider.google-ai-ultra-others.<key>`（`kind: balance`、`group: google-ai-ultra-others`、`groupName: AI Ultra (Others)`）へ写す。`status: ok` で数値があり `fetchedAt` から8日以内なら `available`・`observedAt: fetchedAt`・`detail.sourceKind: daily`。それ以外は `unavailable`・`value: null` で、`status` が `auth_required` / `not_configured` ならそれを、8日超は `freshness_unknown`、その他は `fetch_failed` を理由にする。既存の項目・IDは変えないため、配信済みのアプリはこれらの行を無視して動き続ける。

### 2026-12-07 仕様改定・検証済み境界

- **Claude API**: `On Hold` 折りたたみ領域へ移動（`LAAOnHoldPolicy.heldUsageProviders` / `LAAWidgetUsageBuilder.slots`）。
- **Muse**: `muse-Muse1|Muse2|Muse3` を単一の `provider.muse.quota`（表示名 `Muse`）に統合。Bridge側でアクティブかつ取得済みのアカウントを優先選択し、アプリは単一カードで週間Free残量のみ表示する。
- **AI Ultra (Others)**: `prepaid` と `month-spend` を表示・配信対象から除外。`flow`（月次上限 25,000 credits）・`flow-music`（月次上限 30,000 credits）・`colab`（月次上限 2,000 CU）は残量／月次上限の分数メーターとして描画する。
- **Claude Ultra 5h枠の除外**: Claude Ultra には5時間制限が無いため、Bridge（`proxy.mjs`）・Usageカード・ウィジェットから5時間枠（`windowMinutes === 300`）を除外し、`7d` と `Mythos` のみ表示する（`dev/usage-meters/usage-proxy.py` の `:8081/widget` は `quota_gate.py` 互換のため維持）。
- **AI Ultra 3p（Claude/GPT）5h枠の `未取得` 解消**: `agy -p /usage` は `3p-weekly == 0%` のとき `3p-5h` を `disabled: true` として返す。無効／未付与の `3p` 枠を「未取得」で強制合成せず、実取得できた有効枠のみ表示する。
- **AI Ultra VM 容量（検証済み境界）**: Gemini App Task VM（`gemini-task-vm`）には公式 API・CLI・ローカル指標が存在しない。Colab CLI（`~/.local/bin/colab usage`）は CU 残量と現在の `Active assignments` のみを返し、同時 VM 上限は Google 非公開（`hq/tools/COLAB.md`）。架空の上限・使用率は一切作らず非表示とする。
- **AI Ultra Gemini チャット枠（検証済み境界）**: `gemini.google.com` 消費者向けチャットの利用枠は Antigravity と完全に分離されており、公式 API／取得経路が存在しない（`hq/logs/gemini-context-20261206.md` 確認済み）。架空の数値は作らず非表示とする。

### 2026-12-09 仕様改定（複数Ultra枠対応）

- **Bridge 複数Ultra動的投影（`bridge/src/usage/proxy.mjs`）**: `provider.google-ai-pro-ultra.quota`（必須、ラベル `Google AI Ultra`）の直後に、上流 `/widget` に含まれる `google-ai-pro-ultra<N>`（`N >= 2`、例: `google-ai-pro-ultra2`・将来の `ultra3` 等）を数値昇順で `provider.google-ai-pro-ultra<N>.quota`（`optional: true`、コード所有ラベル `Google AI Ultra <N>`、`group: google-ai-pro`、`groupName: Google AI`）として出力する。単一Ultraのみのfeed・オフライン時のunavailable一覧は従来どおり互換維持。
- **独立検証と無害化**: 各Ultra行ごとに重複拒否（`duplicate_provider`）、10分鮮度・reset期限、独立した `active`・`detail.thirdPartyWindows`・`detail.active3p`、`available: false` 時の `nullReason` 無害化（メール・トークン・生エラー非転送）を適用する。`business/ultra.mjs` は `provider.google-ai-pro-ultra.` プレフィックスで1枠目のみ参照するため `ultra2` 以降と衝突しない。
- **ID基準の表示名と旧Sub2〜4の自動省略**: HortensiaのUsage画面・中ウィジェット・Work Session行はプロバイダID基準で `AI Ultra` / `AI Ultra 2`（将来の `AI Ultra <N>`、Session行は `Ultra 2`）を表示する。2026-12-05終了済の `google-ai-pro-sub2|sub3|sub4` は `optional: true` により上流から外れた時点で自動省略される。
- **中ウィジェットの対称7dレイアウト**: （同日の次節で置換）複数Ultra枠が存在するとき、中サイズEmployeeウィジェットは `Claude Ultra`（`7d` / `Mythos`）と各Ultra枠の対称 `7d` 行を並べていた。

### 2026-12-09 仕様改定（Claude Ultra On Hold・ウィジェットはUltra2垢・AI Ultra 2 (Others)、社長）

- **Claude Ultra → On Hold**: Usage画面ではOn Hold折りたたみ領域の先頭（Claude Ultra・ChatGPT (Pi)・OpenCode・Claude API・Refuseless）へ移し、ウィジェットから外す。サブスクは2026-12-13（今週末）まで使うため、カードは7d・Mythosを読み続ける。Bridge・usage-metersのClaude行はそのまま。
- **ウィジェット＝Ultraの2アカウント**: `AI Ultra 5h / 7d`・`AI Ultra 2 5h / 7d` の4行固定（行IDは従来と同じ `provider.google-ai-pro.quota.session|weekly`・`provider.google-ai-pro-ultra2.quota.session|weekly`）。狭い時は両アカウントの5h行を同時に外し、7d行は外さない。snapshotは週間値を先に保存する。
- **AI Ultra 2 (Others)**: usage-meters が `benefits.json` の `peers.ultra2.meters` を `google-ai-ultra2-others` 行（`name: AI Ultra 2 (Others)`、同じ7鍵・同じ無害化）で送り、Bridgeは `provider.google-ai-ultra2-others.<key>`（`group: google-ai-ultra2-others`、`groupName: AI Ultra 2 (Others)`、allowlist付き `detail.reasonCode`：`flow_terms_pending`・`music_single_session`・`prepaid_not_enabled`・`console_signed_out` 等）へ写す。1枠目の行が先、追加枠は番号順、同じ行の重複は `duplicate_provider`。アプリはAI Ultra (Others) の直後に同じ形のカード（Antigravityマーク・開閉キー `provider.google-ai-ultra2-others`）を置き、2026-12-11以降はAI Ultra (Others)・AI Ultra 2 (Others)の両カードを既定で展開表示し、未取得行には `reasonCode` に応じた日本語の理由（例: Flow利用規約未同意）を添える。2026-12-11時点のUltra2は、APIクレジット（¥15,921）・Colab・Storageが取得済み、FlowはUltra2アカウントで初回のプライバシー／利用規約確認が未了（`auth_required` / `flow_terms_pending`）。
- **Workの計器**: On Holdのサービスを除き、AI Ultraの各アカウントを順に使う1つのプールとして数える（上記）。

### 2026-12-11 仕様改定（Web Gemini・誤Stale・未取得の整理、社長）

- **Web Gemini 5h・7d**: `laa-gemini-task usage --account all` が書く `~/.local/state/laa-gemini-task/usage.json`（`laa.gemini-task-usage.v1`、アカウントごとに `checkedAt`・`fiveHour`/`weekly` の `usedPercent`・`resetText`・`resetsAt`）を、`laa-usage-daily`（10分ごと）が1時間ごと・記録したリセットを過ぎた時に再取得する（失敗後は30分待つ。状態は `~/.local/state/laa-usage/gemini-web.json`）。usage-meters は `google-ai-ultra[<N>]-others` 行に `geminiWeb: {checkedAt, windows: [{id: 5h|weekly, windowMinutes, remaining, resetsAt}]}` を足し、Bridgeは `provider.google-ai-ultra[<N>]-others.gemini-web-5h` / `gemini-web-weekly`（`kind: quota`・`unit: percent`・`detail.sourceKind: gemini-web`・`detail.windows[0]` に残り%と `resetsAt`）へ写す。読取が5hは3時間・7dは26時間を超えたか、記録したリセットを過ぎたら数値を出さず `freshness_unknown`・`detail.reasonCode: gemini_web_refresh_pending`。アプリは各AI Ultra (N) (Others) カードの末尾に「Gemini Web 5h」「Gemini Web 7d」を残り%とリセット時刻で出し、待機中は「更新待ち」。`geminiWeb` が無い行は項目を出さない。
- **On Holdの未取得カードを出さない**: CodexBarが `codex` を読めない（No available fetch strategy）ChatGPT (Pi) と、2026-12-07に廃止したRefuseless（APIキー削除済み）は、Bridgeが行を読めた時だけ並べ（`hideUnlessAvailable`）、アプリのOn Holdは一覧にある提供元だけをカードにする。
- **日次値のStale**: 06:00の日次取得は毎日少しずつ時刻がずれるため、24時間では翌朝の取得前に誤ってStaleになった。次の取得を逃した値（30時間超）だけをStaleにする。
- **未取得の理由**: 値の無い行は「未取得」の代わりに理由の短語を出す（`flow_terms_pending` 規約同意待ち、`music_single_session` Ultra 1で計測、`prepaid_not_enabled` 前払い未設定、`console_signed_out`・`auth_required` 要ログイン、`not_configured` 未設定、`freshness_unknown` 更新待ち）。理由の無い取得失敗だけ「未取得」。

### 2026-12-12 仕様改定（ChatGPT Pro 正式復帰・Usage／Widget追加、社長）

- **ChatGPT Pro → アクティブ復帰**: `usage-meters` の `codex` ソースを `oauth`（`~/.codex/auth.json` 経由で `wham/usage` の週間枠を取得）へ切替え、Bridge `USAGE_PROVIDERS` の `codex` を `ChatGPT Pro`（常時表示）として復元。Usage画面ではアクティブ領域（AI Ultra・AI Ultra 2 の直後）に `ChatGPT Pro` カード（OpenAIマーク・7d枠）を表示し、中サイズEmployeeウィジェットには `AI Ultra 5h / 7d`・`AI Ultra 2 5h / 7d` に続けて `ChatGPT Pro 7d`（`provider.codex.quota.weekly`）の計5行を表示する（狭い時は両Ultraの5h行を同時に外し、全7d行を維持）。WorkのUsage計器もアクティブなChatGPT Pro週間枠を含める。

### 2026-12-13 仕様改定（Pi Google 稼働・クールダウン状態表示、社長 `fup_112a1779bc38`）

- **Pi Google 状態カード（`provider.pi-google.status`）**: Pi 1.9 公式 `google-ai-ultra`（Interactions API 月次サードパーティ枠）には残量%を返す公式 API が存在しないため、架空の%は一切作らない。`usage-meters` の `pi_google_usage.py` がローカルの `laa-quota-gate check --profile pi-neon-high --json` を読み、サニタイズ済みの `id: "pi-google"`・`kind: "status"`・`source: "pi-google-pool"` 行を `/widget` へ出す。Bridge（`bridge/src/usage/proxy.mjs`）は allowlist 検証を通して `provider.pi-google.status`（`kind: "status"`・`unit: "count"`・`value: activeSessions`・`detail: {sourceKind: "pi-google-pool", status, reasonCode, activeAccount, fallbackProvider, fallbackActive, fallbackAvailable, activeSessions, maxConcurrent, concurrencyCap, perAccountCap, availableSlots, resetsAt, meterAvailable: false, accounts}`）へ写す。メール・トークン・ローカルパス・生エラーは転送しない。Hortensia の Usage 画面は `AI Ultra` / `AI Ultra 2` の直後に `Pi Google` カード（`LAAPiMark`）を配置し、プール状態（稼働中／一部待機中／クールダウン中／上限到達／要再ログイン／停止中）、Antigravity 自動フォールバック状態、アカウント別（AI Ultra / AI Ultra 2）の稼働状態・実行セッション数・解除予定時刻、および「残量% APIなし」の注記を表示する。ウィジェットと Work の週間計器には入れない。LAA Console（`dev/inventory`）の AI Usage 画面も同一行を表示する。

### 2026-12-13 仕様改定（累計トークン最上部ヒーロー表示・Colab 標準メーター統一・5月前履歴遡及、社長）

- **最上部累計トークンヒーロー（`LAATokenHeroCard`）**: Usage 画面の最上部（`Usage` 見出しの直下、`Live / Tokens` タブの上）に累計トークンを大きく常時表示し、`Usage` 画面表示と同時に `/v1/usage/history` を並行取得する。累計（確認できた下限・開始日）と直下の4指標（今年・昨年・今月・今週）を1画面で見渡せ、各指標または「内訳」のタップで対応する単位の `Tokens` 内訳へ直接移動する。観測記録の無い年（2025年等）は推測せず「記録なし」と明示する。
- **Colab 標準メーターカード統一（`LAAColabCard`）**: 旧テキスト専用ボックスを廃止し、`LAAUsageProviderCard` + `LAAUsageWindowGrid`（`cpu` シンボル・接続状態バッジ・稼働中 GPU/モデル/アカウント表示）へ統一する。Ultra 1 / Ultra 2 の Colab 残量 CU（`provider.google-ai-ultra[<N>]-others.colab`）および Haru 月次枠（`provider.colab.status` の `monthCU` / `monthlyCapCU` から算出した残率%と使用量）を標準メーターバーで描画し、欠測・期限超過時は「未取得」と空トラックにする。
- **5月前トークン遡及（`usage-meters`）**: Claude Desktop `local-agent-mode-sessions/.../.claude/projects/*.jsonl`（`audit.jsonl` 除外、グローバル `message.id` 重複排除）を取り込み、観測開始日を 2026-03-22 JST へ拡張した。OpenAI Admin API は 364 日上限に丸めて旧キャッシュを保持し、Web チャット（トークン数非公開）と未観測の 2025 年は推測しない。

### 2026-12-14 仕様改定（Usage 6項目改修・Devin/Local LLM UI整理、社長 `req_77cfbe175a9a`）

- **Liveタブの累計トークン非表示**: `LAATokenHeroCard` は `Tokens` タブのみへ移動し、`Live` タブでは累計トークン数および `/v1/usage/history` 自動更新を行わない。
- **Pi Google を各 AI Ultra カード内へネスト表示**: 独立した `Pi Google` カードを廃止し、`usage-meters`（`usage-proxy.py`）および Bridge（`bridge/src/usage/proxy.mjs`）が各 `google-ai-pro-ultra[<N>]` 行へ `detail.piGoogle` を付与、Hortensia は各 `AI Ultra` / `AI Ultra 2` カード内に `LAAPiGoogleNestedSection` を表示する（旧 Bridge 互換のため `provider.pi-google.status` からのフォールバックも維持）。
- **Colab カードの Haru 月次枠削除**: `LAAColabCard` から `Haru 月次枠`（`colab.haru`）および概算使用量注記を削除し、`Ultra 1 CU` / `Ultra 2 CU` メーターと接続状態・稼働ランタイム表示のみを残す。
- **AI Ultra (Others) から Colab を非表示**: 専用の Colab カードと重複するため `LAAUsageCardModel.benefitRows` から `Colab` 行を削除（`provider.google-ai-ultra[<N>]-others.colab` 自体は `LAAColabCard` の `Ultra 1/2 CU` ソースとして継続供給）。
- **OpenCode Go を On Hold からアクティブへ復活**: `usage-meters`（`codexbar-provider-settings.json`）・`LAAWidgetUsageBuilder.slots`・`LAAOnHoldPolicy` を更新し、`OpenCode` カードをアクティブ領域へ復帰。
- **Refuseless をアクティブ Usage へ追加**: Bridge `USAGE_PROVIDERS` で `refuseless` を常時投影（APIキー未設定時は `availability: "unavailable", nullReason: "not_configured"`、残高捏造・無断課金ゼロ）、Hortensia に `Refuseless` カード（未設定時は「未設定 / APIキー未設定（設定後に残高を表示）」および請求画面リンク）を配置。
- **Devin / Local LLM の UI 整理**: `usage-meters` で `devin` を `RETIRED_UPSTREAM` へ移し、Bridge `/v1/session-options` および Hortensia モデルピッカー（`LAAModelFilter.isHiddenByPolicy`）から Devin（`swe-*`）および Mac mini Local LLM（`pi-local` / `qwen3.5:*`）を除外（Colab Open-LLM は継続）。


### 2026-12-20 仕様改定（OpenCode Go を Usage On Hold から削除・累計トークン減少の根本修正、社長）

- **Usage On Hold から OpenCode Go を削除**: `bridge/src/usage/proxy.mjs`（`USAGE_PROVIDERS`）・`Shared/Widgets/LAAWidgetUsageBuilder.swift`・`Conduit/LAA/Design/LAAOnHoldSection.swift`（`heldUsageProviders`）・`Shared/Widgets/WidgetSnapshot.swift`（`shownProviders`）から `opencode-go` を削除。`Claude`（および `Claude API`）は On Hold のまま維持。`usage-meters` の `:8081/widget` は `quota_gate.py` 互換のため `opencode-go` 行を維持。
- **累計トークン減少の修正と全プロバイダ再集計**: `usage-meters` の `history_index.py` がオフロード済み・ログ回転済みの元ファイル消失時に `facts.sqlite` の既存レシート・ACP seat 記録を削除していた問題を修正（`RETAIN_ON_VANISH`）。未特定・旧 Pro/Ultra 混在の検証済み AGY `gen_metadata`（`125.95億`）を `googleOther`（`Antigravity（未分類）`）として保持し、`geminiApi`・`deepinfra`・`opencode`（`agent-opencode-go`/`agent-opencode-free`/`opencode.db`/Hermes 直接）・`refuseless` を追加。Bridge `bridge/src/usage/history.mjs` と `LAATokenHistory.swift` も同じ9区分に対応。

## 5. 認証境界

| 経路 | 方式 |
|---|---|
| iPhone → Bridge | 端末トークン、`usage:read` |
| Bridge → proxy | ループバックのみ。表示用データのみ |
| proxy → provider | 各providerに必要な鍵を実行時のみ注入。鍵や認証先の応答本文はアプリへ渡さない |
| Bridge → storage-guard | 状態ファイルを読むだけ。走査・削除は起動しない |

Tailscaleは輸送であり認証の代替ではない。

## 6. 統合時の確認事項

各管理者キーの設定とサービス再起動は統合担当が行う。設定後、AnthropicとOpenAIの実APIを各1回確認し、使用ゼロの日のバケット（`results` が空で返るか、バケット自体が無いか）、最終ページの `has_more: false` と `next_page`（値または欠落）、UTC日付と金額を照合する。OpenAIは§1の期間で確認済み。Anthropic従来Cost APIの空バケットは未確認で、鍵の保存後に同じ観測を行う。WidgetKit receives entries at freshness and reset boundaries. The last recorded percentage can stay visible until its reset, without an on-screen age label. The widget can read the Bridge without opening the app, but iOS determines when background refresh and timeline updates run.アプリ配信・実機での切替は別途確認する。

SwiftBarは毎分feedの期限を判定するが、MacのスリープやSwiftBar停止中は最後の描画が残りうる。ウィジェットは、更新前に置いた上流Workspaceの2種が更新後も古い表示のままタップしても開かず、旧ウィジェットの削除とLAA Employeeへの置き換えが必要。systemSmallはChatとCall、systemMediumはUsageを開く経路を確認し、ロック画面用の円形・長方形は通知センターの画面からLAAを開いて未接続案内まで確認した。実際にロックされた状態での遷移は未確認。

### 旧クライアントの移行

端末に残った旧クライアントはrepoの置き換えでは消えない。統合時に次を行う。

- iPhone: Scriptableの旧スクリプト（feedを端末へ保存していた版）を削除する。残す場合は、案内用の `LAA Usage.js` に置き換える。旧スクリプトは保存済みの古い値を出し得る。
- Mac: SwiftBarのプラグインフォルダから旧 `laa-usage.2m.py` を外し、新しい `laa-usage.1m.py` に切り替える。切替は統合担当が行う。

## 7. 検証

proxyはfixtureで10分境界、失敗・部分ページ・手動値・金額とページング、今日バケットの欠落、空応答、疎な日次バケット、`next_page` の無い最終ページを検証する。API残高は、`amount` の無い上流行が `not_auto` になり費用を写さないこと、残高と使用額が同じ行に共存すること、10分経過・手入力・JPYで数値を出さないことを検証する。Bridgeは `npm test` で期限とreset、数値の欠落（今日だけ状態行・月は金額）、背景取得、再起動、認証、HTTP応答を検証する。アプリ側は、旧snapshotの `cost-month` を描画も前回値の代用もせず残高を未取得にすること、正式な残高の正常値、残高と費用の共存、10分・期限・失敗を `LAAUsageWidgetTests` で検証する。`python3 scripts/laa/test-widget-bundle-registration.py` はLAA版と上流版の登録を検証する。実接続・鍵権限・iOS実機の表示はfixture試験と区別する。

## 容量

`/v1/usage` に `kind: capacity`、`unit: bytes`、`value: 使用済みbytes` を追加する。IDは `capacity.mac-mini.memory`、`capacity.mac-mini.ssd`、`capacity.google-drive`、`capacity.google-drive.ultra`、`capacity.macbook.memory`、`capacity.macbook.ssd`、`capacity.icloud`。iCloudは取得経路がなく `unavailable` / `unsupported`。MacBookの接続失敗時はメモリとSSDを両方 `unavailable` / `fetch_failed` とする。

各利用可能項目の `detail` は `totalBytes`、`availableBytes`、`freshUntil`、`deviceLabel`、`resourceType`、`status`、`warningFreeBytes`、`criticalFreeBytes` を持つ。閾値未設定時はnull、statusはunknown。

SSDは空きが80 GiB未満でwarning、40 GiB未満でcritical、その他normal。Google共有容量は使用率90%以上でwarning、98%以上でcritical。メモリは圧力を取得しないためunknown。

Mac miniのメモリは `/v1/mac/status` と同じホストサンプラーを使う。SSDは `/` のstatfs（利用可能領域bavail、使用済みはtotal−available）から得る。

Google Driveは既存のGoogle認証接続で `about.storageQuota` とアカウントを確認する。`resourceType: google-storage` はGoogle全サービスの共有容量を表し、分子は `usage`、Drive内訳は `detail.driveUsageBytes`（取得不能ならnull）に `usageInDrive` を入れる。組織のプール容量では `limit` と `usage` は組織全体の値となる。上限なしで `limit` が返らない場合は取得不能とする。根拠: [Google Drive API About](https://developers.google.com/workspace/drive/api/reference/rest/v3/about)。数値のない項目はnullと理由を返す。

Google Drive Ultra（`capacity.google-drive.ultra`、2026-12-07追加）はGoogle AI Ultra 30TBの個人アカウント（Drive画面のUltraと同じ1Password接続・トークンキャッシュ）で同じ `about.storageQuota` を読み、期待アカウント（`DRIVE_ACCOUNTS` のultra）以外は取得不能とする。5分ごとに裏で読み、Usageの応答を待たせない。認証切れは `unavailable` / `auth_required`。閾値は `hq/tools/STORAGE.md` の予約空きに合わせ、空き2 TiB未満でwarning、1 TiB未満でcritical（小さい上限では10%・5%を上限とする）。

MacBookは既存SSH認証ラッパーで固定の読み取り専用コマンドを一度実行し、`vm_stat` と `hw.memsize` からMac miniと同じ式でメモリを、`df -k /System/Volumes/Data` からSSDの合計・利用可能量を得る。片方でも取得・解析できなければ両方を破棄する。

`/v1/usage` への要求時に、Mac miniは10秒、MacBookとGoogleは5分を更新間隔として独立にバックグラウンド取得する。重複する取得は1回にまとめる。容量の取得元には常駐タイマーを設けない。最新の取得失敗時は値を破棄する。応答は外部取得を待たず、取得時刻から10分以上経った値はstale、未来の観測時刻は拒否する。AI feedの `fetchedAt` は容量の取得時刻ではなく、各容量の `observedAt` / `freshUntil` を参照する。

## 更新の組合せ（2026-11-11）

| 経路 | 採用と動作 | 制約 |
|---|---|---|
| タイムライン | 次回取得を15分後に要求。最初の1時間は5分ごと、以降24時間まで1時間ごとの表示エントリと期限・reset境界を渡す | 取得機会と描画時刻はWidgetKitが決める。数値を予測するエントリは作らない |
| ウィジェットの通信 | OSがタイムラインを要求するたびBridgeを直接読む | オフライン・タイムアウトは最後の値を保持 |
| アプリの前面取得 | 既存の起動・復帰・120秒タイマー・手動更新で保存し、差分があればreloadTimelines | 前面の定期取得はアプリ稼働中だけ |
| BGAppRefreshTask | 15分以降でOSに要求。保存後にreloadTimelines。通常のKeychainがロック中ならウィジェット用経路で取得 | 実行の保証なし。省電力・利用状況に依存 |
| `phone.changes` push | Refreshes the shared Usage snapshot through the app's existing background path | Delivery is controlled by the OS |
| iOS 26のWidgetKit push | 今回は未接続。通常タイムラインと同じ取得処理を起動できる | WidgetPushHandler、拡張のAPNs entitlement、専用トークンの登録・送信経路が必要。既存の会話通知トークンと混用しない |

[Appleの更新予算](https://developer.apple.com/documentation/widgetkit/keeping-a-widget-up-to-date)は利用状況に応じて決まり、日常的に見るウィジェットでも1日40〜70回が目安で、15分後の指定は保証ではない。[拡張からの通信](https://developer.apple.com/documentation/widgetkit/making-network-requests-in-a-widget-extension)はタイムライン提供時に行える。[WidgetKit push](https://developer.apple.com/documentation/widgetkit/updating-widgets-with-widgetkit-push-notifications)も更新予算の管理を受けるため、プッシュだけに依存しない。Context7ではAppleのライブラリが削除済みだったため、Appleの現行一次文書を直接確認した。

Mac側はCodexBarの取得を120秒、proxyの再取得を60秒、Bridgeのfeed再取得を60秒とする。各タイマーは独立しており、取得にかかった時間と位相差が加わる。provider固有のキャッシュ（Magnificの300秒等）は別に残る。proxyとBridgeは上流を待たず保存済みの表示データを返す。上流feedの期限・手動値・不正値の棄却は維持し、古い数値の保持はクライアントの履歴として扱う。
