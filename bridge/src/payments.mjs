// Recurring payments & subscriptions store for Hortensia Today › 支払い (fup_b7accf1be938).
//
// Keeps company ledger contracts (read-only from `laa-console contracts`) strictly
// separate from personal recurring payments and per-month paid/schedule overrides
// persisted in Bridge state (`payments.json`, 0600).

import { execFile } from 'node:child_process';
import { randomBytes } from 'node:crypto';
import { join } from 'node:path';
import { promisify } from 'node:util';
import { badRequest, BridgeError, notFound } from './errors.mjs';
import { createJsonFile } from './routes/state-file.mjs';

const execFileAsync = promisify(execFile);

const SCHEMA = 1;
const LEDGER_CACHE_MS = 5 * 60 * 1000;
const LEDGER_ERROR_RETRY_MS = 15 * 1000;
const DEFAULT_USD_JPY = 155;
const DEFAULT_EUR_JPY = 165;
const DEFAULT_GBP_JPY = 195;
const RECURRING_CADENCES = new Set(['monthly', 'yearly', 'quarterly', 'weekly']);
const VALID_CURRENCIES = new Set(['JPY', 'USD', 'EUR', 'GBP']);
const VALID_CATEGORIES = new Set(['ai', 'cloud', 'dev', 'media', 'productivity', 'telecom', 'finance', 'other']);
const VALID_STATUSES = new Set(['active', 'paused', 'archived']);
const MONTH_PATTERN = /^\d{4}-(0[1-9]|1[0-2])$/;
const DATE_PATTERN = /^\d{4}-(0[1-9]|1[0-2])-(0[1-9]|[12]\d|3[01])$/;
const ICON_KEY_PATTERN = /^[a-z0-9][a-z0-9_-]{0,31}$/;
const CANCELLING_SERVICE_IDS = new Set([
  'contract:devin',
  'contract:framer-f1',
]);
const CANCELLING_NAME_PATTERN = /\b(devin(\s+pro)?|framer(\s+f1)?)\b/i;
const CANCELLED_PLAN_PATTERN = /(解約済|解約予定|cancel(?:led|ing)?\s+this\s+month)/i;

/// Returns true for services cancelling this month or non-renewing contracts
/// that should be hidden from active payment/subscription views (fup_d1124ca84cf3).
export function isHiddenCancellingPayment(item) {
  if (!item || typeof item !== 'object') return true;
  const id = String(item.id ?? '').trim().toLowerCase();
  if (CANCELLING_SERVICE_IDS.has(id)) return true;
  if (item.autoRenew === false) return true;
  const hay = `${id} ${item.name ?? ''} ${item.plan ?? ''}`;
  if (CANCELLING_NAME_PATTERN.test(hay)) return true;
  const planOrNote = `${item.plan ?? ''} ${item.note ?? ''}`;
  if (CANCELLED_PLAN_PATTERN.test(planOrNote)) return true;
  return false;
}

export function inferIconKey(id, name) {
  const hay = `${id ?? ''} ${name ?? ''}`.toLowerCase();
  const rules = [
    ['onepassword', ['1password', 'onepassword']],
    ['tradingview', ['tradingview']],
    ['cloudflare', ['cloudflare', 'registrar', 'dns']],
    ['claude', ['claude', 'anthropic']],
    ['chatgpt', ['chatgpt', 'openai']],
    ['gemini', ['gemini']],
    ['google', ['google', 'workspace', 'ultra']],
    ['youtube', ['youtube']],
    ['github', ['github']],
    ['x', ['x.com', 'twitter', 'x 订阅', 'x premium', 'xプレミアム', 'contract:x']],
    ['spotify', ['spotify']],
    ['apple', ['apple', 'icloud']],
    ['softbank', ['softbank', 'ソフトバンク']],
    ['opencode', ['opencode']],
    ['devin', ['devin']],
    ['vercel', ['vercel']],
    ['supabase', ['supabase']],
    ['linear', ['linear']],
    ['notion', ['notion']],
    ['netflix', ['netflix']],
    ['amazon', ['amazon', 'prime', 'aws']],
    ['adobe', ['adobe']],
    ['figma', ['figma']],
    ['discord', ['discord']],
    ['slack', ['slack']],
  ];
  for (const [key, needles] of rules) {
    if (needles.some((needle) => hay.includes(needle))) return key;
  }
  return 'creditcard';
}

