// Local, synthetic Today (Plan) UI fixture for Schedule D and Routine D captures.
// Never reads personal calendars, owner habits, or private data (public repository).
import { createLaneFixtureServer, listenLaneFixture } from '../../bridge/src/lane/fixture.mjs';

const send = (res, status, data, headers = {}) => {
  res.writeHead(status, { 'Content-Type': 'application/json', ...headers });
  res.end(JSON.stringify({ data, requestId: 'today-fixture' }));
};

const pad2 = (n) => String(n).padStart(2, '0');

const localDateParts = (offsetDays = 0) => {
  const date = new Date();
  date.setDate(date.getDate() + offsetDays);
  const year = date.getFullYear();
  const month = pad2(date.getMonth() + 1);
  const day = pad2(date.getDate());
  const tzMinutes = -date.getTimezoneOffset();
  const sign = tzMinutes >= 0 ? '+' : '-';
  const absTz = Math.abs(tzMinutes);
  const tz = `${sign}${pad2(Math.floor(absTz / 60))}:${pad2(absTz % 60)}`;
  return { isoDate: `${year}-${month}-${day}`, tz };
};

const localISO = (hour, minute, offsetDays = 0) => {
  const { isoDate, tz } = localDateParts(offsetDays);
  return `${isoDate}T${pad2(hour)}:${pad2(minute)}:00${tz}`;
};

// Synthetic calendars matching SPEC.md section C harmonisation examples (including neutral grey).
const CALENDARS = [
  { id: 'cal-work', title: '仕事', color: '#039BE5', selected: true, writable: true },
  { id: 'cal-home', title: '個人', color: '#33B679', selected: true, writable: true },
  { id: 'cal-family', title: '家族', color: '#E67C73', selected: true, writable: true },
  { id: 'cal-study', title: '学習', color: '#8E24AA', selected: true, writable: true },
  { id: 'cal-health', title: '健康', color: '#F6BF26', selected: true, writable: true },
  { id: 'cal-memo', title: 'メモ', color: '#616161', selected: true, writable: true },
];

