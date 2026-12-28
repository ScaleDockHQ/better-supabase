import type { DocumentLinksEvents } from "../../blocks/document-links/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";
import type { LinkType } from "./document-links-types.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { lockTable, schemaPreamble } from "../shared.ts";
import { linkFunctions } from "./document-links-functions.ts";
import { documentFlowUpgrade, storedLineage } from "./document-links-stored.ts";
import { linkReadable } from "./document-links-trace.ts";
import { linkTypes } from "./document-links-types.ts";
import { moduleOperations } from "./permissions-model.ts";

const LINK_PAYLOAD = [
  "organizationId",
  "id",
  "sourceType",
  "sourceId",
  "sourceLineId",
  "targetType",
  "targetId",
  "targetLineId",
  "quantity",
  "amount",
  "kind",
] as const;

const CLOSURE_PAYLOAD = [
  "organizationId",
  "id",
  "documentType",
  "documentId",
  "reason",
] as const;

const EVENTS: BlockSqlEvents<DocumentLinksEvents> = {
  "document_link.created": { subject: "document-links", payload: LINK_PAYLOAD },
  "document_link.released": {
    subject: "document-links",
    payload: LINK_PAYLOAD,
  },
  "document_closure.closed": {
    subject: "document-closures",
    payload: CLOSURE_PAYLOAD,
  },
  "document_closure.reopened": {
    subject: "document-closures",
    payload: CLOSURE_PAYLOAD,
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    document_link: { table: "links", singular: "document_link", primary: true },
    document_closure: { table: "closures", singular: "document_closure" },
  },
  events: EVENTS,
  hooks: [],
  tables: {
    links: {
      name: "document_links",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        sourceType: "source_type",
        sourceId: "source_id",
        sourceLine: "source_line_id",
        targetType: "target_type",
        targetId: "target_id",
        targetLine: "target_line_id",
        quantity: "quantity",
        amount: "amount",
        kind: "kind",
        createdBy: "created_by",
        createdAt: "created_at",
        releasedAt: "released_at",
        releasedBy: "released_by",
        releaseReason: "release_reason",
      },
    },
    closures: {
      name: "document_closures",
      app: {},
      lifecycle: { tenant: "tenant", user: "closedBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        documentType: "document_type",
        documentId: "document_id",
        closedAt: "closed_at",
        closedBy: "closed_by",
        closeReason: "close_reason",
        reopenedAt: "reopened_at",
        reopenedBy: "reopened_by",
      },
    },
  },
};

function tables(ctx: BlockSqlContext, types: readonly LinkType[]): string {
  const links = ctx.table("links");
  const closures = ctx.table("closures");
  const l = (column: string): string => ctx.col("links", column);
  const c = (column: string): string => ctx.col("closures", column);
  const read = ctx.permission("read", moduleOperations("document-links").read);

  const index = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const readPolicy = (logical: string, table: string, using: string): string =>
    `drop policy if exists ${index(logical, "read")} on ${table};
${renderPolicy(makePolicy({ table, name: index(logical, "read"), command: "select", roles: ["authenticated"], using }), { target: table })}`;

  // close_document upserts on the document, which needs the key the inline
  // unique gives; the app's table gets it as an index.
  const closureKey = ctx.owns("closures")
    ? ""
    : `\ncreate unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("closures").name}_document_key`)} on ${closures} (${c("documentType")}, ${c("documentId")});`;

  const ref = (type: string, id: string): string =>
    `text not null check (${type} ~ '^[a-z][a-z0-9_-]{0,62}$'),
  ${id} text not null check (length(${id}) between 1 and 200)`;

  return `
-- A link from a source document to the document made from it, and for a line
-- the quantity it takes. It is the one store of lineage (ADR 1422). Links are append-only: a cancelled target releases
-- its links, which hands the quantity back to the source line.
create table if not exists ${links} (
  ${l("id")} uuid primary key default gen_random_uuid(),
  ${l("tenant")} ${ctx.idType} not null,
  ${l("sourceType")} ${ref(l("sourceType"), l("sourceId"))},
  ${l("sourceLine")} text check (${l("sourceLine")} is null or length(${l("sourceLine")}) between 1 and 200),
  ${l("targetType")} ${ref(l("targetType"), l("targetId"))},
  ${l("targetLine")} text check (${l("targetLine")} is null or length(${l("targetLine")}) between 1 and 200),
  -- What the target line takes from the source line; null for a header link.
  ${l("quantity")} numeric check (${l("quantity")} is null or ${l("quantity")} > 0),
  -- An amount in minor units, such as the share of a fee quote that was billed.
  ${l("amount")} bigint check (${l("amount")} is null or ${l("amount")} >= 0),
  -- copy: the target took the source's place or part of it, so the source can't
  -- be cancelled while the copy is live. lineage: only where it came from.
  ${l("kind")} text not null default 'copy' check (${l("kind")} in ('copy', 'lineage')),
  ${l("createdBy")} uuid default auth.uid(),
  ${l("createdAt")} timestamptz not null default now(),
  ${l("releasedAt")} timestamptz,
  ${l("releasedBy")} uuid,
  ${l("releaseReason")} text check (${l("releaseReason")} is null or length(${l("releaseReason")}) <= 2000),
  check ((${l("sourceLine")} is null) = (${l("quantity")} is null)),
  check (not (${l("sourceType")} = ${l("targetType")} and ${l("sourceId")} = ${l("targetId")})),
  check (${l("sourceLine")} is null or ${l("kind")} = 'copy')
);
create index if not exists ${index("links", "source_idx")} on ${links} (${l("tenant")}, ${l("sourceType")}, ${l("sourceId")});
create index if not exists ${index("links", "target_idx")} on ${links} (${l("tenant")}, ${l("targetType")}, ${l("targetId")});
create index if not exists ${index("links", "line_idx")} on ${links} (${l("sourceType")}, ${l("sourceLine")}) where ${l("sourceLine")} is not null and ${l("releasedAt")} is null;
${lockTable(links, { read: true })}
${readPolicy("links", links, linkReadable(ctx, types, read))}

