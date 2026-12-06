// Local, synthetic Goals UI fixture for `scripts/laa/mac-screens.sh --fixture goals`.
// Synthetic data only; never reads `hq/owner/plan.yaml` or real owner goals.
import { createLaneFixtureServer, listenLaneFixture } from '../../bridge/src/lane/fixture.mjs';

const TOKEN = 'goals-fixture-token';
const DEVICE_ID = 'goals-fixture-device';

function todayJst(nowMs = Date.now()) {
  if (typeof process.env.GOALS_FIXTURE_TODAY === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(process.env.GOALS_FIXTURE_TODAY)) {
    return process.env.GOALS_FIXTURE_TODAY;
  }
  const jst = new Date(nowMs + 9 * 3_600_000);
  const y = jst.getUTCFullYear();
  const m = String(jst.getUTCMonth() + 1).padStart(2, '0');
  const d = String(jst.getUTCDate()).padStart(2, '0');
  return `${y}-${m}-${d}`;
}

function parseIso(iso) {
  const [y, m, d] = iso.split('-').map(Number);
  return { y, m, d };
}

function formatIso(y, m, d) {
  return `${String(y).padStart(4, '0')}-${String(m).padStart(2, '0')}-${String(d).padStart(2, '0')}`;
}

function addDaysIso(iso, days) {
  const { y, m, d } = parseIso(iso);
  const dt = new Date(Date.UTC(y, m - 1, d + days));
  return formatIso(dt.getUTCFullYear(), dt.getUTCMonth() + 1, dt.getUTCDate());
}

function addMonthsIso(iso, months) {
  const { y, m, d } = parseIso(iso);
  const total = y * 12 + (m - 1) + months;
  const targetYear = Math.floor(total / 12);
  const targetMonth = ((total % 12) + 12) % 12;
  const lastDay = new Date(Date.UTC(targetYear, targetMonth + 1, 0)).getUTCDate();
  return formatIso(targetYear, targetMonth + 1, Math.min(d, lastDay));
}

function deriveHorizon(targetDate, today) {
  if (!targetDate) return 'long';
  if (targetDate <= addMonthsIso(today, 3)) return 'short';
  if (targetDate <= addMonthsIso(today, 12)) return 'mid';
  return 'long';
}

