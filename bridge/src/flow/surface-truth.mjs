// Deterministic Surface-Truth Verification Gate (zero LLM).
//
// Enforces that any task targeting a user-visible surface (live HP `/`, visual/3D/image
// asset, iPhone TestFlight build, Mac app build, or Drive video deliverable) CANNOT be
// marked verified or completed using only backend/code/commit/text/HTTP-200 or wrong-subpage
// evidence. Verification always starts from the owner's original verbatim request — never
// from a session's self-reported completion slip.

const clip = (value, max = 240) => {
  const chars = [...String(value ?? '')];
  return chars.length > max ? `${chars.slice(0, max - 1).join('')}…` : chars.join('');
};

// Strips `[Replying to your earlier message]` quoted `> ` blocks so surface extraction
// analyzes the owner's own directive rather than stale quoted assistant text.
// For `[Replying to my earlier message]`, unwraps `> ` and retains the owner's own
// quoted text alongside the new body so self-quoted re-assertions keep their surface target.
export function stripQuotedReplyBlock(text) {
  if (typeof text !== 'string') return '';
  const trimmed = text.trim();
  const match = /^\[Replying to (your|my|an?) earlier message\]/i.exec(trimmed);
  if (!match) return trimmed;
  const target = match[1].toLowerCase();
  const lines = trimmed.split(/\r?\n/);
  if (target === 'my') {
    const ownerLines = [];
    for (let i = 1; i < lines.length; i += 1) {
      const unwrapped = lines[i].replace(/^\s*>\s?/, '').trimEnd();
      if (unwrapped.trim()) ownerLines.push(unwrapped);
    }
    return ownerLines.join('\n').trim() || trimmed;
  }
  const kept = [];
  let skippingHeader = true;
  for (let i = 1; i < lines.length; i += 1) {
    const line = lines[i];
    if (skippingHeader && (line.trim() === '' || /^\s*>/.test(line))) continue;
    skippingHeader = false;
    kept.push(line);
  }
  return kept.join('\n').trim() || trimmed;
}

// --- Surface extraction patterns (from owner's original verbatim request) ---

