#!/usr/bin/env node
// `laa-bridge` operator CLI: pair, devices, revoke, status, serve, version.
//
// Pairing codes are printed to this terminal only. They are never written to a
// log, never passed as an argument to another process, and never sent to a
// model: the state file keeps the hash, this process prints the plaintext once.

import { spawn } from 'node:child_process';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  DEFAULT_SCOPES,
  IDEMPOTENCY_RETENTION_MS,
  PAIRING_TTL_MS,
  STUDIO_SCOPES,
  VERSION,
  resolvePort,
  resolveStateDir,
  expandScopes,
} from './config.mjs';
import { createStore } from './store.mjs';
import { grantInstructions, grantScopes, grantStudio, issuePairing, revokeDevice } from './pairing.mjs';
import { TASKS_USAGE, tasksCommand } from './cli-tasks.mjs';
import { HABITS_USAGE, habitsCommand } from './cli-habits.mjs';
import { DECISIONS_USAGE, decisionsCommand } from './cli-decisions.mjs';
import { FINDINGS_USAGE, findingsCommand } from './cli-findings.mjs';
import { PHONE_USE_USAGE, phoneUseCommand } from './cli-phone-use.mjs';
import { REFS_USAGE, refsCommand } from './refs/cli.mjs';
import { PROJECTS_USAGE, projectsCommand } from './cli-projects.mjs';
import { FLOW_USAGE, flowCommand, monetCommand } from './cli-flow.mjs';
import { CALENDAR_USAGE, calendarCommand } from './cli-calendar.mjs';
import { GROUPS_USAGE, groupsCommand } from './cli-groups.mjs';
import { FOLLOWUPS_USAGE, followupsCommand } from './cli-followups.mjs';
import { GOALS_USAGE, goalsCommand } from './cli-goals.mjs';
import { ALIGNMENT_USAGE, alignmentCommand } from './cli-alignment.mjs';
import { PROPOSALS_USAGE, proposalsCommand } from './cli-proposals.mjs';
import { BUSINESS_USAGE, businessCommand } from './cli-business.mjs';
import { DOTS_USAGE, dotsCommand } from './cli-dots.mjs';
import { assertTestStateDir, laneEnabled, laneMissing, PRODUCTION_PORTS } from './lane/guard.mjs';
import { laneClient } from './lane/client.mjs';

const here = dirname(fileURLToPath(import.meta.url));

const USAGE = `laa-bridge ${VERSION}

Usage:
  laa-bridge serve                         run the HTTP service (used by launchd)
  laa-bridge pair [options]                issue a one-time pairing code (10 minutes)
      --name <name>       device name recorded on the Mac (default: iPhone)
      --scopes <list>     comma list or groups (default: BRIDGE.md section 9 set)
      --ttl-minutes <n>   code lifetime (default 10, max 60)
      --json              machine-readable output
  laa-bridge devices [--json]              list paired devices
  laa-bridge revoke <device-id|prefix>     revoke one device (--reason <text>)
  laa-bridge grant <device-id|prefix> --scopes <list> --reason <text>
                                            add calendar:read, calendar:write, brain:create, brain:owner, media:write or voice:transcribe
  laa-bridge grant-studio <device-id|prefix> --reason <text>  grant Studio scopes
  laa-bridge grant-instructions <device-id|prefix> --reason <text>  grant instruction scopes
  laa-bridge status [--json]               local health check of the running service
  laa-bridge tasks <add|list|get|update|status|report|import-linear|backup|restore>
                                           owner tasks (same store as the app; see below)
  laa-bridge habits <week|history|events|add|update|archive|restore|check|uncheck>
                                           weekly habits (same store as the app; see below)
  ${REFS_USAGE}
  laa-bridge calendar <events|calendars>   read-only events for agents (see below)
  laa-bridge version

${TASKS_USAGE}
${HABITS_USAGE}
${DECISIONS_USAGE}
${FINDINGS_USAGE}
${PHONE_USE_USAGE}
${PROJECTS_USAGE}
${FLOW_USAGE}
${CALENDAR_USAGE}
${GROUPS_USAGE}
${FOLLOWUPS_USAGE}
${GOALS_USAGE}
${ALIGNMENT_USAGE}
${PROPOSALS_USAGE}
${BUSINESS_USAGE}
${DOTS_USAGE}
State directory: ${resolveStateDir()} (override with LAA_BRIDGE_STATE_DIR)
Loopback port:   ${resolvePort()} (override with LAA_BRIDGE_PORT)
`;

function fail(message, code = 1) {
  if (code === 2 && ['habits', 'finding', 'goals', 'alignment', 'proposal', 'business'].includes(process.argv[2]) && process.argv.includes('--json')) {
    process.stdout.write(`${JSON.stringify({ ok: false, error: { code: 'usage_error', message } })}\n`);
  }
  process.stderr.write(`laa-bridge: ${message}\n`);
  process.exit(code);
}

