import type { BlockTransport } from "../../core/block-transport.ts";
import type { BetterSupabase } from "../../core/define.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { WhereInput } from "../../ir/args.ts";
import type { ListDefinition, ListQueryConfig } from "../../list/list-query.ts";
import type { SqlClient } from "../../postgres/executor.ts";
import type {
  AnyFunctions,
  AnyModels,
  TableKey,
  TableMeta,
} from "../../schema/types.ts";
import type { BlockTemporalOptions } from "../shared.ts";

import { DEFAULT_BLOCK_SCHEMA } from "../../core/block-helpers.ts";
import { SPEC_PINS } from "../../core/spec-pins.ts";
import { sqlIdent } from "../../core/template.ts";
import { temporal } from "../../core/temporal-required.ts";
import { defineListQuery } from "../../list/list-query.ts";
import {
  blockCall,
  instantArg,
  optionalInstant,
  optionalText,
  run,
  seconds,
  stringsOf,
  textOf,
  applyTemporal,
} from "../shared.ts";

export interface PurgeAuditLogOptions extends BlockTemporalOptions {
  /**
   * How long entries are kept when `retention` has no answer. Defaults to `1
   * year`.
   */
  readonly olderThan?: number | string;
  /** The most entries deleted per tenant in one call. Defaults to 10000. */
  readonly batch?: number;
  /**
   * Days a tenant keeps its entries (a plan's retention, say); `undefined` uses
   * `olderThan`. Called with `null` for entries without a tenant. Retention
   * shorter than a day is not supported. `setAuditRetention` reads the days
   * from a column.
   */
  readonly retention?: (
    tenant: string | null,
  ) => number | undefined | Promise<number | undefined>;
  /**
   * The schema the functions live in, over a transport. Defaults to
   * `better_supabase`.
   */
  readonly schema?: string;
}

interface AuditPurgeCalls {
  purge(
    olderThan: string,
    batch: number,
    tenant?: string | null,
  ): Promise<number>;
  tenants(): Promise<readonly (string | null)[]>;
}

function sqlPurgeCalls(sql: SqlClient): AuditPurgeCalls {
  return {
    async purge(olderThan, batch, tenant) {
      const [row] = await sql.queryRaw<{ n: number | string }>(
        tenant === undefined
          ? "select better_supabase.purge_audit_log($1::interval, $2) as n"
          : "select better_supabase.purge_audit_log($1::interval, $2, $3, true) as n",
        tenant === undefined ? [olderThan, batch] : [olderThan, batch, tenant],
      );

      return Number(row?.n ?? 0);
    },
    async tenants() {
      const rows = await sql.queryRaw<{ tenant: string | null }>(
        "select tenant::text from better_supabase.audit_events_tenants($1::interval) as tenant",
        ["1 day"],
      );

      return rows.map((row) => row.tenant);
    },
  };
}

function transportPurgeCalls(
  transport: BlockTransport,
  schema: string,
): AuditPurgeCalls {
  const call = blockCall(transport, schema);

  return {
    purge: (olderThan, batch, tenant) =>
      call(
        "purge_audit_log",
        {
          older_than: olderThan,
          batch,
          tenant,
          for_tenant: tenant === undefined ? undefined : true,
        },
        (value) => Number(value ?? 0),
      ).orThrow(),
    tenants: () =>
      call(
        "audit_events_tenants",
        { older_than: "1 day" },
        (value): readonly (string | null)[] => {
          if (value === null || value === undefined) {
            return [];
          }

          if (!Array.isArray(value)) {
            throw new TypeError(
              "audit_events_tenants returned one value, not rows: pass a SqlClient instead of sqlTransport",
            );
          }

          return value.map((tenant: unknown) =>
            tenant === null || tenant === undefined ? null : String(tenant),
          );
        },
      ).orThrow(),
  };
}

type Retention = NonNullable<PurgeAuditLogOptions["retention"]>;

