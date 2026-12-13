// Proactive personal & infrastructure alert watcher for Bridge -> Hortensia / All Staff.
//
// Monitors registered owner email accounts (Apple Mail Envelope Index + Thunderbird
// Inbox mbox, read-only, headers only — never bodies, never OTP/login codes) and
// direct Vercel HP deployment storage counts, classifying high-signal quota/outage/
// billing/security alerts deterministically with zero LLM cost and delivering via
// Bridge's single authenticated `notifyOwner` push egress (`kind: 'all.staff'`,
// opening `laa://chat/all-staff`) plus `GET /v1/alerts/personal` for Hortensia/Monet.

import { execFile } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, openSync, readFileSync, readSync, closeSync, statSync, readdirSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { promisify } from 'node:util';
import { createJsonFile } from '../routes/state-file.mjs';
import { resolveStateDir } from '../config.mjs';

const execFileAsync = promisify(execFile);
const DEFAULT_PYTHON_PROJECTION = join(homedir(), '.local', 'state', 'laa-orchestrate', 'personal-alerts-projection.json');
const DEFAULT_PYTHON_CLI = '/Users/laa/hq/harness/personal_alert_watch.py';
const DEFAULT_PYTHON_BIN = '/usr/bin/python3';
const PROJECTION_STALE_MS = 15 * 60_000;
const ALERT_ID_RE = /^[A-Za-z0-9_-]{4,64}$/;

const DEFAULT_MAIL_CONFIG = '/Users/laa/hq/harness/hermes-personal-mail.json';
const DEFAULT_APPLE_INDEX = join(homedir(), 'Library', 'Mail', 'V10', 'MailData', 'Envelope Index');
const DEFAULT_TB_ROOT = join(homedir(), 'Library', 'Thunderbird', 'Profiles');
const DEFAULT_VERCEL_PROJECT = '/Users/laa/dev/hp/.vercel/project.json';
const DEFAULT_VERCEL_AUTH = join(homedir(), 'Library', 'Application Support', 'com.vercel.cli', 'auth.json');

const CONTROL_CHARS = /[\p{Cc}\p{Cf}\p{Co}\p{Cs}\p{Zl}\p{Zp}]/gu;
const URL_RE = /https?:\/\/\S+/giu;

// Auth / OTP / routine login notices MUST NEVER be surfaced as personal alerts.
const AUTH_NOISE_RE = /(?:認証コード|確認コード|ワンタイム|パスワード(?:再設定|リセット|変更)?|ログイン(?:通知|アラート|確認)?|サインイン|二段階認証|2段階認証|verification\s*code|verify\s+your|one[-\s]?time|passcode|\botp\b|security\s*code|new\s+sign[-\s]?in|sign[-\s]?in\s+(?:detected|attempt|from)|magic\s+link|login\s+link|confirm\s+your\s+email)/iu;

// Routine TestFlight availability spam (high frequency during active development).
const TESTFLIGHT_ROUTINE_RE = /(?:\bis\s+now\s+(?:available|ready)\s+to\s+test\.?$|has\s+completed\s+processing|テストの準備ができました)/iu;

// Promotional / newsletter / marketplace / marketing noise patterns.
const PROMO_SENDER_RE = /(?:@info\.vercel\.com|@email\.|@mail\.perplexity\.ai|@buyma\.com|@mercari\.jp|@explore\.pinterest\.com|@gametrade\.jp|@zentrader\.com|@note\.com|@myfxbook\.com|newsletter@|marketing@|promo@|deals@|campaign@|recommendations@|digest@)/iu;
const PROMO_SUBJECT_RE = /(?:クーポン|セール|キャンペーン|キャッシュバック|期間限定|新着商品|値下がり|セミナー|ウェビナー|おすすめ|センスは最高|weekly\s+economic\s+calendar|black\s+friday|cyber\s+monday|1\s+new\s+project\s+available\s+to\s+import|\d+\s+new\s+projects?\s+available\s+to\s+import|special\s+offer|discount|unsubscribe|新作が届きました)/iu;

// High-signal infrastructure, quota, deployment, and platform failure alerts.
const INFRA_SENDER_RE = /(?:vercel\.com|cloudflare\.com|supabase\.(?:io|com)|github\.com|openai\.com|anthropic\.com|google\.com|cloud\.google\.com|amazonaws\.com|aws\.amazon\.com|apple\.com|developer\.apple\.com|appstoreconnect|railway\.app|fly\.io|render\.com|netlify\.com|neon\.tech|resend\.com)/iu;
const INFRA_CRITICAL_RE = /(?:limit\s+reached|100%\s+of|deployment\s+storage\s+limit|storage\s+limit\s+reached|quota\s+(?:exceeded|reached|limit)|usage\s+limit\s+reached|overage|account\s+suspended|project\s+paused|service\s+disabled|production\s+deployment\s+failed|build\s+failed|app\s+review.*rejected|rejected\s+your\s+app|certificate\s+expired|domain\s+expired|outage|incident|degraded|downtime)/iu;
const INFRA_WARNING_RE = /(?:(?:75|80|85|90|95)%\s+of|approaching\s+(?:your\s+)?(?:limit|quota)|nearing\s+(?:limit|capacity)|deployment\s+failed|certificate\s+expir|domain\s+expir|action\s+required|deprecated|rate\s+limit|credit(?:s)?\s+(?:low|running\s+out|exhausted)|free\s+tier\s+limit|容量.*(?:上限|到達|逼迫|不足)|利用上限)/iu;

