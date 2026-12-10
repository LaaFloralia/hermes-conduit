#!/usr/bin/env node
// One-shot idempotent migration & repair: move active All Staff follow-up request items
// into Bridge Projects requirements via validated `changeRequirement` (source: 'owner')
// so Projects is the single source of truth after retiring the 依頼一覧 UI button (2026-12-10).
//
// Usage:
//   node scripts/migrate-followups-to-projects.mjs --dry-run
//   node scripts/migrate-followups-to-projects.mjs --apply
//   node scripts/migrate-followups-to-projects.mjs --repair --apply

import { join } from 'node:path';
import { resolveStateDir } from '../src/config.mjs';
import { createAllStaffFollowupStore } from '../src/all-staff-followups.mjs';
import { createProjectStore } from '../src/routes/projects.mjs';
import { changeRequirement, parseAcceptance } from '../src/routes/project-requirements.mjs';
import { createSessionStore } from '../src/sessions/store.mjs';

export function clipUtf8Bytes(value, maxBytes) {
  const cleaned = String(value ?? '').replace(/\0/g, '').trim();
  if (!cleaned) return '';
  if (Buffer.byteLength(cleaned) <= maxBytes) return cleaned;
  const ellipsis = '…';
  const budget = Math.max(1, maxBytes - Buffer.byteLength(ellipsis));
  let out = '';
  let used = 0;
  for (const ch of cleaned) {
    const b = Buffer.byteLength(ch);
    if (used + b > budget) break;
    out += ch;
    used += b;
  }
  return `${out.trimEnd()}${ellipsis}`;
}