const RETENTION_MANY = new WeakMap<
  Retention,
  (tenants: readonly string[]) => Promise<ReadonlyMap<string, number>>
>();

/**
 * Deletes audit entries past their retention and returns how many. Without
 * `retention` it is one `purge_audit_log` call (which honours an
 * `audit_retention` SQL hook); with it, each tenant is purged with its own
 * interval. Run it from a schedule until it returns 0.
 */
export function purgeAuditLog(
  source: SqlClient | BlockTransport,
  options: PurgeAuditLogOptions = {},
): AsyncResult<number> {
  applyTemporal(options);
  const olderThan = seconds(options.olderThan ?? "1 year");
  const batch = options.batch ?? 10_000;

  const calls =
    "call" in source
      ? transportPurgeCalls(source, options.schema ?? DEFAULT_BLOCK_SCHEMA)
      : sqlPurgeCalls(source);

  const { retention } = options;

  if (!retention) {
    return run(() => calls.purge(olderThan, batch));
  }

  return run(async () => {
    const tenants = await calls.tenants();
    const many = RETENTION_MANY.get(retention);
    const ids = tenants.flatMap((tenant) => (tenant === null ? [] : [tenant]));
    const known = many && ids.length > 0 ? await many(ids) : undefined;
    let purged = 0;

    for (const tenant of tenants) {
      const days = known
        ? tenant === null
          ? undefined
          : known.get(tenant)
        : await retention(tenant);

      const keep = days === undefined ? olderThan : `${days} days`;
      purged += await calls.purge(keep, batch, tenant);
    }

    return purged;
  });
}

export interface AuditRetentionSource {
  /** `schema.table` holding one row per tenant, e.g. `public.organizations`. */
  readonly table: string;
  /** The integer column with the days to keep; `null` uses `olderThan`. */
  readonly column: string;
  /** The tenant id column. Defaults to `id`. */
  readonly key?: string;
}

/**
 * A `retention` callback for `purgeAuditLog` that reads each tenant's days from
 * a column (a plan's `audit_retention_days`, say). `purgeAuditLog` reads every
 * tenant's days in one query; a direct call reads one tenant.
 */
export function setAuditRetention(
  sql: SqlClient,
  source: AuditRetentionSource,
): Retention {
  const [schema, name] = source.table.includes(".")
    ? source.table.split(".", 2)
    : ["public", source.table];

  const key = sqlIdent(source.key ?? "id");
  const from = `${sqlIdent(source.column)}::integer as days from ${sqlIdent(schema!)}.${sqlIdent(name!)}`;

  const kept = (days: number | null | undefined) =>
    typeof days === "number" && days > 0 ? days : undefined;

  const retention: Retention = async (tenant) => {
    if (tenant === null) {
      return;
    }

    const [row] = await sql.queryRaw<{ days: number | null }>(
      `select ${from} where ${key}::text = $1`,
      [tenant],
    );

    return kept(row?.days);
  };

  RETENTION_MANY.set(retention, async (tenants) => {
    const rows = await sql.queryRaw<{ tenant: string; days: number | null }>(
      `select ${key}::text as tenant, ${from} where ${key}::text = any($1::text[])`,
      [tenants],
    );

    const days = new Map<string, number>();

    for (const row of rows) {
      const value = kept(row.days);

      if (value !== undefined) {
        days.set(row.tenant, value);
      }
    }

    return days;
  });

  return retention;
}

/** One audit entry as `exportAuditLog` reads it. */
export interface AuditEntry {
  readonly id: string;
  readonly occurredAt: Temporal.Instant;
  /**
   * `insert`, `update` and `delete` for row changes; `event` for
   * `audit_event()`.
   */
  readonly op: string;
  readonly table?: string;
  readonly record?: string;
  readonly changed?: readonly string[];
  readonly actor?: string;
  readonly actorRole?: string;
  readonly organizationId?: string;
  readonly eventType?: string;
  readonly category?: string;
  readonly outcome?: string;
  readonly source?: string;
  readonly targetType?: string;
  readonly metadata?: Readonly<Record<string, unknown>>;
}