function seedState() {
  const today = todayJst();
  const month = today.slice(0, 7);
  const makeMilestone = (id, title, targetDate, done) => ({
    id,
    title,
    targetDate,
    done,
    overdue: Boolean(targetDate && targetDate < today && !done),
  });

  const goals = [
    {
      id: 'g-overdue-docs',
      title: '申告の資料をそろえる',
      successCriteria: '必要書類と明細の照合が終わり、提出前の確認が完了している。',
      targetDate: addDaysIso(today, -7),
      status: 'adopted',
      note: '証憑フォルダの月別一覧を最後に確認する。',
      explicitHorizon: null,
      milestones: [
        makeMilestone('m-od-1', '明細の書き出し', addDaysIso(today, -14), true),
        makeMilestone('m-od-2', '科目ごとの集計', addDaysIso(today, -10), true),
        makeMilestone('m-od-3', '領収書の整理', addDaysIso(today, -3), false),
      ],
    },
    {
      id: 'g-short-release',
      title: 'Hortensiaの刷新を配信',
      successCriteria: 'iPhoneの配信版とMacの導入版が同じ内容で届き、照合の記録が残っている。',
      targetDate: addDaysIso(today, 13),
      status: 'adopted',
      note: '見本との比較とゲート合格を揃えてから配信する。',
      explicitHorizon: null,
      milestones: [
        makeMilestone('m-sr-1', '要件を確定する', addDaysIso(today, -17), true),
        makeMilestone('m-sr-2', '見本と基準の例外を決める', addDaysIso(today, -1), true),
        makeMilestone('m-sr-3', '各画面を実装する', addDaysIso(today, 3), true),
        makeMilestone('m-sr-4', 'TestFlightへ配信', addDaysIso(today, 8), false),
        makeMilestone('m-sr-5', '導入版を照合する', addDaysIso(today, 13), false),
      ],
    },
    {
      id: 'g-mid-site',
      title: '会社サイトの全面更新',
      successCriteria: '新デザイン基準で全ページを公開し、主要導線の計測が動く。',
      targetDate: addMonthsIso(today, 6),
      status: 'adopted',
      note: '制作事例の差し替えと導線見直しを含む。',
      explicitHorizon: null,
      milestones: [
        makeMilestone('m-ms-1', '情報設計の確定', addDaysIso(today, -5), true),
        makeMilestone('m-ms-2', 'トップ構成の承認', addDaysIso(today, 10), true),
        makeMilestone('m-ms-3', '下層ページの執筆', addMonthsIso(today, 2), false),
        makeMilestone('m-ms-4', '写真素材の差し替え', addMonthsIso(today, 3), false),
        makeMilestone('m-ms-5', '公開前の表示検査', addMonthsIso(today, 5), false),
        makeMilestone('m-ms-6', '本番公開', addMonthsIso(today, 6), false),
      ],
    },
    {
      id: 'g-long-base',
      title: '海外に作業の拠点を持つ',
      successCriteria: '通信・税務・居住の条件を満たした滞在先で1か月間安定稼働する。',
      targetDate: addMonthsIso(today, 36),
      status: 'draft',
      note: '候補地の滞在ビザと通信環境を比較中。',
      explicitHorizon: null,
      milestones: [
        makeMilestone('m-lb-1', '候補都市を3件へ絞る', addMonthsIso(today, 12), false),
        makeMilestone('m-lb-2', '2週間の試験滞在', addMonthsIso(today, 20), false),
        makeMilestone('m-lb-3', '税務と口座の整理', addMonthsIso(today, 28), false),
        makeMilestone('m-lb-4', '1か月の実運用', addMonthsIso(today, 35), false),
      ],
    },
    {
      id: 'g-anytime-books',
      title: '積んだ本を月に2冊読む',
      successCriteria: '毎月末に読了メモを2冊分残す。',
      targetDate: null,
      status: 'adopted',
      note: null,
      explicitHorizon: null,
      milestones: [
        makeMilestone('m-ab-1', '未読リストの棚卸し', null, true),
        makeMilestone('m-ab-2', '今月の2冊を読了', null, false),
      ],
    },
    {
      id: 'g-anytime-morning',
      title: '朝型の生活を定着させる',
      successCriteria: '平日06:30起床と朝の作業開始を30営業日連続で達成する。',
      targetDate: null,
      status: 'paused',
      note: null,
      explicitHorizon: null,
      milestones: [
        makeMilestone('m-mo-1', '就寝時刻の記録を開始', null, true),
        makeMilestone('m-mo-2', '起床06:30を30日継続', null, false),
        makeMilestone('m-mo-3', '朝の固定ルーティン定着', null, false),
      ],
    },
    {
      id: 'g-done-backup',
      title: '開発端末のバックアップ整備',
      successCriteria: '復元手順の確認と定期保存の自動化が完了している。',
      targetDate: addDaysIso(today, -30),
      status: 'completed',
      note: null,
      explicitHorizon: null,
      milestones: [
        makeMilestone('m-db-1', '保存先の選定', addDaysIso(today, -45), true),
        makeMilestone('m-db-2', '復元テスト', addDaysIso(today, -32), true),
      ],
    },
    {
      id: 'g-done-cards',
      title: '名刺の印刷と納品確認',
      successCriteria: '色校正と用紙の仕上がりを実物で確認して受領する。',
      targetDate: addDaysIso(today, -45),
      status: 'completed',
      note: null,
      explicitHorizon: null,
      milestones: [
        makeMilestone('m-dc-1', '版下データ確定', addDaysIso(today, -60), true),
        makeMilestone('m-dc-2', '試し刷り確認', addDaysIso(today, -50), true),
        makeMilestone('m-dc-3', '本印刷の受領', addDaysIso(today, -45), true),
      ],
    },
    {
      id: 'g-done-schedule',
      title: '年間スケジュールの棚卸し',
      successCriteria: '主要イベントと定期締めの予定をカレンダーへ反映済み。',
      targetDate: null,
      status: 'completed',
      note: null,
      explicitHorizon: null,
      milestones: [
        makeMilestone('m-ds-1', '四半期ごとの確認日設定', null, true),
      ],
    },
  ];

  return {
    today,
    revisionCounter: 1,
    profitTarget: {
      month,
      targetYen: 300_000,
      goalId: null,
      realizedYen: 186_000,
      realizedState: 'confirmed',
    },
    goals,
  };
}