// `HP` must stand alone as a word, never as a filesystem path segment
// (`/Users/laa/dev/hp/components`, `dev/hp-site/...`): the lookarounds reject
// HP flanked by `/`, `-` or a word char, while bare `HP`, `HP本番`, `HPに…` still match.
// `laa-inc.com` / `www.laa-inc.com` require domain boundaries so non-HP subdomains
// (`console.laa-inc.com`, `sub.www.laa-inc.com`), emails (`user@laa-inc.com`), and
// trailing-extended domains (`laa-inc.com.jp`, `laa-inc.company`) never false-match.
// Reject katakana/ASCII/path compound words ending in トップ or ルート (e.g. デスクトップの月見出し,
// デスクトップ画面, ラップトップ, カウンタートップ, ページトップ, ﾍﾞﾝﾁトップ, desktop-トップ,
// サブルート /), while preserving standalone トップ*, middle-dot lists (HP・トップ画面),
// and explicit HPトップ / HP/トップページ site-root references.
const TOP_PREFIX_GUARD = '(?:(?<![\\p{Script=Katakana}\\u30FC\\uFF66-\\uFF9Fa-zA-Z0-9_/-])|(?<=(?<![\\w/.-])HP/?))';
const ROUTE_PREFIX_GUARD = '(?<![\\p{Script=Katakana}\\u30FC\\uFF66-\\uFF9Fa-zA-Z0-9_/-])';
const HP_SITE_RE = new RegExp([
  '(?<![\\w.@-])(?:www\\.)?laa-inc\\.com(?![\\w-]|\\.[\\w-])',
  '(?<![\\w/.-])HP(?![\\w/-]|\\.\\w)',
  '(?<![\\w/.-])HP本番',
  'ホームページ',
  '自社サイト',
  '公式サイト',
  `${TOP_PREFIX_GUARD}トップページ`,
].join('|'), 'iu');
const HP_ROOT_INTENT_RE = new RegExp([
  `${TOP_PREFIX_GUARD}トップページ`,
  `${TOP_PREFIX_GUARD}トップ(?:画面|に|へ|の|本体)`,
  `${ROUTE_PREFIX_GUARD}ルート\\s*\\/(?![a-zA-Z0-9_-])`,
  'ホームページ',
  '(?<![\\w.@-])(?:www\\.)?laa-inc\\.com\\/(?:\\s|$|[)）」』`、。])',
  '(?<![\\w/-])HP本番',
  '(?<![\\w/-])HP(?:の|に|へ|を)?(?:ポストカード|3D|アート|ダークモード|更新|刷新|追加)',
].join('|'), 'iu');
const EXPLICIT_SUBROUTE_RE = /(?:^|[\s(（「『`])(\/(?:design|about|work|works|projects|blog|news|contact|privacy|terms|pricing|journal|studio|preview|staging|lab)(?:\/[a-z0-9_-]+)*)(?=$|[\s)）」』`、。,.])/giu;
const WEB_VISUAL_RE = /ポストカード|見本画像|実画像|3Dアート|3D(?:表示|表現|セクション|キャンバス)?|WebGL|Awwwards|awwards|ダークモード|ビジュアル|実画面|デザイン刷新|画像を?(?:更新|刷新|差し替え|追加)/iu;
// `iOS` requires word/path/dot boundaries so substrings inside filenames (`ios-use-*.json`),
// hyphenated/slashed tokens (`ios-use`, `/ios`), or English words (`studios`, `scenarios`,
// `axios`, `kiosk`) never false-match, while standalone `iOS`, `iOS版`, `iOS配信`, `iOS優先`,
// `iOS最優先`, `iOSビルド`, `iPhone`, and `TestFlight` remain captured.
// Contract/config/workflow/doc/policy compound mentions are excluded so hq-only contract
// requirements without app delivery do not falsely require a build upload.
const IOS_CONTRACT_NOUN_JP = '(?:配布|配信)?(?:契約(?:不整合|整合|違反|更新)?|設定|ワークフロー|仕様|記述|ドキュメント|文書|台帳|方針|ポリシー|ルール|スキーマ|監査|整合(?:性)?|不整合|チェック|検査)';
const IOS_CONTRACT_NOUN_EN = '(?:distribution\\s+)?(?:contract|config(?:uration)?|workflow|audience|schema|policy|spec(?:ification)?|docs?|documentation|wording|audit|setting)s?';
const IOS_TESTFLIGHT_RE = new RegExp([
  '\\biPhone\\b',
  `(?<![\\w/.-])TestFlight(?![\\w/-]|\\.\\w|\\s*(?:の)?${IOS_CONTRACT_NOUN_JP}|\\s+${IOS_CONTRACT_NOUN_EN}\\b)`,
  `テストフライト(?!\\s*(?:の)?${IOS_CONTRACT_NOUN_JP})`,
  `(?<![\\w/.-])iOS(?:版|配信(?!契約|設定|仕様|方針|ポリシー|ルール|文書|ドキュメント|台帳|ワークフロー)|優先|最優先|ビルド|(?![\\w/-]|\\.\\w|\\s*(?:の)?${IOS_CONTRACT_NOUN_JP}|\\s+${IOS_CONTRACT_NOUN_EN}\\b))`,
  'iPhone(?:版|優先|最優先|実機|配信)',
].join('|'), 'iu');
// Strip only the excluded target, not a separate Mac delivery in the same request.
// Require an exclusion ending so e.g. 「Mac配信は対象外ではない」 still needs proof.
const MAC_DELIVERY_EXCLUSION_RE = /Mac(?:[ \t]*(?:mini|Book|Catalyst))?版?(?:(?:[ \t]*(?:への|へ|に|の))?[ \t]*配信)?(?:[ \t]*[はもを])?[ \t]*(?:不要|対象外|除く)(?=[ \t]*(?:$|[。！？、，,;；\r\n）)」]|だが|です|とする|とし[、て]))/giu;
// Match actual Mac app delivery/build/install/signing/notarization/placement/.app contexts —
// never bare hardware execution-host references like "Mac miniで取得・実測",
// Mac Catalyst unit-test-only tasks, or web `.app` domains (`beautifuldecks.app`, `vercel.app`).
const MAC_APP_RE = new RegExp([
  // Mac edition / Mac Catalyst edition + delivery/build/install/signing/notarization/packaging/sync
  '(?:両)?Mac(?:\\s*mini|\\s*Book|\\s*Catalyst)?版(?:(?:の)?(?:アプリ|LAA(?:\\s+Voice)?|Hortensia|Campanula|Triteleia|Gazania|Astrantia|Console|Alstroemeria|Magnolia))?(?:(?:[・/＋+と\\s]|および){1,4}(?:TestFlight|iPhone|MacBook|Mac\\s*mini|アプリ)){0,4}\\s*(?:への|へも|へ|にも|に|の|を|も|で|が)?\\s*(?:配信|リリース|導入(?:版)?|ビルド|配置|署名|公証|再?パッケージ|インストール|同期)',
  // Mac / 両Mac / Mac mini / MacBook + app delivery/release/install/placement
  '(?:両)?Mac(?:\\s*mini|\\s*Book)?(?:[（(][^）)\\n]{1,32}[）)])?(?:(?:[・/＋+と\\s]|および|\\band\\b){1,6}(?:MacBook|Mac\\s*mini|iPhone|TestFlight)){0,4}(?:[）)]|両端末|側|向け)?\\s*(?:への|へも|へ|にも|に|の|まで|が)?\\s*(?:3端末|両端末|新版|最終|優先|最優先|内部)?(?:配信|リリース|導入(?:版)?|配置|インストール)',
  // Delivery/signing prefix directly before Mac mini / Mac版 / 両Mac (e.g. "必要配信（Mac mini＋TestFlight）", "署名・公証済みMac版")
  '(?:配信|リリース|導入|配置|署名(?:・公証)?済み)\\s*[（(]?\\s*(?:(?:iPhone|TestFlight|MacBook)[・/＋+と\\s]+)?(?:両)?Mac(?:\\s*mini|版)',
  // Mac app build phrases (excludes "MacBookビルド" build-host offloading and "Mac mini既定ビルド")
  '(?:両)?(?:Mac|macOS)(?:(?:版|アプリ|向け(?:の)?(?:製品)?|\\s*Catalyst版?)(?:の|を)?)?\\s*ビルド',
  // Explicit Mac app / macOS app nouns
  '(?:両)?Mac(?:\\s*mini|\\s*Book)?\\s*アプリ|macOS\\s*アプリ|\\b(?:Mac|macOS)\\s+app(?:lication)?s?\\b',
  // English Mac app delivery / install / release / build phrasing
  '(?:deliver(?:ed|y)?|install(?:ed|ation)?|deploy(?:ed|ment)?|release[ds]?|ship(?:ped|ping)?)\\s+(?:(?:(?:the|new|latest|signed|notarized)\\s+){0,2}(?:(?:LAA(?:\\s+Voice)?|Hortensia|Campanula|Triteleia|Gazania|Astrantia|Console|Alstroemeria|Magnolia)\\s+)?(?:app|build|release|bundle)\\s+)?(?:to|on)\\s+(?:TestFlight[,\\s]+(?:and\\s+)?)?Mac(?:\\s*mini|\\s*Book)?\\b',
  '\\bMac(?:\\s*mini)?\\s+(?:build|release|install(?:ation)?|delivery|notariz(?:e|ed|ation))\\b',
  // Signing, notarization, and Mac release/placement tooling
  'Developer\\s*ID',
  '公証',
  '\\bnotariz(?:e|ed|ing|ation)\\b',
  'laa-mac-place',
  'mac-release\\.sh',
  'verify_mac_release',
  // macOS .app bundle references (known LAA app bundles or standalone ".app" token; rejects web domains like beautifuldecks.app / vercel.app and JS like m.APP.name)
  '(?:LAA(?:\\s+Voice)?|Hortensia|Campanula|Triteleia|Gazania|Astrantia|Console|Alstroemeria|Magnolia)\\.app(?![\\w.])',
  '(?<![\\w.-])\\.app(?![\\w.])',
].join('|'), 'iu');
// Match genuine video deliverables (JP/EN video nouns + delivery/Drive/MP4/hortensia://drive
// context), never bare `hortensia://drive` URIs which are also used for non-video Drive
// files, folders, link-rendering fixes, specs, and URI-handling/hygiene tests.
const DRIVE_VIDEO_RE = /(?:PR|ブランド|紹介|解説)動画|ブランド映像|(?:動画|映像)(?:.{0,24}(?:Drive|ドライブ|MP4|納品|書き出し|アップロード|hortensia:\/\/drive))|\b(?:PR|promo(?:tional)?|intro(?:duction)?|brand|launch|explainer)\s+video\b|\bvideo\b.{0,24}(?:Drive|MP4|deliver(?:y|ed)?|export(?:ed)?|upload(?:ed)?|hortensia:\/\/drive)|\bMP4\b/iu;
// Reference-only mentions of an existing video (e.g. "Gazania PR動画で提示した表現含む",
// "YouTubeの動画のUI参考") describe a UI/style reference rather than requesting a rendered video deliverable.
const VIDEO_REFERENCE_ONLY_RE = /(?:(?:PR|ブランド|紹介|解説)動画|YouTube(?:の)?動画)(?:で(?:(?:提示|紹介)し|示し|出し)た|の(?:表現|デザイン|スタイル|見た目|参考|UI|構成)|を参考に)/giu;
// Drive-only prototype-storage requests (e.g. "Driveに各試作(3D、動画、画像、資料etc…)をあとで教えて",
// "HP 3D・iOS 3Dエフェクト試作のDrive格納") ask for prototype artifacts in Drive rather than live
// production HP deployment or TestFlight/Mac app delivery. Unless an explicit live deploy/release
// imperative is also present for that surface, do not demand live HP/iOS/Mac deployment proofs.
const DRIVE_PROTOTYPE_STORAGE_RE = new RegExp([
  'Drive(?:に|へ|の|内|上)?\\s*.{0,16}?(?:各)?(?:試作|プロトタイプ|モック(?:アップ)?)',
  '(?:各)?(?:試作|プロトタイプ|モック(?:アップ)?)(?:品|版|物|案)?\\s*(?:の|を)?\\s*Drive(?:格納|保存|保管|配置|投入|提出|アップロード|上げ|へ|に)',
  '(?:各)?(?:試作|プロトタイプ|モック(?:アップ)?)(?:品|版|物|案)?の?(?:格納|保存|保管)先.{0,8}Drive',
  '\\bDrive[- ]?only\\s+(?:prototype|mock(?:up)?|draft|concept|exploration)s?\\b',
  '\\b(?:store|save|put|upload|deliver|place)\\s+(?:the\\s+)?(?:prototype|mock(?:up)?|draft)s?\\s+(?:to|in|on|into)\\s+Drive\\b',
].join('|'), 'iu');
const LIVE_HP_DEPLOY_RE = new RegExp([
  'HP本番',
  '(?<![\\w.@-])(?:www\\.)?laa-inc\\.com(?![\\w-]|\\.[\\w-])',
  '本番(?:HP|サイト|トップ|環境)?(?:へ|に|の|を)\\s*.{0,10}?(?:反映|公開|デプロイ|差し替え|刷新|更新|リリース)',
  `(?:(?<![\\w/.-])HP(?![\\w/-]|\\.\\w)|${TOP_PREFIX_GUARD}トップページ|ホームページ|自社サイト|公式サイト)(?:の|へ|に|を)\\s*.{0,16}?(?:本番)?(?:公開|デプロイ|反映|差し替え|刷新|更新)(?:して|する|を行う|まで完了|まで検証|まで完結)`,
  '\\b(?:deploy|publish|ship|update|refresh|replace)\\s+(?:(?:the|live|production)\\s+)?(?:hp|homepage|top\\s*page|landing\\s*page|site|website|laa-inc\\.com)\\b',
  '\\b(?:deploy|publish)\\s+(?:to|on)\\s+(?:production|live)\\b',
].join('|'), 'iu');
const LIVE_IOS_DEPLOY_RE = new RegExp([
  '(?<![\\w/.-])TestFlight(?![\\w/-]|\\.\\w)(?:へ|に|の|を)?\\s*(?:配信|アップロード|リリース|提出|上げ)(?:して|する|を行う|まで)?',
  '\\blaa-xcc\\s+start\\b',
  '(?<![\\w/.-])(?:iOS|iPhone)(?:版|アプリ|実機)?(?:へ|に|の|を)?\\s*(?:配信|リリース|TestFlight)(?:して|する|を行う|まで)?',
  '\\b(?:deliver|release|ship|upload|push)\\s+(?:(?:the|new|latest)\\s+)?(?:app|build|ios|iphone|hortensia|campanula|triteleia|gazania|astrantia)\\s+(?:to\\s+)?(?:testflight|ios|iphone|asc)\\b',
  '\\b(?:deliver|release|ship|upload|push)\\s+(?:to|on)\\s+testflight\\b',
].join('|'), 'iu');
const LIVE_MAC_DEPLOY_RE = new RegExp([
  '(?:両)?Mac(?:版|\\s*mini|\\s*Catalyst)?(?:アプリ)?(?:へ|に|の|を)?\\s*(?:配信|リリース|導入|配置|署名|公証)(?:して|する|を行う|まで)?',
  'mac-release\\.sh',
  'laa-mac-place',
  'verify_mac_release',
  '\\b(?:deliver|release|ship|install|deploy|notarize)\\s+(?:(?:the|new|latest)\\s+)?(?:mac|macos|app|build)\\b',
].join('|'), 'iu');
// Match the record being inspected, not the whole sentence: a second TestFlight
// mention in the same request may still be an upload target. Keep a single target
// too when the number check is a step in delivery (e.g. 番号を照合後に配信して).
const TESTFLIGHT_RECORD = String.raw`(?<![\w/.-])(?:(?:iPhone|iOS)[ \t]*(?:の)?(?:最新)?)?(?:TestFlight|テストフライト)[ \t]*(?:の)?(?:(?:最新|現在|配信済み|公開済み|登録済み)(?:の)?)?(?:(?:バージョン[・/]?|ビルド|配信(?:済み)?|リリース)?(?:番号|履歴|状況|状態|一覧|バージョン)|(?:(?:build|version|release|delivery) +)?(?:numbers?|history|status|versions?)\b)`;
// An existing build number can exceed the cloud counter. A pre-resumption
// counter increase is not a request to resume delivery. Match only the reference.
const NEXT_BUILD_NUMBER = String.raw`(?:Next[ \t]+Build[ \t]+Number|次の?ビルド番号)`;
const TESTFLIGHT_PRE_RESUME = String.raw`\bTestFlight[ \t]*(?:配信[ \t]*)?再開(?:前に|前の|までに)(?=[^。！？\n、,;；]{0,40}${NEXT_BUILD_NUMBER}[^。！？\n、,;；]{0,32}(?:引き?上げ|照合|確認))`;
const TESTFLIGHT_RECORD_CHECK = [
  String.raw`${TESTFLIGHT_RECORD}(?=[ \t]*\d+[ \t]*が[^。！？\n、,;；]{0,32}${NEXT_BUILD_NUMBER}[ \t]*(?:[（(]\d+[）)][ \t]*)?を上回)`,
  String.raw`${TESTFLIGHT_RECORD}(?=[^\n。！？、,;；.]{0,64}(?:確認|照合|検証|チェック|参照|閲覧|\b(?:check|verification|comparison|audit|lookup)\b))`,
  String.raw`\b(?:check|verify|compare|inspect|review|read[- ]only(?: +(?:check|lookup|verification|audit|comparison))?)(?: +of)? +(?:the +)?(?:(?:latest|current) +)?${TESTFLIGHT_RECORD}`,
].join('|');
// A following imperative may inherit the target without repeating TestFlight.
// Stop at a different named destination, and don't treat 配信がない as an action.
const FOLLOWING_BUILD_DELIVERY = [
  String.raw`(?:(?!Mac|Drive|HP|Web)[^！？]){0,96}(?:配信|アップロード|リリース|提出)(?:を(?:開始|実施|完了))?(?:して(?!い?ない|は(?:いけない|ならない))|する(?!な|ことは禁止)|し[、。]|を行う|まで)`,
  String.raw`[\s,;.]+(?:(?:and|then)\s+)*(?:ship|deliver|upload|release|push)\s+(?:(?:the|a|new|latest)\s+){0,3}(?:build|app)\b`,
].join('|');
// Compound non-delivery exclusion list items (e.g. `TestFlight配信・実機依頼は対象外`)
// stay within a single noun list and refuse clause punctuation, subject/object particles,
// and delivery verbs so a following affirmative request is never swallowed.
const IOS_EXCLUSION_ITEM_GUARD = '(?!して|する|し[、。]|を行[いう]|行[いう]|上げ[てるた]|配信し|アップロードし|リリースし|提出し|(?:へ|に)(?:配信|アップロード|リリース|提出|上げ)|(?:が)?必須|ただし|だが|しかし|であり|ではなく|じゃなく)';
const IOS_EXCLUSION_SEP = '(?:[ \\t]*(?:[・/／＋+]|、\\s*(?:および|及び)|および|及び|[とや]|、)[ \\t]*)';
const IOS_EXCLUSION_ITEM = `(?:${IOS_EXCLUSION_ITEM_GUARD}[^・/／＋+、。！？\\n;；はをが（）()「」『』]){1,20}(?:[（(](?:${IOS_EXCLUSION_ITEM_GUARD}[^）)\\n。！？]){1,32}[）)])?`;
// Pre-gate-scoped `iOSビルド` / `iOS build` checks (e.g. `preゲート`, `pre限定`, `pre全項目`,
// `laa-app-gate pre`, or `CODE_SIGNING_ALLOWED=NO`) do not request TestFlight delivery;
// phrases with `後`/`以降`/`なし`/`無し`/`抜き` or delivery verbs are preserved.
const IOS_PRE_GATE_MARKER = '(?:(?<![\\w/.-])pre(?:[- ]?gate|ゲート|限定|全項目|のみ|範囲|項目)(?![ \\t]*(?:後|以降|なし|無し|抜き))|laa-app-gate\\s+pre(?:\\s+[\\w.-]+)?(?![ \\t]*(?:後|以降|なし|無し|抜き))|CODE_SIGNING_ALLOWED\\s*=\\s*NO)';
const IOS_BUILD_TOKEN = '(?:(?<![\\w/.-])iOS[ \\t]*(?:(?:generic|Release|debug|unsigned|の)[ \\t]*)*ビルド(?:確認|チェック|検査|検証)?|(?<![\\w/.-])iOS[ \\t]+(?:(?:generic|release|debug|unsigned)[ \\t]+)*build(?:[ \\t]+check)?\\b)';
const IOS_PRE_GATE_PAREN_GUARD = '(?!後|以降|させ|通過[し後]|完了[し後]|配信|リリース|アップロード|提出|post[- ]?gate|TestFlight|テストフライト|iPhone)';
const IOS_PAREN_DELIVERY_GUARD = '(?!配信(?:して|する|を行)|リリース(?:して|する|を行)|アップロード(?:して|する|を行)|提出(?:して|する|を行)|(?:へ|に)(?:配信|アップロード|リリース|提出|上げ)|post[- ]?gate)';
const IOS_PRE_GATE_BUILD_CHECK = [
  `${IOS_PRE_GATE_MARKER}[ \\t]*(?:[（(](?:${IOS_PRE_GATE_PAREN_GUARD}[^）)\\n。！？]){0,48}[）)][ \\t]*(?:の|で|における|[・/／:：])?[ \\t]*|[（(](?:${IOS_PRE_GATE_PAREN_GUARD}[^）)\\n。！？]){0,48}|(?:(?:限定|のみ|だけ|範囲|内|専用|対象|[- ]?only)(?:の|で|[:：])?[ \\t]*|(?:の|で|における|[・/／:：])[ \\t]*|[ \\t]+)(?:${IOS_PRE_GATE_PAREN_GUARD}[^。！？\\n;；、]){0,32})?[「『]?${IOS_BUILD_TOKEN}[」』]?`,
  `[「『]?${IOS_BUILD_TOKEN}[」』]?(?:(?:確認|チェック|検査|検証|のみ|だけ|対象|の|は|を){0,3}[ \\t]*[（(](?:${IOS_PAREN_DELIVERY_GUARD}[^）)\\n。！？]){0,48}?${IOS_PRE_GATE_MARKER}(?:${IOS_PAREN_DELIVERY_GUARD}[^）)\\n。！？]){0,48}[）)]|[ \\t]*(?:の|は|が|を|を含む|における|[:：]|\\s+(?:in|for|via|under|during|within)\\s+(?:the\\s+)?)[ \\t]*${IOS_PRE_GATE_MARKER})`,
].join('|');
// Non-delivery references to TestFlight/iOS in record checks, harness contracts, workflow
// config, CLI flags, pre-gate-only iOS build checks, or deferred/negated clauses. Stripped
// before IOS_TESTFLIGHT_RE so non-delivery requirements do not falsely trigger `ios_testflight`,
// while active delivery requests (e.g. `TestFlightへ配信して`, `laa-xcc start <app> --kind testflight`)
// remain strictly enforced.
const IPHONE_USE_TOOL_RE = /(?<![a-z0-9])iPhone(?:[ \t\u3000]+|[-_])?(?:use|ユース)(?![a-z0-9])/giu;
const LAA_PHONE_CLI_RE = /(?<![\w.-])laa-phone(?![\w.-])/iu;
const IOS_EXPLICIT_DELIVERY_OR_APP_RE = /(?<![\w/.-])(?:TestFlight|iOS)(?![\w/-]|\.\w)|テストフライト|iPhone(?:版|優先|最優先|実機|配信)|ビルド|配信|リリース|アップロード|提出|導入|インストール|アプリ|xcode|xcresult|archive|\b(?:build|deliver|release|ship|upload|push|install|archive|app)\b/iu;