export function inferCategory(id, name) {
  const hay = `${id ?? ''} ${name ?? ''}`.toLowerCase();
  if (/(claude|openai|chatgpt|anthropic|google ai|gemini|opencode|devin|liquid|grok|perplexity)/.test(hay)) return 'ai';
  if (/(cloudflare|vercel|supabase|aws|icloud|google workspace|google drive|registrar|domain|ドメイン)/.test(hay)) return 'cloud';
  if (/(github|apple developer|linear|xcode|jetbrains|figma|adobe)/.test(hay)) return 'dev';
  if (/(youtube|spotify|netflix|music|tv|prime|x |twitter)/.test(hay)) return 'media';
  if (/(softbank|ソフトバンク|docomo|au|rakuten|携帯|通信|回線|光|wifi)/.test(hay)) return 'telecom';
  if (/(1password|notion|obsidian|todoist|raycast)/.test(hay)) return 'productivity';
  if (/(tradingview|freee|money|bank|broker|証券|保険)/.test(hay)) return 'finance';
  return 'other';
}

function parseYMD(value) {
  if (typeof value !== 'string') return null;
  const trimmed = value.trim().slice(0, 10);
  if (!DATE_PATTERN.test(trimmed)) return null;
  const [y, m, d] = trimmed.split('-').map(Number);
  return { year: y, month: m, day: d, iso: trimmed };
}

function deriveUsdRate(contracts) {
  for (const c of contracts) {
    if (c?.currency === 'USD' && typeof c.amount === 'number' && c.amount > 0 && typeof c.monthlyYen === 'number' && c.monthlyYen > 0) {
      const factor = c.cadence === 'yearly' ? 12 : c.cadence === 'quarterly' ? 3 : 1;
      const rate = (c.monthlyYen * factor) / c.amount;
      if (Number.isFinite(rate) && rate > 50 && rate < 400) return rate;
    }
  }
  return DEFAULT_USD_JPY;
}

export function convertToYen(amount, currency, usdRate = DEFAULT_USD_JPY) {
  if (typeof amount !== 'number' || !Number.isFinite(amount)) return null;
  const cur = String(currency ?? 'JPY').toUpperCase();
  if (cur === 'JPY') return Math.round(amount);
  if (cur === 'USD') return Math.round(amount * usdRate);
  if (cur === 'EUR') return Math.round(amount * DEFAULT_EUR_JPY);
  if (cur === 'GBP') return Math.round(amount * DEFAULT_GBP_JPY);
  return null;
}

export function monthlyEquivalentYen(billingYen, cadence) {
  if (typeof billingYen !== 'number' || !Number.isFinite(billingYen)) return null;
  switch (cadence) {
    case 'yearly': return Math.round(billingYen / 12);
    case 'quarterly': return Math.round(billingYen / 3);
    case 'weekly': return Math.round((billingYen * 52) / 12);
    default: return Math.round(billingYen);
  }
}

function defaultLedgerReader() {
  if (process.env.NODE_TEST_CONTEXT !== undefined) {
    return async () => ({ ratesDate: null, contracts: [] });
  }
  const bin = process.env.LAA_CONSOLE_BIN || '/Users/laa/.local/bin/laa-console';
  return async () => {
    const { stdout } = await execFileAsync(bin, ['contracts'], {
      timeout: 10_000,
      maxBuffer: 4 * 1024 * 1024,
      env: { ...process.env, PATH: `${process.env.PATH || ''}:/Users/laa/.local/bin:/opt/homebrew/bin:/usr/local/bin` },
    });
    const parsed = JSON.parse(stdout);
    const data = parsed?.data ?? parsed ?? {};
    return {
      ratesDate: typeof data.ratesDate === 'string' ? data.ratesDate : null,
      contracts: Array.isArray(data.contracts) ? data.contracts : [],
    };
  };
}

