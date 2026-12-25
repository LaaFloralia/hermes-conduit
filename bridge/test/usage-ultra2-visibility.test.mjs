// req_6aa7a73474f4: Google AI Ultra 2 stays visible on Usage even when the
// upstream widget marks it active:false / excluded:true (0% allocation drain).
import assert from 'node:assert/strict';
import test from 'node:test';
import { usageItemsFromFeed } from '../src/usage/proxy.mjs';

const NOW = Date.parse('2026-12-25T05:00:00Z');
const FETCHED_AT = '2026-12-25T04:59:00Z';
const UPDATED_AT = '2026-12-25T04:58:00Z';
const FRESH_UNTIL = '2026-12-25T05:05:00Z';

function row(id, extra) {
  return {
    id,
    name: `${id}@private.example`,
    group: 'google-ai-pro',
    groupName: 'Upstream',
    kind: 'quota',
    source: 'agy-usage',
    updatedAt: UPDATED_AT,
    freshUntil: FRESH_UNTIL,
    ...extra,
  };
}

test('usageItemsFromFeed keeps google-ai-pro-ultra2 visible right after Google AI Ultra when active:false and excluded:true', () => {
  const items = usageItemsFromFeed({
    version: 1,
    fetchedAt: FETCHED_AT,
    providers: [
      row('google-ai-pro-ultra', {
        available: true,
        active: true,
        windows: [
          { label: '5時間', remaining: 80, resetsAt: '2026-12-25T08:00:00Z', windowMinutes: 300 },
          { label: '週間', remaining: 70, resetsAt: '2026-12-31T00:00:00Z', windowMinutes: 10080 },
        ],
      }),
      row('google-ai-pro-ultra2', {
        available: true,
        active: false,
        excluded: true,
        windows: [
          { label: '5時間', remaining: 100, resetsAt: '2026-12-25T08:00:00Z', windowMinutes: 300 },
          { label: '週間', remaining: 100, resetsAt: '2026-12-31T00:00:00Z', windowMinutes: 10080 },
        ],
      }),
      {
        id: 'google-ai-ultra2-others',
        kind: 'benefits',
        source: 'benefits',
        excluded: true,
        meters: [
          { key: 'colab', amount: 2000, unit: 'CU', fetchedAt: '2026-12-25T04:00:00Z', status: 'ok' },
        ],
      },
    ],
  }, { now: NOW, receivedAt: NOW });

  const ids = items.map((item) => item.id);
  const ultraIndex = ids.indexOf('provider.google-ai-pro-ultra.quota');
  const ultra2Index = ids.indexOf('provider.google-ai-pro-ultra2.quota');
  assert.ok(ultraIndex >= 0, 'primary Google AI Ultra item is present');
  assert.equal(ultra2Index, ultraIndex + 1, 'Google AI Ultra 2 sits right after Google AI Ultra');

  const ultra2 = items[ultra2Index];
  assert.equal(ultra2.availability, 'available');
  assert.equal(ultra2.value, 100);
  assert.equal(ultra2.active, false);
  assert.equal(ultra2.label, 'Google AI Ultra 2');
  assert.equal(ultra2.group, 'google-ai-pro');
  assert.deepEqual(
    ultra2.detail.windows.map((window) => [window.windowMinutes, window.remainingPercent]),
    [[300, 100], [10080, 100]],
  );
  assert.equal(JSON.stringify(items).includes('@private.example'), false);

  const others = items.find((item) => item.id === 'provider.google-ai-ultra2-others.colab');
  assert.ok(others, 'AI Ultra 2 (Others) items are present');
  assert.equal(others.availability, 'available');
  assert.equal(others.value, 2000);
});