const buildScheduleEvents = () => {
  const today = localDateParts(0).isoDate;
  const tomorrow = localDateParts(1).isoDate;
  return [
    {
      id: 'ev-allday-1',
      title: '年末の締め切り週',
      start: today,
      end: tomorrow,
      allDay: true,
      location: null,
      calendarId: 'cal-memo',
      description: '週内の制作と検証の締め切り一覧。',
      etag: '"today-ev-allday-1"',
    },
    {
      id: 'ev-walk',
      title: '朝の散歩',
      start: localISO(7, 30),
      end: localISO(8, 15),
      allDay: false,
      location: '公園',
      calendarId: 'cal-health',
      description: '朝の光を浴びながら30分歩く。',
      etag: '"today-ev-walk"',
    },
    {
      id: 'ev-standup',
      title: '朝会',
      start: localISO(9, 0),
      end: localISO(9, 40),
      allDay: false,
      location: 'オンライン',
      calendarId: 'cal-work',
      description: '当日の優先順位と残件を共有する。',
      etag: '"today-ev-standup"',
    },
    // 5-at-once cluster at 10:00 (wraps into rows on both iPhone 2-col and Mac 3-col).
    {
      id: 'ev-dense-1',
      title: '学校の面談',
      start: localISO(10, 0),
      end: localISO(11, 0),
      allDay: false,
      location: '2階の面談室',
      calendarId: 'cal-family',
      description: '提出する書類を前日にそろえる。',
      etag: '"today-ev-dense-1"',
    },
    {
      id: 'ev-dense-2',
      title: '資料の読み込み',
      start: localISO(10, 0),
      end: localISO(11, 0),
      allDay: false,
      location: '作業机',
      calendarId: 'cal-work',
      description: '仕様書と構成案の差分を確認する。',
      etag: '"today-ev-dense-2"',
    },
    {
      id: 'ev-dense-3',
      title: '週次レビュー',
      start: localISO(10, 0),
      end: localISO(11, 0),
      allDay: false,
      location: 'オンライン',
      calendarId: 'cal-work',
      description: '今週の成果と次週の予定を整理する。',
      etag: '"today-ev-dense-3"',
    },
    {
      id: 'ev-dense-4',
      title: '英語レッスン',
      start: localISO(10, 0),
      end: localISO(10, 45),
      allDay: false,
      location: 'オンライン',
      calendarId: 'cal-study',
      description: '音読と短文の応答練習。',
      etag: '"today-ev-dense-4"',
    },
    {
      id: 'ev-dense-5',
      title: '歯科の予約',
      start: localISO(10, 0),
      end: localISO(10, 20),
      allDay: false,
      location: '駅前クリニック',
      calendarId: 'cal-home',
      description: '定期検診とクリーニング。',
      etag: '"today-ev-dense-5"',
    },
    // 3-at-once overlapping cluster at 12:00-13:45 (3 side-by-side columns on Mac, wrapped on iPhone).
    {
      id: 'ev-triple-1',
      title: '昼食',
      start: localISO(12, 0),
      end: localISO(13, 0),
      allDay: false,
      location: null,
      calendarId: 'cal-home',
      description: null,
      etag: '"today-ev-triple-1"',
    },
    {
      id: 'ev-triple-2',
      title: '部品の受け取り',
      start: localISO(12, 30),
      end: localISO(13, 30),
      allDay: false,
      location: '宅配ボックス',
      calendarId: 'cal-family',
      description: '到着通知を確認して受け取る。',
      etag: '"today-ev-triple-2"',
    },
    {
      id: 'ev-triple-3',
      title: '設計の相談',
      start: localISO(12, 45),
      end: localISO(13, 45),
      allDay: false,
      location: 'オンライン',
      calendarId: 'cal-work',
      description: '画面構成と配色の最終確認。',
      etag: '"today-ev-triple-3"',
    },
    // Short 20-minute event (triggers local time-axis stretch + stretched-segment rail).
    {
      id: 'ev-call',
      title: '取引先へ電話',
      start: localISO(14, 30),
      end: localISO(14, 50),
      allDay: false,
      location: null,
      calendarId: 'cal-work',
      description: '納期と納品形式をすり合わせる。',
      etag: '"today-ev-call"',
    },
    {
      id: 'ev-review',
      title: '英語の復習',
      start: localISO(15, 30),
      end: localISO(16, 30),
      allDay: false,
      location: null,
      calendarId: 'cal-study',
      description: '午前レッスンのメモを復習する。',
      etag: '"today-ev-review"',
    },
  ];
};

