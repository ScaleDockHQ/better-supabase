import type { PgQueryable } from "./db.ts";
import type { SqlEffects } from "./sql-effects.ts";

import { CliError, errorText } from "./core/errors.ts";
import { connect } from "./db.ts";

/** Who may change a database: recorded migrations, or direct changes too. */
export type ChangeStrategy = "migrate" | "reconcile";

/** How far a change may go: never, after consent, or freely. */
export type ProtectionLevel = "forbidden" | "consent" | "permitted";

export const CHANGE_STRATEGIES: readonly ChangeStrategy[] = [
  "migrate",
  "reconcile",
];

/** The levels from the strictest to the loosest. */
export const PROTECTION_LEVELS: readonly ProtectionLevel[] = [
  "forbidden",
  "consent",
  "permitted",
];

/** What a database records about how it may change. */
export interface DatabasePolicy {
  /** `false` when the database records nothing and the defaults hold. */
  readonly recorded: boolean;
  readonly change: readonly ChangeStrategy[];
  readonly dataLoss: ProtectionLevel;
  readonly accessWidening: ProtectionLevel;
  readonly updatedAt?: string;
  readonly updatedBy?: string;
}

/** A protection a change can break. */
export type Protection = "dataLoss" | "accessWidening";

const PROTECTIONS: readonly Protection[] = ["dataLoss", "accessWidening"];

/** The policy of a database that records none: as before policies existed. */
export const UNRECORDED_POLICY: DatabasePolicy = {
  recorded: false,
  change: CHANGE_STRATEGIES,
  dataLoss: "consent",
  accessWidening: "consent",
};

export const POLICY_TABLE = "better_supabase.database_policies";

export const isChangeStrategy = (value: unknown): value is ChangeStrategy =>
  CHANGE_STRATEGIES.some((strategy) => strategy === value);

export const isProtectionLevel = (value: unknown): value is ProtectionLevel =>
  PROTECTION_LEVELS.some((level) => level === value);

const NAMES: Readonly<Record<Protection, string>> = {
  dataLoss: "data loss",
  accessWidening: "access widening",
};

const FLAGS: Readonly<Record<Protection, string>> = {
  dataLoss: "--data-loss",
  accessWidening: "--access-widening",
};

function unreadable(reason: string, cause?: unknown): CliError {
  return new CliError(
    "policy_unreadable",
    `The database policy could not be read, so nothing was changed: ${reason}. Connect as the role that owns ${POLICY_TABLE} (postgres on Supabase).`,
    {
      ...(cause === undefined ? {} : { cause }),
      next: [
        {
          command: "better-supabase db policy show",
          when: "to check whether this connection can read the policy",
        },
      ],
    },
  );
}

interface PolicyRow {
  readonly change: unknown;
  readonly data_loss: unknown;
  readonly access_widening: unknown;
  readonly updated_at: string | null;
  readonly updated_by: string | null;
}

/** Whether the database has the policy table, and whether RLS hides its row. */
async function policyTable(
  client: PgQueryable,
): Promise<"missing" | "hidden" | "readable"> {
  const { rows } = await client.query<{ hidden: boolean }>(
    `select pg_catalog.row_security_active(c.oid) as hidden
from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
where n.nspname = 'better_supabase' and c.relname = 'database_policies'`,
  );

  const [row] = rows;

  return row === undefined ? "missing" : row.hidden ? "hidden" : "readable";
}

/**
 * The policy a database records. A database without the table, or with an empty
 * one, gets `UNRECORDED_POLICY`. Anything else that keeps the policy from being
 * read throws `policy_unreadable`: a policy nobody can read may forbid the
 * change.
 */
export async function getDatabasePolicy(
  client: PgQueryable,
): Promise<DatabasePolicy> {
  let rows: readonly PolicyRow[];

  try {
    const table = await policyTable(client);

    if (table === "missing") {
      return UNRECORDED_POLICY;
    }

    if (table === "hidden") {
      throw new Error("row level security hides it from this role");
    }

    ({ rows } = await client.query<PolicyRow>(
      `select change, data_loss, access_widening, updated_at::text as updated_at, updated_by from ${POLICY_TABLE}`,
    ));
  } catch (cause) {
    throw unreadable(errorText(cause), cause);
  }

  const [row] = rows;

  if (row === undefined) {
    return UNRECORDED_POLICY;
  }

  const change = Array.isArray(row.change) ? row.change : [];

  if (
    change.length === 0 ||
    !change.every(isChangeStrategy) ||
    !isProtectionLevel(row.data_loss) ||
    !isProtectionLevel(row.access_widening)
  ) {
    throw unreadable(
      `${POLICY_TABLE} holds a value this version does not know`,
    );
  }

  return {
    recorded: true,
    change: CHANGE_STRATEGIES.filter((strategy) => change.includes(strategy)),
    dataLoss: row.data_loss,
    accessWidening: row.access_widening,
    ...(row.updated_at === null ? {} : { updatedAt: row.updated_at }),
    ...(row.updated_by === null ? {} : { updatedBy: row.updated_by }),
  };
}

/** Opens `url` only to read its policy; a failure is `policy_unreadable`. */
export async function getPolicyOf(
  url: string,
  open: typeof connect = connect,
): Promise<DatabasePolicy> {
  const { client, close } = await open(url).catch((cause: unknown) => {
    throw unreadable(errorText(cause), cause);
  });

  try {
    return await getDatabasePolicy(client);
  } finally {
    // The policy is read by now, so a failing close changes nothing.
    await close().catch(() => {});
  }
}

const strictest = (a: ProtectionLevel, b: ProtectionLevel): ProtectionLevel =>
  PROTECTION_LEVELS.indexOf(a) <= PROTECTION_LEVELS.indexOf(b) ? a : b;

