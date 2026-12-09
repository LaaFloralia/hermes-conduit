import { test } from 'node:test';
import assert from 'node:assert/strict';
import { loadFlowConfig } from '../src/flow/config.mjs';
import { DESIGN_SCHEMA, isVagueAcceptance } from '../src/flow/parse.mjs';
import { advisorTask, packageTask } from '../src/flow/prompts.mjs';

// Owner 2026-12-09 (req_3ecb470d4d4d): Gemini 4 Neon packages are briefed by outcome, limited
// seats keep explicit steps, and every safety, billing, ownership, acceptance and slip contract
// stays in the brief. The Neon autonomy line itself comes once from the HQ delegation layer.
const CLAUDE_SUB_ID_IN_TEXT = /(?<![a-z0-9-])(?:opus|sonnet|mythos|haiku|fable)-[a-z0-9-]+|(?<![a-z0-9-])opus-\*/i;
const STYLE_PREFIX = '- Package "prompt" by seat (owner 2026-12-09):';
const base = loadFlowConfig({ file: '/nonexistent', apiOverride: false });
const flow = { id: 'flw_neon', size: 'M', risk: [], request: { title: 'テスト要件', details: '詳細', repo: null }, staff: [] };
const styleLine = (config) => advisorTask({ flow, config }).prompt.split('\n').find((line) => line.startsWith(STYLE_PREFIX));
const withProfiles = (allowedProfiles, claudeMax) => ({ ...base, claudeMax, advisorProfiles: [],
  implementation: { ...base.implementation, defaultProfile: allowedProfiles[0], allowedProfiles } });

test('the adviser briefs neon-* packages by outcome and keeps explicit steps for limited seats', () => {
  const on = styleLine(withProfiles(['neon-high', 'neon-xhigh', 'opus-medium', 'opus-high', 'agy-opus-medium', 'hydrogen-high', 'hydrogen-medium'], true));
  assert.ok(on.includes('for neon-high / neon-xhigh state the goal, owned scope, hard limits (safety, billing and laa-quota-gate, trading, secrets) and the observable completion and checks only'));
  assert.ok(on.includes('no step-by-step recipe or wording'));
  assert.ok(on.includes('For opus-medium / agy-opus-medium / hydrogen-high / hydrogen-medium and child-only SWE-2.1 / DSH work keep explicit ordered steps.'));
  assert.ok(!on.includes('opus-high'), 'only limited seats are told to keep step lists');
  assert.ok(on.endsWith('Every seat keeps its owned files, acceptance checks and the hand-off slip.'));

  const off = withProfiles(['neon-high', 'neon-xhigh', 'agy-opus-medium', 'agy-opus-high', 'hydrogen-high', 'hydrogen-medium'], false);
  const offLine = styleLine(off);
  assert.ok(offLine.includes('For agy-opus-medium / hydrogen-high / hydrogen-medium and child-only'));
  assert.equal(CLAUDE_SUB_ID_IN_TEXT.test(advisorTask({ flow, config: off }).prompt), false);

  const override = styleLine(withProfiles(['pi-api-neon-high', 'pi-api-hydrogen-high'], false));
  assert.ok(override.includes('for pi-api-neon-high state the goal'));
  assert.ok(override.includes('For pi-api-hydrogen-high and child-only SWE-2.1 / DSH work keep explicit ordered steps.'));

  assert.equal(styleLine(withProfiles(['hydrogen-high', 'agy-opus-medium'], false)), undefined, 'no Neon seat, no Neon rule');
});

test('a maximal request and staff digest never clip the adviser contract or its closing fence', () => {
  const staff = ['cto', 'cfo', 'coo', 'cso', 'cmo'].map((role) => ({ role, state: 'done', position: 'う'.repeat(400),
    evidence: 'え'.repeat(200), scope: 's', risk: 'r', acceptance: ['お'.repeat(100)] }));
  const big = { ...flow, request: { title: 'T', details: 'あ'.repeat(2700), ownerText: 'い'.repeat(2700), repo: null }, staff };
  const prompt = advisorTask({ flow: big, config: base }).prompt;
  assert.ok(Buffer.byteLength(prompt) <= 15_500);
  assert.ok(prompt.endsWith('```'), 'closing fence kept');
  assert.ok(prompt.includes(`"schema": "${DESIGN_SCHEMA}"`), 'schema example kept');
  assert.ok(prompt.includes(STYLE_PREFIX) && prompt.includes('ownerDecisions (2–6 options, one recommended)'));
  assert.ok(prompt.includes('OWNER TEXT (verbatim): いい') && prompt.includes('DETAILS: ああ'), 'variable parts shrink but stay');

  const small = advisorTask({ flow: { ...flow, request: { title: 'T', details: '短い詳細', ownerText: '社長の原文', repo: null } }, config: base }).prompt;
  assert.ok(small.includes('DETAILS: 短い詳細') && small.includes('OWNER TEXT (verbatim): 社長の原文'), 'short inputs are untouched');
});

