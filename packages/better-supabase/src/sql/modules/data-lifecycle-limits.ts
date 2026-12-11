import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { SERVICE_CALLER, fail } from "../shared.ts";
import { recordingsOn } from "./activities-recordings.ts";
import { hiringCandidate } from "./hiring-adoption.ts";

export const LIMITS_CONTRACT: readonly BlockSqlContractFunction[] = [
  { name: "purge_expired_records", args: ["integer"], returns: "jsonb" },
];

/** One retention kind that `purge_expired_records` deletes. */
interface LimitStep {
  readonly kind: string;
  /** PL/pgSQL that deletes at most `v_batch` expired rows into `v_count`. */
  readonly sql: string;
}

/**
 * The checks every row of a kind passes before it goes: past the tenant's
 * retention for the kind (bounded first by the shortest policy, so the
 * timestamp index serves), no legal hold on the kind, and, when the row names a
 * record, no restriction of processing on it (GDPR Art. 18).
 */
function expiredSql(
  ctx: BlockSqlContext,
  kind: string,
  row: {
    readonly at: string;
    readonly tenant: string;
    readonly subject?: { readonly type: string; readonly id: string };
  },
): string {
  const fn = (name: string): string => ctx.fn(name);
  const literal = sqlString(kind);
  const tenant = `${row.tenant}::text`;

  const restricted =
    row.subject === undefined
      ? ""
      : `\n      and not ${fn("is_subject_restricted")}(${tenant}, ${row.subject.type}, ${row.subject.id}::text)`;

  return `${row.at} < now() - v_floor
      and ${row.at} < now() - ${fn("retention_for_memo")}(${literal}, ${tenant})
      and not ${fn("is_held_memo")}(${literal}, ${tenant})${restricted}`;
}

function step(ctx: BlockSqlContext, kind: string, body: string): LimitStep {
  return {
    kind,
    sql: `
  v_floor := ${ctx.fn("retention_floor")}(${sqlString(kind)});
  if v_floor is not null then
    ${body}
    v_done := v_done || jsonb_build_object(${sqlString(kind)}, v_count);
  end if;`,
  };
}

/** Rejected and withdrawn job applications (`hiring`), from their last change. */
function applicationsStep(ctx: BlockSqlContext): LimitStep | undefined {
  if (!ctx.installed("hiring")) {
    return undefined;
  }

  const hiring = ctx.of("hiring");

  if (!hiring.manages || !hiring.hasTable("applications")) {
    return undefined;
  }

  const t = hiring.table("applications");
  const a = (column: string): string => hiring.col("applications", column);
  const candidate = hiringCandidate(hiring, "x");

  const at = hiring.has("applications", "updatedAt")
    ? `x.${a("updatedAt")}`
    : `x.${a("createdAt")}`;

  return step(
    ctx,
    "applications",
    `with doomed as (
      select x.${a("id")} from ${t} x
      where ${hiring.is("applications", "state", `x.${a("state")}`, ["rejected", "withdrawn"])}
      and ${expiredSql(ctx, "applications", { at, tenant: `x.${a("tenant")}`, subject: candidate })}
      limit v_batch
    )
    delete from ${t} d using doomed where d.${a("id")} = doomed.${a("id")};
    get diagnostics v_count = row_count;`,
  );
}

/** Opens and clicks of tracked mail (`mail-sync`), from when they happened. */
function mailTrackingStep(ctx: BlockSqlContext): LimitStep | undefined {
  if (!ctx.installed("mail-sync")) {
    return undefined;
  }

  const mail = ctx.of("mail-sync");

  if (!mail.manages || !mail.hasTable("tracking")) {
    return undefined;
  }

  const t = mail.table("tracking");
  const m = (column: string): string => mail.col("tracking", column);

  return step(
    ctx,
    "mail_tracking",
    `with doomed as (
      select x.${m("id")} from ${t} x
      where ${expiredSql(ctx, "mail_tracking", { at: `x.${m("occurredAt")}`, tenant: `x.${m("tenant")}` })}
      limit v_batch
    )
    delete from ${t} d using doomed where d.${m("id")} = doomed.${m("id")};
    get diagnostics v_count = row_count;`,
  );
}

/**
 * Call and meeting recordings (`activities` with `options.recordings`), from
 * when they were stored. The ai-files row goes, which takes the recording and
 * its transcript with it; the Storage objects are returned under `objects` for
 * the caller to remove through the Storage API.
 */
