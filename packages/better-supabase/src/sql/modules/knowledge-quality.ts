import type { BlockSqlContext, BlockSqlNames } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { recordGuard, whenAbsent } from "../record-guard.ts";
import { fail, revokeTable, SERVICE_CALLER, userGrant } from "../shared.ts";
import { moduleOperations } from "./permissions-model.ts";

/** Why a reader found a document not helpful. */
const KNOWLEDGE_FEEDBACK_REASONS = [
  "outdated",
  "incorrect",
  "unclear",
  "incomplete",
  "not_relevant",
  "other",
] as const;

/** The knowledge tables freshness and feedback add. */
export const QUALITY_TABLES: BlockSqlNames["tables"] = {
  reviews: {
    name: "knowledge_document_reviews",
    app: {},
    lifecycle: { tenant: "tenant" },
    columns: {
      document: "document_id",
      tenant: "tenant_id",
      reviewedAt: "reviewed_at",
      reviewedBy: "reviewed_by",
      everyDays: "review_every_days",
      createdAt: "created_at",
    },
  },
  feedback: {
    name: "knowledge_feedback",
    app: {},
    lifecycle: { user: "user", tenant: "tenant", export: true },
    columns: {
      document: "document_id",
      tenant: "tenant_id",
      user: "user_id",
      helpful: "helpful",
      reason: "reason",
      comment: "comment",
      createdAt: "created_at",
    },
  },
};

/**
 * Freshness and feedback for knowledge documents: when a document was last
 * reviewed and how often it should be, the documents past that date, and a
 * helpful or not helpful vote per reader with a reason. The AI readiness score
 * is computed in the client from `knowledge_document_quality`.
 */
