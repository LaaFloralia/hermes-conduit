import { randomBytes } from 'node:crypto';
import { resolveStateDir } from './config.mjs';
import { createToolProposalStore } from './tool-proposals/store.mjs';
import { createToolProposalService } from './tool-proposals/service.mjs';
import { exitCodeFor } from './cli-tasks.mjs';
import { BridgeError } from './errors.mjs';

export const PROPOSALS_USAGE = `laa-bridge proposal — ツール導入提案（無料・有料とも通知なしで提案。有料の採用承認は社長端末のみ）
  proposal add --title <text> --app <targetApp> --tool <name> [--vendor <text>] [--url <https…>]
               --pricing free|paid|freemium|usage [--amount <n> --currency JPY|USD --period month|year|once|usage]
               [--tax-included yes|no] --outcome <text> --rationale <text> [--evidence <text>]
               [--effort small|medium|large] [--request-id <id>] [--agent <id>] [--name <text>] [--json]
  proposal list [--status active|open|deferred|adopted|done|all] [--app <targetApp>] [--json]
  proposal show <tpr_id> [--json]
  proposal adopt <tpr_id> [--note <text>] [--json]             （無料ツールのみ。有料は社長端末必須）
  proposal defer <tpr_id> [--until YYYY-MM-DD] [--note <text>] [--json]
  proposal dismiss <tpr_id> [--reason <text>] [--json]
  proposal pickup <tpr_id> --plan <planId> [--json]            （統括用）
  proposal done <tpr_id> --result <text> [--json]              （統括用）
  proposal purchase-check <tpr_id> --amount <n> --currency JPY|USD --period month|year|once|usage [--json]
`;

const ALLOWED = {
  add: ['title', 'app', 'tool', 'vendor', 'url', 'pricing', 'amount', 'currency', 'period', 'tax-included', 'outcome', 'rationale', 'evidence', 'effort', 'request-id', 'agent', 'name'],
  list: ['status', 'app'],
  show: [],
  adopt: ['note'],
  defer: ['until', 'note'],
  dismiss: ['reason'],
  pickup: ['plan'],
  done: ['result'],
  'purchase-check': ['amount', 'currency', 'period'],
};

export async function proposalsCommand(argv, flags, io = {}) {
  const write = io.write ?? ((s) => process.stdout.write(s));
  const writeErr = io.writeErr ?? ((s) => process.stderr.write(s));
  const usage = (message) => { throw new BridgeError(428, 'usage_error', message); };

  try {
    const [sub, given] = argv;
    if (!sub || sub === 'help' || flags.help) {
      write(PROPOSALS_USAGE);
      return 0;
    }
    if (!Object.hasOwn(ALLOWED, sub)) usage('不明な proposal サブコマンドです。');
    const needsArg = ['show', 'adopt', 'defer', 'dismiss', 'pickup', 'done', 'purchase-check'].includes(sub);
    if (argv.length !== (needsArg ? 2 : 1)) usage('引数の数が正しくありません。');
    for (const key of Object.keys(flags)) {
      if (key !== 'json' && !ALLOWED[sub].includes(key)) usage(`不明なオプション: --${key}`);
    }
    const requireFlag = (k) => {
      if (typeof flags[k] !== 'string' || !flags[k].trim()) usage(`--${k} が必要です。`);
      return flags[k];
    };

    const dir = io.dir ?? resolveStateDir();
    const service = io.service ?? createToolProposalService({ store: createToolProposalStore({ dir }) });
    const agentActor = { kind: 'agent', sessionId: flags.agent ?? process.env.PASEO_AGENT_ID ?? null, name: flags.name ?? 'agent' };

    let result;
    if (sub === 'add') {
      const pricingType = requireFlag('pricing');
      let cost = null;
      if (flags.amount !== undefined || flags.currency !== undefined || flags.period !== undefined) {
        cost = {
          amount: Number(requireFlag('amount')),
          currency: requireFlag('currency'),
          period: requireFlag('period'),
          taxIncluded: flags['tax-included'] === 'yes' ? true : flags['tax-included'] === 'no' ? false : null,
          note: null,
        };
      }
      const proposal = service.add({
        requestId: flags['request-id'] ?? `cli-${randomBytes(8).toString('hex')}`,
        title: requireFlag('title'),
        targetApp: requireFlag('app'),
        tool: { name: requireFlag('tool'), vendor: flags.vendor ?? null, url: flags.url ?? null },
        pricingType,
        cost,
        expectedOutcome: requireFlag('outcome'),
        rationale: requireFlag('rationale'),
        evidence: flags.evidence ?? null,
        effort: flags.effort ?? 'small',
        source: { sessionId: flags.agent ?? process.env.PASEO_AGENT_ID ?? null, name: flags.name ?? null },
      }, { author: 'agent' });
      result = { proposal };
    } else if (sub === 'list') {
      result = service.list({ status: flags.status ?? 'active', targetApp: flags.app ?? null });
    } else if (sub === 'show') {
      result = service.get(given);
    } else if (sub === 'adopt') {
      result = service.adopt(given, { note: flags.note ?? null }, agentActor);
    } else if (sub === 'defer') {
      result = service.defer(given, { until: flags.until ?? null, note: flags.note ?? null }, agentActor);
    } else if (sub === 'dismiss') {
      result = service.dismiss(given, { reason: flags.reason ?? null }, agentActor);
    } else if (sub === 'pickup') {
      result = service.pickup(given, requireFlag('plan'));
    } else if (sub === 'done') {
      result = service.done(given, requireFlag('result'));
    } else if (sub === 'purchase-check') {
      result = service.purchaseCheck(given, {
        amount: Number(requireFlag('amount')),
        currency: requireFlag('currency'),
        period: requireFlag('period'),
      });
    }

    if (flags.json) {
      write(`${JSON.stringify({ ok: true, data: result })}\n`);
    } else if (sub === 'list') {
      if (!result.items.length) write('ツール提案はありません。\n');
      for (const p of result.items) {
        const price = p.cost ? `${p.cost.currency} ${p.cost.amount}/${p.cost.period}` : p.pricingType;
        write(`${p.id} [${p.status}] (${p.targetAppLabel} · ${price}) ${p.title}\n`);
      }
    } else if (sub === 'purchase-check') {
      write(`${result.allowed ? 'ALLOWED' : 'DENIED'}: ${result.reason}\n`);
    } else {
      const p = result.proposal;
      write(`${p.id} [${p.status}] ${p.title} (${p.targetAppLabel})\n`);
    }

    if (sub === 'purchase-check' && !result.allowed) return 4;
    return 0;
  } catch (error) {
    const code = error instanceof BridgeError ? error.code : 'proposal_error';
    const message = error instanceof BridgeError ? error.message : String(error?.message ?? error);
    if (flags.json) {
      write(`${JSON.stringify({ ok: false, error: { code, message } })}\n`);
    } else {
      writeErr(`laa-bridge proposal: ${message}\n`);
    }
    return exitCodeFor(error);
  }
}
