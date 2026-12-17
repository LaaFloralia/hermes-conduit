// `laa-bridge alignment` — Monet sparring CLI for Routine, Goal, chronological Plan (計画),
// Mind, Principle, and Experience persisted into Brain (`Personal/alignment.json` + managed MD blocks)
// and rendered in Japanese inside Hortensia.

import { resolveStateDir } from './config.mjs';
import { createOwnerAlignmentService } from './owner-alignment.mjs';
import { exitCodeFor } from './cli-tasks.mjs';
import { BridgeError } from './errors.mjs';

export const ALIGNMENT_USAGE = `laa-bridge alignment — Monet壁打ち・Brain反映（計画・ルーティン・目標・マインド・原則・経験）
  alignment list [--category all|plan|routine|goal|mind|principle|experience] [--status all|draft|adopted|paused|completed] [--json]
  alignment show <itemId> [--json]
  alignment add --category <cat> --title-ja <text> [--body-ja <text>] [--detail-ja <text>]
                [--summary-en <text>] [--directive <text>] [--target-date YYYY-MM-DD]
                [--timeframe-ja <text>] [--order N] [--priority N] [--tag <text>]
                [--status draft|adopted|paused|completed] [--confirmed-by owner] [--sync-owner] [--id <id>] [--json]
  alignment edit <itemId> [--category <cat>] [--title-ja <text>] [--body-ja <text>] [--detail-ja <text>]
                [--summary-en <text>] [--directive <text>] [--target-date YYYY-MM-DD]
                [--timeframe-ja <text>] [--order N] [--priority N] [--tag <text>]
                [--status draft|adopted|paused|completed] [--confirmed-by owner] [--json]
  alignment adopt <itemId> --confirmed-by owner [--json]
  alignment remove <itemId> [--json]
  alignment sync [--json]
`;

const ALLOWED = {
  list: ['category', 'status'],
  show: [],
  add: [
    'category', 'title-ja', 'body-ja', 'detail-ja', 'summary-en', 'directive',
    'target-date', 'timeframe-ja', 'order', 'priority', 'tag', 'status',
    'confirmed-by', 'sync-owner', 'id',
  ],
  edit: [
    'category', 'title-ja', 'body-ja', 'detail-ja', 'summary-en', 'directive',
    'target-date', 'timeframe-ja', 'order', 'priority', 'tag', 'status',
    'confirmed-by',
  ],
  adopt: ['confirmed-by'],
  remove: [],
  sync: [],
};

function toArray(value) {
  if (value === undefined || value === null) return undefined;
  return Array.isArray(value) ? value : [value];
}

