"""Scheduled reports go to the LAA app's 定期実行 group, as the responsible staff member's message.

The job's `deliver: bot-chat:<profile>` names the staff member who reports; the run itself may
be code or any model. The report is written into 定期実行 (one of Monet's conversations, named by
~/.hermes/laa-groups.json through tui_gateway.laa_groups) as a note under that member's name (no AI
turn, the Conduit "just show it" form the app renders as a report card), and one push opens 定期実行.
A silent or NO_REPORT run writes nothing.

Repeated failures (hq/tools/RUNTIME.md "定期処理"): the first failure is shown; the second
identical one opens a fix (Linear, through laa-agent) and says so once; later identical failures
are silent until a run succeeds, which says it recovered. Every outcome is recorded for Monet's
daily digest; All Staff and the staff members' own chats never receive routine cards.
"""
from __future__ import annotations

import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import sys
import time
import unicodedata

STAFF = {'laa-monet': 'Monet', 'laa-cmo': 'Flora', 'laa-cfo': 'Morgan', 'laa-cpo': 'Kepler',
         'laa-cto': 'Ada', 'laa-clo': 'Solon', 'laa-cso': 'Talos', 'laa-design': 'Iris',
         'laa-researcher': 'Fermi', 'laa-reviewer': 'Veritas', 'laa-argus': 'Argus', 'laa-cro': 'Shannon'}
# laa-agent files Linear issues for these roles only.
FIX_ROLE = {'laa-monet': 'COS', 'laa-cmo': 'CMO', 'laa-cfo': 'CFO', 'laa-cpo': 'COS',
            'laa-cto': 'CTO', 'laa-clo': 'COS', 'laa-cso': 'CTO', 'laa-design': 'Monet',
            'laa-researcher': 'CIO', 'laa-reviewer': 'Monet', 'laa-argus': 'CIO', 'laa-cro': 'CIO'}
FAILURE_MARKS = ('[CRON_FAILURE]', '障害:', '障害：')
CODE = re.compile(r'\b([A-Za-z][A-Za-z0-9]*(?:_[A-Za-z0-9]+)+)\b')  # snake_case or UPPER_SNAKE reason codes
LAA_AGENT = Path.home() / '.local/bin/laa-agent'
BRIDGE_PREFS_PATH = Path(os.environ.get('LAA_BRIDGE_STATE_DIR') or (Path.home() / '.local/state/laa-bridge')) / 'notification-preferences.json'
MONET, ROUTINES = 'laa-monet', 'routines'
JST = dt.timezone(dt.timedelta(hours=9))
NIGHT_QUIET_HOURS_JST = (22, 7)


def _is_jst_night(epoch_s):
    """True during JST quiet hours (22:00-07:00), when non-failure routine pushes deliver passively."""
    try:
        hour = dt.datetime.fromtimestamp(float(epoch_s), tz=JST).hour
    except (OSError, OverflowError, ValueError, TypeError):
        return False
    start_h, end_h = NIGHT_QUIET_HOURS_JST
    return hour >= start_h or hour < end_h


def routine_push_level(prefs_path=None):
    """Read Bridge notification-preferences.json `kinds.routine` (default `alert` per 2026-12-13 directive;
    owner may set `quiet` or `off` at any time)."""
    target = Path(prefs_path) if prefs_path is not None else BRIDGE_PREFS_PATH
    try:
        doc = json.loads(target.read_text(encoding='utf-8'))
        kinds = doc.get('kinds') if isinstance(doc, dict) else None
        level = str(kinds.get('routine') or '').strip().lower() if isinstance(kinds, dict) else ''
        if level in ('alert', 'quiet', 'off'):
            return level
    except (OSError, ValueError, TypeError):
        pass
    return 'alert'

# Low-signal housekeeping routines suppressed from owner reports/pushes unless failing or recovering.
NOISY_JOB_PATTERNS = (
    re.compile(r'デイリーノート|daily[-_\s]?note|brain[-_\s]?daily', re.IGNORECASE),
    re.compile(r'会話の控え|session[-_\s]?ledger|work[-_\s]?followup', re.IGNORECASE),
    re.compile(r'既定モデル切替|インスピレーション自動収集', re.IGNORECASE),
)
# Signals that indicate actionable / important content even in short reports.
IMPORTANT_CONTENT_RE = re.compile(
    r'(障害|失敗|エラー|error|failed|exception|timeout|警告|アラート|期限|締切|当選|'
    r'読めなかった|確認不能|確認必要|要確認|要対応|未処理|更新あり|新着\s*[1-9]|'
    r'必要(?:な物|あり)|動く必要|直りました|修理|BUS-\d+|blocked|critical|urgent|'
    r'hortensia://drive\?|https://(?:www\.|[a-z0-9-]+\.)?laa-inc\.com(?:/|\b)|'
    r'動画.{0,12}(?:完成|納品|公開|共有)|(?:ホームページ|HP).{0,12}(?:更新|公開|完成))',
    re.IGNORECASE,
)
_DRIVE_FOLDER_URL_RE = re.compile(
    r'https?://drive\.google\.com/drive/(?:u/\d+/)?folders/([A-Za-z0-9_-]{8,128})(?:[/?#][^\s)\]>\"\'。、]*)?'
)
_DRIVE_FILE_URL_RE = re.compile(
    r'https?://(?:drive|docs)\.google\.com/(?:file/d/|document/d/|spreadsheets/d/|presentation/d/|open\?id=)([A-Za-z0-9_-]{8,128})(?:[/?#&][^\s)\]>\"\'。、]*)?'
)
DELIVERABLE_DIRECT_LINK_LINE_RE = re.compile(
    r'^(?:hortensia://drive\?\S+|https://(?:www\.|[a-z0-9-]+\.)?laa-inc\.com(?:/\S*)?)$',
    re.IGNORECASE,
)


