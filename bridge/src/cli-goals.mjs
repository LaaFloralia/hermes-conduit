import { resolveStateDir } from './config.mjs';
import { createOwnerGoalService } from './owner-goals.mjs';
import { exitCodeFor } from './cli-tasks.mjs';
import { BridgeError } from './errors.mjs';

export const GOALS_USAGE = `laa-bridge goals — 社長の目標（正本 hq/owner/plan.yaml。CLIからは草案の作成・編集のみ）
  goals list [--horizon short|mid|long|all] [--status open|completed|all] [--json]
  goals show <goalId> [--json]
  goals add --title <text> --criteria <text> [--id <id>] [--target-date YYYY-MM-DD]
            [--horizon short|mid|long] [--note <text>] [--json]
  goals edit <goalId> [--title <text>] [--criteria <text>] [--note <text>] [--json]
  goals milestone-add <goalId> --title <text> [--id <id>] [--target-date YYYY-MM-DD] [--json]
`;

const ALLOWED = {
  list: ['horizon', 'status'],
  show: [],
  add: ['title', 'criteria', 'id', 'target-date', 'horizon', 'note'],
  edit: ['title', 'criteria', 'note', 'status', 'target-date', 'horizon'],
  'milestone-add': ['title', 'id', 'target-date'],
};

export async function goalsCommand(argv, flags, io = {}) {
  const write = io.write ?? ((s) => process.stdout.write(s));
  const writeErr = io.writeErr ?? ((s) => process.stderr.write(s));
  const usage = (message) => { throw new BridgeError(428, 'usage_error', message); };

  try {
    const [sub, given] = argv;
    if (!sub || sub === 'help' || flags.help) {
      write(GOALS_USAGE);
      return 0;
    }
    if (!Object.hasOwn(ALLOWED, sub)) usage('不明な goals サブコマンドです。');
    const needsArg = ['show', 'edit', 'milestone-add'].includes(sub);
    if (argv.length !== (needsArg ? 2 : 1)) usage('引数の数が正しくありません。');
    for (const key of Object.keys(flags)) {
      if (key !== 'json' && !ALLOWED[sub].includes(key)) usage(`不明なオプション: --${key}`);
    }
    const requireFlag = (k) => {
      if (typeof flags[k] !== 'string' || !flags[k].trim()) usage(`--${k} が必要です。`);
      return flags[k];
    };

    const dir = io.dir ?? resolveStateDir();
    const service = io.service ?? createOwnerGoalService({ dir });
    const agentActor = { kind: 'agent', sessionId: process.env.PASEO_AGENT_ID ?? null, name: null };

    let result;
    if (sub === 'list') {
      result = service.list({ horizon: flags.horizon ?? 'all', status: flags.status ?? 'all' });
    } else if (sub === 'show') {
      result = service.get(given);
    } else if (sub === 'add') {
      result = service.create({
        body: {
          id: flags.id,
          title: requireFlag('title'),
          successCriteria: requireFlag('criteria'),
          targetDate: flags['target-date'] ?? null,
          horizon: flags.horizon ?? null,
          note: flags.note ?? null,
        },
        actor: agentActor,
      });
    } else if (sub === 'edit') {
      const body = {};
      if (flags.title !== undefined) body.title = flags.title;
      if (flags.criteria !== undefined) body.successCriteria = flags.criteria;
      if (flags.note !== undefined) body.note = flags.note;
      if (flags.status !== undefined) body.status = flags.status;
      if (flags['target-date'] !== undefined) body.targetDate = flags['target-date'];
      if (flags.horizon !== undefined) body.horizon = flags.horizon;
      result = service.update({ goalId: given, body, actor: agentActor });
    } else if (sub === 'milestone-add') {
      result = service.addMilestone({
        goalId: given,
        body: {
          id: flags.id,
          title: requireFlag('title'),
          targetDate: flags['target-date'] ?? null,
        },
        actor: agentActor,
      });
    }

    if (flags.json) {
      write(`${JSON.stringify({ ok: true, data: result })}\n`);
    } else if (sub === 'list') {
      if (!result.goals.length) {
        write('目標はありません。\n');
      } else {
        for (const g of result.goals) {
          const mark = g.overdue ? '▲' : g.status === 'completed' ? '●' : g.status === 'paused' ? '□' : '○';
          write(`${mark} ${g.id} [${g.horizon}/${g.status}] ${g.title}${g.targetDate ? ` (${g.targetDate})` : ''}\n`);
        }
      }
    } else if (sub === 'show') {
      const g = result.goal;
      write(`${g.id}  ${g.title}\n  区分: ${g.horizon} (${g.horizonSource})  状態: ${g.status}  期限: ${g.targetDate ?? '未設定'}\n  達成条件: ${g.successCriteria}\n`);
      if (g.note) write(`  メモ: ${g.note}\n`);
      for (const m of g.milestones) {
        write(`  - [${m.done ? 'x' : ' '}] ${m.id} ${m.title}${m.targetDate ? ` (${m.targetDate})` : ''}\n`);
      }
    } else {
      write(`更新しました（目標 ${result.goals.length}件, rev ${result.revision}）。\n`);
    }
    return 0;
  } catch (error) {
    const code = error instanceof BridgeError ? error.code : 'goals_error';
    const message = error instanceof BridgeError ? error.message : String(error?.message ?? error);
    if (flags.json) {
      write(`${JSON.stringify({ ok: false, error: { code, message } })}\n`);
    } else {
      writeErr(`laa-bridge goals: ${message}\n`);
    }
    return exitCodeFor(error);
  }
}