const COLUMNS = [
  "id",
  "occurred_at",
  "op",
  "table_name",
  "record_id",
  "changed",
  "actor_id",
  "actor_role",
  "tenant_id",
  "event_type",
  "category",
  "outcome",
  "source",
  "target_type",
  "metadata",
] as const;

function entryOf(row: Readonly<Record<string, unknown>>): AuditEntry {
  const text = (key: string) => optionalText(row[key]);

  const pick = (key: keyof AuditEntry, value: unknown) =>
    value === undefined ? {} : { [key]: value };

  const metadata = row["metadata"];

  return {
    id: textOf(row["id"]),
    occurredAt:
      optionalInstant(row["occurred_at"]) ??
      temporal().Instant.fromEpochMilliseconds(0),
    op: textOf(row["op"]),
    ...pick("table", text("table_name")),
    ...pick("record", text("record_id")),
    ...pick(
      "changed",
      row["changed"] === null || row["changed"] === undefined
        ? undefined
        : stringsOf(row["changed"]),
    ),
    ...pick("actor", text("actor_id")),
    ...pick("actorRole", text("actor_role")),
    ...pick("organizationId", text("tenant_id")),
    ...pick("eventType", text("event_type")),
    ...pick("category", text("category")),
    ...pick("outcome", text("outcome")),
    ...pick("source", text("source")),
    ...pick("targetType", text("target_type")),
    ...pick(
      "metadata",
      typeof metadata === "object" &&
        metadata !== null &&
        !Array.isArray(metadata)
        ? metadata
        : undefined,
    ),
  };
}

export interface OcsfProduct {
  readonly name: string;
  readonly vendor_name?: string;
  readonly version?: string;
}

const ENTITY_ACTIVITY: Readonly<Record<string, [number, string]>> = {
  insert: [1, "Create"],
  update: [3, "Update"],
  delete: [4, "Delete"],
};

const API_ACTIVITY: readonly [RegExp, number, string][] = [
  [/(^|[._])(create|created|add|added|insert|inserted)$/, 1, "Create"],
  [/(^|[._])(read|viewed|view|get|list|exported|export)$/, 2, "Read"],
  [/(^|[._])(update|updated|change|changed|rename|renamed)$/, 3, "Update"],
  [/(^|[._])(delete|deleted|remove|removed|revoke|revoked)$/, 4, "Delete"],
];

/** The OCSF class and activity an audit event type maps to. */
export interface OcsfClass {
  readonly class_uid: 3002 | 3006 | 3007 | 3008 | 6003;
  readonly class_name: string;
  readonly category_uid: 3 | 6;
  readonly category_name: string;
  readonly activity_id: number;
  /** The activity's name, or the event type itself for 99 (Other). */
  readonly activity_name: string;
}

type Rule = readonly [RegExp, number, string];

const IAM = "Identity & Access Management";

/** Signing in and out, switching to another account and impersonating. */
const AUTHENTICATION: readonly Rule[] = [
  [/^(impersonation|support_session)\./, 7, "Account Switch"],
  [/[._](signed_in|sign_in|logged_in|login|logon)$/, 1, "Logon"],
  [/^session\.(created|started|refreshed)$/, 1, "Logon"],
  [/[._](signed_out|sign_out|logged_out|logout|logoff)$/, 2, "Logoff"],
  [/^session\.(ended|revoked|deleted|expired)$/, 2, "Logoff"],
];