// Flags that take no value, and flags that may repeat (each occurrence is
// appended). Everything else takes exactly one value; a missing value is a usage
// error rather than a silent `true`.
const BOOLEAN_FLAGS = new Set(['json', 'all', 'dry-run', 'include-closed', 'clear-due', 'clear-minutes', 'clear-minimum', 'force', 'allow-live', 'help', 'no-other', 'pending', 'sync-linear', 'monet-log', 'open', 'claim', 'with-requirements', 'detach-requirements', 'reopen', 'waive', 'unlock', 'compliance-enabling', 'accept-all', 'complete', 'sync-sessions', 'sync-owner']);
const REPEATED_FLAGS = new Set(['link', 'option', 'image', 'rule', 'directive', 'tag']);

function parseArgs(argv) {
  const positional = [];
  const flags = {};
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === '-h') {
      flags.help = true;
      continue;
    }
    if (arg.startsWith('--')) {
      const name = arg.slice(2);
      if (BOOLEAN_FLAGS.has(name)) {
        flags[name] = true;
        continue;
      }
      const value = argv[i + 1];
      if (value === undefined || value.startsWith('--')) fail(`missing value for --${name}`, 2);
      if (REPEATED_FLAGS.has(name)) {
        flags[name] = [...(flags[name] ?? []), value];
      } else {
        flags[name] = value;
      }
      i += 1;
      continue;
    }
    positional.push(arg);
  }
  return { positional, flags };
}

function openStore() {
  return createStore({ dir: resolveStateDir(), idempotencyRetentionMs: IDEMPOTENCY_RETENTION_MS });
}

function commandPair(flags) {
  const name = (flags.name ?? 'iPhone').trim();
  if (name.length === 0 || name.length > 64) fail('--name must be 1-64 characters', 2);
  const scopes = flags.scopes ? expandScopes(flags.scopes.split(',')) : [...DEFAULT_SCOPES];
  if (scopes.length === 0) fail('--scopes must grant at least one scope', 2);
  if (scopes.some((scope) => STUDIO_SCOPES.includes(scope))) fail('use grant-studio after pairing for Studio scopes', 2);
  const ttlMinutes = flags['ttl-minutes'] === undefined ? 10 : Number(flags['ttl-minutes']);
  if (!Number.isFinite(ttlMinutes) || ttlMinutes <= 0 || ttlMinutes > 60) fail('--ttl-minutes must be 1-60', 2);

  const { code, expiresAt } = issuePairing(openStore(), {
    name,
    scopes,
    ttlMs: Math.round(ttlMinutes * 60 * 1000),
  });

  if (flags.json) {
    process.stdout.write(`${JSON.stringify({ code, name, scopes, expiresAt: new Date(expiresAt).toISOString() })}\n`);
    return;
  }
  process.stdout.write([
    '',
    `  Pairing code : ${code}`,
    `  Device name  : ${name}`,
    `  Expires      : ${new Date(expiresAt).toISOString()} (${ttlMinutes} minutes)`,
    `  Scopes       : ${scopes.join(', ')}`,
    '',
    '  Enter the code in the LAA app (or the app\'s pairing screen) now.',
    '  It works once, is stored only as a hash, and is not written to any log.',
    '',
  ].join('\n'));
}

function commandDevices(flags) {
  const state = openStore().read();
  const devices = Object.values(state.devices).sort((a, b) => a.createdAt.localeCompare(b.createdAt));
  if (flags.json) {
    process.stdout.write(`${JSON.stringify(devices.map((d) => ({
      id: d.id,
      name: d.name,
      scopes: d.scopes,
      platform: d.platform,
      createdAt: d.createdAt,
      lastUsedAt: d.lastUsedAt ?? null,
      status: d.revokedAt ? 'revoked' : 'active',
      revokedAt: d.revokedAt,
      installedBuild: d.installedBuild ?? null,
      studioGrant: d.studioGrant ?? null,
      instructionsGrant: d.instructionsGrant ?? null,
      scopeGrants: d.scopeGrants ?? [],
    })))}\n`);
    return;
  }
  if (devices.length === 0) {
    process.stdout.write('No devices paired. Run `laa-bridge pair`.\n');
    return;
  }
  for (const device of devices) {
    process.stdout.write([
      `${device.id}  ${device.revokedAt ? 'revoked' : 'active '}  ${device.name}`,
      `  created ${device.createdAt}  last used ${device.lastUsedAt ?? 'never'}${device.revokedAt ? `  revoked ${device.revokedAt}` : ''}`,
      `  scopes  ${device.scopes.join(', ')}`,
      ...(device.installedBuild ? [`  build   ${device.installedBuild.version ? `${device.installedBuild.version} (${device.installedBuild.build})` : device.installedBuild.build}  platform=${device.installedBuild.platform ?? device.platform ?? 'unknown'}  reported ${device.installedBuild.reportedAt}`] : []),
      ...(device.studioGrant ? [`  studio grant ${device.studioGrant.grantedAt} uid=${device.studioGrant.operatorUid} reason=${device.studioGrant.reason}`] : []),
      ...(device.instructionsGrant ? [`  instructions grant ${device.instructionsGrant.grantedAt} uid=${device.instructionsGrant.operatorUid} reason=${device.instructionsGrant.reason}`] : []),
      ...(device.scopeGrants ?? []).map((grant) => `  scope grant ${grant.grantedAt} uid=${grant.operatorUid} scopes=${grant.scopes.join(',')} reason=${grant.reason}`),
    ].join('\n') + '\n');
  }
}

