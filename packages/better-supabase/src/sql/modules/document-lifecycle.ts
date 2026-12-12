import type { DocumentLifecycleEvents } from "../../blocks/document-lifecycle/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";
import type { LifecycleType } from "./document-lifecycle-types.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { lockTable, schemaPreamble } from "../shared.ts";
import { lifecycleFunctions } from "./document-lifecycle-functions.ts";
import { lifecycleTypes } from "./document-lifecycle-types.ts";
import { moduleOperations } from "./permissions-model.ts";

const STATE_PAYLOAD = [
  "organizationId",
  "id",
  "documentType",
  "documentId",
  "name",
  "docstatus",
  "amendedFrom",
] as const;

const EVENTS: BlockSqlEvents<DocumentLifecycleEvents> = {
  "lifecycle_document.submitted": {
    subject: "lifecycle-documents",
    payload: STATE_PAYLOAD,
  },
  "lifecycle_document.cancelled": {
    subject: "lifecycle-documents",
    payload: STATE_PAYLOAD,
  },
  "lifecycle_document.amended": {
    subject: "lifecycle-documents",
    payload: STATE_PAYLOAD,
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    lifecycle_document: {
      table: "states",
      singular: "lifecycle_document",
      primary: true,
    },
  },
  events: EVENTS,
  hooks: [],
  tables: {
    states: {
      name: "lifecycle_documents",
      app: {},
      lifecycle: { tenant: "tenant", user: "submittedBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        documentType: "document_type",
        documentId: "document_id",
        docstatus: "docstatus",
        name: "name",
        rootName: "root_name",
        amendment: "amendment",
        amendedFrom: "amended_from",
        submittedAt: "submitted_at",
        submittedBy: "submitted_by",
        cancelledAt: "cancelled_at",
        cancelledBy: "cancelled_by",
        cancelReason: "cancel_reason",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
  },
};

function tables(ctx: BlockSqlContext): string {
  const states = ctx.table("states");
  const s = (column: string): string => ctx.col("states", column);

  const read = ctx.permission(
    "read",
    moduleOperations("document-lifecycle").read,
  );

  const index = (suffix: string): string =>
    sqlIdent(`${ctx.tableName("states").name}_${suffix}`);

  // The app's table loses the inline unique key, which keeps one row per
  // record, so the module adds it as an index.
  const appKey = ctx.owns("states")
    ? ""
    : `\ncreate unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("states").name}_document_key`)} on ${states} (${s("documentType")}, ${s("documentId")});`;

  return `
-- One row per record that has left draft: submitted (1), cancelled (2), or a
-- draft made by amend (0) that remembers the document it amends. A record
-- with no row is a draft. The row, not the record's own table, holds the
-- lifecycle, so an invoice, a quote or an app table can follow it unchanged.
create table if not exists ${states} (
  ${s("id")} uuid primary key default gen_random_uuid(),
  ${s("tenant")} ${ctx.idType} not null,
  ${s("documentType")} text not null check (${s("documentType")} ~ '^[a-z][a-z0-9_-]{0,62}$'),
  ${s("documentId")} text not null check (length(${s("documentId")}) between 1 and 200),
  ${s("docstatus")} smallint not null default 0 check (${s("docstatus")} in (0, 1, 2)),
  -- The record's number when submitted, or the original's with -1, -2 and so on.
  ${s("name")} text check (${s("name")} is null or length(${s("name")}) between 1 and 400),
  ${s("rootName")} text,
  ${s("amendment")} integer not null default 0 check (${s("amendment")} >= 0),
  ${s("amendedFrom")} uuid references ${states} (${s("id")}) on delete restrict,
  ${s("submittedAt")} timestamptz,
  ${s("submittedBy")} uuid,
  ${s("cancelledAt")} timestamptz,
  ${s("cancelledBy")} uuid,
  ${s("cancelReason")} text check (${s("cancelReason")} is null or length(${s("cancelReason")}) <= 2000),
  ${s("createdAt")} timestamptz not null default now(),
  ${s("updatedAt")} timestamptz not null default now(),
  unique (${s("documentType")}, ${s("documentId")})
);${appKey}
create index if not exists ${index("tenant_idx")} on ${states} (${s("tenant")}, ${s("documentType")}, ${s("docstatus")});
-- A cancelled document is amended once at a time: only one live amendment.
create unique index if not exists ${index("amendment_idx")} on ${states} (${s("amendedFrom")}) where ${s("amendedFrom")} is not null and ${s("docstatus")} <> 2;
${lockTable(states, { read: true })}
drop policy if exists ${index("read")} on ${states};
${renderPolicy(makePolicy({ table: states, name: index("read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(s("tenant"), read) }), { target: states })}
`;
}

/** The guard triggers of one record type: the table and its child tables. */
function guards(ctx: BlockSqlContext, type: LifecycleType): string {
  const name = sqlIdent(`bsb_lifecycle_${type.type.replaceAll("-", "_")}`);
  const columns = sqlString(JSON.stringify(type.columns));

  const parent = `drop trigger if exists ${name} on ${type.table};
create trigger ${name} before update or delete on ${type.table}
  for each row execute function ${ctx.fn("lifecycle_guard")}(${sqlString(type.type)}, ${sqlString(type.id)}, ${sqlString(type.mode)}, ${columns});`;

  const children = type.children.map((child) => {
    const trigger = sqlIdent(
      `bsb_lifecycle_${type.type.replaceAll("-", "_")}_child`,
    );

    return `drop trigger if exists ${trigger} on ${child.table};
create trigger ${trigger} before insert or update or delete on ${child.table}
  for each row execute function ${ctx.fn("lifecycle_child_guard")}(${sqlString(type.type)}, ${sqlString(child.key)});`;
  });

  return [parent, ...children].join("\n");
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const types = lifecycleTypes(ctx);

  return `${schemaPreamble(ctx)}
-- Document lifecycle: submit, cancel and amend for any record type listed in
-- blocks.document-lifecycle.on. A submitted record is read-only for every
-- role, a cancelled one is final, and an amended copy is a new draft linked
-- to the original and named <original>-1, -2 and so on.
${tables(ctx)}${lifecycleFunctions(ctx, types)}
${types.map((type) => guards(ctx, type)).join("\n")}
`;
}

function contract(): readonly BlockSqlContractFunction[] {
  return [
    { name: "submit_document", args: ["text", "text"], returns: "jsonb" },
    {
      name: "cancel_document",
      args: ["text", "text", "text"],
      returns: "jsonb",
    },
    { name: "amend_document", args: ["text", "text"], returns: "jsonb" },
    {
      name: "get_lifecycle_document",
      args: ["text", "text"],
      returns: "jsonb",
    },
    {
      name: "list_lifecycle_documents",
      args: ["{id}", "jsonb"],
      returns: "jsonb",
    },
  ];
}

export const DOCUMENT_LIFECYCLE: BlockSqlDefinition = {
  name: "document-lifecycle",
  scopes: ["tenant"],
  title: "Document lifecycle",
  description:
    "Submit, cancel and amend for any record type: a submitted record is read-only for every role, a cancelled record is final, and an amended copy is a new draft linked to the original and named with -1, -2 after it. Invoices, quotes, timesheets and payroll runs have presets; app tables name their own frozen columns.",
  requires: ["memberships", "permissions"],
  integrates: [
    "outbox",
    "audit",
    "document-links",
    "invoices",
    "quotes",
    "time-entries",
    "payroll-export",
  ],
  target: "schema",
  modes: ["managed", "custom"],
  version: 1,
  names: NAMES,
  contract,
  build,
};