export function qualitySql(ctx: BlockSqlContext): string {
  if (!ctx.manages) {
    return "";
  }

  const fn = (name: string): string => ctx.fn(name);
  const documents = ctx.table("documents");
  const reviews = ctx.table("reviews");
  const feedback = ctx.table("feedback");
  const d = (column: string): string => ctx.col("documents", column);
  const r = (column: string): string => ctx.col("reviews", column);
  const f = (column: string): string => ctx.col("feedback", column);
  const id = ctx.idType;
  const manage = ctx.permission("manage", moduleOperations("knowledge").manage);

  const readPermission = ctx.permission(
    "read",
    moduleOperations("knowledge").read,
  );

  const chunkCount = ctx.has("documents", "chunkCount")
    ? `x.${d("chunkCount")}`
    : `(select count(*)::integer from ${ctx.table("chunks")} p where p.${ctx.col("chunks", "document")} = x.${d("id")})`;

  const name = (table: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(table).name}_${suffix}`);

  const visible = (document: string): string =>
    `exists (select 1 from ${documents} doc where doc.${d("id")} = ${document})`;

  const reasons = KNOWLEDGE_FEEDBACK_REASONS.map(
    (reason) => `'${reason}'`,
  ).join(", ");

  const notFound = fail(
    "KNOWLEDGE_NOT_FOUND",
    "no such knowledge document",
    "P0002",
  );

  const forbidden = fail(
    "KNOWLEDGE_FORBIDDEN",
    "not allowed to review this knowledge document",
  );

  const invalid = (message: string): string =>
    fail("KNOWLEDGE_FEEDBACK_INVALID", message, "22023");

  // The review date falls back to the document's last change, so a document
  // that was never reviewed is due once it has not changed for the interval.
  const lastReviewed = `coalesce(rv.${r("reviewedAt")}, x.${d("updatedAt")})`;

  const interval = (fallback: string): string =>
    `make_interval(days => coalesce(rv.${r("everyDays")}, ${fallback}))`;

  return `
-- When a document was last reviewed, by whom, and how often it should be.
create table if not exists ${reviews} (
  ${r("document")} uuid primary key references ${documents} (${d("id")}) on delete cascade,
  ${r("tenant")} ${id},
  ${r("reviewedAt")} timestamptz,
  ${r("reviewedBy")} uuid references auth.users (id) on delete set null,
  ${r("everyDays")} integer check (${r("everyDays")} between 1 and 3650),
  ${r("createdAt")} timestamptz not null default now()
);
${ctx.owns("reviews") ? "" : `create unique index if not exists ${name("reviews", "document_key")} on ${reviews} (${r("document")});\n`}create index if not exists ${name("reviews", "tenant_idx")} on ${reviews} (${r("tenant")});
create index if not exists ${name("reviews", "reviewed_by_idx")} on ${reviews} (${r("reviewedBy")}) where ${r("reviewedBy")} is not null;
alter table ${reviews} enable row level security;
${revokeTable(reviews)}
grant select on ${reviews} to authenticated;
grant all on ${reviews} to service_role;
drop policy if exists ${name("reviews", "read")} on ${reviews};
${renderPolicy(makePolicy({ table: reviews, name: name("reviews", "read"), command: "select", roles: ["authenticated"], using: visible(`${reviews}.${r("document")}`) }), { target: reviews })}

-- One vote per reader and document. A not helpful vote names a reason.
create table if not exists ${feedback} (
  ${f("document")} uuid not null references ${documents} (${d("id")}) on delete cascade,
  ${f("tenant")} ${id},
  ${f("user")} uuid not null references auth.users (id) on delete cascade,
  ${f("helpful")} boolean not null,
  ${f("reason")} text check (${f("reason")} in (${reasons})),
  ${f("comment")} text check (length(${f("comment")}) <= 2000),
  ${f("createdAt")} timestamptz not null default now(),
  primary key (${f("document")}, ${f("user")}),
  constraint ${name("feedback", "vote_check")} check (${f("helpful")} or ${f("reason")} is not null)
);
${ctx.owns("feedback") ? "" : `create unique index if not exists ${name("feedback", "vote_key")} on ${feedback} (${f("document")}, ${f("user")});\n`}create index if not exists ${name("feedback", "tenant_idx")} on ${feedback} (${f("tenant")});
create index if not exists ${name("feedback", "user_idx")} on ${feedback} (${f("user")});
alter table ${feedback} enable row level security;
${revokeTable(feedback)}
grant select, insert, update on ${feedback} to authenticated;
grant all on ${feedback} to service_role;
drop policy if exists ${name("feedback", "read")} on ${feedback};
${renderPolicy(makePolicy({ table: feedback, name: name("feedback", "read"), command: "select", roles: ["authenticated"], using: visible(`${feedback}.${f("document")}`) }), { target: feedback })}
drop policy if exists ${name("feedback", "insert")} on ${feedback};
${renderPolicy(makePolicy({ table: feedback, name: name("feedback", "insert"), command: "insert", roles: ["authenticated"], check: `${feedback}.${f("user")} = (select auth.uid()) and ${visible(`${feedback}.${f("document")}`)}` }), { target: feedback })}
drop policy if exists ${name("feedback", "update")} on ${feedback};
${renderPolicy(makePolicy({ table: feedback, name: name("feedback", "update"), command: "update", roles: ["authenticated"], using: `${feedback}.${f("user")} = (select auth.uid())`, check: `${feedback}.${f("user")} = (select auth.uid()) and ${visible(`${feedback}.${f("document")}`)}` }), { target: feedback })}

-- The signals the client scores a document on: its status and chunks, when it
-- was last reviewed and is next due, and the votes with their reasons. Runs as
-- the caller, so a document the caller cannot read is not found.
create or replace function ${fn("knowledge_document_quality")}(document_id uuid, default_days integer default 180)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_result jsonb;
begin
  select jsonb_build_object(
    'documentId', x.${d("id")},
    'title', x.${d("title")},
    'status', x.${d("status")},
    'chunkCount', ${chunkCount},
    'updatedAt', x.${d("updatedAt")},
    'reviewedAt', rv.${r("reviewedAt")},
    'reviewEveryDays', coalesce(rv.${r("everyDays")}, knowledge_document_quality.default_days),
    'dueAt', ${lastReviewed} + ${interval("knowledge_document_quality.default_days")},
    'stale', ${lastReviewed} + ${interval("knowledge_document_quality.default_days")} < now(),
    'helpful', (select count(*) from ${feedback} v where v.${f("document")} = x.${d("id")} and v.${f("helpful")}),
    'notHelpful', (select count(*) from ${feedback} v where v.${f("document")} = x.${d("id")} and not v.${f("helpful")}),
    'reasons', coalesce((
      select jsonb_object_agg(g.reason, g.n)
      from (
        select v.${f("reason")} as reason, count(*) as n
        from ${feedback} v
        where v.${f("document")} = x.${d("id")} and not v.${f("helpful")}
        group by v.${f("reason")}
      ) g
    ), '{}'::jsonb)
  )
  into v_result
  from ${documents} x
  left join ${reviews} rv on rv.${r("document")} = x.${d("id")}
  where x.${d("id")} = knowledge_document_quality.document_id;

  if v_result is null then
    ${notFound}
  end if;

  return v_result;
end;
$$;
${userGrant(`${fn("knowledge_document_quality")}(uuid, integer)`)}

-- The caller's documents of a tenant that are past their review date, oldest
-- first. A document without its own interval uses default_days.
create or replace function ${fn("stale_knowledge_documents")}(tenant ${id}, default_days integer default 180)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'documentId', s.id,
    'title', s.title,
    'reviewedAt', s.reviewed_at,
    'dueAt', s.due_at
  ) order by s.due_at, s.id), '[]'::jsonb)
  from (
    select x.${d("id")} as id, x.${d("title")} as title, rv.${r("reviewedAt")} as reviewed_at,
      ${lastReviewed} + ${interval("stale_knowledge_documents.default_days")} as due_at
    from ${documents} x
    left join ${reviews} rv on rv.${r("document")} = x.${d("id")}
    where x.${d("tenant")} = stale_knowledge_documents.tenant
  ) s
  where s.due_at < now();
