import type { ContentEvents } from "../../blocks/content/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockContributes } from "../contributions.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { AI_ORIGIN_COLUMNS, AI_ORIGIN_OPTIONAL } from "../ai-origin.ts";
import { columnCheck, localeCheck, localeStep } from "../codes.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { lockTable, schemaPreamble } from "../shared.ts";
import { contentFunctions } from "./content-functions.ts";
import { contentPublishFunctions } from "./content-publish.ts";
import { CONTENT_STATUSES, contentSql, SLUG } from "./content-sql.ts";

const ENTRY_PAYLOAD = [
  "organizationId",
  "id",
  "type",
  "locale",
  "slug",
  "status",
  "translationGroupId",
] as const;

const entry = { subject: "content-entries", payload: ENTRY_PAYLOAD } as const;

const EVENTS: BlockSqlEvents<ContentEvents> = {
  "content_entry.created": entry,
  "content_entry.updated": entry,
  "content_entry.publish_requested": entry,
  "content_entry.scheduled": entry,
  "content_entry.unscheduled": entry,
  "content_entry.published": entry,
  "content_entry.archived": entry,
  "content_entry.restored": entry,
};

const NAMES: BlockSqlNames = {
  entities: {
    content_entry: {
      table: "entries",
      singular: "content_entry",
      primary: true,
      subject: {
        title: "title",
        permissions: { read: "read", write: "write" },
        search: { title: "title", body: ["summary"] },
      },
    },
  },
  events: EVENTS,
  hooks: ["before_content_entry_publish", "after_content_entry_publish"],
  options: ["types", "locales", "requireApproval", "publishPolicy"],
  tables: {
    entries: {
      name: "content_entries",
      lifecycle: { tenant: "tenant", user: "author", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        type: "type",
        locale: "locale",
        slug: "slug",
        title: "title",
        summary: "summary",
        body: "body",
        status: "status",
        publishAt: "publish_at",
        publishedAt: "published_at",
        author: "author_id",
        translationGroup: "translation_group_id",
        cover: "cover_attachment_id",
        approval: "approval_id",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
        ...AI_ORIGIN_COLUMNS,
      },
      app: {},
      optional: [
        "summary",
        "cover",
        "approval",
        "createdBy",
        ...AI_ORIGIN_OPTIONAL,
      ],
      typed: ["type", "locale", "status"],
    },
  },
};

function tables(ctx: BlockSqlContext): string {
  const q = contentSql(ctx);
  const { e, entries, has } = q;

  const name = (suffix: string): string =>
    sqlIdent(`${ctx.tableName("entries").name}_${suffix}`);

  const statuses = CONTENT_STATUSES.map((status) => `'${status}'`).join(", ");

  const cover =
    q.attachments === undefined
      ? ""
      : ` references ${q.attachments.table("attachments")} (${q.attachments.col("attachments", "id")}) on delete set null`;

  return `create table if not exists ${entries} (
  ${e("id")} uuid primary key default gen_random_uuid(),
  ${e("tenant")} ${ctx.idType} not null,
  -- One of options.types and options.locales; the functions check both.
  ${e("type")} text not null,
  ${e("locale")} text not null,
  ${e("slug")} text not null check (length(${e("slug")}) <= 200 and ${e("slug")} ~ ${sqlString(SLUG)}),
  ${e("title")} text not null check (length(${e("title")}) between 1 and 300),
${has("summary") ? `  ${e("summary")} text check (${e("summary")} is null or length(${e("summary")}) <= 2000),\n` : ""}  ${e("body")} jsonb not null default '{}'::jsonb check (jsonb_typeof(${e("body")}) in ('object', 'array')),
  ${e("status")} text not null default 'draft' check (${e("status")} in (${statuses})),
  ${e("publishAt")} timestamptz,
  ${e("publishedAt")} timestamptz,
  ${e("author")} uuid references auth.users (id) on delete set null,
  -- Entries in one group translate each other, one per locale.
  ${e("translationGroup")} uuid not null default gen_random_uuid(),
${has("cover") ? `  ${e("cover")} uuid${cover},\n` : ""}${has("approval") ? `  -- The latest publish request, when options.requireApproval is on.\n  ${e("approval")} uuid,\n` : ""}${has("createdBy") ? `  ${e("createdBy")} uuid,\n` : ""}  ${e("createdAt")} timestamptz not null default now(),
  ${e("updatedAt")} timestamptz not null default now(),
  unique (${e("tenant")}, ${e("type")}, ${e("locale")}, ${e("slug")}),
  unique (${e("tenant")}, ${e("translationGroup")}, ${e("locale")}),
  check (${e("status")} <> 'scheduled' or ${e("publishAt")} is not null),
  check (${e("status")} <> 'published' or ${e("publishedAt")} is not null)
);
create index if not exists ${name("published_idx")} on ${entries} (${e("tenant")}, ${e("type")}, ${e("locale")}, ${e("publishedAt")} desc, ${e("id")} desc) where ${e("status")} = 'published';
create index if not exists ${name("due_idx")} on ${entries} (${e("publishAt")}) where ${e("status")} = 'scheduled';
create index if not exists ${name("updated_idx")} on ${entries} (${e("tenant")}, ${e("updatedAt")} desc);
create index if not exists ${name("author_idx")} on ${entries} (${e("author")});${q.origin.ddl}
${has("cover") ? `create index if not exists ${name("cover_idx")} on ${entries} (${e("cover")});\n` : ""}
${lockTable(entries, { read: true })}
${renderPolicy(makePolicy({ table: entries, name: name("read"), command: "select", roles: ["authenticated"], using: ctx.scope.check(e("tenant"), q.read) }), { target: entries })}
`;
}

