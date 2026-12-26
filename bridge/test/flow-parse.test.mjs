import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { detectStaffConflicts, isNearDuplicateText, isShallowRationale, isUngroundedEvidence, isVagueAcceptance, parseDesign, parseMeetingReply, parseSlip, parseVerdict } from '../src/flow/parse.mjs';
import { loadFlowConfig, needsAdvisor, pickAdvisor, validateFlowConfig } from '../src/flow/config.mjs';
const AFTER_WINDOW = Date.parse('2026-12-27T00:00:00Z');
import { parseRoster, pickStaff } from '../src/flow/staffing.mjs';
import { advisorRepair, advisorTask, clipBytes, packageTask, staffPrompt, synthesizeDesign, verifyPrompt } from '../src/flow/prompts.mjs';

const fenced = (value) => `設計です。\n\n\`\`\`json\n${JSON.stringify(value, null, 1)}\n\`\`\`\n`;
const design = (over = {}) => ({ schema: 'laa.design.v1', summary: '一覧に件数を出す',
  requirements: [{ title: '件数を出す', details: '一覧の見出しに件数', acceptance: [{ id: 'a1', text: '見出しに件数が出る', check: 'アプリで一覧を開く' }] }],
  packages: [{ id: 'wp1', requirement: 0, title: 'Bridge｜件数を返す', profile: 'opus-medium', repo: '/Users/laa/dev/hermes-conduit', owns: ['bridge/src/x.mjs'], after: [],
    purpose: 'count', completion: 'count returned', scope: 'bridge only', prompt: 'add the count', verification: 'node --test' }],
  risks: ['none'], ownerDecisions: [], ...over });
const profiles = { allowedProfiles: ['opus-medium', 'opus-high', 'deepseek-flash-high'], defaultProfile: 'opus-medium' };

test('hand-off slip: fields, the last RESULT wins, a missing slip is reported as missing', () => {
  const text = '作業しました。\n\nRESULT: partial\nRESULT: done\nCHANGED: bridge/src/x.mjs — 3f89350\nVERIFIED: node --test — 12 pass\n  second line\nRESIDUAL: none\nNEEDS_OWNER: none';
  const parsed = parseSlip(text);
  assert.equal(parsed.present, true);
  assert.equal(parsed.result, 'done');
  assert.equal(parsed.slip.CHANGED, 'bridge/src/x.mjs — 3f89350');
  assert.equal(parsed.slip.VERIFIED, 'node --test — 12 pass\nsecond line');
  assert.equal(parsed.needsOwner, false);
  assert.equal(parsed.hasResidual, false);
  assert.equal(parseSlip('終わりました。').present, false);
  assert.equal(parseSlip('RESULT: blocked\nNEEDS_OWNER: money — 課金してよいか — yes/no — no').needsOwner, true);
  assert.equal(parseSlip('RESULT: done\nRESIDUAL:\n- daemon reload pending\n- disk < 84GB\nNEEDS_OWNER: none').hasResidual, true);
  assert.equal(parseSlip('RESULT: done\nRESIDUAL:\n\n- step 2 pending\nNEEDS_OWNER: none').hasResidual, true);
  assert.equal(parseSlip('RESULT: done\nRESIDUAL: resolved\nNEEDS_OWNER: なし').hasResidual, false);
  assert.equal(parseSlip('RESULT: done\nRESIDUAL: なし\nNEEDS_OWNER: none').hasResidual, false);
});

test('meeting reply: the protocol block plus scope and acceptance bullets', () => {
  const { ok, reply } = parseMeetingReply('POSITION: go — 実現できる\nEVIDENCE: src を読んだ\nSCOPE: Bridge のみ\nRISK: 既存の一覧が遅くなる\nALTERNATIVE: none\nASK: none\nACCEPTANCE:\n- 件数が出る\n- テストが通る\n');
  assert.equal(ok, true);
  assert.equal(reply.position, 'go — 実現できる');
  assert.equal(reply.scope, 'Bridge のみ');
  assert.deepEqual(reply.acceptance, ['件数が出る', 'テストが通る']);
  assert.equal(parseMeetingReply('すみません、わかりません').ok, false);
});

test('design: the last valid block is used and bounded', () => {
  const parsed = parseDesign(`\`\`\`json\n{"schema":"other"}\n\`\`\`\n${fenced(design())}`, profiles);
  assert.equal(parsed.ok, true);
  assert.equal(parsed.design.packages[0].profile, 'opus-medium');
  assert.equal(parsed.design.requirements[0].acceptance[0].check, 'アプリで一覧を開く');
  assert.equal(parseDesign('no block here', profiles).error, 'design_block_missing');
});

test('design: a retired or unknown route falls back to the configured profile', () => {
  for (const profile of ['swe-high', 'sol-high', 'astra-max', 'neon-high', undefined]) {
    const parsed = parseDesign(fenced(design({ packages: [{ ...design().packages[0], profile }] })), profiles);
    assert.equal(parsed.ok, true);
    assert.equal(parsed.design.packages[0].profile, 'opus-medium');
  }
  assert.equal(parseDesign(fenced(design({ packages: [{ ...design().packages[0], profile: 'deepseek-flash-high' }] })), profiles).design.packages[0].profile, 'deepseek-flash-high');
});

