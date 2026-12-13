// All Staff owner-message intake: reads the owner's verbatim All Staff messages from
// Monet's Hermes conversation store and splits each into its bullet items, so every
// item is recorded 1:1 (new follow-up, link to an existing one, or an explicit
// "no action" reason) instead of being paraphrased into a vague bundle or lost when
// Monet's turn is interrupted or the owner sends several messages in a burst.
//
// The Hermes conversation store is read read-only. Its row ids change when a
// conversation is compacted, so a message is identified by `message_uid`, and its
// text comes from the earliest row carrying that uid (the original, before the
// group prefix and multimodal re-encoding added by compaction).

import { createHash } from 'node:crypto';
import { existsSync, readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join, resolve } from 'node:path';

export const MESSAGE_UID = /^[0-9a-f]{32}$/;
// Intake starts with messages from this instant: older history is not backfilled
// into Monet's turns (it was triaged by hand when this guard shipped).
export const INTAKE_FLOOR_ISO = '2026-12-04T00:00:00+09:00';
export const INTAKE_LOOKBACK_MS = 3 * 24 * 60 * 60 * 1000;
export const ALL_STAFF_GROUP_ID = 'all-staff';
export const MAX_OWNER_ITEMS = 30;
const MAX_ITEM_BYTES = 4096;
const MAX_MESSAGE_BYTES = 8192;
const MAX_SCAN_ROWS = 2000;

const BULLET = /^\s*(?:[・•●○◦▪■□◆◇＊*]|[-‐–—](?=\s)|(?:\d{1,2}|[０-９]{1,2})[.)．）、](?!\d)|[①-⑳]|[（(](?:\d{1,2}|[０-９]{1,2})[)）])\s*/u;
const OUT_OF_BAND = /^\[OUT-OF-BAND USER MESSAGE[^\]]*\]\s*\n?([\s\S]*?)\n?\[\/OUT-OF-BAND USER MESSAGE\]\s*$/u;
const SYSTEM_PREFIXES = ['[CONTEXT COMPACTION', '[IMPORTANT:', '[Cron job ', '[SYSTEM', '[System:', '[LAA intake guard'];
const NON_OWNER_META = ['completion_note', 'conduit_cron_report', 'laa_rotation_handoff', 'laa_rotation_pointer', 'laa_rotation_previous'];
const HIDDEN_ASSISTANT_KINDS = new Set(['hidden', 'failed_turn', 'steer', 'internal_notification', 'internal', 'context_compression', 'model_change']);
// The app's own hand-off of an existing Request List item (buildAllStaffHandoffMessage).
const HANDOFF_PREFIX = '【依頼一覧から';