def normalize_deliverable_drive_links(text):
    """Rewrite raw Google Drive/Docs web URLs into clickable Hortensia in-app Drive links."""
    raw = str(text or '')
    if 'google.com' not in raw:
        return raw
    out = _DRIVE_FOLDER_URL_RE.sub(r'hortensia://drive?account=workspace&id=\1&kind=folder', raw)
    out = _DRIVE_FILE_URL_RE.sub(r'hortensia://drive?account=workspace&id=\1&kind=file', out)
    return out
# Low-signal "nothing to report / all clear / housekeeping completed" statements.
NOOP_LINE_RE = re.compile(
    r'^(?:[-*・•]\s*)?(?:'
    r'no_report|\[silent\]|silent|no_reply|no\s+changes?|nothing\s+to\s+report|all\s+clear|ok\.?|'
    r'(?:特記事項|新着|変更|更新|問題|異常|該当|対象|要確認|未処理|エラー|障害|差分|漏れ)'
    r'(?:は)?(?:なし|ありません|0件|ゼロ)(?:です)?[。.]?|'
    r'(?:対応不要|確認不要|再チェック不要|報告不要|スキップ\s*ok|報告本文がありません)[。.]?|'
    r'(?:デイリーノート|daily\s*note).{0,30}(?:作成|更新|追記|保存|完了|問題なし|変更なし)[。.]?|'
    r'(?:自動反映スキップ|既にcommit[・/]push済み)(?:（[^）]*）)?[。.]?'
    r')$',
    re.IGNORECASE,
)
# Multi-clause healthy-zero noise detector (matches S90 owner_note precision while keeping mixed actionable summaries).
HEALTHY_NOISE_RE = re.compile(
    r'(?:異常なし|問題なし|変化なし|変更なし|差分なし|新規なし|該当なし|候補なし|対応不要|'
    r'すべて正常|全て正常|全件正常|正常稼働中|健全です|'
    r'(?<![0-9.,])0\s*件|ゼロ件|'
    r'\b(?:all\s+ok|no\s+(?:changes|issues|findings|anomalies|drift)|healthy)\b)',
    re.IGNORECASE,
)
ACTIONABLE_SIGNAL_RE = re.compile(
    r'(?:失敗(?!\s*[:：]?\s*(?:なし|0\s*件?(?![0-9])|ゼロ))|'
    r'障害(?!\s*[:：]?\s*(?:なし|0\s*件?(?![0-9])|ゼロ))|'
    r'エラー(?!\s*[:：]?\s*(?:なし|0\s*件?(?![0-9])|ゼロ))|'
    r'警告(?!\s*[:：]?\s*(?:なし|0\s*件?(?![0-9])|ゼロ))|'
    r'ドリフト(?!\s*[:：]?\s*(?:なし|0\s*件?(?![0-9])|ゼロ))|'
    r'要対応(?!\s*[:：]?\s*(?:なし|0\s*件?(?![0-9])|ゼロ))|'
    r'要確認(?!\s*[:：]?\s*(?:なし|0\s*件?(?![0-9])|ゼロ))|'
    r'要判断(?!\s*[:：]?\s*(?:なし|0\s*件?(?![0-9])|ゼロ))|'
    r'未解消(?!\s*[:：]?\s*(?:なし|0\s*件?(?![0-9])|ゼロ))|'
    r'異常(?!\s*[:：]?\s*(?:なし|0\s*件?(?![0-9])|ゼロ))|'
    r'問題(?!\s*[:：]?\s*(?:なし|0\s*件?(?![0-9])|ゼロ))|'
    r'期限|締切|当選|復旧|直りました|修理|BUS-\d+|'
    r'\b(?:critical|high|warning|error|failed|outage|degraded|blocked|urgent)\b|'
    r'hortensia://drive\?|https://(?:www\.|[a-z0-9-]+\.)?laa-inc\.com(?:/|\b))',
    re.IGNORECASE,
)
SCANNED_TOTAL_RE = re.compile(
    r'(?:対象|全|総|計|確認済み|点検済み|チェック済み|監視対象|スキャン対象|走査)\s*[0-9]+\s*件'
)
NONZERO_COUNT_RE = re.compile(
    r'(?<![0-9.,])[1-9][0-9]*\s*件'
    r'|\b[1-9][0-9]*\s+(?:new|findings?|alerts?|issues?|errors?|warnings?|failures?|updates?|candidates?|items?)\b',
    re.IGNORECASE,
)


def _is_healthy_only_summary(text):
    """True when a compact routine report states only healthy/zero-finding status without actionable counts or links."""
    norm = unicodedata.normalize('NFKC', str(text or '')).strip()
    if not norm:
        return True
    if ACTIONABLE_SIGNAL_RE.search(norm):
        return False
    without_totals = SCANNED_TOTAL_RE.sub(' ', norm)
    if NONZERO_COUNT_RE.search(without_totals):
        return False
    return bool(HEALTHY_NOISE_RE.search(norm))
