import { badRequest, BridgeError } from '../errors.mjs';
import { hasScope } from '../auth.mjs';
import { SEARCH_DOMAINS } from '../search/service.mjs';

const VALID = new Set(SEARCH_DOMAINS);

function parseLimit(raw) {
  if (raw === null || raw === '') return 5;
  const value = Number(raw);
  if (!Number.isInteger(value) || value < 1 || value > 20) {
    throw badRequest('limit_invalid', 'limit must be an integer between 1 and 20');
  }
  return value;
}

function parseDomains(raw) {
  if (raw === null || raw.trim() === '') return null;
  const domains = [...new Set(raw.split(',').map((part) => part.trim()).filter(Boolean))];
  if (domains.length === 0) return null;
  if (domains.some((domain) => !VALID.has(domain))) {
    throw badRequest('domain_invalid', 'domains must be comma-separated unified-search domain keys');
  }
  return domains;
}

export function createSearchRoutes({ service }) {
  async function search({ req, device }) {
    const url = new URL(req.url ?? '/', 'http://127.0.0.1');
    const q = (url.searchParams.get('q') ?? '').trim();
    if (q.length < 1 || q.length > 300) throw badRequest('query_invalid', 'q must be 1-300 characters');
    const includeRaw = url.searchParams.get('includeRestricted') ?? '0';
    if (includeRaw !== '0' && includeRaw !== '1') throw badRequest('include_restricted_invalid', 'includeRestricted must be 0 or 1');
    const includeRestricted = includeRaw === '1';
    if (includeRestricted && !hasScope(device, 'brain:owner')) {
      throw new BridgeError(403, 'scope_required', 'device is missing scope brain:owner');
    }
    const data = await service.search({
      query: q,
      domains: parseDomains(url.searchParams.get('domains')),
      limit: parseLimit(url.searchParams.get('limit')),
      includeRestricted,
    });
    return { status: 200, data };
  }

  async function spotlight({ req }) {
    const url = new URL(req.url ?? '/', 'http://127.0.0.1');
    const raw = url.searchParams.get('limit');
    let limit = 150;
    if (raw !== null && raw !== '') {
      const value = Number(raw);
      if (!Number.isInteger(value) || value < 1 || value > 200) {
        throw badRequest('limit_invalid', 'limit must be an integer between 1 and 200');
      }
      limit = value;
    }
    return { status: 200, data: await service.spotlight({ limit }) };
  }

  function doc({ req }) {
    const url = new URL(req.url ?? '/', 'http://127.0.0.1');
    const id = (url.searchParams.get('id') ?? '').trim();
    if (!/^bf_[A-Za-z0-9_-]{1,1600}$/.test(id)) {
      throw badRequest('doc_id_invalid', 'id must be a valid bf_ document identifier');
    }
    const found = service.readHqDoc?.(id) ?? null;
    if (!found) throw new BridgeError(404, 'not_found', 'Document not found');
    return { status: 200, data: found };
  }

  return [
    { method: 'GET', path: '/v1/search', auth: true, scope: 'sessions:read', handler: search },
    { method: 'GET', path: '/v1/search/spotlight', auth: true, scope: 'sessions:read', handler: spotlight },
    { method: 'GET', path: '/v1/search/doc', auth: true, scope: 'sessions:read', handler: doc },
  ];
}
