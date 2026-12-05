import { randomBytes } from 'node:crypto';
import { join } from 'node:path';
import { badRequest, BridgeError, conflict } from '../errors.mjs';
import { createJsonFile } from '../routes/state-file.mjs';
import { isSafePlanLabel, isValidIsoDate, monthJst, todayJst } from '../owner-goals.mjs';
import { BUSINESS_APP_ID, BUSINESS_APP_LABEL } from './brand.mjs';
import {
  assertGateRequired,
  evaluateCompliance,
  VALID_VERTICALS,
  validateGateEvidence,
} from './compliance.mjs';
import { computeMonthlyFigures } from './figures.mjs';
import { createActionGate } from './actions.mjs';
import { loadBusinessPolicy, resolveBusinessPolicyPath } from './policy.mjs';
import { computeUltraOverview, extractUltraUsage } from './ultra.mjs';

export const WORKSTREAM_ID = /^bws_[0-9a-f]{12}$/;
export const LEDGER_ID = /^ble_[0-9a-f]{16}$/;
const MONTH_PATTERN = /^\d{4}-(0[1-9]|1[0-2])$/;
const PROJECT_ID_PATTERN = /^prj_[0-9a-f]{12}$/;
const GOAL_ID_PATTERN = /^[a-z0-9][a-z0-9-]{0,79}$/;
const MAX_LEDGER_ENTRIES = 20_000;
const MAX_ULTRA_SAMPLES = 400;

const STAGES = new Set(['idea', 'research', 'build', 'pre_launch', 'live', 'paused', 'closed']);
const CHANNELS = new Set(['x', 'tiktok', 'youtube', 'instagram', 'threads', 'note', 'web', 'marketplace', 'other']);
const LEDGER_BASES = new Set(['realized', 'estimate']);
const LEDGER_TYPES = new Set(['revenue', 'refund', 'cogs', 'platform_fee', 'ai_runtime']);
const LEDGER_CURRENCIES = new Set(['JPY', 'USD']);
const LEDGER_TAX = new Set(['included', 'excluded', 'exempt']);
const LEDGER_EVIDENCE_KINDS = new Set(['freee_deal', 'platform_payout', 'bank_statement', 'invoice', 'receipt', 'contract']);

// Defence-in-depth lexical guard for D-06 (trade cash strictly isolated from business ledger).
const TRADE_LEXICAL_GUARD = /\b(?:metatrader|pips?|lots?|mt[45])\b|証拠金|含み[益損]|スワップ|ブローカー|実口座|FX口座/i;