// High-signal billing, payment failure, and financial notices.
const BILLING_SENDER_RE = /(?:wise\.com|stripe\.com|freee\.co\.jp|vercel\.com|cloudflare\.com|openai\.com|anthropic\.com|apple\.com|google\.com|moneyforward\.com|kaonavi\.jp|smbc|mufg|rakuten-card|jcb|amex|paypal\.com)/iu;
const BILLING_CRITICAL_RE = /(?:payment\s+(?:failed|declined|overdue|unsuccessful)|card\s+declined|invoice\s+(?:overdue|past\s+due|failed)|past\s+due|charge\s+failed|billing\s+(?:error|issue|failed)|subscription\s+(?:canceled|cancelled|suspended|past\s+due)|支払い失敗|決済(?:エラー|失敗)|引き落とし(?:不能|失敗)|残高不足|未払い|利用停止|口座凍結)/iu;
const BILLING_WARNING_RE = /(?:upcoming\s+renewal|auto[-\s]?renewal\s+failed|update\s+(?:your\s+)?payment\s+method|請求書.*期限|お支払い期限|支払期限|更新期限|入金確認できず)/iu;

// High-signal security incidents (excluding routine sign-in/OTP already blocked above).
const SECURITY_CRITICAL_RE = /(?:unauthorized\s+access|suspicious\s+activity|account\s+(?:compromised|locked|suspended|disabled)|secret\s+(?:detected|leaked|exposed)|api\s+key\s+(?:leaked|exposed|compromised)|token\s+(?:leaked|exposed|revoked)|critical\s+vulnerability|security\s+(?:incident|breach|alert)|不正アクセス|アカウント(?:停止|ロック|凍結)|漏えい|流出)/iu;

// High-signal official / legal / company deadline notices.
const OWNER_OFFICIAL_RE = /(?:税務署|国税庁|法務局|年金事務所|確定申告|予定納税|社会保険|労働基準|提出期限|最終確認|要返信|至急|重要なお知らせ.*(?:停止|変更|期限|口座|契約)|domain\s+renewal\s+failed|transfer\s+failed)/iu;
const COMPANY_ACTION_SENDER_RE = /(?:e-deftribe\.com|kaonavi\.jp|kingtime\.jp|kingoftime\.jp|moneyforward\.com)/iu;
const COMPANY_ACTION_SUBJECT_RE = /(?:勤怠|打刻|通勤費|週報|年末調整|源泉徴収|給与明細|健康診断|面談|評価シート|稟議|承認依頼|経費精算|提出のお願い|期限のお知らせ|至急|要対応|要返信|action\s+required)/iu;

// HP contact / consulting / SaaS lead forms and direct inquiries / human correspondence across all 3 owner accounts.
const INQUIRY_FORM_SENDER_RE = /(?:@web3forms\.com$|@formspree\.io$|@tally\.so$|@typeform\.com$|@calendly\.com$)/iu;
const INQUIRY_SUBJECT_RE = /(?:お問い合わせ|お問合せ|問い合わせ|問合せ|ご相談|ご依頼|お見積り?|見積もり?|見積依頼|導入相談|お仕事(?:のご相談|について)?|案件(?:のご相談|について|紹介)?|取材(?:のご依頼|のお願い)?|協業|パートナーシップ|メディア掲載|講演(?:のご依頼)?|執筆(?:のご依頼)?|β\s*先行登録|\[Consulting\]|\[SaaS\]|new\s+submission|contact\s+form|business\s+inquiry|quote\s+request|collaboration\s+request|partnership\s+inquiry|\binquiry\b|\benquiry\b)/iu;
const NOREPLY_BULK_SENDER_RE = /(?:^(?:no[-_.]?reply|donotreply|do[-_.]not[-_.]reply|mailer-daemon|postmaster|bounce|notifications?|notify|alerts?|news(?:letter)?|marketing|promo|deals?|campaign|digest|updates?|billing|receipts?|orders?|shipping|automated|robot|system)@|@(?:mail|email|em\d*|notify|notifications|updates|news|debit|reply|dipmail|accounts|learn|explore|tm|ccg|global|personal)\.)/iu;
const AUTOMATED_SENDER_RE = /(?:^(?:no[-_.]?reply|donotreply|do[-_.]not[-_.]reply|mailer-daemon|postmaster|bounce|notifications?|notify|alerts?|news(?:letter)?|marketing|promo|deals?|campaign|digest|updates?|info|support|help|billing|receipts?|orders?|shipping|automated|robot|system|team|hello|communications?|mail|admin|service|customer[-_.]?service|account[-_.]?update)@|@(?:mail|email|em\d*|notify|notifications|updates|news|info|debit|reply|dipmail|accounts|learn|explore|tm|ccg|global|personal)\.)/iu;
const HUMAN_REPLY_OR_CONTACT_RE = /(?:^(?:Re|Fwd|Fw|返信)\s*[:：]|打ち合わせ|打合せ|お打ち合わせ|日程調整|ご返信|お返事|面談|ご連絡)/iu;

const SERVICE_LABELS = [
  [/web3forms\.com/i, 'HP問い合わせ'],
  [/vercel\.com/i, 'Vercel'],
  [/cloudflare\.com/i, 'Cloudflare'],
  [/supabase\.(?:io|com)/i, 'Supabase'],
  [/github\.com/i, 'GitHub'],
  [/apple\.com/i, 'Apple'],
  [/google\.com/i, 'Google'],
  [/openai\.com/i, 'OpenAI'],
  [/anthropic\.com/i, 'Anthropic'],
  [/stripe\.com/i, 'Stripe'],
  [/wise\.com/i, 'Wise'],
  [/freee\.co\.jp/i, 'freee'],
  [/moneyforward\.com/i, 'Money Forward'],
  [/kaonavi\.jp/i, 'カオナビ'],
];

export const DEFAULT_ALERT_LIMITS = Object.freeze({
  maxPerHour: 4,
  hourWindowMs: 3600_000,
  categoryCooldownMs: 10 * 60_000,
  seenRetentionMs: 30 * 86400_000,
  maxSeenKeys: 2000,
  maxRecentAlerts: 50,
  vercelWarningDeployments: 40,
  vercelCriticalDeployments: 60,
});

export function sanitizeUntrustedHeader(value, maxChars = 160) {
  const norm = String(value ?? '').normalize('NFKC');
  const cleaned = norm
    .replace(URL_RE, '[URL省略]')
    .replace(CONTROL_CHARS, ' ')
    .replace(/\s+/gu, ' ')
    .trim();
  const chars = [...cleaned];
  return chars.length > maxChars ? `${chars.slice(0, maxChars - 1).join('')}…` : cleaned;
}