BOILERPLATE_LINE_RE = re.compile(
    r'^(?:以上(?:です)?[。.]?|ご確認(?:を)?お願いします[。.]?|よろしくお願いします[。.]?|'
    r'以下(?:が|のとおり).{0,24}[：:。.]?|詳細(?:は|については).{0,40}(?:参照|確認)[。.]?)$'
)
TABLE_SEP_RE = re.compile(r'^\|?(?:\s*:?-{2,}:?\s*\|)+\s*:?-{2,}:?\s*\|?$')
RULE_LINE_RE = re.compile(r'^[-=*_─━]{3,}\s*$')
REDUNDANT_NAME_PREFIXES = (
    'Monet｜', 'Euler｜', 'Merlin｜', 'Ada｜', 'Morgan｜', 'Shannon｜', 'Sherlock｜', 'Talos｜', 'Argus｜', 'Veritas｜',
    'Monet:', 'Euler:', 'Merlin:', 'Ada:', 'Morgan:', 'Shannon:', 'Sherlock:', 'Talos:', 'Argus:', 'Veritas:',
    '現職業務｜', 'Studio｜', 'キャンペーン・助成金｜', 'LAA完成 v2｜',
)
SCHEDULE_SUFFIX_RE = re.compile(
    r'[（(](?:毎日[^）)]*|毎時[^）)]*|毎週[^）)]*|毎月[^）)]*|[月火水木金土日・、]+[\d:〜～\-]+|'
    r'第\d+[月火水木金土日][^）)]*|\d+[〜～\-]\d+日[^）)]*|直接実行|全repo[^）)]*)[）)]\s*$'
)
RELAY_REFUSAL_RE = re.compile(
    r'(?:この予約送信(?:で実行できるの|はアプリ内での回答のみ)|この中継はアプリ内の返信専用|'
    r'新たな並列調査(?:の起動)?[^\n。]*?(?:行っていません|実行していません))'
)
RELEASE_NOTICE_TITLES = frozenset({'配信確認'})
RELEASE_NOTICE_KEY_PREFIXES = ('release:', 'laa-owner-note:release:')


def is_relay_refusal_boilerplate(content):
    raw = str(content or '').strip()
    return bool(raw and RELAY_REFUSAL_RE.search(raw))


def is_release_archive_note(title, key=''):
    clean_title = str(title or '').strip()
    clean_key = str(key or '').strip()
    return clean_title in RELEASE_NOTICE_TITLES or clean_key.startswith(RELEASE_NOTICE_KEY_PREFIXES)


def clean_job_name(raw):
    """Concise display name without redundant staff prefixes or schedule suffixes."""
    text = ' '.join(str(raw or '').split()).strip()
    for prefix in REDUNDANT_NAME_PREFIXES:
        if text.startswith(prefix):
            text = text[len(prefix):].strip()
            break
    text = SCHEDULE_SUFFIX_RE.sub('', text).strip()
    return text or ' '.join(str(raw or '').split()).strip()


def _is_noisy_job(job):
    haystack = f"{job.get('id', '')} {job.get('name', '')}"
    return any(pat.search(haystack) for pat in NOISY_JOB_PATTERNS)


def is_important_routine_report(job, content, *, for_failure=False):
    """Filter routine reports to important/actionable updates only (failures always pass)."""
    if for_failure or failure_signature(content, for_failure) is not None:
        return True
    raw = normalize_deliverable_drive_links(content).strip()
    if not raw or raw == 'NO_REPORT':
        return False
    if _is_noisy_job(job):
        return False
    if is_relay_refusal_boilerplate(raw):
        return False
    lines = [line.strip() for line in raw.splitlines() if line.strip() and not RULE_LINE_RE.match(line.strip())
             and not TABLE_SEP_RE.match(line.strip())]
    if not lines:
        return False
    # Suppress single/short-paragraph healthy all-clear zero-finding summaries (e.g. 点検済み12件、異常なし、エラー0件)
    # BEFORE IMPORTANT_CONTENT_RE so negated counts like "エラー0件" never bypass healthy-noise filtering.
    if len(lines) <= 3 and _is_healthy_only_summary('\n'.join(lines)):
        return False
    if IMPORTANT_CONTENT_RE.search(raw):
        return True
    # Suppress when every substantive line is a no-op / all-clear / boilerplate message.
    meaningful = []
    for line in lines:
        plain = re.sub(r'^[#>*\-\s•・]+', '', line).strip()
        plain = re.sub(r'\*\*([^*]+)\*\*', r'\1', plain).strip()
        if not plain or BOILERPLATE_LINE_RE.match(plain) or NOOP_LINE_RE.match(plain) or _is_healthy_only_summary(plain):
            continue
        meaningful.append(plain)
    return bool(meaningful)