/** Accounts, memberships, MFA factors and API keys: User Management. */
const USER_MANAGEMENT: readonly Rule[] = [
  [
    /(^|[._])mfa[a-z_]*\.(enrolled|enabled|added|created|verified)$/,
    12,
    "Enable MFA Factors",
  ],
  [
    /(^|[._])mfa[a-z_]*\.(unenrolled|disabled|removed|deleted|revoked)$/,
    13,
    "Disable MFA Factors",
  ],
  [/(^|[._])password_changed$/, 8, "Password Change"],
  [/(^|[._])password_reset$/, 9, "Password Reset"],
  [
    /^(api_key|service_account_key|personal_access_token)\.(created|rotated|issued)$/,
    18,
    "Add Programmatic Credentials",
  ],
  [
    /^(api_key|service_account_key|personal_access_token)\.(revoked|deleted|expired)$/,
    19,
    "Remove Programmatic Credentials",
  ],
  [/^organization\.member_added$/, 1, "Create"],
  [/^organization\.member_(removed|left)$/, 3, "Delete"],
  [/^organization\.member_suspended$/, 5, "Disable"],
  [/^organization\.member_resumed$/, 4, "Enable"],
  [
    /^organization\.(role_added|role_changed|ownership_transferred)$/,
    16,
    "Assign Roles",
  ],
  [/^organization\.role_removed$/, 17, "Remove Roles"],
  [/^invitation\.accepted$/, 1, "Create"],
  [
    /^(user|account|service_principal|service_account)\.(created|registered)$/,
    1,
    "Create",
  ],
  [/^(user|account|service_principal|service_account)\.updated$/, 2, "Update"],
  [/^(user|account|service_principal|service_account)\.deleted$/, 3, "Delete"],
  [
    /^(user|account|service_principal|service_account)\.(enabled|resumed)$/,
    4,
    "Enable",
  ],
  [
    /^(user|account|service_principal|service_account)\.(disabled|suspended)$/,
    5,
    "Disable",
  ],
  [/^(user|account)\.locked$/, 6, "Lock"],
  [/^(user|account)\.unlocked$/, 7, "Unlock"],
  [/^(service_principal|service_account)\.role_changed$/, 16, "Assign Roles"],
];

/**
 * Event types User Management takes as Other (99) when no rule names the
 * activity.
 */
const USER_MANAGEMENT_OTHER =
  /^(organization\.member_|organization\.role_|invitation\.|user\.|account\.|service_principal\.|service_account\.|api_key\.|mfa)/;

/** Role definitions and their permissions: Role Management. */
const ROLE_MANAGEMENT: readonly Rule[] = [
  [/^([a-z_]+_)?role\.(created|added)$/, 1, "Create"],
  [/^([a-z_]+_)?role\.(updated|renamed)$/, 2, "Update"],
  [/^([a-z_]+_)?role\.(deleted|removed)$/, 3, "Delete"],
  [
    /^([a-z_]+_)?role\.(permission_added|permissions_added|privilege_added|privileges_assigned)$/,
    4,
    "Assign Privileges",
  ],
  [
    /^([a-z_]+_)?role\.(permission_removed|permissions_removed|privilege_removed|privileges_removed)$/,
    5,
    "Remove Privileges",
  ],
  [/^role_permission\.(created|added)$/, 4, "Assign Privileges"],
  [/^role_permission\.(deleted|removed)$/, 5, "Remove Privileges"],
];

/** Team members: Group Management. */
const GROUP_MANAGEMENT: readonly Rule[] = [
  [/^team_member\.(added|created)$/, 3, "Add User"],
  [/^team_member\.(removed|deleted)$/, 4, "Remove User"],
];

const iam = (
  uid: 3002 | 3006 | 3007 | 3008,
  name: string,
  [, activity, activityName]: Rule,
): OcsfClass => ({
  class_uid: uid,
  class_name: name,
  category_uid: 3,
  category_name: IAM,
  activity_id: activity,
  activity_name: activityName,
});

/**
 * The OCSF 1.9 class of an audit event type: sign-in, sign-out and
 * impersonation are Authentication (3002; impersonation and support sessions
 * are Account Switch, 7); memberships, invitations accepted, MFA factors,
 * passwords and API keys are User Management (3007); role definitions and their
 * permissions are Role Management (3008); team members are Group Management
 * (3006). Anything else is API Activity (6003), with the activity read from the
 * type's last segment (`deal.created` is Create, 1).
 */