function validateText(value, field, max, { optional = false } = {}) {
  if (value === undefined || value === null || (optional && typeof value === 'string' && value.trim() === '')) {
    if (optional) return null;
    throw badRequest('business_invalid', `${field}を入力してください。`);
  }
  if (typeof value !== 'string') throw badRequest('business_invalid', `${field}は文字列で指定してください。`);
  const trimmed = value.trim();
  if (!trimmed || [...trimmed].length > max || /[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/.test(trimmed)) {
    throw badRequest('business_invalid', `${field}は${max}文字以内で入力してください。`);
  }
  return trimmed;
}

function assertNotTradeText(value) {
  if (typeof value === 'string' && TRADE_LEXICAL_GUARD.test(value)) {
    throw new BridgeError(422, 'trade_account_rejected', 'トレード口座・取引損益に関わる記録は事業台帳へ登録できません。');
  }
}

function validateLedgerEvidence(evidence) {
  if (!evidence || typeof evidence !== 'object' || Array.isArray(evidence)) {
    throw new BridgeError(422, 'realized_requires_evidence', '確定（realized）エントリには証跡（evidence）が必須です。');
  }
  const kind = String(evidence.kind ?? '');
  if (!LEDGER_EVIDENCE_KINDS.has(kind)) {
    throw new BridgeError(422, 'realized_requires_evidence', 'evidence.kindが不正です。');
  }
  const ref = validateText(evidence.ref, 'evidence.ref', 160);
  assertNotTradeText(ref);
  const note = validateText(evidence.note, 'evidence.note', 200, { optional: true });
  if (note) assertNotTradeText(note);
  return { kind, ref, note };
}

function requireOwnerActor(actor, actionName) {
  if (actor?.kind !== 'owner') {
    throw new BridgeError(403, 'owner_device_required', `${actionName}は社長の端末からのみ行えます。`);
  }
}

export function createBusinessService({
  dir,
  now = () => Date.now(),
  decisions = null,
  readLedgerContracts = null,
  readUsageSnapshot = null,
  readProfitTarget = null,
  readStaff = null,
  readProjectRunningSessions = null,
  policyPath = null,
} = {}) {
  const businessFile = createJsonFile({
    file: join(dir, 'business.json'),
    schema: 1,
    initial: () => ({ workstreams: [], allocations: {}, ultraSamples: [] }),
  });
  const ledgerFile = createJsonFile({
    file: join(dir, 'business-ledger.json'),
    schema: 1,
    initial: () => ({ entries: [] }),
  });
  const actionsFile = createJsonFile({
    file: join(dir, 'business-actions.json'),
    schema: 1,
    initial: () => ({ actions: [] }),
  });

  const resolvedPolicyPath = policyPath ?? resolveBusinessPolicyPath();
  const readPolicy = () => loadBusinessPolicy(resolvedPolicyPath);

  async function loadContractsSafe() {
    if (typeof readLedgerContracts !== 'function') {
      return { available: false, contracts: [], contractsById: new Map(), usdRate: null };
    }
    try {
      const res = await readLedgerContracts();
      const contracts = Array.isArray(res?.contracts) ? res.contracts : [];
      const contractsById = new Map(contracts.filter((c) => c && c.id).map((c) => [c.id, c]));
      let usdRate = typeof res?.usdRate === 'number' && Number.isFinite(res.usdRate) ? res.usdRate : null;
      if (usdRate === null) {
        for (const c of contracts) {
          if (c?.currency === 'USD' && typeof c.amount === 'number' && c.amount > 0 && typeof c.monthlyYen === 'number') {
            usdRate = c.monthlyYen / c.amount;
            break;
          }
        }
      }
      return { available: !res?.error, contracts, contractsById, usdRate };
    } catch {
      return { available: false, contracts: [], contractsById: new Map(), usdRate: null };
    }
  }

  async function loadUsageSafe() {
    if (typeof readUsageSnapshot !== 'function') return { available: false, snapshot: null };
    try {
      const snap = await readUsageSnapshot();
      return { available: Boolean(snap && Array.isArray(snap.items)), snapshot: snap ?? null };
    } catch {
      return { available: false, snapshot: null };
    }
  }

  async function loadStaffMapSafe() {
    if (typeof readStaff !== 'function') return new Map();
    try {
      const list = await readStaff();
      return new Map((Array.isArray(list) ? list : []).map((s) => [s.id, s]));
    } catch {
      return new Map();
    }
  }

  function findWorkstreamOrThrow(doc, id) {
    if (typeof id !== 'string' || !WORKSTREAM_ID.test(id)) {
      throw new BridgeError(404, 'workstream_not_found', '事業ワークストリームが見つかりません。');
    }
    const ws = (Array.isArray(doc.workstreams) ? doc.workstreams : []).find((w) => w.id === id);
    if (!ws) throw new BridgeError(404, 'workstream_not_found', '事業ワークストリームが見つかりません。');
    return ws;
  }

  const actionGate = createActionGate({
    actionsFile,
    decisions,
    now,
    getAwaitingCap: () => readPolicy().limits.awaitingDecisionsMax,
    getWorkstreamAndCompliance(workstreamId) {
      const doc = businessFile.read();
      const ws = findWorkstreamOrThrow(doc, workstreamId);
      const policy = readPolicy();
      const compliance = evaluateCompliance(ws, policy.extraGates, todayJst(now()));
      return { workstream: ws, compliance };
    },
  });

  function decorateWorkstream(ws, { policy, entries, allocation, contractsById, usdRate, month, todayIso, staffMap, awaitingActions }) {
    const compliance = evaluateCompliance(ws, policy.extraGates, todayIso);
    const figs = computeMonthlyFigures({
      entries,
      month,
      todayIso,
      allocation,
      contractsById,
      usdRate,
      workstreamId: ws.id,
    });
    const lead = ws.leadStaff
      ? { id: ws.leadStaff, name: staffMap.get(ws.leadStaff)?.name ?? ws.leadStaff }
      : null;
    const runningSessions = typeof readProjectRunningSessions === 'function' && ws.projectId
      ? readProjectRunningSessions(ws.projectId)
      : 0;
    const awaitingDecisions = awaitingActions.filter((a) => a.workstreamId === ws.id).length;

    return {
      id: ws.id,
      name: ws.name,
      vertical: ws.vertical,
      stage: ws.stage,
      summary: ws.summary,
      leadStaff: lead,
      projectId: ws.projectId ?? null,
      goalId: ws.goalId ?? null,
      channels: ws.channels ?? [],
      compliance,
      month: {
        realizedGrossProfitYen: figs.realized.grossProfitYen,
        realizedState: figs.realized.state,
        estimateGrossProfitYen: figs.estimate.grossProfitYen,
      },
      activity: {
        awaitingDecisions,
        runningSessions,
      },
      createdAt: ws.createdAt,
      updatedAt: ws.updatedAt,
    };
  }

  return {
    sweep() {
      actionGate.sweep();
    },

    async recordUltraSample() {
      const policy = readPolicy();
      if (!policy.available || !policy.ultra) return false;
      const { available, snapshot } = await loadUsageSafe();
      if (!available || !snapshot) return false;
      const extracted = extractUltraUsage(snapshot, policy.ultra.usageProviderId ?? 'google-ai-pro-ultra');
      if (!extracted.available || !extracted.bindingWindow) return false;
      const date = todayJst(now());
      const used = extracted.bindingWindow.usedPercent;
      businessFile.mutate((doc) => {
        if (!Array.isArray(doc.ultraSamples)) doc.ultraSamples = [];
        const existing = doc.ultraSamples.find((s) => s.date === date);
        if (existing) {
          existing.maxUsedPercent = Math.max(existing.maxUsedPercent, used);
          existing.updatedAt = new Date(now()).toISOString();
        } else {
          doc.ultraSamples.push({ date, maxUsedPercent: used, updatedAt: new Date(now()).toISOString() });
        }
        if (doc.ultraSamples.length > MAX_ULTRA_SAMPLES) {
          doc.ultraSamples = doc.ultraSamples.slice(-MAX_ULTRA_SAMPLES);
        }
      });
      return true;
    },

    getRealizedProfitSummary(month = null) {
      const activeMonth = month && MONTH_PATTERN.test(month) ? month : monthJst(now());
      const todayIso = todayJst(now());
      const bizDoc = businessFile.read();
      const ledgerDoc = ledgerFile.read();
      const figs = computeMonthlyFigures({
        entries: Array.isArray(ledgerDoc.entries) ? ledgerDoc.entries : [],
        month: activeMonth,
        todayIso,
        allocation: bizDoc.allocations?.[activeMonth] ?? null,
        contractsById: null,
        usdRate: null,
      });
      return {
        realizedYen: figs.realized.grossProfitYen,
        realizedState: figs.realized.state,
      };
    },

    async overview({ month = null } = {}) {
      const nowMs = now();
      const todayIso = todayJst(nowMs);
      const activeMonth = month && MONTH_PATTERN.test(month) ? month : todayIso.slice(0, 7);
      if (month && !MONTH_PATTERN.test(month)) {
        throw badRequest('business_invalid', 'monthはYYYY-MM形式で指定してください。');
      }

      const [policy, contractsState, usageState, staffMap] = await Promise.all([
        Promise.resolve(readPolicy()),
        loadContractsSafe(),
        loadUsageSafe(),
        loadStaffMapSafe(),
      ]);

      const bizDoc = businessFile.read();
      const ledgerDoc = ledgerFile.read();
      const entries = Array.isArray(ledgerDoc.entries) ? ledgerDoc.entries : [];
      const allocation = bizDoc.allocations?.[activeMonth] ?? null;

      const figs = computeMonthlyFigures({
        entries,
        month: activeMonth,
        todayIso,
        allocation,
        contractsById: contractsState.contractsById,
        usdRate: contractsState.usdRate,
      });

      const awaitingActions = actionGate.listAwaiting();
      const workstreams = (Array.isArray(bizDoc.workstreams) ? bizDoc.workstreams : []).map((ws) => {
        const decorated = decorateWorkstream(ws, {
          policy,
          entries,
          allocation,
          contractsById: contractsState.contractsById,
          usdRate: contractsState.usdRate,
          month: activeMonth,
          todayIso,
          staffMap,
          awaitingActions,
        });
        return {
          id: decorated.id,
          name: decorated.name,
          vertical: decorated.vertical,
          stage: decorated.stage,
          liveLaunchBlocked: decorated.compliance.liveLaunchBlocked,
          realizedGrossProfitYen: decorated.month.realizedGrossProfitYen,
          estimateGrossProfitYen: decorated.month.estimateGrossProfitYen,
          leadStaff: decorated.leadStaff,
          runningSessions: decorated.activity.runningSessions,
        };
      });

      const blockedItems = [];
      for (const ws of Array.isArray(bizDoc.workstreams) ? bizDoc.workstreams : []) {
        const comp = evaluateCompliance(ws, policy.extraGates, todayIso);
        if (comp.liveLaunchBlocked) {
          blockedItems.push({ workstreamId: ws.id, name: ws.name, blocking: comp.blocking });
        }
      }

      const target = typeof readProfitTarget === 'function'
        ? readProfitTarget(activeMonth)
        : { month: activeMonth, targetYen: null, goalId: null };

      const ultra = computeUltraOverview({
        policy,
        contracts: contractsState.contracts,
        usageSnapshot: usageState.snapshot,
        samples: bizDoc.ultraSamples ?? [],
        entries,
        allocations: bizDoc.allocations ?? {},
        contractsById: contractsState.contractsById,
        usdRate: contractsState.usdRate,
        month: activeMonth,
        todayIso,
      });

      return {
        app: { id: BUSINESS_APP_ID, label: BUSINESS_APP_LABEL },
        month: activeMonth,
        timezone: 'Asia/Tokyo',
        currency: 'JPY',
        monthClosed: activeMonth < todayIso.slice(0, 7),
        cash: { account: 'business_operating', tradeAccountIncluded: false },
        realized: figs.realized,
        estimate: figs.estimate,
        today: figs.today,
        target,
        workstreams,
        approvals: {
          awaiting: awaitingActions.length,
          items: awaitingActions,
        },
        compliance: {
          blockedWorkstreams: blockedItems.length,
          items: blockedItems,
        },
        ultra,
        sources: {
          payments: { available: contractsState.available },
          usage: { available: usageState.available, observedAt: usageState.snapshot?.fetchedAt ?? null },
          policy: { available: policy.available },
        },
        fetchedAt: new Date(nowMs).toISOString(),
      };
    },

    async listWorkstreams({ stage = null, vertical = null, month = null } = {}) {
      if (stage && !STAGES.has(stage)) throw badRequest('business_invalid', 'stageが不正です。');
      if (vertical && !VALID_VERTICALS.has(vertical)) throw badRequest('business_invalid', 'verticalが不正です。');
      const nowMs = now();
      const todayIso = todayJst(nowMs);
      const activeMonth = month && MONTH_PATTERN.test(month) ? month : todayIso.slice(0, 7);
      const [policy, contractsState, staffMap] = await Promise.all([
        Promise.resolve(readPolicy()),
        loadContractsSafe(),
        loadStaffMapSafe(),
      ]);
      const bizDoc = businessFile.read();
      const ledgerDoc = ledgerFile.read();
      const entries = Array.isArray(ledgerDoc.entries) ? ledgerDoc.entries : [];
      const allocation = bizDoc.allocations?.[activeMonth] ?? null;
      const awaitingActions = actionGate.listAwaiting();

      const items = (Array.isArray(bizDoc.workstreams) ? bizDoc.workstreams : [])
        .filter((ws) => (!stage || ws.stage === stage) && (!vertical || ws.vertical === vertical))
        .map((ws) => decorateWorkstream(ws, {
          policy,
          entries,
          allocation,
          contractsById: contractsState.contractsById,
          usdRate: contractsState.usdRate,
          month: activeMonth,
          todayIso,
          staffMap,
          awaitingActions,
        }));
      return { items, month: activeMonth };
    },

    async getWorkstream(id, { month = null } = {}) {
      const nowMs = now();
      const todayIso = todayJst(nowMs);
      const activeMonth = month && MONTH_PATTERN.test(month) ? month : todayIso.slice(0, 7);
      const [policy, contractsState, staffMap] = await Promise.all([
        Promise.resolve(readPolicy()),
        loadContractsSafe(),
        loadStaffMapSafe(),
      ]);
      const bizDoc = businessFile.read();
      const ws = findWorkstreamOrThrow(bizDoc, id);
      const ledgerDoc = ledgerFile.read();
      const entries = Array.isArray(ledgerDoc.entries) ? ledgerDoc.entries : [];
      const allocation = bizDoc.allocations?.[activeMonth] ?? null;
      const awaitingActions = actionGate.listAwaiting();
      const workstream = decorateWorkstream(ws, {
        policy,
        entries,
        allocation,
        contractsById: contractsState.contractsById,
        usdRate: contractsState.usdRate,
        month: activeMonth,
        todayIso,
        staffMap,
        awaitingActions,
      });
      return {
        workstream,
        actions: actionGate.listForWorkstream(ws.id),
      };
    },

    async createWorkstream({ body }) {
      const name = validateText(body.name, 'name', 60);
      const vertical = String(body.vertical ?? '');
      if (!VALID_VERTICALS.has(vertical)) {
        throw badRequest('business_invalid', 'verticalが不正です。');
      }
      const summary = validateText(body.summary, 'summary', 300, { optional: true }) ?? '';
      const stage = body.stage !== undefined && body.stage !== null ? String(body.stage) : 'idea';
      if (!STAGES.has(stage) || stage === 'live') {
        throw badRequest('stage_transition_invalid', '新規作成時にliveは指定できません。go-live経由で移行してください。');
      }
      const leadStaff = body.leadStaff ? validateText(body.leadStaff, 'leadStaff', 40) : null;
      const projectId = body.projectId ? String(body.projectId) : null;
      if (projectId && !PROJECT_ID_PATTERN.test(projectId)) {
        throw badRequest('business_invalid', 'projectIdの形式が不正です。');
      }
      const goalId = body.goalId ? String(body.goalId) : null;
      if (goalId && !GOAL_ID_PATTERN.test(goalId)) {
        throw badRequest('business_invalid', 'goalIdの形式が不正です。');
      }
      const rawChannels = Array.isArray(body.channels) ? body.channels : [];
      if (rawChannels.length > 8 || rawChannels.some((c) => !CHANNELS.has(c))) {
        throw badRequest('business_invalid', 'channelsは最大8件の許可された値で指定してください。');
      }
      const channels = [...new Set(rawChannels)];

      const created = businessFile.mutate((doc) => {
        if (!Array.isArray(doc.workstreams)) doc.workstreams = [];
        const stamp = new Date(now()).toISOString();
        const ws = {
          id: `bws_${randomBytes(6).toString('hex')}`,
          name,
          vertical,
          stage,
          summary,
          leadStaff,
          projectId,
          goalId,
          channels,
          gates: {},
          createdAt: stamp,
          updatedAt: stamp,
        };
        doc.workstreams.push(ws);
        return structuredClone(ws);
      });
      return this.getWorkstream(created.id);
    },

    async updateWorkstream({ id, body }) {
      if (body.stage === 'live') {
        throw conflict('stage_transition_invalid', 'stageをliveへ変更するにはgo-liveルートを使用してください。');
      }
      if (body.stage !== undefined && !STAGES.has(String(body.stage))) {
        throw badRequest('business_invalid', 'stageが不正です。');
      }
      if (body.vertical !== undefined) {
        throw badRequest('business_invalid', 'verticalは作成後に変更できません。');
      }

      businessFile.mutate((doc) => {
        const ws = findWorkstreamOrThrow(doc, id);
        if (body.name !== undefined) ws.name = validateText(body.name, 'name', 60);
        if (body.summary !== undefined) ws.summary = validateText(body.summary, 'summary', 300, { optional: true }) ?? '';
        if (body.stage !== undefined) ws.stage = String(body.stage);
        if (body.leadStaff !== undefined) {
          ws.leadStaff = body.leadStaff ? validateText(body.leadStaff, 'leadStaff', 40) : null;
        }
        if (body.projectId !== undefined) {
          if (body.projectId !== null && !PROJECT_ID_PATTERN.test(String(body.projectId))) {
            throw badRequest('business_invalid', 'projectIdの形式が不正です。');
          }
          ws.projectId = body.projectId;
        }
        if (body.goalId !== undefined) {
          if (body.goalId !== null && !GOAL_ID_PATTERN.test(String(body.goalId))) {
            throw badRequest('business_invalid', 'goalIdの形式が不正です。');
          }
          ws.goalId = body.goalId;
        }
        if (body.channels !== undefined) {
          if (!Array.isArray(body.channels) || body.channels.length > 8 || body.channels.some((c) => !CHANNELS.has(c))) {
            throw badRequest('business_invalid', 'channelsが不正です。');
          }
          ws.channels = [...new Set(body.channels)];
        }
        ws.updatedAt = new Date(now()).toISOString();
      });
      return this.getWorkstream(id);
    },

    async updateComplianceGate({ id, gateId, body, actor }) {
      const status = String(body.status ?? '');
      if (status === 'cleared') {
        throw new BridgeError(403, 'owner_device_required', 'ゲートの完了（cleared）は社長端末のclearルートからのみ行えます。');
      }
      if (!['not_started', 'in_review'].includes(status)) {
        throw badRequest('business_invalid', 'statusはnot_startedまたはin_reviewを指定してください。');
      }
      const policy = readPolicy();
      const todayIso = todayJst(now());
      const evidence = validateGateEvidence(gateId, body.evidence, todayIso, { requireComplete: false });
      let expiresOn = null;
      if (body.expiresOn !== undefined && body.expiresOn !== null && body.expiresOn !== '') {
        if (typeof body.expiresOn !== 'string' || !isValidIsoDate(body.expiresOn)) {
          throw badRequest('business_invalid', 'expiresOnはYYYY-MM-DD形式で入力してください。');
        }
        expiresOn = body.expiresOn;
      }

      businessFile.mutate((doc) => {
        const ws = findWorkstreamOrThrow(doc, id);
        assertGateRequired(ws, gateId, policy.extraGates);
        if (!ws.gates || typeof ws.gates !== 'object') ws.gates = {};
        const prev = ws.gates[gateId] ?? { status: 'not_started', history: [] };
        const stamp = new Date(now()).toISOString();
        const history = Array.isArray(prev.history) ? [...prev.history] : [];
        history.push({
          at: stamp,
          from: prev.status ?? 'not_started',
          to: status,
          actor: { kind: actor?.kind ?? 'agent', name: actor?.deviceName ?? actor?.name ?? 'agent', deviceId: actor?.deviceId ?? null },
          evidenceRef: evidence?.ref ?? null,
        });
        ws.gates[gateId] = {
          status,
          evidence: evidence ?? prev.evidence ?? null,
          expiresOn: expiresOn ?? prev.expiresOn ?? null,
          updatedAt: stamp,
          history,
        };
        ws.updatedAt = stamp;
      });
      return this.getWorkstream(id);
    },

    async clearComplianceGate({ id, gateId, body, actor }) {
      requireOwnerActor(actor, 'コンプライアンスゲートの完了');
      const policy = readPolicy();
      const todayIso = todayJst(now());
      const evidence = validateGateEvidence(gateId, body.evidence, todayIso, { requireComplete: true });
      let expiresOn = null;
      if (body.expiresOn !== undefined && body.expiresOn !== null && body.expiresOn !== '') {
        if (typeof body.expiresOn !== 'string' || !isValidIsoDate(body.expiresOn)) {
          throw badRequest('business_invalid', 'expiresOnはYYYY-MM-DD形式で入力してください。');
        }
        expiresOn = body.expiresOn;
      }

      businessFile.mutate((doc) => {
        const ws = findWorkstreamOrThrow(doc, id);
        assertGateRequired(ws, gateId, policy.extraGates);
        if (!ws.gates || typeof ws.gates !== 'object') ws.gates = {};
        const prev = ws.gates[gateId] ?? { status: 'not_started', history: [] };
        const stamp = new Date(now()).toISOString();
        const history = Array.isArray(prev.history) ? [...prev.history] : [];
        history.push({
          at: stamp,
          from: prev.status ?? 'not_started',
          to: 'cleared',
          actor: { kind: 'owner', name: actor.deviceName ?? 'owner', deviceId: actor.deviceId ?? null },
          evidenceRef: evidence.ref,
        });
        ws.gates[gateId] = {
          status: 'cleared',
          evidence,
          expiresOn,
          updatedAt: stamp,
          history,
        };
        ws.updatedAt = stamp;
      });
      return this.getWorkstream(id);
    },

    async goLive({ id, actor }) {
      requireOwnerActor(actor, '事業の公開移行（go-live）');
      const policy = readPolicy();
      const todayIso = todayJst(now());

      businessFile.mutate((doc) => {
        const ws = findWorkstreamOrThrow(doc, id);
        const comp = evaluateCompliance(ws, policy.extraGates, todayIso);
        if (comp.liveLaunchBlocked) {
          throw new BridgeError(409, 'live_launch_blocked', '必須のコンプライアンスゲートが未完了のため公開移行できません。', {
            details: { blocking: comp.blocking },
          });
        }
        ws.stage = 'live';
        ws.updatedAt = new Date(now()).toISOString();
      });
      return this.getWorkstream(id);
    },

    requestAction({ workstreamId, body, actor }) {
      return actionGate.request({ workstreamId, body, actor });
    },

    getAction(actionId) {
      return { action: actionGate.get(actionId) };
    },

    completeAction({ actionId, body }) {
      return { action: actionGate.complete({ actionId, body }) };
    },

    listLedger({ month = null, workstream = null, basis = null, limit = 100 } = {}) {
      if (month && !MONTH_PATTERN.test(month)) throw badRequest('business_invalid', 'monthが不正です。');
      if (workstream && !WORKSTREAM_ID.test(workstream)) throw badRequest('business_invalid', 'workstreamが不正です。');
      if (basis && !LEDGER_BASES.has(basis)) throw badRequest('business_invalid', 'basisが不正です。');
      const cap = Math.min(200, Math.max(1, Number(limit) || 100));
      const doc = ledgerFile.read();
      const entries = (Array.isArray(doc.entries) ? doc.entries : [])
        .filter((e) => {
          if (workstream && e.workstreamId !== workstream) return false;
          if (basis && e.basis !== basis) return false;
          if (month) {
            const d = e.basis === 'realized' ? e.settledOn : e.occurredOn;
            if (!d || d.slice(0, 7) !== month) return false;
          }
          return true;
        })
        .sort((a, b) => Date.parse(b.createdAt) - Date.parse(a.createdAt));
      return { items: entries.slice(0, cap), total: entries.length, nextCursor: null };
    },

    addLedgerEntry({ body, actor }) {
      const account = body.account === undefined ? 'business_operating' : String(body.account);
      if (account !== 'business_operating') {
        throw new BridgeError(422, 'trade_account_rejected', '事業台帳にはbusiness_operating以外の口座を登録できません。');
      }
      const workstreamId = String(body.workstreamId ?? '');
      const bizDoc = businessFile.read();
      findWorkstreamOrThrow(bizDoc, workstreamId);

      const basis = String(body.basis ?? '');
      if (!LEDGER_BASES.has(basis)) throw badRequest('business_invalid', 'basisはrealizedまたはestimateです。');
      const type = String(body.type ?? '');
      if (!LEDGER_TYPES.has(type)) throw badRequest('business_invalid', 'typeが不正です。');

      const amount = Number(body.amount);
      if (!Number.isFinite(amount) || amount <= 0 || amount > 1e12) {
        throw badRequest('business_invalid', 'amountは正の数で指定してください。');
      }
      const currency = String(body.currency ?? 'JPY').toUpperCase();
      if (!LEDGER_CURRENCIES.has(currency)) throw badRequest('business_invalid', 'currencyはJPYまたはUSDです。');
      if (currency === 'JPY' && !Number.isInteger(amount)) {
        throw badRequest('business_invalid', 'JPYのamountは整数で指定してください。');
      }

      let amountYen = null;
      if (currency === 'JPY') {
        amountYen = amount;
      } else if (basis === 'realized') {
        if (!Number.isInteger(body.amountYen) || body.amountYen <= 0) {
          throw badRequest('business_invalid', 'USDの確定（realized）エントリには決済円額（amountYen）が必須です。');
        }
        amountYen = body.amountYen;
      } else if (body.amountYen !== undefined && body.amountYen !== null) {
        if (!Number.isInteger(body.amountYen) || body.amountYen <= 0) {
          throw badRequest('business_invalid', 'amountYenは正の整数で指定してください。');
        }
        amountYen = body.amountYen;
      }

      const todayIso = todayJst(now());
      const occurredOn = typeof body.occurredOn === 'string' && isValidIsoDate(body.occurredOn) ? body.occurredOn : null;
      if (!occurredOn) throw badRequest('business_invalid', 'occurredOnはYYYY-MM-DD形式で入力してください。');

      let settledOn = null;
      let evidence = null;
      let tax = body.tax ?? null;
      if (basis === 'realized') {
        if (typeof body.settledOn !== 'string' || !isValidIsoDate(body.settledOn) || body.settledOn > todayIso) {
          throw badRequest('business_invalid', '確定（realized）エントリには本日以前のsettledOnが必須です。');
        }
        settledOn = body.settledOn;
        evidence = validateLedgerEvidence(body.evidence);
        if (type === 'revenue' || type === 'refund') {
          if (!LEDGER_TAX.has(String(tax ?? ''))) {
            throw badRequest('business_invalid', '確定売上・返金にはtax（included/excluded/exempt）が必須です。');
          }
        } else if (tax !== null && !LEDGER_TAX.has(String(tax))) {
          throw badRequest('business_invalid', 'taxが不正です。');
        }
      } else {
        if (body.settledOn !== undefined && body.settledOn !== null && body.settledOn !== '') {
          throw new BridgeError(422, 'estimate_forbids_settlement', '見込み（estimate）エントリにはsettledOnを指定できません。');
        }
        if (body.evidence !== undefined && body.evidence !== null) {
          throw new BridgeError(422, 'estimate_forbids_settlement', '見込み（estimate）エントリにはevidenceを指定できません。');
        }
        if (tax !== null && !LEDGER_TAX.has(String(tax))) {
          throw badRequest('business_invalid', 'taxが不正です。');
        }
      }

      const memo = validateText(body.memo, 'memo', 200, { optional: true }) ?? '';
      if (memo) {
        if (!isSafePlanLabel(memo)) throw badRequest('business_invalid', 'memoにURL・パス・秘密情報は含められません。');
        assertNotTradeText(memo);
      }

      const replacesEstimateId = body.replacesEstimateId ? String(body.replacesEstimateId) : null;
      if (replacesEstimateId && basis !== 'realized') {
        throw badRequest('business_invalid', 'replacesEstimateIdは確定（realized）エントリでのみ指定できます。');
      }
      const requestId = body.requestId ? validateText(body.requestId, 'requestId', 200) : null;

      const entry = ledgerFile.mutate((doc) => {
        if (!Array.isArray(doc.entries)) doc.entries = [];
        if (requestId) {
          const dup = doc.entries.find((e) => e.requestId === requestId);
          if (dup) return structuredClone(dup);
        }
        if (doc.entries.length >= MAX_LEDGER_ENTRIES) {
          throw conflict('business_invalid', `台帳エントリが上限（${MAX_LEDGER_ENTRIES}件）に達しています。`);
        }
        const stamp = new Date(now()).toISOString();
        if (replacesEstimateId) {
          const est = doc.entries.find((e) => e.id === replacesEstimateId);
          if (!est || est.basis !== 'estimate' || est.void !== null) {
            throw badRequest('business_invalid', '置換対象の見込みエントリが見つからないか既に無効化されています。');
          }
          est.void = {
            at: stamp,
            reason: 'realized',
            by: { kind: actor?.kind ?? 'agent', name: actor?.deviceName ?? actor?.name ?? 'agent' },
          };
          est.updatedAt = stamp;
        }
        const created = {
          id: `ble_${randomBytes(8).toString('hex')}`,
          workstreamId,
          account: 'business_operating',
          basis,
          type,
          amount,
          currency,
          amountYen,
          tax,
          occurredOn,
          settledOn,
          evidence,
          memo,
          replacesEstimateId,
          requestId,
          confirmed: null,
          void: null,
          createdBy: {
            kind: actor?.kind ?? 'agent',
            name: actor?.deviceName ?? actor?.name ?? 'agent',
            sessionId: actor?.sessionId ?? null,
          },
          createdAt: stamp,
          updatedAt: stamp,
        };
        doc.entries.push(created);
        return structuredClone(created);
      });

      return { entry };
    },

    updateLedgerEntry({ id, body }) {
      if (typeof id !== 'string' || !LEDGER_ID.test(id)) {
        throw new BridgeError(404, 'ledger_entry_not_found', '台帳エントリが見つかりません。');
      }
      if (body.account !== undefined && body.account !== 'business_operating') {
        throw new BridgeError(422, 'trade_account_rejected', '事業台帳にはbusiness_operating以外の口座を登録できません。');
      }
      const entry = ledgerFile.mutate((doc) => {
        const row = (Array.isArray(doc.entries) ? doc.entries : []).find((e) => e.id === id);
        if (!row) throw new BridgeError(404, 'ledger_entry_not_found', '台帳エントリが見つかりません。');
        if (row.confirmed !== null || row.void !== null) {
          throw conflict('ledger_entry_locked', '確定済みまたは無効化済みのエントリは編集できません。voidと新規登録で訂正してください。');
        }
        if (body.amount !== undefined) {
          const amt = Number(body.amount);
          if (!Number.isFinite(amt) || amt <= 0 || (row.currency === 'JPY' && !Number.isInteger(amt))) {
            throw badRequest('business_invalid', 'amountが不正です。');
          }
          row.amount = amt;
          if (row.currency === 'JPY') row.amountYen = amt;
        }
        if (body.amountYen !== undefined && row.currency === 'USD') {
          if (!Number.isInteger(body.amountYen) || body.amountYen <= 0) {
            throw badRequest('business_invalid', 'amountYenは正の整数で指定してください。');
          }
          row.amountYen = body.amountYen;
        }
        if (body.memo !== undefined) {
          const memo = validateText(body.memo, 'memo', 200, { optional: true }) ?? '';
          if (memo) {
            if (!isSafePlanLabel(memo)) throw badRequest('business_invalid', 'memoにURL・パス・秘密情報は含められません。');
            assertNotTradeText(memo);
          }
          row.memo = memo;
        }
        row.updatedAt = new Date(now()).toISOString();
        return structuredClone(row);
      });
      return { entry };
    },

    confirmLedgerEntry({ id, actor }) {
      if (typeof id !== 'string' || !LEDGER_ID.test(id)) {
        throw new BridgeError(404, 'ledger_entry_not_found', '台帳エントリが見つかりません。');
      }
      const entry = ledgerFile.mutate((doc) => {
        const row = (Array.isArray(doc.entries) ? doc.entries : []).find((e) => e.id === id);
        if (!row) throw new BridgeError(404, 'ledger_entry_not_found', '台帳エントリが見つかりません。');
        if (row.void !== null) throw conflict('ledger_entry_locked', '無効化済みのエントリは確定できません。');
        if (row.basis !== 'realized') throw badRequest('business_invalid', '見込み（estimate）エントリは確定できません。');
        if (row.confirmed !== null) return structuredClone(row);

        // Four-eyes rule for agent confirmation (SPEC §3.3.4)
        if (actor?.kind !== 'owner') {
          const sameSession = actor?.sessionId && row.createdBy?.sessionId && actor.sessionId === row.createdBy.sessionId;
          const sameName = actor?.name && row.createdBy?.name && actor.name === row.createdBy.name;
          if (!actor?.sessionId || !actor?.name || sameSession || sameName) {
            throw new BridgeError(403, 'owner_device_required', '自己承認は禁止されています。社長端末または別の担当セッションで確認してください。');
          }
        }

        const stamp = new Date(now()).toISOString();
        row.confirmed = {
          at: stamp,
          by: actor?.kind === 'owner'
            ? { kind: 'owner', deviceName: actor.deviceName ?? 'owner', deviceId: actor.deviceId ?? null }
            : { kind: 'agent', name: actor.name, sessionId: actor.sessionId },
        };
        row.updatedAt = stamp;
        return structuredClone(row);
      });
      return { entry };
    },

    voidLedgerEntry({ id, body, actor }) {
      if (typeof id !== 'string' || !LEDGER_ID.test(id)) {
        throw new BridgeError(404, 'ledger_entry_not_found', '台帳エントリが見つかりません。');
      }
      const reason = validateText(body?.reason, 'reason', 200);
      const entry = ledgerFile.mutate((doc) => {
        const row = (Array.isArray(doc.entries) ? doc.entries : []).find((e) => e.id === id);
        if (!row) throw new BridgeError(404, 'ledger_entry_not_found', '台帳エントリが見つかりません。');
        if (row.void !== null) return structuredClone(row);
        const stamp = new Date(now()).toISOString();
        row.void = {
          at: stamp,
          reason,
          by: { kind: actor?.kind ?? 'agent', name: actor?.deviceName ?? actor?.name ?? 'agent' },
        };
        row.updatedAt = stamp;
        return structuredClone(row);
      });
      return { entry };
    },

    getRuntimeAllocation(month) {
      if (typeof month !== 'string' || !MONTH_PATTERN.test(month)) {
        throw badRequest('business_invalid', 'monthはYYYY-MM形式で指定してください。');
      }
      const doc = businessFile.read();
      return { month, allocation: doc.allocations?.[month] ?? null };
    },

    setRuntimeAllocation({ month, body, actor }) {
      if (typeof month !== 'string' || !MONTH_PATTERN.test(month)) {
        throw badRequest('business_invalid', 'monthはYYYY-MM形式で指定してください。');
      }
      const rules = Array.isArray(body?.rules) ? body.rules : null;
      if (!rules) throw badRequest('business_invalid', 'rules配列を指定してください。');
      const note = validateText(body?.note, 'note', 200, { optional: true }) ?? '';
      const normalized = rules.map((r) => {
        if (!r || typeof r !== 'object') throw badRequest('business_invalid', 'ruleはオブジェクトで指定してください。');
        const contractId = validateText(r.contractId, 'contractId', 120);
        const sharePct = Number(r.sharePct);
        if (!Number.isFinite(sharePct) || sharePct < 0 || sharePct > 100) {
          throw badRequest('business_invalid', 'sharePctは0〜100で指定してください。');
        }
        const workstreamId = r.workstreamId ? String(r.workstreamId) : null;
        if (workstreamId && !WORKSTREAM_ID.test(workstreamId)) {
          throw badRequest('business_invalid', 'workstreamIdの形式が不正です。');
        }
        const reason = validateText(r.reason, 'reason', 160, { optional: true }) ?? '';
        return { contractId, sharePct, workstreamId, reason };
      });

      const allocation = businessFile.mutate((doc) => {
        if (!doc.allocations || typeof doc.allocations !== 'object') doc.allocations = {};
        const stamp = new Date(now()).toISOString();
        const rec = {
          rules: normalized,
          note,
          setBy: actor?.deviceName ?? actor?.name ?? 'agent',
          setAt: stamp,
        };
        doc.allocations[month] = rec;
        return structuredClone(rec);
      });
      return { month, allocation };
    },
  };
}
