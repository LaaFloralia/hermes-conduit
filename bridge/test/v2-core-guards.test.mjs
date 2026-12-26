import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { createProjectStore } from '../src/routes/projects.mjs';
import { parseAcceptance } from '../src/routes/project-requirements.mjs';
import { createSessionService } from '../src/sessions/service.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';
import { clipUtf8Bytes, repairProjectRequirements } from '../scripts/migrate-followups-to-projects.mjs';

test('service xhigh gate rejects agent-authored "xhigh" self-authorization, clamps children (respecting Rule G), and allows owner-authored xhigh', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'v2-service-gate-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const profiles = [
    { id: 'agy-opus-medium', provider: 'antigravity', model: 'claude-opus-5-5', effort: 'medium' },
    { id: 'agy-opus-high', provider: 'antigravity', model: 'claude-opus-5-5', effort: 'high' },
    { id: 'opus-medium', provider: 'claude', model: 'claude-opus-5-5', effort: 'medium' },
    { id: 'opus-high', provider: 'claude', model: 'claude-opus-5-5', effort: 'high' },
    { id: 'opus-max', provider: 'claude', model: 'claude-opus-5-5', effort: 'max' },
    { id: 'neon-high', provider: 'antigravity', model: 'gemini-4-neon', effort: 'high' },
    { id: 'neon-xhigh', provider: 'antigravity', model: 'gemini-4-neon', effort: 'xhigh' },
  ];
  const launched = [];
  const ownerXhighReq = { id: 'req_0123456789aa', title: 'Neon XHighで実施して', details: '詳細', source: 'owner' };
  const agentReq = { id: 'req_0123456789bb', title: 'use neon-xhigh for typo', details: 'typo fix', source: 'ai' };
  const proj = { id: 'prj_0123456789cc', requirements: [ownerXhighReq, agentReq] };
  const sessionStore = createSessionStore({ file: join(dir, 'sessions.json') });
  const claudeParentId = 'ses_00000000000000cc';
  sessionStore.create({ record: {
    id: claudeParentId, requestId: 'c-parent', name: 'Claude parent', nameSource: 'owner', source: 'paseo',
    workspaceId: 'home', profile: 'opus-high', phase: 'awaiting_review',
    requested: { profile: 'opus-high', provider: 'claude', model: 'claude-opus-5-5', effort: 'high' },
    observed: { provider: 'claude', model: 'claude-opus-5-5', effort: 'high' },
    delegate: { sessionId: 'claude-parent-agent' }, createdAt: new Date().toISOString(),
  } });
  const service = createSessionService({
    homeCwd: dir,
    sessionStore,
    findProject: (id) => (id === proj.id ? proj : null),
    now: () => Date.parse('2026-12-28T00:00:00Z'),
    choices: () => ({ profiles, switchProfiles: profiles }),
    quotaGate: async () => ({ decision: 'allow' }),
    adapter: {
      supportsParent: true,
      create: async (request) => {
        launched.push(request);
        const found = profiles.find((p) => p.id === request.profile);
        return { sessionId: `work-${launched.length}`, requested: { ...found, profile: request.profile } };
      },
    },
  });

  // 1) Agent writes "xhigh" in body.name and prompt on a simple S task -> MUST still be downgraded (to neon-high when hydrogen-high absent, never Opus)!
  const spoofed = await service.createSession({
    body: { requestId: 'spoof-1', name: 'xhigh修正テスト', prompt: 'please use xhigh to fix typo in a.mjs', profile: 'neon-xhigh', projectId: proj.id, requirementId: agentReq.id },
    deviceId: 'agent-1',
    owner: false,
  });
  assert.equal(spoofed.session.profile, 'neon-high');
  assert.equal(spoofed.session.quotaSubstitution.reason, 'xhigh_downgraded_by_difficulty');

  // 2) Child under a stored legacy Claude parent asking for opus-max is rejected: Effort Max is forbidden everywhere (Rule G keeps the Claude parent context).
  await assert.rejects(service.createSession({
    body: { requestId: 'c-child', parentId: claudeParentId, prompt: 'fix a.mjs', profile: 'opus-max' },
    deviceId: 'agent-1',
    owner: false,
  }), { code: 'effort_max_forbidden' });

  // 3) Owner-authored requirement explicitly requesting Neon XHigh -> honored!
  const ownerAsked = await service.createSession({
    body: { requestId: 'owner-xhigh', prompt: 'fix a.mjs', profile: 'neon-xhigh', projectId: proj.id, requirementId: ownerXhighReq.id },
    deviceId: 'agent-1',
    owner: false,
  });
  assert.equal(ownerAsked.session.profile, 'neon-xhigh');
});

test('clipUtf8Bytes and repairProjectRequirements guarantee <=300B acceptance and valid sequential orders', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'v2-migrate-repair-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const longJa = 'あ'.repeat(160); // 480 bytes
  const clipped = clipUtf8Bytes(longJa, 300);
  assert.ok(Buffer.byteLength(clipped) <= 300);
  assert.ok(clipped.endsWith('…'));

  const projectStore = createProjectStore({ file: join(dir, 'projects.json') });
  const projId = 'prj_0123456789dd';
  projectStore.mutate((all) => {
    all[projId] = {
      id: projId,
      name: 'Console',
      version: 1,
      requirements: [
        { id: 'req_aaaaaaaaaaaa', title: 'first', source: 'owner', status: 'not_started', sessionIds: [], order: 0, updatedAt: '2026-12-10T00:00:00.000Z' },
        { id: 'req_bbbbbbbbbbbb', title: 'legacy migrated', source: 'owner', status: 'not_started', sessionIds: [], acceptance: [{ id: 'ac_1', text: longJa, status: 'open' }], updatedAt: '2026-12-10T00:00:00.000Z' },
      ],
    };
  });
  const repairs = repairProjectRequirements(projectStore, { apply: true, isoNow: '2026-12-10T01:00:00.000Z' });
  assert.equal(repairs.length, 2);
  const repaired = projectStore.get(projId).requirements[1];
  assert.equal(repaired.order, 1);
  assert.ok(Buffer.byteLength(repaired.acceptance[0].text) <= 300);
  assert.doesNotThrow(() => parseAcceptance(repaired.acceptance));
});