export function ocsfClassOf(eventType: string): OcsfClass {
  const pick = (rules: readonly Rule[]): Rule | undefined =>
    rules.find(([pattern]) => pattern.test(eventType));

  const authentication = pick(AUTHENTICATION);

  if (authentication) {
    return iam(3002, "Authentication", authentication);
  }

  const user = pick(USER_MANAGEMENT);

  if (user) {
    return iam(3007, "User Management", user);
  }

  const role = pick(ROLE_MANAGEMENT);

  if (role) {
    return iam(3008, "Role Management", role);
  }

  const group = pick(GROUP_MANAGEMENT);

  if (group) {
    return iam(3006, "Group Management", group);
  }

  if (USER_MANAGEMENT_OTHER.test(eventType)) {
    return iam(3007, "User Management", [USER_MANAGEMENT_OTHER, 99, eventType]);
  }

  const match = API_ACTIVITY.find(([pattern]) => pattern.test(eventType));

  return {
    class_uid: 6003,
    class_name: "API Activity",
    category_uid: 6,
    category_name: "Application Activity",
    activity_id: match ? match[1] : 99,
    activity_name: match ? match[2] : eventType,
  };
}

function status(outcome: string | undefined): {
  status_id: number;
  status: string;
} {
  switch (outcome) {
    case undefined:
    case "success":
    case "succeeded": {
      return { status_id: 1, status: "Success" };
    }

    case "failure":
    case "failed":
    case "denied": {
      return { status_id: 2, status: "Failure" };
    }

    default: {
      return { status_id: 99, status: outcome };
    }
  }
}

/**
 * One entry as an OCSF event (`SPEC_PINS.ocsf`). Row changes are Entity
 * Management (3004). Semantic events take the class `ocsfClassOf` gives their
 * event type: Authentication (3002), User Management (3007), Role Management
 * (3008), Group Management (3006), or API Activity (6003) for the rest.
 */
export function toOcsf(
  entry: AuditEntry,
  product: OcsfProduct,
): Record<string, unknown> {
  const metadata = {
    version: SPEC_PINS.ocsf,
    product,
    uid: entry.id,
    log_name: "audit_events",
    ...(entry.organizationId ? { tenant_uid: entry.organizationId } : {}),
  };

  const actor = {
    user: {
      uid: entry.actor ?? "system",
      ...(entry.actorRole ? { type: entry.actorRole } : {}),
    },
  };

  const base = {
    severity_id: 1,
    severity: "Informational",
    time: entry.occurredAt.epochMilliseconds,
    ...status(entry.outcome),
    metadata,
    actor,
  };

  const known = ENTITY_ACTIVITY[entry.op];

  if (entry.op !== "event" && known) {
    const [activity, name] = known;

    return {
      class_uid: 3004,
      class_name: "Entity Management",
      category_uid: 3,
      category_name: "Identity & Access Management",
      activity_id: activity,
      activity_name: name,
      type_uid: 3004 * 100 + activity,
      ...base,
      entity: { uid: entry.record ?? "", type: entry.table ?? "row" },
      ...(entry.changed ? { unmapped: { changed: entry.changed } } : {}),
    };
  }

  const operation = entry.eventType ?? entry.op;
  const kind = ocsfClassOf(operation);

  const resources =
    entry.record || entry.targetType
      ? {
          resources: [
            {
              uid: entry.record ?? "",
              type: entry.targetType ?? entry.table ?? "resource",
            },
          ],
        }
      : {};

  const unmapped =
    entry.metadata || entry.category || kind.class_uid !== 6003
      ? {
          unmapped: {
            ...(kind.class_uid === 6003 ? {} : { event_type: operation }),
            ...(entry.category ? { category: entry.category } : {}),
            ...(entry.metadata ? { metadata: entry.metadata } : {}),
          },
        }
      : {};

  const head = {
    ...kind,
    type_uid: kind.class_uid * 100 + kind.activity_id,
    ...base,
  };

  const source = { src_endpoint: { name: entry.source ?? "database" } };

  switch (kind.class_uid) {
    case 3002: {
      // The user who signed in, or who was switched to.
      return {
        ...head,
        user: { uid: entry.record ?? entry.actor ?? "unknown" },
        service: { name: entry.source ?? "database" },
        ...source,
        ...unmapped,
      };
    }

    case 3006: {
      return {
        ...head,
        group: { uid: entry.organizationId ?? "", type: "team" },
        user: { uid: entry.record ?? "unknown" },
        ...resources,
        ...unmapped,
      };
    }

    case 3007: {
      return {
        ...head,
        user: {
          uid: entry.record ?? entry.actor ?? "unknown",
          ...(entry.targetType ? { type: entry.targetType } : {}),
        },
        ...resources,
        ...unmapped,
      };
    }

    case 3008: {
      return {
        ...head,
        iam_role: {
          uid: entry.record ?? "",
          ...(entry.targetType ? { type: entry.targetType } : {}),
        },
        ...resources,
        ...unmapped,
      };
    }

    case 6003: {
      return {
        ...head,
        api: { operation },
        ...source,
        ...resources,
        ...unmapped,
      };
    }

    default: {
      const never: never = kind.class_uid;

      throw new TypeError(`Unknown OCSF class ${String(never)}`);
    }
  }
}