// Deterministic question and "report later" promise detectors (zero LLM).
const QUESTION_RE = /(?:[?？]|ですか|ますか|でしょうか|教えて|どうなっ|どうなり|どうです|かな[。？?]?$|の[?？]$)/u;
const PROMISE_LATER = '(?:後で|後ほど|のちほど|追って|改めて|あらためて|次第|完了後|完了したら|終わったら|終わり次第|でき次第|出来次第|分かり次第|わかり次第|判明次第|照合後|確認後|確認でき次第|戻り次第|届き次第|揃い次第|まとまり次第|結果が出たら|返ってきたら|戻ったら)';
const PROMISE_VERB = '(?:報告|ご報告|お知らせ|お伝え|共有|連絡|ご連絡|回答|お答え|お返事|お届け|お渡し|提示|ご案内|お見せ)';
const PROMISE_P1 = new RegExp(`${PROMISE_LATER}[^。\\n]{0,40}${PROMISE_VERB}(?:いた)?(?:し(?:ます|ましょう)|致します|する|できます|に上がります|差し上げます)`, 'u');
const PROMISE_P2 = new RegExp(`(?:確認|調査|照合|検証|調べ)(?:して|し|て|のうえ|の上|した上で|したうえで)[^。\\n]{0,24}${PROMISE_VERB}(?:いた)?(?:します|致します)`, 'u');
const PROMISE_IMPERATIVE_NEG = new RegExp(`${PROMISE_VERB}(?:して)?(?:ください|下さい|お願い)`, 'u');
const STAFF_MENTION_RE = /(?:^|[\s、。・「(（])@(?:Ada|Iris|Talos|Argus|Fermi|Shannon|Morgan|Veritas|Flora|Kepler|Solon|CMO|CPO|CLO|laa-(?:cto|cfo|cro|cso|argus|researcher|design|reviewer|cmo|cpo|clo))\b/i;

// Deterministic owner-confirmation detector (zero LLM): matches Monet All Staff replies
// that end waiting for the owner's confirmation, approval, or option choice, while
// ignoring negated phrases ("確認不要") and generic polite closers ("他に気になる点はありますか").
const CONFIRM_NEG_RE = /(?:社長(?:の)?(?:確認|承認|操作|判断)|(?:確認|承認|操作|返信|ご対応|判断))(?:は|も)?不要|お待ちいただく必要はありません/u;
const CONFIRM_POLITE_CLOSER_RE = /(?:他に|ほかに|その他|何か)(?:気になる点|ご不明点|ご質問|ご要望|お手伝い|確認したいこと|ありますか)/u;
const CONFIRM_P1 = /(?:進めて|実行して|対応して|反映して|公開して|送信して|登録して|着手して|変更して|作成して|削除して|切り替えて|適用して|確定して|採用して|保留して|進めても|実行しても|変更しても|これで|以上で|この方針で|この内容で|下記で|上記で)(?:よろしい|よい|いい|大丈夫|問題ない|差し支えない|かまわない)(?:でしょうか|ですか)[？?]?/u;
const CONFIRM_P2 = /(?:ご確認|ご承認|ご判断|ご選択|ご指示|お選び|ご決定|ご意向)(?:を)?(?:いただけますか|いただけますでしょうか|ください|下さい|お願いします|願います)/u;
const CONFIRM_P3 = /(?:どちら|どれ|どの案|どの方式|AとB|案[1-9A-Za-z]|[1-9１-９]〜[2-9２-９]).{0,28}(?:がよろしい|がよい|にしますか|になさいますか|をお選び|でしょうか|ですか)[？?]?/u;
const CONFIRM_P4 = /(?:よろしいでしょうか|承認いただけますか|確認いただけますか|許可いただけますか|ご承諾いただけますか|進めてよいですか|進めてよろしいですか|これでよいですか|これでよろしいですか)[？?]?$/u;
const CONFIRM_P5 = /(?:社長(?:の)?(?:ご確認|ご承認|ご判断|承認|確認|決定)待ち|承認待ちとして(?:保留|待機)|確認待ちとして(?:保留|待機))/u;

export function detectOwnerConfirmation(text) {
  const clean = typeof text === 'string' ? text.trim() : '';
  if (!clean) return null;
  let inCodeFence = false;
  const lines = clean.split('\n');
  let matchedLine = null;
  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (line.startsWith('```')) {
      inCodeFence = !inCodeFence;
      continue;
    }
    if (inCodeFence || !line || line.startsWith('>')) continue;
    if (CONFIRM_NEG_RE.test(line) || CONFIRM_POLITE_CLOSER_RE.test(line)) continue;
    if (CONFIRM_P1.test(line) || CONFIRM_P2.test(line) || CONFIRM_P3.test(line) || CONFIRM_P4.test(line) || CONFIRM_P5.test(line)) {
      matchedLine = line;
    }
  }
  if (!matchedLine) return null;
  return {
    matched: true,
    excerpt: [...matchedLine].slice(0, 200).join(''),
  };
}