def format_concise_report(content, *, max_lines=6, max_chars=420):
    """Keep only essential content lines in a compact format suitable for chat cards & pushes."""
    raw = normalize_deliverable_drive_links(content).strip()
    if not raw:
        return ''
    out = []
    total_chars = 0
    truncated = False
    for raw_line in raw.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        if line.startswith(('@image:', '@file:', 'MEDIA:')):
            out.append(line)
            continue
        if RULE_LINE_RE.match(line) or TABLE_SEP_RE.match(line):
            continue
        # Flatten Markdown table rows into compact bullet text.
        if line.startswith('|') and line.endswith('|') and line.count('|') >= 2:
            cells = [c.strip() for c in line.strip('|').split('|') if c.strip()]
            if not cells:
                continue
            # Skip table header rows like 期限 | 残日数 | 分類
            if len(cells) >= 3 and any(h in cells[0] for h in ('期限', '項目', '対象', '日付', '名前')):
                continue
            line = '・' + ' / '.join(cells[:4])
        # Strip heavy Markdown heading prefixes & generic headings.
        heading_match = re.match(r'^#{1,6}\s+(.+)$', line)
        if heading_match:
            heading = heading_match.group(1).strip()
            if heading in ('概要', '詳細', 'まとめ', 'サマリー', 'Summary', 'Details'):
                continue
            line = heading
        # Drop pure boilerplate closings.
        plain_check = re.sub(r'\*\*([^*]+)\*\*', r'\1', line).strip()
        if BOILERPLATE_LINE_RE.match(plain_check):
            continue
        # Skip generic bare URL lines when we already have a description line above,
        # while always preserving clickable LAA deliverable links (Drive / HP).
        if re.match(r'^https?://\S+$', line) and not DELIVERABLE_DIRECT_LINK_LINE_RE.match(line) and out:
            continue
        if len(out) >= max_lines or total_chars + len(line) > max_chars:
            if not out:
                out.append(line[:max_chars - 1].rstrip() + '…')
            else:
                truncated = True
            break
        out.append(line)
        total_chars += len(line) + 1
    if not out:
        return raw[:max_chars]
    result = '\n'.join(out)
    if truncated and not result.endswith('…'):
        result = result.rstrip() + '…'
    return result


def handles(profile):
    return profile in STAFF


def quiets(job_id, *, for_failure=False):
    """The staff chat's push replaces the run's, even from a different profile.
    Also silences non-failure local/housekeeping cron runs so noisy jobs like daily-note
    creation never spam owner notifications."""
    try:
        from hermes_constants import get_hermes_home
        home = Path(get_hermes_home())
        jobs = json.loads((home / 'cron/jobs.json').read_text(encoding='utf-8'))
        jobs = jobs.get('jobs', []) if isinstance(jobs, dict) else jobs
        for job in jobs:
            if not isinstance(job, dict) or job.get('id') != job_id:
                continue
            targets = (job.get('failure_deliver') if for_failure else None) or job.get('deliver', '')
            targets = targets if isinstance(targets, (list, tuple)) else str(targets).split(',')
            normalized = [str(target).strip() for target in targets if str(target).strip()]
            if any(t.startswith('bot-chat:') and handles(t.partition(':')[2]) for t in normalized):
                return True
            if not for_failure:
                if _is_noisy_job(job):
                    return True
                if normalized and all(t == 'local' for t in normalized):
                    return True
            return False
    except (OSError, ValueError, TypeError):
        pass
    return False


def failure_signature(content, for_failure=False):
    """None for a normal report, else a stable key for "the same failure again"."""
    lines = [line.strip() for line in str(content or '').strip().splitlines() if line.strip()]
    first = lines[0] if lines else ''
    if not for_failure and not first.startswith(FAILURE_MARKS):
        return None
    if first == '[CRON_FAILURE]':
        first = lines[1] if len(lines) > 1 else first
    code = CODE.search(first) or CODE.search(' '.join(lines[:3]))
    if code:
        return code.group(1)
    return re.sub(r'[\d:./-]+', '#', first)[:160]


def _db(path):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    db = sqlite3.connect(path, timeout=20)
    db.execute('CREATE TABLE IF NOT EXISTS notifications (event_id TEXT PRIMARY KEY, sent_at REAL)')
    db.execute('CREATE TABLE IF NOT EXISTS routine_failures (job_key TEXT PRIMARY KEY, signature TEXT, '
               'count INTEGER, fix_ref TEXT, first_at REAL, last_at REAL)')
    db.execute('CREATE TABLE IF NOT EXISTS routine_reports (event_id TEXT PRIMARY KEY, profile TEXT, job_id TEXT, '
               'job_name TEXT, execution_id TEXT, outcome TEXT, signature TEXT, fix_ref TEXT, at REAL)')
    return db


def open_fix(profile, job, signature, content):
    """A Linear Todo for the responsible staff; the report says where the fix lives."""
    title = f"定期実行の修理: {job.get('name') or job['id']}（{signature}）"[:120]
    summary = (f"目的: 定期実行「{job.get('name') or job['id']}」（{profile} / {job['id']}）が同じ障害で2回続けて止まった。\n"
               f"次の一手: 原因を直し、次の回が通ることを実行記録で確かめる。\n完了条件: 同じjobの回が成功する。\n\n"
               f"直近の報告（先頭、秘匿処理済み）:\n{str(content)[:300]}")
    try:
        done = subprocess.run([str(LAA_AGENT), 'request', '--title', title, '--summary', summary,
                               '--role', FIX_ROLE.get(profile, 'COS'), '--from', f"routine:{job['id']}"],
                              capture_output=True, text=True, timeout=60)
        found = re.search(r'\b[A-Z]{2,6}-\d+\b', done.stdout + done.stderr)
        return found.group(0) if done.returncode == 0 and found else None
    except (OSError, subprocess.TimeoutExpired):
        return None