const LOCALE_CHECK = "bsb_content_entries_locale";

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  return `${schemaPreamble(ctx)}
-- Content entries per organization: typed, localized pages and posts with a
-- slug, drafted, scheduled and published, readable by anyone once published.
${tables(ctx)}${columnCheck(ctx, "entries", "locale", LOCALE_CHECK, localeCheck)}
${contentFunctions(ctx)}
${contentPublishFunctions(ctx)}`;
}

function contract(): readonly BlockSqlContractFunction[] {
  return [
    { name: "create_content_entry", args: ["{id}", "jsonb"], returns: "jsonb" },
    { name: "update_content_entry", args: ["uuid", "jsonb"], returns: "jsonb" },
    { name: "archive_content_entry", args: ["uuid"], returns: "jsonb" },
    { name: "restore_content_entry", args: ["uuid"], returns: "jsonb" },
    { name: "get_content_entry", args: ["uuid"], returns: "jsonb" },
    { name: "list_content_entries", args: ["{id}", "jsonb"], returns: "jsonb" },
    { name: "publish_content_entry", args: ["uuid"], returns: "jsonb" },
    {
      name: "schedule_content_entry",
      args: ["uuid", "timestamptz"],
      returns: "jsonb",
    },
    { name: "publish_due_content_entries", args: [], returns: "integer" },
    {
      name: "public_content_entry",
      args: ["{id}", "text", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "public_content_entries",
      args: ["{id}", "text", "text", "integer", "timestamptz", "uuid"],
      returns: "jsonb",
    },
  ];
}

const CONTRIBUTES: BlockContributes = {
  approvals: (own) => [
    {
      subject: own.naming.rename("content_entry"),
      access: "declared",
      approve: ({ subjectId }) =>
        `perform ${own.fn("content_entry_approved")}((${subjectId})::uuid);`,
      approvable: ({ subjectId }) =>
        own.has("entries", "approval")
          ? `exists (select 1 from ${own.table("entries")} x where x.${own.col("entries", "id")} = (${subjectId})::uuid and x.${own.col("entries", "status")} = 'draft' and x.${own.col("entries", "approval")} is not null)`
          : "false",
    },
  ],
};

export const CONTENT: BlockSqlDefinition = {
  contributes: CONTRIBUTES,
  name: "content",
  scopes: ["tenant"],
  title: "Content",
  description:
    "Typed, localized content entries per organization, such as pages and posts, with a slug unique per type and locale. Entries are drafted, scheduled and published, optionally through approvals, and anyone can read published entries.",
  requires: ["memberships", "permissions", "subjects"],
  integrates: ["approvals", "versions", "attachments", "outbox", "audit"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 3,
  upgrades: [
    {
      from: 2,
      description:
        "content_entries gains ai_model, ai_generated_at, ai_reviewed_by and ai_reviewed_at, which aiOrigin on create and update writes. Stored entries keep them empty.",
      sql: () => "",
    },
    {
      from: 1,
      description:
        "Checks that a content entry's locale is a BCP 47 tag, not valid for stored rows",
      sql: (ctx) => localeStep(ctx, "entries", "locale", LOCALE_CHECK, false),
    },
  ],
  names: NAMES,
  contract,
  build,
};
