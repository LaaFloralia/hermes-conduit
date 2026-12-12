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

      const extractVerdictDetails = (ev) => {
        const v = ev?.verdict ?? null;
        if (!v) return;
        if (typeof v.by === 'string' && v.by) verifierBy = v.by;
        if (typeof v.note === 'string' && v.note.trim()) note = clip(v.note, 200);
        if (typeof v.evidence === 'string' && v.evidence.trim()) evidence = clip(v.evidence, 360);
        if (Array.isArray(v.checkedItems)) {
          checkedItems = v.checkedItems
            .map((it) => clip(typeof it === 'string' ? it : (it?.item ?? it?.text ?? ''), 120))
            .filter(Boolean)
            .slice(0, 6);
        }
        if (v.surfaceTruth && typeof v.surfaceTruth === 'object') {
          surfaceTruth = {
            ok: v.surfaceTruth.ok === true,
            required: Array.isArray(v.surfaceTruth.required) ? v.surfaceTruth.required.slice(0, 6) : [],
            failedCodes: Array.isArray(v.surfaceTruth.failedCodes) ? v.surfaceTruth.failedCodes.slice(0, 6) : [],
          };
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
      if (['verified', 'archived'].includes(status) && (verifierBy !== 'reviewer'
        || (version && Date.parse(updatedAt) < Date.parse(version)))) {
        if (!returned) return null;
        return { reviewer: 'Veritas', profile: 'laa-reviewer', status: 'queued', stage: STAGE_LABELS.queued };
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

    return { forSession, summarize };
  }

  return {
    snapshot,
    forSession(record) {
      return snapshot().forSession(record);
    },
  };
}