def compose(job, content, profile, db, *, for_failure, now, fix):
    """(text to show or None for silence, outcome, signature, fix_ref) under the repeat rule."""
    key = f"{profile}:{job['id']}"
    signature = failure_signature(content, for_failure)
    row = db.execute('SELECT signature, count, fix_ref FROM routine_failures WHERE job_key=?', (key,)).fetchone()
    if signature is None:
        db.execute('DELETE FROM routine_failures WHERE job_key=?', (key,))
        if row and row[1] >= 2:
            concise = format_concise_report(content)
            return f"直りました{('（' + row[2] + '）') if row[2] else ''}。\n\n{concise}", 'recovered', None, row[2]
        if not is_important_routine_report(job, content, for_failure=False):
            return None, 'filtered', None, None
        return format_concise_report(content), 'shown', None, None
    count = row[1] + 1 if row and row[0] == signature else 1
    fix_ref = row[2] if row and row[0] == signature else None
    if count == 2:
        fix_ref = fix(profile, job, signature, content)
    db.execute('INSERT OR REPLACE INTO routine_failures VALUES (?,?,?,?,COALESCE((SELECT first_at FROM routine_failures '
               'WHERE job_key=? AND signature=?),?),?)', (key, signature, count, fix_ref, key, signature, now, now))
    if count == 1:
        return format_concise_report(content), 'failure', signature, None
    if count == 2:
        where = f"タスク {fix_ref}" if fix_ref else 'タスクへの登録に失敗、実行記録に残しています'
        first = next((line for line in str(content).splitlines() if line.strip() and line.strip() != '[CRON_FAILURE]'), '')
        return (f"同じ障害が2回続いたため、修理に回しました（{where}）。直るまでこの件は報告せず、直ったらお知らせします。\n\n{first}",
                'fix_opened', signature, fix_ref)
    return None, 'suppressed', signature, fix_ref


NOTE_WAIT_S, NOTE_RETRY_S = 60.0, 5.0


def routines_chat():
    """定期実行's conversation, made on first use. Fails closed: a report never lands in another chat."""
    from tui_gateway import laa_groups
    return laa_groups.routines_conversation()


def write_group_note(home, text, key, speaker, for_failure=False, *, chat_of=routines_chat, notes=None,
                     sleep=time.sleep, clock=time.monotonic):
    """Append once to 定期実行 (Monet's `home`) as `speaker`'s report; the same lease fence as other notes."""
    if notes is None:
        from . import cron_note_compat as notes

    home = Path(home)
    metadata = {'completion_note': [key], 'conduit_cron_report': True, 'speaker': speaker, 'laa_group': ROUTINES}
    if for_failure:
        metadata['notification_category'] = 'diagnostic'
    deadline = clock() + NOTE_WAIT_S
    while True:
        try:
            chat = chat_of()
            if not chat:
                raise LookupError('no 定期実行 conversation')
            return notes.write_staff_note(home, chat, key, text, metadata)
        except (LookupError, ValueError):
            raise
        except Exception:  # noqa: BLE001 - a running turn or a busy database; retried until the wait is up
            if clock() + NOTE_RETRY_S > deadline:
                raise
        sleep(NOTE_RETRY_S)


NOTIFY_SHADOW_LOG = Path.home() / '.local/state/laa-jev/notify-compress-shadow.jsonl'
JEV_ROOT = '/Users/laa/dev/laa-jev'


def shadow_notify_compress(*, for_failure=False, decider=None, log_path=None, now=time.time):
    """Advisory D1 notify-compress shadow record, parity with the HQ owner-note shadow.

    Synthetic features only (kind/age/severity; never the report text, job name or profile).
    Record-only (d1-purposes.json `notify-compress`: mode shadow, mayGate false): the result is
    appended to the shadow log and never read back, so delivered text and pushes are unchanged.
    """
    events = [{'kind': 'routine', 'age': 0, 'severity': 1 if for_failure else 0}]
    try:
        if JEV_ROOT not in sys.path:
            sys.path.insert(0, JEV_ROOT)
        from d1_harness.checkpoints import compress_notify
        cp = compress_notify(events, decider=decider)
        entry = {'at': int(now()), 'purpose': cp.purpose, 'mode': cp.mode, 'mayGate': cp.may_gate,
                 'kind': 'routine', 'suggestion': (cp.suggestions or {}).get('grouping'), 'reason': cp.reason,
                 'origin': 'bridge-routine'}
    except Exception as exc:  # noqa: BLE001 - a shadow never blocks delivery
        entry = {'at': int(now()), 'purpose': 'notify-compress', 'mode': 'shadow', 'mayGate': False,
                 'kind': 'routine', 'suggestion': None, 'reason': type(exc).__name__, 'origin': 'bridge-routine'}
    # Whatever the checkpoint says, the record stays a shadow.
    entry['mode'], entry['mayGate'] = 'shadow', False
    try:
        path = Path(log_path) if log_path is not None else NOTIFY_SHADOW_LOG
        path.parent.mkdir(parents=True, exist_ok=True)
        with path.open('a', encoding='utf-8') as fh:
            fh.write(json.dumps(entry, ensure_ascii=False) + '\n')
    except OSError:
        pass
    return entry