$$;
${userGrant(`${fn("stale_knowledge_documents")}(${id}, integer)`)}

-- Marks a document reviewed now, and optionally sets how often it should be.
-- The owner, a manager of the tenant or the service role may review.
-- @bsb-human-only
create or replace function ${fn("review_knowledge_document")}(document_id uuid, every_days integer default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_doc record;
begin
  select x.${d("id")} as id, x.${d("tenant")} as tenant, x.${d("owner")} as owner
  into v_doc
  from ${documents} x
  where x.${d("id")} = review_knowledge_document.document_id;

  if not (better_supabase.actor_may_write()) then
    ${fail("ACTOR_READ_ONLY", "This session is read-only")}
  end if;

  if v_doc.id is null then
    ${notFound}
  end if;

  ${recordGuard({ scope: ctx.scope, tenant: "v_doc.tenant", read: { test: (tenant) => `coalesce(v_doc.owner = auth.uid(), false) or (${tenant} is not null and ${ctx.can("tenant", tenant, readPermission)})` }, missing: notFound, forbidden, service: SERVICE_CALLER })}

  if not (${SERVICE_CALLER} or coalesce(v_doc.owner = auth.uid(), false) or (v_doc.tenant is not null and ${ctx.can("tenant", "v_doc.tenant", manage)})) then
    ${forbidden}
  end if;

  if review_knowledge_document.every_days is not null and review_knowledge_document.every_days not between 1 and 3650 then
    ${invalid("every_days is between 1 and 3650")}
  end if;

  insert into ${reviews} (${r("document")}, ${r("tenant")}, ${r("reviewedAt")}, ${r("reviewedBy")}, ${r("everyDays")})
  values (v_doc.id, v_doc.tenant, now(), auth.uid(), review_knowledge_document.every_days)
  on conflict (${r("document")}) do update set
    ${r("reviewedAt")} = excluded.${r("reviewedAt")},
    ${r("reviewedBy")} = excluded.${r("reviewedBy")},
    ${r("everyDays")} = coalesce(excluded.${r("everyDays")}, ${reviews}.${r("everyDays")});

  return ${fn("knowledge_document_quality")}(v_doc.id);
end;
$$;
${userGrant(`${fn("review_knowledge_document")}(uuid, integer)`)}

-- Records the caller's vote on a document they can read, replacing an earlier
-- one. A not helpful vote needs a reason.
create or replace function ${fn("rate_knowledge_document")}(document_id uuid, helpful boolean, reason text default null, comment text default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant ${id};
begin
  if auth.uid() is null then
    ${fail("KNOWLEDGE_FORBIDDEN", "only a signed-in user can rate a document")}
  end if;

  ${whenAbsent(
    `select x.${d("tenant")} into v_tenant
  from ${documents} x
  where x.${d("id")} = rate_knowledge_document.document_id;
`,
    notFound,
  )}

  if not rate_knowledge_document.helpful and rate_knowledge_document.reason is null then
    ${invalid("a not helpful vote needs a reason")}
  end if;

  if rate_knowledge_document.reason is not null and rate_knowledge_document.reason not in (${reasons}) then
    ${invalid("unknown reason")}
  end if;

  insert into ${feedback} (${f("document")}, ${f("tenant")}, ${f("user")}, ${f("helpful")}, ${f("reason")}, ${f("comment")})
  values (
    rate_knowledge_document.document_id,
    v_tenant,
    auth.uid(),
    rate_knowledge_document.helpful,
    case when rate_knowledge_document.helpful then null else rate_knowledge_document.reason end,
    rate_knowledge_document.comment
  )
  on conflict (${f("document")}, ${f("user")}) do update set
    ${f("helpful")} = excluded.${f("helpful")},
    ${f("reason")} = excluded.${f("reason")},
    ${f("comment")} = excluded.${f("comment")},
    ${f("createdAt")} = now();

  return ${fn("knowledge_document_quality")}(rate_knowledge_document.document_id);
end;
$$;
${userGrant(`${fn("rate_knowledge_document")}(uuid, boolean, text, text)`)}
`;
}
