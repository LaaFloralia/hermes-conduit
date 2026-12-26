import assert from 'node:assert/strict';
import test from 'node:test';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { daemonAdapter } from '../src/sessions/daemon.mjs';
import { sessionOptionsFrom } from '../src/sessions/options.mjs';
import { buildCanonicalCatalog } from '../src/sessions/model-catalog.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';

test('daemon efforts strip Max for every non-dots provider and keep it only for dots', async () => {
  const client = {
    close: async () => {},
    getLastServerInfoMessage: () => ({ features: {} }),
    listProviderModels: async (provider) => ({ models: [{
      id: 'model',
      thinkingOptions: [{ id: 'low' }, { id: 'medium' }, { id: 'high' }, { id: 'xhigh' }, { id: 'max' }],
    }] }),
  };
  const daemon = daemonAdapter({ connect: async () => client, now: () => 1000 });
  assert.deepEqual(await daemon.efforts('claude'), [{ model: 'model', efforts: ['low', 'medium', 'high', 'xhigh'] }]);
  assert.deepEqual(await daemon.efforts('codex'), [{ model: 'model', efforts: ['low', 'medium', 'high', 'xhigh'] }]);
  assert.deepEqual(await daemon.efforts('dots'), [{ model: 'model', efforts: ['low', 'medium', 'high', 'xhigh', 'max'] }]);
});

test('session options strip Max from Pi allowlist, legacy maxForbidden profiles and chat efforts', () => {
  const piTable = {
    models: {
      'gpt-6.3-astra': { modelId: 'gpt-6.3-astra', label: 'GPT-6.3 Astra', effortPolicy: { allowed: ['low', 'medium', 'high', 'xhigh', 'max'] } },
      'gpt-6.2-sol': { modelId: 'gpt-6.2-sol', label: 'GPT-6.2 Sol' },
    },
    pools: { 'chatgpt-sub': { status: 'active' } },
    profiles: {
      'pi-gpt-6.3-astra-low': { harness: 'pi', model: 'gpt-6.3-astra', effort: 'low', pool: 'chatgpt-sub' },
      'pi-gpt-6.3-astra-high': { harness: 'pi', model: 'gpt-6.3-astra', effort: 'high', pool: 'chatgpt-sub' },
      'pi-gpt-6.3-astra-xhigh': { harness: 'pi', model: 'gpt-6.3-astra', effort: 'xhigh', pool: 'chatgpt-sub' },
      'pi-gpt-6.3-astra-max': { harness: 'pi', model: 'gpt-6.3-astra', effort: 'max', pool: 'chatgpt-sub' },
      'sol-high': { harness: 'codex', model: 'gpt-6.2-sol', effort: 'high' },
    },
    dispatch: {},
    picker: {
      defaultProfile: 'sol-high',
      harnesses: [{ id: 'pi', name: 'Pi', order: 1 }, { id: 'codex', name: 'Codex', order: 2 }],
      models: [{
        harnessId: 'pi', model: 'gpt-6.3-astra',
        profiles: ['pi-gpt-6.3-astra-low', 'pi-gpt-6.3-astra-high', 'pi-gpt-6.3-astra-xhigh', 'pi-gpt-6.3-astra-max'],
        defaultEffort: 'high', surfaces: ['session', 'chat'],
      }, {
        harnessId: 'codex', model: 'gpt-6.2-sol', profiles: ['sol-high'],
        defaultEffort: 'high', surfaces: ['session'],
      }],
    },
  };
  const piOptions = sessionOptionsFrom(piTable);
  assert.deepEqual(piOptions.switchProfiles.filter((p) => p.provider === 'pi').map((p) => p.effort), ['low', 'high', 'xhigh']);
  assert.ok(!piOptions.switchProfiles.some((p) => p.effort === 'max'));
  assert.ok(!piOptions.chat.models.some((row) => row.efforts.includes('max')));

  const legacyTable = {
    models: { m: { modelId: 'm', label: 'M' } },
    pools: { p: { status: 'active' } },
    profiles: {
      'm-high': { harness: 'dsh', model: 'm', effort: 'high', pool: 'p' },
      'm-xhigh': { harness: 'dsh', model: 'm', effort: 'xhigh', pool: 'p' },
      'm-max': { harness: 'dsh', model: 'm', effort: 'max', pool: 'p' },
    },
    dispatch: { effortRules: { maxForbidden: true } },
    entrances: [
      { status: 'active', kind: 'work', work: { provider: 'dsh', model: '{{id:m}}', thinking: 'high' } },
    ],
  };
  const legacy = sessionOptionsFrom(legacyTable);
  assert.deepEqual(legacy.profiles.map((p) => p.effort), ['high', 'xhigh']);
  assert.ok(!legacy.profiles.some((p) => p.effort === 'max'));

  const chatTable = {
    models: { m: { modelId: 'm', label: 'M' }, s: { modelId: 's', label: 'S' } },
    pools: { p: { status: 'active' } },
    profiles: {
      'm-high': { harness: 'dsh', model: 'm', effort: 'high', pool: 'p' },
      'm-xhigh': { harness: 'dsh', model: 'm', effort: 'xhigh', pool: 'p' },
      's-high': { harness: 'codex', model: 's', effort: 'high' },
    },
    employees: { providers: { dsh: 'laa-dsh' } },
    dispatch: {},
    picker: {
      defaultProfile: 's-high',
      harnesses: [{ id: 'hermes', name: 'Hermes', order: 0 }, { id: 'dsh-worker', name: 'DSH Worker', order: 1 }, { id: 'codex', name: 'Codex', order: 2 }],
      models: [{
        harnessId: 'dsh-worker', model: 'm', profiles: ['m-high', 'm-xhigh'],
        defaultEffort: 'high', surfaces: ['session', 'chat'], chatEfforts: ['high', 'xhigh', 'max'],
      }, {
        harnessId: 'codex', model: 's', profiles: ['s-high'], defaultEffort: 'high', surfaces: ['session'],
      }],
    },
  };
  const chatOptions = sessionOptionsFrom(chatTable);
  assert.deepEqual(chatOptions.chat.models[0].efforts, ['high', 'xhigh']);
  assert.ok(!chatOptions.chat.models[0].efforts.includes('max'));
});