def store_report(job, content, profile, *, write_note, send, receipt_path, muted=False,
                 push_enabled=True, push_level=None, for_failure=False, fix=open_fix, now=time.time, shadow=None):
    """Show one run's report in 定期実行 once, as the staff member's; retries never duplicate it.

    `push_enabled=False` (or `push_level='off'`) records the card quietly in 定期実行 without emitting
    an iPhone push (`notification_status: 'archive_only'`). `push_level='quiet'` passes
    `level='passive'` so iOS delivers passively without banner/sound. `shadow` (optional) records
    the notify-compress shadow for a first delivery; its result and any error are ignored."""
    if not handles(profile):
        raise ValueError('unsupported routine owner')
    execution = job.get('execution_id')
    if not execution:
        raise ValueError('a stable scheduled execution id is required')
    identity = f"{profile}:{job['id']}:{execution}"
    event_id = 'routine:' + hashlib.sha256(identity.encode()).hexdigest()
    with _db(receipt_path) as db:
        db.execute('BEGIN IMMEDIATE')
        done = db.execute('SELECT outcome, fix_ref FROM routine_reports WHERE event_id=?', (event_id,)).fetchone()
        if done is None:
            text, outcome, signature, fix_ref = compose(job, content, profile, db, for_failure=for_failure,
                                                        now=now(), fix=fix)
            db.execute('INSERT INTO routine_reports VALUES (?,?,?,?,?,?,?,?,?)',
                       (event_id, profile, str(job['id']), str(job.get('name') or job['id']), str(execution),
                        outcome, signature, fix_ref, now()))
        else:
            # A retried run re-shows the decided text, never re-decides the repeat rule.
            outcome, fix_ref = done
            text = None if outcome in ('suppressed', 'filtered') else format_concise_report(content)
        receipt = {'status': 'suppressed' if text is None else 'shown', 'destination': 'bot-chat:' + profile,
                   'event_id': event_id, 'delivery_id': identity, 'outcome': outcome, 'fix_ref': fix_ref}
        if text is None:
            job['_notification_all_targets_suppressed'] = True
            job.setdefault('_bot_chat_delivery_receipts', {})['bot-chat:' + profile] = receipt
            return receipt
        chat = write_note(text, f"conduit-cron:{job['id']}:{execution}")
        previous = db.execute('SELECT sent_at FROM notifications WHERE event_id=?', (event_id,)).fetchone()
        if previous is None and shadow is not None:
            try:
                shadow(for_failure=for_failure)
            except Exception:  # noqa: BLE001 - record-only; never alters or blocks the delivery
                pass
        resolved_level = str(push_level or '').strip().lower()
        should_push = (not muted) and bool(push_enabled) and resolved_level != 'off'
        if previous is None:
            if should_push:
                job_title = clean_job_name(job.get('name') or job['id'])
                payload = {'event_id': event_id, 'profile': MONET, 'speaker': profile, 'session_id': chat,
                           'title': f"{STAFF[profile]} · {job_title}",
                           'headline': job_title,
                           'body': text[:360]}
                is_failure_outcome = bool(for_failure or outcome in ('failure', 'fix_opened'))
                if resolved_level == 'quiet' or (not is_failure_outcome and _is_jst_night(now())):
                    payload['level'] = 'passive'
                send(payload)
            db.execute('INSERT INTO notifications VALUES (?,?)', (event_id, now() if should_push else None))
            sent_at = now() if should_push else None
        else:
            sent_at = previous[0]
    if sent_at is not None:
        receipt['notification_status'] = 'accepted'
    elif muted:
        receipt['notification_status'] = 'muted'
    else:
        receipt['notification_status'] = 'archive_only'
    receipt['session_id'] = chat
    job.setdefault('_bot_chat_delivery_receipts', {})['bot-chat:' + profile] = receipt
    return receipt


def digest(receipt_path, since):
    """Per staff: runs, open failures and fixes since `since` (Monet's one line per staff)."""
    try:
        db = sqlite3.connect(f'file:{receipt_path}?mode=ro', uri=True, timeout=5)
    except sqlite3.Error:
        return None
    try:
        rows = db.execute('SELECT profile, outcome, job_name, fix_ref FROM routine_reports WHERE at>=? ORDER BY at',
                          (since,)).fetchall()
        open_rows = db.execute('SELECT job_key, signature, count, fix_ref FROM routine_failures').fetchall()
    except sqlite3.Error:
        return None
    finally:
        db.close()
    staff = {}
    for profile, outcome, name, fix_ref in rows:
        entry = staff.setdefault(profile, {'name': STAFF.get(profile, profile), 'runs': 0, 'failures': [], 'fixes': []})
        entry['runs'] += 1
    for job_key, signature, count, fix_ref in open_rows:
        profile = job_key.split(':', 1)[0]
        entry = staff.setdefault(profile, {'name': STAFF.get(profile, profile), 'runs': 0, 'failures': [], 'fixes': []})
        (entry['fixes'] if count >= 2 else entry['failures']).append({'job': job_key.split(':', 1)[1],
                                                                        'signature': signature, 'fix': fix_ref})
    return staff


WORK_RUNS = Path.home() / '.local/state/laa-dots-jobs/run'


def record_work_run(home, job, *, runs=WORK_RUNS, now=time.time):
    """A code job that ran a Work conversation: add that conversation's verified model to the run's
    usage audit, so the run record names the model that did the work (the Hermes side used none)."""
    path = Path(runs) / f"{job.get('id')}.json"
    try:
        run = json.loads(path.read_text(encoding='utf-8'))
    except (OSError, ValueError):
        return None
    execution = job.get('execution_id')
    if not execution or run.get('execution_id') or now() - float(run.get('at') or 0) > 900:
        return None
    line = {'ts': time.strftime('%Y-%m-%dT%H:%M:%S', time.gmtime(now())) + 'Z', 'job_id': job['id'],
            'execution_id': execution, 'model': run.get('model'), 'provider': run.get('provider'),
            'reasoning_effort': run.get('effort'), 'route_reason': 'work_conversation',
            'work_request': run.get('requestId'), 'work_session': run.get('sessionId'),
            'runtime_verified': bool(run.get('verified')), 'deliver_target': job.get('deliver'), 'error': None}
    audit = Path(home) / 'cron' / 'usage_audit.jsonl'
    with audit.open('a', encoding='utf-8') as out:
        out.write(json.dumps(line, ensure_ascii=False) + '\n')
    path.write_text(json.dumps({**run, 'execution_id': execution}, ensure_ascii=False), encoding='utf-8')
    return line


