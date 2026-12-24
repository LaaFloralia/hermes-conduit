// Real-time Reviewer (Veritas) state derivation for Bridge session payloads.
//
// Pure read-only projector over the Bridge's durable `inbox`, `flows`, and `projects`
// stores so Hortensia (iPhone + Mac) displays live Veritas inspection status, verdict,
// surface-truth verification summary, checked items, and rework count directly on
// Sessions list rows and Session detail views — with deterministic ETag stability.

const clip = (value, max = 240) => {
  const chars = [...String(value ?? '').replace(/\s+/gu, ' ').trim()];
  if (!chars.length) return null;
  return chars.length > max ? `${chars.slice(0, max - 1).join('')}…` : chars.join('');
};

const STAGE_LABELS = Object.freeze({
  verifying: 'Veritas検収中',
  queued: 'Veritas検収待機',
  verified: '実物検収合格',
  rework: '差戻し・手直し中',
  needs_owner: '判断ボード確認待ち',
  archived: '検収済みアーカイブ',
});

export function createReviewerStateReader({ inbox = null, flows = null, projects = null } = {}) {
  function snapshot(activeVersions = new Map()) {
    const activeEventBySid = new Map();
    const latestAckedBySid = new Map();

    for (const ev of inbox?.list?.({ limit: 500 }) ?? []) {
      const sid = typeof ev?.sessionId === 'string' ? ev.sessionId.toLowerCase() : '';
      if (!sid) continue;
      if (ev.kind && !['session.returned', 'session.error'].includes(ev.kind)) continue;
      if (ev.state === 'new' || ev.state === 'claimed') {
        const prev = activeEventBySid.get(sid);
        const ts = Date.parse(ev.claimedAt ?? ev.at ?? '') || 0;
        const prevTs = prev ? (Date.parse(prev.claimedAt ?? prev.at ?? '') || 0) : -1;
        if (!prev || ts >= prevTs) activeEventBySid.set(sid, ev);
      } else if (ev.state === 'acked') {
        const prev = latestAckedBySid.get(sid);
        const ts = Date.parse(ev.ackedAt ?? ev.at ?? '') || 0;
        const prevTs = prev ? (Date.parse(prev.ackedAt ?? prev.at ?? '') || 0) : -1;
        if (!prev || ts >= prevTs) latestAckedBySid.set(sid, ev);
      }
    }

    const pkgBySid = new Map();
    for (const flow of flows?.list?.() ?? []) {
      for (const pkg of flow.packages ?? []) {
        if (!pkg?.sessionId) continue;
        pkgBySid.set(pkg.sessionId.toLowerCase(), { flow, pkg });
      }
    }

    const reqBySid = new Map();
    for (const project of projects?.list?.() ?? []) {
      for (const req of project?.requirements ?? []) {
        if (!req || req.withdrawnAt) continue;
        for (const sid of req.sessionIds ?? []) {
          if (typeof sid === 'string' && sid) reqBySid.set(sid.toLowerCase(), req);
        }
      }
    }

    function forSession(record) {
      if (!record || typeof record !== 'object' || record.favorite || record.stopRequestedAt
        || record.pausedAt || record.paused || ['paused', 'stopped', 'stop_unconfirmed'].includes(record.phase)) return null;
      const keys = [record.id, record.delegateSessionId ?? record.delegate?.sessionId]
        .filter((v) => typeof v === 'string' && v.trim())
        .map((v) => v.trim().toLowerCase());
      if (!keys.length) return null;

      const lookup = (map) => {
        for (const key of keys) {
          if (map.has(key)) return map.get(key);
        }
        return null;
      };

      const activeEv = lookup(activeEventBySid);
      const ackedEv = lookup(latestAckedBySid);
      const pkgEntry = lookup(pkgBySid);
      const pkg = pkgEntry?.pkg ?? null;
      const req = lookup(reqBySid);

      const isArchived = Boolean(record.archivedAt || record.daemonArchivedAt || record.daemonDeletedAt);
      const isChild = Boolean(record.parentId);
      const reworkCount = Number.isInteger(pkg?.rework) ? pkg.rework : 0;

      let status = null;
      let updatedAt = null;
      let note = null;
      let evidence = null;
      let checkedItems = [];
      let surfaceTruth = null;
      let verifierBy = null;
      let checkedCount = null;
      let unmetCount = null;
      let residualCount = null;

      const extractVerdictDetails = (ev) => {
        const v = ev?.verdict ?? null;
        if (!v) return;
        if (typeof v.by === 'string' && v.by) verifierBy = v.by;
        if (typeof v.note === 'string' && v.note.trim()) note = clip(v.note, 200);
        if (typeof v.evidence === 'string' && v.evidence.trim()) evidence = clip(v.evidence, 360);
        if (Array.isArray(v.checkedItems)) {
          checkedCount = v.checkedItems.length;
          checkedItems = v.checkedItems
            .map((it) => clip(typeof it === 'string' ? it : (it?.item ?? it?.text ?? ''), 120))
            .filter(Boolean)
            .slice(0, 6);
        }
        if (v.surfaceTruth && typeof v.surfaceTruth === 'object') {
          if (Array.isArray(v.surfaceTruth.failedCodes)) unmetCount = v.surfaceTruth.failedCodes.length;
          surfaceTruth = {
            ok: v.surfaceTruth.ok === true,
            required: Array.isArray(v.surfaceTruth.required) ? v.surfaceTruth.required.slice(0, 6) : [],
            failedCodes: Array.isArray(v.surfaceTruth.failedCodes) ? v.surfaceTruth.failedCodes.slice(0, 6) : [],
          };
        }
        const disposition = v.residualDisposition;
        if (Array.isArray(disposition)) {
          residualCount = disposition.filter((entry) => {
            const action = typeof entry === 'string' ? entry : (entry?.disposition ?? entry?.action ?? null);
            return action !== 'drop';
          }).length;
        } else if (disposition && typeof disposition === 'object') {
          residualCount = Object.values(disposition).filter((entry) => {
            const action = typeof entry === 'string' ? entry : (entry?.disposition ?? entry?.action ?? null);
            return action !== 'drop';
          }).length;
        }
      };

      // A claim is Monet intake, not a Veritas process. Bind a live review
      // to the exact Work return; a newer turn never inherits that activity.
      const version = record.sourceUpdatedAt ?? record.updatedAt;
      const returned = !isArchived && !isChild && !record.queued && !record.pending?.count
        && ['awaiting_review', 'error', 'idle'].includes(record.phase);
      if (returned && version && lookup(activeVersions) === version) {
        status = 'verifying';
        updatedAt = version;
      } else if (activeEv && returned) {
        status = 'queued';
        updatedAt = activeEv.at ?? version ?? null;
      }

      if (!status && ackedEv?.verdict?.verdict) {
        extractVerdictDetails(ackedEv);
        const vKind = ackedEv.verdict.verdict;
        updatedAt = ackedEv.ackedAt ?? ackedEv.at ?? record.updatedAt ?? null;
        if (vKind === 'rework') {
          status = 'rework';
        } else if (vKind === 'needs_owner') {
          status = 'needs_owner';
        } else if (vKind === 'verified') {
          status = isArchived ? 'archived' : 'verified';
        }
      }

      if (!status && pkg) {
        if (pkg.state === 'verified') {
          status = isArchived ? 'archived' : 'verified';
          note ??= clip(pkg.note, 200);
          evidence ??= clip(pkg.verificationStages?.stage2?.evidence, 360);
          updatedAt ??= pkg.verifiedAt ?? record.updatedAt ?? null;
        } else if (pkg.state === 'running' && reworkCount > 0) {
          status = 'rework';
          note ??= `手直し実行中（${reworkCount}回目）`;
          updatedAt ??= pkg.resumedAt ?? record.updatedAt ?? null;
        } else if (pkg.state === 'returned') {
          status = 'queued';
          updatedAt ??= pkg.returnedAt ?? record.updatedAt ?? null;
        }
      }

      if (!status && req) {
        if (req.status === 'completed' && req.verifiedBy) {
          status = isArchived ? 'archived' : 'verified';
          verifierBy ??= req.verifiedBy;
          note ??= clip(req.note, 200);
          evidence ??= clip(req.evidence, 360);
          updatedAt ??= req.verifiedAt ?? req.updatedAt ?? null;
          if (!surfaceTruth && Array.isArray(req.surfaceProof) && req.surfaceProof.length > 0) {
            surfaceTruth = {
              ok: true,
              required: req.surfaceProof.map((p) => p?.surface).filter(Boolean).slice(0, 6),
              failedCodes: [],
            };
          }
        }
      }

      if (!status && !isChild && !isArchived && record.phase === 'awaiting_review' && record.favorite !== true) {
        status = 'queued';
        updatedAt = record.updatedAt ?? null;
        note = 'Session完了・Veritas独立検収待ち';
      }

      if (!status) return null;
      // A package, gate or Monet verdict can clear intake without proving
      // independent review. Do not turn it into a Veritas success badge.
      const checksPassedCount = checkedItems.length;
      const exactCounts = {
        ...(checkedCount !== null ? { checkedCount } : {}),
        ...(unmetCount !== null ? { unmetCount } : {}),
        ...(residualCount !== null ? { residualCount } : {}),
      };
      if (['verified', 'archived'].includes(status) && (verifierBy !== 'reviewer'
        || (version && Date.parse(updatedAt) < Date.parse(version)))) {
        if (!returned) return null;
        return { reviewer: 'Veritas', profile: 'laa-reviewer', status: 'queued', stage: STAGE_LABELS.queued,
          checksPassedCount, ...exactCounts };
      }

      return {
        reviewer: 'Veritas',
        profile: 'laa-reviewer',
        status,
        stage: STAGE_LABELS[status] ?? status,
        ...(note ? { note } : {}),
        ...(evidence ? { evidence } : {}),
        ...(checkedItems.length ? { checkedItems } : {}),
        ...(surfaceTruth ? { surfaceTruth } : {}),
        ...(verifierBy ? { verifierBy } : {}),
        ...(reworkCount > 0 ? { reworkCount } : {}),
        ...(updatedAt ? { updatedAt } : {}),
        checksPassedCount,
        ...exactCounts,
      };
    }

    function summarize(views) {
      const counts = { verifying: 0, queued: 0, verified: 0, rework: 0, needsOwner: 0 };
      for (const view of views ?? []) {
        const st = view?.reviewer?.status;
        if (st === 'verifying') counts.verifying += 1;
        else if (st === 'queued') counts.queued += 1;
        else if (st === 'verified' || st === 'archived') counts.verified += 1;
        else if (st === 'rework') counts.rework += 1;
        else if (st === 'needs_owner') counts.needsOwner += 1;
      }
      return counts;
    }

    const REVIEW_PRIORITY = Object.freeze({ verifying: 0, rework: 1, needs_owner: 2, queued: 3, verified: 4 });

    function listReviews(views, limit = 8) {
      const max = Number.isInteger(limit) && limit >= 0 ? limit : 8;
      if (max === 0) return [];
      const rows = (Array.isArray(views) ? views : [])
        .filter((view) => view?.reviewer && view.reviewer.status !== 'archived' && !view.archivedAt)
        .map((view) => ({ view, r: view.reviewer }));
      rows.sort((a, b) => {
        const pa = REVIEW_PRIORITY[a.r.status] ?? 5;
        const pb = REVIEW_PRIORITY[b.r.status] ?? 5;
        if (pa !== pb) return pa - pb;
        const ta = Date.parse(a.r.updatedAt ?? a.view.updatedAt ?? '') || 0;
        const tb = Date.parse(b.r.updatedAt ?? b.view.updatedAt ?? '') || 0;
        if (ta !== tb) return tb - ta;
        return String(a.view.id ?? '').localeCompare(String(b.view.id ?? ''));
      });
      return rows.slice(0, max).map(({ view, r }) => ({
        sessionId: view.id,
        ref: view.ref ?? null,
        name: clip(view.name, 80) ?? view.id,
        status: r.status,
        stage: r.stage ?? r.status,
        ...(r.note ? { note: r.note } : {}),
        ...(r.evidence ? { evidence: clip(r.evidence, 180) } : {}),
        checksPassedCount: Number.isInteger(r.checksPassedCount) ? r.checksPassedCount
          : (Number.isInteger(r.checkedCount) ? r.checkedCount : (r.checkedItems?.length ?? 0)),
        residualCount: Number.isInteger(r.residualCount) ? r.residualCount
          : (Number.isInteger(r.unmetCount) ? r.unmetCount : (r.surfaceTruth?.failedCodes?.length ?? 0)),
        ...(r.surfaceTruth ? { surfaceTruthOk: r.surfaceTruth.ok === true } : {}),
        ...(r.reworkCount > 0 ? { reworkCount: r.reworkCount } : {}),
        ...(r.updatedAt ? { updatedAt: r.updatedAt } : {}),
      }));
    }

    return { forSession, summarize, listReviews };
  }

  return {
    snapshot,
    forSession(record) {
      return snapshot().forSession(record);
    },
  };
}
