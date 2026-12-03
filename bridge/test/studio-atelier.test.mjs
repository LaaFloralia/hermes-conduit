import { test } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { BridgeError } from '../src/errors.mjs';
import { validateRequest } from '../src/studio/validation.mjs';
import { createStudioQueue } from '../src/studio/queue.mjs';
import { startBridge } from './helpers.mjs';

const projectId = 'atelier-202612';
const checkedAt = '2026-12-03T00:00:00Z';
const atelier = { version: 1, projectId, aspects: ['1:1', '4:5', '16:9', '9:16'],
  providers: [{ id: 'google-ultra', label: 'Google Ultra', kinds: ['image', 'video'], readiness: 'unknown', checkedAt },
    { id: 'colab-ultra', label: 'Colab Ultra', kinds: ['image', 'video'], readiness: 'blocked', checkedAt, note: 'Fixture' }],
  stylePacks: [{ id: 'paper-ink', name: 'Paper & Ink', kinds: ['video'] }] };
const image = { kind: 'image', provider: 'google-ultra', aspect: '1:1' };
const video = { kind: 'video', provider: 'colab-ultra', aspect: '9:16', stylePack: 'paper-ink' };
const request = (patch = {}) => ({ id: randomUUID(), projectId, expectedRevision: 2, prompt: '  An iris on paper  ', ...patch });
const bad = [null, { ...image, fallback: 'google-ultra' }, { kind: 'image', aspect: '1:1' },
  ...['venice', 'minimax', 'gemini', 'gemini-image', 'muse', '', 'GOOGLE-ULTRA', null].map(provider => ({ ...image, provider })),
  { ...image, kind: 'audio' }, { ...image, aspect: '3:2' },
  ...[null, '', 'a', 'A-b', 'a_b', 'a'.repeat(64), 1].map(stylePack => ({ ...image, stylePack }))];

test('Atelier validates exact keys, Ultra-only providers and trimmed prompt limits', () => {
  for (const generate of [image, video, { ...image, stylePack: undefined }]) {
    const input = request({ generate });
    assert.deepEqual(validateRequest(input), { ...input, prompt: input.prompt.trim(), generate: generate === video ? video : image });
  }
  for (const generate of bad) assert.throws(() => validateRequest(request({ generate })), { code: 'studio_payload_invalid' });
  for (const [generate, limit] of [[image, 6000], [undefined, 10000]]) {
    assert.equal(validateRequest(request({ generate, prompt: `  ${'x'.repeat(limit)} \n` })).prompt.length, limit);
    assert.throws(() => validateRequest(request({ generate, prompt: 'x'.repeat(limit + 1) })), { code: 'studio_payload_invalid' });
  }
});

test('request wire parity with the Astrantia/Zod UUID and mobile intake contract', () => {
  const uuidCases = [
    ['00000000-0000-0000-0000-000000000000', true],
    ['ffffffff-ffff-ffff-ffff-ffffffffffff', true],
    ['0b98b40a-85b5-49c6-bfbe-93df1cfb9d62', true],
    ['019a2844-2080-72a8-8476-9683ae7deacb', true],
    ['019a2844-2080-92a8-8476-9683ae7deacb', false],
    ['019a2844-2080-72a8-0476-9683ae7deacb', false],
  ];
  for (const [id, accepted] of uuidCases) {
    const input = request({ id });
    if (accepted) assert.deepEqual(validateRequest(input), { ...input, prompt: 'An iris on paper' });
    else assert.throws(() => validateRequest(input), { code: 'studio_payload_invalid' });
  }
  const id = uuidCases[2][0];
  const classic = request({ id, projectId: id, expectedRevision: 0, create: { title: '  Iris  ' } });
  assert.deepEqual(validateRequest(classic), { ...classic, create: { title: 'Iris' }, prompt: 'An iris on paper' });
  for (const patch of [{ projectId }, { expectedRevision: 1 }, { generate: image }]) {
    assert.throws(() => validateRequest({ ...classic, ...patch }), { code: 'studio_payload_invalid' });
  }
  const absent = request({ id });
  assert.deepEqual(validateRequest({ ...absent, principle: undefined, create: undefined, generate: undefined }),
    { ...absent, prompt: 'An iris on paper' });
  const withoutStyle = { ...absent, generate: image };
  assert.deepEqual(validateRequest(withoutStyle), { ...withoutStyle, prompt: 'An iris on paper' });
});

test('durable Bridge queue replay and handoff preserve the wire body across the JST month boundary', async () => {
  let state = { studioQueue: {} };
  const store = { read: () => state, mutate: (fn) => fn(state) };
  let now = Date.parse('2026-12-31T14:59:59Z');
  const body = request({ generate: image });
  const expected = { ...body, prompt: 'An iris on paper' };
  let stop;
  const opts = { store, now: () => now, intervalMs: 60_000, registerCleanup: (close) => { stop = close; } };
  const queue = createStudioQueue({ ...opts, backend: { createRequest: () => assert.fail('nothing queued at startup') } });
  try {
    assert.deepEqual(queue.enqueue(validateRequest(body), 'fixture-device').request, expected);
    state = JSON.parse(JSON.stringify(state));
    assert.deepEqual(queue.replay(validateRequest(body), 'fixture-device').request, expected);
    assert.throws(() => queue.replay({ ...expected, generate: { ...image, stylePack: 'different' } }, 'fixture-device'),
      { code: 'studio_request_id_conflict' });
  } finally { stop(); }
  now = Date.parse('2026-12-31T15:00:01Z');
  let dispatched;
  createStudioQueue({ ...opts, backend: { createRequest: async (payload) => { dispatched = payload; } } });
  try { assert.deepEqual(dispatched, expected); }
  finally { stop(); }
});

