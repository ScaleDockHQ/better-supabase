import type { BlockSqlContext } from "../context.ts";
import type { ImportTargetContribution } from "../contributions.ts";

import { sqlString } from "../../core/template.ts";
import { fail, serviceGrant } from "../shared.ts";
import {
  castOrNull,
  importOwnerSql,
  ownerMemberships,
} from "./imports-batch-targets.ts";

/** An import target names its functions as `schema.function`, without quotes. */
const plain = (qualified: string): string => qualified.replaceAll('"', "");

/**
 * The import target of the `activity` entity (ADR 0141). A new activity goes
 * through `log_activity` and one imported before through `update_activity`, so
 * the type, subject and lock checks and the events are the app's. The deal,
 * person and company refs become the activity's records, in that order, ahead
 * of `data.subjects`; the first is its main record.
 */
export function activityImportFunctions(ctx: BlockSqlContext): string {
  const fn = (name: string): string => ctx.fn(name);
  const t = ctx.table("activities");
  const e = (column: string): string => ctx.col("activities", column);

  const rename = (type: string): string =>
    sqlString(ctx.resolved.entityNaming.rename(type));

  const stamp = ctx.has("activities", "updatedAt")
    ? `x.${e("updatedAt")}`
    : `x.${e("createdAt")}`;

  const optional = (key: string, column: string, value: string): string =>
    ctx.has("activities", column) ? `, ${sqlString(key)}, ${value}` : "";

  const attrs = `jsonb_strip_nulls(jsonb_build_object('type', v_type, 'title', v_title, 'body', v_data ->> 'body', 'outcome', nullif(v_data ->> 'outcome', ''), 'ownerId', v_owner, 'dueAt', ${castOrNull("v_data ->> 'dueAt'", "timestamptz")}, 'doneAt', v_done${optional("durationSeconds", "durationSeconds", castOrNull("v_data ->> 'durationSeconds'", "integer"))}))`;

  return `
-- item.data is { type, title?, body?, outcome?, dueAt?, doneAt?, done?,
-- durationSeconds?, createdAt?, ownerId? or ownerEmail?, subjects? }, and the
-- deal, person and company refs name imported records. title defaults to the
-- type with the warning IMPORT_TITLE_FALLBACK; done true without doneAt marks it
-- done at dueAt, else now.
create or replace function ${fn("import_activity")}(run uuid, item jsonb, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${ctx.idType} := (import_activity.item ->> 'tenant')::${ctx.idType};
  v_data jsonb := import_activity.item -> 'data';
  v_resolved jsonb := coalesce(import_activity.item -> 'resolved', '{}'::jsonb);
  v_type text := nullif(lower(btrim(v_data ->> 'type')), '');
  v_title text := nullif(btrim(v_data ->> 'title'), '');
  v_done timestamptz := ${castOrNull("v_data ->> 'doneAt'", "timestamptz")};
  v_owner uuid;
  v_warnings jsonb := '[]'::jsonb;
  v_subjects jsonb;
  v_id uuid;
begin
  if jsonb_typeof(v_data) is distinct from 'object' or v_type is null then
    ${fail("IMPORT_ITEM_INVALID", "an activity needs a type", "22023")}
  end if;
  if v_title is null then
    v_title := initcap(replace(v_type, '_', ' '));
    v_warnings := v_warnings || jsonb_build_array(jsonb_build_object('code', 'IMPORT_TITLE_FALLBACK', 'message', 'the activity has no title; it is named after its type'));
  end if;
  if v_done is null and coalesce((v_data ->> 'done')::boolean, false) then
    v_done := coalesce(${castOrNull("v_data ->> 'dueAt'", "timestamptz")}, now());
  end if;${importOwnerSql(ownerMemberships(ctx), "v_data", "v_tenant", "v_owner")}
  v_subjects := coalesce((
    select jsonb_agg(x.subject order by x.n)
    from (
      select 1 as n, jsonb_build_object('type', ${rename("deal")}, 'id', coalesce(v_resolved ->> 'deal', v_data ->> 'dealId')) as subject
      where coalesce(v_resolved ->> 'deal', v_data ->> 'dealId') is not null
      union all
      select 2, jsonb_build_object('type', ${rename("person")}, 'id', coalesce(v_resolved ->> 'person', v_data ->> 'personId'))
      where coalesce(v_resolved ->> 'person', v_data ->> 'personId') is not null
      union all
      select 3, jsonb_build_object('type', ${rename("company")}, 'id', coalesce(v_resolved ->> 'company', v_data ->> 'companyId'))
      where coalesce(v_resolved ->> 'company', v_data ->> 'companyId') is not null
      union all
      select 3 + s.n::int, s.value
      from jsonb_array_elements(case when jsonb_typeof(v_data -> 'subjects') = 'array' then v_data -> 'subjects' else '[]'::jsonb end) with ordinality s(value, n)
    ) x
  ), '[]'::jsonb);
  if import_activity.subject_id is not null then
    select x.${e("id")} into v_id from ${t} x
    where x.${e("id")} = better_supabase.try_column_type(import_activity.subject_id, (null::${t}).${e("id")}) and x.${e("tenant")} = v_tenant;
  end if;
  if v_id is null then
    v_id := (${fn("log_activity")}(v_tenant, ${attrs}, v_subjects) ->> 'id')::uuid;
  else
    perform ${fn("update_activity")}(v_id, ${attrs} || jsonb_build_object('doneAt', v_done, 'outcome', nullif(v_data ->> 'outcome', '')), v_subjects);
  end if;
  if (${castOrNull("v_data ->> 'createdAt'", "timestamptz")}) is not null then
    update ${t} x set ${e("createdAt")} = (v_data ->> 'createdAt')::timestamptz
    where x.${e("id")} = v_id and x.${e("createdAt")} is distinct from (v_data ->> 'createdAt')::timestamptz;
  end if;
  return jsonb_build_object('subjectId', v_id, 'updatedAt', (select ${stamp} from ${t} x where x.${e("id")} = v_id), 'warnings', v_warnings);
end;
$$;
${serviceGrant(`${fn("import_activity")}(uuid, jsonb, text)`)}

create or replace function ${fn("activity_updated_at")}(subject_id text)
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  select ${stamp} from ${t} x
  where x.${e("id")} = better_supabase.try_column_type(activity_updated_at.subject_id, (null::${t}).${e("id")})
$$;
${serviceGrant(`${fn("activity_updated_at")}(text)`)}
`;
}

/** What `contributes.imports` adds for activities. */
export function activityImportTargets(
  own: BlockSqlContext,
): readonly ImportTargetContribution[] {
  if (own.mode === "custom") {
    return [];
  }

  return [
    {
      entity: "activity",
      dependsOn: ["party", "deal"],
      subjectType: "activity",
      write: plain(own.fn("import_activity")),
      updatedAt: plain(own.fn("activity_updated_at")),
      refs: { deal: "deal", person: "party", company: "party" },
    },
  ];
}