function commandRevoke(positional, flags) {
  const target = positional[0];
  if (!target) fail('revoke needs a device id (or an unambiguous prefix of 4+ characters)', 2);
  const result = revokeDevice(openStore(), { target, reason: flags.reason });

  if (result.error) fail(result.error);
  if (flags.json) {
    process.stdout.write(`${JSON.stringify({
      deviceId: result.device.id,
      name: result.device.name,
      status: 'revoked',
      alreadyRevoked: result.alreadyRevoked,
      revokedAt: result.device.revokedAt,
    })}\n`);
    return;
  }
  process.stdout.write(
    result.alreadyRevoked
      ? `${result.device.id} (${result.device.name}) was already revoked at ${result.device.revokedAt}.\n`
      : `Revoked ${result.device.id} (${result.device.name}). Its token is rejected from the next request on.\n`,
  );
}

async function commandStatus(flags) {
  const port = resolvePort();
  const url = `http://127.0.0.1:${port}`;
  try {
    if (process.env.NODE_TEST_CONTEXT !== undefined && PRODUCTION_PORTS.includes(port)) throw laneMissing('production Bridge status');
    const response = laneEnabled()
      ? await laneClient(url, process.env.LAA_LANE_ID)('/v1/health')
      : await fetch(`${url}/v1/health`, { signal: AbortSignal.timeout(3000) });
    const body = await response.json();
    if (flags.json) {
      process.stdout.write(`${JSON.stringify({ reachable: true, port, status: response.status, ...body.data })}\n`);
      return;
    }
    process.stdout.write(`reachable on 127.0.0.1:${port}  version ${body.data.version}  uptime ${body.data.uptimeSeconds}s\n`);
  } catch (err) {
    if (flags.json) {
      process.stdout.write(`${JSON.stringify({ reachable: false, port, error: err?.code ?? err?.name ?? 'unreachable' })}\n`);
      process.exit(1);
    }
    fail(`not reachable on 127.0.0.1:${port} (${err?.cause?.code ?? err?.name ?? 'error'})`);
  }
}

function commandServe() {
  const child = spawn(process.execPath, [join(here, 'main.mjs')], { stdio: 'inherit', env: process.env });
  child.on('exit', (code, signal) => process.exit(code ?? (signal ? 1 : 0)));
}

const argv = process.argv.slice(2);
const { positional, flags } = ['groups', 'followups'].includes(argv[0])
  ? { positional: argv, flags: { help: argv.length === 2 && ['--help', '-h'].includes(argv[1]) } }
  : parseArgs(argv);
const command = positional.shift();

// Gate even CLI commands that open independent stores instead of createStore.
if (!flags.help && command && !['help', '--help', 'version'].includes(command)) {
  try {
    assertTestStateDir(resolveStateDir());
    if (laneEnabled() && (['phone-use', 'ref', 'refs', 'calendar'].includes(command)
        || (command === 'tasks' && !['add', 'list', 'get', 'update', 'status', 'report'].includes(positional[0])))) {
      throw laneMissing(`CLI ${command}`);
    }
  } catch (err) { fail(`${err.code ?? 'lane_config_unsafe'}: ${err.message}`); }
}

// Short-lived CLI invocations must mirror writes synchronously into bridge.db
// before process exit; only `serve` keeps the default async coalescing window.
if (!flags.help && command && command !== 'serve' && !process.env.LAA_BRIDGE_DB_MIRROR_DELAY_MS) {
  process.env.LAA_BRIDGE_DB_MIRROR_DELAY_MS = '0';
}

