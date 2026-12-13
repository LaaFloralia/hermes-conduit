// The decision gateway sees a closed vocabulary only. Never send the prompt,
// instructions, project identifiers, thread, history or matched strings.
const questions = {
  surface: { type: 'choice', instructions: 'Choose where to answer. Only an explicit sandbox run needs Task.', criteria: {
    chat: 'Conversation, explanations, research or writing; no sandbox execution requested',
    task: 'Explicit sandbox execution required (sandboxRun=true)',
  } },
  model: { type: 'choice', instructions: 'Choose the smallest suitable model for these workload signals.', criteria: {
    hydrogen: 'Quick translation, short answer or simple transformation without analysis',
    neon: 'Ordinary conversation, drafting, ideation or focused research',
    carbon: 'Deep research, competing evidence, complex analysis or sandbox experiment',
  } },
  effort: { type: 'choice', instructions: 'Choose the depth of reasoning needed.', criteria: {
    low: 'Simple, quick or short transformation', standard: 'Ordinary explanation or writing',
    high: 'Complex, multi-step, comparative or evidence-intensive analysis',
  } },
};

function signalsFor(text) {
  const s = text.normalize('NFKC').toLowerCase();
  const execution = /実行して|走らせて|動かして|試して|ビルドして|インストールして|ベンチマークして|\b(?:run|install|execute|benchmark|build)\b/u.test(s);
  const sandbox = /\b(?:vm|sandbox|debian|linux|pytest|npm|python|bash)\b|仮想環境|サンドボックス|テストコード|スクリプト|コマンド/u.test(s);
  const noRun = /しない|せず|不要|やめて|禁止|説明だけ|方法|手順|とは|できますか|\b(?:without|never|don't|not|how to|explain|only describe)\b/u.test(s);
  const external = /ログイン|購入|課金|送金|メール送信|公開して|削除して|本番|\b(?:login|publish|deploy|purchase|delete|payment)\b/u.test(s);
  return {
    sandboxRun: execution && sandbox && !noRun && !external,
    quick: /一言|短く|簡潔|要約|翻訳|訳して|誤字|校正|\b(?:brief|translate|summarize|typo)\b/u.test(s),
    analysis: /比較|競合|分析|設計|根拠|深掘り|網羅|検証|多角|\b(?:compare|analyze|architecture|evidence|in-depth)\b/u.test(s),
    research: /調査|出典|調べ|一次資料|論文|\b(?:research|sources|references)\b/u.test(s),
    writing: /企画|アイデア|考えて|案を|原稿|下書き|\b(?:draft|brainstorm|write)\b/u.test(s),
    longRequest: s.length > 600,
  };
}

async function gateway(input) {
  if (process.env.NODE_TEST_CONTEXT || process.env.LAA_LAB_LANE_ID) return null;
  const { decide } = await import(process.env.LAA_D1_CLIENT_PATH || '/Users/laa/dev/laa-jev/d1_harness/client.mjs');
  return decide(input);
}

function reliable(answer, criteria) {
  if (!Number.isFinite(answer?.confidence) || answer.confidence < 0.85 || answer.confidence > 1
      || typeof answer.choice !== 'string' || !Object.hasOwn(criteria, answer.choice)) return false;
  const p = answer.probabilities;
  if (!p || Object.keys(p).length !== Object.keys(criteria).length
      || Object.keys(criteria).some(k => !Number.isFinite(p[k]) || p[k] < 0 || p[k] > 1)) return false;
  const second = Math.max(...Object.keys(criteria).filter(k => k !== answer.choice).map(k => p[k]));
  return p[answer.choice] - second >= 0.15;
}

export async function autoRoute(text, { decide = gateway, timeoutMs = 2000 } = {}) {
  const state = signalsFor(text);
  const deep = state.analysis || state.longRequest || state.sandboxRun;
  const light = state.quick && !state.research;
  const fallback = {
    surface: state.sandboxRun ? 'task' : 'chat',
    model: deep ? 'carbon' : light ? 'hydrogen' : 'neon',
    thinking: state.sandboxRun ? null : deep ? 'high' : light ? 'low' : 'standard',
    routeSource: 'rules',
  };
  let timer;
  try {
    const result = await Promise.race([
      decide({ purpose: 'hortensia-gemini-web-route', dataClass: 'synthetic', state, questions,
        timeoutMs, deadlineMs: Math.max(1, timeoutMs - 100) }),
      new Promise(resolve => { timer = setTimeout(resolve, timeoutMs); }),
    ]);
    if (!['d1', 'jev'].includes(result?.provider)) return fallback;
    const answers = result.answers;
    if (!Object.entries(questions).every(([key, q]) => reliable(answers?.[key], q.criteria))) return fallback;
    const surface = answers.surface.choice;
    if (surface === 'task' && !state.sandboxRun) return fallback;
    // Gemini Web does not expose a thinking control on Task/VM.
    return { surface, model: answers.model.choice, thinking: surface === 'chat' ? answers.effort.choice : null,
      routeSource: result.provider };
  } catch {
    return fallback;
  } finally {
    clearTimeout(timer);
  }
}