test('design: refused shapes', () => {
  const pkg = design().packages[0];
  const bad = (over) => parseDesign(fenced(design(over)), profiles);
  assert.equal(bad({ packages: [{ ...pkg, repo: '/etc' }] }).error, 'package_wp1_repo_outside_root');
  assert.equal(bad({ packages: [{ ...pkg, after: ['wp9'] }] }).error, 'package_wp1_after_unknown');
  assert.equal(bad({ packages: [{ ...pkg, after: ['wp2'] }, { ...pkg, id: 'wp2', after: ['wp1'] }] }).error, 'package_order_cycle');
  assert.equal(bad({ packages: [pkg, pkg] }).error, 'package_ids_not_distinct');
  assert.equal(bad({ requirements: [{ title: '受入なし', acceptance: [] }] }).error, 'requirement_0_acceptance_count_invalid');
  assert.equal(bad({ requirements: [...design().requirements, { title: '宙に浮く要件', acceptance: [{ text: 'x' }] }] }).error, 'requirement_1_has_no_package');
  assert.equal(bad({ packages: [{ ...pkg, prompt: '' }] }).error, 'package_prompt_required');
  assert.equal(bad({ ownerDecisions: [{ title: '色', options: ['赤'] }] }).error, 'decision_options_invalid');
});

test('verdict: each kind carries what applying it needs', () => {
  assert.equal(parseVerdict({ verdict: 'verified', note: '実物を確認', acceptance: [{ id: 'a1', status: 'passed' }] }).verdict, 'verified');
  assert.throws(() => parseVerdict({ verdict: 'verified' }), /verdict_note_required/);
  assert.throws(() => parseVerdict({ verdict: 'verified', note: '確認', acceptance: [{ id: 'a1', status: 'failed' }] }), /verified_with_failed_item/);
  assert.throws(() => parseVerdict({ verdict: 'rework' }), /followup_required/);
  assert.throws(() => parseVerdict({ verdict: 'needs_owner', note: '確認' }), /decision_required/);
  assert.throws(() => parseVerdict({ verdict: 'approved' }), /verdict_invalid/);
  assert.throws(() => parseVerdict({ verdict: 'noted', extra: 1 }), /verdict_field_unknown/);
  assert.throws(() => parseVerdict({ verdict: 'noted', note: '二行\nです' }), /verdict_note_invalid.*no newlines/);
  assert.throws(() => parseVerdict({ verdict: 'verified', note: 'あ'.repeat(201) }), /verdict_note_invalid.*1\.\.200 chars, got 201/);
  assert.throws(() => parseVerdict({ verdict: 'verified', note: '確認', acceptance: [{ id: 'a1', status: 'passed', note: 'x'.repeat(201) }] }), /verdict_acceptance_note_invalid.*1\.\.200 chars, got 201/);
  assert.throws(() => parseVerdict({ verdict: 'verified', note: '確認', stages: { stage2: { status: 'passed', evidence: 'e'.repeat(601) } } }), /verdict_stage2_evidence_invalid.*max 600 UTF-8 bytes, got 601/);
  assert.throws(() => parseVerdict({ verdict: 'verified', note: '確認', residualDisposition: [{ item: '残件', action: 'deferred_next_release' }] }), /verdict_residual_disposition_invalid.*finding\|requirement\|rework\|decision\|drop.*deferred_next_release/);
  const owner = parseVerdict({ verdict: 'needs_owner', note: '色が決まらない', decision: { title: '色', options: ['赤', '青'], recommended: 1, impact: '【必ず社長：ブランドの好み】色' } });
  assert.deepEqual(owner.decision.options, ['赤', '青']);
  assert.equal(owner.decision.summary, '色が決まらない');
  assert.deepEqual(parseVerdict({ verdict: 'noted', report: { result: '完了  です', verification: 'x' } }).report, { result: '完了 です', verification: 'x', residual: '' });
});

test('config: Astra and Neon advise, only eligible subscription profiles can implement', () => {
  const config = loadFlowConfig({ file: '/nonexistent/requirement-flow.json', apiOverride: false, claudeMax: true, now: AFTER_WINDOW });
  assert.deepEqual(config.advisorProfiles.map((item) => [item.profile, item.enabled]), [
    ['pi-gpt-6.3-astra-max', true], ['neon-xhigh', true],
  ]);
  assert.equal(pickAdvisor(config), 'pi-gpt-6.3-astra-max');
  assert.equal(pickAdvisor(config, { after: 'pi-gpt-6.3-astra-max' }), 'neon-xhigh');
  assert.equal(pickAdvisor(config, { after: 'neon-xhigh' }), null);
  assert.equal(config.implementation.defaultProfile, 'neon-high');
  assert.deepEqual(config.implementation.allowedProfiles, [
    'neon-high', 'neon-xhigh',
  ]);
  assert.ok(!config.implementation.allowedProfiles.some((p) => /^(?:deepseek|dsh|pi-api|pi-gemini-api|pi-claude-api|gpt|codex|swe|opus|agy-opus|sonnet)/.test(p)));
  assert.equal(config.verifier.route, 'pi-gpt-6.3-astra-high');
  assert.equal(config.verifier.fallbackRoute, 'neon-high');
  assert.equal(needsAdvisor(config, { size: 'S', risk: [] }), false);
  assert.equal(needsAdvisor(config, { size: 'S', risk: ['money'] }), true);
  assert.equal(needsAdvisor(config, { size: 'M', risk: [] }), true);
});

