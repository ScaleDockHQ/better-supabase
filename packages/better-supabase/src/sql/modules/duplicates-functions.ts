import type { BlockSqlContext } from "../context.ts";
import type { DuplicateRule } from "./duplicates-rules.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import { requireRow } from "../record-guard.ts";
import {
  conflict,
  fail,
  pageSize,
  SERVICE_CALLER,
  userGrant,
} from "../shared.ts";
import { subjectMergeHandler, subjectTableKey } from "../subject-merge-sql.ts";
import {
  qualifiedTable,
  subjectIdMatches,
  subjectReadable,
  subjectsOption,
} from "../subjects.ts";
import { MATCH_KINDS, RULE_KEYS, duplicateRule } from "./duplicates-rules.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The functions of the `duplicates` module. */
export function duplicateFunctions(ctx: BlockSqlContext): string {
  const candidates = ctx.table("candidates");
  const merges = ctx.table("merges");
  const c = (column: string): string => ctx.col("candidates", column);
  const m = (column: string): string => ctx.col("merges", column);
  const fn = (name: string): string => ctx.fn(name);
  const idType = ctx.idType;
  const permissions = moduleOperations("duplicates");
  const read = ctx.permission("read", permissions.read);
  const manage = ctx.permission("manage", permissions.manage);
  const mergeKey = ctx.permission("merge", permissions.merge);

  const subjects = subjectsOption(ctx, RULE_KEYS);

  const rules = subjects.map(([type, subject]) =>
    duplicateRule(ctx.instance, type, subject),
  );

  const typeList = subjects.map(([type]) => sqlString(type)).join(", ");

  const typeGuard = (type: string): string => `
  if ${type} is null or ${type} not in (${typeList || "null"}) then
    ${fail("DUPLICATE_SUBJECT_UNSUPPORTED", "this record type isn't set up for duplicate detection", "22023")}
  end if;`;

  const readable = (type: string, id: string, tenant: string): string =>
    subjectReadable(ctx, subjects, { type, id, tenant });

  const forbidden = (message: string): string =>
    fail("DUPLICATE_FORBIDDEN", message);

  const notFound = (message: string): string =>
    fail("DUPLICATE_RECORD_NOT_FOUND", message, "P0002");

  const tenantColumn = (rule: DuplicateRule): string =>
    `s.${sqlIdent(rule.subject.tenant === false ? "" : (rule.subject.tenant ?? ctx.naming.rename("organization_id")))}`;

  const tenantIs = (rule: DuplicateRule, tenant: string): string =>
    ctx.scope.eq(tenantColumn(rule), tenant);

  const idColumn = (rule: DuplicateRule): string =>
    sqlIdent(rule.subject.id ?? "id");

  const table = (rule: DuplicateRule): string =>
    qualifiedTable(rule.subject.table);

  const candidateJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${c("id")}, 'organizationId', ${row}.${c("tenant")}, 'subjectType', ${row}.${c("subjectType")}, 'recordA', ${row}.${c("recordA")}, 'recordB', ${row}.${c("recordB")}, 'reasons', to_jsonb(${row}.${c("reasons")}), 'status', ${row}.${c("status")}, 'decidedBy', ${row}.${c("decidedBy")}, 'decidedAt', ${row}.${c("decidedAt")}, 'createdAt', ${row}.${c("createdAt")})`;

  const mergeJson = (row: string, snapshot: string): string =>
    `jsonb_build_object('id', ${row}.${m("id")}, 'organizationId', ${row}.${m("tenant")}, 'subjectType', ${row}.${m("subjectType")}, 'survivorId', ${row}.${m("survivor")}, 'mergedId', ${row}.${m("merged")}, 'snapshot', ${snapshot}, 'mergedBy', ${row}.${m("mergedBy")}, 'mergedAt', ${row}.${m("mergedAt")})`;

  // The pairs of one match key, as an insert that counts what it adds.
  const scanKey = (
    rule: DuplicateRule,
    column: string,
    kind: keyof typeof MATCH_KINDS,
  ): string => {
    const { expr, minimum } = MATCH_KINDS[kind];
    const value = expr(`s.${sqlIdent(column)}`);

    return `
      with norm as materialized (
        select s.${idColumn(rule)}::text as id, ${value} as v
        from ${table(rule)} s
        where ${tenantIs(rule, "scan_duplicates.tenant")}
          and s.${sqlIdent(column)} is not null
          and not exists (
            select 1 from ${merges} x
            where x.${m("tenant")} = scan_duplicates.tenant and x.${m("subjectType")} = ${sqlString(rule.type)}
              and x.${m("merged")} = s.${idColumn(rule)}::text
          )
      ), pairs as (
        select a.id as record_a, b.id as record_b
        from norm a join norm b on a.v = b.v and a.id < b.id
        where length(a.v) >= ${String(minimum)}
        order by a.id, b.id
        limit v_max
      ), added as (
        insert into ${candidates} as x (${c("tenant")}, ${c("subjectType")}, ${c("recordA")}, ${c("recordB")}, ${c("reasons")})
        select scan_duplicates.tenant, ${sqlString(rule.type)}, p.record_a, p.record_b, array[${sqlString(column)}]
        from pairs p
        on conflict (${c("tenant")}, ${c("subjectType")}, ${c("recordA")}, ${c("recordB")}) do update
          set ${c("reasons")} = (select array_agg(distinct r order by r) from unnest(x.${c("reasons")} || excluded.${c("reasons")}) r)
          where x.${c("status")} = 'open' and not (excluded.${c("reasons")} <@ x.${c("reasons")})
        returning 1
      )
      select count(*) into v_added from added;
      v_total := v_total + v_added;`;
  };

  const scanType = (rule: DuplicateRule): string =>
    rule.match.length === 0
      ? ""
      : `
    if v_type = ${sqlString(rule.type)} then${rule.match.map((key) => scanKey(rule, key.column, key.kind)).join("")}
    end if;`;

  const candidateRecord = (payload: string, summary: string): string =>
    ctx.record({
      type: "duplicate_candidate.rejected",
      payload,
      subject: `'duplicate-candidates/' || v_row.${c("id")}::text`,
      tenant: `v_row.${c("tenant")}`,
      audit: {
        category: "data",
        targetType: "duplicate_candidate",
        recordId: `v_row.${c("id")}::text`,
        summary,
      },
    });

  // A merge writes two events: the audit row, and the record that changed. The
  // record's event carries the audit entry.
  const mergeRecord = (
    type: "duplicate_merge.created" | "subject.merged",
    payload: string,
    summary: string,
  ): string =>
    ctx.record({
      type,
      payload,
      subject: `'duplicate-merges/' || v_merge.${m("id")}::text`,
      tenant: `v_merge.${m("tenant")}`,
      audit:
        type === "subject.merged"
          ? {
              category: "data",
              targetType: "duplicate_merge",
              recordId: `v_merge.${m("id")}::text`,
              summary,
            }
          : false,
    });

  // Moves one type's references to the survivor and drops the other record.
  const mergeType = (rule: DuplicateRule): string => {
    const keepId = `(select s.${idColumn(rule)} from ${table(rule)} s where ${subjectIdMatches(rule.subject, "merge_duplicates.keep")})`;
    const dropId = `(select s.${idColumn(rule)} from ${table(rule)} s where ${subjectIdMatches(rule.subject, "merge_duplicates.drop")})`;

    const fills = rule.fill.map(
      (column) =>
        `${sqlIdent(column)} = coalesce(s.${sqlIdent(column)}, (select s.${sqlIdent(column)} from ${table(rule)} s where ${subjectIdMatches(rule.subject, "merge_duplicates.drop")}))`,
    );

    const fill =
      fills.length === 0
        ? ""
        : `
    update ${table(rule)} s set ${fills.join(", ")}
    where ${subjectIdMatches(rule.subject, "merge_duplicates.keep")};`;

    const references = rule.references
      .map(
        (ref) =>
          `
    update ${ref.table} r set ${sqlIdent(ref.column)} = ${keepId}
    where r.${sqlIdent(ref.column)} = ${dropId};`,
      )
      .join("");

    const remove =
      rule.drop === "delete"
        ? `
    delete from ${table(rule)} s where ${subjectIdMatches(rule.subject, "merge_duplicates.drop")};`
        : "";

    return `
  if merge_duplicates.subject_type = ${sqlString(rule.type)} then
    select to_jsonb(s) into v_snapshot from ${table(rule)} s
      where ${subjectIdMatches(rule.subject, "merge_duplicates.drop")} and ${tenantIs(rule, "merge_duplicates.tenant")} for update;
    if v_snapshot is null then
      ${notFound("the record to merge away doesn't exist")}
    end if;
    ${requireRow(
      `perform 1 from ${table(rule)} s
      where ${subjectIdMatches(rule.subject, "merge_duplicates.keep")} and ${tenantIs(rule, "merge_duplicates.tenant")} for update;`,
      notFound("the record to keep doesn't exist"),
      4,
    )}${fill}${references}
    perform better_supabase.merge_subject_refs(${sqlString(subjectTableKey(rule.subject.table))}, merge_duplicates.keep, merge_duplicates.drop);${remove}
  end if;`;
  };

  const handler = subjectMergeHandler(
    ctx,
    subjects,
    `-- A merge elsewhere folds drop into keep: pairs that name drop are stale, and
    -- redirects that pointed at drop now point at keep.
    update ${candidates} x set ${c("status")} = 'stale'
    where x.${c("subjectType")} = v_type and x.${c("status")} = 'open'
      and (x.${c("recordA")} = v_drop or x.${c("recordB")} = v_drop);
    update ${merges} x set ${m("survivor")} = v_keep
    where x.${m("subjectType")} = v_type and x.${m("survivor")} = v_drop;`,
  );

  return `${handler}