-- A document closed without a ledger or stock effect: no more copies are made
-- from it, and the ones already made stay. It can be reopened.
create table if not exists ${closures} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  ${c("documentType")} text not null check (${c("documentType")} ~ '^[a-z][a-z0-9_-]{0,62}$'),
  ${c("documentId")} text not null check (length(${c("documentId")}) between 1 and 200),
  ${c("closedAt")} timestamptz not null default now(),
  ${c("closedBy")} uuid,
  ${c("closeReason")} text check (${c("closeReason")} is null or length(${c("closeReason")}) <= 2000),
  ${c("reopenedAt")} timestamptz,
  ${c("reopenedBy")} uuid,
  unique (${c("documentType")}, ${c("documentId")})
);${closureKey}
create index if not exists ${index("closures", "tenant_idx")} on ${closures} (${c("tenant")}, ${c("documentType")});
${lockTable(closures, { read: true })}
${readPolicy("closures", closures, ctx.scope.check(c("tenant"), read))}
`;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const types = linkTypes(ctx);

  return `${schemaPreamble(ctx)}
-- Document links: which document was copied from which, line by line, with
-- the open quantity of every source line. A link that would take more than a
-- line has left is refused, cancelling a document fails while a live copy of
-- it exists, and closing a document stops further copies without touching
-- the ledger or stock.
${tables(ctx, types)}${linkFunctions(ctx, types)}`;
}

function contract(): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "link_documents",
      args: ["{id}", "text", "text", "text", "text", "jsonb", "text"],
      returns: "jsonb",
    },
    {
      name: "copy_document",
      args: ["{id}", "text", "text", "text", "jsonb", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "release_document_links",
      args: ["{id}", "text", "text", "text"],
      returns: "integer",
    },
    {
      name: "close_document",
      args: ["{id}", "text", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "reopen_document",
      args: ["{id}", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "get_document_lines",
      args: ["{id}", "text", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "get_document_closure",
      args: ["{id}", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "trace_document",
      args: ["{id}", "text", "text", "text", "integer"],
      returns: "jsonb",
    },
    { name: "list_document_links", args: ["{id}", "jsonb"], returns: "jsonb" },
  ];
}

export const DOCUMENT_LINKS: BlockSqlDefinition = {
  name: "document-links",
  scopes: ["tenant"],
  title: "Document links",
  description:
    "Links between documents with the open quantity of every source line: copy a quote to an order, an order to a delivery or an invoice in parts, refuse a copy that takes more than a line has left, hand the quantity back when the copy is cancelled, refuse to cancel a document while a live copy of it exists, and close a document without a ledger or stock effect instead of cancelling it.",
  requires: ["memberships", "permissions"],
  integrates: [
    "outbox",
    "audit",
    "approvals",
    "subjects",
    "relations",
    "document-lifecycle",
    "data-lifecycle",
  ],
  target: "schema",
  modes: ["managed", "custom"],
  version: 2,
  upgrades: [
    {
      from: 1,
      description:
        "document_links is the one store of lineage. Links get a kind: copy holds the source document, lineage only records where a document came from, and existing links stay copies. The step copies the lineage the installed blocks kept elsewhere (the origin and foreign key columns of quotes, orders, invoices, purchase orders and employees, the lines of invoice_line_sources, the subject of payments and the created_from relations) and releases the links of cancelled documents. The old columns and relations stay. get_document_lines takes the target type, because a line's open quantity is now counted per target type.",
      sql: (ctx) => documentFlowUpgrade(ctx, linkTypes(ctx)),
    },
  ],
  data: (ctx) =>
    ctx.mode === "custom" ? "" : storedLineage(ctx, linkTypes(ctx)),
  internal: ["document_readable", "document_neighbors"],
  names: NAMES,
  contract,
  build,
};
