# 社員マスコット

現役12名は、透過静止画2点・待機2サイズ・思考・調査・60コマ回転の各7点を同梱する。Monetの別窓口や派遣社員はこの12名に含めない。人物の像と旧2.5Dは削除した。作り方と追加時のチェックは [DESIGN.md「社員マスコットの制作手順」](../../DESIGN.md#社員マスコットの制作手順)。

各社員フォルダには次がある。

- `<id>-research-512.mov`：リサーチ・参照閲覧・ツール実行用のDots風512²ループ（既存10体は旧Magnific Kling 2.6生成。Magnificは2026-12-05廃止済みのため新規・更新は Google AI Ultra Flow / Colab-B Wan 2.2 経路で生成）。HEVCアルファ hvc1、24fps、約4秒。
- `<id>-thinking-512.mov`：思考中（thinking）用のDots風512²ループ（新規・更新は Google AI Ultra Flow / Colab-B Wan 2.2 経路）。HEVCアルファ hvc1、24fps、約4秒。
- `<id>-idle-768.mov`：通話・大きな表示用の768²待機ループ。HEVCアルファ hvc1、24fps、約4秒。
- `<id>-idle-512.mov`：小さな表示用の512²待機ループ。継ぎ目を1コマ目へ完全に戻し、HEVCのGOPを両端のI-frameに合わせた修正版。
- `<id>-turn.heic`：360度、60コマ、768²、アルファ付き（`cto-turn.heic` は既存ニードルフェルト3Dを維持。Blender試作はJ1判断で不採用）。
- `<id>-avatar-512.png` / `<id>-hero-1024.png`：既存の静止画。

2026-12-06、Chatで考え中に社員がひとまわり小さくなる不具合を直した。原因は素材側で、`thinking` と `research` のループが待機ループより小さく（体の高さ0.40〜0.54に対し待機0.57〜0.79）、低い位置に描かれていたため。画面の枠・余白は待機と同じ。`scripts/laa/staff_3d/reframe_motion.swift` で1コマ目の体の外接枠を `idle-512` の1コマ目へ合わせて拡大・移動し（内接円の外0 pxは維持）、`encode_motion.py` で両端I-frame・asset-barの全項目通過まで再符号化した。`thinking` は8体が誤差1 px以内、Euler 19 px・Fermi 10 px（512²基準）。`research` はIris 0 px・Shannon 5 px・Euler 7 px。残る7体（Monet・Monet（無検閲）・Argus・Morgan・Talos・Ada・Fermi）の `research` は道具が横に広く、円内に収める制約のため体が待機の7〜8割のまま。

現役12名の検査は `asset-bar check --kind loop` を512²の36本（450 KB以下）と768²の12本（`--max-kb 1200`）に分ける。回転は `--kind turn` と全60コマの実デコードを併用する。2026-12-12にSolon・Ada・Talosの回転時の白い縁を修正。採用済みの形・回転方向・角度順は維持した。

| id | 名前 | 像 | research 512 | thinking 512 | idle 768 | idle 512 | avatar | hero | 状態 |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| monet-uncensored | Monet（無検閲） | 紫の花 | 306 KB | 420 KB | 360 KB | 213 KB | 189 KB | 883 KB | 採用済み |
| monet-dots | Dots | 茜赤の糸巻き・生成り羊毛の3点刺繍 | — | — | — | — | — | — | 退役（2026-12-14 Hortensiaから撤去。素材はgit履歴から復元） |
| argus | Argus | 深い青緑の孔雀・金糸刺繍と真鍮のつまみ | 409 KB | 411 KB | 663 KB | 373 KB | 266 KB | 1062 KB | 採用済み（2026-12-12 14:03 `fup_66cd07b3a47a`・19:33 All Staff社長指示でJ7提示の改善版孔雀を採用・回転補修済み；13:21のJ7 `dec_929eb70be8433e94` 回答は不採用） |
| cfo | Morgan | 黄土色のフェルトのがま口・真鍮の口金と深緑の革印 | 221 KB | 235 KB | 837 KB | 218 KB | 228 KB | 905 KB | 採用済み（J6 `dec_da21488b64701748`） |
| cmo | Flora | マグノリアのつぼみ | 264 KB | 269 KB | 348 KB | 252 KB | 118 KB | 390 KB | 採用済み（J13） |
| cpo | Kepler | セージ色のポケット羅針盤 | 350 KB | 349 KB | 466 KB | 335 KB | 155 KB | 525 KB | 採用済み（J14） |
| clo | Solon | 栗茶色の天秤台座と両皿 | 377 KB | 407 KB | 517 KB | 376 KB | 114 KB | 386 KB | 採用済み（J52） |
| cro | Shannon | テラコッタの卵 | 365 KB | 399 KB | 610 KB | 336 KB | 206 KB | 911 KB | 採用済み |
| monet | Monet | 藤色の花 | 342 KB | 332 KB | 635 KB | 377 KB | 182 KB | 829 KB | 採用済み（2026-12-02口除去済み） |
| cos | Merlin | すもも色の帽子と巻き髭 | 319 KB | 328 KB | 362 KB | 222 KB | 160 KB | 684 KB | 退役・過去素材 |
| cso | Talos | 錫色の盾 | 262 KB | 294 KB | 609 KB | 280 KB | 195 KB | 892 KB | 採用済み |
| cto | Ada | 青緑のクッション | 386 KB | 431 KB | 519 KB | 303 KB | 209 KB | 1022 KB | 採用済み |
| researcher | Fermi | 濃紺アーカイブ洋書 | 276 KB | 299 KB | 848 KB | 390 KB | 244 KB | 929 KB | 採用済み |
| design | Iris | 梅渋色アンフォラ壺＋木製ピン | 287 KB | 398 KB | 465 KB | 253 KB | 252 KB | 883 KB | 採用済み |
| reviewer | Veritas | 深松色の封蝋検印（クルミ木柄・真鍮リング） | 400 KB | 351 KB | 425 KB | 261 KB | 144 KB | 585 KB | 採用済み（2026-12-10 J8 `dec_49ef3d65e69531db`・Flow Omni 1.2 Flash） |
| soap | 薬用石鹸 | 白いフェルト石鹸と泡 | — | — | — | 353 KB | 122 KB | 557 KB | 会話専用の既存素材 |

- Argusは2026-12-12のAll Staff社長指示（14:03 `fup_66cd07b3a47a` / `uid=25dc52acb6c44b7d9fcdb3a39a1f0ce6`・19:33 `uid=fb374c515d3646afa8f66c809e995234`）を承認根拠として、狐（J8 `dec_e4c124dcd9af03b7`）からJ7提示の改善版羊毛孔雀（深い青緑の羊毛・金糸刺繍の7枚尾羽・真鍮のつまみ、全60コマ回転の背面無地・正面金糸連続性・位置合せ・外縁補修済み）へ差し替え7点を採用（13:21のJ7 `dec_929eb70be8433e94` 回答自体は却下のため承認根拠にしない）。
- Dots（`monet-dots`・派遣社員、Monet（無検閲）より下位に配置）は2026-12-12社長指示により、他社員と同質感の手作り羊毛フェルト糸巻き（茜赤＋上縁の生成り羊毛3点刺繍）を新規制作し、静止画2点・待機2サイズ・思考・調査・Flow Omni 1.2 Flash 60コマ回転の7点を採用。 2026-12-14社長指示でHortensiaから撤去し、素材7点を同梱から外した（復元は2026-12-14より前のgit履歴）。
- 2026-12-12の4体（cfo・cmo・cpo・clo）は採用画の部位を動かした待機・思考・調査ループと、Flow Omni 1.2 Flashの周回動画を使った60コマ。背面は推定。
- 旧版の `<id>-turn.heic` はKling 2.6の周回動画から作った（背面はAIの推定。MonetとTalosの裏の飾りも生成物）。Monet（無検閲）は2026-11-08採用素材。
- 元の動画と採用画はStudio作品「LAAアプリ｜社員マスコット」（`cf51462f-250f-413b-9f6e-b41540841fec`）にある。

## 薬用石鹸（soap）の採用素材

社員「薬用石鹸」はMuse固定の会話専用。採用Bの体を白へ補正し、泡・黒目・青緑の口を保った。社員の表示色は温かいベージュ（#DCCAAA）で、体の色とは分ける。`soap/` の4素材は同梱・premultiply・回転60コマの検査に合格済み。待機は4秒・96コマ、回転HEICは768²・60コマ・1,006,740 B。全社員を調べる `LAAStaffCallTests` で継続検査する。会話リンクの許可と実アプリでの起動は、制作正本の「アプリへの社員追加チェック」に従う。