test('a Neon package brief keeps every ownership, safety, billing, acceptance and slip contract and adds no second autonomy line', () => {
  const pkg = { id: 'wp1', title: 'Bridge｜件数', prompt: 'Goal: show the count. Limits: bridge/ only.', repo: '/Users/laa/dev/hermes-conduit',
    owns: ['bridge/src/x.mjs'], after: [], purpose: 'p', completion: 'c', scope: 's', verification: 'node --test' };
  const args = { design: { summary: '要約' }, requirement: { title: '件数を出す', acceptance: [{ id: 'a1', text: '件数が出る', check: 'cd /tmp && test -d .' }] }, decisions: [], config: base };
  const neon = packageTask({ pkg: { ...pkg, profile: 'neon-high' }, ...args });
  for (const needle of ['TASK: Bridge｜件数', 'OWNED FILES (edit nothing else', '- bridge/src/x.mjs', 'DONE CONDITION: c',
    'ACCEPTANCE ITEMS THIS WORK IS CHECKED AGAINST', 'a1: 件数が出る — check: cd /tmp && test -d .', 'VERIFICATION YOU MUST RUN BEFORE RETURNING: node --test',
    'SEAT & DISPATCH POLICY (enforced by laa-quota-gate)', 'hq/harness/models.py --resolve <role>', 'laa-quota-gate', 'Read back provider, model, and effort of every start.',
    'RETURN FORMAT', 'RESULT / REQUEST / CHANGED / VERIFIED / RESIDUAL / NEEDS_OWNER / MEMORY', 'FRICTION']) {
    assert.ok(neon.prompt.includes(needle), needle);
  }
  assert.ok(!/Execution autonomy/i.test(neon.prompt), 'the HQ delegation layer adds the Neon line once');
  for (const profile of ['neon-xhigh', 'agy-opus-medium', 'hydrogen-high']) {
    assert.equal(packageTask({ pkg: { ...pkg, profile }, ...args }).prompt, neon.prompt, `${profile}: the brief is seat-neutral`);
  }
  assert.equal(neon.returnTo, 'Monet through the Bridge inbox: finish your turn with the hand-off slip; do not message the owner.');
  assert.equal(isVagueAcceptance('問題なく動作する'), true, 'vague acceptance is still refused');
  assert.equal(isVagueAcceptance('件数が一覧の見出しに数字で出る'), false);
  assert.ok(neon.prompt.includes('Work directly when you can; spawn subagents only when independent context, capability, or selective review justifies the split.'));
});

test('harness unhobbling guidance covers frontier high-effort seats without leaking Claude-subscription ids when claudeMax=off', () => {
  const UNHOBBLE_PREFIX = '- Harness unhobbling (';
  const unhobbleLine = (config) => advisorTask({ flow, config }).prompt.split('\n').find((line) => line.startsWith(UNHOBBLE_PREFIX));

  const on = unhobbleLine(withProfiles(['neon-high', 'neon-xhigh', 'opus-medium', 'opus-high', 'opus-max', 'agy-opus-medium', 'agy-opus-high', 'hydrogen-high'], true));
  assert.ok(on, 'unhobbling line emitted when frontier seats are allowed');
  assert.ok(on.includes('neon-high / neon-xhigh / opus-high / opus-max / agy-opus-high'));
  assert.ok(!on.includes('opus-medium') && !on.includes('hydrogen-high'), 'medium/limited seats excluded from frontier unhobbling list');
  assert.ok(on.includes('avoid micro-step recipes, effort boosters'));

  const offCfg = withProfiles(['neon-high', 'neon-xhigh', 'agy-opus-medium', 'agy-opus-high', 'hydrogen-high'], false);
  const off = unhobbleLine(offCfg);
  assert.ok(off.includes('neon-high / neon-xhigh / agy-opus-high'));
  assert.equal(CLAUDE_SUB_ID_IN_TEXT.test(advisorTask({ flow, config: offCfg }).prompt), false);

  assert.equal(unhobbleLine(withProfiles(['agy-opus-medium', 'hydrogen-high'], false)), undefined, 'no frontier seat, no frontier unhobbling line');
});