function normalizeText(value, { max = 120, required = false, field = 'field' } = {}) {
  if (value === undefined || value === null) {
    if (required) throw badRequest('payment_invalid', `${field} is required`);
    return null;
  }
  if (typeof value !== 'string') throw badRequest('payment_invalid', `${field} must be a string`);
  const trimmed = value.trim();
  if (required && trimmed.length === 0) throw badRequest('payment_invalid', `${field} must not be empty`);
  if (trimmed.length > max) throw badRequest('payment_invalid', `${field} exceeds ${max} characters`);
  if (/[\u0000-\u001f\u007f]/.test(trimmed)) throw badRequest('payment_invalid', `${field} contains control characters`);
  return trimmed.length === 0 ? null : trimmed;
}

function normalizeIntRange(value, min, max, field) {
  if (value === undefined || value === null || value === '') return null;
  const n = Number(value);
  if (!Number.isInteger(n) || n < min || n > max) {
    throw badRequest('payment_invalid', `${field} must be an integer between ${min} and ${max}`);
  }
  return n;
}

function normalizeAmount(value) {
  if (value === undefined || value === null || value === '') return null;
  const n = Number(value);
  if (!Number.isFinite(n) || n < 0 || n > 100_000_000) {
    throw badRequest('payment_invalid', 'amount must be a finite number >= 0');
  }
  return Math.round(n * 100) / 100;
}

function validatePersonalPayload(body, { partial = false } = {}) {
  const out = {};
  if (!partial || body.name !== undefined) {
    out.name = normalizeText(body.name, { max: 120, required: !partial, field: 'name' });
  }
  if (body.plan !== undefined) {
    out.plan = normalizeText(body.plan, { max: 200, required: false, field: 'plan' }) ?? '';
  } else if (!partial) {
    out.plan = '';
  }
  if (!partial || body.cadence !== undefined) {
    const cadence = body.cadence ?? 'monthly';
    if (!RECURRING_CADENCES.has(cadence)) throw badRequest('payment_invalid', 'cadence must be monthly, yearly, quarterly, or weekly');
    out.cadence = cadence;
  }
  if (!partial || body.currency !== undefined) {
    const currency = String(body.currency ?? 'JPY').toUpperCase();
    if (!VALID_CURRENCIES.has(currency)) throw badRequest('payment_invalid', 'currency must be JPY, USD, EUR, or GBP');
    out.currency = currency;
  }
  if (!partial || body.amount !== undefined) {
    out.amount = normalizeAmount(body.amount);
  }
  if (body.billingDay !== undefined) {
    out.billingDay = normalizeIntRange(body.billingDay, 1, 31, 'billingDay');
  } else if (!partial) {
    out.billingDay = null;
  }
  if (body.billingMonth !== undefined) {
    out.billingMonth = normalizeIntRange(body.billingMonth, 1, 12, 'billingMonth');
  } else if (!partial) {
    out.billingMonth = null;
  }
  if (body.nextDate !== undefined) {
    if (body.nextDate === null || body.nextDate === '') {
      out.nextDate = null;
    } else {
      const parsed = parseYMD(body.nextDate);
      if (!parsed) throw badRequest('payment_invalid', 'nextDate must be YYYY-MM-DD');
      out.nextDate = parsed.iso;
    }
  } else if (!partial) {
    out.nextDate = null;
  }
  if (body.category !== undefined) {
    const cat = String(body.category);
    if (!VALID_CATEGORIES.has(cat)) throw badRequest('payment_invalid', 'category is invalid');
    out.category = cat;
  } else if (!partial) {
    out.category = inferCategory('', out.name);
  }
  if (body.iconKey !== undefined) {
    const key = String(body.iconKey ?? '').trim().toLowerCase();
    if (key !== '' && !ICON_KEY_PATTERN.test(key)) throw badRequest('payment_invalid', 'iconKey is invalid');
    out.iconKey = key || inferIconKey('', out.name);
  } else if (!partial) {
    out.iconKey = inferIconKey('', out.name);
  }
  if (body.status !== undefined) {
    if (!VALID_STATUSES.has(body.status)) throw badRequest('payment_invalid', 'status is invalid');
    out.status = body.status;
  } else if (!partial) {
    out.status = 'active';
  }
  if (body.note !== undefined) {
    out.note = normalizeText(body.note, { max: 400, required: false, field: 'note' }) ?? '';
  } else if (!partial) {
    out.note = '';
  }
  return out;
}

