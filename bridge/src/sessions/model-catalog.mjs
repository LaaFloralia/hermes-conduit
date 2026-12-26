// Canonical model catalog identity, availability and cross-entrance policy projection.
// Derived strictly from the single HQ registry (hq/harness/models.json) — never a second catalog.

export const CANONICAL_CATALOG_SCHEMA = 'laa.model-catalog.v1';

// Retired providers: never listed, launched, switched to, or retained.
export const RETIRED_PROVIDERS = new Set([
  'dsh-refuseless',
  'dots',
  'devin',
  'pi-local',
  'local',
  'ollama-local',
  'ollama',
  'lmstudio',
  'pi-opencode-free',
]);

// Normalized model keys that are retired even if a stale fixture omits `status: 'retired'`.
export const RETIRED_MODEL_KEYS = new Set([
  'muse-ember-1-1-free',
  'qwen3-4b',
]);

// Providers restricted strictly to non-picker worker/CLI routes (never offered as Work parent Session or Chat picker).
export const WORKER_ONLY_PROVIDERS = new Set([
  'opencode-free',
  'pi-openrouter',
]);

export const EFFORT_ORDER = ['minimal', 'low', 'medium', 'high', 'xhigh', 'max', 'ultra', 'ultracode'];
const EFFORT_RANK = new Map(EFFORT_ORDER.map((name, index) => [name, index]));
const EFFORT_SUFFIX_RE = /-(minimal|low|medium|high|xhigh|max|ultra|ultracode)$/i;
const LOCAL_PREFIX_RE = /^(?:ollama|lmstudio):/i;
const OWNER_MANUAL_GO_SESSION_MODELS = new Set(['deepseek-v4.1-flash-fast', 'muse-ember-1.1']);
const ORCHESTRATOR_MODELS = new Set(['gemini-pro-orchestrator-neon']);
const METERED_PROVIDERS = new Set([
  'pi-gemini-api',
  'pi-claude-api',
  'claude-api',
  'pi-openai-api',
  'hermes-claude-api',
  'hermes-openai-api',
  'pi-refuseless',
  'pi-openrouter',
  'pi-opengateway',
  'pi-deepinfra',
  'pi-fireworks',
  'devin-cloud',
]);

// Mirrors Swift LAAModelFilter normalization (route/prefix/bracket/slash/date stripped, lowercase).
export function normalizeModelKey(value) {
  if (typeof value !== 'string') return '';
  let raw = value.trim().toLowerCase();
  if (raw.startsWith('[')) {
    try {
      const parsed = JSON.parse(raw);
      if (Array.isArray(parsed) && typeof parsed.at(-1) === 'string') {
        raw = parsed.at(-1).trim().toLowerCase();
      }
    } catch { /* keep raw */ }
  }
  const bracket = raw.indexOf('[');
  if (bracket !== -1) raw = raw.slice(0, bracket);
  for (const prefix of ['openai-api:', 'openai:', 'anthropic:', 'google:', 'gemini:', 'custom:']) {
    if (raw.startsWith(prefix)) {
      raw = raw.slice(prefix.length);
      break;
    }
  }
  const slash = raw.lastIndexOf('/');
  if (slash !== -1) raw = raw.slice(slash + 1);
  raw = raw.replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '');
  raw = raw.replace(/-\d{8}$/, '');
  return raw;
}

export function stripEffortSuffix(value) {
  if (typeof value !== 'string') return '';
  const trimmed = value.trim();
  const stripped = trimmed.replace(EFFORT_SUFFIX_RE, '');
  return stripped || trimmed;
}

export function dedupeEfforts(efforts) {
  if (!Array.isArray(efforts)) return [];
  const seen = new Set();
  for (const raw of efforts) {
    if (typeof raw !== 'string') continue;
    const cleaned = raw.trim().toLowerCase();
    if (cleaned) seen.add(cleaned);
  }
  return [...seen].sort((a, b) => {
    const ra = EFFORT_RANK.has(a) ? EFFORT_RANK.get(a) : 999;
    const rb = EFFORT_RANK.has(b) ? EFFORT_RANK.get(b) : 999;
    return ra !== rb ? ra - rb : a.localeCompare(b);
  });
}

