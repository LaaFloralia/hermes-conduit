// Shared weak-ETag / If-None-Match (304 Not Modified) helper for Bridge GET
// snapshots so clients can revalidate lists and details without re-parsing
// unchanged JSON payloads (req_3ac6c391f91f).

import { createHash } from 'node:crypto';

export function etagForJson(data) {
  const digest = createHash('sha256').update(JSON.stringify(data)).digest('hex').slice(0, 24);
  return `W/"${digest}"`;
}

export function ifNoneMatchMatches(header, etag) {
  if (typeof header !== 'string' || header.trim() === '' || typeof etag !== 'string') return false;
  const target = etag.trim().replace(/^W\//, '');
  return header.split(',').some((candidate) => {
    const token = candidate.trim();
    return token === '*' || token.replace(/^W\//, '') === target;
  });
}

export function conditionalJson(req, data, { status = 200, etag = etagForJson(data), headers = {} } = {}) {
  const responseHeaders = { ...headers, etag };
  if (ifNoneMatchMatches(req?.headers?.['if-none-match'], etag)) {
    return { status: 304, headers: responseHeaders };
  }
  return { status, data, headers: responseHeaders };
}