test('Atelier routes forward capabilities, reject unsafe intake and replay exact queued requests', async (t) => {
  const sent = [];
  const backend = {
    snapshot: async () => ({ online: true, accepting: true, projects: [], principles: [], requests: [], atelier }),
    createRequest: async (payload) => {
      sent.push(payload);
      if (payload.generate === undefined || payload.generate.kind === 'video') return { request: payload, status: 'queued' };
      throw new BridgeError(409, 'studio_work_busy', 'fixture only');
    },
  };
  const bridge = await startBridge({ studio: { backend, queueIntervalMs: 30_000 } });
  t.after(() => bridge.close());
  const token = await bridge.token(['studio:read', 'studio:request']);
  const submit = body => bridge.request('/v1/studio/requests', { method: 'POST', token, key: randomUUID(), body });
  const snapshot = await bridge.request('/v1/studio/snapshot', { token });
  assert.equal(snapshot.status, 200);
  assert.deepEqual(snapshot.body.data.atelier, atelier);
  for (const body of [...bad.map(generate => request({ generate })), request({ generate: image, prompt: `  ${'x'.repeat(6001)}  ` })]) {
    const response = await submit(body);
    assert.equal(response.status, 400);
    assert.equal(response.body.error.code, 'studio_payload_invalid');
  }
  assert.deepEqual(sent, []);
  const withVideo = await submit(request({ generate: video }));
  assert.equal(withVideo.status, 202);
  assert.deepEqual(withVideo.body.data.request.generate, video);
  const classic = await submit(request({ prompt: `  ${'x'.repeat(10000)}  ` }));
  assert.equal(classic.status, 202);
  assert.equal(classic.body.data.request.prompt.length, 10000);
  const withImage = request({ generate: image });
  const queued = await submit(withImage);
  assert.equal(queued.status, 202);
  assert.equal(queued.body.data.status, 'bridge_waiting');
  const replay = await submit({ ...withImage, prompt: withImage.prompt.trim() });
  assert.equal(replay.status, 202);
  assert.deepEqual(queued.body.data.request, { ...withImage, prompt: withImage.prompt.trim() });
  assert.deepEqual(replay.body.data.request, queued.body.data.request);
  assert.equal(sent.filter(item => item.id === withImage.id).length, 1);
  assert.equal((await submit({ ...withImage, generate: { ...image, aspect: '4:5' } })).status, 409);
});

test('Atelier provider diagnostics never leave the Bridge in mobile reports', async (t) => {
  const body = validateRequest(request({ generate: image }));
  const diagnostic = 'synthetic fixture: /Users/example/private/provider.json and https://example.invalid/?signed=private-fixture';
  const makeRecord = (request) => ({ request, status: 'failed', updatedAt: '2026-12-03T00:00:00Z',
    report: { id: request.id, bootId: 'fixture', sequence: 2, status: 'failed', revision: 1, text: diagnostic,
      approvals: [{ message: diagnostic }], diagnostic } });
  const classic = makeRecord(validateRequest(request({ prompt: 'Classic result' })));
  classic.report.text = 'Classic result';
  const backend = {
    snapshot: async () => ({ online: true, accepting: true, projects: [], principles: [], requests: [makeRecord(body), classic] }),
    getRequest: async () => makeRecord(body), createRequest: async (payload) => makeRecord(payload),
  };
  const bridge = await startBridge({ studio: { backend } });
  t.after(() => bridge.close());
  const token = await bridge.token(['studio:read', 'studio:request']);
  const post = { method: 'POST', token, key: randomUUID(), body };
  const [snapshot, record, submitted, replay] = await (async () => [
    await bridge.request('/v1/studio/snapshot', { token }),
    await bridge.request(`/v1/studio/requests/${body.id}`, { token }),
    await bridge.request('/v1/studio/requests', post),
    await bridge.request('/v1/studio/requests', post),
  ])();
  assert.equal(snapshot.body.data.requests[1].report.text, 'Classic result');
  for (const result of [snapshot.body.data.requests[0], record.body.data, submitted.body.data, replay.body.data]) {
    assert.deepEqual(result.request, body);
    assert.deepEqual(result.report, { id: body.id, bootId: 'fixture', sequence: 2, status: 'failed', revision: 1,
      text: 'Check Astrantia on the Mac for a saved output before retrying.', approvals: [] });
    assert.doesNotMatch(JSON.stringify(result), /private-fixture|provider\.json/);
  }
});