export function canonicalModelId(provider, modelId) {
  return `${String(provider ?? '').trim()}:${String(modelId ?? '').trim()}`;
}

export function isRetiredLocalOrFree(provider, modelId) {
  const cleanProvider = typeof provider === 'string' ? provider.trim().toLowerCase() : '';
  if (cleanProvider && RETIRED_PROVIDERS.has(cleanProvider)) return true;
  if (typeof modelId === 'string') {
    const trimmed = modelId.trim();
    if (LOCAL_PREFIX_RE.test(trimmed)) return true;
    const bare = trimmed.includes('/') ? trimmed.slice(trimmed.indexOf('/') + 1) : trimmed;
    const key = normalizeModelKey(bare);
    if (key && RETIRED_MODEL_KEYS.has(key)) return true;
  }
  return false;
}

export function isPoolExpired(pool, now = new Date()) {
  if (!pool || typeof pool !== 'object') return false;
  if (pool.group === 'ended' || pool.status === 'retired' || pool.status === 'stopped') return true;
  if (typeof pool.ends !== 'string' || !pool.ends) return false;
  const isoDay = pool.ends.slice(0, 10);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(isoDay)) return false;
  const ref = now instanceof Date ? now : new Date(now);
  if (Number.isNaN(ref.getTime())) return false;
  const todayUtc = ref.toISOString().slice(0, 10);
  return isoDay < todayUtc;
}

function expandModelId(table, value) {
  if (typeof value !== 'string') return value;
  return value.replace(/\{\{id:([^{}]+)\}\}/g, (written, key) => (
    typeof table?.models?.[key]?.modelId === 'string' ? table.models[key].modelId : written
  ));
}

function hasActiveWorkEntrance(table, provider, modelId, effort) {
  const entrances = Array.isArray(table?.entrances) ? table.entrances : [];
  return entrances.some((entry) => {
    if (!entry || !['active', 'manual'].includes(entry.status)) return false;
    const work = entry.work;
    if (!work || work.provider !== provider) return false;
    if (expandModelId(table, work.model) !== modelId) return false;
    return work.thinking == null || work.thinking === effort;
  });
}

function findPoolIdForRow(table, row) {
  const profiles = table?.profiles ?? {};
  for (const pid of Array.isArray(row?.profiles) ? row.profiles : []) {
    const pool = profiles[pid]?.pool;
    if (typeof pool === 'string' && pool) return pool;
  }
  return null;
}

function findModelKeyForRow(table, provider, modelId) {
  for (const [mkey, mentry] of Object.entries(table?.models ?? {})) {
    if (mentry && mentry.modelId === modelId && mentry.status !== 'retired') return mkey;
  }
  for (const prof of Object.values(table?.profiles ?? {})) {
    if (prof?.harness === provider && table?.models?.[prof.model]?.modelId === modelId) return prof.model;
  }
  return modelId;
}

