import { resolveStateDir } from './config.mjs';
import { createBusinessService } from './business/service.mjs';
import { createDecisionStore } from './decisions/store.mjs';
import { createDecisionService } from './decisions/service.mjs';
import { createOwnerGoalService } from './owner-goals.mjs';
import { exitCodeFor } from './cli-tasks.mjs';
import { BridgeError } from './errors.mjs';

export const BUSINESS_USAGE = `laa-bridge business — 事業ワークストリーム・粗利台帳・コンプライアンス・承認ゲート
  business overview [--month YYYY-MM] [--json]
  business ws list [--stage <s>] [--vertical <v>] [--json]
  business ws show <wsId> [--json]
  business ws add --name <text> --vertical <v> [--summary <text>] [--lead <id>] [--project <prjId>] [--goal <goalId>] [--json]
  business ws set <wsId> [--name <text>] [--summary <text>] [--stage <stage>] [--lead <id>] [--project <prjId>] [--goal <goalId>] [--json]
  business gate <wsId> <gateId> --status not_started|in_review [--evidence-kind <k> --evidence-ref <text> --reviewed-by <text> --reviewed-on YYYY-MM-DD] [--expires-on YYYY-MM-DD] [--note <text>] [--json]
  business ledger list [--month YYYY-MM] [--ws <wsId>] [--basis realized|estimate] [--json]
  business ledger add --ws <wsId> --basis realized|estimate --type revenue|refund|cogs|platform_fee|ai_runtime
                      --amount <n> [--currency JPY|USD] [--amount-yen <n>] [--tax included|excluded|exempt]
                      --occurred-on YYYY-MM-DD [--settled-on YYYY-MM-DD] [--evidence-kind <k> --evidence-ref <text>]
                      [--memo <text>] [--replaces <bleId>] [--request-id <id>] [--json]
  business ledger confirm <bleId> [--agent <id>] [--name <text>] [--json]
  business ledger void <bleId> --reason <text> [--json]
  business action request <wsId> --type <actionType> --title <text> --summary <text>
                          [--target-kind <k> --target-label <text>] [--amount <n> --currency JPY|USD --period once|month|year|usage]
                          [--compliance-enabling] [--request-id <id>] [--agent <id>] [--name <text>] [--json]
  business action show <actionId> [--json]
  business action complete <actionId> --result executed|failed|cancelled [--evidence <text>] [--json]
  business allocation show <YYYY-MM> [--json]
  business allocation set <YYYY-MM> --rule <contractId>:<sharePct>[:<wsId>] [--note <text>] [--json]
`;

