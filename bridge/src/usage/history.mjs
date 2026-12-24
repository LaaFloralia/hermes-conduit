import { readUsageFeed } from './proxy.mjs';

// This endpoint is independent of the widget feed and its upstream refresh.
// Never forward raw index content, identities, paths, arbitrary notes or errors.
const ids = ['claude', 'gpt', 'googlePro', 'googleUltra', 'googleOther', 'geminiApi', 'opengateway', 'deepinfra', 'opencode', 'refuseless'];
const reasons = new Set(['observed', 'tier', 'api', 'archive', 'timestamp', 'partial', 'source']);

function check(ok) {
  if (!ok) throw new Error('invalid token history');
}

function day(value) {
  check(typeof value === 'string' && /^\d{4}-\d\d-\d\d$/.test(value)
    && new Date(value).toISOString().slice(0, 10) === value);
  return value;
}

function count(value) {
  check(Number.isSafeInteger(value) && value >= 0);
  return value;
}

function measurement(row) {
  if (row === null) return null;
  const { input, output, total, totalOnly = 0, cacheRead, cacheWrite, reasoning, display } = row;
  check((input === null) === (output === null));
  for (const n of [input, output, cacheRead, cacheWrite, reasoning]) if (n !== null) count(n);
  check((input ?? 0) + (output ?? 0) + count(totalOnly) === count(total) && total > 0);
  check((cacheRead ?? 0) + (cacheWrite ?? 0) <= (input ?? 0) && (reasoning ?? 0) <= (output ?? 0));
  check(typeof display === 'string' && /^[\d,]{1,20}(?:\.\d\d)?[億万]?トークン$/u.test(display));
  return { first: day(row.first), input, output, total, totalOnly, cacheRead, cacheWrite, reasoning, display };
}

function group(raw) {
  const total = measurement(raw.total);
  const providers = ids.map(id => ({ id, usage: measurement(raw.providers[id] ?? null) }));
  check(providers.reduce((n, p) => n + (p.usage?.total ?? 0), 0) === (total?.total ?? 0));
  return { total, providers };
}

export function historyRoute({ url, fetcher }) {
  return async function history() {
    try {
      const endpoint = new URL(url);
      endpoint.search = '?history=1';
      const raw = await readUsageFeed({ url: endpoint.href, fetcher, maxBytes: 1024 * 1024, timeoutMs: 3000 });
      if (raw.status === 'building') return { status: 200, data: { status: 'building' } };
      check(raw.status === 'ready' && raw.timezone === 'Asia/Tokyo' && typeof raw.stale === 'boolean');
      const summary = group(raw);
      const periods = {};
      for (const unit of ['week', 'month', 'year']) {
        periods[unit] = raw.periods[unit].map(row => ({ start: day(row.start), ...group(row) }));
        const placed = periods[unit].reduce((n, p) => n + p.total.total, 0);
        check(placed + count(raw.unplaced[unit]) === (summary.total?.total ?? 0));
      }
      const coverage = [...reasons].filter(key => raw.coverage.includes(key));
      const unplaced = { week: raw.unplaced.week, month: raw.unplaced.month, year: raw.unplaced.year };
      return { status: 200, data: {
        status: 'ready', asOf: count(raw.asOf), stale: raw.stale, timezone: 'Asia/Tokyo',
        ...summary, periods, coverage, unplaced,
      } };
    } catch {
      return { status: 200, data: { status: 'unavailable' } };
    }
  };
}