/** What both policies allow, for a change that has to pass two databases. */
export function strictestPolicy(
  a: DatabasePolicy,
  b: DatabasePolicy,
): DatabasePolicy {
  return {
    recorded: a.recorded || b.recorded,
    change: a.change.filter((strategy) => b.change.includes(strategy)),
    dataLoss: strictest(a.dataLoss, b.dataLoss),
    accessWidening: strictest(a.accessWidening, b.accessWidening),
  };
}

/** Whether a level lets a change through, given the caller's consent flag. */
export const levelAllows = (
  level: ProtectionLevel,
  consented: boolean,
): boolean => level === "permitted" || (level === "consent" && consented);

const NEXT = [
  {
    command: "better-supabase db policy show",
    when: "to see what the database allows and who set it",
  },
] as const;

const WAYS: Readonly<Record<Protection, readonly string[]>> = {
  dataLoss: [
    "record a rename with `-- bsb: rename old -> new` in a migration when the data only moves",
    "leave the operation out, for example keep the old column and stop using it",
  ],
  accessWidening: [
    "leave the operation out, or write it so that nobody gains access",
    "keep the policies and grants of a new table in the change that creates it",
  ],
};

/** The operations of a change, by the protection they break. */
export type ProtectedOperations = Readonly<
  Record<Protection, readonly string[]>
>;

/**
 * Refuses the operations whose protection is `forbidden`, all of them in one
 * error. No flag gets past it.
 */
export function refuseForbidden(
  policy: DatabasePolicy,
  command: string,
  operations: ProtectedOperations,
): void {
  const refused = PROTECTIONS.filter(
    (protection) =>
      operations[protection].length > 0 && policy[protection] === "forbidden",
  );

  if (refused.length === 0) {
    return;
  }

  const flags = refused.map((protection) => `${FLAGS[protection]} consent`);

  throw new CliError(
    "policy_forbids",
    [
      `${command} was refused: the database policy forbids ${refused.map((protection) => NAMES[protection]).join(" and ")}, and no flag overrides it.`,
      ...refused.flatMap((protection) =>
        operations[protection].map(
          (operation) => `  [${NAMES[protection]}] ${operation}`,
        ),
      ),
      "Ways out:",
      ...refused.flatMap((protection) =>
        WAYS[protection].map((way) => `  - ${way}`),
      ),
      `  - ask a person to change the policy with better-supabase db policy set ${flags.join(" ")}`,
    ].join("\n"),
    {
      issues: refused.flatMap((protection) => operations[protection]),
      next: NEXT,
    },
  );
}

const STRATEGY_REFUSALS: Readonly<
  Record<ChangeStrategy, readonly [what: string, way: string]>
> = {
  migrate: [
    "a migration",
    "make the change directly, with better-supabase db query or the dashboard",
  ],
  reconcile: [
    "a direct change",
    "write the change as a migration with better-supabase db diff and apply it with supabase migration up or supabase db push",
  ],
};

/** Refuses `command` when the policy leaves out the strategy it changes with. */
export function requireStrategy(
  policy: DatabasePolicy,
  strategy: ChangeStrategy,
  command: string,
  operations: readonly string[] = [],
): void {
  if (policy.change.includes(strategy)) {
    return;
  }

  const [what, way] = STRATEGY_REFUSALS[strategy];

  throw new CliError(
    "policy_forbids",
    [
      `${command} was refused: it is ${what} (${strategy}), and the database policy allows only ${policy.change.join(", ") || "no strategy both databases share"}. No flag overrides it.`,
      ...operations.map((operation) => `  ${operation}`),
      "Ways out:",
      `  - ${way}`,
      `  - ask a person to change the policy with better-supabase db policy set --change ${CHANGE_STRATEGIES.join(",")}`,
    ].join("\n"),
    {
      issues:
        operations.length === 0 ? [`${command} (${strategy})`] : operations,
      next: NEXT,
    },
  );
}

/**
 * Holds SQL a command is about to run against a recorded policy: a schema
 * change needs `reconcile`, and a forbidden effect is refused. SQL that runs
 * code the parser can't read is refused while a protection is `forbidden`, and
 * SQL that changes the policy always is.
 *
 * @returns What needs consent, one sentence each. The caller asks once for all
 *   of it, because an agent confirms one digest per run.
 */
export function holdToPolicy(
  policy: DatabasePolicy,
  command: string,
  effects: readonly (SqlEffects & { readonly source: string })[],
): readonly string[] {
  if (!policy.recorded) {
    return [];
  }

  const all = (key: keyof SqlEffects): readonly string[] =>
    effects.flatMap((each) =>
      each[key].map((line) => `${each.source}: ${line}`),
    );

  const own = all("policy");

  if (own.length > 0) {
    throw new CliError(
      "policy_forbids",
      [
        `${command} was refused: it changes the database policy or switches its triggers off.`,
        ...own.map((line) => `  ${line}`),
        "Ways out:",
        "  - ask a person to change the policy with better-supabase db policy set",
      ].join("\n"),
      { issues: own, next: NEXT },
    );
  }

  const schema = [...all("schema"), ...all("opaque")];

  if (schema.length > 0) {
    requireStrategy(policy, "reconcile", command, schema);
  }

  const opaque = all("opaque").map(
    (line) => `${line} (runs code that can't be checked)`,
  );

  refuseForbidden(policy, command, {
    dataLoss: [...all("dataLoss"), ...opaque],
    accessWidening: [...all("accessWidening"), ...opaque],
  });

  return PROTECTIONS.flatMap((protection) => {
    const asked = all(protection);

    return asked.length > 0 && policy[protection] === "consent"
      ? [`${command} causes ${NAMES[protection]} (${asked.join("; ")})`]
      : [];
  });
}