export function inferServiceLabel(fromAddr, fromName = '') {
  const hay = `${fromAddr || ''} ${fromName || ''}`;
  for (const [re, label] of SERVICE_LABELS) {
    if (re.test(hay)) return label;
  }
  const domain = String(fromAddr || '').split('@')[1] || '';
  if (domain) {
    const parts = domain.toLowerCase().split('.').filter(Boolean);
    const root = parts.length >= 2 ? parts[parts.length - 2] : parts[0];
    if (root && root !== 'gmail' && root !== 'icloud' && root !== 'yahoo') {
      return root.charAt(0).toUpperCase() + root.slice(1);
    }
  }
  return sanitizeUntrustedHeader(fromName || fromAddr || 'メール', 40) || 'メール';
}

export function classifyEmailHeader({ account = '', fromAddr = '', fromName = '', subject = '' } = {}) {
  const addr = String(fromAddr || '').trim().toLowerCase();
  const name = sanitizeUntrustedHeader(fromName, 80);
  const subj = sanitizeUntrustedHeader(subject, 180);
  if (!subj) return { alert: false, reason: 'empty_subject' };

  if (AUTH_NOISE_RE.test(subj)) {
    return { alert: false, reason: 'auth_noise' };
  }
  if ((addr.includes('testflight') || addr.includes('appstoreconnect') || addr.includes('apple.com'))
    && TESTFLIGHT_ROUTINE_RE.test(subj)
    && !INFRA_CRITICAL_RE.test(subj)
    && !INFRA_WARNING_RE.test(subj)) {
    return { alert: false, reason: 'testflight_routine' };
  }

  const service = inferServiceLabel(addr, name);
  const isPromoSubj = PROMO_SUBJECT_RE.test(subj);

  if (SECURITY_CRITICAL_RE.test(subj)) {
    return {
      alert: true,
      category: 'account_security',
      severity: 'critical',
      speaker: 'laa-cso',
      service,
      account: sanitizeUntrustedHeader(account, 120),
      subject: subj,
      fromAddr: sanitizeUntrustedHeader(addr, 120),
      hint: 'セキュリティ・アカウント状態に関する緊急通知です。状況確認が必要です。',
    };
  }

  if (BILLING_SENDER_RE.test(addr) && (BILLING_CRITICAL_RE.test(subj) || BILLING_WARNING_RE.test(subj))) {
    const critical = BILLING_CRITICAL_RE.test(subj);
    return {
      alert: true,
      category: 'billing_finance',
      severity: critical ? 'critical' : 'warning',
      speaker: 'laa-cfo',
      service,
      account: sanitizeUntrustedHeader(account, 120),
      subject: subj,
      fromAddr: sanitizeUntrustedHeader(addr, 120),
      hint: critical
        ? '支払い・請求の失敗または停止に関する重要な通知です。'
        : '請求・支払い期限に関する確認通知です。',
    };
  }

  // Evaluate high-signal infra/official/company actionable rules BEFORE sender-based promo filter
  // (e.g. Apple `no_reply@email.apple.com` App Review rejections or expiring certs must not drop as promo).
  if (INFRA_SENDER_RE.test(addr) && !isPromoSubj) {
    if (INFRA_CRITICAL_RE.test(subj)) {
      return {
        alert: true,
        category: 'infra_quota',
        severity: 'critical',
        speaker: 'laa-cto',
        service,
        account: sanitizeUntrustedHeader(account, 120),
        subject: subj,
        fromAddr: sanitizeUntrustedHeader(addr, 120),
        hint: 'インフラ容量・上限到達または本番障害の通知です。確認・整理が必要です。',
      };
    }
    if (INFRA_WARNING_RE.test(subj)) {
      return {
        alert: true,
        category: 'infra_quota',
        severity: 'warning',
        speaker: 'laa-cto',
        service,
        account: sanitizeUntrustedHeader(account, 120),
        subject: subj,
        fromAddr: sanitizeUntrustedHeader(addr, 120),
        hint: 'インフラ容量・期限またはビルド失敗に関する警告通知です。',
      };
    }
  }

  if (OWNER_OFFICIAL_RE.test(subj) && !isPromoSubj) {
    return {
      alert: true,
      category: 'owner_important',
      severity: 'warning',
      speaker: 'laa-monet',
      service,
      account: sanitizeUntrustedHeader(account, 120),
      subject: subj,
      fromAddr: sanitizeUntrustedHeader(addr, 120),
      hint: '公的・契約・期限に関わる重要な受信メールを検知しました。',
    };
  }

  if ((COMPANY_ACTION_SENDER_RE.test(addr) || String(account || '').toLowerCase().includes('e-deftribe.com'))
    && COMPANY_ACTION_SUBJECT_RE.test(subj)
    && !isPromoSubj) {
    return {
      alert: true,
      category: 'owner_important',
      severity: 'warning',
      speaker: 'laa-monet',
      service,
      account: sanitizeUntrustedHeader(account, 120),
      subject: subj,
      fromAddr: sanitizeUntrustedHeader(addr, 120),
      hint: '社内・手続きに関わる要対応メールを検知しました。期限と内容を確認してください。',
    };
  }

  if (INQUIRY_FORM_SENDER_RE.test(addr) && !isPromoSubj) {
    return {
      alert: true,
      category: 'owner_inquiry',
      severity: 'warning',
      speaker: 'laa-monet',
      service,
      account: sanitizeUntrustedHeader(account, 120),
      subject: subj,
      fromAddr: sanitizeUntrustedHeader(addr, 120),
      hint: 'HPフォームからの新規問い合わせを受信しました。内容を確認し返信案を準備します。',
    };
  }

  if (PROMO_SENDER_RE.test(addr) || isPromoSubj) {
    return { alert: false, reason: 'promo_noise' };
  }

  const isExplicitInquiry = INQUIRY_SUBJECT_RE.test(subj) && !NOREPLY_BULK_SENDER_RE.test(addr);
  const isHumanContact = HUMAN_REPLY_OR_CONTACT_RE.test(subj) && !AUTOMATED_SENDER_RE.test(addr);
  if (isExplicitInquiry || isHumanContact) {
    return {
      alert: true,
      category: 'owner_inquiry',
      severity: 'warning',
      speaker: 'laa-monet',
      service,
      account: sanitizeUntrustedHeader(account, 120),
      subject: subj,
      fromAddr: sanitizeUntrustedHeader(addr, 120),
      hint: '問い合わせまたは個人間の連絡メールを受信しました。内容と返信要否を確認してください。',
    };
  }

  return { alert: false, reason: 'not_actionable' };
}

