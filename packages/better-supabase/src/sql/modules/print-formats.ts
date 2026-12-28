import type { PrintFormatsEvents } from "../../blocks/print-formats/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { lockTable, schemaPreamble } from "../shared.ts";
import { DOCUMENT_LANGUAGE_PATTERN } from "./document-templates-values.ts";
import { moduleOperations } from "./permissions-model.ts";
import { printFormatFunctions } from "./print-formats-functions.ts";

const EVENTS: BlockSqlEvents<PrintFormatsEvents> = {
  "letterhead.created": {
    subject: "letterheads",
    payload: ["organizationId", "id", "legalEntityId", "name", "version"],
  },
  "letterhead.updated": {
    subject: "letterheads",
    payload: ["organizationId", "id", "legalEntityId", "name", "version"],
  },
  "print_format.created": {
    subject: "print-formats",
    payload: [
      "organizationId",
      "id",
      "legalEntityId",
      "documentType",
      "locale",
      "version",
    ],
  },
  "print_format.updated": {
    subject: "print-formats",
    payload: [
      "organizationId",
      "id",
      "legalEntityId",
      "documentType",
      "locale",
      "version",
    ],
  },
  "printed_document.created": {
    subject: "printed-documents",
    payload: [
      "organizationId",
      "id",
      "documentType",
      "documentId",
      "formatVersion",
      "pdfHash",
    ],
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    letterhead: { table: "letterheads", singular: "letterhead", primary: true },
    print_format: { table: "formats", singular: "print_format" },
    printed_document: { table: "printed", singular: "printed_document" },
  },
  events: EVENTS,
  hooks: [],
  tables: {
    letterheads: {
      name: "letterheads",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        legalEntity: "legal_entity_id",
        name: "name",
        logoPath: "logo_path",
        senderName: "sender_name",
        address: "address",
        registration: "registration",
        taxId: "tax_id",
        bank: "bank",
        footer: "footer",
        version: "version",
        active: "active",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    formats: {
      name: "print_formats",
      app: {},
      lifecycle: { tenant: "tenant", user: "createdBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        legalEntity: "legal_entity_id",
        documentType: "document_type",
        locale: "locale",
        name: "name",
        letterhead: "letterhead_id",
        paper: "paper",
        orientation: "orientation",
        margins: "margins",
        css: "css",
        version: "version",
        active: "active",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    printed: {
      name: "printed_documents",
      app: {},
      lifecycle: { tenant: "tenant", user: "printedBy", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        documentType: "document_type",
        documentId: "document_id",
        legalEntity: "legal_entity_id",
        locale: "locale",
        formatId: "format_id",
        formatVersion: "format_version",
        format: "format",
        letterhead: "letterhead",
        htmlHash: "html_hash",
        pdfHash: "pdf_hash",
        pdfPath: "pdf_path",
        byteSize: "byte_size",
        renderer: "renderer",
        printedBy: "printed_by",
        printedAt: "printed_at",
      },
    },
  },
};

const NAME_PATTERN = "^[a-z][a-z0-9_-]{0,63}$";
const TYPE_PATTERN = "^[a-z][a-z0-9_-]{0,62}$";
const HASH_PATTERN = "^[0-9a-f]{64}$";

// A path in the storage bucket, never a URL.
const PATH_CHECK = "~ '^[A-Za-z0-9][A-Za-z0-9._/ -]{0,254}$'";

function tables(ctx: BlockSqlContext): string {
  const heads = ctx.table("letterheads");
  const formats = ctx.table("formats");
  const printed = ctx.table("printed");
  const h = (column: string): string => ctx.col("letterheads", column);
  const f = (column: string): string => ctx.col("formats", column);
  const p = (column: string): string => ctx.col("printed", column);
  const legal = ctx.of("legal-entities");
  const entities = legal.table("entities");
  const e = (column: string): string => legal.col("entities", column);
  const read = ctx.permission("read", moduleOperations("print-formats").read);
  const zero = "'00000000-0000-0000-0000-000000000000'::uuid";

  const index = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const readPolicy = (logical: string, table: string, tenant: string): string =>
    `drop policy if exists ${index(logical, "read")} on ${table};
${renderPolicy(makePolicy({ table, name: index(logical, "read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(tenant, read) }), { target: table })}`;

  return `
-- The letterhead of a legal entity (null for the organization): the sender,
-- registration and tax numbers, bank details and footer that print on every
-- document, and the path of the logo in storage.
create table if not exists ${heads} (
  ${h("id")} uuid primary key default gen_random_uuid(),
  ${h("tenant")} ${ctx.idType} not null,
  ${h("legalEntity")} uuid,
  ${h("name")} text not null default 'default' check (${h("name")} ~ '${NAME_PATTERN}'),
  ${h("logoPath")} text check (${h("logoPath")} ${PATH_CHECK}),
  ${h("senderName")} text check (length(${h("senderName")}) <= 200),
  ${h("address")} text check (length(${h("address")}) <= 1000),
  ${h("registration")} text check (length(${h("registration")}) <= 200),
  ${h("taxId")} text check (length(${h("taxId")}) <= 100),
  ${h("bank")} text check (length(${h("bank")}) <= 500),
  ${h("footer")} text check (length(${h("footer")}) <= 2000),
  ${h("version")} integer not null default 1 check (${h("version")} >= 1),
  ${h("active")} boolean not null default true,
  ${h("createdBy")} uuid references auth.users (id) on delete set null default auth.uid(),
  ${h("createdAt")} timestamptz not null default now(),
  ${h("updatedAt")} timestamptz not null default now(),
  foreign key (${h("tenant")}, ${h("legalEntity")}) references ${entities} (${e("tenant")}, ${e("id")}) on delete restrict
);
create unique index if not exists ${index("letterheads", "slot_idx")} on ${heads} (${h("tenant")}, ${h("name")}, coalesce(${h("legalEntity")}, ${zero}));
create index if not exists ${index("letterheads", "entity_idx")} on ${heads} (${h("tenant")}, ${h("legalEntity")}) where ${h("legalEntity")} is not null;
create index if not exists ${index("letterheads", "created_by_idx")} on ${heads} (${h("createdBy")}) where ${h("createdBy")} is not null;
${lockTable(heads, { read: true })}
${readPolicy("letterheads", heads, h("tenant"))}

-- How a document type prints for a legal entity (null for the organization)
-- and a locale (null for any): the letterhead, the paper, the margins in
-- millimetres and extra CSS.
create table if not exists ${formats} (
  ${f("id")} uuid primary key default gen_random_uuid(),
  ${f("tenant")} ${ctx.idType} not null,
  ${f("legalEntity")} uuid,
  ${f("documentType")} text not null check (${f("documentType")} ~ '${TYPE_PATTERN}'),
  ${f("locale")} text check (${f("locale")} is null or ${f("locale")} ~ '${DOCUMENT_LANGUAGE_PATTERN}'),
  ${f("name")} text not null default 'default' check (${f("name")} ~ '${NAME_PATTERN}'),
  ${f("letterhead")} uuid references ${heads} (${h("id")}) on delete restrict,
  ${f("paper")} text not null default 'A4' check (${f("paper")} in ('A4', 'A5', 'Letter', 'Legal')),
  ${f("orientation")} text not null default 'portrait' check (${f("orientation")} in ('portrait', 'landscape')),
  ${f("margins")} jsonb not null default '{"top":20,"right":20,"bottom":20,"left":20}'::jsonb check (jsonb_typeof(${f("margins")}) = 'object'),
  ${f("css")} text check (length(${f("css")}) <= 20000),
  ${f("version")} integer not null default 1 check (${f("version")} >= 1),
  ${f("active")} boolean not null default true,
  ${f("createdBy")} uuid references auth.users (id) on delete set null default auth.uid(),
  ${f("createdAt")} timestamptz not null default now(),
  ${f("updatedAt")} timestamptz not null default now(),
  foreign key (${f("tenant")}, ${f("legalEntity")}) references ${entities} (${e("tenant")}, ${e("id")}) on delete restrict
);
create unique index if not exists ${index("formats", "slot_idx")} on ${formats} (${f("tenant")}, ${f("documentType")}, ${f("name")}, coalesce(${f("legalEntity")}, ${zero}), coalesce(${f("locale")}, ''));
create index if not exists ${index("formats", ctx.naming.rename("letterhead_idx"))} on ${formats} (${f("letterhead")}) where ${f("letterhead")} is not null;
create index if not exists ${index("formats", "entity_idx")} on ${formats} (${f("tenant")}, ${f("legalEntity")}) where ${f("legalEntity")} is not null;
create index if not exists ${index("formats", "created_by_idx")} on ${formats} (${f("createdBy")}) where ${f("createdBy")} is not null;
${lockTable(formats, { read: true })}
${readPolicy("formats", formats, f("tenant"))}

-- A PDF that was made: the format and letterhead as they were (copies, so a
-- later edit leaves them alone), the SHA-256 of the HTML and of the PDF, and
-- the path of the file in storage. Rows never change.
create table if not exists ${printed} (
  ${p("id")} uuid primary key default gen_random_uuid(),
  ${p("tenant")} ${ctx.idType} not null,
  ${p("documentType")} text not null check (${p("documentType")} ~ '${TYPE_PATTERN}'),
  ${p("documentId")} text not null check (length(${p("documentId")}) between 1 and 200),
  ${p("legalEntity")} uuid,
  ${p("locale")} text check (${p("locale")} is null or ${p("locale")} ~ '${DOCUMENT_LANGUAGE_PATTERN}'),
  ${p("formatId")} uuid,
  ${p("formatVersion")} integer not null,
  ${p("format")} jsonb not null check (jsonb_typeof(${p("format")}) = 'object'),
  ${p("letterhead")} jsonb check (${p("letterhead")} is null or jsonb_typeof(${p("letterhead")}) = 'object'),
  ${p("htmlHash")} text not null check (${p("htmlHash")} ~ '${HASH_PATTERN}'),
  ${p("pdfHash")} text not null check (${p("pdfHash")} ~ '${HASH_PATTERN}'),
  ${p("pdfPath")} text check (${p("pdfPath")} ${PATH_CHECK}),
  ${p("byteSize")} bigint check (${p("byteSize")} is null or ${p("byteSize")} >= 0),
  ${p("renderer")} text check (length(${p("renderer")}) <= 100),
  ${p("printedBy")} uuid references auth.users (id) on delete set null default auth.uid(),
  ${p("printedAt")} timestamptz not null default now()
);
create index if not exists ${index("printed", "document_idx")} on ${printed} (${p("tenant")}, ${p("documentType")}, ${p("documentId")}, ${p("printedAt")} desc);
create index if not exists ${index("printed", "printed_by_idx")} on ${printed} (${p("printedBy")}) where ${p("printedBy")} is not null;
${lockTable(printed, { read: true })}
${readPolicy("printed", printed, p("tenant"))}
`;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  return `${schemaPreamble(ctx)}
-- Print formats: a letterhead per legal entity, a format per document type,
-- entity and locale, and the record of every PDF that was made, with the
-- letterhead and format as they were.
${tables(ctx)}${printFormatFunctions(ctx)}`;
}

function contract(): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "upsert_letterhead",
      args: ["{id}", "text", "uuid", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "upsert_print_format",
      args: ["{id}", "text", "jsonb", "uuid", "text", "text"],
      returns: "jsonb",
    },
    { name: "list_letterheads", args: ["{id}", "uuid"], returns: "jsonb" },
    {
      name: "list_print_formats",
      args: ["{id}", "text", "uuid"],
      returns: "jsonb",
    },
    {
      name: "resolve_print_format",
      args: ["{id}", "text", "uuid", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "record_printed_document",
      args: [
        "{id}",
        "text",
        "text",
        "text",
        "text",
        "text",
        "bigint",
        "text",
        "uuid",
        "text",
        "text",
      ],
      returns: "jsonb",
    },
    {
      name: "list_printed_documents",
      args: ["{id}", "text", "text", "integer"],
      returns: "jsonb",
    },
  ];
}

export const PRINT_FORMATS: BlockSqlDefinition = {
  name: "print-formats",
  scopes: ["tenant"],
  title: "Print formats",
  description:
    "Letterheads per legal entity, print formats per document type, entity and locale with paper, margins and CSS, and a record of every PDF that was made with the format and letterhead as they were, so editing a letterhead never changes a document that was already issued.",
  requires: ["memberships", "permissions", "legal-entities"],
  integrates: ["outbox", "audit", "document-templates", "data-lifecycle"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 1,
  names: NAMES,
  contract,
  build,
};
