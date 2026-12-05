// Pure integer-yen profit computation (SPEC §3.3.5).
// Strictly separates confirmed realized gross profit (`確定粗利`) from
// estimates (`見込み`). No field sums realized and estimated values (I-04).

export function computeMonthlyFigures({
  entries,
  month,
  todayIso,
  allocation = null,
  contractsById = null,
  usdRate = null,
  workstreamId = null,
}) {
  const scoped = workstreamId
    ? entries.filter((e) => e && e.void === null && e.workstreamId === workstreamId)
    : entries.filter((e) => e && e.void === null);

  const realizedRows = scoped.filter((e) => e.basis === 'realized' && typeof e.settledOn === 'string' && e.settledOn.slice(0, 7) === month);
  const confirmedRows = realizedRows.filter((e) => e.confirmed !== null);
  const unconfirmedRows = realizedRows.filter((e) => e.confirmed === null);
  const estimateRows = scoped.filter((e) => e.basis === 'estimate' && typeof e.occurredOn === 'string' && e.occurredOn.slice(0, 7) === month);

  const sumByType = (rows, fxRate) => {
    let revenue = 0;
    let refund = 0;
    let cogs = 0;
    let platformFee = 0;
    let aiRuntime = 0;
    let fxMissing = false;

    for (const r of rows) {
      let yen;
      if (typeof r.amountYen === 'number' && Number.isFinite(r.amountYen)) {
        yen = Math.round(r.amountYen);
      } else if (r.currency === 'JPY') {
        yen = Math.round(r.amount);
      } else if (r.currency === 'USD' && typeof fxRate === 'number' && Number.isFinite(fxRate) && fxRate > 0) {
        yen = Math.round(r.amount * fxRate);
      } else {
        fxMissing = true;
        continue;
      }

      if (r.type === 'revenue') revenue += yen;
      else if (r.type === 'refund') refund += yen;
      else if (r.type === 'cogs') cogs += yen;
      else if (r.type === 'platform_fee') platformFee += yen;
      else if (r.type === 'ai_runtime') aiRuntime += yen;
    }

    const netRevenue = revenue - refund;
    return {
      revenueYen: netRevenue,
      cogsYen: cogs,
      platformFeesYen: platformFee,
      aiRuntimeYen: aiRuntime,
      grossProfitYen: netRevenue - cogs - platformFee - aiRuntime,
      fxMissing,
    };
  };

  const cTotals = sumByType(confirmedRows, usdRate);
  const uTotals = sumByType(unconfirmedRows, usdRate);
  const eTotals = sumByType(estimateRows, usdRate);

  let allocationYen = 0;
  let runtimeCostUnavailable = false;
  if (allocation && Array.isArray(allocation.rules)) {
    for (const rule of allocation.rules) {
      if (workstreamId && rule.workstreamId !== workstreamId) continue;
      if (!workstreamId && rule.workstreamId && !entries) continue; // overview sums all rules
      const contract = contractsById?.get(rule.contractId) ?? null;
      if (!contract || typeof contract.monthlyYen !== 'number' || !Number.isFinite(contract.monthlyYen)) {
        runtimeCostUnavailable = true;
        continue;
      }
      allocationYen += Math.round((contract.monthlyYen * rule.sharePct) / 100);
    }
  }

  const totalAiRuntimeYen = cTotals.aiRuntimeYen + allocationYen;
  const grossProfitYen = cTotals.revenueYen - cTotals.cogsYen - cTotals.platformFeesYen - totalAiRuntimeYen;

  const provisionalReasons = [];
  if (unconfirmedRows.length > 0) provisionalReasons.push('unconfirmed_entries');
  if (!workstreamId && !allocation) provisionalReasons.push('runtime_allocation_missing');
  if (runtimeCostUnavailable) provisionalReasons.push('runtime_cost_unavailable');

  const taxBases = new Set(
    confirmedRows
      .filter((r) => (r.type === 'revenue' || r.type === 'refund') && r.tax)
      .map((r) => r.tax),
  );
  if (taxBases.size > 1) provisionalReasons.push('tax_basis_mixed');

  const confirmedBy = { owner: 0, agent: 0 };
  for (const r of confirmedRows) {
    if (r.confirmed?.by?.kind === 'owner') confirmedBy.owner += 1;
    else confirmedBy.agent += 1;
  }

  const todayRealized = sumByType(
    confirmedRows.filter((r) => r.settledOn === todayIso),
    usdRate,
  );
  const todayEstimate = sumByType(
    estimateRows.filter((r) => r.occurredOn === todayIso),
    usdRate,
  );

  return {
    realized: {
      state: provisionalReasons.length === 0 ? 'confirmed' : 'provisional',
      provisionalReasons,
      revenueYen: cTotals.revenueYen,
      cogsYen: cTotals.cogsYen,
      platformFeesYen: cTotals.platformFeesYen,
      aiRuntimeYen: totalAiRuntimeYen,
      allocationYen,
      grossProfitYen,
      unconfirmed: {
        count: unconfirmedRows.length,
        netYen: uTotals.grossProfitYen,
      },
      confirmedBy,
    },
    estimate: {
      revenueYen: eTotals.fxMissing ? null : eTotals.revenueYen,
      cogsYen: eTotals.fxMissing ? null : eTotals.cogsYen,
      platformFeesYen: eTotals.fxMissing ? null : eTotals.platformFeesYen,
      aiRuntimeYen: eTotals.fxMissing ? null : eTotals.aiRuntimeYen,
      grossProfitYen: eTotals.fxMissing ? null : eTotals.grossProfitYen,
      fxMissing: eTotals.fxMissing,
    },
    today: {
      realizedGrossProfitYen: todayRealized.grossProfitYen,
      estimateGrossProfitYen: todayEstimate.fxMissing ? null : todayEstimate.grossProfitYen,
    },
  };
}