export function formatJstTimestamp(epochMs) {
  if (!Number.isFinite(epochMs)) return '時刻不明';
  const d = new Date(epochMs + 9 * 3600_000);
  const pad = (n) => String(n).padStart(2, '0');
  return `${d.getUTCFullYear()}-${pad(d.getUTCMonth() + 1)}-${pad(d.getUTCDate())} ${pad(d.getUTCHours())}:${pad(d.getUTCMinutes())} JST`;
}

export function formatMailAlertText(classified, receivedAtMs) {
  const lines = [
    `${classified.account || '登録メール'} に重要メール（${formatJstTimestamp(receivedAtMs)}）`,
    `件名：${classified.subject}`,
    classified.hint,
  ];
  return lines.join('\n');
}

export function formatVercelStorageAlertText({ projectName, deploymentCount, threshold, productionId }) {
  const lines = [
    `${projectName} の Vercel デプロイ残存数が ${deploymentCount} 件（基準 ${threshold} 件以上）です。`,
    ...(productionId ? [`現行本番：${productionId}（保護対象）`] : []),
    '無料枠 10GB 到達前に古いデプロイの整理を推奨します。',
  ];
  return lines.join('\n');
}

export function loadMailAccounts(configPath = DEFAULT_MAIL_CONFIG) {
  if (!configPath || !existsSync(configPath)) return [];
  try {
    const parsed = JSON.parse(readFileSync(configPath, 'utf8'));
    return Array.isArray(parsed?.accounts) ? parsed.accounts : [];
  } catch {
    return [];
  }
}

export function readAppleMailLatestRowId(indexPath = DEFAULT_APPLE_INDEX) {
  if (!indexPath || !existsSync(indexPath)) return null;
  let db;
  try {
    db = new DatabaseSync(indexPath, { readOnly: true });
    const row = db.prepare('SELECT COALESCE(MAX(ROWID), 0) AS maxId FROM messages').get();
    return Number(row?.maxId ?? 0);
  } catch {
    return null;
  } finally {
    try { db?.close(); } catch { /* ignore */ }
  }
}

export function scanAppleMailHeaders({
  accounts,
  indexPath = DEFAULT_APPLE_INDEX,
  afterRowId = 0,
  minReceivedSec = 0,
  limit = 200,
} = {}) {
  const appleAccounts = (accounts || []).filter((a) => a && a.source === 'apple-mail' && a.mailbox_url);
  if (!appleAccounts.length || !indexPath || !existsSync(indexPath)) {
    return { status: 'unavailable', rows: [], maxRowId: afterRowId };
  }

  let db;
  try {
    db = new DatabaseSync(indexPath, { readOnly: true });
    const hasLabels = Boolean(
      db.prepare("SELECT 1 FROM sqlite_master WHERE type='table' AND name='labels'").get(),
    );
    const urlToAccount = new Map();
    const mailboxIds = [];
    const lookupStmt = db.prepare('SELECT ROWID FROM mailboxes WHERE url = ?');
    for (const acc of appleAccounts) {
      const hit = lookupStmt.all(acc.mailbox_url);
      if (hit.length === 1) {
        const mbId = Number(hit[0].ROWID);
        mailboxIds.push(mbId);
        urlToAccount.set(mbId, acc.account);
      }
    }
    if (!mailboxIds.length) {
      return { status: 'mailboxes_not_found', rows: [], maxRowId: afterRowId };
    }

    const placeholders = mailboxIds.map(() => '?').join(',');
    const membership = hasLabels
      ? `(m.mailbox IN (${placeholders}) OR EXISTS (SELECT 1 FROM labels l WHERE l.message_id = m.ROWID AND l.mailbox_id IN (${placeholders})))`
      : `m.mailbox IN (${placeholders})`;
    const mbParams = hasLabels ? [...mailboxIds, ...mailboxIds] : [...mailboxIds];

    const sql = `
      SELECT m.ROWID AS rowId, m.mailbox AS mailboxId, m.date_received AS dateReceived,
             a.address AS fromAddr, a.comment AS fromName, s.subject AS subject
      FROM messages m
      LEFT JOIN addresses a ON a.ROWID = m.sender
      LEFT JOIN subjects s ON s.ROWID = m.subject
      WHERE ${membership}
        AND COALESCE(m.deleted, 0) = 0
        AND m.ROWID > ?
        AND m.date_received >= ?
      ORDER BY m.ROWID ASC
      LIMIT ?
    `;
    const rawRows = db.prepare(sql).all(...mbParams, afterRowId, minReceivedSec, limit);

    let maxRowId = afterRowId;
    const labelStmt = hasLabels
      ? db.prepare(`SELECT mailbox_id FROM labels WHERE message_id = ? AND mailbox_id IN (${placeholders}) LIMIT 1`)
      : null;

    const rows = rawRows.map((r) => {
      const rowId = Number(r.rowId);
      if (rowId > maxRowId) maxRowId = rowId;
      let account = urlToAccount.get(Number(r.mailboxId));
      if (!account && labelStmt) {
        const lbl = labelStmt.get(rowId, ...mailboxIds);
        if (lbl) account = urlToAccount.get(Number(lbl.mailbox_id));
      }
      return {
        id: `apple:${rowId}`,
        rowId,
        account: account || appleAccounts[0].account,
        fromAddr: String(r.fromAddr || ''),
        fromName: String(r.fromName || ''),
        subject: String(r.subject || ''),
        receivedAtMs: Number(r.dateReceived || 0) * 1000,
      };
    });
    return { status: 'ok', rows, maxRowId };
  } catch {
    return { status: 'error', rows: [], maxRowId: afterRowId };
  } finally {
    try { db?.close(); } catch { /* ignore */ }
  }
}