export async function businessCommand(argv, flags, io = {}) {
  const write = io.write ?? ((s) => process.stdout.write(s));
  const writeErr = io.writeErr ?? ((s) => process.stderr.write(s));
  const usage = (message) => { throw new BridgeError(428, 'usage_error', message); };
  const reqFlag = (k) => {
    if (typeof flags[k] !== 'string' || !flags[k].trim()) usage(`--${k} が必要です。`);
    return flags[k];
  };

  try {
    const [group, sub, arg1] = argv;
    if (!group || group === 'help' || flags.help) {
      write(BUSINESS_USAGE);
      return 0;
    }

    const dir = io.dir ?? resolveStateDir();
    const decisions = io.decisions ?? createDecisionService({ store: createDecisionStore({ dir }) });
    const goals = io.goals ?? createOwnerGoalService({ dir });
    const service = io.service ?? createBusinessService({
      dir,
      decisions,
      readProfitTarget: (m) => goals.getProfitTarget(m),
    });

    const agentActor = {
      kind: 'agent',
      sessionId: flags.agent ?? process.env.PASEO_AGENT_ID ?? null,
      name: flags.name ?? 'agent',
    };

    let result;
    if (group === 'overview') {
      result = await service.overview({ month: flags.month ?? null });
    } else if (group === 'ws') {
      if (sub === 'list') {
        result = await service.listWorkstreams({ stage: flags.stage ?? null, vertical: flags.vertical ?? null });
      } else if (sub === 'show') {
        if (!arg1) usage('wsId が必要です。');
        result = await service.getWorkstream(arg1);
      } else if (sub === 'add') {
        result = await service.createWorkstream({
          body: {
            name: reqFlag('name'),
            vertical: reqFlag('vertical'),
            summary: flags.summary ?? '',
            leadStaff: flags.lead ?? null,
            projectId: flags.project ?? null,
            goalId: flags.goal ?? null,
          },
        });
      } else if (sub === 'set') {
        if (!arg1) usage('wsId が必要です。');
        const body = {};
        if (flags.name !== undefined) body.name = flags.name;
        if (flags.summary !== undefined) body.summary = flags.summary;
        if (flags.stage !== undefined) body.stage = flags.stage;
        if (flags.lead !== undefined) body.leadStaff = flags.lead;
        if (flags.project !== undefined) body.projectId = flags.project;
        if (flags.goal !== undefined) body.goalId = flags.goal;
        result = await service.updateWorkstream({ id: arg1, body });
      } else {
        usage('不明な business ws サブコマンドです。');
      }
    } else if (group === 'gate') {
      if (!sub || !arg1) usage('business gate <wsId> <gateId> が必要です。');
      const evidence = flags['evidence-kind']
        ? {
          kind: flags['evidence-kind'],
          ref: flags['evidence-ref'] ?? null,
          reviewedBy: flags['reviewed-by'] ?? null,
          reviewedOn: flags['reviewed-on'] ?? null,
          note: flags.note ?? null,
        }
        : null;
      result = await service.updateComplianceGate({
        id: sub,
        gateId: arg1,
        body: { status: reqFlag('status'), evidence, expiresOn: flags['expires-on'] ?? null },
        actor: agentActor,
      });
    } else if (group === 'ledger') {
      if (sub === 'list') {
        result = service.listLedger({ month: flags.month ?? null, workstream: flags.ws ?? null, basis: flags.basis ?? null });
      } else if (sub === 'add') {
        const evidence = flags['evidence-kind'] ? { kind: flags['evidence-kind'], ref: reqFlag('evidence-ref'), note: null } : null;
        result = service.addLedgerEntry({
          body: {
            workstreamId: reqFlag('ws'),
            account: 'business_operating',
            basis: reqFlag('basis'),
            type: reqFlag('type'),
            amount: Number(reqFlag('amount')),
            currency: flags.currency ?? 'JPY',
            amountYen: flags['amount-yen'] !== undefined ? Number(flags['amount-yen']) : undefined,
            tax: flags.tax ?? null,
            occurredOn: reqFlag('occurred-on'),
            settledOn: flags['settled-on'] ?? null,
            evidence,
            memo: flags.memo ?? '',
            replacesEstimateId: flags.replaces ?? null,
            requestId: flags['request-id'] ?? null,
          },
          actor: agentActor,
        });
      } else if (sub === 'confirm') {
        if (!arg1) usage('bleId が必要です。');
        result = service.confirmLedgerEntry({ id: arg1, actor: agentActor });
      } else if (sub === 'void') {
        if (!arg1) usage('bleId が必要です。');
        result = service.voidLedgerEntry({ id: arg1, body: { reason: reqFlag('reason') }, actor: agentActor });
      } else {
        usage('不明な business ledger サブコマンドです。');
      }
    } else if (group === 'action') {
      if (sub === 'request') {
        if (!arg1) usage('wsId が必要です。');
        const cost = flags.amount !== undefined
          ? { amount: Number(flags.amount), currency: reqFlag('currency'), period: reqFlag('period') }
          : null;
        const target = flags['target-kind']
          ? { kind: flags['target-kind'], label: flags['target-label'] ?? '' }
          : null;
        const res = service.requestAction({
          workstreamId: arg1,
          body: {
            actionType: reqFlag('type'),
            title: reqFlag('title'),
            summary: reqFlag('summary'),
            target,
            cost,
            complianceEnabling: Boolean(flags['compliance-enabling']),
            requestId: flags['request-id'] ?? undefined,
          },
          actor: agentActor,
        });
        result = { status: res.status, action: res.action };
      } else if (sub === 'show') {
        if (!arg1) usage('actionId が必要です。');
        result = service.getAction(arg1);
      } else if (sub === 'complete') {
        if (!arg1) usage('actionId が必要です。');
        result = service.completeAction({
          actionId: arg1,
          body: { result: reqFlag('result'), evidence: flags.evidence ?? null },
        });
      } else {
        usage('不明な business action サブコマンドです。');
      }
    } else if (group === 'allocation') {
      if (sub === 'show') {
        if (!arg1) usage('YYYY-MM が必要です。');
        result = service.getRuntimeAllocation(arg1);
      } else if (sub === 'set') {
        if (!arg1) usage('YYYY-MM が必要です。');
        const rawRules = Array.isArray(flags.rule) ? flags.rule : (flags.rule ? [flags.rule] : []);
        const rules = rawRules.map((spec) => {
          const parts = String(spec).split(':');
          // contract:foo:50 or contract:foo:50:bws_...
          const lastIsWs = parts.length >= 3 && /^bws_/.test(parts[parts.length - 1]);
          const workstreamId = lastIsWs ? parts.pop() : null;
          const sharePct = Number(parts.pop());
          const contractId = parts.join(':');
          return { contractId, sharePct, workstreamId, reason: '' };
        });
        result = service.setRuntimeAllocation({
          month: arg1,
          body: { rules, note: flags.note ?? '' },
          actor: agentActor,
        });
      } else {
        usage('不明な business allocation サブコマンドです。');
      }
    } else {
      usage(`不明な business サブコマンドです: ${group}`);
    }

    if (flags.json) {
      write(`${JSON.stringify({ ok: true, data: result })}\n`);
    } else {
      write(`${JSON.stringify(result, null, 2)}\n`);
    }
    return 0;
  } catch (error) {
    const code = error instanceof BridgeError ? error.code : 'business_error';
    const message = error instanceof BridgeError ? error.message : String(error?.message ?? error);
    if (flags.json) {
      write(`${JSON.stringify({ ok: false, error: { code, message } })}\n`);
    } else {
      writeErr(`laa-bridge business: ${message}\n`);
    }
    return exitCodeFor(error);
  }
}