export function repairProjectRequirements(projectStore, { apply = false, isoNow = new Date().toISOString() } = {}) {
  const repaired = [];
  const runRepair = (all) => {
    for (const proj of Object.values(all ?? {})) {
      if (!proj || !Array.isArray(proj.requirements)) continue;
      let dirty = false;
      const active = proj.requirements.filter((r) => r && !r.withdrawnAt);
      let maxOrder = active.reduce((acc, r) => (Number.isInteger(r.order) ? Math.max(acc, r.order) : acc), -1);
      for (const req of active) {
        if (!Number.isInteger(req.order)) {
          maxOrder += 1;
          repaired.push({ projectId: proj.id, requirementId: req.id, fix: `assign_order:${maxOrder}` });
          if (apply) {
            req.order = maxOrder;
            req.updatedAt = isoNow;
            dirty = true;
          }
        }
        if (Array.isArray(req.acceptance)) {
          for (const item of req.acceptance) {
            if (typeof item?.text === 'string' && Buffer.byteLength(item.text) > 300) {
              const beforeBytes = Buffer.byteLength(item.text);
              const clipped = clipUtf8Bytes(item.text, 300);
              repaired.push({ projectId: proj.id, requirementId: req.id, fix: `clip_acceptance:${item.id}:${beforeBytes}->${Buffer.byteLength(clipped)}B` });
              if (apply) {
                item.text = clipped;
                req.updatedAt = isoNow;
                dirty = true;
              }
            }
          }
          if (apply) {
            // Re-validate through canonical parser to guarantee zero payload_invalid later.
            req.acceptance = parseAcceptance(req.acceptance);
          }
        }
      }
      if (apply && dirty) {
        proj.version = (proj.version ?? 1) + 1;
        proj.updatedAt = isoNow;
      }
    }
  };
  if (apply) {
    projectStore.mutate(runRepair);
  } else {
    const snapshot = Object.fromEntries(projectStore.list().map((p) => [p.id, structuredClone(p)]));
    runRepair(snapshot);
  }
  return repaired;
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const apply = process.argv.includes('--apply');
  const repair = process.argv.includes('--repair');
  const stateDir = resolveStateDir();
  const followupStore = createAllStaffFollowupStore({ file: join(stateDir, 'all-staff-followups.json') });
  const projectStore = createProjectStore({ file: join(stateDir, 'projects.json') });
  const sessionStore = createSessionStore({ file: join(stateDir, 'sessions.json') });
  const sessionsById = new Map((sessionStore.all?.() ?? []).map((s) => [s.id, s]));
  const isoNow = new Date().toISOString();

  if (repair) {
    const repairs = repairProjectRequirements(projectStore, { apply, isoNow });
    console.log(JSON.stringify({ mode: apply ? 'repair-apply' : 'repair-dry-run', count: repairs.length, repairs }, null, 2));
    if (!process.argv.includes('--migrate')) process.exit(0);
  }

  const activeProjects = projectStore.list().filter((p) => p && !p.archivedAt);

  const pickProject = (text) => {
    const s = String(text ?? '');
    const rules = [
      [/Console|Alstroemeria|コンソール/i, 'Console'],
      [/Studio|Astrantia|動画|PR動画|アニメ|3D|インスピ|デザイン|画像生成|RSI動画/i, 'Studio'],
      [/Gazania|Trading|トレード|XAUUSD|MT5/i, 'Trading'],
      [/Journal|Triteleia|日誌/i, 'Journal'],
      [/Campanula|キーボード/i, 'Campanula'],
      [/iPhone|iPad|MacBook|端末操作|モンハンNow/i, '端末操作'],
      [/スキル|skill/i, '共通スキル'],
      [/Magnolia/i, 'Magnolia'],
      [/ハーネス|Harness|Hermes|Colab|Ultra|Gemini|Cloudflare|定期|Session|判断ボード|mekiki|Claude|Ghost Bot|ピン留め|全社自律/i, 'ハーネス'],
      [/Hortensia|アプリ|タブ|チャット|通話|ウィジェット|TestFlight|Liquid Glass|Compressing|リンク化/i, 'Hortensia'],
    ];
    for (const [re, name] of rules) {
      if (re.test(s)) {
        const hit = activeProjects.find((p) => p.name === name);
        if (hit) return hit;
      }
    }
    return activeProjects.find((p) => p.name === 'ハーネス')
      ?? activeProjects.find((p) => p.id === 'prj_000000000000')
      ?? activeProjects[0];
  };

  const OPEN_STATUSES = new Set(['waiting', 'ready', 'in_progress', 'triggered']);
  const items = followupStore.list({ all: true });
  const plan = [];

  for (const item of items) {
    if (!OPEN_STATUSES.has(item.status)) continue;
    if (item.kind !== 'request') continue;
    if (item.target?.projectId && item.target?.requirementId) continue;
    const rawTitle = String(item.title ?? item.instruction ?? '').trim();
    const rawInstr = String(item.instruction ?? item.title ?? '').trim() || rawTitle;
    if (!rawTitle) continue;
    const proj = pickProject(`${rawTitle} ${rawInstr}`);
    if (!proj) continue;
    const reqKey = `migrated:${item.id}`;
    plan.push({
      followupId: item.id,
      status: item.status,
      title: rawTitle,
      projectId: proj.id,
      projectName: proj.name,
      reqKey,
      instruction: rawInstr,
      linkedSessionId: item.linkedSessionId ?? null,
      requiresOwnerApproval: item.requiresOwnerApproval === true && item.ownerApprovalState !== 'approved',
      approvalReason: item.approvalReason ?? null,
    });
  }

  if (!apply) {
    console.log(JSON.stringify({ mode: 'dry-run', count: plan.length, plan: plan.map(({ followupId, status, projectId, projectName, reqKey, title }) => ({ followupId, status, projectId, projectName, reqKey, title })) }, null, 2));
    process.exit(0);
  }

  let created = 0;
  let linkedExisting = 0;
  for (const entry of plan) {
    let finalReqId = null;
    projectStore.mutate((all) => {
      const proj = all?.[entry.projectId];
      if (!proj) return;
      proj.requirements ??= [];
      // Dedupe strictly on requestId (never title-only) to avoid false links.
      const existing = proj.requirements.find((r) => r && !r.withdrawnAt && r.requestId === entry.reqKey);
      if (existing) {
        finalReqId = existing.id;
        linkedExisting += 1;
        return;
      }
      const linkedSid = entry.linkedSessionId && sessionsById.get(entry.linkedSessionId)?.projectId === entry.projectId
        ? entry.linkedSessionId
        : null;
      const reqStatus = !entry.requiresOwnerApproval && (entry.status === 'in_progress' || entry.status === 'triggered') ? 'in_progress' : 'not_started';
      const body = {
        title: clipUtf8Bytes(entry.title, 600),
        details: clipUtf8Bytes(entry.instruction, 8192),
        source: 'owner',
        status: reqStatus,
        requestId: entry.reqKey,
        sessionIds: !entry.requiresOwnerApproval && linkedSid ? [linkedSid] : [],
        acceptance: [{ id: 'ac_1', text: clipUtf8Bytes(entry.instruction, 300), status: 'open', origin: 'owner' }],
        reason: '依頼一覧退役に伴う Projects 移行',
        ...(entry.requiresOwnerApproval ? {
          requiresOwnerApproval: true,
          ownerApprovalState: 'pending',
          ...(entry.approvalReason ? { approvalReason: clipUtf8Bytes(entry.approvalReason, 600) } : {}),
        } : {}),
      };
      const beforeLen = proj.requirements.length;
      changeRequirement(proj, {
        action: 'add',
        body,
        iso: isoNow,
        belongs: (sid) => sessionsById.get(sid)?.projectId === entry.projectId,
        author: 'monet',
      });
      const added = proj.requirements.length > beforeLen ? proj.requirements.at(-1) : null;
      if (added) {
        proj.version = (proj.version ?? 1) + 1;
        proj.updatedAt = isoNow;
        finalReqId = added.id;
        created += 1;
      }
    });
    if (finalReqId) {
      followupStore.update(entry.followupId, {
        target: { projectId: entry.projectId, requirementId: finalReqId },
      }, {
        callerKind: 'monet',
        projectsById: new Map(projectStore.list().map((p) => [p.id, p])),
      });
    }
  }

  console.log(JSON.stringify({ mode: 'apply', migrated: plan.length, created, linkedExisting }, null, 2));
}