export async function alignmentCommand(argv, flags, io = {}) {
  const write = io.write ?? ((s) => process.stdout.write(s));
  const writeErr = io.writeErr ?? ((s) => process.stderr.write(s));
  const usage = (message) => { throw new BridgeError(428, 'usage_error', message); };

  try {
    const [sub, given] = argv;
    if (!sub || sub === 'help' || flags.help) {
      write(ALIGNMENT_USAGE);
      return 0;
    }
    if (!Object.hasOwn(ALLOWED, sub)) usage('不明な alignment サブコマンドです。');
    const needsArg = ['show', 'edit', 'adopt', 'remove'].includes(sub);
    if (argv.length !== (needsArg ? 2 : 1)) usage('引数の数が正しくありません。');
    for (const key of Object.keys(flags)) {
      if (key !== 'json' && !ALLOWED[sub].includes(key)) usage(`不明なオプション: --${key}`);
    }
    const requireFlag = (k) => {
      if (typeof flags[k] !== 'string' || !flags[k].trim()) usage(`--${k} が必要です。`);
      return flags[k];
    };

    const dir = io.dir ?? resolveStateDir();
    const service = io.service ?? createOwnerAlignmentService({ dir });
    const agentActor = { kind: 'agent', sessionId: process.env.PASEO_AGENT_ID ?? null, name: 'Monet' };

    let result;
    if (sub === 'list') {
      result = service.list({ category: flags.category ?? 'all', status: flags.status ?? 'all' });
    } else if (sub === 'show') {
      result = service.get(given);
    } else if (sub === 'add') {
      result = service.create({
        body: {
          id: flags.id,
          category: requireFlag('category'),
          titleJa: requireFlag('title-ja'),
          bodyJa: flags['body-ja'] ?? flags['title-ja'],
          detailJa: flags['detail-ja'] ?? null,
          summaryEn: flags['summary-en'] ?? null,
          agentDirectives: toArray(flags.directive) ?? [],
          targetDate: flags['target-date'] ?? null,
          timeframeJa: flags['timeframe-ja'] ?? null,
          order: flags.order !== undefined ? Number(flags.order) : undefined,
          priority: flags.priority !== undefined ? Number(flags.priority) : undefined,
          tags: toArray(flags.tag) ?? [],
          status: flags.status ?? 'draft',
          confirmedBy: flags['confirmed-by'] ?? null,
          syncOwner: Boolean(flags['sync-owner']),
        },
        actor: agentActor,
      });
    } else if (sub === 'edit') {
      const body = {};
      if (flags.category !== undefined) body.category = flags.category;
      if (flags['title-ja'] !== undefined) body.titleJa = flags['title-ja'];
      if (flags['body-ja'] !== undefined) body.bodyJa = flags['body-ja'];
      if (flags['detail-ja'] !== undefined) body.detailJa = flags['detail-ja'];
      if (flags['summary-en'] !== undefined) body.summaryEn = flags['summary-en'];
      if (flags.directive !== undefined) body.agentDirectives = toArray(flags.directive);
      if (flags['target-date'] !== undefined) body.targetDate = flags['target-date'];
      if (flags['timeframe-ja'] !== undefined) body.timeframeJa = flags['timeframe-ja'];
      if (flags.order !== undefined) body.order = Number(flags.order);
      if (flags.priority !== undefined) body.priority = Number(flags.priority);
      if (flags.tag !== undefined) body.tags = toArray(flags.tag);
      if (flags.status !== undefined) body.status = flags.status;
      if (flags['confirmed-by'] !== undefined) body.confirmedBy = flags['confirmed-by'];
      result = service.update({ itemId: given, body, actor: agentActor });
    } else if (sub === 'adopt') {
      result = service.update({
        itemId: given,
        body: {
          status: 'adopted',
          confirmedBy: flags['confirmed-by'] ?? null,
        },
        actor: agentActor,
      });
    } else if (sub === 'remove') {
      result = service.remove({ itemId: given });
    } else if (sub === 'sync') {
      result = service.syncBrain();
    }

    if (flags.json) {
      write(`${JSON.stringify({ ok: true, data: result })}\n`);
    } else if (sub === 'list') {
      if (!result.items.length) {
        write('項目はありません。\n');
      } else {
        for (const item of result.items) {
          const mark = item.status === 'adopted' ? '●' : item.status === 'completed' ? '✓' : item.status === 'paused' ? '□' : '○';
          const when = item.timeframeJa || item.targetDate || '';
          write(`${mark} ${item.id} [${item.category}/${item.statusLabelJa}] ${when ? `(${when}) ` : ''}${item.titleJa}\n`);
        }
      }
    } else if (sub === 'show') {
      const it = result.item;
      write(`${it.id}  [${it.category}/${it.statusLabelJa}] ${it.titleJa}\n`);
      if (it.timeframeJa || it.targetDate) write(`  時期: ${it.timeframeJa ?? it.targetDate}\n`);
      write(`  内容: ${it.bodyJa}\n`);
      if (it.detailJa) write(`  補足: ${it.detailJa}\n`);
      if (it.summaryEn) write(`  Summary (EN): ${it.summaryEn}\n`);
    } else if (sub === 'sync') {
      write(`Brain同期完了（更新 ${result.synced.filter((s) => s.updated).length}件 / 全${result.snapshot.summary.total}件）。\n`);
    } else {
      write(`更新しました（全${result.summary.total}件 / 確定${result.summary.adopted}件, rev ${result.revision}）。\n`);
    }
    return 0;
  } catch (error) {
    const code = error instanceof BridgeError ? error.code : 'alignment_error';
    const message = error instanceof BridgeError ? error.message : String(error?.message ?? error);
    if (flags.json) {
      write(`${JSON.stringify({ ok: false, error: { code, message } })}\n`);
    } else {
      writeErr(`laa-bridge alignment: ${message}\n`);
    }
    return exitCodeFor(error);
  }
}
