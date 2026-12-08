import { BridgeError } from '../errors.mjs';

const REQUIRED_FORMAT = 'hortensia://drive?account=workspace&id=<id>&kind=file';

const ALLOWED_QUERY_KEYS = new Set(['account', 'id', 'kind', 'path']);
const ALLOWED_ACCOUNTS = new Set(['workspace', 'ultra']);
const ALLOWED_KINDS = new Set(['file', 'folder']);
const DRIVE_ID_RE = /^[A-Za-z0-9_-]{8,128}$/;

// Rule A: External Google Drive / Docs URLs are forbidden on owner decisions.
const EXTERNAL_DRIVE_URL_RE = /(?<![A-Za-z0-9+.-])https?:\/\/(?:drive|docs)\.google\.com(?::\d+)?(?=[/?#\s)\]}>"'`\u3001-\u303f\uff01-\uff0f\uff1a-\uff20\uff3b-\uff40\uff5b-\uff65]|$)/iu;

// Rule B: Extract every hortensia://drive... or laa://drive... URL up to whitespace,
// closing Markdown delimiters () ] >), quotes, or CJK/fullwidth punctuation.
const DRIVE_DEEP_LINK_RE = /(?<![A-Za-z0-9+.-])(?:hortensia|laa):\/\/drive(?=$|[/?#\s)\]}>"'`\u3001-\u303f\uff01-\uff0f\uff1a-\uff20\uff3b-\uff40\uff5b-\uff65])[^\s)\]}>"'`\u3001-\u303f\uff01-\uff0f\uff1a-\uff20\uff3b-\uff40\uff5b-\uff65]*/giu;

// Rule C: Video/media review context cues and explicit video file extensions.
const VIDEO_TERM_RE = /(?:PR動画|ローンチ動画|ブランド動画|動画|映像|ムービー)/u;
const REVIEW_CUE_RE = /(?:採用|承認|確認|見た目|視聴|再生|チェック|最終)/u;
// Operational approvals (billing/contract/publish/SNS posting gates on a video-related
// workstream or tool) do not count as a video review cue on their own.
const NON_REVIEW_APPROVAL_RE = /(?:課金(?:・支払い)?|購入(?:・課金)?|支払い|決済|契約(?:・登録)?|発注|アカウント作成|DNS・インフラ変更|SNS投稿(?:の公開)?|本番公開・切替|社外公開|公開|社外送信|送信|連絡|不可逆な削除|削除・撤去|削除|実口座の売買)[のを]?承認/gu;
const MEDIA_EXT_RE = /\.(?:mp4|mov|m4v|webm)(?![A-Za-z0-9_])/iu;

const LOCAL_SECRET_PATH_CHECKS = [
  { label: 'file://', re: /(?<![A-Za-z0-9+.-])file:\/\/[^\s)\]}>"'`\u3001-\u303f]*/iu },
  { label: '/Users/...', re: /(?:^|[\s`"'(「『【（,;：:])\/Users\/[^\s)\]}>"'`\u3001-\u303f]*/u },
  { label: '/Volumes/...', re: /(?:^|[\s`"'(「『【（,;：:])\/Volumes\/[^\s)\]}>"'`\u3001-\u303f]*/u },
  { label: 'op://', re: /(?<![A-Za-z0-9+.-])op:\/\/[^\s)\]}>"'`\u3001-\u303f]*/iu },
  { label: 'work/.../*.mp4', re: /(?:^|[\s`"'(「『【（,;：:])work\/[^\s)\]}>"'`\u3001-\u303f]*\.(?:mp4|mov|m4v|webm)(?![A-Za-z0-9_])/iu },
];

function invalidMediaLink(detail) {
  return new BridgeError(
    422,
    'decision_media_link_invalid',
    `${detail}（必要形式: ${REQUIRED_FORMAT}）`,
  );
}

function optionTexts(options) {
  if (!Array.isArray(options)) return [];
  const out = [];
  for (const option of options) {
    if (typeof option === 'string') {
      if (option) out.push(option);
    } else if (option && typeof option === 'object') {
      if (typeof option.label === 'string' && option.label) out.push(option.label);
      if (typeof option.detail === 'string' && option.detail) out.push(option.detail);
    }
  }
  return out;
}

function hasPathTraversal(value) {
  let current = value;
  for (let i = 0; i < 3; i += 1) {
    if (current.includes('..') || current.includes('\0')) return true;
    try {
      const decoded = decodeURIComponent(current);
      if (decoded === current) break;
      current = decoded;
    } catch {
      break;
    }
  }
  return false;
}

function parseAndValidateDriveLink(rawUrl) {
  let parsed;
  try {
    parsed = new URL(rawUrl);
  } catch {
    throw invalidMediaLink(`DriveリンクのURL形式が不正です: ${rawUrl}`);
  }
  const scheme = parsed.protocol.slice(0, -1).toLowerCase();
  if ((scheme !== 'hortensia' && scheme !== 'laa')
    || parsed.hostname.toLowerCase() !== 'drive'
    || parsed.port !== ''
    || parsed.username !== ''
    || parsed.password !== '') {
    throw invalidMediaLink(`Driveリンクのスキームまたはホストが不正です: ${rawUrl}`);
  }
  if (parsed.pathname !== '' && parsed.pathname !== '/') {
    throw invalidMediaLink(`Driveリンクに不要なパスが含まれています: ${rawUrl}`);
  }
  if (parsed.hash !== '') {
    throw invalidMediaLink(`Driveリンクにフラグメント（#...）は指定できません: ${rawUrl}`);
  }

  const seen = new Set();
  const values = {};
  for (const [key, value] of parsed.searchParams.entries()) {
    if (!ALLOWED_QUERY_KEYS.has(key)) {
      throw invalidMediaLink(`Driveリンクに許可されていないクエリパラメータ "${key}" が含まれています`);
    }
    if (seen.has(key)) {
      throw invalidMediaLink(`Driveリンクに重複したクエリパラメータ "${key}" が含まれています`);
    }
    seen.add(key);
    values[key] = value;
  }

  if (!seen.has('account') || !values.account) {
    throw invalidMediaLink('Driveリンクに account パラメータ（workspace または ultra）が不足しています');
  }
  if (!ALLOWED_ACCOUNTS.has(values.account)) {
    throw invalidMediaLink(`Driveリンクの account="${values.account}" は不正です（workspace または ultra のみ許可）`);
  }

  if (seen.has('id')) {
    if (!DRIVE_ID_RE.test(values.id)) {
      throw invalidMediaLink(`Driveリンクの id="${values.id}" が不正です（8〜128文字の英数字・ハイフン・アンダースコアのみ許可）`);
    }
  }

  if (seen.has('kind')) {
    if (!ALLOWED_KINDS.has(values.kind)) {
      throw invalidMediaLink(`Driveリンクの kind="${values.kind}" は不正です（file または folder のみ許可）`);
    }
  }

  if (seen.has('path')) {
    if (hasPathTraversal(values.path)) {
      throw invalidMediaLink('Driveリンクの path に ".." を含めることはできません');
    }
    if (!values.path.replace(/^\/+|\/+$/g, '').trim()) {
      throw invalidMediaLink('Driveリンクの path が空です');
    }
  }

  const hasId = seen.has('id');
  const hasPath = seen.has('path');
  if (!hasId && !hasPath) {
    throw invalidMediaLink('Driveリンクには有効な id または空でない path が必要です');
  }

  return {
    raw: rawUrl,
    scheme,
    account: values.account,
    id: values.id ?? null,
    kind: values.kind ?? null,
    path: values.path ?? null,
  };
}

function extractDriveLinks(text) {
  const matches = text.match(DRIVE_DEEP_LINK_RE);
  if (!matches) return [];
  return matches.map((rawUrl) => parseAndValidateDriveLink(rawUrl));
}

export function assertValidDecisionMediaLinks(body) {
  const opts = optionTexts(body?.options);
  const contentText = [body?.title, body?.summary, ...opts]
    .filter((v) => typeof v === 'string' && v)
    .join('\n');
  const contextText = [body?.title, body?.summary, body?.impact]
    .filter((v) => typeof v === 'string' && v)
    .join('\n');
  const impactText = typeof body?.impact === 'string' ? body.impact : '';
  const allText = impactText ? `${contentText}\n${impactText}` : contentText;

  // Rule A: Reject external Google Drive / Docs URLs anywhere in owner decisions.
  if (EXTERNAL_DRIVE_URL_RE.test(allText)) {
    throw invalidMediaLink(
      '外部のGoogle Drive/Docs URL（drive.google.com / docs.google.com）は使用できません。Hortensia内の直接Driveリンクへ置き換えてください',
    );
  }

  // Rule B: Validate every hortensia://drive or laa://drive URL against the strict allowlist.
  const contentLinks = extractDriveLinks(contentText);
  if (impactText) extractDriveLinks(impactText);

  // Rule C: Video/media review decisions require a direct hortensia://drive file link
  // and forbid local/secret paths.
  const reviewContextText = contextText.replace(NON_REVIEW_APPROVAL_RE, '');
  const isVideoReview = (VIDEO_TERM_RE.test(contextText) && REVIEW_CUE_RE.test(reviewContextText))
    || MEDIA_EXT_RE.test(allText);
  if (!isVideoReview) return;

  for (const { label, re } of LOCAL_SECRET_PATH_CHECKS) {
    if (re.test(allText)) {
      throw invalidMediaLink(
        `動画・映像の確認判断にローカルパスや秘密参照（${label}）を含めることはできません。Google Driveへ格納し直接リンクを指定してください`,
      );
    }
  }

  const directFileLinks = contentLinks.filter(
    (link) => link.scheme === 'hortensia' && link.id !== null && link.kind === 'file',
  );
  if (directFileLinks.length === 0) {
    if (contentLinks.length > 0 && contentLinks.every((link) => link.kind === 'folder')) {
      throw invalidMediaLink(
        '動画・映像の確認判断にフォルダリンク（kind=folder）のみは指定できません。動画ファイルの直接リンク（kind=file）を含めてください',
      );
    }
    if (contentLinks.length > 0) {
      throw invalidMediaLink(
        '動画・映像の確認判断には hortensia://drive で明示的な account・有効な id・kind=file を備えた直接ファイルリンクが1件以上必要です',
      );
    }
    throw invalidMediaLink(
      '動画・映像の確認判断には有効なDrive直接ファイルリンクが1件以上必要です',
    );
  }
}
