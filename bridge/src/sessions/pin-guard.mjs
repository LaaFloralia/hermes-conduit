// Unconditional pin-protection helpers shared across Bridge session, daemon,
// lifecycle, flow, and task-dispatch layers.

// Tasks launched on the owner's phone also have a device ID. Only a manual
// New Session is kept after review; legacy staff dispatches have reserved keys.
export function isManualSession(row) {
  if (row?.parentId) return false;
  if (typeof row?.manualSession === 'boolean') return row.manualSession;
  return String(row?.createdBy ?? '').startsWith('dev_') && !/^(?:task|orch)-/.test(row?.requestId ?? '');
}

export const PIN_LABEL = 'laa.pinned';
const FALSEY_PIN_VALUES = new Set(['', '0', 'false', 'no', 'off', 'none']);

export function isTruthyPinValue(value) {
  if (value === true) return true;
  if (value === undefined || value === null || value === false) return false;
  return !FALSEY_PIN_VALUES.has(String(value).trim().toLowerCase());
}

export function isPinnedLabel(labels) {
  if (!labels || typeof labels !== 'object') return false;
  return isTruthyPinValue(labels[PIN_LABEL]);
}

// Bridge repo workspaces (`ws_<16 hex>`) and `home` are shared across many independent
// sessions. Only daemon conversation workspaces (`lws_...` / `wks_...` / etc.) are 1:1
// pinned workspaces that protect every session inside them.
export function isDaemonWorkspaceId(workspaceId) {
  return typeof workspaceId === 'string' && workspaceId !== '' && workspaceId !== 'home' && !/^ws_[0-9a-f]{16}$/.test(workspaceId);
}

export function isSessionRowPinned(row, { pinnedWorkspaceIds = null, pinnedAgentIds = null } = {}) {
  if (!row || typeof row !== 'object') return false;
  if (row.favorite === true) return true;
  if (isPinnedLabel(row.labels)) return true;
  if (pinnedWorkspaceIds && isDaemonWorkspaceId(row.workspaceId) && pinnedWorkspaceIds.has(row.workspaceId)) {
    return true;
  }
  const agentId = row.delegate?.sessionId;
  if (pinnedAgentIds && typeof agentId === 'string' && agentId && pinnedAgentIds.has(agentId)) {
    return true;
  }
  return false;
}

export function collectPinnedSets(rows) {
  const pinnedSessionIds = new Set();
  const pinnedAgentIds = new Set();
  const pinnedWorkspaceIds = new Set();
  for (const row of rows ?? []) {
    if (!row || typeof row !== 'object') continue;
    if (row.favorite !== true && !isPinnedLabel(row.labels)) continue;
    if (typeof row.id === 'string' && row.id) pinnedSessionIds.add(row.id);
    if (typeof row.delegate?.sessionId === 'string' && row.delegate.sessionId) pinnedAgentIds.add(row.delegate.sessionId);
    if (isDaemonWorkspaceId(row.workspaceId)) {
      pinnedWorkspaceIds.add(row.workspaceId);
    }
  }
  return { pinnedSessionIds, pinnedAgentIds, pinnedWorkspaceIds };
}

export function hasPinnedInTree(tree, opts = {}) {
  for (const row of tree ?? []) {
    if (isSessionRowPinned(row, opts)) return row;
  }
  return null;
}