// Deterministic unactioned-adoption detector (zero LLM): flags Monet All Staff replies
// that positively recommend/adopt a tool, model, feature, or pattern without launching
// a Work Session / requirement flow in the same turn (while ignoring explicit rejections,
// deferrals, and already-dispatched replies).
const ADOPTION_DISPATCHED_RE = /(?:起動しました|起動済み|起票しました|起票済み|セッションを作成|Sessionを作成|セッションを立ち上げ|Sessionを立ち上げ|立ち上げました|要件フロー|着手しました|着手済み|導入済み|実装済み|反映済み|完了しました|稼働中|引き継ぎました|合流させました|実行へ回しました|実行へ移し|実行を開始|\b(?:ses_|flw_|fup_|req_)[0-9a-f]{6,}\b)/u;
const ADOPTION_REJECTED_RE = /(?:見送り|見送ります|不採用|導入は不要|乗り換えは不要|置き換えは不要|置換は見送り|本体導入は不要|却下|静観|様子見|導入しません|使いません|対象外|現時点では保留|主軸採用は保留|今回は閉じ|情報調査としてこの方針で閉じ)/u;
const ADOPTION_POSITIVE_RE = /(?:(?:十分(?:に)?|そのまま|LAA(?:で|の).{0,16})使えます|(?:極めて|かなり|非常に)?有力(?:な候補)?です|導入(?:を)?推奨|採用(?:を)?推奨|導入価値(?:が)?(?:あり|高い)|取り入れる価値(?:が)?(?:あり|高い)|(?:既存(?:ハーネス|基盤|フロー|運用|の設計助言)|設計|探索基盤|HP改善|負荷対策)(?:の改修|の型|の要件)?へ(?:組み込|取り込|反映|追加)(?:み|し)ます|(?:導入|実装|検証|構築|再構築|適用|移行|改修|除外する|適用する|移行する|改修する)?方針を確定しました|即導入(?:が|を)?(?:最適|推奨))/u;

export function detectUnactionedAdoption(text) {
  const clean = typeof text === 'string' ? text.trim() : '';
  if (!clean) return null;
  if (ADOPTION_DISPATCHED_RE.test(clean) || ADOPTION_REJECTED_RE.test(clean)) return null;
  let inCodeFence = false;
  let matchedLine = null;
  for (const rawLine of clean.split('\n')) {
    const line = rawLine.trim();
    if (line.startsWith('```')) {
      inCodeFence = !inCodeFence;
      continue;
    }
    if (inCodeFence || !line || line.startsWith('>')) continue;
    if (ADOPTION_POSITIVE_RE.test(line)) {
      matchedLine = line;
      break;
    }
  }
  if (!matchedLine) return null;
  return {
    matched: true,
    excerpt: [...matchedLine].slice(0, 200).join(''),
  };
}

const URL_RE = /https?:\/\/[^\s<>()]+/giu;

// Strips a leading `[Replying to your earlier message]` quote block (`> ...` lines)
// so owner-intent classifiers analyze only the owner's actual new utterance.
// When the owner replies to THEIR OWN earlier message (`[Replying to my earlier message]`),
// unwraps the `> ` prefixes and preserves both the owner's own quoted directive and the
// new follow-up line (e.g. "ここら辺も"), so self-quoted defect/surface re-assertions are never lost.
export function stripReplyQuote(text) {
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
    return ownerLines.join('\n').trim();
  }
  const kept = [];
  let skippingQuote = true;
  for (let i = 1; i < lines.length; i += 1) {
    const line = lines[i];
    if (skippingQuote && (line.trim() === '' || /^\s*>/.test(line))) continue;
    skippingQuote = false;
    kept.push(line);
  }
  return kept.join('\n').trim();
}

// Deterministic owner-correction / defect-report detector (zero LLM):
// classifies defect callouts, repeated failures, missed surfaces, conversation drops,
// and seat-allocation complaints so Chat↔Session self-improvement links them to
// root-cause classification, remediation, anti-recurrence rule/test, and closure gating.
// Note: avoids matching polite copula `〜なんですけど...〜ない` as interrogative `なんで...ない`.
const OWNER_CORRECTION_RE = /(?:できてない|出来てない|できていない|出来ていない|抜けてる|抜けている|見えない|ないやん|反映されてない|反映されていない|あり得ない|ありえない|何回いっても|何回言っても|自己改善|スルーされ|認識間違え|認識を間違え|完成せん|完成線|全然違う|間違ってる|間違えている|動いてない|動いていない|壊れてる|壊れている|漏れてる|漏れている|バグだらけ|もったいなさすぎ|無駄に.*使|改善されてない|直ってない|直っていない|(?<![ぁ-んァ-ヶ一-龥])なんで(?!す|しょ|し|も|か)[^。\n]{0,36}(?:できて|出来て|反映されて|表示されて|動いて|直って|されて|終わって|進んで|完成して|入って|ついて|なって|届いて)?ない|どうやったらこんなこと)/u;
const CORRECTION_NEG_RE = /^(?:ありがとう|了解|OK|ok|よろしく|大丈夫|問題ない|完璧|すごい|助かる)[。！!]*$/u;