def _is_transient_push_error(exc, client_mod=None):
    relay_rejected = getattr(client_mod, 'RelayRejected', None) if client_mod is not None else None
    if relay_rejected is not None and isinstance(exc, relay_rejected):
        status = getattr(exc, 'status', None)
        return status is None or int(status) >= 500
    return isinstance(exc, (TimeoutError, OSError))


def _deliver_push_with_retry(client_mod, outgoing, *, max_attempts=3, sleep=time.sleep):
    """Send a push with bounded transient retry (e.g. APNs 502 timeout) and enqueue fallback."""
    last_err = None
    for attempt in range(max(1, int(max_attempts))):
        try:
            client_mod.send_now(outgoing)
            return True
        except Exception as exc:  # noqa: BLE001
            last_err = exc
            if not _is_transient_push_error(exc, client_mod):
                raise
            if attempt + 1 < max_attempts:
                sleep(1.5 * (attempt + 1))
    enqueue = getattr(client_mod, 'enqueue', None)
    if callable(enqueue):
        try:
            if enqueue(outgoing):
                return True
        except Exception:  # noqa: BLE001
            pass
    if last_err is not None:
        raise last_err
    return False


def _send_routines_push_via_plugin(home, event, *, sleep=time.sleep):
    from hermes_constants import set_hermes_home_override, reset_hermes_home_override
    from . import client
    from .events import push_event, plain_text

    speaker = event.get('speaker') or MONET
    token = set_hermes_home_override(str(home))
    try:
        level = 'passive' if event.get('level') == 'passive' else None
        outgoing = push_event(
            'response.ready',
            identifier=event['event_id'],
            session_id=event['session_id'],
            profile=MONET,
            profile_name=STAFF.get(speaker, STAFF[MONET]),
            title=event['title'],
            headline=event.get('headline') or '',
            title_label='response.ready',
            session_title='定期実行',
            body=plain_text(event['body']),
            level=level,
        )
        if hasattr(client, 'paired_devices') and hasattr(client, 'for_device'):
            targets = client.paired_devices()
            if not targets:
                raise RuntimeError('This Hermes profile is not paired with Conduit.')
            delivered_any = False
            last_err = None
            for device, _state in targets:
                try:
                    with client.for_device(device):
                        _deliver_push_with_retry(client, outgoing, sleep=sleep)
                    delivered_any = True
                except Exception as exc:  # noqa: BLE001
                    last_err = exc
            if not delivered_any and last_err is not None:
                raise last_err
        else:
            _deliver_push_with_retry(client, outgoing, sleep=sleep)
    finally:
        reset_hermes_home_override(token)


def send_routines_group_push(title, body, *, key, speaker=MONET, session_id, for_failure=False,
                             push_level=None, prefs_path=None, home=None, receipt_path=None,
                             now=time.time, send=None):
    """Push an owner_note written to `定期実行` (`--group routines`) under the same preference/quiet rules."""
    if is_release_archive_note(title, key):
        return {'status': 'skipped', 'reason': 'release_archive_only'}
    resolved_speaker = speaker if speaker in STAFF else MONET
    clean_title = clean_job_name(title or '定期実行')
    if not is_important_routine_report({'id': str(key or ''), 'name': clean_title}, body, for_failure=for_failure):
        return {'status': 'skipped', 'reason': 'filtered'}
    resolved_level = str(push_level or routine_push_level(prefs_path)).strip().lower()
    if resolved_level == 'off':
        return {'status': 'skipped', 'reason': 'archive_only'}
    concise = format_concise_report(body)
    if not concise:
        return {'status': 'skipped', 'reason': 'empty'}
    event_id = 'routine-note:' + hashlib.sha256(f"{resolved_speaker}:{key or concise}".encode()).hexdigest()
    target_home = Path(home) if home is not None else (Path.home() / '.hermes/profiles' / MONET)
    resolved_receipt = (
        Path(receipt_path)
        if receipt_path is not None
        else ((target_home.parent.parent / 'conduit-routine-notifications.db') if send is None else None)
    )
    if resolved_receipt is not None:
        with _db(resolved_receipt) as db:
            db.execute('BEGIN IMMEDIATE')
            if db.execute('SELECT 1 FROM notifications WHERE event_id=?', (event_id,)).fetchone() is not None:
                return {'status': 'skipped', 'reason': 'duplicate', 'event_id': event_id}
    payload = {
        'event_id': event_id,
        'profile': MONET,
        'speaker': resolved_speaker,
        'session_id': session_id,
        'title': f"{STAFF[resolved_speaker]} · {clean_title}",
        'headline': clean_title,
        'body': concise[:360],
    }
    if resolved_level == 'quiet' or (not for_failure and _is_jst_night(now())):
        payload['level'] = 'passive'
    if send is not None:
        send(payload)
    else:
        _send_routines_push_via_plugin(target_home, payload)
    if resolved_receipt is not None:
        with _db(resolved_receipt) as db:
            db.execute('BEGIN IMMEDIATE')
            db.execute('INSERT OR IGNORE INTO notifications VALUES (?,?)', (event_id, now()))
    return {'status': 'accepted', 'event_id': event_id, 'level': payload.get('level') or 'alert'}