function recordingsStep(ctx: BlockSqlContext): LimitStep | undefined {
  if (!ctx.installed("activities") || !ctx.installed("ai-files")) {
    return undefined;
  }

  const activities = ctx.of("activities");
  const files = ctx.of("ai-files");

  if (
    !activities.manages ||
    files.mode !== "managed" ||
    !recordingsOn(activities)
  ) {
    return undefined;
  }

  const r = (column: string): string => activities.col("recordings", column);
  const l = (column: string): string => activities.col("links", column);
  const f = (column: string): string => files.col("files", column);
  const recordings = activities.table("recordings");
  const links = activities.table("links");
  const fileTable = files.table("files");

  const restricted = `not exists (
        select 1 from ${links} s
        where s.${l("activity")} = x.${r("activity")}
          and ${ctx.fn("is_subject_restricted")}(x.${r("tenant")}::text, s.${l("subjectType")}, s.${l("subjectId")}::text)
      )`;

  return step(
    ctx,
    "recordings",
    `with doomed as (
      select x.${r("file")} as file from ${recordings} x
      where ${expiredSql(ctx, "recordings", { at: `x.${r("createdAt")}`, tenant: `x.${r("tenant")}` })}
      and ${restricted}
      limit v_batch
    ), gone as (
      delete from ${fileTable} d using doomed where d.${f("id")} = doomed.file
      returning d.${f("bucket")} as bucket, d.${f("path")} as path
    )
    select count(*), coalesce(jsonb_agg(jsonb_build_object('bucket', gone.bucket, 'path', gone.path)), '[]'::jsonb)
    into v_count, v_gone from gone;
    v_objects := v_objects || v_gone;`,
  );
}

/** Data enrichment providers returned (`enrichment`), from when it was fetched. */
function enrichmentsStep(ctx: BlockSqlContext): LimitStep | undefined {
  if (!ctx.installed("enrichment") || !ctx.installed("contacts")) {
    return undefined;
  }

  const enrichment = ctx.of("enrichment");

  if (!enrichment.manages || !enrichment.hasTable("enrichments")) {
    return undefined;
  }

  const contacts = ctx.of("contacts");
  const t = enrichment.table("enrichments");
  const e = (column: string): string => enrichment.col("enrichments", column);
  const company = sqlString(contacts.naming.rename("company"));
  const person = sqlString(contacts.naming.rename("person"));

  const restricted = `not ${ctx.fn("is_subject_restricted")}(x.${e("tenant")}::text, case when x.${e("person")} is not null then ${person} else ${company} end, coalesce(x.${e("person")}, x.${e("company")})::text)`;

  return step(
    ctx,
    "enrichments",
    `with doomed as (
      select x.${e("id")} from ${t} x
      where ${expiredSql(ctx, "enrichments", { at: `x.${e("fetchedAt")}`, tenant: `x.${e("tenant")}` })}
      and ${restricted}
      limit v_batch
    )
    delete from ${t} d using doomed where d.${e("id")} = doomed.${e("id")};
    get diagnostics v_count = row_count;`,
  );
}

function steps(ctx: BlockSqlContext): readonly LimitStep[] {
  return [
    applicationsStep(ctx),
    mailTrackingStep(ctx),
    recordingsStep(ctx),
    enrichmentsStep(ctx),
  ].filter((entry): entry is LimitStep => entry !== undefined);
}

/**
 * `purge_expired_records(batch)`: storage limitation (GDPR Art. 5(1)(e)) for
 * the personal data other modules keep with no purge of their own. Each kind
 * (`applications`, `mail_tracking`, `recordings`, `enrichments`) is purged only
 * when its module is installed, and only for tenants a retention policy covers:
 * without a policy nothing goes. A legal hold on the kind, or a restriction of
 * processing on the record a row names, keeps the row.
 */
export function limitsSql(ctx: BlockSqlContext): string {
  const fn = ctx.fn("purge_expired_records");
  const list = steps(ctx);

  const declares =
    list.length === 0
      ? ""
      : `
  v_batch integer := greatest(1, least(coalesce(purge_expired_records.batch, 1000), 10000));
  v_floor interval;
  v_count bigint := 0;${list.some((entry) => entry.kind === "recordings") ? "\n  v_gone jsonb;" : ""}`;

  return `
-- Deletes the rows of the storage limitation kinds whose retention policy has
-- run out (service role): rejected and withdrawn job applications, mail opens
-- and clicks, call recordings and enrichment data, each only when its module is
-- installed. At most batch rows per kind and call. A legal hold on the kind or a
-- restriction of processing on the row's record keeps it. Returns { kind: rows,
-- objects: [{ bucket, path }] }, the Storage objects of deleted recordings for
-- the caller to remove.
create or replace function ${fn}(batch integer default 1000)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare${declares}
  v_objects jsonb := '[]'::jsonb;
  v_done jsonb := '{}'::jsonb;
begin
  if not (${SERVICE_CALLER}) then
    ${fail("DATA_PURGE_FORBIDDEN", "Only the service role purges expired records")}
  end if;${list.map((entry) => entry.sql).join("")}
  return v_done || jsonb_build_object('objects', v_objects);
end;
$$;
revoke execute on function ${fn}(integer) from public, anon, authenticated;
grant execute on function ${fn}(integer) to service_role;
`;
}
