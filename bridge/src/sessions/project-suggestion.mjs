// A suggestion never starts work. Resolve to a live ID before the app reserves
// the session request so reconnect/retry replays exactly the same project.
// Only the closed vocabulary below crosses the decision gateway. No prompts,
// project names from the store, instructions, files, IDs or history.
const topics = [
  ['workspace', ['hortensia', 'オルタンシア', 'laaアプリ', 'hermes-conduit'], 'Work sessions, chat, notifications, calendar and employee calls', /new session|セッション|社員チャット|通話画面|判断ボード|通知バッジ|workタブ|チャット履歴/],
  ['reference', ['alstroemeria', 'アルストロメリア', 'console', 'コンソール'], 'read-only inventory, settings browser, system map and catalogue', /台帳|カタログ|catalogue|仕組みの地図|実行基盤の表示/],
  ['business', ['magnolia', 'マグノリア'], 'business development, revenue, marketing and publishing', /事業化|収益化|有料記事|販促|note記事|広報|マーケティング|商品企画/],
  ['creative', ['astrantia', 'アストランティア', 'studio'], 'creative production and media editing', /マスコット|動画編集|動画制作|画像生成|ロゴ制作|モーション|3dモデル|名刺/],
  ['dictation', ['campanula', 'カンパニュラ', 'laa voice'], 'dictation and keyboard', /音声入力|音声認識|キーボード拡張|文字起こし/],
  ['platform', ['ハーネス', 'harness'], 'model infrastructure, orchestration and runtime', /利用枠|定額枠|サブエージェント|モデル選定|実行基盤|自律監督|ルーティング/],
  ['devices', ['端末操作', 'laa-phone', 'laa-nav', 'roamrun'], 'remote device control', /遠隔操作|画面操作|端末を操作|iphoneを操作|macbookを操作/],
  ['skills', ['共通スキル', 'skill-builder'], 'agent skill creation and maintenance', /スキル化|スキルを作|スキルの更新|スキルを改|skill\.md/],
  ['journal', ['triteleia', 'トリテレイア', 'journal'], 'journal', /取引日誌|トレード日誌|取引記録/],
  ['market', ['gazania', 'ガザニア', 'trading'], 'research', /バックテスト|自動売買|mt5|チャート外分析/],
];
// Expand *literal* alternatives from our own static table, never matched
// substrings from the incoming message. Do not add regex syntax to this list.
const keywords = new Map(topics.map(([key, , , pattern]) => [key, pattern.source.replaceAll('\\.', '.').split('|')]));
const normalize = (s) => s.normalize('NFKC').toLowerCase().trim();
function mentions(text, name) {
  const escaped = name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  return new RegExp(`(?<![a-z0-9])${escaped}(?![a-z0-9])`, 'u').test(text);
}

async function gateway(input) {
  if (process.env.NODE_TEST_CONTEXT || process.env.LAA_LAB_LANE_ID) return null;
  const { decide } = await import(process.env.LAA_D1_CLIENT_PATH || '/Users/laa/dev/laa-jev/d1_harness/client.mjs');
  return decide(input);
}

export async function suggestProject(prompt, projects, { decide = gateway, timeoutMs = 1250 } = {}) {
  const text = normalize(prompt);
  const explicit = [];
  const candidates = new Map();
  for (const project of projects) {
    if (project.archivedAt || project.id === 'prj_000000000000') continue;
    const name = normalize(project.name);
    const topic = topics.find(([, aliases]) => aliases.includes(name));
    if ((topic?.[1] ?? [name]).some((alias) => alias.length > 1 && mentions(text, alias))) explicit.push(project.id);
    if (topic && topic[3].test(text)) {
      const key = topic[0];
      candidates.set(key, candidates.has(key) ? null : project.id);
    }
  }
  if (explicit.length) return explicit.length === 1 ? explicit[0] : null;
  if (!candidates.size || [...candidates.values()].includes(null)) return null;
  // Trading and private subjects stay local. Never guess between two areas.
  const local = candidates.size === 1 ? candidates.values().next().value : null;
  if (candidates.has('market') || candidates.has('journal') || /口座|財務|税務|認証|秘密|パスワード|brain|cfo|argus/.test(text)) return local;
  const signals = [...candidates.keys()];
  const hints = signals.flatMap(key => keywords.get(key).filter(word => text.includes(word)));
  const criteria = Object.fromEntries(topics.filter(([key]) => candidates.has(key)).map(([key, , scope]) => [key,
    `${scope}: ${keywords.get(key).filter(word => hints.includes(word)).join(', ')}`]));
  criteria.unknown = 'Insufficient information or several equally relevant domains';
  let timer;
  try {
    const result = await Promise.race([
      decide({ purpose: 'project-triage', dataClass: 'synthetic', state: { topics: hints },
        questions: { project: { type: 'choice', instructions: 'Select the single matching project domain for these topic signals, otherwise unknown.', criteria } },
        timeoutMs, deadlineMs: Math.max(1, timeoutMs - 100) }),
      new Promise((resolve) => { timer = setTimeout(resolve, timeoutMs); }),
    ]);
    if (!result) return local;
    const answer = result.answers?.project;
    if (result.provider !== 'd1' || result.model !== 'd1.2-ultra' || !Number.isFinite(answer?.confidence)
        || answer.confidence < 0.85 || answer.confidence > 1) return null;
    return candidates.get(answer.choice) ?? null;
  } catch {
    return local;
  } finally {
    clearTimeout(timer);
  }
}
