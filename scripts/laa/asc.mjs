#!/usr/bin/env node
// App Store Connect API from a shell: the LAA TestFlight upload's half of
// scripts/laa/testflight.sh, and a way to ask the API one question by hand.
//
//   node scripts/laa/asc.mjs GET /v1/bundleIds?filter[identifier]=com.laa-inc.laa
//   node scripts/laa/asc.mjs POST /v1/betaGroups '{"data":{...}}'
//   node scripts/laa/asc.mjs wait-build <appId> <buildNumber> <betaGroupId>
//   node scripts/laa/asc.mjs max-build-number <appId>
//   node scripts/laa/asc.mjs resolve-build-number <appId> [--candidate N] [--local-last N] [--explicit N]
//
// The key material comes only from the environment, which testflight.sh gets
// from 1Password (ASC_KEY, ASC_KEY_ID, ASC_ISSUER_ID); nothing here reads a
// file or prints a secret. A request prints {"status": <http status>,
// "body": <parsed JSON or null>} on stdout and exits 0 for any answer the API
// gave, 1 when the request itself failed. wait-build only reads. It exits 0
// once the build is VALID, not expired, really linked to the group, and
// IN_BETA_TESTING; anything else is 1, at once or at the deadline.
import crypto from 'node:crypto';

function resolveApiBase() {
  const override = process.env.ASC_TEST_API_BASE;
  if (!override) return 'https://api.appstoreconnect.apple.com';
  let parsed;
  try {
    parsed = new URL(override);
  } catch {
    console.error('asc: ASC_TEST_API_BASE is not a valid URL');
    process.exit(1);
  }
  if (parsed.protocol !== 'http:' || (parsed.hostname !== '127.0.0.1' && parsed.hostname !== '[::1]')) {
    console.error('asc: ASC_TEST_API_BASE must be a loopback http://127.0.0.1 or http://[::1] URL');
    process.exit(1);
  }
  return parsed.origin;
}

const API = resolveApiBase();
const API_ORIGIN = new URL(API).origin;
const { ASC_KEY, ASC_KEY_ID, ASC_ISSUER_ID } = process.env;

/** The ES256 bearer token Apple accepts; 20 minutes, the documented maximum. */
function token() {
  if (!ASC_KEY || !ASC_KEY_ID || !ASC_ISSUER_ID) {
    console.error('asc: ASC_KEY, ASC_KEY_ID and ASC_ISSUER_ID must be set ' +
      '(scripts/laa/testflight.sh takes them from 1Password)');
    process.exit(1);
  }
  const encode = (value) => Buffer.from(JSON.stringify(value)).toString('base64url');
  const now = Math.floor(Date.now() / 1000);
  const header = encode({ alg: 'ES256', kid: ASC_KEY_ID, typ: 'JWT' });
  const claims = encode({ iss: ASC_ISSUER_ID, iat: now, exp: now + 1200, aud: 'appstoreconnect-v1' });
  const signature = crypto.sign('sha256', Buffer.from(`${header}.${claims}`),
    { key: ASC_KEY, dsaEncoding: 'ieee-p1363' }).toString('base64url');
  return `${header}.${claims}.${signature}`;
}

/** One API call. A 404 or a 409 is an answer, not a failure. A request that got
 *  no answer ends the script, or with `tolerateNetwork` returns status 0. */
async function call(method, path, body, { tolerateNetwork = false } = {}) {
  let url;
  try {
    url = new URL(path, API);
  } catch {
    console.error(`asc: invalid API path`);
    process.exit(1);
  }
  if (url.origin !== API_ORIGIN) {
    console.error(`asc: unexpected API origin ${url.origin}`);
    process.exit(1);
  }
  let response;
  let text;
  try {
    response = await fetch(url, {
      method,
      headers: { Authorization: `Bearer ${token()}`, 'Content-Type': 'application/json' },
      body,
    });
    text = await response.text();
  } catch (error) {
    if (tolerateNetwork) return { status: 0, body: null };
    console.error(`asc: ${method} ${url.pathname} failed: ${error.message}`);
    process.exit(1);
  }
  let parsed = null;
  if (text) {
    try { parsed = JSON.parse(text); } catch { parsed = text; }
  }
  return { status: response.status, body: parsed };
}

/** Paginate all pages of a GET endpoint, guarding origin and pagination loops. */
async function listAll(initialPath) {
  const all = [];
  const seen = new Set();
  let nextPath = initialPath;
  while (nextPath) {
    const resolved = new URL(nextPath, API);
    if (resolved.origin !== API_ORIGIN) {
      console.error(`asc: unexpected pagination origin ${resolved.origin}`);
      process.exit(1);
    }
    const href = resolved.href;
    if (seen.has(href)) {
      console.error(`asc: pagination loop detected at ${resolved.pathname}`);
      process.exit(1);
    }
    seen.add(href);
    const result = await call('GET', href);
    if (result.status !== 200) {
      console.error(`asc: GET ${resolved.pathname} answered ${result.status}: ` +
        `${JSON.stringify(result.body?.errors ?? result.body)}`);
      process.exit(1);
    }
    const data = result.body?.data;
    if (Array.isArray(data)) all.push(...data);
    else if (data) all.push(data);
    nextPath = result.body?.links?.next || null;
  }
  return all;
}