test('canonical catalog never exposes Max in entry efforts when maxForbidden is true', () => {
  const table = {
    models: { m: { modelId: 'm', label: 'M' } },
    pools: {},
    profiles: {},
    employees: { providers: { dsh: 'laa-dsh' } },
    dispatch: { effortRules: { maxForbidden: true } },
  };
  const optionsResult = {
    defaultProfile: 'm-high',
    profiles: [],
    models: [{
      provider: 'dsh', model: 'm', harnessId: 'dsh-worker', label: 'M', surfaces: ['session', 'chat'],
      efforts: ['high', 'xhigh', 'max'], chatEfforts: ['high', 'max'], defaultEffort: 'max',
      profiles: ['m-high', 'm-xhigh', 'm-max'], available: true, manual: true,
    }],
    chat: { models: [{ chatProvider: 'laa-dsh', chatModel: 'm', provider: 'dsh', efforts: ['high', 'max'] }] },
  };
  const catalog = buildCanonicalCatalog(table, optionsResult);
  const entry = catalog.entries.find((row) => row.provider === 'dsh' && row.modelId === 'm');
  assert.ok(entry);
  assert.deepEqual(entry.efforts, ['high', 'xhigh']);
  assert.deepEqual(entry.chatEfforts, ['high']);
  assert.equal(entry.defaultEffort, 'high');
  assert.ok(!JSON.stringify(catalog).includes('"max"'));
});

test('service rejects Max case-insensitively on creation and update while allowing low/medium/high/xhigh', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'effort-max-ban-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const profiles = [
    { id: 'neon-low', provider: 'antigravity', model: 'gemini-4-neon', effort: 'low' },
    { id: 'neon-medium', provider: 'antigravity', model: 'gemini-4-neon', effort: 'medium' },
    { id: 'neon-high', provider: 'antigravity', model: 'gemini-4-neon', effort: 'high' },
    { id: 'neon-xhigh', provider: 'antigravity', model: 'gemini-4-neon', effort: 'xhigh' },
    { id: 'neon-max', provider: 'antigravity', model: 'gemini-4-neon', effort: 'max' },
  ];
  const applied = [];
  const service = createSessionService({
    homeCwd: dir,
    sessionStore: createSessionStore({ file: join(dir, 'sessions.json') }),
    now: () => Date.parse('2026-12-28T00:00:00Z'),
    choices: () => ({ profiles, switchProfiles: profiles, defaultProfile: 'neon-high', defaultMode: 'bypass' }),
    quotaGate: async ({ profile }) => ({ decision: 'allow', profile }),
    adapter: {
      create: async (request) => ({
        sessionId: `agent-${request.requestId ?? 'x'}`,
        requested: profiles.find((p) => p.id === request.profile) ?? { provider: 'antigravity', model: 'gemini-4-neon', effort: 'high' },
      }),
      status: async () => ({ phase: 'awaiting_review', daemonStatus: 'idle', pending: [] }),
    },
    daemon: {
      status: async () => ({ phase: 'awaiting_review', daemonStatus: 'idle', pending: [] }),
      setThinking: async (_sessionId, effort) => {
        applied.push(effort);
        return {
          modelCheck: { observed: { provider: 'antigravity', model: 'gemini-4-neon', effort } },
          daemonStatus: 'idle', pending: [], phase: 'awaiting_review',
        };
      },
    },
  });
  t.after(() => service.close());

  // Creation: body.effort Max is rejected regardless of case.
  for (const effort of ['max', 'MAX', 'Max']) {
    await assert.rejects(service.createSession({
      deviceId: 'dev-1', owner: true,
      body: { requestId: `req-body-${effort}`, profile: 'neon-high', prompt: 'test', effort },
    }), { status: 400, code: 'effort_max_forbidden' });
  }
  // Creation: a max profile is rejected too.
  await assert.rejects(service.createSession({
    deviceId: 'dev-1', owner: true,
    body: { requestId: 'req-profile-max', profile: 'neon-max', prompt: 'test' },
  }), { status: 400, code: 'effort_max_forbidden' });

  // Creation: normal permitted efforts remain selectable.
  const created = await service.createSession({
    deviceId: 'dev-1', owner: true,
    body: { requestId: 'req-normal-high', profile: 'neon-high', prompt: 'test' },
  });
  const id = created.session.id;
  assert.equal(created.session.profile, 'neon-high');

  // Update: Max rejected regardless of case.
  for (const effort of ['max', 'MAX', 'Max']) {
    await assert.rejects(service.updateSession({ id, body: { effort } }), { status: 400, code: 'effort_max_forbidden' });
  }
  assert.deepEqual(applied, [], 'rejected Max never reaches the daemon');

  // Update: low/medium/high/xhigh all succeed.
  for (const effort of ['low', 'medium', 'high', 'xhigh']) {
    const updated = await service.updateSession({ id, body: { effort } });
    assert.equal(updated.session.observed?.effort, effort);
  }
  assert.deepEqual(applied, ['low', 'medium', 'high', 'xhigh']);
});