const buildRoutineSeed = () => [
  // Morning 5-at-once cluster at 06:30 (起床後 -> s1 ochre).
  { id: 'r-stretch', period: '起床後', time: '06:30', name: 'ストレッチ', action: '全身を5分伸ばす。', firstStep: 'マットを広げる。', goalId: null, status: 'adopted', durationMinutes: 15 },
  { id: 'r-journal', period: '起床後', time: '06:30', name: '日誌を開く', action: '今日の予定と気分を3行書く。', firstStep: 'ノートを開く。', goalId: null, status: 'adopted', durationMinutes: 10 },
  { id: 'r-water', period: '起床後', time: '06:30', name: '白湯を飲む', action: 'コップ1杯の白湯をゆっくり飲む。', firstStep: 'ケトルを押す。', goalId: null, status: 'adopted', durationMinutes: 10 },
  { id: 'r-curtain', period: '起床後', time: '06:30', name: 'カーテンを開ける', action: '朝の光を部屋に入れる。', firstStep: '窓際へ歩く。', goalId: null, status: 'adopted', durationMinutes: 5 },
  { id: 'r-weight', period: '起床後', time: '06:30', name: '体重を測る', action: '起床後の数値を記録する。', firstStep: '体重計に乗る。', goalId: null, status: 'adopted', durationMinutes: 5 },
  { id: 'r-breakfast', period: '起床後', time: '07:15', name: '朝食', action: 'たんぱく質と温かい汁物を取る。', firstStep: 'お湯を沸かす。', goalId: null, status: 'adopted', durationMinutes: 30 },
  // Morning overlapping pair (午前 -> s2 teal).
  { id: 'r-deepwork', period: '午前', time: '08:30', name: '深い作業', action: '通知を切って最重要の1件を進める。', firstStep: '作業画面だけを残す。', goalId: 'Hortensiaの刷新を配信', status: 'adopted', durationMinutes: 150 },
  { id: 'r-mail', period: '午前', time: '09:00', name: 'メールの確認', action: '急ぎの返信だけを片付ける。', firstStep: '受信箱を開く。', goalId: null, status: 'adopted', durationMinutes: 15 },
  // Midday 3-at-once overlapping cluster (昼 s3 clay + 午後 s4 moss, including draft).
  { id: 'r-lunch', period: '昼', time: '12:00', name: '昼食と散歩', action: '食後に10分歩く。', firstStep: '靴を履く。', goalId: null, status: 'adopted', durationMinutes: 45 },
  { id: 'r-study', period: '午後', time: '12:15', name: '学習の時間', action: '技術書を1節読んで要点を書く。', firstStep: '本を机に出す。', goalId: '英語の面談を通訳なしで', status: 'adopted', durationMinutes: 75 },
  { id: 'r-reading', period: '午後', time: '12:30', name: '読書', action: '関心のある章を15分読む。', firstStep: 'しおりの頁を開く。', goalId: null, status: 'draft', durationMinutes: 30 },
  // Evening states matching SPEC.md routine-d-mac specimen: draft, done, current+goal-linked, paused.
  { id: 'r-meditation', period: '夜', time: '18:15', name: '瞑想', action: '静かに呼吸を整える。', firstStep: 'タイマーを10分に合わせる。', goalId: null, status: 'draft', durationMinutes: 30 },
  { id: 'r-dinner', period: '夜', time: '19:00', name: '夕食', action: '画面を閉じてゆっくり食べる。', firstStep: '机を片付ける。', goalId: null, status: 'adopted', durationMinutes: 45 },
  { id: 'r-english', period: '夜', time: '20:00', name: '英語の学習', action: '教材を1課進めて、声に出して読む。', firstStep: '机に教材を開いて置く。', goalId: '英語の面談を通訳なしで', status: 'adopted', durationMinutes: 90 },
  { id: 'r-game', period: '夜', time: '21:30', name: 'ゲームの時間', action: '区切りを決めて30分だけ遊ぶ。', firstStep: 'アラームをセットする。', goalId: null, status: 'paused', durationMinutes: 30 },
  // Night 5-at-once cluster at 22:00 (就寝前 s6 mauve + custom 健康 s7 blue + 夜 s5 indigo).
  { id: 'r-prep', period: '就寝前', time: '22:00', name: '明日の準備', action: '明朝の持ち物と着替えを整える。', firstStep: '鞄の中を確認する。', goalId: null, status: 'adopted', durationMinutes: 20 },
  { id: 'r-diary', period: '就寝前', time: '22:00', name: '日誌を書く', action: '良かった点と学びを3行残す。', firstStep: '日誌を開く。', goalId: 'Hortensiaの刷新を配信', status: 'adopted', durationMinutes: 15 },
  { id: 'r-brush', period: '就寝前', time: '22:00', name: '歯みがき', action: '丁寧に磨いてフロスを通す。', firstStep: '洗面所へ向かう。', goalId: null, status: 'adopted', durationMinutes: 10 },
  { id: 'r-clinic', period: '健康', time: '22:00', name: '通院の記録', action: '服薬と体調メモを付ける。', firstStep: '記録ノートを開く。', goalId: null, status: 'adopted', durationMinutes: 10 },
  { id: 'r-lights', period: '夜', time: '22:00', name: '照明を落とす', action: '間接照明だけにして眠る準備をする。', firstStep: '主照明を消す。', goalId: null, status: 'adopted', durationMinutes: 5 },
  // Anytime (untimed) routines below the time axis.
  { id: 'r-any-water', period: '午後', time: null, name: '水を2L飲む', action: 'こまめに水分を取る。', firstStep: 'ボトルに水を入れる。', goalId: null, status: 'adopted', durationMinutes: null },
  { id: 'r-any-posture', period: '午前', time: null, name: '姿勢を直す', action: '1時間ごとに肩と背中を伸ばす。', firstStep: '椅子から立つ。', goalId: null, status: 'adopted', durationMinutes: null },
];

let routineItems = [];
let checkedIds = new Set();
let requestsServed = 0;

const reset = () => {
  routineItems = buildRoutineSeed();
  checkedIds = new Set(['r-water', 'r-curtain', 'r-weight', 'r-breakfast', 'r-dinner', 'r-any-posture']);
  requestsServed = 0;
};
reset();