function collectWorkerOnlyEntries(table, seenIds, disabledHarnesses, now) {
  const models = table?.models ?? {};
  const pools = table?.pools ?? {};
  const profiles = table?.profiles ?? {};
  const aliases = table?.aliases ?? {};
  const grouped = new Map();

  for (const [pid, prof] of Object.entries(profiles)) {
    if (!prof || typeof prof !== 'object' || Object.hasOwn(aliases, pid)) continue;
    const provider = prof.harness;
    if (typeof provider !== 'string' || !WORKER_ONLY_PROVIDERS.has(provider)) continue;
    if (RETIRED_PROVIDERS.has(provider) || disabledHarnesses.has(provider)) continue;
    const mentry = models[prof.model];
    const modelId = mentry?.modelId;
    if (typeof modelId !== 'string' || !modelId || mentry?.status === 'retired') continue;
    if (isRetiredLocalOrFree(provider, modelId)) continue;
    const poolId = typeof prof.pool === 'string' ? prof.pool : null;
    const pool = poolId ? pools[poolId] : null;
    if (!pool || pool.group === 'ended' || !['active', 'manual'].includes(pool.status)) continue;
    if (!hasActiveWorkEntrance(table, provider, modelId, prof.effort)) continue;

    const id = canonicalModelId(provider, modelId);
    if (seenIds.has(id)) continue;
    let bucket = grouped.get(id);
    if (!bucket) {
      bucket = {
        id,
        modelKey: prof.model,
        provider,
        harnessId: provider,
        modelId,
        wireModel: modelId,
        label: mentry.label ?? modelId,
        pool: poolId,
        poolStatus: pool.status,
        poolGroup: pool.group ?? null,
        poolExpired: isPoolExpired(pool, now),
        surfaces: ['worker'],
        efforts: [],
        chatEfforts: [],
        defaultEffort: null,
        profiles: [],
        chatProvider: null,
        supersededBy: null,
        manual: true,
        metered: METERED_PROVIDERS.has(provider),
        uncensored: mentry.uncensored === true,
        nonCommercial: mentry.nonCommercial === true,
        nonConfidential: true,
        onHold: pool.status === 'on_hold',
        available: true,
        unavailableReason: null,
        billing: provider === 'opencode-free'
          ? 'OpenCode Free $0 · 公式CLI（非機密専用）'
          : (pool.label ?? null),
        restrictions: {
          workParent: 'forbidden',
          workChild: 'manual_nonconfidential',
          chatRegular: 'forbidden',
          chatUncensored: 'forbidden',
          staffVoice: 'forbidden',
          ownerOnly: false,
          requiresOfficialClient: provider === 'opencode-free',
          requiresPrepaidBalance: provider === 'pi-openrouter' || provider === 'pi-deepinfra' || provider === 'pi-opengateway',
          separateFromGo: provider === 'opencode-free',
          reason: provider === 'opencode-free'
            ? '公式OpenCode CLIの非機密worker専用です（Work親Session禁止・Go枠非消費）'
            : provider === 'pi-opengateway'
              ? '前払いOpenGatewayクレジット（sionic-ai韓国ZDR固定・PRC deepseek不可・Santa 12/27 23:45 JST自動遮断→Eco）'
              : provider === 'pi-deepinfra'
                ? '旧DeepInfra直結クレジット（2026-12-24削除済み・fail-closed）。通常入口はOpenGateway（pi-opengateway）のみ'
                : '前払いOpenRouterクレジット（DeepInfra FP8 ZDR）の非機密worker専用です（Work親Session禁止）',
        },
      };
      grouped.set(id, bucket);
    }
    if (typeof prof.effort === 'string' && prof.effort) bucket.efforts.push(prof.effort);
    bucket.profiles.push(pid);
  }

  for (const entry of grouped.values()) {
    entry.efforts = dedupeEfforts(entry.efforts);
    entry.defaultEffort = entry.efforts.includes('high') ? 'high' : (entry.efforts[0] ?? null);
  }
  return [...grouped.values()];
}