def show(job, content, profile, *, for_failure=False):
    """Plugin entry: fail visibly rather than fall back into another chat (定期実行 only)."""
    try:
        if not __package__:  # Standalone Work CLI; use the installed overlay.
            from conduit_push import routine_delivery
            return routine_delivery.show(job, content, profile, for_failure=for_failure)
        from hermes_constants import get_hermes_home
        from . import cron_runs, cron_bot_chat
        from .cron_store import CronStore
        try:
            record_work_run(get_hermes_home(), job)
        except Exception:
            pass  # the model line is evidence, never a reason to drop the report
        if cron_runs.is_silent(content) or str(content).strip() == 'NO_REPORT':
            job['_notification_all_targets_suppressed'] = True
            return None
        redact = getattr(cron_bot_chat._delivery_module(), '_redact_cron_payload', None)
        if not callable(redact):
            raise RuntimeError('Hermes redaction is unavailable')
        # Redacted once, before the note, the push body and the Linear fix summary all read it.
        content = redact(str(content), 'routine report')
        view = {**job, 'name': redact(str(job.get('name') or job['id']), 'job name')}
        running = Path(get_hermes_home())
        home = cron_bot_chat._target_home(MONET)  # 定期実行 is one of Monet's conversations
        root = home.parent.parent if home.parent.name == 'profiles' else home

        def write_note(text, key):
            # Concise routine name leads the card's title under the responsible staff member.
            titled = {**view, 'name': f"{STAFF[profile]} · {clean_job_name(view['name'])}"}
            return write_group_note(home, cron_bot_chat.note_text(titled, text), key, profile, for_failure)

        def send(event):
            # Monet's pairing(s), so the tap opens 定期実行 (the app opens a group by its conversation id).
            _send_routines_push_via_plugin(home, event)

        push_level = routine_push_level()
        store_report(view, content, profile, write_note=write_note, send=send,
                     receipt_path=root / 'conduit-routine-notifications.db',
                     muted=CronStore(running).is_muted(job['id']),
                     push_enabled=(push_level in ('alert', 'quiet')),
                     push_level=push_level,
                     for_failure=for_failure,
                     shadow=shadow_notify_compress if os.environ.get('LAA_ROUTINE_NOTIFY_SHADOW', '1') != '0' else None)
        for key in ('_bot_chat_delivery_receipts', '_notification_all_targets_suppressed'):
            if key in view:
                job[key] = view[key]
        return None
    except Exception as error:
        return f'routine delivery to bot-chat:{profile} failed: {type(error).__name__}: {str(error)[:200]}'


def bootstrap():
    """CLI uses the installed dependency environment and pairing, never copies secrets."""
    src = Path.home() / '.local/share/hermes-agent'
    sys.path.insert(0, str(src))
    sys._hermes_pin_default_home = True
    os.environ['HERMES_HOME'] = str(Path.home() / '.hermes/profiles/laa-monet')
    from pm.environments import activate_dependencies
    activate_dependencies(src)
    sys.path.insert(1, str(Path.home() / '.hermes/plugins'))


def scan_work(jobs_path, state_path, profile='laa-cto'):
    """Read Work's durable completed runs, including runs auto-archived before polling."""
    state_path = Path(state_path)
    state_path.parent.mkdir(parents=True, exist_ok=True)
    if not state_path.exists():
        state_path.write_text(json.dumps({'since': time.time()}))
    state = json.loads(state_path.read_text())
    since = state['since']
    document = json.loads(Path(jobs_path).read_text())
    jobs = document.values() if isinstance(document, dict) else document
    from datetime import datetime
    failures = []
    for job in jobs:
        for run in job.get('runs', []):
            if run.get('status') not in ('succeeded', 'failed') or not run.get('endedAt'):
                continue
            if datetime.fromisoformat(run['endedAt'].replace('Z', '+00:00')).timestamp() < since:
                continue
            records = state.setdefault('runs', {})
            if records.get(run['id'], {}).get('delivered'):
                continue
            records.setdefault(run['id'], {'name': job['name']})
            request = {'id': 'work-' + job['id'], 'name': records[run['id']]['name'], 'execution_id': run['id'],
                       'routine_runner': 'work'}
            error = show(request, run.get('output') or run.get('error') or '報告本文がありません。', profile,
                         for_failure=run.get('status') == 'failed')
            if error:
                failures.append({'run': run['id'], 'error': error})
            else:
                records[run['id']]['delivered'] = True
            temporary = state_path.with_suffix('.tmp')
            temporary.write_text(json.dumps(state))
            temporary.replace(state_path)
    return {'errors': failures}


if __name__ == '__main__':
    bootstrap()
    if len(sys.argv) > 1 and sys.argv[1] == 'scan-work':
        result = scan_work(sys.argv[2], sys.argv[3], *(sys.argv[4:5]))
    elif len(sys.argv) > 1 and sys.argv[1] == 'digest':
        result = digest(Path.home() / '.hermes/conduit-routine-notifications.db', float(sys.argv[2]))
    else:
        request = json.load(sys.stdin)
        error = show(request['job'], request['content'], request['profile'])
        result = {'error': error, 'receipt': request['job'].get('_bot_chat_delivery_receipts')}
    print(json.dumps(result, ensure_ascii=False))
