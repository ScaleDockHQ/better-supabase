import type { BlockSqlContext } from "../context.ts";
import type { RecordOwner } from "./record-owner.ts";

import { fkIndexSql, managedTableSql } from "../builders.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { leaveConfidential, leaveConfidentialKey } from "./leave-owner.ts";
import { appUniqueIndex, lockModuleTable } from "./over-app.ts";

export interface LeaveTablesOptions {
  readonly ctx: BlockSqlContext;
  readonly owner: RecordOwner;
  readonly approvals: BlockSqlContext | undefined;
  readonly types: string;
  readonly requests: string;
  readonly ty: (column: string) => string;
  readonly q: (column: string) => string;
  readonly ar: string;
  readonly a: (column: string) => string;
  readonly auto: boolean;
  readonly request: string;
  readonly read: string;
  readonly decisionColumns: readonly (readonly [
    string,
    (name: string) => string,
  ])[];
  readonly column: (
    table: string,
    logical: string,
    definition: (name: string) => string,
  ) => string;
}

/**
 * Emits the managed leave types and leave requests tables, FK indexes, RLS
 * locks and read policies.
 */
export function leaveTablesSql(options: LeaveTablesOptions): string {
  const {
    ctx,
    owner,
    approvals,
    types,
    requests,
    ty,
    q,
    ar,
    a,
    auto,
    request,
    read,
    decisionColumns,
    column,
  } = options;

  if (!ctx.manages) {
    return "";
  }

  const idType = ctx.idType;

  const typesBody = `  ${ty("id")} uuid primary key default gen_random_uuid(),
  ${ty("tenant")} ${idType} not null,
${column("types", "key", (name) => `${name} text not null check (${name} ~ '^[a-z][a-z0-9_-]{0,62}$')`).slice(1)}
  ${ty("name")} text not null check (length(${ty("name")}) between 1 and 100),
  ${ty("unit")} text not null default 'days' check (${ty("unit")} in ('days', 'hours')),
  ${ty("paid")} boolean not null default true,
  -- Untracked types (unpaid leave, say) book no ledger entries and skip the balance check.
  ${ty("tracked")} boolean not null default true,${ctx.has("types", "allowance") ? `\n  -- What accrue_leave grants each member per period when it names no amount.` : ""}${column("types", "allowance", (name) => `${name} numeric(8, 2) check (${name} is null or ${name} >= 0)`)}${ctx.has("types", "carryoverMax") ? `\n  -- How much close_leave_year carries into the next period; null carries everything.` : ""}${column("types", "carryoverMax", (name) => `${name} numeric(8, 2) check (${name} is null or ${name} >= 0)`)}${column("types", "color", (name) => `${name} text check (${name} is null or ${name} ~ '^#[0-9a-fA-F]{6}$')`)}${auto ? `\n  ${ty("autoApprove")} boolean not null default false,` : ""}
  ${ty("archivedAt")} timestamptz,
  ${ty("createdAt")} timestamptz not null default now(),
  ${ty("updatedAt")} timestamptz not null default now(),
${
  ctx.has("types", "key")
    ? `  unique (${ty("tenant")}, ${ty("key")}),
`
    : ""
}  unique (${ty("tenant")}, ${ty("id")})`;

  const typesTable = managedTableSql({
    table: types,
    body: typesBody,
    postTableSuffix: `${auto && ctx.owns("types") ? `\nalter table ${types} add column if not exists ${ty("autoApprove")} boolean not null default false;` : ""}${ctx.has("types", "key") ? appUniqueIndex(ctx, "types", ["tenant", "key"]) : ""}${appUniqueIndex(ctx, "types", ["tenant", "id"])}`,
    lock: lockModuleTable(ctx, "types", { read: true }),
    policies: [
      renderPolicy(
        makePolicy({
          table: types,
          name: ctx.naming.rename("leave_types_read"),
          command: "select",
          roles: ["authenticated"],
          using: `${ctx.scope.check(ty("tenant"), request)} or ${ctx.scope.check(ty("tenant"), read)}`,
        }),
        { target: types },
      ),
    ],
  });

  const requestsBody = `  ${q("id")} uuid primary key default gen_random_uuid(),
  ${q("tenant")} ${idType} not null,
  ${owner.employee ? `${ctx.has("requests", "user") ? `${q("user")} uuid,\n  ` : ""}${q("employee")} uuid not null` : `${q("user")} uuid not null`},
  ${q("type")} uuid not null,
  ${q("startsOn")} date not null,
  ${q("endsOn")} date not null,
${column("requests", "partial", (name) => `${name} text not null default 'full' check (${name} in ('full', 'morning', 'afternoon', 'hours'))`).slice(1)}
  -- Working days, or hours for an hours type, that the request books.
  ${q("amount")} numeric(8, 2) not null check (${q("amount")} > 0),${column("requests", "note", (name) => `${name} text check (${name} is null or length(${name}) <= 2000)`)}
${approvals === undefined ? "" : `  ${q("approval")} uuid references ${ar} (${a("id")}) on delete set null,\n`}  ${q("approvedAt")} timestamptz,${decisionColumns.map(([logical, definition]) => column("requests", logical, definition)).join("")}
  ${q("cancelledAt")} timestamptz,${column("requests", "cancelledBy", (name) => `${name} uuid`)}
  ${q("createdAt")} timestamptz not null default now(),
  ${q("updatedAt")} timestamptz not null default now(),
  check (${q("endsOn")} >= ${q("startsOn")}),
  foreign key (${q("tenant")}, ${q("type")}) references ${types} (${ty("tenant")}, ${ty("id")}) on delete restrict`;

  const reqTableName = ctx.tableName("requests").name;

  const requestAlters =
    approvals !== undefined && ctx.owns("requests")
      ? decisionColumns.flatMap(([logical, definition]) =>
          ctx.has("requests", logical)
            ? [
                `alter table ${requests} add column if not exists ${definition(q(logical))};\n`,
              ]
            : [],
        )
      : [];

  const requestIndexes = [
    fkIndexSql({
      name: `${reqTableName}_user_idx`,
      table: requests,
      columns: [q("tenant"), owner.column, `${q("startsOn")} desc`],
    }),
    fkIndexSql({
      name: `${reqTableName}_dates_idx`,
      table: requests,
      columns: [q("tenant"), q("startsOn"), q("endsOn")],
    }),
    ...(approvals === undefined
      ? []
      : [
          fkIndexSql({
            name: `${reqTableName}_approval_idx`,
            table: requests,
            columns: [q("approval")],
            where: `${q("approval")} is not null`,
          }),
        ]),
    fkIndexSql({
      name: `${reqTableName}_type_idx`,
      table: requests,
      columns: [q("tenant"), q("type")],
    }),
  ];

  const requestsTable = managedTableSql({
    table: requests,
    body: requestsBody,
    preIndexLines: requestAlters,
    indexes: requestIndexes,
    lock: lockModuleTable(ctx, "requests", { read: true }),
    policies: [
      renderPolicy(
        makePolicy({
          table: requests,
          name: ctx.naming.rename("leave_requests_read"),
          command: "select",
          roles: ["authenticated"],
          using: `${owner.mine} or ${ctx.scope.check(q("tenant"), read)}${leaveConfidential(ctx) ? ` and (${ctx.scope.check(q("tenant"), leaveConfidentialKey(ctx))} or not exists (select 1 from ${types} lc where lc.${ty("id")} = ${requests}.${q("type")} and lc.${ty("confidential")}))` : ""}`,
        }),
        { target: requests },
      ),
    ],
  });

  return `${typesTable}\n\n${requestsTable}\n\n`;
}