function parseDigits(value, label) {
  if (typeof value !== 'string' || !/^\d+$/.test(value)) {
    console.error(`asc: ${label} must be digits, not '${value ?? ''}'`);
    process.exit(1);
  }
  return BigInt(value);
}

function utcCandidateBuildNumber() {
  const d = new Date();
  const pad = (n) => String(n).padStart(2, '0');
  return BigInt(
    `${String(d.getUTCFullYear()).slice(-2)}${pad(d.getUTCMonth() + 1)}${pad(d.getUTCDate())}` +
    `${pad(d.getUTCHours())}${pad(d.getUTCMinutes())}`
  );
}

async function fetchMaxBuildNumber(appId) {
  const builds = await listAll(
    `/v1/builds?filter[app]=${encodeURIComponent(appId)}&fields[builds]=version&limit=200`
  );
  let ascMax = 0n;
  for (const build of builds) {
    const version = String(build?.attributes?.version ?? '').trim();
    if (/^\d+$/.test(version)) {
      const value = BigInt(version);
      if (value > ascMax) ascMax = value;
    }
  }
  return { ascMax, scanned: builds.length };
}

const [command, ...args] = process.argv.slice(2);
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

if (command === 'wait-build') {
  // The upload finishes server-side minutes after xcodebuild returns: the
  // build appears as PROCESSING and then VALID (or INVALID with the reason).
  // Only once it is VALID can TestFlight hand it to a group.
  const [appId, buildNumber, groupId] = args;
  if (!appId || !buildNumber || !groupId) {
    console.error('usage: asc.mjs wait-build <appId> <buildNumber> <betaGroupId>');
    process.exit(1);
  }
  const deadline = Date.now() + Number(process.env.ASC_WAIT_SECONDS || 45 * 60) * 1000;
  let buildId = null;
  let lastState = null;
  let group = null;
  let lastProgress = null;
  while (Date.now() < deadline) {
    if (!buildId) {
      const listing = await call('GET',
        `/v1/builds?filter[app]=${appId}&filter[version]=${buildNumber}` +
        '&fields[builds]=version,processingState,expired,uploadedDate&limit=5');
      if (listing.status !== 200) {
        console.error(`asc: listing builds answered ${listing.status}: ` +
          `${JSON.stringify(listing.body?.errors ?? listing.body)}`);
        process.exit(1);
      }
      const match = (listing.body?.data ?? []).find((build) => build.attributes.version === buildNumber);
      if (!match) {
        console.log(`waiting: build ${buildNumber} has not reached App Store Connect yet`);
        await sleep(30_000);
        continue;
      }
      buildId = match.id;
    }
    const build = await call('GET', `/v1/builds/${buildId}?fields[builds]=version,processingState,expirationDate,expired`);
    const attributes = build.body?.data?.attributes;
    const state = attributes?.processingState ?? 'UNKNOWN';
    if (state !== lastState) {
      console.log(`build ${buildNumber} (${buildId}): ${state}`);
      lastState = state;
    }
    // Either signal refuses the build; without a readable expirationDate the flag alone decides.
    if (attributes?.expired || Date.parse(attributes?.expirationDate) <= Date.now()) {
      console.error(`asc: build ${buildNumber} is expired; upload a new build`);
      process.exit(1);
    }
    if (state === 'VALID') {
      // hasAccessToAllBuilds does not prove a link, and READY_FOR_BETA_TESTING
      // has not reached testers (hq/tools/APP-RELEASE.md), so read back the
      // link and the beta state. Both can lag behind VALID: keep waiting.
      // The key may not list a build's groups (GET /v1/builds/{id}/betaGroups
      // answered 403, 2026-10-29), so ask the group instead.
      if (!group) {
        const answer = await call('GET',
          `/v1/betaGroups/${groupId}?fields[betaGroups]=name,isInternalGroup,hasAccessToAllBuilds`);
        if (answer.status !== 200) {
          console.error(`asc: reading group ${groupId} answered ${answer.status}`);
          process.exit(1);
        }
        group = answer.body.data.attributes;
      }
      const linked = (await listAll(`/v1/betaGroups/${groupId}/relationships/builds?limit=200`))
        .some((b) => b.id === buildId);
      if (!linked && !(group.isInternalGroup && group.hasAccessToAllBuilds)) {
        // Nothing links a build to such a group on its own; waiting is useless.
        console.error(`asc: build ${buildNumber} is VALID but not available to ${group.name} (${groupId})`);
        console.error('asc: add this build to the group in App Store Connect; a new upload is not needed');
        process.exit(1);
      }
      const detail = await call('GET', `/v1/builds/${buildId}/buildBetaDetail`, undefined, { tolerateNetwork: true });
      const transient = [0, 404, 408, 429].includes(detail.status) || detail.status >= 500;
      if (detail.status !== 200 && !transient) {
        console.error(`asc: reading the beta detail of build ${buildNumber} answered ${detail.status}`);
        process.exit(1);
      }
      const kind = group.isInternalGroup ? 'internal' : 'external';
      const betaState = detail.status === 200
        ? detail.body?.data?.attributes?.[`${kind}BuildState`] ?? 'unknown'
        : `unread (${detail.status ? `HTTP ${detail.status}` : 'no answer'})`;
      if (linked && betaState === 'IN_BETA_TESTING') {
        console.log(`build ${buildNumber} is VALID and available to ${group.name} (${groupId}); ${kind} state ${betaState}`);
        process.exit(0);
      }
      if (['MISSING_EXPORT_COMPLIANCE', 'PROCESSING_EXCEPTION', 'EXPIRED', 'BETA_REJECTED'].includes(betaState)) {
        console.error(`asc: build ${buildNumber} cannot be tested: ${kind} state ${betaState}`);
        process.exit(1);
      }
      const progress = `${linked ? 'linked' : 'not linked'} to ${group.name}, ${kind} state ${betaState}`;
      if (progress !== lastProgress) {
        console.log(`waiting: build ${buildNumber} is ${progress}`);
        lastProgress = progress;
      }
    }
    if (state === 'INVALID' || state === 'FAILED') {
      console.error(`asc: build ${buildNumber} is ${state}; App Store Connect says why in TestFlight`);
      process.exit(1);
    }
    await sleep(30_000);
  }
  console.error(`asc: build ${buildNumber} was still ${lastState}${lastProgress ? ` (${lastProgress})` : ''} at the deadline`);
  if (lastProgress?.startsWith('not linked')) console.error('asc: add this build to the group in App Store Connect; a new upload is not needed');
  process.exit(1);
}