export interface ExportAuditLogOptions extends BlockTemporalOptions {
  /** Only this tenant's entries. */
  readonly organizationId: string;
  readonly from?: Temporal.Instant;
  /** Exclusive. */
  readonly to?: Temporal.Instant;
  /** `ndjson` writes entries as they are; `ocsf` maps each with `toOcsf`. */
  readonly format?: "ndjson" | "ocsf";
  /** Required for `ocsf`: `metadata.product`. */
  readonly product?: OcsfProduct;
  /** Rows per query. Defaults to 1000. */
  readonly batch?: number;
  /** Defaults to `better_supabase.audit_events`. */
  readonly table?: string;
}

/**
 * Streams one tenant's audit entries as newline-delimited JSON, in id order,
 * one keyset query per batch. Run it with a member's claims (the `readPolicy`
 * filters) or as the service role. It reads the managed module's column names;
 * for an adopted log, the version 3 columns or CSV, use
 * `createAudit().export()`, which reads `list_audit_events`.
 */
export function exportAuditLog(
  sql: SqlClient,
  options: ExportAuditLogOptions,
): ReadableStream<Uint8Array> {
  applyTemporal(options);
  const format = options.format ?? "ndjson";

  if (format === "ocsf" && !options.product) {
    throw new TypeError("exportAuditLog: the ocsf format needs product");
  }

  const batch = options.batch ?? 1000;

  const [schema, name] = (
    options.table ?? "better_supabase.audit_events"
  ).split(".", 2);

  const text = `select ${COLUMNS.map((column) => sqlIdent(column)).join(", ")}
from ${sqlIdent(schema!)}.${sqlIdent(name!)}
where tenant_id::text = $1
  and ($2::timestamptz is null or occurred_at >= $2)
  and ($3::timestamptz is null or occurred_at < $3)
  and id > $4
order by id
limit $5`;

  const encoder = new TextEncoder();
  let after = "0";
  let done = false;

  return new ReadableStream<Uint8Array>({
    async pull(controller) {
      if (done) {
        return;
      }

      const rows = await sql.queryRaw(text, [
        options.organizationId,
        instantArg(options.from) ?? null,
        instantArg(options.to) ?? null,
        after,
        batch,
      ]);

      const lines = rows.map((row) => {
        const entry = entryOf(row);

        return JSON.stringify(
          format === "ocsf" ? toOcsf(entry, options.product!) : entry,
        );
      });

      if (lines.length > 0) {
        controller.enqueue(encoder.encode(`${lines.join("\n")}\n`));
        after = textOf(rows.at(-1)!["id"]);
      }

      if (rows.length < batch) {
        done = true;
        controller.close();
      }
    },
  });
}