test('config: retired/R1/R2 routes and unexplained switches are refused; a broken override keeps the defaults', () => {
  const base = JSON.parse(JSON.stringify(loadFlowConfig({ file: '/nonexistent', apiOverride: false, now: AFTER_WINDOW })));
  const raw = (over) => ({ ...base, advisorProfiles: base.advisorProfiles.map((item) => ({ ...item })), ...over });
  for (const profile of ['pi-gpt-6.3-astra-maxx', 'pi-gpt-6.3-astra-medium', 'pi-gpt-6.3-astra-low', 'swe-high', 'sol-high', 'astra-xhigh', 'gpt-6.2-sol-api-high', 'devin-neon-high', 'terra-fast', 'luna-high', 'deepseek-flash-high', 'deepseek-flash-max', 'pi-api-neon-high', 'pi-gemini-api-neon', 'pi-claude-api-opus', 'pi-astra-xhigh', 'pi-sol-high', 'pi-terra-low', 'pi-kimi-abliterated-high', 'pi-colab-llm', 'pi-refuseless', 'pi-opencode-go', 'other-uncensored']) {
    assert.throws(() => validateFlowConfig(raw({ implementation: { defaultProfile: profile, allowedProfiles: [profile] } }), { apiOverride: false, now: AFTER_WINDOW }), /allowedProfiles_invalid/);
    assert.throws(() => validateFlowConfig(raw({ advisorProfiles: [{ profile, enabled: true }] }), { apiOverride: false, now: AFTER_WINDOW }), /advisorProfile_invalid/);
  }
  for (const profile of ['pi-deepinfra-deepseek-flash-high', 'pi-deepseek-flash-high', 'pi-muse-ember-1.1-free-high']) {
    assert.throws(() => validateFlowConfig(raw({ implementation: { defaultProfile: 'pi-gpt-6.3-astra-high', allowedProfiles: ['pi-gpt-6.3-astra-high', profile] } }), { apiOverride: false, now: AFTER_WINDOW }), /allowedProfiles_invalid/);
  }
  assert.throws(() => validateFlowConfig(raw({ verifier: { profile: 'laa-monet', route: 'neon-high', fallbackRoute: 'deepseek-flash-high' } }), { apiOverride: false, now: AFTER_WINDOW }), /verifier_fallbackRoute_invalid/);
  assert.throws(() => validateFlowConfig(raw({ advisorProfiles: [{ profile: 'mythos-high', enabled: true }, { profile: 'neon-high', enabled: false }] }), { apiOverride: false, now: AFTER_WINDOW }), /neon-high_reason_required/);
  assert.throws(() => validateFlowConfig(raw({ advisorProfiles: [{ profile: 'neon-high', enabled: false, reason: 'x' }] }), { apiOverride: false, now: AFTER_WINDOW }), /none_enabled/);
  assert.throws(() => validateFlowConfig(raw({ exhaustionFallback: 'swe-high' }), { apiOverride: false, now: AFTER_WINDOW }), /unknown_config_key/);
  assert.throws(() => validateFlowConfig(raw({ implementation: { ...base.implementation, exhaustionFallback: 'swe-high' } }), { apiOverride: false, now: AFTER_WINDOW }), /unknown_implementation_key/);
  const dir = mkdtempSync(join(tmpdir(), 'flow-config-'));
  try {
    const file = join(dir, 'requirement-flow.json');
    writeFileSync(file, JSON.stringify({ maxRework: 1, implementation: { allowedProfiles: ['neon-high'] } }));
    const merged = loadFlowConfig({ file, apiOverride: false, now: AFTER_WINDOW });
    assert.equal(merged.maxRework, 1);
    assert.equal(merged.implementation.defaultProfile, 'neon-high');
    assert.deepEqual(merged.implementation.allowedProfiles, ['neon-high']);
    assert.deepEqual(merged.problems, []);
    writeFileSync(file, JSON.stringify({ implementation: { defaultProfile: 'swe-max', allowedProfiles: ['swe-max'] } }));
    const kept = loadFlowConfig({ file, apiOverride: false, now: AFTER_WINDOW });
    assert.equal(kept.implementation.defaultProfile, 'neon-high');
    assert.match(kept.problems[0], /override_ignored/);
    // Switching the adviser to Neon after the contract is one edit.
    writeFileSync(file, JSON.stringify({ advisorProfiles: [{ profile: 'neon-high', enabled: true }, { profile: 'mythos-high', enabled: true }] }));
    assert.equal(pickAdvisor(loadFlowConfig({ file, apiOverride: false, now: AFTER_WINDOW })), 'neon-high');
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

const ROSTER = `version: 1
roles:
  - id: monet
    name: Monet
    company: { seat: chair, work: [orchestration], lens: "依頼の整理" }
  - id: cto
    name: Ada
    title: 開発・インフラ・検証
    company: { seat: member, work: [implementation, review], lens: "実現性・保守の重さ・失敗時の挙動" }
    status: standby          # comment
  - id: cfo
    name: Morgan
    company: { seat: member, work: [judgment], lens: "費用・資金への影響" }
    confidential: true
  - id: cpo
    name: Kepler
    company: { seat: member, work: [normal_parent], lens: "依存の順番・滞留・完了の証拠" }
  - id: cro
    name: Shannon
    company: { seat: member, work: [x_research], lens: "外部環境の事実" }
  - id: argus
    name: Argus
    company: { seat: member, work: [trade], lens: "無効条件・損失の上限" }
  - id: cso
    name: Talos
    company: { seat: member, work: [security], lens: "権限・秘密・外部への出口" }
  - id: researcher
    name: Fermi
    company: { seat: internal, work: [subagent], lens: "一次情報" }
`;

test('staffing: members only, chosen by risk and wording, the same request always the same staff', () => {
  const roster = parseRoster(ROSTER);
  assert.deepEqual(roster.map((role) => role.id), ['monet', 'cto', 'cfo', 'cpo', 'cro', 'argus', 'cso', 'researcher']);
  assert.equal(roster.find((role) => role.id === 'cto').lens, '実現性・保守の重さ・失敗時の挙動');
  assert.equal(roster.find((role) => role.id === 'cfo').confidential, true);
  const pick = (request, extra = {}) => pickStaff({ request, roster, ...extra });
  const app = pick({ title: 'Work一覧に件数を出す', details: 'アプリの画面を直す', repo: '/Users/laa/dev/hermes-conduit' });
  assert.deepEqual(app.map((row) => row.role), ['cto', 'cpo']);
  assert.equal(app[0].profile, 'laa-cto');
  const money = pick({ title: '定額プランを見直す', details: null }, { risk: ['money', 'trade', 'auth'], size: 'L' });
  assert.deepEqual(money.map((row) => row.role), ['cfo', 'argus', 'cso']);
  assert.equal(money.find((row) => row.role === 'cfo').titleOnly, true);
  assert.equal(money.find((row) => row.role === 'cso').titleOnly, false);
  const many = pick({ title: 'コードを直し、費用を調査して比較し、権限と順番を整理、売買の記録も', details: null }, { size: 'L' });
  assert.equal(many.length, 4);
  assert.ok(!many.some((row) => ['monet', 'researcher'].includes(row.role)));
  assert.deepEqual(pick({ title: 'お礼の文面', details: null }, { size: 'S' }).map((row) => row.role), ['cto', 'cpo']);
  assert.deepEqual(pick({ title: 'コードを直す', details: null }), pick({ title: 'コードを直す', details: null }));
  assert.deepEqual(pickStaff({ request: { title: 'x' }, roster: [] }), []);
});

test('prompts: the confidential member gets the title only; briefs carry the hand-off contract and stay inside the byte limit', () => {
  const flow = { id: 'flw_000000000001', size: 'M', risk: ['money'], request: { title: '定額を見直す', details: '内訳: 秘密の金額 12,345円', repo: null }, staff: [] };
  const cfo = staffPrompt({ member: { role: 'cfo', name: 'Morgan', lens: '費用', titleOnly: true }, flow });
  assert.ok(!cfo.includes('12,345'));
  assert.ok(cfo.includes('定額を見直す') && cfo.includes('ACCEPTANCE:'));
  assert.ok(staffPrompt({ member: { role: 'cto', name: 'Ada', lens: '実現性', titleOnly: false }, flow }).includes('12,345'));
  const config = { ...loadFlowConfig({ file: '/nonexistent', apiOverride: false, claudeMax: true, now: AFTER_WINDOW }), now: AFTER_WINDOW };
  const big = { ...flow, request: { ...flow.request, details: 'あ'.repeat(2700), ownerText: 'い'.repeat(2700) } };
  const advisor = advisorTask({ flow: big, config });
  assert.ok(Buffer.byteLength(advisor.prompt) <= 16_384);
  assert.ok(advisor.prompt.includes('laa.design.v1') && advisor.prompt.includes('neon-high, neon-xhigh. Default neon-high'));
  assert.ok(advisor.prompt.includes('staffSynthesis') && advisor.prompt.includes('NEVER rubber-stamp or concatenate staff opinions verbatim'));
  assert.ok(advisor.prompt.includes('Wait for Google quota recovery'));
  assert.doesNotMatch(advisor.prompt, /pi-gpt-|pi-api-|hydrogen-|helium-|carbon-|opus-/);
  assert.ok(advisor.prompt.includes('Leave delegation entirely to each parent'));
  assert.doesNotMatch(advisor.prompt, /sol-|pi-gpt-(?!6\.3-astra-)|mythos-high|child-only SWE/iu);
  for (const needle of [
    '【必ず社長：本人の物理操作】',
    '【必ず社長：本人認証】',
    '【必ず社長：実口座の売買開始】',
    '【必ず社長：最終採用】',
    'new billing/contract/external publish/irreversible deletion action',
    'design, technical or audio-source selection, parameters, verification start, implementation approach',
    'record under risks or in the package prompt',
  ]) {
    assert.ok(advisor.prompt.includes(needle), `advisor prompt missing: ${needle}`);
  }
  assert.ok(advisor.prompt.endsWith('```'), 'advisor prompt should not clip closing fence');
  const verifier = verifyPrompt({
    event: { id: 'evt_1', kind: 'session.returned', sessionId: 'ses_1', origin: 'laa-bridge' },
    packet: { title: '実装｜テスト', session: { id: 'ses_1', phase: 'awaiting_review' }, slipPresent: true, claimedResult: 'done', slip: { RESULT: 'done' }, lastMessage: 'done', lastMessageChars: 4 },
  });
  for (const needle of [
    '【必ず社長：本人の物理操作】',
    '【必ず社長：本人認証】',
    '【必ず社長：実口座の売買開始】',
    '【必ず社長：最終採用】',
    'new billing/contract/external publish/irreversible deletion action',
    'choose verified or rework',
    'raises a 【任せられる】 decision instead',
  ]) {
    assert.ok(verifier.includes(needle), `verify prompt missing: ${needle}`);
  }
  const brief = packageTask({ pkg: { id: 'wp1', profile: 'neon-high', title: 'Bridge｜件数', prompt: 'do it', repo: '/Users/laa/dev/hermes-conduit', owns: ['bridge/src/x.mjs'], after: [], purpose: 'p', completion: 'c', scope: 's', verification: 'node --test' },
    design: { summary: '要約' }, requirement: { title: '件数を出す', acceptance: [{ id: 'a1', text: '件数が出る', check: '一覧を開く' }] }, decisions: [{ title: '色', answer: '青' }] });
  for (const needle of ['TASK: Bridge｜件数', 'OWNED FILES', '- bridge/src/x.mjs', 'DONE CONDITION: c', 'a1: 件数が出る — check: 一覧を開く', 'VERIFICATION YOU MUST RUN BEFORE RETURNING: node --test', 'SEAT & DISPATCH POLICY (enforced by laa-quota-gate)', 'hq/harness/models.py --resolve <role>', 'laa-quota-gate', 'Read back provider, model, and effort of every start.', 'RETURN FORMAT', 'FRICTION', '- 色: 青']) {
    assert.ok(brief.prompt.includes(needle), needle);
  }
  assert.ok(!brief.prompt.includes('dec_329268062cd96875'));
  assert.ok(!brief.prompt.includes('2026-12-08'));
  assert.ok(!brief.prompt.includes('CVP boundary'));
  const mythosBrief = packageTask({ pkg: { id: 'wp2', profile: 'mythos-high', title: '設計｜重要デザイン', prompt: 'design direction', repo: '/Users/laa/dev/hermes-conduit', owns: ['docs/x.md'], after: [], purpose: 'p', completion: 'c', scope: 's', verification: 'check' },
    design: { summary: '要約' }, requirement: { title: '重要デザイン', acceptance: [{ id: 'a1', text: '方向性が決まる', check: '実物を見る' }] }, decisions: [], claudeMax: true });
  assert.doesNotMatch(mythosBrief.prompt, /CVP boundary/);
  assert.match(mythosBrief.prompt, /Keep the assigned Neon parent/);
  assert.equal(clipBytes('あいうえお', 9), 'あい…');
  assert.equal(Buffer.byteLength(clipBytes('あ'.repeat(100), 30)) <= 30, true);
});

test('staffSynthesis: parseDesign validates synthesis and long prompts (up to 12KB); synthesizeDesign deduplicates and filters vague bullets', () => {
  const longPrompt = '詳細な実装手順。'.repeat(400); // ~9600 bytes UTF-8 (>6000, <=12000)
  const okLong = parseDesign(fenced(design({
    packages: [{ ...design().packages[0], prompt: longPrompt }],
    staffSynthesis: [
      { role: 'cto', decision: 'adopted', rationale: 'Bridge境界が現行設計と一致するため採用' },
      { role: 'cos', decision: 'rejected', rationale: '既存依頼と重複するためスコープから除外' },
    ],
  })), { ...profiles, staffRoles: ['cto', 'cos'], requireStaffSynthesis: true });
  assert.equal(okLong.ok, true);
  assert.equal(okLong.design.staffSynthesis.length, 2);

  const missingSynth = parseDesign(fenced(design()), { ...profiles, staffRoles: ['cto'], requireStaffSynthesis: true });
  assert.equal(missingSynth.ok, false);
  assert.equal(missingSynth.error, 'staff_synthesis_required');

  const missingRole = parseDesign(fenced(design({
    staffSynthesis: [{ role: 'cto', decision: 'adopted', rationale: '採用' }],
  })), { ...profiles, staffRoles: ['cto', 'cso'], requireStaffSynthesis: true });
  assert.equal(missingRole.ok, false);
  assert.equal(missingRole.error, 'staff_synthesis_missing_roles:cso');

  const cfg = loadFlowConfig({ file: '/nonexistent', apiOverride: false, now: AFTER_WINDOW });
  const synth = synthesizeDesign({
    config: cfg,
    flow: {
      request: { title: '通知の重複を抑止する', details: '同じ通知を二度送らない', repo: null },
      staff: [
        { role: 'cto', state: 'done', position: 'go', scope: 'notify層のみ', risk: '再送遅延', acceptance: ['同一キーの通知が1回のみ送信される', '問題なく動作する'] },
        { role: 'cos', state: 'done', position: 'go', scope: '重複整理', risk: '再送遅延', acceptance: ['同一キーの通知が1回のみ送信される'] },
      ],
    },
  });
  assert.deepEqual(synth.requirements[0].acceptance.map((a) => a.text), ['同一キーの通知が1回のみ送信される']);
  assert.equal(synth.staffSynthesis.length, 2);
  assert.equal(synth.staffSynthesis[0].decision, 'modified');
  assert.equal(synth.staffSynthesis[1].decision, 'rejected');
  assert.equal(synth.risks.length, 1);
});

test('opinion synthesis gate: conflicting staff, duplicates, hollow rationales, vague acceptance, and ungrounded evidence', () => {
  // 1. Helper boundary checks
  assert.equal(isVagueAcceptance('問題なく動作する'), true);
  assert.equal(isVagueAcceptance('適切に対応する。'), true);
  assert.equal(isVagueAcceptance('改善する'), true);
  assert.equal(isVagueAcceptance('works fine'), true);
  assert.equal(isVagueAcceptance('node --test が全件passしexit 0で終了する'), false);
  assert.equal(isShallowRationale('採用'), true);
  assert.equal(isShallowRationale('OK'), true);
  assert.equal(isShallowRationale('問題なし。'), true);
  assert.equal(isShallowRationale('既存テストの境界を守るためBridge側のみ修正採用'), false);
  assert.equal(isUngroundedEvidence('UNVERIFIED'), true);
  assert.equal(isUngroundedEvidence('未確認: おそらく設定が原因'), true);
  assert.equal(isUngroundedEvidence(''), false);
  assert.equal(isUngroundedEvidence(undefined), false);
  assert.equal(isUngroundedEvidence('UNVERIFIED: bridge/src/flow/parse.mjs L90 を確認済み'), false);
  assert.equal(isNearDuplicateText('同一キーの通知が1回のみ送信される', '同一キーの通知が1回だけ送信される'), true);
  assert.equal(isNearDuplicateText('ctoが確認できる', 'cosが確認できる'), false);

  // 2. parseDesign rejects duplicate roles, shallow rationales, vague acceptance, and duplicate acceptance
  assert.equal(parseDesign(fenced(design({
    staffSynthesis: [
      { role: 'cto', decision: 'adopted', rationale: 'Bridge分離を採用' },
      { role: 'cto', decision: 'modified', rationale: '二重登録テスト' },
    ],
  })), { ...profiles, staffRoles: ['cto'], requireStaffSynthesis: true }).error, 'staff_synthesis_duplicate_role:cto');

  assert.equal(parseDesign(fenced(design({
    staffSynthesis: [{ role: 'cto', decision: 'adopted', rationale: '採用' }],
  })), { ...profiles, staffRoles: ['cto'], requireStaffSynthesis: true }).error, 'staff_synthesis_rationale_shallow:cto');

  assert.equal(parseDesign(fenced(design({
    requirements: [{ title: '通知を直す', acceptance: [{ id: 'a1', text: '問題なく動作する', check: null }] }],
  })), profiles).error, 'requirement_0_acceptance_vague:a1');

  assert.equal(parseDesign(fenced(design({
    requirements: [{
      title: '通知の重複抑止',
      acceptance: [
        { id: 'a1', text: '同一キーの通知が1回のみ送信される', check: 'node --test' },
        { id: 'a2', text: '同一キーの通知が1回だけ送信される', check: 'node --test' },
      ],
    }],
  })), profiles).error, 'requirement_0_acceptance_duplicate:a2');

  // 3. Conflicting staff (stop vs go / disagree): blindly adopting both is rejected; resolving trade-off passes
  const conflictingStaff = [
    { role: 'cto', state: 'done', position: 'stop — 既存API契約を壊すため別エンドポイントに分離すべき', evidence: 'bridge/src/routes/flow.mjs を確認済み' },
    { role: 'cos', state: 'done', position: 'go — 既存エンドポイントへそのままフィールドを追加', evidence: '既存利用箇所を確認済み' },
  ];
  assert.equal(detectStaffConflicts(conflictingStaff).hasConflict, true);
  assert.equal(parseDesign(fenced(design({
    staffSynthesis: [
      { role: 'cto', decision: 'adopted', rationale: '既存API契約の保護を採用する' },
      { role: 'cos', decision: 'adopted', rationale: '既存エンドポイントへの追加も採用する' },
    ],
  })), { ...profiles, staffRoles: ['cto', 'cos'], staff: conflictingStaff, requireStaffSynthesis: true }).error, 'staff_synthesis_conflict_unresolved');

  const resolvedConflict = parseDesign(fenced(design({
    staffSynthesis: [
      { role: 'cto', decision: 'adopted', rationale: '既存API互換を守るため後方互換を維持する方針を採用' },
      { role: 'cos', decision: 'modified', rationale: '直接上書きは退け、任意フィールドとして追加する形へ修正採用' },
    ],
  })), { ...profiles, staffRoles: ['cto', 'cos'], staff: conflictingStaff, requireStaffSynthesis: true });
  assert.equal(resolvedConflict.ok, true);

  // 4. Ungrounded (UNVERIFIED) staff proposal: blind adoption rejected; rejection or verified-caveat modification passes
  const ungroundedStaff = [
    { role: 'cio', state: 'done', position: 'change — 外部キャッシュ層を新設すべき', evidence: 'UNVERIFIED' },
  ];
  assert.equal(parseDesign(fenced(design({
    staffSynthesis: [{ role: 'cio', decision: 'adopted', rationale: '外部キャッシュ層をそのまま追加する' }],
  })), { ...profiles, staffRoles: ['cio'], staff: ungroundedStaff, requireStaffSynthesis: true }).error, 'staff_synthesis_ungrounded_adoption:cio');

  assert.equal(parseDesign(fenced(design({
    staffSynthesis: [{ role: 'cio', decision: 'rejected', rationale: '根拠がUNVERIFIEDかつ今回の依頼範囲外のため却下' }],
  })), { ...profiles, staffRoles: ['cio'], staff: ungroundedStaff, requireStaffSynthesis: true }).ok, true);

  // 5. advisorTask includes evidence & conflict banner; advisorRepair emits targeted hints; packageTask surfaces staff triage
  const cfg = { ...loadFlowConfig({ file: '/nonexistent', apiOverride: false, now: AFTER_WINDOW }), now: AFTER_WINDOW };
  const adv = advisorTask({
    config: cfg,
    flow: {
      id: 'flw_000000000002', size: 'M', risk: [],
      request: { title: '通知の重複抑止', details: '重複通知を防ぐ', repo: '/Users/laa/dev/hermes-conduit' },
      staff: [
        ...conflictingStaff,
        { role: 'cio', state: 'done', position: 'change — キャッシュ追加', evidence: 'UNVERIFIED', scope: '外部層', risk: 'none', acceptance: [] },
      ],
    },
  });
  assert.ok(adv.prompt.includes('[CONFLICT DETECTED:'));
  assert.ok(adv.prompt.includes('evidence: bridge/src/routes/flow.mjs を確認済み'));
  assert.ok(adv.prompt.includes('evidence [UNGROUNDED]: UNVERIFIED'));
  assert.ok(advisorRepair('staff_synthesis_conflict_unresolved').includes('modified or rejected'));
  assert.ok(advisorRepair('staff_synthesis_rationale_shallow:cto').includes('rubber-stamp'));
  assert.ok(advisorRepair('staff_synthesis_ungrounded_adoption:cio').includes('UNVERIFIED'));
  assert.ok(advisorRepair('requirement_0_acceptance_vague:a1').includes('observable'));
  assert.ok(advisorRepair('requirement_0_acceptance_duplicate:a2').includes('Deduplicate'));

  const briefWithTriage = packageTask({
    pkg: { id: 'wp1', profile: 'neon-high', title: 'Bridge｜重複抑止', prompt: 'implement', repo: '/Users/laa/dev/hermes-conduit', owns: ['bridge/src/x.mjs'], after: [], purpose: 'p', completion: 'c', scope: 's', verification: 'node --test' },
    design: { summary: '重複を抑止', staffSynthesis: [{ role: 'cio', decision: 'rejected', rationale: '範囲外のキャッシュ新設は却下' }] },
    requirement: { title: '通知の重複抑止', acceptance: [{ id: 'a1', text: '同一キーが1回のみ送信される', check: 'node --test' }] },
  });
  assert.ok(briefWithTriage.prompt.includes('Staff triage'));
  assert.ok(briefWithTriage.prompt.includes('cio [rejected]: 範囲外のキャッシュ新設は却下'));

  // 6. synthesizeDesign handles stop + guardrail, ungrounded evidence, near-duplicates, and rejected notes
  const synth = synthesizeDesign({
    config: cfg,
    flow: {
      request: { title: '通知の重複を抑止する', details: '同じ通知を二度送らない', repo: null },
      staff: [
        { role: 'cto', state: 'done', position: 'stop — 既存トークン検証を外さないこと', evidence: 'bridge/src/auth.mjs 確認済み', scope: 'notify層のみ', risk: '認証バイパス', acceptance: ['同一キーの通知が1回のみ送信される', '適切に対応する'] },
        { role: 'cos', state: 'done', position: 'go — 通知キーの重複排除', evidence: '運用ログ確認済み', scope: '重複整理', risk: '認証バイパス', acceptance: ['同一キーの通知が1回だけ送信される'] },
        { role: 'cio', state: 'done', position: 'change — 別DBへ移行', evidence: 'UNVERIFIED', scope: 'DB移行', risk: 'none', acceptance: ['別DBで通知履歴が保存される'] },
      ],
    },
  });
  assert.deepEqual(synth.requirements[0].acceptance.map((a) => a.text), ['同一キーの通知が1回のみ送信される']);
  assert.equal(synth.staffSynthesis.find((e) => e.role === 'cto').decision, 'modified');
  assert.equal(synth.staffSynthesis.find((e) => e.role === 'cos').decision, 'rejected');
  assert.equal(synth.staffSynthesis.find((e) => e.role === 'cio').decision, 'rejected');
  assert.ok(synth.packages[0].prompt.includes('cio [rejected]:'));
  assert.ok(synth.risks.some((r) => r.includes('stop concern')));
  assert.ok(synth.risks.some((r) => r.includes('unverified evidence')));
});


test('oversized Japanese contributions retain every returned role in the digest, schema and repair', () => {
  const roles = ['cto', 'argus', 'cpo', 'cro'];
  const long = '長い説明'.repeat(1000);
  const staff = roles.map(role => ({ role, state: 'done', position: role + long, evidence: long, risk: long }));
  staff.push({ role: 'cfo', state: 'failed' });
  const flow = { request: { title: '調査', details: long, ownerText: long + '。' }, size: 'L', risk: [], staff };
  const config = { ...loadFlowConfig({ file: '/nonexistent/requirement-flow.json', apiOverride: false, now: AFTER_WINDOW }), now: AFTER_WINDOW };
  const { prompt } = advisorTask({ flow, config });
  assert.ok(Buffer.byteLength(prompt) <= 15500);
  const example = JSON.parse(prompt.split('```json\n').at(-1).split('\n```')[0]);
  assert.deepEqual(example.staffSynthesis.map(row => row.role), roles);
  for (const role of roles) assert.ok(prompt.includes(`- ${role}: ${role}`));
  assert.ok(advisorRepair('requirements_count_invalid', roles).includes(roles.join(', ')));
});

test('flat acceptance overflow is never silently clipped', () => {
  for (const value of ['項目', { text: '項目' }]) {
    const text = JSON.stringify({ schema: 'laa.design.v1', requirements: Array(13).fill(value) });
    assert.equal(parseDesign(text).error, 'requirement_0_acceptance_count_invalid');
  }
});

test('design repair: a single requirement written as a flat acceptance list is accepted', () => {
  const raw = {
    schema: 'laa.design.v1', summary: 'APIルート復活',
    // Observed failure shape: requirements holds acceptance items, 7 entries (> MAX_REQUIREMENTS).
    requirements: [
      { id: 'a1', text: 'モデル一覧にGPT-6 Astra APIが表示される', check: '画面で確認' },
      { id: 'a2', text: '手動選択だけで選べる', check: 'picker' },
      { id: 'a3', text: '既定経路には出ない', check: 'test' },
      { id: 'a4', text: '1往復の応答が返る', check: 'readback' },
      { id: 'a5', text: '旧経路が復活する', check: 'cli' },
      { id: 'a6', text: '課金上限が守られる', check: 'test' },
      { id: 'a7', text: 'ZDRが維持される', check: 'config' },
    ],
    packages: [
      { id: 'p1', requirement: null, title: 'hq', profile: 'opus-medium', repo: '/Users/laa/hq', owns: ['harness/models.json'], after: [], purpose: 'p', completion: 'c', scope: 's', prompt: 'x' },
      { id: 'p2', requirement: null, title: 'bridge', profile: 'opus-medium', repo: '/Users/laa/dev/hermes-conduit', owns: ['bridge/src/x.mjs'], after: [], purpose: 'p', completion: 'c', scope: 's', prompt: 'x' },
    ],
    risks: ['cost'], ownerDecisions: ['API課金を許可するか'],
  };
  // Also exercise a fence tag named after the schema instead of `json`.
  const text = `設計です。\n\n\`\`\`laa.design.v1\n${JSON.stringify(raw)}\n\`\`\`\n`;
  const parsed = parseDesign(text, { ...profiles, requestTitle: 'GPT-6 Astra APIルート復活', requestDetails: '手動でのみ使えるようにする' });
  assert.equal(parsed.ok, true, JSON.stringify(parsed));
  assert.equal(parsed.design.requirements.length, 1);
  assert.equal(parsed.design.requirements[0].title, 'GPT-6 Astra APIルート復活');
  assert.equal(parsed.design.requirements[0].acceptance.length, 7);
  assert.equal(parsed.design.packages.length, 2);
  assert.equal(parsed.design.packages[0].requirement, 0);
  assert.equal(parsed.design.ownerDecisions.length, 1);
  assert.equal(parsed.design.ownerDecisions[0].title, 'API課金を許可するか');
});