let state = seedState();

function buildSnapshot() {
  const today = state.today;
  const counts = { short: 0, mid: 0, long: 0, open: 0, completed: 0 };
  const goals = state.goals.map((g) => {
    const horizon = g.explicitHorizon ?? deriveHorizon(g.targetDate, today);
    const horizonSource = g.explicitHorizon ? 'explicit' : 'derived';
    const overdue = Boolean(g.targetDate && g.targetDate < today && g.status !== 'completed' && g.status !== 'paused');
    const msList = g.milestones.map((ms) => ({
      ...ms,
      overdue: Boolean(ms.targetDate && ms.targetDate < today && !ms.done),
    }));
    const progress = msList.length > 0
      ? { done: msList.filter((m) => m.done).length, total: msList.length }
      : null;
    if (g.status === 'completed') counts.completed += 1;
    else counts.open += 1;
    counts[horizon] += 1;
    return {
      id: g.id,
      title: g.title,
      successCriteria: g.successCriteria,
      targetDate: g.targetDate,
      status: g.status,
      note: g.note,
      horizon,
      horizonSource,
      overdue,
      progress,
      links: { habits: 0, skills: 0 },
      milestones: msList,
    };
  });

  return {
    revision: `goals-fixture-rev-${state.revisionCounter}`,
    year: Number(today.slice(0, 4)),
    vision: null,
    profitTarget: state.profitTarget,
    goals,
    counts,
    capabilities: { writable: true, reason: null },
    fetchedAt: new Date().toISOString(),
  };
}

function sendJson(res, status, payload) {
  res.writeHead(status, { 'content-type': 'application/json', 'cache-control': 'no-store' });
  res.end(JSON.stringify(payload));
}

function sendOk(res, status, data) {
  sendJson(res, status, { data, requestId: 'goals-fixture' });
}

function sendErr(res, status, code, message) {
  sendJson(res, status, { error: { code, message, retryable: false }, requestId: 'goals-fixture' });
}

async function readJsonBody(req) {
  const chunks = [];
  for await (const chunk of req) chunks.push(chunk);
  if (chunks.length === 0) return {};
  return JSON.parse(Buffer.concat(chunks).toString('utf8'));
}