function restrictionSummaryForPickerRow(row, { chatProvider, supersededBy, isOrchestrator }) {
  const { provider, model, surfaces = [], uncensored, nonConfidential, manual } = row;
  const hasSession = surfaces.includes('session');
  const hasChat = surfaces.includes('chat');
  const ownerManualNonConf = provider === 'pi-refuseless'
    || (provider === 'pi-opencode-go' && OWNER_MANUAL_GO_SESSION_MODELS.has(model));

  const isHelium = model === 'gemini-helium' || model === 'gemini-4-helium';
  const isAstraSub = provider === 'pi' && model === 'gpt-6.3-astra';

  let workParent = 'allowed';
  let workChild = 'allowed';
  let reason = null;
  if (!hasSession) {
    workParent = 'forbidden';
    workChild = provider === 'pi-opencode-go' && model === 'deepseek-v4.1-flash'
      ? 'manual_nonconfidential'
      : 'forbidden';
    if (provider === 'pi-opencode-go' && model === 'deepseek-v4.1-flash') {
      reason = 'Work親Sessionでは禁止されています（Chat・非機密worker専用）';
    } else if (provider === 'pi-colab-llm') {
      reason = 'Session選択から除外されています（Chat手動・公開データ専用）';
    } else {
      reason = 'Chat専用です（Work Sessionでは使用不可）';
    }
  } else if (isHelium) {
    workParent = manual === true ? 'manual' : 'allowed';
    workChild = 'forbidden';
    reason = 'Work Session 親（Orchestrator）専用です（サブエージェント・ワーカー禁止）';
  } else if (isAstraSub) {
    workParent = 'design_review_adviser_only';
    workChild = 'design_review_adviser_only';
    reason = 'デザイン・レビュー（Veritas 3段階）・Adviser専用です（サブ実装ワーカー禁止）';
  } else if (provider === 'pi-opengateway') {
    workParent = 'manual';
    workChild = 'allowed';
    reason = 'OpenGateway DS1214（sionic-ai韓国ZDR固定・PRC deepseekフォールバック禁止・前払$10・自動チャージOFF）。Santa（99%オフ）は2026-12-27 23:45 JSTで自動遮断しEco（常時90%オフ・256K入力ガード）へ切替';
  } else if (provider === 'pi-deepinfra') {
    workParent = 'manual';
    workChild = 'allowed';
    reason = 'Retired 2026-12-24（旧Workspace直結 ZDR DS1214・fail-closed）。通常入口はOpenGateway（pi-opengateway）のみ';
  } else if (provider === 'pi-fireworks') {
    workParent = 'manual';
    workChild = 'allowed';
    reason = 'Retired 2026-12-24（旧Fireworks Nexus Pro DS1214・fail-closed）。通常入口はOpenGateway（pi-opengateway）のみ';
  } else if (provider === 'devin-cloud') {
    workParent = 'manual_owner_nonconfidential';
    workChild = 'forbidden';
    reason = 'Devin Cloud（laalabx $200枠・2027-01-23期限・ZDR・追加課金$0）。オーナー手動の非機密親Session専用（子・自動・機密・フォールバック禁止）';
  } else if (ownerManualNonConf) {
    workParent = 'manual_owner_nonconfidential';
    workChild = 'forbidden';
    reason = provider === 'pi-refuseless'
      ? 'オーナー手動の非機密親Session・Monet（無検閲）Chat専用（子・自動・機密禁止）'
      : 'オーナー手動の非機密親Session専用（子・自動・機密禁止）';
  } else if (provider === 'pi-colab-llm') {
    workParent = 'manual_owner_nonconfidential';
    workChild = 'forbidden';
    reason = 'Colab Open-LLM（公開データ専用・オーナー手動親Sessionのみ）';
  } else if (isOrchestrator) {
    workParent = 'manual_owner';
    workChild = 'forbidden';
    reason = 'Work Session専用の内蔵Orchestratorです（社員Chatでは使用不可）';
  } else if (manual === true) {
    workParent = 'manual';
  }

  let chatRegular = 'forbidden';
  let chatUncensored = 'forbidden';
  let staffVoice = 'forbidden';
  if (hasChat && !isOrchestrator) {
    if (supersededBy) {
      chatRegular = 'superseded_by_route';
      staffVoice = 'superseded_by_route';
      reason = reason ?? `Chatでは ${supersededBy} に統合されています（非従量ルート優先）`;
    } else if (uncensored === true) {
      chatRegular = 'forbidden';
      chatUncensored = chatProvider === 'laa-monet-uncensored' ? 'allowed' : 'forbidden';
      staffVoice = 'forbidden';
    } else if (chatProvider) {
      chatRegular = nonConfidential ? 'allowed_nonconfidential' : 'allowed';
      staffVoice = 'allowed_no_fast';
    }
  } else if (hasSession && !hasChat) {
    reason = reason ?? 'Work Session専用です（社員Chatでは使用不可）';
  }

  return {
    workParent,
    workChild,
    chatRegular,
    chatUncensored,
    staffVoice,
    ownerOnly: ownerManualNonConf || isOrchestrator,
    nonConfidentialOnly: nonConfidential === true,
    supersededBy,
    reason,
  };
}