// Help must exit before any subcommand can issue credentials or mutate state.
if (flags.help) {
  process.stdout.write(USAGE);
} else switch (command) {
  case 'decide':
    process.exitCode = await decisionsCommand(positional, flags);
    break;
  case 'finding':
    process.exitCode = await findingsCommand(positional, flags);
    break;
  case 'calendar':
    process.exitCode = await calendarCommand(positional, flags);
    break;
  case 'groups':
    process.exitCode = await groupsCommand(positional);
    break;
  case 'followups':
    process.exitCode = await followupsCommand(positional);
    break;
  case 'phone-use':
    process.exitCode = await phoneUseCommand(positional, flags);
    break;
  case 'serve':
    commandServe();
    break;
  case 'pair':
    if (positional.length) fail('pair does not accept positional arguments; use --name', 2);
    commandPair(flags);
    break;
  case 'devices':
    commandDevices(flags);
    break;
  case 'revoke':
    commandRevoke(positional, flags);
    break;
  case 'grant': {
    const target = positional[0];
    if (!target || positional.length !== 1) fail('grant needs one device id or unambiguous prefix', 2);
    if (!flags.scopes) fail('grant needs --scopes', 2);
    if (!flags.reason) fail('grant needs --reason', 2);
    const requested = flags.scopes.split(',').map((scope) => scope.trim()).filter(Boolean);
    const result = grantScopes(openStore(), { target, scopes: requested, reason: flags.reason });
    if (result.error) fail(result.error);
    const { id, name, scopes } = result.device;
    process.stdout.write(flags.json
      ? `${JSON.stringify({
        deviceId: id,
        name,
        requested: result.requested,
        previousScopes: result.previousScopes,
        scopes,
        alreadyGranted: result.alreadyGranted,
        scopeGrants: result.device.scopeGrants ?? [],
      })}\n`
      : `${result.alreadyGranted ? 'Scopes already granted to' : 'Granted scopes to'} ${id} (${name}).\n  before: ${result.previousScopes.join(', ')}\n  after:  ${scopes.join(', ')}\n`);
    break;
  }
  case 'grant-instructions': {
    const target = positional[0];
    if (!target || positional.length !== 1 || !flags.reason) fail('grant-instructions needs a device id and --reason', 2);
    const result = grantInstructions(openStore(), { target, reason: flags.reason });
    if (result.error) fail(result.error);
    process.stdout.write(`${JSON.stringify({ deviceId: result.device.id, scopes: result.device.scopes, alreadyGranted: result.alreadyGranted })}\n`);
    break;
  }
  case 'grant-studio': {
    const target = positional[0];
    if (!target || positional.length !== 1) fail('grant-studio needs one device id or unambiguous prefix', 2);
    if (!flags.reason) fail('grant-studio needs --reason', 2);
    const result = grantStudio(openStore(), { target, reason: flags.reason });
    if (result.error) fail(result.error);
    const { id, name, scopes } = result.device;
    process.stdout.write(flags.json ? `${JSON.stringify({ deviceId: id, name, previousScopes: result.previousScopes, scopes, alreadyGranted: result.alreadyGranted, studioGrant: result.device.studioGrant ?? null })}\n` :
      `${result.alreadyGranted ? 'Studio scopes already granted to' : 'Granted Studio scopes to'} ${id} (${name}).\n  before: ${result.previousScopes.join(', ')}\n  after:  ${scopes.join(', ')}\n`);
    break;
  }
  case 'status':
    await commandStatus(flags);
    break;
  case 'tasks':
    process.exitCode = await tasksCommand(positional, flags);
    break;
  case 'habits':
    process.exitCode = habitsCommand(positional, flags);
    break;
  case 'goals':
    process.exitCode = await goalsCommand(positional, flags);
    break;
  case 'alignment':
    process.exitCode = await alignmentCommand(positional, flags);
    break;
  case 'proposal':
    process.exitCode = await proposalsCommand(positional, flags);
    break;
  case 'business':
    process.exitCode = await businessCommand(positional, flags);
    break;
  case 'dots':
    process.exitCode = await dotsCommand(positional, flags);
    break;
  case 'ref':
    process.exitCode = refsCommand(['ref', ...positional], flags);
    break;
  case 'projects':
    process.exitCode = await projectsCommand(positional, flags);
    break;
  case 'flow':
    process.exitCode = await flowCommand(positional, flags);
    break;
  case 'monet':
    process.exitCode = await monetCommand(positional, flags);
    break;
  case 'refs':
    process.exitCode = refsCommand(['refs', ...positional], flags);
    break;
  case 'version':
    process.stdout.write(`${VERSION}\n`);
    break;
  case undefined:
  case 'help':
  case '--help':
    process.stdout.write(USAGE);
    break;
  default:
    fail(`unknown command: ${command}\n\n${USAGE}`, 2);
}
