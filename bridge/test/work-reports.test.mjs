// req_6aa7a73474f4: work-reports resolves python per tick and reads large
// delivery payloads without a false routine_work_delivery_pending.
import assert from 'node:assert/strict';
import { chmodSync, existsSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { startWorkReports } from '../src/routines/work-reports.mjs';

const delay = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function waitFor(predicate, timeoutMs = 3000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) return true;
    await delay(20);
  }
  return predicate();
}

function script(dir, name, { marker, payloadFile }) {
  const path = join(dir, name);
  const lines = ['#!/bin/sh'];
  if (marker) lines.push(`touch '${marker}'`);
  if (payloadFile) lines.push(`cat '${payloadFile}'`);
  writeFileSync(path, `${lines.join('\n')}\n`);
  chmodSync(path, 0o755);
  return path;
}

test('startWorkReports resolves python dynamically on each tick', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-work-reports-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const markerA = join(dir, 'a.done');
  const markerB = join(dir, 'b.done');
  const payload = join(dir, 'ok.json');
  writeFileSync(payload, JSON.stringify({ errors: [] }));
  const scriptA = script(dir, 'python-a.sh', { marker: markerA, payloadFile: payload });
  const scriptB = script(dir, 'python-b.sh', { marker: markerB, payloadFile: payload });

  let calls = 0;
  const logs = [];
  const stop = startWorkReports({
    stateDir: dir,
    intervalMs: 30,
    python: () => {
      calls += 1;
      return calls === 1 ? scriptA : scriptB;
    },
    log: (event) => logs.push(event),
  });
  t.after(stop);

  assert.ok(await waitFor(() => existsSync(markerA) && existsSync(markerB)), 'both python paths ran');
  assert.ok(calls >= 2, `python resolver called per tick (${calls})`);
  await delay(80);
  stop();
  assert.deepEqual(logs, []);
});

test('startWorkReports parses stdout payloads larger than 16 KiB without false pending', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'laa-work-reports-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const marker = join(dir, 'done');
  const payload = join(dir, 'large.json');
  const body = JSON.stringify({ errors: [], padding: 'x'.repeat(20 * 1024) });
  assert.ok(Buffer.byteLength(body) > 16 * 1024);
  writeFileSync(payload, body);
  const python = script(dir, 'python-large.sh', { marker, payloadFile: payload });

  const logs = [];
  const stop = startWorkReports({
    stateDir: dir,
    intervalMs: 30,
    python: () => python,
    log: (event) => logs.push(event),
  });
  t.after(stop);

  assert.ok(await waitFor(() => existsSync(marker)), 'script ran');
  await delay(150);
  stop();
  assert.deepEqual(logs, []);
});