export function createPaymentService({
  dir,
  file = join(dir, 'payments.json'),
  now = () => Date.now(),
  readLedgerContracts = null,
} = {}) {
  const state = createJsonFile({
    file,
    schema: SCHEMA,
    initial: () => ({ personal: [], ledgerOverrides: {}, paidMonths: {} }),
  });
  const ledgerReader = readLedgerContracts ?? defaultLedgerReader();
  let ledgerCache = { fetchedAt: 0, ratesDate: null, contracts: [], error: null };
  let ledgerInFlight = null;

  function fetchLedgerNow() {
    if (ledgerInFlight) return ledgerInFlight;
    const task = (async () => {
      try {
        const result = await ledgerReader();
        ledgerCache = {
          fetchedAt: now(),
          ratesDate: result?.ratesDate ?? null,
          contracts: Array.isArray(result?.contracts) ? result.contracts : [],
          error: null,
        };
      } catch {
        ledgerCache = {
          fetchedAt: now(),
          ratesDate: ledgerCache.ratesDate,
          contracts: ledgerCache.contracts,
          error: 'ledger_unavailable',
        };
      }
      return ledgerCache;
    })().finally(() => {
      if (ledgerInFlight === task) ledgerInFlight = null;
    });
    ledgerInFlight = task;
    return task;
  }

  async function loadLedger() {
    const ts = now();
    if (ledgerCache.fetchedAt > 0) {
      const ttl = ledgerCache.error ? LEDGER_ERROR_RETRY_MS : LEDGER_CACHE_MS;
      const age = ts - ledgerCache.fetchedAt;
      if (age >= 0 && age < ttl) {
        return ledgerCache;
      }
      // Stale-while-revalidate when we already have a good ledger snapshot.
      if (!ledgerCache.error && ledgerCache.contracts.length > 0) {
        void fetchLedgerNow();
        return ledgerCache;
      }
    }
    return fetchLedgerNow();
  }

  function currentJstMonth() {
    const parts = new Intl.DateTimeFormat('en-CA', {
      timeZone: 'Asia/Tokyo', year: 'numeric', month: '2-digit',
    }).formatToParts(new Date(now()));
    const y = parts.find((p) => p.type === 'year')?.value ?? '2026';
    const m = parts.find((p) => p.type === 'month')?.value ?? '01';
    return `${y}-${m}`;
  }

  function normalizeItem(raw, { source, usdRate, override = null }) {
    const merged = override ? { ...raw, ...override } : raw;
    const cadence = RECURRING_CADENCES.has(merged.cadence) ? merged.cadence : 'monthly';
    const currency = VALID_CURRENCIES.has(String(merged.currency ?? 'JPY').toUpperCase())
      ? String(merged.currency ?? 'JPY').toUpperCase() : 'JPY';
    const amount = typeof merged.amount === 'number' && Number.isFinite(merged.amount) ? merged.amount : null;
    const parsedNext = parseYMD(merged.nextDate);
    const billingDay = Number.isInteger(merged.billingDay) ? merged.billingDay : (parsedNext?.day ?? null);
    const billingMonth = Number.isInteger(merged.billingMonth)
      ? merged.billingMonth
      : (cadence === 'yearly' || cadence === 'quarterly' ? (parsedNext?.month ?? null) : null);
    let billingYen = null;
    let monthlyYen = null;
    if (override?.amount === undefined && typeof raw.monthlyYen === 'number' && Number.isFinite(raw.monthlyYen) && source === 'ledger') {
      monthlyYen = Math.round(raw.monthlyYen);
      const factor = cadence === 'yearly' ? 12 : cadence === 'quarterly' ? 3 : 1;
      billingYen = currency === 'JPY' && amount !== null ? Math.round(amount) : Math.round(raw.monthlyYen * factor);
    } else if (amount !== null) {
      billingYen = convertToYen(amount, currency, usdRate);
      monthlyYen = monthlyEquivalentYen(billingYen, cadence);
    }
    return {
      id: merged.id,
      source,
      editable: source === 'personal',
      name: merged.name,
      plan: merged.plan ?? '',
      category: VALID_CATEGORIES.has(merged.category) ? merged.category : inferCategory(merged.id, merged.name),
      iconKey: typeof merged.iconKey === 'string' && ICON_KEY_PATTERN.test(merged.iconKey)
        ? merged.iconKey : inferIconKey(merged.id, merged.name),
      amount,
      currency,
      billingYen,
      monthlyYen,
      cadence,
      billingDay,
      billingMonth,
      nextDate: parsedNext?.iso ?? null,
      status: VALID_STATUSES.has(merged.status) ? merged.status : 'active',
      note: merged.note ?? '',
      attention: Array.isArray(raw.attention) ? raw.attention : [],
    };
  }

  function renewalDate(price) {
    return Number.isFinite(price?.amount) && price.amount >= 0 && VALID_CURRENCIES.has(price.currency)
      ? parseYMD(price.effectiveDate)?.iso : null;
  }

  function mapLedgerContract(c, month) {
    if (!c || typeof c !== 'object') return null;
    if (c.status && c.status !== 'active') return null;
    if (isHiddenCancellingPayment(c)) return null;
    if (!RECURRING_CADENCES.has(c.cadence)) return null;
    const nextDate = parseYMD(c.next?.date ?? c.renewalAt ?? c.periodEnd)?.iso ?? null;
    // Keep the current invoice intact. A scheduled price belongs to its first billing month.
    const price = c.renewalPrice;
    const effective = renewalDate(price);
    if (effective && month >= effective.slice(0, 7)) {
      const name = c.id === 'contract:chatgpt' ? 'ChatGPT Pro' : c.name;
      c = { ...c, amount: price.amount, currency: price.currency, monthlyYen: null, name,
        plan: `${name} · ${price.amount} ${price.currency}` };
    }
    return {
      id: String(c.id),
      name: String(c.name ?? c.id),
      plan: typeof c.plan === 'string' ? c.plan : '',
      category: inferCategory(c.id, c.name),
      iconKey: inferIconKey(c.id, c.name),
      amount: typeof c.amount === 'number' ? c.amount : null,
      currency: c.currency ?? 'JPY',
      monthlyYen: typeof c.monthlyYen === 'number' ? c.monthlyYen : null,
      cadence: c.cadence,
      billingDay: nextDate ? parseYMD(nextDate).day : null,
      billingMonth: nextDate && (c.cadence === 'yearly' || c.cadence === 'quarterly') ? parseYMD(nextDate).month : null,
      nextDate,
      status: 'active',
      note: effective && month < effective.slice(0, 7)
        ? `${effective} から ${price.amount} ${price.currency}` : '',
      attention: Array.isArray(c.attention) ? c.attention : [],
    };
  }

  function normalizedLedgerItem(c, month, usdRate, override) {
    const raw = mapLedgerContract(c, month);
    if (!raw) return null;
    const options = { source: 'ledger', usdRate, override };
    const item = normalizeItem(raw, options);
    // Calendar navigation and the annual view project one cached response across months.
    const effectiveMonth = renewalDate(c.renewalPrice)?.slice(0, 7);
    if (effectiveMonth) {
      const fields = ({ name, plan, amount, currency, billingYen, monthlyYen, note }) =>
        ({ name, plan, amount, currency, billingYen, monthlyYen, note });
      const before = normalizeItem(mapLedgerContract(c, ''), options);
      const after = normalizeItem(mapLedgerContract(c, effectiveMonth), options);
      item.priceChange = { effectiveMonth, before: fields(before), after: fields(after) };
    }
    return item;
  }

  return {
    file,

    async ledgerContracts() {
      const ledger = await loadLedger();
      return {
        ratesDate: ledger.ratesDate,
        contracts: ledger.contracts,
        error: ledger.error,
        usdRate: deriveUsdRate(ledger.contracts),
      };
    },

    async list({ month = null } = {}) {
      const targetMonth = month && MONTH_PATTERN.test(month) ? month : currentJstMonth();
      const doc = state.read();
      const ledger = await loadLedger();
      const usdRate = deriveUsdRate(ledger.contracts);
      const overrides = doc.ledgerOverrides && typeof doc.ledgerOverrides === 'object' ? doc.ledgerOverrides : {};
      const ledgerItems = ledger.contracts.map(c => normalizedLedgerItem(
        c, targetMonth, usdRate, overrides[c?.id] ?? null
      )).filter(Boolean);
      const personalRows = Array.isArray(doc.personal) ? doc.personal : [];
      const personalItems = personalRows
        .filter((row) => row && typeof row === 'object' && row.status !== 'archived' && !isHiddenCancellingPayment(row))
        .map((raw) => normalizeItem(raw, { source: 'personal', usdRate }));
      const paidRaw = doc.paidMonths && typeof doc.paidMonths === 'object' ? doc.paidMonths : {};
      const paidOverrides = {};
      for (const [key, entry] of Object.entries(paidRaw)) {
        if (entry && typeof entry.paid === 'boolean') paidOverrides[key] = entry.paid;
      }
      return {
        month: targetMonth,
        ratesDate: ledger.ratesDate,
        usdJpyRate: Math.round(usdRate * 100) / 100,
        ledgerError: ledger.error,
        items: [...ledgerItems, ...personalItems],
        paidOverrides,
      };
    },

    async create({ body }) {
      const fields = validatePersonalPayload(body, { partial: false });
      const ts = new Date(now()).toISOString();
      const id = `pay_${randomBytes(6).toString('hex')}`;
      const record = { id, ...fields, createdAt: ts, updatedAt: ts };
      state.mutate((doc) => {
        doc.personal = Array.isArray(doc.personal) ? doc.personal : [];
        if (doc.personal.length >= 200) throw badRequest('payments_full', 'これ以上登録できません。');
        doc.personal.push(record);
      });
      const ledger = await loadLedger();
      const usdRate = deriveUsdRate(ledger.contracts);
      return normalizeItem(record, { source: 'personal', usdRate });
    },

    async update({ id, body }) {
      if (typeof id !== 'string' || id.trim() === '') throw badRequest('payment_invalid', 'id is required');
      const ts = new Date(now()).toISOString();

      // Paid status toggle for a specific YYYY-MM month works for both ledger and personal items.
      if (body.paid !== undefined) {
        if (typeof body.paid !== 'boolean') throw badRequest('payment_invalid', 'paid must be boolean');
        const month = typeof body.month === 'string' && MONTH_PATTERN.test(body.month) ? body.month : currentJstMonth();
        const key = `${id}|${month}`;
        state.mutate((doc) => {
          doc.paidMonths = doc.paidMonths && typeof doc.paidMonths === 'object' ? doc.paidMonths : {};
          doc.paidMonths[key] = { paid: body.paid, updatedAt: ts };
        });
        const remainingKeys = Object.keys(body).filter((k) => k !== 'paid' && k !== 'month');
        if (remainingKeys.length === 0) {
          return { id, month, paid: body.paid, updatedAt: ts };
        }
      }

      const ledger = await loadLedger();
      const usdRate = deriveUsdRate(ledger.contracts);

      if (id.startsWith('contract:')) {
        const ledgerContract = ledger.contracts.find(c => c?.id === id && mapLedgerContract(c, currentJstMonth()));
        if (!ledgerContract) throw notFound('subscription not found');
        const patch = {};
        if (body.billingDay !== undefined) patch.billingDay = normalizeIntRange(body.billingDay, 1, 31, 'billingDay');
        if (body.billingMonth !== undefined) patch.billingMonth = normalizeIntRange(body.billingMonth, 1, 12, 'billingMonth');
        if (body.amount !== undefined) patch.amount = normalizeAmount(body.amount);
        if (body.currency !== undefined) {
          const cur = String(body.currency).toUpperCase();
          if (!VALID_CURRENCIES.has(cur)) throw badRequest('payment_invalid', 'currency is invalid');
          patch.currency = cur;
        }
        if (body.iconKey !== undefined) {
          const key = String(body.iconKey ?? '').trim().toLowerCase();
          if (key && !ICON_KEY_PATTERN.test(key)) throw badRequest('payment_invalid', 'iconKey is invalid');
          patch.iconKey = key || inferIconKey(ledgerContract.id, ledgerContract.name);
        }
        if (body.category !== undefined) {
          if (!VALID_CATEGORIES.has(body.category)) throw badRequest('payment_invalid', 'category is invalid');
          patch.category = body.category;
        }
        if (body.note !== undefined) patch.note = normalizeText(body.note, { max: 400, required: false, field: 'note' }) ?? '';
        const mergedOverride = state.mutate((doc) => {
          doc.ledgerOverrides = doc.ledgerOverrides && typeof doc.ledgerOverrides === 'object' ? doc.ledgerOverrides : {};
          const next = { ...(doc.ledgerOverrides[id] ?? {}), ...patch, updatedAt: ts };
          doc.ledgerOverrides[id] = next;
          return next;
        });
        return normalizedLedgerItem(ledgerContract, currentJstMonth(), usdRate, mergedOverride);
      }

      const fields = validatePersonalPayload(body, { partial: true });
      const updated = state.mutate((doc) => {
        doc.personal = Array.isArray(doc.personal) ? doc.personal : [];
        const idx = doc.personal.findIndex((row) => row && row.id === id);
        if (idx < 0) throw notFound('subscription not found');
        const next = { ...doc.personal[idx], ...fields, updatedAt: ts };
        doc.personal[idx] = next;
        return next;
      });
      return normalizeItem(updated, { source: 'personal', usdRate });
    },

    remove({ id }) {
      if (typeof id !== 'string' || id.trim() === '') throw badRequest('payment_invalid', 'id is required');
      if (id.startsWith('contract:')) {
        throw new BridgeError(403, 'ledger_read_only', '会社台帳の契約はアプリから削除できません。');
      }
      state.mutate((doc) => {
        doc.personal = Array.isArray(doc.personal) ? doc.personal : [];
        const before = doc.personal.length;
        doc.personal = doc.personal.filter((row) => row && row.id !== id);
        if (doc.personal.length === before) throw notFound('subscription not found');
        if (doc.paidMonths && typeof doc.paidMonths === 'object') {
          for (const key of Object.keys(doc.paidMonths)) {
            if (key.startsWith(`${id}|`)) delete doc.paidMonths[key];
          }
        }
      });
      return { id, deleted: true };
    },
  };
}
