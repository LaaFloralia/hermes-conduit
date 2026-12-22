import { execFile } from 'node:child_process';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';
import { badRequest, BridgeError } from '../errors.mjs';
import { parseObjectBody } from '../routes/state-file.mjs';

export async function accountPriority(args) {
  try {
    const { stdout } = await promisify(execFile)('/opt/homebrew/bin/python3',
      [join(homedir(), 'hq/harness/account_priority.py'), ...args],
      { timeout: 4000, maxBuffer: 16384 });
    return JSON.parse(stdout);
  } catch (error) {
    if (error.code === 2) throw badRequest('usage_invalid_account', 'Inactive account');
    throw new BridgeError(503, 'usage_priority_unavailable', 'Account priority unavailable');
  }
}

export function priorityRoutes(run = accountPriority) {
  const path = '/v1/usage/priority';
  return [
    { method: 'GET', path, auth: true, scope: 'usage:read',
      handler: async () => ({ status: 200, data: await run([]) }) },
    { method: 'POST', path, auth: true, scope: 'sessions:write', additionalScopes: ['usage:read'],
      handler: async ({ rawBody }) => {
        const body = parseObjectBody(rawBody);
        const { provider, account } = body;
        if (Object.keys(body).length !== 2 || ![provider, account].every(v =>
          typeof v === 'string' && /^[a-z][a-z0-9_-]{0,39}$/.test(v))) {
          throw badRequest('usage_invalid_account', 'Invalid priority');
        }
        return { status: 200, data: await run([provider, account]) };
      } },
  ];
}