if (command === 'max-build-number') {
  const [appId] = args;
  if (!appId) {
    console.error('usage: asc.mjs max-build-number <appId>');
    process.exit(1);
  }
  const { ascMax } = await fetchMaxBuildNumber(appId);
  console.log(String(ascMax));
  process.exit(0);
}

if (command === 'resolve-build-number') {
  const [appId, ...rest] = args;
  if (!appId) {
    console.error('usage: asc.mjs resolve-build-number <appId> [--candidate N] [--local-last N] [--explicit N]');
    process.exit(1);
  }
  let candidateStr = null;
  let localLastStr = null;
  let explicitStr = null;
  for (let i = 0; i < rest.length; i += 2) {
    const flag = rest[i];
    const value = rest[i + 1];
    if (value === undefined) {
      console.error(`asc: missing value for ${flag}`);
      process.exit(1);
    }
    if (flag === '--candidate') candidateStr = value;
    else if (flag === '--local-last') localLastStr = value;
    else if (flag === '--explicit') explicitStr = value;
    else {
      console.error(`asc: unknown option ${flag}`);
      process.exit(1);
    }
  }
  const { ascMax, scanned } = await fetchMaxBuildNumber(appId);
  const localLast = localLastStr ? parseDigits(localLastStr, 'local-last') : 0n;
  if (explicitStr !== null) {
    const explicit = parseDigits(explicitStr, 'CURRENT_PROJECT_VERSION');
    if (explicit <= 0n) {
      console.error('asc: CURRENT_PROJECT_VERSION must be greater than 0');
      process.exit(1);
    }
    if (explicit <= ascMax) {
      console.error(`asc: CURRENT_PROJECT_VERSION (${explicit}) must exceed App Store Connect max build number (${ascMax})`);
      process.exit(1);
    }
    if (explicit <= localLast) {
      console.error(`asc: CURRENT_PROJECT_VERSION (${explicit}) must exceed local reserved build number (${localLast})`);
      process.exit(1);
    }
    console.error(`asc: accepted explicit build number ${explicit} (ascMax=${ascMax}, scanned=${scanned}, localLast=${localLast})`);
    console.log(String(explicit));
    process.exit(0);
  }
  const candidate = candidateStr !== null ? parseDigits(candidateStr, 'candidate') : utcCandidateBuildNumber();
  const floor = ascMax > localLast ? ascMax : localLast;
  const chosen = candidate > floor ? candidate : (floor + 1n);
  console.error(`asc: reconciled build number ${chosen} (ascMax=${ascMax}, scanned=${scanned}, localLast=${localLast}, candidate=${candidate})`);
  console.log(String(chosen));
  process.exit(0);
}

if (command === 'GET' || command === 'POST' || command === 'PATCH' || command === 'DELETE') {
  const [path, body] = args;
  if (!path) {
    console.error(`usage: asc.mjs ${command} <path> [json body]`);
    process.exit(1);
  }
  if (body) {
    try { JSON.parse(body); } catch (error) {
      console.error(`asc: the body is not JSON: ${error.message}`);
      process.exit(1);
    }
  }
  const result = await call(command, path, body);
  console.log(JSON.stringify(result));
  process.exit(0);
}

console.error('usage: asc.mjs GET|POST|PATCH|DELETE <path> [json body]');
console.error('       asc.mjs wait-build <appId> <buildNumber> <betaGroupId>');
console.error('       asc.mjs max-build-number <appId>');
console.error('       asc.mjs resolve-build-number <appId> [--candidate N] [--local-last N] [--explicit N]');
process.exit(1);
