// Paired owner only. Use Work's existing job store, cadence and per-run receipts.
// Never import the context of a Session or retarget an employee's existing cron.
import { createHash } from 'node:crypto';
import { homedir } from 'node:os';
import { badRequest, BridgeError, conflict } from '../errors.mjs';
import { connectDaemon } from '../sessions/daemon.mjs';
import { isConfidentialSession } from '../sessions/auto-router.mjs';
import { parseObjectBody } from './state-file.mjs';

const path = '/v1/routines/dots';
const prefix = 'Dots｜';
const personal = (j) => j.target?.type === 'new-agent' && j.target.config?.provider === 'dots'
  && j.target.config.model === 'dots' && j.name?.startsWith(prefix) && j.cadence?.timezone === 'Asia/Tokyo';
const deny = () => badRequest('dots_routine_invalid', 'choose a local time and a non-confidential text task');
const text = (value, max) => {
  if (typeof value !== 'string' || !value.trim() || value.length > max || /[\x00-\x08\x0b-\x1f\x7f]/u.test(value)) throw deny();
  return value.trim();
};
function newJob(body, deviceId) {
  if (Object.keys(body).some((key) => !['name', 'prompt', 'time', 'weekdays'].includes(key))) throw deny();
  const name = text(body.name, 64), prompt = text(body.prompt, 3000);
  const source = `${name}\n${prompt}`;
  if (name.includes('\n') || typeof body.weekdays !== 'boolean' || typeof body.time !== 'string'
      || !/^(?:[01]\d|2[0-3]):[0-5]\d$/.test(body.time)
      || isConfidentialSession({ purpose: source })
      || /op:\/\/|(?:sk-|ghp_|lin_api_)[\w-]{10}|[\w-]*(?:password|secret|token|api[_-]?key)\s*[:=]|1password|機密|パスワード|個人情報|実口座|発注|秘密鍵/iu.test(source)) throw deny();
  const [hour, minute] = body.time.split(':').map(Number);
  const expression = `${minute} ${hour} * * ${body.weekdays ? '1-5' : '*'}`;
  // Work's 8-hex job id doubles as an idempotency key. Verify content on collision.
  const id = createHash('sha256').update(JSON.stringify(['dots-v1', deviceId, name, prompt, expression])).digest('hex').slice(0, 8);
  return { id, name: prefix + name, prompt, cadence: { type: 'cron', expression, timezone: 'Asia/Tokyo' },
    target: { type: 'new-agent', config: { provider: 'dots', model: 'dots', thinkingOptionId: 'max', cwd: homedir() } } };
}

export function dotsRoutineRoutes({ connect = connectDaemon } = {}) {
  async function withJobs(action) {
    let router;
    try {
      router = await connect();
      if (!router.engine) throw new Error('no local engine');
      return await action(router.engine);
    } catch (error) {
      if (error instanceof BridgeError) throw error;
      throw new BridgeError(503, 'dots_unavailable', 'cannot confirm Dots schedule; read the list before retrying');
    } finally { if (router) await router.close().catch(() => {}); }
  }
  async function ready(client) {
    const provider = (await client.listProviders()).find((p) => (p.id ?? p.provider) === 'dots');
    return provider?.available === true;
  }
  async function snapshot(client) {
    const jobs = (await client.listJobs()).filter(personal);
    return { connected: await ready(client).catch(() => false), items: jobs.map((j) => {
      const last = j.runs?.at(-1);
      return { id: j.id, name: j.name.slice(prefix.length), active: j.status === 'active',
        cron: j.cadence.expression, nextRunAt: j.nextRunAt ?? null, lastStatus: last?.status ?? null,
        result: typeof last?.output === 'string' ? last.output.slice(0, 4000) : null };
    }) };
  }
  return [
    { method: 'GET', path, auth: true, scope: 'sessions:read', handler: async () => ({ status: 200, data: await withJobs(snapshot) }) },
    { method: 'POST', path, auth: true, scope: 'sessions:write', idempotent: true, handler: async ({ device, rawBody }) => {
      const body = parseObjectBody(rawBody);
      const data = await withJobs(async (client) => {
        if (Object.hasOwn(body, 'id')) {
          if (typeof body.id !== 'string' || !/^[0-9a-f]{8}$/.test(body.id) || typeof body.active !== 'boolean'
              || Object.keys(body).length !== 2 || !personal(await client.getJob(body.id) ?? {})) throw deny();
          if (body.active && !await ready(client)) throw conflict('dots_disconnected', 'Dots is offline');
          if (body.active) await client.resumeJob(body.id); else await client.pauseJob(body.id);
        } else {
          const job = newJob(body, device.id);
          if (!await ready(client)) throw conflict('dots_disconnected', 'Dots is offline');
          const saved = (await client.listJobs()).find((j) => j.id === job.id);
          if (!saved) await client.createJob(job);
          else if (!personal(saved) || saved.prompt !== job.prompt || saved.name !== job.name
              || saved.cadence.expression !== job.cadence.expression) throw conflict('dots_id_conflict', 'use a different title');
        }
        return snapshot(client);
      });
      return { status: 200, data, idempotencyData: { ...data, items: data.items.map(({ result: _, ...row }) => row) } };
    } },
  ];
}
