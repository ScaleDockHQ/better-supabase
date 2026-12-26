import type { ResolvedConfig } from "../../config/index.ts";
import type { ConsentRequest } from "../core/agent.ts";
import type { AnyCommand, CliOptions } from "../core/command.ts";
import type { CommandResult } from "../core/io.ts";
import type {
  ChangeStrategy,
  DatabasePolicy,
  ProtectionLevel,
} from "../database-policy.ts";
import type { PgQueryable } from "../db.ts";
import type { CliEnv } from "../env.ts";

import { DATABASE_POLICY_TRIGGERS } from "../../sql/index.ts";
import { databaseUrl, stdinDatabaseUrl } from "../config.ts";
import { databaseHost, isLocalDatabaseUrl } from "../core/agent.ts";
import { defineCliCommand } from "../core/command.ts";
import { CliError, errorText } from "../core/errors.ts";
import { commandMeta } from "../core/manifest.ts";
import {
  CHANGE_STRATEGIES,
  POLICY_TABLE,
  PROTECTION_LEVELS,
  isChangeStrategy,
  isProtectionLevel,
  getDatabasePolicy,
} from "../database-policy.ts";
import { connect } from "../db.ts";
import { DB_URL_STDIN_ARG, STACK_ARG } from "./source-args.ts";

const SET_ARGS = {
  change: {
    type: "string",
    description:
      "How the database may change: migrate for migrations, reconcile for direct changes such as db reset, or both with a comma",
    valueHint: "strategies",
  },
  "data-loss": {
    type: "string",
    description:
      "Whether a change may destroy data: forbidden, consent or permitted",
    valueHint: "level",
  },
  "access-widening": {
    type: "string",
    description:
      "Whether a change may let more people read or write rows: forbidden, consent or permitted",
    valueHint: "level",
  },
} as const;

type TargetFlags = CliOptions<typeof DB_URL_STDIN_ARG & typeof STACK_ARG>;

type SetFlags = CliOptions<
  typeof SET_ARGS & typeof DB_URL_STDIN_ARG & typeof STACK_ARG
>;

export interface PolicyDeps {
  readonly open: typeof connect;
  readonly requireConsent: (request: ConsentRequest) => void;
}

const DEFAULT_DEPS: PolicyDeps = { open: connect, requireConsent: () => {} };

interface PolicyState {
  readonly policy: DatabasePolicy;
  /** Whether the database has the table `db policy set` writes. */
  readonly installed: boolean;
  /** Whether every event trigger of `options.enforce` is there and on. */
  readonly enforced: boolean;
}

async function policyState(client: PgQueryable): Promise<PolicyState> {
  const policy = await getDatabasePolicy(client);

  const { rows } = await client.query<{ installed: boolean; triggers: number }>(
    `select
  exists (
    select 1 from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'better_supabase' and c.relname = 'database_policies'
  ) as installed,
  (
    select count(*)::integer from pg_catalog.pg_event_trigger
    where evtname = any($1::text[]) and evtenabled in ('O', 'A')
  ) as triggers`,
    [[...DATABASE_POLICY_TRIGGERS]],
  );

  return {
    policy,
    installed: rows[0]?.installed === true,
    enforced: rows[0]?.triggers === DATABASE_POLICY_TRIGGERS.length,
  };
}

function policyLines(state: PolicyState, where: string): string[] {
  const { policy, enforced } = state;

  const source = policy.recorded
    ? `set${policy.updatedBy === undefined ? "" : ` by ${policy.updatedBy}`}${policy.updatedAt === undefined ? "" : ` at ${policy.updatedAt}`}`
    : "nothing recorded, so the defaults hold";

  return [
    `Database policy of ${where} (${source}):`,
    `  change           ${policy.change.join(", ")}`,
    `  data loss        ${policy.dataLoss}`,
    `  access widening  ${policy.accessWidening}`,
    `  event triggers   ${enforced ? "on: forbidden changes from raw SQL are refused too" : "off: only better-supabase obeys the policy"}`,
  ];
}

const NOT_INSTALLED = `The database has no ${POLICY_TABLE} table. Add the block with better-supabase add database-policies, write the migration with better-supabase db diff, and apply it first.`;

const policyData = (state: PolicyState): Record<string, unknown> => ({
  policy: state.policy,
  installed: state.installed,
  enforced: state.enforced,
});

/** `db policy show`: what the database records, or the defaults. */
export async function runPolicyShow(
  config: ResolvedConfig,
  args: TargetFlags,
  env: CliEnv,
  deps: Partial<PolicyDeps> = {},
  dbUrl?: string,
): Promise<CommandResult> {
  const { open } = { ...DEFAULT_DEPS, ...deps };

  const url = await databaseUrl(
    config,
    env,
    dbUrl,
    args.stack ?? env.BETTER_SUPABASE_STACK,
  );

  const { client, close } = await open(url);

  try {
    const state = await policyState(client);

    return {
      code: 0,
      output: [
        ...policyLines(state, databaseHost(url)),
        ...(state.installed
          ? []
          : [
              "",
              "To record one, add the block: better-supabase add database-policies.",
            ]),
      ].join("\n"),
      data: policyData(state),
    };
  } finally {
    await close();
  }
}

function strategiesOf(value: string): readonly ChangeStrategy[] {
  const names = value
    .split(",")
    .map((name) => name.trim())
    .filter((name) => name !== "");

  if (names.length === 0 || !names.every(isChangeStrategy)) {
    throw new CliError(
      "invalid_value",
      `--change takes ${CHANGE_STRATEGIES.join(", ")}, or both with a comma, got "${value}".`,
      { flag: "--change" },
    );
  }

  return CHANGE_STRATEGIES.filter((strategy) => names.includes(strategy));
}