function stripIphoneCliMentions(text) {
  const raw = String(text ?? '');
  if (!/iPhone|laa-phone/iu.test(raw)) return raw;
  return raw
    .split(/(?<=[。！？\n;；])/)
    .map((seg) => {
      let out = seg.replace(IPHONE_USE_TOOL_RE, ' ');
      if (LAA_PHONE_CLI_RE.test(out) && !IOS_EXPLICIT_DELIVERY_OR_APP_RE.test(out)) {
        out = out.replace(/(?<![\w.-])iPhone(?![\w.-])/giu, ' ');
      }
      return out;
    })
    .join('');
}

const CONTINUOUS_LOOP_IPHONE_TITLE_RE = /継続改善[｜|]\s*iPhone版の調査と改善/gu;
const CONTINUOUS_LOOP_META_SUBJECT_RE = /Session|セッション|定期実行|定期(?:ループ|改善)|継続改善の定期実行/iu;
const CONTINUOUS_LOOP_META_TOPIC_RE = /毎日|週\s*\d+|頻度|減らし|軽量化|モデル|Opus|Opas|Neon|DS1214|Ultra|利用枠|エスカレーション|なぜ|なんなん/iu;
const CONTINUOUS_LOOP_IOS_DELIVERY_RE = /(?<![\w/.-])(?:TestFlight|iOS)(?![\w/-]|\.\w)|テストフライト|iPhone(?:優先|最優先|実機|配信|アプリ)|ビルド|配信|リリース|アップロード|提出|導入|インストール|xcode|xcresult|archive|\b(?:build|deliver|release|ship|upload|push|install|archive)\b/iu;