-- Finds records of one type (all types when subject_type is null) that agree on
-- a match key and queues each pair once. A pair already decided stays decided.
-- max_pairs caps the pairs one key adds in one call (default 1000). Returns
-- how many candidates it added or widened.
create or replace function ${fn("scan_duplicates")}(tenant ${idType}, subject_type text default null, max_pairs integer default 1000)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_type text;
  v_max integer := least(greatest(coalesce(scan_duplicates.max_pairs, 1000), 1), 10000);
  v_added integer := 0;
  v_total integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    ${fail("ACTOR_READ_ONLY", "This session is read-only")}
  end if;
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", "scan_duplicates.tenant", manage)}) then
    ${forbidden("not allowed to scan for duplicates")}
  end if;
  if scan_duplicates.subject_type is not null then${typeGuard("scan_duplicates.subject_type")}
  end if;
  for v_type in select t from unnest(array[${typeList}]::text[]) t where scan_duplicates.subject_type is null or t = scan_duplicates.subject_type loop${rules.map(scanType).join("")}
  end loop;
  return jsonb_build_object('added', v_total);
end;
$$;
${userGrant(`${fn("scan_duplicates")}(${idType}, text, integer)`)}

-- The candidate pairs of an organization, newest first, where the caller can
-- read both records, a page at a time. status defaults to open. cursor is the
-- previous page's nextCursor; nextCursor is null on the last page (ADR 1357).
create or replace function ${fn("list_duplicate_candidates")}(tenant ${idType}, subject_type text default null, status text default 'open', page_size integer default 50, cursor text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_size integer := ${pageSize("list_duplicate_candidates.page_size", 50, 200)};
  v_after_at timestamptz;
  v_after_id uuid;
  v_items jsonb;
  v_count integer;
begin
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", "list_duplicate_candidates.tenant", read)}) then
    ${forbidden("not allowed to read duplicate candidates")}
  end if;
  if nullif(list_duplicate_candidates.cursor, '') is not null then
    begin
      v_after_at := split_part(list_duplicate_candidates.cursor, '|', 1)::timestamptz;
      v_after_id := split_part(list_duplicate_candidates.cursor, '|', 2)::uuid;
    exception when others then
      ${fail("DUPLICATE_CURSOR_INVALID", "cursor is not a nextCursor of list_duplicate_candidates", "22023")}
    end;
  end if;
  select coalesce(jsonb_agg(${candidateJson("x")} order by x.${c("createdAt")} desc, x.${c("id")} desc), '[]'::jsonb), count(*)
  into v_items, v_count
  from (
    select * from ${candidates} y
    where y.${c("tenant")} = list_duplicate_candidates.tenant
      and (list_duplicate_candidates.subject_type is null or y.${c("subjectType")} = list_duplicate_candidates.subject_type)
      and y.${c("status")} = coalesce(list_duplicate_candidates.status, 'open')
      and (v_after_at is null or (y.${c("createdAt")}, y.${c("id")}) < (v_after_at, v_after_id))
      and (${SERVICE_CALLER} or (${readable(`y.${c("subjectType")}`, `y.${c("recordA")}`, "list_duplicate_candidates.tenant")} and ${readable(`y.${c("subjectType")}`, `y.${c("recordB")}`, "list_duplicate_candidates.tenant")}))
    order by y.${c("createdAt")} desc, y.${c("id")} desc
    limit v_size
  ) x;
  return jsonb_build_object(
    'items', v_items,
    'nextCursor', case when v_count = v_size
      then (v_items -> -1 ->> 'createdAt') || '|' || (v_items -> -1 ->> 'id')
      else null end);
end;
$$;
${userGrant(`${fn("list_duplicate_candidates")}(${idType}, text, text, integer, text)`)}

-- Marks an open candidate as not a duplicate. A later scan does not queue it again.
create or replace function ${fn("dismiss_duplicate")}(candidate_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${candidates}%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    ${fail("ACTOR_READ_ONLY", "This session is read-only")}
  end if;
  select * into v_row from ${candidates} x where x.${c("id")} = dismiss_duplicate.candidate_id for update;
  if not found or not (${SERVICE_CALLER} or ${ctx.can("tenant", `v_row.${c("tenant")}`, read)}) then
    ${fail("DUPLICATE_CANDIDATE_NOT_FOUND", "duplicate candidate not found", "P0002")}
  end if;
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", `v_row.${c("tenant")}`, manage)}) then
    ${forbidden("not allowed to dismiss duplicate candidates")}
  end if;
  if v_row.${c("status")} <> 'open' then
    ${conflict("DUPLICATE_CANDIDATE_CLOSED", "the candidate was already decided or is stale")}
  end if;
  update ${candidates} x set ${c("status")} = 'rejected', ${c("decidedBy")} = auth.uid(), ${c("decidedAt")} = now()
  where x.${c("id")} = v_row.${c("id")} returning * into v_row;
  ${candidateRecord(
    `jsonb_build_object('organizationId', v_row.${c("tenant")}, 'subjectType', v_row.${c("subjectType")}, 'subjectId', v_row.${c("recordA")}, 'candidateId', v_row.${c("id")}, 'otherId', v_row.${c("recordB")})`,
    `'dismissed the duplicate candidate ' || v_row.${c("recordA")} || ' and ' || v_row.${c("recordB")}`,
  )}
  return ${candidateJson("v_row")};
end;
$$;
${userGrant(`${fn("dismiss_duplicate")}(uuid)`)}

-- Folds record drop into record keep in one transaction: fill columns, the
-- declared references and every installed module's rows (comments, attachments,
-- tags and the rest) move to keep, the merge is recorded with a snapshot of drop,
-- and drop is deleted unless the type sets drop to keep.
create or replace function ${fn("merge_duplicates")}(tenant ${idType}, subject_type text, keep text, drop text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_snapshot jsonb;
  v_merge ${merges}%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    ${fail("ACTOR_READ_ONLY", "This session is read-only")}
  end if;${typeGuard("merge_duplicates.subject_type")}
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", "merge_duplicates.tenant", mergeKey)}) then
    ${forbidden("not allowed to merge records")}
  end if;
  if merge_duplicates.keep = merge_duplicates.drop then
    ${fail("DUPLICATE_MERGE_INVALID", "keep and drop must be different records", "22023")}
  end if;
  if exists (
    select 1 from ${merges} x
    where x.${m("tenant")} = merge_duplicates.tenant and x.${m("subjectType")} = merge_duplicates.subject_type
      and x.${m("merged")} in (merge_duplicates.keep, merge_duplicates.drop)
  ) then
    ${conflict("DUPLICATE_ALREADY_MERGED", "one of the records was already merged into another")}
  end if;
  if not (${SERVICE_CALLER} or (${readable("merge_duplicates.subject_type", "merge_duplicates.keep", "merge_duplicates.tenant")} and ${readable("merge_duplicates.subject_type", "merge_duplicates.drop", "merge_duplicates.tenant")})) then
    ${forbidden("not allowed to merge these records")}
  end if;
  ${ctx.hook("before_duplicate_merge_create", [
    [idType, "merge_duplicates.tenant"],
    ["text", "merge_duplicates.subject_type"],
    ["text", "merge_duplicates.keep"],
    ["text", "merge_duplicates.drop"],
  ])}${rules.map(mergeType).join("")}
  insert into ${merges} (${m("tenant")}, ${m("subjectType")}, ${m("survivor")}, ${m("merged")}, ${m("snapshot")})
  values (merge_duplicates.tenant, merge_duplicates.subject_type, merge_duplicates.keep, merge_duplicates.drop, v_snapshot)
  returning * into v_merge;
  update ${candidates} x set ${c("status")} = 'merged', ${c("decidedBy")} = auth.uid(), ${c("decidedAt")} = now()
  where x.${c("tenant")} = merge_duplicates.tenant and x.${c("subjectType")} = merge_duplicates.subject_type
    and x.${c("recordA")} = least(merge_duplicates.keep, merge_duplicates.drop)
    and x.${c("recordB")} = greatest(merge_duplicates.keep, merge_duplicates.drop)
    and x.${c("status")} in ('open', 'stale');
  ${mergeRecord(
    "duplicate_merge.created",
    `jsonb_build_object('organizationId', v_merge.${m("tenant")}, 'subjectType', v_merge.${m("subjectType")}, 'subjectId', v_merge.${m("survivor")}, 'mergedId', v_merge.${m("merged")}, 'mergeId', v_merge.${m("id")})`,
    `'merged ' || v_merge.${m("subjectType")} || ' ' || v_merge.${m("merged")} || ' into ' || v_merge.${m("survivor")}`,
  )}
  ${mergeRecord(
    "subject.merged",
    `jsonb_build_object('organizationId', v_merge.${m("tenant")}, 'subjectType', v_merge.${m("subjectType")}, 'subjectId', v_merge.${m("survivor")}, 'mergedId', v_merge.${m("merged")}, 'mergeId', v_merge.${m("id")})`,
    `'merged ' || v_merge.${m("subjectType")} || ' ' || v_merge.${m("merged")} || ' into ' || v_merge.${m("survivor")}`,
  )}
  ${ctx.hook("after_duplicate_merge_create", [["uuid", `v_merge.${m("id")}`]])}
  return ${mergeJson("v_merge", `v_merge.${m("snapshot")}`)};
end;
$$;
${userGrant(`${fn("merge_duplicates")}(${idType}, text, text, text)`)}

-- Merges an open candidate: keep is one of its two records, the other is
-- folded into it.
create or replace function ${fn("merge_duplicate_candidate")}(candidate_id uuid, keep text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${candidates}%rowtype;
begin
  select * into v_row from ${candidates} x where x.${c("id")} = merge_duplicate_candidate.candidate_id for update;
  if not found or not (${SERVICE_CALLER} or ${ctx.can("tenant", `v_row.${c("tenant")}`, read)}) then
    ${fail("DUPLICATE_CANDIDATE_NOT_FOUND", "duplicate candidate not found", "P0002")}
  end if;
  if v_row.${c("status")} <> 'open' then
    ${conflict("DUPLICATE_CANDIDATE_CLOSED", "the candidate was already decided or is stale")}
  end if;
  if merge_duplicate_candidate.keep not in (v_row.${c("recordA")}, v_row.${c("recordB")}) then
    ${fail("DUPLICATE_MERGE_INVALID", "keep must be one of the candidate's two records", "22023")}
  end if;
  return ${fn("merge_duplicates")}(
    v_row.${c("tenant")}, v_row.${c("subjectType")}, merge_duplicate_candidate.keep,
    case when merge_duplicate_candidate.keep = v_row.${c("recordA")} then v_row.${c("recordB")} else v_row.${c("recordA")} end
  );
end;
$$;
${userGrant(`${fn("merge_duplicate_candidate")}(uuid, text)`)}

-- Follows a merged id to the record that survived, through any number of
-- merges. An id that was never merged answers as itself.
create or replace function ${fn("resolve_merged_record")}(tenant ${idType}, subject_type text, subject_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_id text := resolve_merged_record.subject_id;
  v_next text;
  v_hops integer := 0;
begin
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", "resolve_merged_record.tenant", read)}) then
    ${forbidden("not allowed to read merges")}
  end if;
  loop
    select x.${m("survivor")} into v_next from ${merges} x
    where x.${m("tenant")} = resolve_merged_record.tenant
      and x.${m("subjectType")} = resolve_merged_record.subject_type and x.${m("merged")} = v_id;
    exit when v_next is null or v_hops >= 20;
    v_id := v_next;
    v_hops := v_hops + 1;
  end loop;
  return jsonb_build_object('subjectType', resolve_merged_record.subject_type, 'subjectId', v_id, 'merged', v_hops > 0, 'requestedId', resolve_merged_record.subject_id);
end;
$$;
${userGrant(`${fn("resolve_merged_record")}(${idType}, text, text)`)}

-- The merges of an organization, newest first, a page at a time. The snapshot
-- of the merged record shows only to a caller who may merge. cursor is the
-- previous page's nextCursor; nextCursor is null on the last page (ADR 1357).
create or replace function ${fn("list_duplicate_merges")}(tenant ${idType}, subject_type text default null, page_size integer default 50, cursor text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_may boolean;
  v_size integer := ${pageSize("list_duplicate_merges.page_size", 50, 200)};
  v_after_at timestamptz;
  v_after_id uuid;
  v_items jsonb;
  v_count integer;
begin
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", "list_duplicate_merges.tenant", read)}) then
    ${forbidden("not allowed to read merges")}
  end if;
  if nullif(list_duplicate_merges.cursor, '') is not null then
    begin
      v_after_at := split_part(list_duplicate_merges.cursor, '|', 1)::timestamptz;
      v_after_id := split_part(list_duplicate_merges.cursor, '|', 2)::uuid;
    exception when others then
      ${fail("DUPLICATE_CURSOR_INVALID", "cursor is not a nextCursor of list_duplicate_merges", "22023")}
    end;
  end if;
  v_may := ${SERVICE_CALLER} or ${ctx.can("tenant", "list_duplicate_merges.tenant", mergeKey)};
  select coalesce(jsonb_agg(${mergeJson("x", `case when v_may then x.${m("snapshot")} end`)} order by x.${m("mergedAt")} desc, x.${m("id")} desc), '[]'::jsonb), count(*)
  into v_items, v_count
  from (
    select * from ${merges} y
    where y.${m("tenant")} = list_duplicate_merges.tenant
      and (list_duplicate_merges.subject_type is null or y.${m("subjectType")} = list_duplicate_merges.subject_type)
      and (v_after_at is null or (y.${m("mergedAt")}, y.${m("id")}) < (v_after_at, v_after_id))
    order by y.${m("mergedAt")} desc, y.${m("id")} desc
    limit v_size
  ) x;
  return jsonb_build_object(
    'items', v_items,
    'nextCursor', case when v_count = v_size
      then (v_items -> -1 ->> 'mergedAt') || '|' || (v_items -> -1 ->> 'id')
      else null end);
end;
$$;
${userGrant(`${fn("list_duplicate_merges")}(${idType}, text, integer, text)`)}
`;
}
