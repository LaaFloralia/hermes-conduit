# 社員マスコット

2026-11-29時点の全10体（稼働8体＋新規採用Fermi・Iris）は、プレミアム動画・3D回転・Dots風リサーチ＆思考アニメーション素材を同梱済み。人物の像と旧2.5Dは削除した。作り方と追加時のチェックは [DESIGN.md「社員マスコットの制作手順」](../../DESIGN.md#社員マスコットの制作手順)。

各社員フォルダには次がある。

- `<id>-research-512.mov`：リサーチ・参照閲覧・ツール実行用のDots風512²ループ（Magnific Kling 2.6）。HEVCアルファ hvc1、24fps、約4秒。
- `<id>-thinking-512.mov`：思考中（thinking）用のDots風512²ループ（Magnific Kling 2.6）。HEVCアルファ hvc1、24fps、約4秒。
- `<id>-idle-768.mov`：通話・大きな表示用の768²待機ループ。HEVCアルファ hvc1、24fps、約4秒。
- `<id>-idle-512.mov`：小さな表示用の512²待機ループ。継ぎ目を1コマ目へ完全に戻し、HEVCのGOPを両端のI-frameに合わせた修正版。
- `<id>-turn.heic`：360度、60コマ、768²、アルファ付き（`cto-turn.heic` は既存ニードルフェルト3Dを維持。Blender試作はJ1判断で不採用）。
- `<id>-avatar-512.png` / `<id>-hero-1024.png`：既存の静止画。

2026-11-29の全10体・40本のループ（`research` 10・`thinking` 10・`idle-768` 10・`idle-512` 10）と `researcher`/`design` の回転・静止画は asset-bar を通過済み。円の外へのはみ出し0、角アルファ0、継ぎ目PSNRは40dBの下限を上回る。Monet（無検閲）も同じ基準で確認済み。

| id | 名前 | 像 | research 512 | thinking 512 | idle 768 | idle 512 | avatar | hero | 状態 |
|---|---|---|---:|---:|---:|---:|---:|---:|---|
| monet-uncensored | Monet（無検閲） | 紫の花 | 427 KB | 240 KB | 360 KB | 213 KB | 189 KB | 883 KB | 採用済み |
| argus | Argus | 孔雀 | 261 KB | 191 KB | 487 KB | 299 KB | 181 KB | 838 KB | 採用済み |
| cfo | Morgan | サフラン色の丸屋根 | 243 KB | 151 KB | 362 KB | 210 KB | 182 KB | 848 KB | 採用済み |
| cio | Sherlock | テラコッタの卵 | 317 KB | 209 KB | 610 KB | 336 KB | 206 KB | 911 KB | 採用済み |
| monet | Monet | 藤色の花 | 329 KB | 326 KB | 635 KB | 377 KB | 182 KB | 829 KB | 採用済み（2026-12-02口除去済み） |
| cos | Merlin | すもも色の帽子と巻き髭 | 288 KB | 202 KB | 362 KB | 222 KB | 160 KB | 684 KB | 採用済み |
| cso | Talos | 錫色の盾 | 217 KB | 175 KB | 609 KB | 280 KB | 195 KB | 892 KB | 採用済み |
| cto | Ada | 青緑のクッション | 362 KB | 297 KB | 519 KB | 303 KB | 209 KB | 1022 KB | 採用済み |
| researcher | Fermi | 濃紺アーカイブ洋書 | 259 KB | 196 KB | 848 KB | 390 KB | 244 KB | 929 KB | 採用済み |
| design | Iris | 梅渋色アンフォラ壺＋木製ピン | 369 KB | 246 KB | 465 KB | 253 KB | 252 KB | 883 KB | 採用済み |
| soap | 薬用石鹸 | 白いフェルト石鹸と泡 | — | — | — | 353 KB | 122 KB | 557 KB | 会話専用の既存素材 |

- `<id>-turn.heic` はKling 2.6の周回動画から作った（背面はAIの推定。MonetとTalosの裏の飾りも生成物）。Monet（無検閲）は2026-11-08採用素材。
- 元の動画と採用画はStudio作品「LAAアプリ｜社員マスコット」（`cf51462f-250f-413b-9f6e-b41540841fec`）にある。

## 薬用石鹸（soap）の採用素材

社員「薬用石鹸」はMuse固定の会話専用。採用Bの体を白へ補正し、泡・黒目・青緑の口を保った。社員の表示色は温かいベージュ（#DCCAAA）で、体の色とは分ける。`soap/` の4素材は同梱・premultiply・回転60コマの検査に合格済み。待機は4秒・96コマ、回転HEICは768²・60コマ・1,006,740 B。全社員を調べる `LAAStaffCallTests` で継続検査する。会話リンクの許可と実アプリでの起動は、制作正本の「アプリへの社員追加チェック」に従う。