export function classifyDefectRootCause(text) {
  const clean = stripReplyQuote(text);
  if (/会話が抜けて|抜けてる|抜けている|返答が.*ない|返信が.*ない|スルー/u.test(clean)) return 'conversation_drop';
  if (/ポストカード|3D|トップ|HP|画面|見た目|レビュー|検収|見えない|ないやん|反映されてない|表示も出来てない|表示されてない/u.test(clean)) return 'surface_verification_miss';
  if (/自己改善|何回いっても|再発|仕組み|chatと?session|chat.*session/iu.test(clean)) return 'self_improvement_gap';
  if (/音声入力|誤認識|認識間違え|Google\s*translate|TPC/iu.test(clean)) return 'stt_misrecognition';
  if (/astra.*もったいない|もったいなさすぎ|席配分|モデル.*無駄|max.*もったいない/iu.test(clean)) return 'seat_allocation';
  return 'general_defect';
}

export function detectOwnerCorrection(text) {
  const clean = stripReplyQuote(text).replace(URL_RE, '').trim();
  if (!clean || CORRECTION_NEG_RE.test(clean)) return null;
  if (!OWNER_CORRECTION_RE.test(clean)) return null;
  const rootCauseClass = classifyDefectRootCause(clean);
  const firstLine = clean.split('\n').map((l) => l.trim()).find(Boolean) ?? clean;
  return {
    matched: true,
    rootCauseClass,
    excerpt: [...firstLine].slice(0, 200).join(''),
    // Downstream project validation caps this field at 1000 UTF-8 bytes; a
    // character-count slice (800 chars) overflows for Japanese text and 422s.
    originalOwnerQuote: truncateBytes(clean, 1000),
  };
}

export function isQuestion(text) {
  const clean = typeof text === 'string' ? text.replace(URL_RE, '').trim() : '';
  if (!clean) return false;
  return QUESTION_RE.test(clean);
}

export function detectPromise(text) {
  const clean = typeof text === 'string' ? text.trim() : '';
  if (!clean) return null;
  for (const rawLine of clean.split('\n')) {
    const line = rawLine.trim();
    if (!line) continue;
    const match = PROMISE_P1.exec(line) ?? PROMISE_P2.exec(line);
    if (!match) continue;
    if (PROMISE_IMPERATIVE_NEG.test(match[0])) continue;
    return {
      matched: true,
      excerpt: [...line].slice(0, 200).join(''),
    };
  }
  return null;
}

export function resolveHermesRoot(env = process.env) {
  return env.LAA_HERMES_ROOT ? resolve(env.LAA_HERMES_ROOT) : join(homedir(), '.hermes');
}

function truncateBytes(text, maxBytes) {
  if (Buffer.byteLength(text, 'utf8') <= maxBytes) return text;
  let out = '';
  for (const ch of text) {
    if (Buffer.byteLength(out + ch, 'utf8') > maxBytes - 3) break;
    out += ch;
  }
  return `${out}…`;
}

export function decodeContent(raw) {
  if (typeof raw !== 'string') return '';
  if (!raw.startsWith('\u0000json:')) return raw;
  try {
    const parts = JSON.parse(raw.slice(6));
    if (!Array.isArray(parts)) return '';
    return parts.map((part) => {
      if (typeof part === 'string') return part;
      if (part && typeof part === 'object' && typeof part.text === 'string') return part.text;
      if (part && typeof part === 'object' && /image/.test(String(part.type ?? ''))) return '[image]';
      return '';
    }).filter(Boolean).join('\n');
  } catch {
    return '';
  }
}