export function buildCanonicalCatalog(table, optionsResult, { now = new Date(), disabledHarnesses = new Set() } = {}) {
  const valid = Array.isArray(optionsResult?.models) && optionsResult.models.length > 0;
  const parentEfforts = new Map(optionsResult?.profiles?.map(p => [p.id, p.effort]));
  const pools = table?.pools ?? {};
  const chatModels = Array.isArray(optionsResult?.chat?.models) ? optionsResult.chat.models : [];
  const chatWinnerByKey = new Map();
  for (const cm of chatModels) {
    chatWinnerByKey.set(`${cm.chatProvider}\0${cm.chatModel}`, cm);
  }
  const maxForbidden = table?.dispatch?.effortRules?.maxForbidden === true;
  const stripMax = (list) => {
    const deduped = dedupeEfforts(list);
    return maxForbidden ? deduped.filter((effort) => effort.toLowerCase() !== 'max') : deduped;
  };
  const stripMaxDefault = (effort, efforts) => {
    if (!maxForbidden || typeof effort !== 'string' || effort.toLowerCase() !== 'max') return effort;
    return efforts.includes('high') ? 'high' : (efforts[0] ?? null);
  };

  const entries = [];
  const seenIds = new Set();

  if (valid) {
    for (const row of optionsResult.models) {
      const mkey = findModelKeyForRow(table, row.provider, row.model);
      const mentry = table?.models?.[mkey];
      const modelId = mentry?.modelId ?? row.model;
      const id = canonicalModelId(row.provider, modelId);
      const poolId = findPoolIdForRow(table, row);
      const pool = poolId ? pools[poolId] : null;
      const isOrchestrator = ORCHESTRATOR_MODELS.has(mkey) || ORCHESTRATOR_MODELS.has(modelId);

      // Determine whether this row won its Chat slot or was superseded by another route (e.g. pi-google > pi-gemini-api).
      let chatProvider = null;
      let chatEfforts = [];
      let supersededBy = null;
      if (row.surfaces?.includes('chat') && !isOrchestrator) {
        if ((row.provider === 'pi-refuseless' || row.provider === 'pi-colab-llm') && row.uncensored === true) {
          chatProvider = 'laa-monet-uncensored';
        } else {
          chatProvider = table?.employees?.providers?.[row.provider] ?? (row.provider === 'dsh' ? 'laa-dsh' : null);
        }
        if (chatProvider) {
          const chatModelKey = chatProvider === 'laa-pi' && (row.provider === 'pi-openai-api' || row.provider === 'pi-gemini-api' || row.provider === 'pi-claude-api')
            ? `${row.provider}/${modelId}`
            : modelId;
          const winner = chatWinnerByKey.get(`${chatProvider}\0${chatModelKey}`);
          if (winner && winner.provider === row.provider) {
            chatEfforts = stripMax(winner.efforts);
          } else if (winner) {
            supersededBy = canonicalModelId(winner.provider, winner.chatModel);
          }
        }
      }

      const metered = row.metered === true || METERED_PROVIDERS.has(row.provider) || /従量/.test(pool?.label ?? '');
      const restrictions = restrictionSummaryForPickerRow(
        { ...row, model: modelId },
        { chatProvider, supersededBy, isOrchestrator },
      );

      const parentProfiles = row.profiles.filter(id => parentEfforts.has(id));
      if (parentProfiles.length === 0 && row.surfaces.includes('session')) {
        restrictions.workParent = 'forbidden';
        restrictions.reason = '新規Work親Sessionでは使用できません';
      }
      const entryEfforts = stripMax(row.efforts);
      entries.push({
        id,
        modelKey: mkey,
        provider: row.provider,
        harnessId: row.harnessId,
        modelId,
        wireModel: row.model,
        label: row.label,
        pool: poolId,
        poolStatus: pool?.status ?? null,
        poolGroup: pool?.group ?? null,
        poolExpired: isPoolExpired(pool, now),
        surfaces: [...row.surfaces],
        efforts: entryEfforts,
        chatEfforts,
        defaultEffort: stripMaxDefault(row.defaultEffort, entryEfforts),
        profiles: [...row.profiles],
        parentProfiles,
        parentEfforts: parentProfiles.map(id => parentEfforts.get(id)),
        chatProvider: supersededBy ? null : chatProvider,
        supersededBy,
        manual: row.manual === true,
        metered,
        uncensored: row.uncensored === true,
        nonCommercial: row.nonCommercial === true,
        nonConfidential: row.nonConfidential === true,
        onHold: row.onHold === true,
        available: row.available !== false,
        unavailableReason: row.unavailableReason ?? null,
        billing: row.billing ?? null,
        restrictions,
      });
      seenIds.add(id);
    }

    const workerEntries = collectWorkerOnlyEntries(table, seenIds, disabledHarnesses, now).map((entry) => {
      if (!maxForbidden) return entry;
      const efforts = stripMax(entry.efforts);
      return { ...entry, efforts, defaultEffort: stripMaxDefault(entry.defaultEffort, efforts) };
    });
    entries.push(...workerEntries);
  }

  const retiredModels = Object.entries(table?.models ?? {})
    .filter(([, m]) => m?.status === 'retired' && typeof m.modelId === 'string')
    .map(([key, m]) => ({ key, modelId: m.modelId }));
  const localSpeechRetained = Object.entries(table?.models ?? {})
    .filter(([key, m]) => m && m.status !== 'retired' && /haas|whisper|tts|irodori/i.test(`${key} ${m.modelId ?? ''}`))
    .map(([key, m]) => ({ key, modelId: m.modelId }));

  return {
    schema: CANONICAL_CATALOG_SCHEMA,
    valid,
    defaultProfile: optionsResult?.defaultProfile ?? null,
    entries,
    summary: {
      totalEntries: entries.length,
      sessionEntries: entries.filter((e) => e.surfaces.includes('session')).length,
      chatRegularEntries: entries.filter((e) => e.surfaces.includes('chat') && e.chatProvider && !e.uncensored).length,
      chatUncensoredEntries: entries.filter((e) => e.surfaces.includes('chat') && e.chatProvider === 'laa-monet-uncensored' && e.uncensored).length,
      supersededChatEntries: entries.filter((e) => Boolean(e.supersededBy)).length,
      workerOnlyEntries: entries.filter((e) => e.surfaces.length === 1 && e.surfaces[0] === 'worker').length,
      retiredModelsExcluded: retiredModels.length,
      localSpeechRetained: localSpeechRetained.map((s) => s.key),
    },
  };
}