const api = createLaneFixtureServer(async (req, res) => {
  const url = new URL(req.url ?? '/', 'http://127.0.0.1');
  const path = url.pathname;

  if (req.method === 'GET' && path === '/v1/health') {
    return sendOk(res, 200, { ok: true, fixture: 'goals' });
  }
  if (req.method === 'POST' && path === '/v1/devices/enroll') {
    req.resume();
    return sendOk(res, 201, {
      deviceId: DEVICE_ID,
      token: TOKEN,
      scopes: ['tasks:read', 'tasks:write', 'usage:read', 'decisions:read', 'calendar:read'],
    });
  }
  if (req.headers.authorization !== `Bearer ${TOKEN}`) {
    return sendErr(res, 401, 'unauthorized', 'unauthorized');
  }
  if (req.method === 'GET' && path === '/v1/me') {
    return sendOk(res, 200, { deviceId: DEVICE_ID });
  }

  // Primary Goals endpoints
  if (req.method === 'GET' && path === '/v1/owner-goals') {
    return sendOk(res, 200, buildSnapshot());
  }
  if (req.method === 'POST' && path === '/v1/owner-goals') {
    const body = await readJsonBody(req);
    const id = `g-new-${Date.now()}`;
    state.goals.push({
      id,
      title: String(body.title ?? '').trim() || '新しい目標',
      successCriteria: String(body.successCriteria ?? '').trim() || '完了条件',
      targetDate: typeof body.targetDate === 'string' && body.targetDate ? body.targetDate : null,
      status: body.status ?? 'adopted',
      note: typeof body.note === 'string' && body.note ? body.note : null,
      explicitHorizon: typeof body.horizon === 'string' ? body.horizon : null,
      milestones: [],
    });
    state.revisionCounter += 1;
    return sendOk(res, 201, buildSnapshot());
  }
  const ptMatch = path.match(/^\/v1\/owner-goals\/profit-target\/(\d{4}-\d{2})$/);
  if (req.method === 'PUT' && ptMatch) {
    const body = await readJsonBody(req);
    state.profitTarget = {
      ...state.profitTarget,
      month: ptMatch[1],
      targetYen: typeof body.targetYen === 'number' ? body.targetYen : null,
    };
    state.revisionCounter += 1;
    return sendOk(res, 200, buildSnapshot());
  }
  const msAddMatch = path.match(/^\/v1\/owner-goals\/([^/]+)\/milestones$/);
  if (req.method === 'POST' && msAddMatch) {
    const body = await readJsonBody(req);
    const goal = state.goals.find((g) => g.id === msAddMatch[1]);
    if (!goal) return sendErr(res, 404, 'goal_not_found', '目標が見つかりません。');
    goal.milestones.push({
      id: `m-new-${Date.now()}`,
      title: String(body.title ?? '').trim() || '新しい節目',
      targetDate: typeof body.targetDate === 'string' && body.targetDate ? body.targetDate : null,
      done: false,
      overdue: false,
    });
    state.revisionCounter += 1;
    return sendOk(res, 201, buildSnapshot());
  }
  const msPatchMatch = path.match(/^\/v1\/owner-goals\/milestones\/([^/]+)$/);
  if (req.method === 'PATCH' && msPatchMatch) {
    const body = await readJsonBody(req);
    for (const goal of state.goals) {
      const ms = goal.milestones.find((m) => m.id === msPatchMatch[1]);
      if (ms) {
        if (typeof body.done === 'boolean') ms.done = body.done;
        state.revisionCounter += 1;
        return sendOk(res, 200, buildSnapshot());
      }
    }
    return sendErr(res, 404, 'milestone_not_found', '節目が見つかりません。');
  }
  const goalMatch = path.match(/^\/v1\/owner-goals\/([^/]+)$/);
  if (goalMatch) {
    const id = goalMatch[1];
    const index = state.goals.findIndex((g) => g.id === id);
    if (index === -1) return sendErr(res, 404, 'goal_not_found', '目標が見つかりません。');
    if (req.method === 'PATCH') {
      const body = await readJsonBody(req);
      const goal = state.goals[index];
      if (typeof body.title === 'string') goal.title = body.title;
      if (typeof body.successCriteria === 'string') goal.successCriteria = body.successCriteria;
      if ('targetDate' in body) goal.targetDate = body.targetDate ?? null;
      if ('horizon' in body) goal.explicitHorizon = body.horizon ?? null;
      if (typeof body.status === 'string') goal.status = body.status;
      if ('note' in body) goal.note = body.note ?? null;
      state.revisionCounter += 1;
      return sendOk(res, 200, buildSnapshot());
    }
    if (req.method === 'DELETE') {
      state.goals.splice(index, 1);
      state.revisionCounter += 1;
      return sendOk(res, 200, buildSnapshot());
    }
  }

  // Quiet background pollers used by the Mac shell
  if (req.method === 'GET' && path === '/v1/decisions') {
    return sendOk(res, 200, { items: [], counts: { open: 0, answered: 0 } });
  }
  if (req.method === 'GET' && path === '/v1/staff/thinking') {
    return sendOk(res, 200, { active: [] });
  }
  if (req.method === 'GET' && path === '/v1/owner/avatar') {
    return sendErr(res, 404, 'not_found', 'no avatar');
  }
  if (req.method === 'GET' && path === '/v1/usage') {
    return sendOk(res, 200, { providers: [], fetchedAt: new Date().toISOString() });
  }
  if (req.method === 'GET' && path.startsWith('/v1/calendar')) {
    return sendOk(res, 200, { calendars: [], events: [] });
  }
  if (req.method === 'GET' && path.startsWith('/v1/owner-routines')) {
    return sendOk(res, 200, { items: [], checkedIds: [], tags: [], activeTagId: 'weekday', scheduleLabel: '平日' });
  }

  return sendErr(res, 404, 'not_found', `unhandled fixture route: ${path}`);
});

const apiPort = Number(process.env.GOALS_FIXTURE_PORT || 19593);
listenLaneFixture(api, 'goals', apiPort, () => {
  process.stdout.write(`goals-ui-fixture listening on http://127.0.0.1:${apiPort}\n`);
});