function stripContinuousLoopSessionTitleMentions(text) {
  const raw = String(text ?? '');
  if (!CONTINUOUS_LOOP_IPHONE_TITLE_RE.test(raw)) return raw;
  CONTINUOUS_LOOP_IPHONE_TITLE_RE.lastIndex = 0;
  if (CONTINUOUS_LOOP_IOS_DELIVERY_RE.test(raw)) return raw;
  if (!CONTINUOUS_LOOP_META_SUBJECT_RE.test(raw) || !CONTINUOUS_LOOP_META_TOPIC_RE.test(raw)) return raw;
  return raw.replace(CONTINUOUS_LOOP_IPHONE_TITLE_RE, ' ');
}

// Only consume a simulator's OS and model, never free text in parentheses
// (which can contain a real delivery request) or an adjacent device target.
const SIMULATOR_MODEL = String.raw`(?:iPhone|iPad)(?:[ \t]+(?:SE|mini|Air|Pro|Max|Plus|\d{1,2})){0,4}`;
const IOS_SIMULATOR_TARGET = String.raw`\b(?:iOS(?:[ \t]+\d{1,2}(?:\.\d{1,2}){0,2})?|${SIMULATOR_MODEL})[ \t]*(?:Simulator\b|シミュレーター?)(?:[ \t]*[（(][ \t]*${SIMULATOR_MODEL}[ \t]*[）)]|・iPhone(?=言及))?`;
const IOS_TESTFLIGHT_NON_DELIVERY_RE = new RegExp([
  `(?:${IOS_SIMULATOR_TARGET}|${TESTFLIGHT_PRE_RESUME}|${TESTFLIGHT_RECORD_CHECK})(?!${FOLLOWING_BUILD_DELIVERY})`,
  '\\blaa-xcc\\s+(?:workflow\\s+(?:apply|show)(?:\\s+[\\w.-]+){0,2}\\s+)?--kind(?:=|\\s+)testflight\\b',
  '(?:次回(?:の)?|次の|今後(?:の)?)(?:実リリース時?|リリース時?|ビルド時?)?\\s*(?:laa-xcc(?:\\s+[\\w.-]+){0,3}\\s+--kind(?:=|\\s+)testflight|(?:TestFlight|テストフライト)(?:配信|リリース|ビルド)?(?:の)?(?:前|時|向け|で|に))',
  '\\b(?:before|prior\\s+to)\\s+(?:the\\s+)?next\\s+(?:`?laa-xcc(?:\\s+[\\w.-]+){0,3}\\s+--kind(?:=|\\s+)testflight`?|TestFlight(?:\\s+(?:release|build|delivery|upload))?)\\b',
  `(?:(?<![\\w/.-])(?:iOS|iPhone)(?:版|実機(?:依頼|確認)?)?(?:[ \\t]*[・/／＋+][ \\t]*|[ \\t]+))?(?<![\\w/.-])(?:TestFlight|テストフライト)(?:(?:向け|用)?(?:の)?(?:重複)?(?:バイナリ|ビルド|配信|アップロード)|(?:へ|に)(?:の)?(?:配信|アップロード|リリース|提出|上げ))?(?:${IOS_EXCLUSION_SEP}${IOS_EXCLUSION_ITEM}){0,4}(?:[ \\t]*[（(](?:${IOS_EXCLUSION_ITEM_GUARD}[^）)\\n。！？]){1,32}[）)])?(?:は|も|を|への?|には)?[ \\t]*(?:上げず|上げない|アップロードせず|アップロードしない|配信せず|配信しない|不要|対象外|除く|行わない|行わず|しない|実施しない|実施せず|禁止|なし|無し)`,
  '\\b(?:do\\s+not|don\'t|never|without|no)\\s+(?:(?:upload|deliver|ship|release|push)(?:ing)?\\s+)?(?:(?:new|duplicate|extra)\\s+)?(?:(?:binar(?:y|ies)|builds?|releases?)\\s+to\\s+)?(?:TestFlight|iOS)(?:\\s+(?:binar(?:y|ies)|builds?|releases?|deliver(?:y|ies)|uploads?))?\\b',
  `(?:(?<![\\w/.-])TestFlight|テストフライト|(?<![\\w/.-])iOS|\\biPhone\\b)\\s*(?:の)?${IOS_CONTRACT_NOUN_JP}`,
  `(?:(?<![\\w/.-])TestFlight|(?<![\\w/.-])iOS|\\biPhone\\b)\\s+${IOS_CONTRACT_NOUN_EN}\\b`,
  '(?<![\\w/.-])iOS\\s*シミュレーター(?:は|を)?(?:不使用|不要|置かない|禁止|廃止)',
  '(?<![\\w/.-])(?:iOS|iPhone|TestFlight|テストフライト)(?:版|アプリ|実機)?(?:配信|ビルド|リリース)?(?:と|を)?(?:誤認|誤判定|誤検知|誤検出)(?:しない|せず)',
  `(?:${IOS_PRE_GATE_BUILD_CHECK})`,
].join('|'), 'giu');

// Delivery-judgment / release-logic code-fix nouns (`TestFlight配信判定を修正`,
// `TestFlight配信の成否判定`, `iOS配信ロジック`, `TestFlight release logic`) describe the
// logic/script under repair, not an upload request. Guarded by FOLLOWING_BUILD_DELIVERY
// (matching TESTFLIGHT_RECORD_CHECK) so mixed phrases like `TestFlight配信判定を修正し、
// ビルドして配信して` stay enforced, while explicit positive real-delivery imperatives
// (`実配信も行う`, `実際の配信を行う`) also keep multi-sentence mixed requests enforced.
const IOS_DELIVERY_LOGIC_META_CORE = [
  '(?:(?<![\\w/.-])(?:iPhone|iOS)(?:版|アプリ)?[ \\t]*(?:の)?)?(?<![\\w/.-])(?:TestFlight|テストフライト|iOS|iPhone)(?:版|アプリ)?(?:の)?(?:配信|リリース|アップロード|提出|ビルド)(?:の)?(?:成否)?(?:判定|ロジック|スクリプト|コード|関数|メソッド|分岐|処理|実装|ゲート)(?:の)?',
  '(?<![\\w/.-])(?:TestFlight|iOS|iPhone)\\s+(?:delivery|release|publish|upload|build)\\s+(?:judgment|judgement|logic|script|code|gate|classifier|check(?:er)?)\\b',
].join('|');
const IOS_DELIVERY_LOGIC_META_RE = new RegExp(`(?:${IOS_DELIVERY_LOGIC_META_CORE})(?!${FOLLOWING_BUILD_DELIVERY})`, 'giu');
// Positive real-delivery imperative (`実配信も行う`, `実際の配信を行う`) that keeps mixed
// logic-fix + delivery requests enforced, while `実配信は行わない` / `旧ビルド再配信は行わない`
// stay non-delivery.
const IOS_REAL_DELIVERY_POSITIVE_RE = /(?<!Mac(?:版|アプリ)?(?:の|を|は|も)?)(?:実配信|実際(?:の|に)?配信|再配信)(?:も|を|は|で)?[ \t]*(?:行う|行い|行って|する|して|し[、。]|実施)(?![^。！？\n]{0,8}(?:行わない|行わず|しない|せず|禁止|不要|対象外|なし|無し|行うな|するな))/iu;

function analyzeIosDeliveryText(combined) {
  const raw = stripContinuousLoopSessionTitleMentions(stripIphoneCliMentions(combined));
  const stripped = raw.replace(IOS_TESTFLIGHT_NON_DELIVERY_RE, ' ').replace(IOS_DELIVERY_LOGIC_META_RE, ' ');
  const realDeliveryPositive = IOS_REAL_DELIVERY_POSITIVE_RE.test(stripped);
  const mentioned = IOS_TESTFLIGHT_RE.test(stripped) || (realDeliveryPositive && IOS_TESTFLIGHT_RE.test(raw));
  return { raw, stripped, mentioned, realDeliveryPositive };
}

// --- Evidence validation patterns ---