const routinePayload = (date, tagId = 'weekday') => {
  const tags = [
    { id: 'weekday', name: '平日', builtIn: true, itemCount: routineItems.length },
    { id: 'holiday', name: '休日', builtIn: true, itemCount: 4 },
    { id: 'public-holiday', name: '祝日', builtIn: true, itemCount: 4 },
  ];
  const activeTag = tags.find((t) => t.id === tagId) ?? tags[0];
  const activeItems = routineItems.filter((item) => item.status !== 'paused');
  const doneCount = activeItems.filter((item) => checkedIds.has(item.id)).length;
  return {
    date: date || localDateParts(0).isoDate,
    activeTagId: activeTag.id,
    tags,
    scheduleLabel: activeTag.name,
    rest: null,
    items: routineItems,
    checkedIds: Array.from(checkedIds),
    progress: { done: doneCount, total: activeItems.length },
  };
};

const api = createLaneFixtureServer(async (req, res) => {
  const url = new URL(req.url, 'http://127.0.0.1');
  const path = url.pathname;
  requestsServed += 1;

  if (path === '/v1/devices/enroll' && req.method === 'POST') {
    req.resume();
    return send(res, 201, {
      deviceId: 'today-fixture',
      token: 'fixture-token',
      scopes: ['calendar:read', 'calendar:write', 'routines:read', 'routines:write', 'tasks:read', 'sessions:read'],
    });
  }
  if (req.headers.authorization !== 'Bearer fixture-token') {
    res.writeHead(401, { 'Content-Type': 'application/json' });
    return res.end(JSON.stringify({ error: { code: 'unauthorized', message: 'unauthorized', retryable: false } }));
  }

  if (path === '/v1/me') return send(res, 200, { deviceId: 'today-fixture' });
  if (path === '/v1/calendar/calendars' && req.method === 'GET') {
    return send(res, 200, { items: CALENDARS });
  }
  if (path === '/v1/calendar/events' && req.method === 'GET') {
    const selectedCals = new Set(url.searchParams.getAll('calendarId'));
    const allEvents = buildScheduleEvents();
    const filtered = selectedCals.size > 0
      ? allEvents.filter((e) => selectedCals.has(e.calendarId))
      : allEvents;
    return send(res, 200, { items: filtered });
  }
  const eventMatch = path.match(/^\/v1\/calendar\/events\/([^/]+)$/);
  if (eventMatch && req.method === 'GET') {
    const id = decodeURIComponent(eventMatch[1]);
    const found = buildScheduleEvents().find((e) => e.id === id);
    if (!found) { res.writeHead(404); return res.end(); }
    return send(res, 200, found);
  }

  if (path === '/v1/owner-routines' && req.method === 'GET') {
    return send(res, 200, routinePayload(url.searchParams.get('date'), url.searchParams.get('tag') || 'weekday'));
  }
  const checkMatch = path.match(/^\/v1\/owner-routines\/([^/]+)\/check\/([^/]+)$/);
  if (checkMatch && req.method === 'PUT') {
    let raw = '';
    for await (const chunk of req) raw += chunk;
    const body = raw ? JSON.parse(raw) : {};
    const id = decodeURIComponent(checkMatch[1]);
    if (body.done) checkedIds.add(id); else checkedIds.delete(id);
    return send(res, 200, routinePayload(checkMatch[2], body.tagId || url.searchParams.get('tag') || 'weekday'));
  }

  if (path === '/v1/decisions') return send(res, 200, { items: [], fetchedAt: new Date().toISOString() });
  if (path === '/v1/projects') return send(res, 200, { items: [], nextCursor: null });
  if (path === '/v1/usage') return send(res, 200, { items: [] });
  if (path === '/v1/payments' && req.method === 'GET') {
    const month = url.searchParams.get('month') || '2026-12';
    return send(res, 200, {
      month,
      ratesDate: '2026-12-17',
      usdJpyRate: 155,
      ledgerError: null,
      items: [
        { id: 'pay_x_fixture', source: 'personal', editable: true, name: 'X Premium', plan: 'Plus', category: 'media', iconKey: 'x', amount: 980, currency: 'JPY', billingYen: 980, monthlyYen: 980, cadence: 'monthly', billingDay: 4, billingMonth: null, nextDate: null, status: 'active', note: '', attention: [] },
        { id: 'contract:cloudflare:laa-inc-registrar', source: 'ledger', editable: false, name: 'Cloudflare Registrar', plan: '.com', category: 'cloud', iconKey: 'cloudflare', amount: 5.16, currency: 'USD', billingYen: 800, monthlyYen: 800, cadence: 'monthly', billingDay: 11, billingMonth: null, nextDate: null, status: 'active', note: '', attention: [] },
        { id: 'pay_yt_fixture', source: 'personal', editable: true, name: 'YouTube Premium', plan: 'Personal', category: 'media', iconKey: 'youtube', amount: 1280, currency: 'JPY', billingYen: 1280, monthlyYen: 1280, cadence: 'monthly', billingDay: 11, billingMonth: null, nextDate: null, status: 'active', note: '', attention: [] },
        { id: 'contract:onepassword', source: 'ledger', editable: false, name: '1Password', plan: 'Teams', category: 'productivity', iconKey: 'onepassword', amount: 3.4, currency: 'USD', billingYen: 528, monthlyYen: 528, cadence: 'monthly', billingDay: 11, billingMonth: null, nextDate: null, status: 'active', note: '', attention: [] },
        { id: 'contract:claude-subscription', source: 'ledger', editable: false, name: 'Claude（Ultra）', plan: 'Max 20x', category: 'ai', iconKey: 'claude', amount: 220, currency: 'USD', billingYen: 34100, monthlyYen: 34100, cadence: 'monthly', billingDay: 18, billingMonth: null, nextDate: null, status: 'active', note: '', attention: [] },
        { id: 'contract:github', source: 'ledger', editable: false, name: 'GitHub', plan: 'Team', category: 'dev', iconKey: 'github', amount: 19, currency: 'USD', billingYen: 2945, monthlyYen: 2945, cadence: 'monthly', billingDay: 21, billingMonth: null, nextDate: null, status: 'active', note: '', attention: [] },
        { id: 'contract:chatgpt', source: 'ledger', editable: false, name: 'ChatGPT', plan: 'Pro', category: 'ai', iconKey: 'chatgpt', amount: 20, currency: 'USD', billingYen: 3100, monthlyYen: 3100, cadence: 'monthly', billingDay: 21, billingMonth: null, nextDate: null, status: 'active', note: '', attention: [] },
        { id: 'contract:google-ai-ultra', source: 'ledger', editable: false, name: 'Google AI Ultra', plan: '30 TB', category: 'ai', iconKey: 'google', amount: 32000, currency: 'JPY', billingYen: 32000, monthlyYen: 32000, cadence: 'monthly', billingDay: 24, billingMonth: null, nextDate: null, status: 'active', note: '', attention: [] },
        { id: 'contract:softbank', source: 'ledger', editable: false, name: 'ソフトバンク', plan: '通信プラン', category: 'telecom', iconKey: 'softbank', amount: 10000, currency: 'JPY', billingYen: 10000, monthlyYen: 10000, cadence: 'monthly', billingDay: 28, billingMonth: null, nextDate: null, status: 'active', note: '', attention: [] },
      ],
      paidOverrides: {},
    });
  }
  if (path === '/v1/owner-payments') return send(res, 200, { items: [], fetchedAt: new Date().toISOString() });
  if (path === '/v1/owner-goals') return send(res, 200, { items: [], monthlyTarget: null, fetchedAt: new Date().toISOString() });

  res.writeHead(404, { 'Content-Type': 'application/json' });
  res.end(JSON.stringify({ error: { code: 'not_found', message: `Unhandled fixture route: ${path}`, retryable: false } }));
});

const control = createLaneFixtureServer((req, res) => {
  if (req.url === '/reset') reset();
  res.writeHead(200, { 'Content-Type': 'application/json' });
  res.end(JSON.stringify({ served: requestsServed, routineCount: routineItems.length, checkedCount: checkedIds.size }));
});

const apiPort = Number(process.env.TODAY_FIXTURE_PORT || 19586);
listenLaneFixture(api, 'today', apiPort);
listenLaneFixture(control, 'today-control', apiPort + 1);