export function entriesForContext(catalog, context, opts = {}) {
  const entries = Array.isArray(catalog?.entries) ? catalog.entries : [];
  const eligible = [];
  const disabled = [];

  for (const entry of entries) {
    let reason = null;
    const r = entry.restrictions ?? {};
    const isSession = context === 'session_new' || context === 'session_switch';

    if (isSession) {
      const {
        owner = true,
        isChild = false,
        confidential = false,
        isFlow = false,
        currentProvider = null,
        providerSwitch = true,
        canChangeModel = true,
        persistent = false,
      } = opts;

      if (!entry.surfaces.includes('session')) {
        reason = r.reason ?? 'Work Sessionでは使用できません';
      } else if (context === 'session_new' && !isChild && entry.parentProfiles?.length === 0) {
        reason = '新規Work親Sessionでは使用できません';
      } else if (context === 'session_switch' && persistent) {
        reason = 'Persistent Sessionではモデル・提供元を変更できません';
      } else if (context === 'session_switch' && !canChangeModel) {
        reason = 'このSessionではモデル変更に対応していません';
      } else if (context === 'session_switch' && !providerSwitch && currentProvider && entry.provider !== currentProvider) {
        reason = 'このSessionでは提供元（プロバイダー）の途中切替に対応していません';
      } else if (isChild && r.workChild === 'forbidden') {
        reason = r.workParent === 'manual_owner_nonconfidential'
          ? '子Sessionでは使用できません（オーナー手動の親Session・非機密専用）'
          : '子Sessionでは使用できません';
      } else if (isFlow && (r.ownerOnly || r.workParent === 'manual_owner_nonconfidential')) {
        reason = '自動フローでは使用できません（オーナー手動専用）';
      } else if (!owner && r.ownerOnly) {
        reason = 'オーナー以外のSessionでは使用できません（オーナー手動専用）';
      } else if (confidential && entry.nonConfidential) {
        reason = '機密Sessionでは使用できません（非機密データ専用）';
      } else if (entry.available === false) {
        reason = entry.unavailableReason ?? 'このプロバイダーは現在利用できません';
      }
    } else if (context === 'chat_regular' || context === 'staff_bulk' || context === 'staff_voice') {
      const { confidential = false } = opts;
      if (entry.supersededBy) {
        reason = `Chatでは ${entry.supersededBy} に統合されています（非従量ルート優先）`;
      } else if (entry.uncensored) {
        reason = '無検閲モデルは Monet（無検閲）専用です（通常社員Chatでは使用不可）';
      } else if (!entry.surfaces.includes('chat') || !entry.chatProvider) {
        reason = r.reason ?? '社員Chatでは使用できません';
      } else if (confidential && entry.nonConfidential) {
        reason = '機密会話では使用できません（非機密データ専用）';
      } else if (entry.available === false) {
        reason = entry.unavailableReason ?? 'このプロバイダーは現在利用できません';
      }
    } else if (context === 'chat_uncensored') {
      if (!(entry.surfaces.includes('chat') && entry.uncensored && entry.chatProvider === 'laa-monet-uncensored')) {
        reason = 'Monet（無検閲）は専用の隔離プロバイダーのみ使用できます';
      } else if (entry.available === false) {
        reason = entry.unavailableReason ?? 'このプロバイダーは現在利用できません';
      }
    } else {
      reason = `未対応のコンテキスト: ${context}`;
    }

    if (reason) disabled.push({ entry, reason });
    else if (context === 'session_new' && !opts.isChild && entry.parentProfiles) {
      eligible.push({ ...entry, profiles: entry.parentProfiles, efforts: entry.parentEfforts,
        defaultEffort: entry.parentEfforts.includes(entry.defaultEffort) ? entry.defaultEffort : entry.parentEfforts[0] });
    } else eligible.push(entry);
  }

  return {
    context,
    eligible,
    disabled,
    distinctEligibleIds: [...new Set(eligible.map((e) => e.id))].sort(),
    distinctAllIds: [...new Set(entries.map((e) => e.id))].sort(),
  };
}