function stripGroupPrefix(text) {
  const lines = text.split('\n');
  while (lines.length && /^\[(?:LAAグループ|このグループの前提:|議長ルール:|専門の社員の判断が必要な時だけ)/u.test(lines[0].trim())) lines.shift();
  return lines.join('\n');
}

function parseMeta(raw) {
  if (!raw || typeof raw !== 'string') return {};
  try {
    const value = JSON.parse(raw);
    return value && typeof value === 'object' && !Array.isArray(value) ? value : {};
  } catch {
    return {};
  }
}

// The owner's own words in one stored user row, or null when the row is not an
// owner message (compaction summary, cron report, rotation note, system notice).
export function ownerTextFromRow({ content, displayKind = null, displayMetadata = null }) {
  if (displayKind && displayKind !== 'steer') return null;
  const meta = typeof displayMetadata === 'string' ? parseMeta(displayMetadata) : (displayMetadata ?? {});
  if (NON_OWNER_META.some((key) => key in meta)) return null;
  let text = stripGroupPrefix(decodeContent(content)).trim();
  const oob = OUT_OF_BAND.exec(text);
  if (oob) text = oob[1].trim();
  else if (displayKind === 'steer' && text.startsWith('[OUT-OF-BAND')) return null;
  if (SYSTEM_PREFIXES.some((prefix) => text.startsWith(prefix))) return null;
  // A guard notice Hermes folded into the same stored message is not the owner's text.
  return text.split('\n[LAA intake guard]')[0].trimEnd();
}

// Split one owner message into its items. Each bullet (・, -, 1., ①, …) starts an
// item and its following plain lines continue it; text before the first bullet is
// an item of its own (it may hold a request, and an explicit "none" costs one flag).
export function splitOwnerItems(text) {
  const clean = typeof text === 'string' ? text.replace(/\r\n?/g, '\n').trim() : '';
  if (!clean) return [{ index: 1, text: '' }];
  const lines = clean.split('\n');
  if (!lines.some((line) => BULLET.test(line) && line.replace(BULLET, '').trim())) {
    return [{ index: 1, text: truncateBytes(clean, MAX_ITEM_BYTES) }];
  }
  const items = [];
  let current = null;
  for (const line of lines) {
    if (BULLET.test(line) && line.replace(BULLET, '').trim()) {
      current = [line.trim()];
      items.push(current);
    } else if (current) {
      current.push(line.trimEnd());
    } else if (line.trim()) {
      if (!items.length) items.push([]);
      items[0].push(line.trimEnd());
    }
  }
  const texts = items.map((parts) => parts.join('\n').trim()).filter(Boolean);
  if (texts.length > MAX_OWNER_ITEMS) {
    const head = texts.slice(0, MAX_OWNER_ITEMS - 1);
    head.push(texts.slice(MAX_OWNER_ITEMS - 1).join('\n'));
    return head.map((item, i) => ({ index: i + 1, text: truncateBytes(item, MAX_ITEM_BYTES) }));
  }
  return texts.map((item, i) => ({ index: i + 1, text: truncateBytes(item, MAX_ITEM_BYTES) }));
}

export function ownerMessageSha256(text) {
  return createHash('sha256').update(typeof text === 'string' ? text : '', 'utf8').digest('hex');
}

// Lossless paragraph evidence spans from an owner's verbatim message. Unlike
// `splitOwnerItems`, prose without bullets is NOT turned into automatic follow-up
// jobs: spans are exact immutable slices (`text.slice(start, end) === span.text`)
// used for auditable receipt reconciliation and compound-request tracking.
export function extractOwnerSpans(text) {
  if (typeof text !== 'string' || !text.length) return [];
  const spans = [];
  const separator = /\r?\n[ \t]*\r?\n+/g;
  let segStart = 0;
  const pushSegment = (rawStart, rawEnd) => {
    let start = rawStart;
    let end = rawEnd;
    while (start < end && /\s/.test(text[start])) start += 1;
    while (end > start && /\s/.test(text[end - 1])) end -= 1;
    if (start >= end) return;
    const spanText = text.slice(start, end);
    const lines = spanText.split(/\r?\n/);
    const index = spans.length + 1;
    spans.push({
      index,
      key: String(index),
      start,
      end,
      chars: [...spanText].length,
      bytes: Buffer.byteLength(spanText, 'utf8'),
      sha256: ownerMessageSha256(spanText),
      lineCount: lines.length,
      lines,
      text: spanText,
    });
  };
  for (const match of text.matchAll(separator)) {
    const idx = match.index ?? 0;
    pushSegment(segStart, idx);
    segStart = idx + match[0].length;
  }
  pushSegment(segStart, text.length);
  return spans;
}

export function verifyOwnerSpans(text, { sha256 = null, expectedCount = null } = {}) {
  const raw = typeof text === 'string' ? text : '';
  const actualSha256 = ownerMessageSha256(raw);
  const spans = extractOwnerSpans(raw);
  const slicesExact = spans.every((span) => raw.slice(span.start, span.end) === span.text);
  let mismatch = null;
  if (sha256 !== null && sha256 !== undefined && actualSha256 !== sha256) {
    mismatch = 'sha256_mismatch';
  } else if (expectedCount !== null && expectedCount !== undefined && spans.length !== expectedCount) {
    mismatch = 'span_count_mismatch';
  } else if (!slicesExact) {
    mismatch = 'slice_mismatch';
  }
  return {
    ok: mismatch === null,
    sha256: actualSha256,
    spanCount: spans.length,
    spans,
    mismatch,
  };
}

export function allStaffSessionId(root) {
  try {
    const registry = JSON.parse(readFileSync(join(root, 'laa-groups.json'), 'utf8'));
    const group = (registry?.groups ?? []).find((g) => g?.id === ALL_STAFF_GROUP_ID);
    return typeof group?.session_id === 'string' && group.session_id ? group.session_id : null;
  } catch {
    return null;
  }
}

async function openDatabase(path) {
  const { DatabaseSync } = await import('node:sqlite');
  return new DatabaseSync(path, { readOnly: true });
}

// The owner's All Staff messages since `sinceMs`, oldest first. Returns [] when the
// Hermes store or the All Staff conversation does not exist (fresh lane, tests).
// A compaction copy re-inserted after `sinceMs` does not bring an older message back:
// the window applies to the message's first row.
export async function readAllStaffOwnerMessages({ root = resolveHermesRoot(), sinceMs, sessionId = null } = {}) {
  const sid = sessionId ?? allStaffSessionId(root);
  const dbPath = join(root, 'profiles', 'laa-monet', 'state.db');
  if (!sid || !existsSync(dbPath)) return [];
  const db = await openDatabase(dbPath);
  try {
    const rows = db.prepare(`
      SELECT m.id AS id, m.message_uid AS uid, m.content AS content, m.timestamp AS ts,
             m.display_kind AS kind, m.display_metadata AS meta
        FROM messages m
        JOIN (SELECT message_uid, MIN(id) AS first_id FROM messages
               WHERE session_id = ? AND role = 'user' AND message_uid IN (
                 SELECT message_uid FROM messages
                  WHERE session_id = ? AND role = 'user' AND message_uid IS NOT NULL AND timestamp >= ?)
               GROUP BY message_uid) f ON f.first_id = m.id
       WHERE m.timestamp >= ?
       ORDER BY m.id ASC LIMIT ${MAX_SCAN_ROWS}`).all(sid, sid, sinceMs / 1000, sinceMs / 1000);
    const out = [];
    for (const row of rows) {
      if (!MESSAGE_UID.test(String(row.uid ?? ''))) continue;
      const text = ownerTextFromRow({ content: row.content, displayKind: row.kind, displayMetadata: row.meta });
      if (text === null) continue;
      const meta = parseMeta(row.meta);
      out.push({
        uid: row.uid,
        rowId: Number(row.id),
        receivedAt: new Date(Number(row.ts) * 1000).toISOString(),
        text: truncateBytes(text, MAX_MESSAGE_BYTES),
        steer: row.kind === 'steer',
        stockItemId: typeof meta.laa_stock_item === 'string' ? meta.laa_stock_item : null,
        handoff: text.startsWith(HANDOFF_PREFIX),
      });
    }
    return out;
  } finally {
    db.close();
  }
}

// The start of the intake window: the configured baseline (or an explicit --since),
// never before the floor and never more than the lookback ago.
export function intakeSinceMs(doc, nowMs) {
  const floor = Date.parse(INTAKE_FLOOR_ISO);
  const configured = Date.parse(doc?.intakeSince ?? '');
  return Math.max(floor, Number.isFinite(configured) ? configured : floor, nowMs - INTAKE_LOOKBACK_MS);
}

// Owner messages that have no intake record. The app's own Request List hand-offs
// are already tied to their item and never count.
export function pendingIntake(messages, intake = {}) {
  return messages
    .filter((message) => !message.handoff && !intake?.[message.uid])
    .map((message) => ({ ...message, items: splitOwnerItems(message.text) }));
}

function extractNoteKeys(meta) {
  const keys = [];
  if (Array.isArray(meta?.completion_note)) {
    for (const v of meta.completion_note) {
      if (typeof v === 'string' && v.trim()) keys.push(v.trim());
    }
  } else if (typeof meta?.completion_note === 'string' && meta.completion_note.trim()) {
    keys.push(meta.completion_note.trim());
  }
  if (typeof meta?.laa_owner_note === 'string' && meta.laa_owner_note.trim()) {
    keys.push(meta.laa_owner_note.trim());
  }
  return keys;
}

function classifyAssistantRow(row) {
  const displayKind = typeof row.kind === 'string' ? row.kind : null;
  if (displayKind && HIDDEN_ASSISTANT_KINDS.has(displayKind)) return null;
  const meta = parseMeta(row.meta);
  const text = decodeContent(row.content).trim();
  const noteKeys = extractNoteKeys(meta);
  const noteKey = noteKeys[0] ?? null;
  const isOwnerNote = Boolean(noteKeys.length > 0 || meta.laa_owner_note);
  const isWrap = Boolean(meta.laa_chair_wrap);
  const speaker = typeof meta.speaker === 'string' ? meta.speaker.trim().toLowerCase() : '';
  const author = isOwnerNote
    ? 'note'
    : (speaker && speaker !== 'laa-monet' && speaker !== 'monet' ? 'staff' : 'monet');
  const finishReason = typeof row.finish_reason === 'string' ? row.finish_reason : '';
  const settled = isOwnerNote || isWrap || finishReason === 'stop' || (author === 'staff' && Boolean(text));
  const atMs = Number(row.ts) * 1000;
  return {
    uid: typeof row.uid === 'string' ? row.uid : null,
    rowId: Number(row.id),
    at: Number.isFinite(atMs) ? new Date(atMs).toISOString() : null,
    atMs: Number.isFinite(atMs) ? atMs : 0,
    author,
    speaker: speaker || null,
    wrap: isWrap,
    settled,
    mentionsStaff: author === 'monet' && !isWrap && STAFF_MENTION_RE.test(text),
    noteKey,
    noteKeys,
    text: truncateBytes(text, MAX_MESSAGE_BYTES),
    displayKind,
    finishReason,
  };
}

// Pure read-only thread view for an owner All Staff turn: collects staff replies
// and Monet's closing chair_wrap row after `ownerRowId` (bounded before `nextOwnerRowId`
// when supplied), so intake-to-requirement consumers can verify staff opinions were
// synthesized instead of left raw.
export function extractStaffSynthesisContext(assistantRows = [], { ownerRowId = 0, nextOwnerRowId = Infinity } = {}) {
  const inTurn = (Array.isArray(assistantRows) ? assistantRows : [])
    .filter((row) => row && row.settled && row.rowId > ownerRowId && row.rowId < nextOwnerRowId)
    .sort((a, b) => a.rowId - b.rowId);
  const staffReplies = inTurn.filter((row) => row.author === 'staff');
  const staffSpeakers = [...new Set(staffReplies.map((row) => row.speaker).filter(Boolean))];
  const chairWrapRow = [...inTurn].reverse().find((row) => row.wrap) ?? null;
  const requiresChairWrap = staffReplies.length > 0;
  return {
    staffSpeakers,
    staffReplies,
    chairWrapRow,
    hasChairWrap: Boolean(chairWrapRow),
    synthesized: !requiresChairWrap || Boolean(chairWrapRow),
  };
}

// Read All Staff assistant rows since `sinceMs`, oldest first (earliest row per
// message_uid, matching readAllStaffOwnerMessages so compaction copies are ignored).
export async function readAllStaffAssistantRows({ root = resolveHermesRoot(), sinceMs, sessionId = null } = {}) {
  const sid = sessionId ?? allStaffSessionId(root);
  const dbPath = join(root, 'profiles', 'laa-monet', 'state.db');
  if (!sid || !existsSync(dbPath)) return [];
  const db = await openDatabase(dbPath);
  try {
    const rows = db.prepare(`
      SELECT m.id AS id, m.message_uid AS uid, m.content AS content, m.timestamp AS ts,
             m.display_kind AS kind, m.display_metadata AS meta, m.finish_reason AS finish_reason
        FROM messages m
        LEFT JOIN (
          SELECT message_uid, MIN(id) AS first_id FROM messages
           WHERE session_id = ? AND role = 'assistant' AND message_uid IS NOT NULL
           GROUP BY message_uid
        ) f ON f.message_uid = m.message_uid
       WHERE m.session_id = ? AND m.role = 'assistant'
         AND (m.message_uid IS NULL OR m.id = f.first_id)
         AND m.timestamp >= ?
       ORDER BY m.id ASC LIMIT ${MAX_SCAN_ROWS}`).all(sid, sid, (sinceMs ?? 0) / 1000);
    const out = [];
    for (const row of rows) {
      const classified = classifyAssistantRow(row);
      if (classified) out.push(classified);
    }
    return out;
  } finally {
    db.close();
  }
}

function syncDatabaseCtor() {
  try {
    const mod = typeof process.getBuiltinModule === 'function' ? process.getBuiltinModule('node:sqlite') : null;
    return mod?.DatabaseSync ?? null;
  } catch {
    return null;
  }
}

export function latestAllStaffRowId({ root = resolveHermesRoot(), sessionId = null } = {}) {
  const sid = sessionId ?? allStaffSessionId(root);
  const dbPath = join(root, 'profiles', 'laa-monet', 'state.db');
  const DatabaseSync = syncDatabaseCtor();
  if (!sid || !existsSync(dbPath) || !DatabaseSync) return 0;
  const db = new DatabaseSync(dbPath, { readOnly: true });
  try {
    const row = db.prepare('SELECT COALESCE(MAX(id), 0) AS max_id FROM messages WHERE session_id = ?').get(sid);
    return Number(row?.max_id ?? 0);
  } finally {
    db.close();
  }
}

// Synchronous read-only reply verifier backed by Monet's Hermes SQLite state.db.
// Matches either `noteKey` (display_metadata.completion_note / laa_owner_note) or
// `messageUid` (settled assistant row in the All Staff session).
export function createHermesReplyResolver({ root = resolveHermesRoot(), sessionId = null } = {}) {
  return function resolveReply({ noteKey = null, messageUid = null } = {}) {
    const sid = sessionId ?? allStaffSessionId(root);
    const dbPath = join(root, 'profiles', 'laa-monet', 'state.db');
    const DatabaseSync = syncDatabaseCtor();
    if (!sid || !existsSync(dbPath) || !DatabaseSync) return null;
    const db = new DatabaseSync(dbPath, { readOnly: true });
    try {
      if (noteKey) {
        const cleanKey = String(noteKey).trim();
        if (!cleanKey) return null;
        const rows = db.prepare(`
          SELECT id, message_uid AS uid, content, timestamp AS ts, display_kind AS kind,
                 display_metadata AS meta, finish_reason
            FROM messages
           WHERE session_id = ? AND role = 'assistant'
             AND display_metadata LIKE ?
           ORDER BY id ASC LIMIT 20`).all(sid, `%${cleanKey}%`);
        for (const row of rows) {
          const classified = classifyAssistantRow(row);
          if (!classified || !classified.settled) continue;
          if (classified.noteKeys.some((k) => k === cleanKey || k.includes(cleanKey))) {
            return {
              kind: 'note',
              messageUid: classified.uid,
              noteKey: cleanKey,
              rowId: classified.rowId,
              at: classified.at,
            };
          }
        }
        return null;
      }
      if (messageUid) {
        const cleanUid = String(messageUid).trim();
        if (!MESSAGE_UID.test(cleanUid)) return null;
        const row = db.prepare(`
          SELECT id, message_uid AS uid, content, timestamp AS ts, display_kind AS kind,
                 display_metadata AS meta, finish_reason
            FROM messages
           WHERE session_id = ? AND role = 'assistant' AND message_uid = ?
           ORDER BY id ASC LIMIT 1`).get(sid, cleanUid);
        if (!row) return null;
        const classified = classifyAssistantRow(row);
        if (!classified || !classified.settled) return null;
        return {
          kind: classified.noteKey ? 'note' : 'turn',
          messageUid: classified.uid,
          noteKey: classified.noteKey,
          rowId: classified.rowId,
          at: classified.at,
        };
      }
      return null;
    } finally {
      db.close();
    }
  };
}