export type AuditSort = "newest" | "oldest";

export type AuditFacet =
  | "table"
  | "record"
  | "op"
  | "actor"
  | "event"
  | "category"
  | "outcome"
  | "target";

const FACETS: readonly [AuditFacet, string, string][] = [
  ["table", "table_name", "tableName"],
  ["record", "record_id", "recordId"],
  ["op", "op", "op"],
  ["actor", "actor_id", "actorId"],
  ["event", "event_type", "eventType"],
  ["category", "category", "category"],
  ["outcome", "outcome", "outcome"],
  ["target", "target_type", "targetType"],
];

export type AuditListDefinition<
  M extends AnyModels,
  T extends TableKey<M>,
  E,
> = ListDefinition<M, T, E, AuditSort, AuditFacet> & {
  /** A `where` for `run(db, query, { where })`: entries in `[from, to)`. */
  between(from?: Temporal.Instant, to?: Temporal.Instant): WhereInput<M, T>;
};

/**
 * A cursor-paged list over the audit table through the Data API or `ctx.sql`
 * (generate types for the module's schema to get it in your models; facets
 * follow the managed column names). `createAudit().list()` reads
 * `list_audit_events` instead, with an adopted log's columns mapped. Filtered
 * by actor, table, record, event type, category, outcome and target, newest
 * first. The `readPolicy` and the `restricted` table decide what a member
 * sees.
 */
export function auditListQuery<
  M extends AnyModels,
  D,
  Fn extends AnyFunctions,
  E,
  T extends TableKey<M>,
>(
  betterSupabase: BetterSupabase<M, D, Fn, E>,
  table: T,
  options: { readonly pageSize?: number; readonly maxPageSize?: number } = {},
): AuditListDefinition<M, T, E> {
  const meta: TableMeta | undefined = betterSupabase.meta.tables[table];

  if (!meta) {
    throw new TypeError(`auditListQuery: unknown table "${table}"`);
  }

  const camel = meta.columns["occurredAt"] !== undefined;
  const col = (snake: string, camelName: string) => (camel ? camelName : snake);

  const facets: Record<string, string> = Object.fromEntries(
    FACETS.map(([key, snake, camelName]): [AuditFacet, string] => [
      key,
      col(snake, camelName),
    ]).filter(([, column]) => meta.columns[column] !== undefined),
  );

  const occurredAt = col("occurred_at", "occurredAt");

  // SAFETY: defineListQuery checks every column against the table's meta
  // and throws for one the table lacks; facets keeps only columns it has.
  // oxlint-disable-next-line anti-slop/no-chained-type-assertions -- the column names are known only at runtime (camel or snake casing), so the config can't be typed against M.
  const config = {
    facets,
    sorts: {
      newest: [{ [occurredAt]: "desc" }, { id: "desc" }],
      oldest: [{ [occurredAt]: "asc" }, { id: "asc" }],
    },
    defaultSort: "newest",
    pagination: "cursor",
    ...(options.pageSize === undefined ? {} : { pageSize: options.pageSize }),
    ...(options.maxPageSize === undefined
      ? {}
      : { maxPageSize: options.maxPageSize }),
  } as unknown as ListQueryConfig<M, T, AuditSort, AuditFacet, false, "cursor">;

  const list = defineListQuery(betterSupabase, table, config);

  return Object.assign(list, {
    between(from?: Temporal.Instant, to?: Temporal.Instant): WhereInput<M, T> {
      const range = {
        ...(from ? { gte: from.toString() } : {}),
        ...(to ? { lt: to.toString() } : {}),
      };

      // SAFETY: occurredAt is a timestamptz column of the audit table; the
      // repository validates the filter against its meta.
      return (
        Object.keys(range).length === 0 ? {} : { [occurredAt]: range }
      ) as WhereInput<M, T>;
    },
  });
}