export function reconcileEntrances(table, optionsResult, opts = {}) {
  const catalog = optionsResult?.catalog ?? buildCanonicalCatalog(table, optionsResult, opts);
  const sessionNew = entriesForContext(catalog, 'session_new', { owner: true, isChild: false, confidential: false });
  const sessionSwitch = entriesForContext(catalog, 'session_switch', { owner: true, isChild: false, confidential: false, providerSwitch: true });
  const sessionConfidential = entriesForContext(catalog, 'session_new', { owner: true, isChild: false, confidential: true });
  const sessionChild = entriesForContext(catalog, 'session_new', { owner: true, isChild: true, confidential: false });
  const chatRegular = entriesForContext(catalog, 'chat_regular');
  const chatUncensored = entriesForContext(catalog, 'chat_uncensored');
  const staffBulkChat = entriesForContext(catalog, 'staff_bulk');
  const staffBulkVoice = entriesForContext(catalog, 'staff_voice');
  const workerOnly = catalog.entries.filter((e) => e.surfaces.length === 1 && e.surfaces[0] === 'worker');

  const sessionSet = new Set(sessionNew.distinctEligibleIds);
  const chatSet = new Set([...chatRegular.distinctEligibleIds, ...chatUncensored.distinctEligibleIds]);
  const shared = [...sessionSet].filter((id) => chatSet.has(id)).sort();

  const summarize = (view) => ({
    eligibleCount: view.distinctEligibleIds.length,
    disabledCount: view.disabled.length,
    eligibleIds: view.distinctEligibleIds,
    disabledReasons: view.disabled.map(({ entry, reason }) => ({ id: entry.id, reason })),
  });

  return {
    schema: catalog.schema,
    valid: catalog.valid,
    defaultProfile: catalog.defaultProfile,
    summary: catalog.summary,
    sharedSessionAndChatIds: shared,
    sharedCount: shared.length,
    entrances: {
      sessionNew: summarize(sessionNew),
      sessionSwitch: summarize(sessionSwitch),
      sessionConfidential: summarize(sessionConfidential),
      sessionChild: summarize(sessionChild),
      chatRegular: summarize(chatRegular),
      chatUncensored: summarize(chatUncensored),
      staffBulkChat: summarize(staffBulkChat),
      staffBulkVoice: summarize(staffBulkVoice),
    },
    workerOnly: workerOnly.map((e) => ({ id: e.id, pool: e.pool, reason: e.restrictions?.reason ?? null })),
    sessionNewEqualsSwitch: JSON.stringify(sessionNew.distinctEligibleIds) === JSON.stringify(sessionSwitch.distinctEligibleIds),
    chatRegularEqualsStaffBulk: JSON.stringify(chatRegular.distinctEligibleIds) === JSON.stringify(staffBulkChat.distinctEligibleIds),
  };
}