export function scanThunderbirdHeaders({
  accounts,
  tbRoot = DEFAULT_TB_ROOT,
  minReceivedMs = 0,
  maxBytes = 512 * 1024,
} = {}) {
  const companyAccounts = (accounts || []).filter((a) => a && a.source === 'company-mail');
  if (!companyAccounts.length || !tbRoot || !existsSync(tbRoot)) {
    return { status: 'unavailable', rows: [] };
  }
  const rows = [];
  try {
    const profiles = readdirSync(tbRoot).filter((d) => d.endsWith('.default-release'));
    for (const prof of profiles) {
      const mailDir = join(tbRoot, prof, 'Mail');
      if (!existsSync(mailDir)) continue;
      for (const host of readdirSync(mailDir)) {
        const inbox = join(mailDir, host, 'Inbox');
        if (!existsSync(inbox)) continue;
        const size = statSync(inbox).size;
        if (size <= 0) continue;
        const readLen = Math.min(size, maxBytes);
        const buf = Buffer.alloc(readLen);
        const fd = openSync(inbox, 'r');
        try {
          readSync(fd, buf, 0, readLen, size - readLen);
        } finally {
          closeSync(fd);
        }
        const text = buf.toString('utf8');
        const messages = text.split(/^From /m).slice(1);
        for (const raw of messages) {
          const headerBlock = raw.split(/\r?\n\r?\n/, 1)[0] || '';
          const unfolded = headerBlock.replace(/\r?\n[ \t]+/g, ' ');
          const getHeader = (name) => {
            const m = unfolded.match(new RegExp(`^${name}:[ \\t]*(.+)$`, 'mi'));
            return m ? m[1].trim() : '';
          };
          const subject = getHeader('Subject');
          const from = getHeader('From');
          const dateStr = getHeader('Date');
          const msgId = getHeader('Message-ID') || createHash('sha256').update(`${from}|${subject}|${dateStr}`).digest('hex').slice(0, 16);
          const receivedAtMs = Date.parse(dateStr);
          if (!Number.isFinite(receivedAtMs) || receivedAtMs < minReceivedMs) continue;
          const angle = /<([^>]+)>/.exec(from);
          const fromAddr = angle ? angle[1].trim() : from.trim();
          const fromName = angle ? from.slice(0, angle.index).replace(/^["']|["']$/g, '').trim() : '';
          rows.push({
            id: `tb:${createHash('sha256').update(msgId).digest('hex').slice(0, 16)}`,
            account: companyAccounts[0].account,
            fromAddr,
            fromName,
            subject,
            receivedAtMs,
          });
        }
      }
    }
    return { status: 'ok', rows };
  } catch {
    return { status: 'error', rows: [] };
  }
}

export async function readVercelDeploymentStatus({
  projectFile = DEFAULT_VERCEL_PROJECT,
  authFile = DEFAULT_VERCEL_AUTH,
  fetchImpl = globalThis.fetch,
  timeoutMs = 12_000,
} = {}) {
  if (!existsSync(projectFile) || !existsSync(authFile)) {
    return { status: 'unconfigured', deploymentCount: null, projectName: null, productionId: null };
  }
  let project;
  let token;
  try {
    project = JSON.parse(readFileSync(projectFile, 'utf8'));
    token = JSON.parse(readFileSync(authFile, 'utf8'))?.token;
  } catch {
    return { status: 'unreadable', deploymentCount: null, projectName: null, productionId: null };
  }
  if (!token || !project?.projectId || !project?.orgId) {
    return { status: 'unconfigured', deploymentCount: null, projectName: null, productionId: null };
  }

  const teamId = encodeURIComponent(project.orgId);
  const projectId = encodeURIComponent(project.projectId);
  const headers = { authorization: `Bearer ${token}` };
  try {
    const res = await fetchImpl(
      `https://api.vercel.com/v6/deployments?teamId=${teamId}&projectId=${projectId}&limit=100`,
      { headers, signal: AbortSignal.timeout(timeoutMs) },
    );
    if (!res.ok) {
      return { status: `http_${res.status}`, deploymentCount: null, projectName: project.projectName ?? null, productionId: null };
    }
    const data = await res.json();
    const list = Array.isArray(data?.deployments) ? data.deployments : [];
    const hasMore = Boolean(data?.pagination?.next);
    const liveProd = list.find((d) => d?.target === 'production' && (d?.state === 'READY' || d?.readyState === 'READY'));
    return {
      status: 'ok',
      projectName: project.projectName ?? 'hp',
      deploymentCount: list.length,
      hasMore,
      productionId: liveProd?.uid ?? null,
    };
  } catch {
    return { status: 'unreachable', deploymentCount: null, projectName: project.projectName ?? null, productionId: null };
  }
}

export function createPersonalAlertWatcher({
  stateDir = resolveStateDir(),
  mailConfigPath = DEFAULT_MAIL_CONFIG,
  appleIndexPath = DEFAULT_APPLE_INDEX,
  tbRoot = DEFAULT_TB_ROOT,
  vercelProjectFile = DEFAULT_VERCEL_PROJECT,
  vercelAuthFile = DEFAULT_VERCEL_AUTH,
  notify = null,
  readMailHeaders = null,
  readLatestAppleRowId = null,
  readVercel = null,
  now = () => Date.now(),
  limits = {},
  log = null,
} = {}) {
  const cfg = { ...DEFAULT_ALERT_LIMITS, ...limits };
  const state = createJsonFile({
    file: join(stateDir, 'personal-alerts.json'),
    schema: 1,
    initial: () => ({
      initializedAt: null,
      mailCursor: { appleMaxRowId: null },
      seenKeys: {},
      sentTimestamps: [],
      lastCategorySent: {},
      lastMailScanAt: null,
      lastVercelScanAt: null,
      vercelStatus: null,
      recentAlerts: [],
      stats: { scannedMail: 0, alerted: 0, suppressed: {} },
    }),
  });

  function pruneState(doc, time) {
    doc.seenKeys = doc.seenKeys && typeof doc.seenKeys === 'object' ? doc.seenKeys : {};
    const keptSeen = Object.entries(doc.seenKeys)
      .filter(([, at]) => Number.isFinite(at) && time - at < cfg.seenRetentionMs)
      .sort((a, b) => a[1] - b[1])
      .slice(-cfg.maxSeenKeys);
    doc.seenKeys = Object.fromEntries(keptSeen);
    doc.sentTimestamps = Array.isArray(doc.sentTimestamps)
      ? doc.sentTimestamps.filter((at) => Number.isFinite(at) && time - at < cfg.hourWindowMs)
      : [];
    doc.lastCategorySent = doc.lastCategorySent && typeof doc.lastCategorySent === 'object' ? doc.lastCategorySent : {};
    doc.recentAlerts = Array.isArray(doc.recentAlerts) ? doc.recentAlerts.slice(-cfg.maxRecentAlerts) : [];
    doc.stats = doc.stats && typeof doc.stats === 'object'
      ? { scannedMail: Number(doc.stats.scannedMail || 0), alerted: Number(doc.stats.alerted || 0), suppressed: { ...(doc.stats.suppressed || {}) } }
      : { scannedMail: 0, alerted: 0, suppressed: {} };
  }

  function bumpSuppressed(doc, reason) {
    doc.stats.suppressed[reason] = Number(doc.stats.suppressed[reason] || 0) + 1;
  }

  function canDeliver(doc, { key, category, severity, time }) {
    if (Object.hasOwn(doc.seenKeys, key)) return { allow: false, reason: 'duplicate' };
    if (doc.sentTimestamps.length >= cfg.maxPerHour) return { allow: false, reason: 'hourly_cap' };
    const lastCat = doc.lastCategorySent[category];
    if (severity !== 'critical' && Number.isFinite(lastCat) && time - lastCat < cfg.categoryCooldownMs) {
      return { allow: false, reason: 'category_cooldown' };
    }
    return { allow: true, reason: null };
  }

  async function deliverAlert({ key, category, severity, speaker, title, text, account, service, subject, receivedAtMs, dryRun }) {
    const time = now();
    if (dryRun) {
      return { delivered: false, dryRun: true, key, category, severity, speaker, title, text };
    }
    const gate = state.mutate((doc) => {
      pruneState(doc, time);
      const verdict = canDeliver(doc, { key, category, severity, time });
      if (!verdict.allow) {
        bumpSuppressed(doc, verdict.reason);
        return verdict;
      }
      doc.seenKeys[key] = time;
      return verdict;
    });
    if (!gate.allow) {
      return { delivered: false, suppressed: true, reason: gate.reason, key, category };
    }

    const alertId = `alt_${createHash('sha256').update(key, 'utf8').digest('hex').slice(0, 16)}`;
    const dedupeKey = `personal-alert:${alertId}`;
    let pushOutcome = { delivered: false, queued: false, reason: 'not_configured' };

    if (typeof notify === 'function') {
      try {
        pushOutcome = await notify({
          kind: 'all.staff',
          title: title.slice(0, 120),
          body: text.slice(0, 480),
          deepLink: 'laa://chat/all-staff',
          dedupeKey,
          meta: { allStaff: true, group: 'all-staff', category, severity, service, speaker, alertId },
          author: 'agent',
        });
      } catch {
        pushOutcome = { delivered: false, queued: false, reason: 'notify_exception' };
      }
    }

    const delivered = Boolean(pushOutcome?.delivered || pushOutcome?.queued);
    if (!delivered && typeof notify === 'function') {
      state.mutate((doc) => { delete doc.seenKeys[key]; });
      log?.({ level: 'warn', event: 'personal_alert_delivery_failed', category, reason: pushOutcome?.reason ?? 'unavailable' });
      return { delivered: false, reason: pushOutcome?.reason ?? 'delivery_unavailable', key, category };
    }

    state.mutate((doc) => {
      pruneState(doc, time);
      doc.seenKeys[key] = time;
      doc.sentTimestamps.push(time);
      doc.lastCategorySent[category] = time;
      doc.stats.alerted += 1;
      doc.recentAlerts.push({
        id: alertId,
        at: new Date(time).toISOString(),
        key,
        category,
        severity,
        speaker,
        service,
        account: account || null,
        title: title.slice(0, 120),
        subject: subject || title,
        summary: text.slice(0, 480),
        receivedAt: Number.isFinite(receivedAtMs) ? new Date(receivedAtMs).toISOString() : null,
        ackedAt: null,
        via: pushOutcome?.delivered ? 'all_staff_push' : (pushOutcome?.queued ? 'all_staff_push_queued' : 'ledger_only'),
      });
      if (doc.recentAlerts.length > cfg.maxRecentAlerts) {
        doc.recentAlerts = doc.recentAlerts.slice(-cfg.maxRecentAlerts);
      }
    });
    return { delivered: true, id: alertId, via: pushOutcome?.delivered ? 'all_staff_push' : 'all_staff_push_queued', key, category, severity, speaker };
  }

  function acknowledge(alertId) {
    const clean = typeof alertId === 'string' ? alertId.trim() : '';
    if (!clean) return null;
    const time = new Date(now()).toISOString();
    return state.mutate((doc) => {
      const hit = (doc.recentAlerts || []).find((a) => a.id === clean);
      if (!hit) return null;
      if (!hit.ackedAt) hit.ackedAt = time;
      return { ...hit };
    });
  }

  let mailRunning = null;
  async function scanMail({ dryRun = false, lookbackMinutes = null } = {}) {
    if (mailRunning && !dryRun) return mailRunning;
    const run = (async () => {
      const time = now();
      const accounts = loadMailAccounts(mailConfigPath);
      const current = state.read();

      if (!dryRun && current.mailCursor?.appleMaxRowId === null && !readMailHeaders) {
        const latest = readLatestAppleRowId
          ? readLatestAppleRowId()
          : readAppleMailLatestRowId(appleIndexPath);
        state.mutate((doc) => {
          doc.initializedAt ??= new Date(time).toISOString();
          doc.mailCursor = { appleMaxRowId: latest ?? 0 };
          doc.lastMailScanAt = new Date(time).toISOString();
        });
        return { bootstrapped: true, accounts: accounts.map((a) => a.account), matched: [], delivered: 0 };
      }

      const afterRowId = dryRun && Number.isFinite(lookbackMinutes)
        ? 0
        : Number(current.mailCursor?.appleMaxRowId ?? 0);
      const minReceivedSec = Number.isFinite(lookbackMinutes)
        ? Math.floor((time - lookbackMinutes * 60_000) / 1000)
        : Math.floor((time - 24 * 3600_000) / 1000);

      let rows = [];
      let nextAppleRowId = afterRowId;
      if (typeof readMailHeaders === 'function') {
        const fetched = await readMailHeaders({ accounts, afterRowId, minReceivedSec });
        rows = Array.isArray(fetched?.rows) ? fetched.rows : [];
        if (Number.isFinite(fetched?.maxRowId)) nextAppleRowId = fetched.maxRowId;
      } else {
        const apple = scanAppleMailHeaders({ accounts, indexPath: appleIndexPath, afterRowId, minReceivedSec });
        nextAppleRowId = Math.max(nextAppleRowId, apple.maxRowId ?? afterRowId);
        const tb = scanThunderbirdHeaders({ accounts, tbRoot, minReceivedMs: minReceivedSec * 1000 });
        rows = [...apple.rows, ...tb.rows];
      }

      const matched = [];
      let delivered = 0;
      for (const row of rows) {
        const classified = classifyEmailHeader(row);
        if (!classified.alert) {
          if (!dryRun) {
            state.mutate((doc) => {
              pruneState(doc, time);
              bumpSuppressed(doc, classified.reason);
            });
          }
          continue;
        }
        const key = `mail:${row.id}`;
        const text = formatMailAlertText(classified, row.receivedAtMs);
        const badge = classified.severity === 'critical' ? '重要アラート' : '重要メール';
        const title = `${badge}｜${classified.service}`;
        const outcome = await deliverAlert({
          key,
          category: classified.category,
          severity: classified.severity,
          speaker: classified.speaker,
          title,
          text,
          account: classified.account,
          service: classified.service,
          subject: classified.subject,
          receivedAtMs: row.receivedAtMs,
          dryRun,
        });
        matched.push({ id: row.id, ...classified, outcome });
        if (outcome.delivered) delivered += 1;
      }

      if (!dryRun) {
        state.mutate((doc) => {
          pruneState(doc, time);
          doc.initializedAt ??= new Date(time).toISOString();
          doc.mailCursor = { appleMaxRowId: Math.max(Number(doc.mailCursor?.appleMaxRowId ?? 0), nextAppleRowId) };
          doc.lastMailScanAt = new Date(time).toISOString();
          doc.stats.scannedMail += rows.length;
        });
      }
      return {
        bootstrapped: false,
        dryRun,
        scanned: rows.length,
        matched,
        delivered,
        accounts: accounts.map((a) => a.account),
      };
    })();
    if (dryRun) return run;
    mailRunning = run.finally(() => { mailRunning = null; });
    return mailRunning;
  }

  let vercelRunning = null;
  async function scanVercel({ dryRun = false } = {}) {
    if (vercelRunning && !dryRun) return vercelRunning;
    const run = (async () => {
      const time = now();
      const status = typeof readVercel === 'function'
        ? await readVercel()
        : await readVercelDeploymentStatus({ projectFile: vercelProjectFile, authFile: vercelAuthFile });

      if (!dryRun) {
        state.mutate((doc) => {
          doc.lastVercelScanAt = new Date(time).toISOString();
          doc.vercelStatus = {
            ...status,
            checkedAt: new Date(time).toISOString(),
            warningThreshold: cfg.vercelWarningDeployments,
            criticalThreshold: cfg.vercelCriticalDeployments,
          };
        });
      }

      if (status.status !== 'ok' || !Number.isFinite(status.deploymentCount)) {
        return { status, alerted: false };
      }

      const count = status.hasMore ? Math.max(status.deploymentCount, 100) : status.deploymentCount;
      let severity = null;
      let threshold = null;
      if (count >= cfg.vercelCriticalDeployments) {
        severity = 'critical';
        threshold = cfg.vercelCriticalDeployments;
      } else if (count >= cfg.vercelWarningDeployments) {
        severity = 'warning';
        threshold = cfg.vercelWarningDeployments;
      }
      if (!severity) return { status, alerted: false };

      const dayBucket = new Date(time + 9 * 3600_000).toISOString().slice(0, 10);
      const key = `vercel-storage:${status.projectName || 'hp'}:${severity}:${dayBucket}`;
      const text = formatVercelStorageAlertText({
        projectName: status.projectName || 'laaquantumfund',
        deploymentCount: status.hasMore ? `${count}+` : count,
        threshold,
        productionId: status.productionId,
      });
      const outcome = await deliverAlert({
        key,
        category: 'infra_quota',
        severity,
        speaker: 'laa-cto',
        title: `Vercel 容量監視｜${status.projectName || 'HP'}`,
        text,
        account: 'laafloralia-projects',
        service: 'Vercel',
        subject: `Deployment count ${count} (threshold ${threshold})`,
        receivedAtMs: time,
        dryRun,
      });
      return { status, alerted: Boolean(outcome.delivered), outcome };
    })();
    if (dryRun) return run;
    vercelRunning = run.finally(() => { vercelRunning = null; });
    return vercelRunning;
  }

  function statusView() {
    const doc = state.read();
    const accounts = loadMailAccounts(mailConfigPath);
    const recent = Array.isArray(doc.recentAlerts) ? doc.recentAlerts.slice(-20).reverse() : [];
    return {
      enabled: true,
      monitoredAccounts: accounts.map((a) => ({ account: a.account, source: a.source })),
      initializedAt: doc.initializedAt ?? null,
      lastMailScanAt: doc.lastMailScanAt ?? null,
      lastVercelScanAt: doc.lastVercelScanAt ?? null,
      vercel: doc.vercelStatus ?? null,
      unackedCount: recent.filter((a) => !a.ackedAt).length,
      recentAlerts: recent,
      stats: doc.stats ?? { scannedMail: 0, alerted: 0, suppressed: {} },
    };
  }

  function start(registerCleanup) {
    const mailInit = setTimeout(() => { scanMail().catch(() => {}); }, 15_000);
    mailInit.unref?.();
    const mailTimer = setInterval(() => { scanMail().catch(() => {}); }, 2 * 60_000);
    mailTimer.unref?.();

    const vercelInit = setTimeout(() => { scanVercel().catch(() => {}); }, 45_000);
    vercelInit.unref?.();
    const vercelTimer = setInterval(() => { scanVercel().catch(() => {}); }, 6 * 3600_000);
    vercelTimer.unref?.();

    const stop = () => {
      clearTimeout(mailInit);
      clearInterval(mailTimer);
      clearTimeout(vercelInit);
      clearInterval(vercelTimer);
    };
    registerCleanup?.(stop);
    return stop;
  }

  return {
    scanMail,
    scanVercel,
    acknowledge,
    status: statusView,
    start,
    file: state.file,
  };
}

// Sanitized Python-sensing projection reader for Bridge live mode.
// Python (`com.laa.supervisor-tick` -> `orch/sensing`) owns all Full-Disk-Access Apple Mail,
// Thunderbird, Vercel, GitHub, Cloudflare, Calendar, Campaigns, and App Ops polling + All Staff delivery.
// Bridge serves the sanitized projection (`personal-alerts-projection.json`) and delegates manual
// scans / acks to `personal_alert_watch.py` without running a duplicate TCC-blocked Node poller.
export function createPythonProjectionPersonalAlerts({
  projectionFile = DEFAULT_PYTHON_PROJECTION,
  pythonCli = DEFAULT_PYTHON_CLI,
  pythonBin = DEFAULT_PYTHON_BIN,
  staleAfterMs = PROJECTION_STALE_MS,
  stateDir = null,
  execFileImpl = execFileAsync,
  now = () => Date.now(),
  log = null,
} = {}) {
  function statusView() {
    if (!projectionFile || !existsSync(projectionFile)) {
      return {
        enabled: true,
        producer: 'python-sensing',
        degraded: true,
        reason: 'projection_missing',
        monitoredAccounts: [],
        initializedAt: null,
        lastMailScanAt: null,
        lastVercelScanAt: null,
        vercel: null,
        collectors: {},
        unackedCount: 0,
        recentAlerts: [],
        stats: { scannedMail: 0, alerted: 0, suppressed: {} },
      };
    }
    try {
      const doc = JSON.parse(readFileSync(projectionFile, 'utf8'));
      const updatedMs = Date.parse(doc?.updatedAt || '');
      const stale = !Number.isFinite(updatedMs) || (now() - updatedMs) > staleAfterMs;
      return {
        enabled: true,
        producer: 'python-sensing',
        ...doc,
        degraded: Boolean(doc?.degraded || stale),
        ...(stale ? { reason: 'projection_stale' } : {}),
      };
    } catch {
      return {
        enabled: true,
        producer: 'python-sensing',
        degraded: true,
        reason: 'projection_unreadable',
        monitoredAccounts: [],
        initializedAt: null,
        lastMailScanAt: null,
        lastVercelScanAt: null,
        vercel: null,
        collectors: {},
        unackedCount: 0,
        recentAlerts: [],
        stats: { scannedMail: 0, alerted: 0, suppressed: {} },
      };
    }
  }

  async function runCli(args, timeout = 30_000) {
    const fullArgs = [pythonCli, ...args, ...(stateDir ? ['--state-dir', stateDir] : []), '--json'];
    const { stdout } = await execFileImpl(pythonBin, fullArgs, { timeout, maxBuffer: 2 * 1024 * 1024 });
    return JSON.parse(String(stdout || '{}').trim() || '{}');
  }

  async function scanAll({ dryRun = false, includeVercel = true, lookbackMinutes = null } = {}) {
    const args = ['scan', '--force'];
    if (dryRun) args.push('--dry-run');
    if (includeVercel === false) args.push('--no-vercel');
    if (Number.isFinite(lookbackMinutes)) {
      args.push('--lookback-hours', String(Math.max(0.25, Number(lookbackMinutes) / 60)));
    }
    try {
      const res = await runCli(args, 35_000);
      return {
        producer: 'python-sensing',
        sources: res?.sources ?? {},
        delivered: Number(res?.delivered ?? 0),
        mail: res?.sources?.mail ?? null,
        vercel: res?.sources?.vercel ?? null,
        ...(dryRun && Array.isArray(res?.preview) ? { preview: res.preview } : {}),
      };
    } catch (error) {
      log?.({ level: 'warn', event: 'python_sensing_scan_failed', error: String(error?.message || error).slice(0, 120) });
      return { producer: 'python-sensing', error: 'scan_unavailable', sources: {}, delivered: 0 };
    }
  }

  async function acknowledge(alertId) {
    const clean = typeof alertId === 'string' ? alertId.trim() : '';
    if (!ALERT_ID_RE.test(clean)) return null;
    try {
      const res = await runCli(['ack', clean], 10_000);
      return res?.ok ? res.alert : null;
    } catch {
      return null;
    }
  }

  return {
    scanAll,
    scanMail: (opts) => scanAll({ ...opts, includeVercel: false }),
    scanVercel: (opts) => scanAll({ ...opts, includeVercel: true }),
    acknowledge,
    status: statusView,
    start: () => () => {},
    file: projectionFile,
  };
}
