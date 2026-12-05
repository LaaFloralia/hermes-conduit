// Google AI Ultra 1st-seat utilization & 5x candidate-tier payback tracker (SPEC §3.3.7).
// Strictly read-only tracking: NO subscription or purchase code path exists (D-09).

import { computeMonthlyFigures } from './figures.mjs';

function prevMonth(monthStr) {
  const [y, m] = monthStr.split('-').map(Number);
  if (m === 1) return `${String(y - 1).padStart(4, '0')}-12`;
  return `${String(y).padStart(4, '0')}-${String(m - 1).padStart(2, '0')}`;
}

export function extractUltraUsage(usageSnapshot, providerId) {
  const items = Array.isArray(usageSnapshot?.items) ? usageSnapshot.items : [];
  const prefix = `provider.${providerId}.`;
  const quotas = items.filter((it) => it && typeof it.id === 'string' && it.id.startsWith(prefix) && it.kind === 'quota');
  const meters = [];
  for (const it of items) {
    if (!it || typeof it.id !== 'string') continue;
    if (it.group === 'google-ai-ultra-others' || it.id.startsWith('provider.google-ai-ultra-others.')) {
      if (typeof it.remaining === 'number' || typeof it.value === 'number') {
        meters.push({
          key: it.id.split('.').pop() ?? it.id,
          label: it.label ?? it.id,
          value: it.remaining ?? it.value ?? null,
          unit: it.unit ?? null,
        });
      }
    }
  }

  let bindingWindow = null;
  for (const q of quotas) {
    const windows = Array.isArray(q.windows) ? q.windows : [q];
    for (const w of windows) {
      const rem = typeof w.remainingPercent === 'number' && Number.isFinite(w.remainingPercent)
        ? w.remainingPercent
        : (typeof w.usedPercent === 'number' && Number.isFinite(w.usedPercent) ? 100 - w.usedPercent : null);
      if (rem === null) continue;
      const used = Math.max(0, Math.min(100, Math.round((100 - rem) * 10) / 10));
      if (!bindingWindow || rem < bindingWindow.remainingPercent) {
        bindingWindow = {
          label: w.label ?? q.label ?? 'quota',
          usedPercent: used,
          remainingPercent: Math.round(rem * 10) / 10,
          resetsAt: w.resetsAt ?? null,
        };
      }
    }
  }

  return {
    available: bindingWindow !== null,
    observedAt: usageSnapshot?.fetchedAt ?? null,
    stale: Boolean(quotas.some((q) => q.stale)),
    bindingWindow,
    meters,
  };
}

export function computeUltraOverview({
  policy,
  contracts,
  usageSnapshot,
  samples,
  entries,
  allocations,
  contractsById,
  usdRate,
  month,
  todayIso,
}) {
  if (!policy?.available || !policy.ultra) {
    return {
      state: 'unavailable',
      firstSeat: null,
      expansion: {
        candidate: null,
        subscribed: false,
        payback: null,
        eligible: false,
        blockers: ['policy_unavailable'],
      },
    };
  }

  const uPol = policy.ultra;
  const contractList = Array.isArray(contracts) ? contracts : [];
  const seatContract = contractList.find((c) => c && c.id === uPol.firstSeatContractId) ?? null;
  const activeMatching = contractList.filter(
    (c) => c && typeof c.id === 'string' && c.id.startsWith(uPol.firstSeatContractId) && c.status === 'active',
  );
  const subscribed = activeMatching.length > 1;

  const usage = extractUltraUsage(usageSnapshot, uPol.usageProviderId ?? 'google-ai-pro-ultra');

  // 30-day rolling utilization from stored daily max samples
  const cutoffMs = Date.parse(`${todayIso}T00:00:00Z`) - 30 * 86_400_000;
  const recentSamples = (Array.isArray(samples) ? samples : [])
    .filter((s) => s && typeof s.date === 'string' && Date.parse(`${s.date}T00:00:00Z`) >= cutoffMs && typeof s.maxUsedPercent === 'number');
  const sampleCount = recentSamples.length;
  const avgUsedPercent = sampleCount > 0
    ? Math.round((recentSamples.reduce((acc, s) => acc + s.maxUsedPercent, 0) / sampleCount) * 10) / 10
    : null;
  const daysAtOrAbove90 = recentSamples.filter((s) => s.maxUsedPercent >= 90).length;

  const candidate = uPol.expansionCandidate ?? {};
  const candidateYen = typeof candidate.monthlyYen === 'number' && candidate.monthlyYen > 0 ? candidate.monthlyYen : null;
  const currentFigs = computeMonthlyFigures({
    entries,
    month,
    todayIso,
    allocation: allocations?.[month] ?? null,
    contractsById,
    usdRate,
  });

  // Count consecutive closed months backwards from previous JST month
  let consecutiveMonthsCovered = 0;
  const currentMonthJst = todayIso.slice(0, 7);
  let probe = prevMonth(currentMonthJst);
  const maxMonths = 24;
  if (candidateYen !== null) {
    for (let i = 0; i < maxMonths; i += 1) {
      const figs = computeMonthlyFigures({
        entries,
        month: probe,
        todayIso,
        allocation: allocations?.[probe] ?? null,
        contractsById,
        usdRate,
      });
      if (figs.realized.state === 'confirmed' && figs.realized.grossProfitYen >= candidateYen) {
        consecutiveMonthsCovered += 1;
        probe = prevMonth(probe);
      } else {
        break;
      }
    }
  }

  const th = uPol.thresholds ?? {};
  const avgMin = typeof th.avgUsedPercentMin === 'number' ? th.avgUsedPercentMin : 70;
  const daysMin = typeof th.daysAtOrAbove90Min === 'number' ? th.daysAtOrAbove90Min : 5;
  const paybackMonthsReq = typeof th.paybackConsecutiveMonths === 'number' ? th.paybackConsecutiveMonths : 2;

  const blockers = [];
  if (subscribed) blockers.push('already_subscribed');
  if (consecutiveMonthsCovered < paybackMonthsReq) blockers.push('payback_not_met');
  const utilMet = sampleCount >= 14 && ((avgUsedPercent !== null && avgUsedPercent >= avgMin) || daysAtOrAbove90 >= daysMin);
  if (!utilMet) blockers.push('utilization_below_threshold');

  const eligible = !subscribed && consecutiveMonthsCovered >= paybackMonthsReq && utilMet;

  return {
    state: 'ok',
    firstSeat: {
      contractId: uPol.firstSeatContractId,
      name: seatContract?.name ?? null,
      status: seatContract?.status ?? null,
      monthlyYen: typeof seatContract?.monthlyYen === 'number' ? seatContract.monthlyYen : null,
      usage,
      utilization30d: {
        samples: sampleCount,
        avgUsedPercent,
        daysAtOrAbove90,
      },
    },
    expansion: {
      candidate: candidateYen === null
        ? null
        : {
          tier: candidate.tier ?? 'ultra_5x',
          monthlyYen: candidateYen,
          taxIncluded: candidate.taxIncluded !== false,
          priceVerified: Boolean(candidate.priceVerifiedAt),
        },
      subscribed,
      payback: candidateYen === null
        ? null
        : {
          month,
          realizedGrossProfitYen: currentFigs.realized.grossProfitYen,
          state: currentFigs.realized.state,
          coverageRatio: Math.round((currentFigs.realized.grossProfitYen / candidateYen) * 100) / 100,
          consecutiveMonthsCovered,
        },
      eligible,
      blockers,
    },
  };
}