function levelOf(
  value: string,
  flag: "--data-loss" | "--access-widening",
): ProtectionLevel {
  if (!isProtectionLevel(value)) {
    throw new CliError(
      "invalid_value",
      `${flag} takes ${PROTECTION_LEVELS.join(", ")}, got "${value}".`,
      { flag },
    );
  }

  return value;
}

const looser = (from: ProtectionLevel, to: ProtectionLevel): boolean =>
  PROTECTION_LEVELS.indexOf(to) > PROTECTION_LEVELS.indexOf(from);

/** What `next` allows that `now` does not, one phrase each. */
export function loosened(
  now: DatabasePolicy,
  next: Pick<DatabasePolicy, "change" | "dataLoss" | "accessWidening">,
): readonly string[] {
  return [
    ...next.change
      .filter((strategy) => !now.change.includes(strategy))
      .map((strategy) => `allows ${strategy}`),
    ...(looser(now.dataLoss, next.dataLoss)
      ? [`data loss goes from ${now.dataLoss} to ${next.dataLoss}`]
      : []),
    ...(looser(now.accessWidening, next.accessWidening)
      ? [
          `access widening goes from ${now.accessWidening} to ${next.accessWidening}`,
        ]
      : []),
  ];
}

/**
 * `db policy set`: records what the flags name and keeps the rest. Loosening a
 * policy, and any write to a database that is not local, needs consent.
 */
export async function runPolicySet(
  config: ResolvedConfig,
  args: SetFlags,
  env: CliEnv,
  deps: Partial<PolicyDeps> = {},
  dbUrl?: string,
): Promise<CommandResult> {
  const { open, requireConsent } = { ...DEFAULT_DEPS, ...deps };

  const change =
    args.change === undefined ? undefined : strategiesOf(args.change);

  const dataLoss =
    args["data-loss"] === undefined
      ? undefined
      : levelOf(args["data-loss"], "--data-loss");

  const accessWidening =
    args["access-widening"] === undefined
      ? undefined
      : levelOf(args["access-widening"], "--access-widening");

  if (
    change === undefined &&
    dataLoss === undefined &&
    accessWidening === undefined
  ) {
    throw new CliError(
      "usage",
      "Pass what to record: --change, --data-loss or --access-widening.",
    );
  }

  const url = await databaseUrl(
    config,
    env,
    dbUrl,
    args.stack ?? env.BETTER_SUPABASE_STACK,
  );

  const where = databaseHost(url);
  const { client, close } = await open(url);

  try {
    const before = await policyState(client);

    if (!before.installed) {
      throw new CliError("not_found", NOT_INSTALLED, {
        next: [
          {
            command: "better-supabase add database-policies",
            when: "to install the table",
          },
        ],
      });
    }

    const next = {
      change: change ?? before.policy.change,
      dataLoss: dataLoss ?? before.policy.dataLoss,
      accessWidening: accessWidening ?? before.policy.accessWidening,
    };

    const opened = loosened(before.policy, next);

    if (opened.length > 0) {
      requireConsent({
        effect: "database-policy",
        detail: `db policy set loosens what may be done to ${where}: ${opened.join(", ")}`,
      });
    } else if (!isLocalDatabaseUrl(url)) {
      requireConsent({
        effect: "database-write",
        detail: `db policy set records the policy of ${where}`,
      });
    }

    try {
      await client.query(
        `insert into ${POLICY_TABLE} (id, change, data_loss, access_widening, updated_at, updated_by)
values (true, $1::text[], $2, $3, now(), session_user)
on conflict (id) do update set change = excluded.change, data_loss = excluded.data_loss,
  access_widening = excluded.access_widening, updated_at = excluded.updated_at, updated_by = excluded.updated_by`,
        [[...next.change], next.dataLoss, next.accessWidening],
      );
    } catch (cause) {
      return {
        code: 1,
        errorCode: "failed",
        error: `db policy set failed: ${errorText(cause)}`,
      };
    }

    const after = await policyState(client);

    const unenforced =
      !after.enforced &&
      (next.dataLoss === "forbidden" || next.accessWidening === "forbidden");

    return {
      code: 0,
      output: [
        ...policyLines(after, where),
        ...(unenforced
          ? [
              "",
              'Raw SQL and other tools still get past it. Set blocks["database-policies"].options.enforce to true and apply the migration to refuse forbidden changes in the database.',
            ]
          : []),
      ].join("\n"),
      data: { ...policyData(after), previous: before.policy, loosened: opened },
    };
  } finally {
    await close();
  }
}

export const dbPolicyShowCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("db policy show"),
  args: { ...DB_URL_STDIN_ARG, ...STACK_ARG },
  run: async (args, { config, env, io }) =>
    runPolicyShow(
      config,
      args,
      env,
      {},
      await stdinDatabaseUrl(args["db-url-stdin"], io),
    ),
});

export const dbPolicySetCommand: AnyCommand = defineCliCommand({
  meta: commandMeta("db policy set"),
  args: { ...SET_ARGS, ...DB_URL_STDIN_ARG, ...STACK_ARG },
  run: async (args, { config, env, io, requireConsent }) =>
    runPolicySet(
      config,
      args,
      env,
      { requireConsent },
      await stdinDatabaseUrl(args["db-url-stdin"], io),
    ),
});