const SUBPAGE_EVIDENCE_RE = /(?:^|[\s(（「『`/:])(\/(?:design|about|work|works|projects|blog|news|contact|studio|preview|staging|lab)(?:\/[a-z0-9_-]+)*)(?=$|[\s)）」』`、。,.])/giu;
const ROOT_ROUTE_PROOF_RE = new RegExp([
  'https?:\\/\\/(?:www\\.)?laa-inc\\.com\\/(?:\\s|$|[)）」』`、。,])',
  'route\\s*[:=]\\s*[\'"`]?\\/[\'"`]?(?:\\s|$|[,;])',
  `${TOP_PREFIX_GUARD}トップページ(?:本番|実画面|表示|上|に|で|を|確認)`,
  '本番トップ',
  `${ROUTE_PREFIX_GUARD}ルート\\s*\\/(?![a-zA-Z0-9_-])`,
  'root\\s*route\\s*\\/',
  'homepage\\s*\\/',
  'landing\\s*page\\s*\\/',
].join('|'), 'iu');

// Evidence that indicates actual rendered/live-surface inspection rather than backend/code-only checks.
const LIVE_RENDERED_VISUAL_PROOF_RE = /実画面|目視|スクリーンショット|screenshot|playwright|dom|canvas|webgl|img\s+src|image\s*(?:src|url|hash|sha|asset|render)|rendered|表示(?:を)?確認|描画(?:を)?確認|ピクセル|pixel|実画像|見本画像(?:を|の)?(?:差し替え|刷新|置換|更新)(?:確認|済み|反映)|新見本|viewport|390x|1440x|desktop.*mobile|pc.*iphone|封蝋を開け/iu;

// Signals that the evidence is strictly backend / engine / text / git / HTTP-status only.
const BACKEND_OR_CODE_ONLY_RE = /生成エンジン|バックエンド|backend|api(?:のみ|\s+only)?|文言(?:のみ|だけ)?|テキスト(?:のみ|だけ)?|curl\b.*200|http\s*200|status\s*200|git\s*(?:sha|commit|log|push)|master\s*sha|コード(?:マージ|変更)(?:のみ|済み)|unit\s*test|単体テスト/iu;

const IOS_TESTFLIGHT_PROOF_RE = /TestFlight|テストフライト|App\s*Store\s*Connect|\bASC\b|IN_BETA_TESTING|betaTesters|laa-app-gate\s+post|testflight\.sh|ios-testflight\.sh|iPhone(?:実機|導入|配信|ビルド|版).{0,24}(?:確認|済み|VALID|配信|完了|\d{6,})|build\s*(?:#|no\.?|番号)?\s*\d{6,}/iu;
const MAC_ONLY_EVIDENCE_RE = /\bMac(?:\s*mini|版)?\b.{0,24}(?:のみ|だけ|先行|確認|ビルド|導入)/iu;

const MAC_APP_PROOF_RE = /Mac\s*mini.{0,30}(?:導入|配置|確認|一致|署名|公証|cdhash|BUILD-INFO)|laa-mac-place|verify_mac_release|laa-app-gate\s+post|Developer\s*ID|mac-release\.sh|公証(?:済み|確認)/iu;

const DRIVE_VIDEO_PROOF_RE = /hortensia:\/\/drive\?account=(?:workspace|ultra)&id=[A-Za-z0-9_-]+|drive\.google\.com\/file\/d\/[A-Za-z0-9_-]+|(?:MP4|mp4|実動画|音声).{0,32}(?:直接視聴|再生確認|検収|Drive|アップロード|納品|SHA-256)/iu;

const NEGATIVE_SAMPLE_STILL_OLD_RE = /旧見本|9月13日|未反映|反映されていない|表示されていない|見えない|ないやん/iu;

function normalizeSubroute(raw) {
  const clean = String(raw ?? '').trim().toLowerCase().replace(/\/+$/, '');
  return clean || '/';
}

function uniqueStrings(list) {
  const out = [];
  const seen = new Set();
  for (const item of list ?? []) {
    const clean = typeof item === 'string' ? item.trim() : '';
    if (clean && !seen.has(clean)) {
      seen.add(clean);
      out.push(clean);
    }
  }
  return out;
}

// Strip filesystem / tool-call-dump path tokens so a leaked local path quoted
// into an owner/followup text (e.g. `/Users/laa/dev/hp/components`, a JSON dump
// `{"path":"/tmp/hp/x.mjs"}`, `dev/hp/Hero.tsx`) can never trigger HP, root-route,
// or explicit-subroute requirements. Real web mentions (bare `HP`, `laa-inc.com`,
// `https://…`, `/design`) are preserved. URLs are never stripped.
const FS_ROOT_SEGMENTS = new Set(['users', 'home', 'tmp', 'private', 'var', 'opt', 'etc', 'usr', 'system', 'volumes', 'applications', 'library']);
const KNOWN_FILE_EXT_RE = /\.(?:mjs|cjs|js|ts|tsx|jsx|swift|json|jsonl|md|png|jpe?g|svg|mp4|html|css|vue|py|ya?ml|toml)$/i;
const SLASHLESS_FILENAME_RE = /^[a-z0-9][a-z0-9._-]*\.(?:mjs|cjs|js|ts|tsx|jsx|swift|json|jsonl|md|png|jpe?g|svg|html|css|vue|py|ya?ml|toml|txt|csv|plist)$/i;
function isFilesystemPathToken(token) {
  if (/^https?:\/\//i.test(token)) return false;
  const core = token.replace(/^[([{,:;=「『（【]+/, '').replace(/[)}\].,;:!?」』）】、。]+$/, '');
  if (!core) return false;
  if (/^(?:file:|~\/|\.\.?\/|\w:)/i.test(core)) return true;
  const segments = core.split(/[\\/]+/).filter(Boolean);
  if (segments.length < 2) {
    // Strip slashless standalone known-extension filenames (e.g. `ios-use-20261212-antigravity.json`,
    // `Hero.tsx`), while keeping Mac release verification script names and `.mp4` video deliverables.
    if (/^verify_mac_release\.py$/i.test(core)) return false;
    return SLASHLESS_FILENAME_RE.test(core);
  }
  // Preserve explicit top-level LAA macOS `.app` bundle targets (e.g. `/Applications/LAA.app`)
  // so MAC_APP_RE can still detect them, while stripping deeper subpaths or non-LAA paths like `/Applications/Xcode.app/...`.
  if (/(?:^|[^a-z0-9_-])\/Applications\/(?:LAA|Hortensia|Campanula|Triteleia|Gazania|Astrantia|Console|Alstroemeria|Magnolia)\.app(?![\w./-])/i.test(core)) {
    return false;
  }
  const lower = segments.map((s) => s.toLowerCase());
  if (lower.some((s) => FS_ROOT_SEGMENTS.has(s))) return true;
  // A standalone `hp` (or `hp-*`/`hp_*`) path segment inside an ASCII path —
  // never strip Japanese prose slashes like `HP/トップページ` or domains like `laa-inc.com/hp-top`.
  const allAsciiPathSegments = segments.every((s) => /^[a-z0-9._-]+$/i.test(s));
  if (allAsciiPathSegments && !/\.com$/i.test(segments[0] ?? '') && lower.some((s) => /^hp(?:$|[-_])/.test(s))) return true;
  if (allAsciiPathSegments && KNOWN_FILE_EXT_RE.test(core)) return true;
  return false;
}
function stripFilesystemPaths(text) {
  return String(text ?? '').replace(/[^\s"'`<>()（）「」『』【】\[\]、。]+/g, (token) => (isFilesystemPathToken(token) ? ' ' : token));
}

// Strip self-referential sentences that specify Surface-Truth or project_delivery
// native-gate matcher regexes / regression-test assertions (e.g. "MAC_APP_RE を .app・Mac版
// アプリ配信...に厳格化し...", "project_delivery module's review_gap() が ... NATIVE 正規表現で
// 誤反応し...", "surface-truth の回帰テストを追加...") so fixing surface-truth.mjs or
// the project_delivery module itself does not self-deadlock on the example keywords it describes.
// Any sentence containing a direct surface delivery/deploy imperative (e.g. "配信して",
// "deliver ... to Mac mini") is always preserved so mixed requests keep full Surface-Truth
// enforcement.
const SURFACE_TRUTH_META_ID_RE = /\b(?:surface-truth(?:\.mjs)?|surface_truth_[a-z_]+|(?:HP_SITE|HP_ROOT_INTENT|EXPLICIT_SUBROUTE|WEB_VISUAL|IOS_TESTFLIGHT|MAC_APP|DRIVE_VIDEO|VIDEO_REFERENCE_ONLY)_RE|extractRequestedSurfaces|extractRequiredSurfaces|evaluateSurfaceTruth|project_delivery(?:\.py)?|test_project_delivery(?:\.py)?|review_gap|_requires_native_delivery|native_delivery_evidence_missing)\b/i;
const SURFACE_TRUTH_META_VERB_RE = /誤認|誤判定|誤検知|誤付与|誤ブロック|誤反応|誤爆|誤検出|厳格化|捕捉|一致|要求しない|要求する|を要求|判定対象外|分類|証明(?:不要|必須)|正規表現|None\s*を返す|を検出|検出維持|回帰(?:テスト|試験)|単体(?:テスト|試験)|既存テスト|テストケース|false[- ]?positive|regression\s+test|unit\s+test|\bunittest\b|matcher|regex|\bmatch(?:es|ing)?\b|\btighten(?:ed|ing)?\b|\breturns?\s+None\b|\bdetect(?:s|ing|ion)?\b/iu;
const SURFACE_TRUTH_EXAMPLE_PAREN_RE = /(?:例|配信要求|要求例|表現|文言|ケース|テストケース|正規表現)\s*[（(][^）)\n]{1,120}(?:等|など)?[）)]|[「『][^」』\n]{1,80}[」』]/gu;
const SURFACE_TRUTH_FOLLOWUP_TEST_SPEC_RE = /(?:捕捉(?:維持)?|検出維持|証明(?:必須|不要)(?:を維持)?|誤認|誤検知|誤判定|誤付与|誤ブロック|誤反応|誤爆|誤検出).{0,24}(?:回帰(?:テスト|試験)|単体(?:テスト|試験)|テスト|試験|確認|維持|する|しない)|(?:回帰(?:テスト|試験)|単体(?:テスト|試験)|テストケース)を(?:追加|実装|作成|実施|実行|行う|する)/iu;
// Package-label and flow-governance references (e.g. "wp8（a12 iOS TestFlight・Mac配信）を開始可能にする")
// describe sibling package scope/startability rather than requesting this session to deliver that surface.
// Direct delivery imperatives in the same sentence are always preserved.
const PACKAGE_REFERENCE_LABEL_RE = /\bwp\d+\s*[（(][^）)\n]{0,160}[）)]/giu;
const PACKAGE_GOVERNANCE_VERB_RE = /開始可能|着手可能|着手できる|開始できる|前進|承認|\b(?:ready|startable|unblock)\b/iu;
const PACKAGE_SURFACE_GOVERNANCE_CLAUSE_RE = /\bwp\d+[^\n。]{0,120}?(?:iOS|iPhone|TestFlight|テストフライト|Mac配信|Mac版|Mac\s*mini)[^\n。]{0,60}?(?:開始可能|着手可能|着手できる|開始できる|前進|承認|\b(?:ready|startable|unblock)\b)/giu;
const DIRECT_SURFACE_DELIVERY_IMPERATIVE_RE = /(?:配信|リリース|導入|配置|アップロード|納品|公開|デプロイ|差し替え|刷新)(?:して|する|を行う|まで完了|まで検証|まで完結)|\b(?:deliver|release|deploy|ship|publish|upload)\s+(?:(?:the|new|latest)\s+)?(?:app|build|hortensia|campanula|triteleia|gazania|astrantia|console|hp|video|mp4)\b|\b(?:deliver|release|deploy|ship|publish|upload)\s+(?:to|on)\s+(?:testflight|mac|production|drive)\b/iu;

// Package-scoped responsibility patterns: a multi-package flow/requirement can request
// several surfaces (e.g. host voice runtime plus iPhone TestFlight and Mac release) that
// different packages deliver. A package is held only for surfaces its own scope names as
// its delivery responsibility, not for sibling surfaces mentioned in the parent requirement.
const PACKAGE_IOS_DELIVERY_RE = new RegExp([
  '(?:TestFlight|テストフライト|iPhone|iOS|ASC|App\\s*Store\\s*Connect)[^\\n]{0,80}?(?:配信|リリース|アップロード|提出|ビルド|上げ|\\b(?:deliver|release|ship|upload|push|submit)\\b)',
  '(?:配信|リリース|アップロード|提出|\\b(?:deliver|release|ship|upload|push|submit)\\b)[^\\n]{0,80}?(?:TestFlight|テストフライト|iPhone|iOS|ASC|App\\s*Store\\s*Connect)',
].join('|'), 'iu');
const PACKAGE_MAC_DELIVERY_RE = new RegExp([
  '(?:Mac(?:版|\\s*mini|\\s*Book|\\s*Catalyst)?|macOS|Developer\\s*ID|公証|notariz\\w*|laa-mac-place|mac-release\\.sh|verify_mac_release)[^\\n]{0,80}?(?:配信|リリース|導入|配置|署名|公証|ビルド|notariz\\w*|\\b(?:deliver|release|ship|install|deploy|upload|build)\\b)',
  '(?:配信|リリース|導入|配置|署名|公証|ビルド|\\b(?:deliver|release|ship|install|deploy|upload|build)\\b)[^\\n]{0,80}?(?:Mac(?:版|\\s*mini|\\s*Book|\\s*Catalyst)?|macOS|Developer\\s*ID|公証|notariz\\w*|laa-mac-place|mac-release\\.sh|verify_mac_release)',
].join('|'), 'iu');
const PACKAGE_WEB_DELIVERY_RE = new RegExp([
  `(?:(?<![\\w/.-])HP(?!\\w)|HP本番|ホームページ|${TOP_PREFIX_GUARD}トップページ|自社サイト|公式サイト|laa-inc\\.com|homepage|landing\\s*page|website)[^\\n]{0,80}?(?:更新|刷新|差し替え|公開|反映|デプロイ|リリース|\\b(?:deploy|publish|update|refresh|ship|release|replace)\\b)`,
  `(?:更新|刷新|差し替え|公開|反映|デプロイ|リリース|\\b(?:deploy|publish|update|refresh|ship|release|replace)\\b)[^\\n]{0,80}?(?:(?<![\\w/.-])HP(?!\\w)|HP本番|ホームページ|${TOP_PREFIX_GUARD}トップページ|自社サイト|公式サイト|laa-inc\\.com|homepage|landing\\s*page|website)`,
].join('|'), 'iu');

function packageScopeTexts(pkg) {
  if (!pkg || typeof pkg !== 'object' || Array.isArray(pkg)) return null;
  const hasScopeMetadata = ['purpose', 'completion', 'scope', 'verification', 'prompt']
    .some((key) => typeof pkg[key] === 'string' && pkg[key].trim())
    || (Array.isArray(pkg.owns) && pkg.owns.some((item) => typeof item === 'string' && item.trim()));
  if (!hasScopeMetadata) return null;
  const texts = [];
  for (const value of [pkg.title, pkg.purpose, pkg.completion, pkg.scope, pkg.verification, pkg.prompt]) {
    if (typeof value === 'string' && value.trim()) texts.push(value);
  }
  if (Array.isArray(pkg.owns)) texts.push(pkg.owns.filter((item) => typeof item === 'string').join(' '));
  return texts;
}

function combinedScopeText(texts) {
  return stripFilesystemPaths(stripPackageReferenceSurfaceMentions(stripSurfaceTruthMetaSpecSentences(uniqueStrings(texts.map(stripQuotedReplyBlock)).join('\n'))));
}

function packageOwnsSurface(surface, combined) {
  if (!combined) return false;
  if (surface.surface === 'ios_testflight') {
    const ios = analyzeIosDeliveryText(combined);
    return ios.mentioned && (PACKAGE_IOS_DELIVERY_RE.test(ios.stripped) || ios.realDeliveryPositive);
  }
  if (surface.surface === 'mac_app') {
    return MAC_APP_RE.test(combined) && PACKAGE_MAC_DELIVERY_RE.test(combined);
  }
  if (surface.surface === 'web_top_route') {
    return PACKAGE_WEB_DELIVERY_RE.test(combined) && (HP_ROOT_INTENT_RE.test(combined) || HP_SITE_RE.test(combined));
  }
  if (surface.surface === 'web_explicit_route') {
    return combined.toLowerCase().includes(String(surface.expectedRoute).toLowerCase()) && PACKAGE_WEB_DELIVERY_RE.test(combined);
  }
  if (surface.surface === 'web_visual_asset') {
    return PACKAGE_WEB_DELIVERY_RE.test(combined) && WEB_VISUAL_RE.test(combined);
  }
  if (surface.surface === 'drive_video') {
    return DRIVE_VIDEO_RE.test(combined.replace(VIDEO_REFERENCE_ONLY_RE, ' '));
  }
  return false;
}

export function extractRequiredSurfaces({ originalTexts = [], requirement = null, pkg = null, packageCount = null } = {}) {
  const full = extractRequestedSurfaces([
    ...(Array.isArray(originalTexts) ? originalTexts : [originalTexts]),
    requirement?.title,
    requirement?.details,
    ...(Array.isArray(requirement?.acceptance) ? requirement.acceptance.map((a) => a?.text) : []),
  ]);
  const scopeTexts = packageScopeTexts(pkg);
  if (!scopeTexts) return full;
  if (!Number.isFinite(packageCount) || packageCount <= 1) return full;
  const combined = combinedScopeText(scopeTexts);
  return full.filter((surface) => packageOwnsSurface(surface, combined));
}

function stripPackageReferenceSurfaceMentions(text) {
  const raw = String(text ?? '');
  if (!/\bwp\d+/i.test(raw)) return raw;
  return raw
    .split(/(?<=[。！？\n])|(?<=\.)(?=\s+[A-Z(（\d])/)
    .map((seg) => {
      if (!/\bwp\d+/i.test(seg)) return seg;
      let out = seg.replace(PACKAGE_REFERENCE_LABEL_RE, ' ');
      if (DIRECT_SURFACE_DELIVERY_IMPERATIVE_RE.test(seg)) return out;
      if (PACKAGE_GOVERNANCE_VERB_RE.test(seg)) out = out.replace(PACKAGE_SURFACE_GOVERNANCE_CLAUSE_RE, ' ');
      return out;
    })
    .join('');
}

function stripSurfaceTruthMetaSpecSentences(text) {
  const raw = String(text ?? '');
  const hasMetaId = SURFACE_TRUTH_META_ID_RE.test(raw);
  if (!hasMetaId) return raw;
  return raw
    .split(/(?<=[。！？\n])|(?<=\.)(?=\s+[A-Z(（\d])/)
    .map((seg) => {
      const segWithoutExamples = seg.replace(SURFACE_TRUTH_EXAMPLE_PAREN_RE, ' ');
      if (DIRECT_SURFACE_DELIVERY_IMPERATIVE_RE.test(segWithoutExamples)) return seg;
      if (SURFACE_TRUTH_META_ID_RE.test(seg) && SURFACE_TRUTH_META_VERB_RE.test(seg)) return ' ';
      if (SURFACE_TRUTH_FOLLOWUP_TEST_SPEC_RE.test(seg)) return ' ';
      return seg;
    })
    .join('');
}

export function extractRequestedSurfaces(originalTexts = []) {
  const cleaned = uniqueStrings((Array.isArray(originalTexts) ? originalTexts : [originalTexts]).map(stripQuotedReplyBlock));
  const combined = stripFilesystemPaths(stripPackageReferenceSurfaceMentions(stripSurfaceTruthMetaSpecSentences(cleaned.join('\n'))));
  if (!combined) return [];

  const surfaces = [];
  const explicitSubroutes = new Set();
  for (const match of combined.matchAll(EXPLICIT_SUBROUTE_RE)) {
    const route = normalizeSubroute(match[1]);
    if (route !== '/') explicitSubroutes.add(route);
  }

  const isDrivePrototypeStorage = DRIVE_PROTOTYPE_STORAGE_RE.test(combined);
  const mentionsHp = HP_SITE_RE.test(combined);
  const mentionsRoot = HP_ROOT_INTENT_RE.test(combined);
  const mentionsVisual = WEB_VISUAL_RE.test(combined);
  const hpLiveDeployRequired = !isDrivePrototypeStorage || LIVE_HP_DEPLOY_RE.test(combined);

  // If the owner asked about HP / laa-inc.com / top page without exclusively restricting to a subpage,
  // require root route `/` verification — unless the request is strictly for Drive prototype storage
  // with no live HP deployment imperative.
  if (hpLiveDeployRequired && (mentionsRoot || (mentionsHp && explicitSubroutes.size === 0))) {
    surfaces.push({
      surface: 'web_top_route',
      expectedRoute: '/',
      label: 'Live HP root route (`/`)',
    });
  }

  for (const route of explicitSubroutes) {
    // Only require explicit subroute if the owner explicitly requested work on it (not merely complaining it landed there).
    if (hpLiveDeployRequired && !/だけ|のみ|に置い|ミス|ではなく|じゃなく/u.test(combined)) {
      surfaces.push({
        surface: 'web_explicit_route',
        expectedRoute: route,
        label: `Live web route (\`${route}\`)`,
      });
    }
  }

  if (hpLiveDeployRequired && (mentionsHp || mentionsRoot || explicitSubroutes.size > 0) && mentionsVisual) {
    surfaces.push({
      surface: 'web_visual_asset',
      expectedRoute: mentionsRoot || explicitSubroutes.size === 0 ? '/' : [...explicitSubroutes][0],
      label: 'Rendered live visual / image / 3D asset on requested web surface',
    });
  }

  const ios = analyzeIosDeliveryText(combined);
  const iosLiveDeployRequired = !isDrivePrototypeStorage || LIVE_IOS_DEPLOY_RE.test(ios.stripped) || ios.realDeliveryPositive;
  if (iosLiveDeployRequired && ios.mentioned && !/iPhone(?:は)?(?:不要|対象外|除く)/u.test(ios.stripped)) {
    surfaces.push({
      surface: 'ios_testflight',
      label: 'iPhone TestFlight build delivery & readback',
    });
  }

  const macText = combined.replace(MAC_DELIVERY_EXCLUSION_RE, ' ');
  const macLiveDeployRequired = !isDrivePrototypeStorage || LIVE_MAC_DEPLOY_RE.test(macText);
  if (macLiveDeployRequired && MAC_APP_RE.test(macText)) {
    surfaces.push({
      surface: 'mac_app',
      label: 'Mac mini signed/notarized app installation & readback',
    });
  }

  if (DRIVE_VIDEO_RE.test(combined.replace(VIDEO_REFERENCE_ONLY_RE, ' '))) {
    surfaces.push({
      surface: 'drive_video',
      label: 'Rendered MP4 video & verified Drive deliverable link',
    });
  }

  return surfaces;
}

export function normalizeSurfaceProofList(raw) {
  if (!Array.isArray(raw)) return [];
  const out = [];
  for (const entry of raw) {
    if (!entry || typeof entry !== 'object' || Array.isArray(entry)) continue;
    const surface = typeof entry.surface === 'string' ? entry.surface.trim().toLowerCase() : '';
    if (!surface) continue;
    out.push({
      surface,
      route: typeof entry.route === 'string' ? normalizeSubroute(entry.route) : null,
      url: typeof entry.url === 'string' ? entry.url.trim() : null,
      observed: typeof entry.observed === 'string' ? entry.observed.trim() : '',
      artifact: typeof entry.artifact === 'string' ? entry.artifact.trim() : null,
      device: typeof entry.device === 'string' ? entry.device.trim().toLowerCase() : null,
      build: typeof entry.build === 'string' ? entry.build.trim() : null,
      verifiedBy: typeof entry.verifiedBy === 'string' ? entry.verifiedBy.trim() : null,
    });
  }
  return out;
}

function proofMatchesStructured(reqSurface, structuredProofs) {
  for (const p of structuredProofs) {
    if (!p.observed || NEGATIVE_SAMPLE_STILL_OLD_RE.test(p.observed)) continue;
    if (reqSurface.surface === 'web_top_route') {
      if (p.surface === 'web_top_route' || p.surface === 'web_route' || p.surface === 'web_visual_asset') {
        const routeOk = p.route === '/' || (p.url && /^https?:\/\/(?:www\.)?laa-inc\.com\/?$/i.test(p.url));
        if (routeOk && !isBackendOnlySnippet(p.observed)) return true;
      }
    } else if (reqSurface.surface === 'web_explicit_route') {
      if ((p.surface === 'web_explicit_route' || p.surface === 'web_route' || p.surface === 'web_visual_asset')
        && p.route === reqSurface.expectedRoute && !isBackendOnlySnippet(p.observed)) {
        return true;
      }
    } else if (reqSurface.surface === 'web_visual_asset') {
      if (p.surface === 'web_visual_asset' || (p.surface === 'web_route' && LIVE_RENDERED_VISUAL_PROOF_RE.test(p.observed))) {
        const routeOk = !reqSurface.expectedRoute || !p.route || p.route === reqSurface.expectedRoute;
        if (routeOk && (LIVE_RENDERED_VISUAL_PROOF_RE.test(p.observed) || Boolean(p.artifact))) return true;
      }
    } else if (reqSurface.surface === 'ios_testflight') {
      if (p.surface === 'ios_testflight' && (IOS_TESTFLIGHT_PROOF_RE.test(`${p.observed} ${p.build ?? ''}`) || Boolean(p.build))) {
        return true;
      }
    } else if (reqSurface.surface === 'mac_app') {
      if (p.surface === 'mac_app' && (MAC_APP_PROOF_RE.test(`${p.observed} ${p.build ?? ''}`) || Boolean(p.build))) {
        return true;
      }
    } else if (reqSurface.surface === 'drive_video') {
      if (p.surface === 'drive_video' && DRIVE_VIDEO_PROOF_RE.test(`${p.observed} ${p.url ?? ''} ${p.artifact ?? ''}`)) {
        return true;
      }
    }
  }
  return false;
}

function isBackendOnlySnippet(text) {
  if (!text) return true;
  if (LIVE_RENDERED_VISUAL_PROOF_RE.test(text)) return false;
  return BACKEND_OR_CODE_ONLY_RE.test(text);
}

function extractCheckedItemTexts(items) {
  if (!Array.isArray(items)) return [];
  const out = [];
  for (const it of items) {
    if (typeof it === 'string') {
      out.push(it);
    } else if (it && typeof it === 'object' && !Array.isArray(it)) {
      if (it.status === 'failed' || it.status === 'unmet') continue;
      const text = it.item ?? it.text ?? '';
      if (typeof text === 'string') out.push(text);
    }
  }
  return out;
}

export function evaluateSurfaceTruth({
  originalTexts = [],
  evidenceTexts = [],
  surfaceProof = [],
  verdict = null,
  requirement = null,
  pkg = null,
  packageCount = null,
} = {}) {
  const reqOriginals = [
    ...(Array.isArray(originalTexts) ? originalTexts : [originalTexts]),
    requirement?.title,
    requirement?.details,
    ...(Array.isArray(requirement?.acceptance) ? requirement.acceptance.map((a) => a?.text) : []),
  ];
  const required = extractRequiredSurfaces({ originalTexts: reqOriginals, pkg, packageCount });
  if (required.length === 0) {
    return {
      ok: true,
      required: [],
      passed: [],
      failures: [],
      reworkPrompt: null,
    };
  }

  const structured = normalizeSurfaceProofList([
    ...(Array.isArray(surfaceProof) ? surfaceProof : []),
    ...(Array.isArray(verdict?.surfaceProof) ? verdict.surfaceProof : []),
    ...(Array.isArray(verdict?.stages?.stage2?.surfaceProof) ? verdict.stages.stage2.surfaceProof : []),
    ...(Array.isArray(requirement?.surfaceProof) ? requirement.surfaceProof : []),
  ]);

  const rawEvidence = uniqueStrings([
    ...(Array.isArray(evidenceTexts) ? evidenceTexts : [evidenceTexts]),
    verdict?.note,
    verdict?.evidence,
    ...extractCheckedItemTexts(verdict?.checkedItems),
    verdict?.stages?.stage2?.evidence,
    ...extractCheckedItemTexts(verdict?.stages?.stage2?.checkedItems),
    ...(Array.isArray(verdict?.deliverables) ? verdict.deliverables : []),
    requirement?.note,
    requirement?.evidence,
    ...(Array.isArray(requirement?.deliverables) ? requirement.deliverables : []),
    ...(Array.isArray(requirement?.acceptance) ? requirement.acceptance.map((a) => a?.note) : []),
    ...structured.map((p) => [p.surface, p.route, p.url, p.observed, p.artifact, p.build].filter(Boolean).join(' ')),
  ]);
  const evidenceBlob = rawEvidence.join('\n');

  const observedSubpages = new Set();
  for (const match of evidenceBlob.matchAll(SUBPAGE_EVIDENCE_RE)) {
    const r = normalizeSubroute(match[1]);
    if (r !== '/') observedSubpages.add(r);
  }
  for (const p of structured) {
    if (p.route && p.route !== '/') observedSubpages.add(p.route);
  }

  const passed = [];
  const failures = [];

  for (const reqSurface of required) {
    if (proofMatchesStructured(reqSurface, structured)) {
      passed.push({ surface: reqSurface.surface, via: 'structured_proof' });
      continue;
    }

    if (reqSurface.surface === 'web_top_route') {
      const mentionsRoot = ROOT_ROUTE_PROOF_RE.test(evidenceBlob);
      const hasLiveVisual = LIVE_RENDERED_VISUAL_PROOF_RE.test(evidenceBlob);
      const hasBackendOnly = BACKEND_OR_CODE_ONLY_RE.test(evidenceBlob);
      if (observedSubpages.size > 0 && !mentionsRoot) {
        failures.push({
          surface: reqSurface.surface,
          code: 'surface_truth_subpage_only',
          expected: reqSurface.label,
          reason: `Evidence only covers subpage(s) [${[...observedSubpages].join(', ')}] and does not verify the requested root route \`/\`.`,
          observedExcerpt: clip(evidenceBlob, 180),
        });
      } else if (!mentionsRoot && hasBackendOnly && !hasLiveVisual) {
        failures.push({
          surface: reqSurface.surface,
          code: 'surface_truth_backend_only',
          expected: reqSurface.label,
          reason: 'Evidence only cites backend/code/HTTP-status checks without proving rendered content on the live root route `/`.',
          observedExcerpt: clip(evidenceBlob, 180),
        });
      } else if (!mentionsRoot || (!hasLiveVisual && hasBackendOnly)) {
        failures.push({
          surface: reqSurface.surface,
          code: 'surface_truth_missing_proof',
          expected: reqSurface.label,
          reason: 'Missing observed rendered proof on live root route `/` (commit SHA or curl 200 alone is insufficient).',
          observedExcerpt: clip(evidenceBlob, 180),
        });
      } else {
        passed.push({ surface: reqSurface.surface, via: 'evidence_text' });
      }
      continue;
    }

    if (reqSurface.surface === 'web_explicit_route') {
      const target = reqSurface.expectedRoute;
      const mentionsTarget = evidenceBlob.toLowerCase().includes(target.toLowerCase());
      if (!mentionsTarget) {
        failures.push({
          surface: reqSurface.surface,
          code: 'surface_truth_route_mismatch',
          expected: reqSurface.label,
          reason: `Evidence does not verify the requested route \`${target}\`.`,
          observedExcerpt: clip(evidenceBlob, 180),
        });
      } else {
        passed.push({ surface: reqSurface.surface, via: 'evidence_text' });
      }
      continue;
    }

    if (reqSurface.surface === 'web_visual_asset') {
      const hasLiveVisual = LIVE_RENDERED_VISUAL_PROOF_RE.test(evidenceBlob);
      const stillOld = NEGATIVE_SAMPLE_STILL_OLD_RE.test(evidenceBlob);
      const hasBackendOnly = BACKEND_OR_CODE_ONLY_RE.test(evidenceBlob);
      if (stillOld || !hasLiveVisual) {
        failures.push({
          surface: reqSurface.surface,
          code: hasBackendOnly ? 'surface_truth_backend_only' : 'surface_truth_visual_unverified',
          expected: reqSurface.label,
          reason: stillOld
            ? 'Observed evidence indicates the live visual/sample asset is still unchanged or unreflected.'
            : 'Backend/text/code changes alone cannot verify a visual/image/3D surface; attach rendered live-page asset/visual proof.',
          observedExcerpt: clip(evidenceBlob, 180),
        });
      } else if (reqSurface.expectedRoute === '/' && observedSubpages.size > 0 && !ROOT_ROUTE_PROOF_RE.test(evidenceBlob)) {
        failures.push({
          surface: reqSurface.surface,
          code: 'surface_truth_subpage_only',
          expected: reqSurface.label,
          reason: `Visual proof only references subpage(s) [${[...observedSubpages].join(', ')}] instead of requested root route \`/\`.`,
          observedExcerpt: clip(evidenceBlob, 180),
        });
      } else {
        passed.push({ surface: reqSurface.surface, via: 'evidence_text' });
      }
      continue;
    }

    if (reqSurface.surface === 'ios_testflight') {
      if (!IOS_TESTFLIGHT_PROOF_RE.test(evidenceBlob)) {
        const macOnly = MAC_ONLY_EVIDENCE_RE.test(evidenceBlob) || MAC_APP_PROOF_RE.test(evidenceBlob);
        failures.push({
          surface: reqSurface.surface,
          code: macOnly ? 'surface_truth_device_mismatch' : 'surface_truth_ios_unverified',
          expected: reqSurface.label,
          reason: macOnly
            ? 'Evidence only covers Mac/local build; iPhone TestFlight delivery & ASC build readback is required first.'
            : 'Missing iPhone TestFlight build number / ASC status proof (`laa-app-gate post` or `testflight.sh` readback).',
          observedExcerpt: clip(evidenceBlob, 180),
        });
      } else {
        passed.push({ surface: reqSurface.surface, via: 'evidence_text' });
      }
      continue;
    }

    if (reqSurface.surface === 'mac_app') {
      if (!MAC_APP_PROOF_RE.test(evidenceBlob)) {
        failures.push({
          surface: reqSurface.surface,
          code: 'surface_truth_mac_unverified',
          expected: reqSurface.label,
          reason: 'Missing Mac mini signed/notarized installation readback (`laa-app-gate post` / `verify_mac_release.py`).',
          observedExcerpt: clip(evidenceBlob, 180),
        });
      } else {
        passed.push({ surface: reqSurface.surface, via: 'evidence_text' });
      }
      continue;
    }

    if (reqSurface.surface === 'drive_video') {
      if (!DRIVE_VIDEO_PROOF_RE.test(evidenceBlob)) {
        failures.push({
          surface: reqSurface.surface,
          code: 'surface_truth_video_unverified',
          expected: reqSurface.label,
          reason: 'Missing rendered MP4 playback verification and `hortensia://drive` deliverable link.',
          observedExcerpt: clip(evidenceBlob, 180),
        });
      } else {
        passed.push({ surface: reqSurface.surface, via: 'evidence_text' });
      }
    }
  }

  const ok = failures.length === 0;
  const ownerPreview = clip(uniqueStrings(reqOriginals.map(stripQuotedReplyBlock)).join(' / '), 320);
  const reworkPrompt = ok
    ? null
    : [
        'SURFACE-TRUTH VERIFICATION REJECTED: Cannot mark this work verified/completed.',
        ownerPreview ? `Original owner requirement: ${ownerPreview}` : null,
        'Unmet requested surface checks:',
        ...failures.map((f, idx) => `${idx + 1}. [${f.code}] ${f.expected}: ${f.reason}`),
        'Fix the actual requested user-visible surface (not backend-only or a different subpage/device), deploy/deliver it, capture concrete rendered/build readback proof on the exact requested surface, and resubmit.',
      ].filter(Boolean).join('\n');

  return {
    ok,
    required,
    passed,
    failures,
    reworkPrompt,
  };
}

export function formatSurfaceTruthError(evaluation) {
  const summary = (evaluation?.failures ?? [])
    .map((f) => `${f.surface} (${f.code}: ${f.reason})`)
    .join('; ');
  return `Surface-Truth verification failed — cannot accept verified/completed: ${summary}`;
}
