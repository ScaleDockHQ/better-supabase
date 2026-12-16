import type { BlockSqlContext } from "../context.ts";

import { loadRecord } from "../record-guard.ts";
import { fail, SERVICE_CALLER, userGrant } from "../shared.ts";
import { hidden } from "./forms-archive.ts";
import { OPERATIONS } from "./permissions-model.ts";

/**
 * `form_results`: the survey results of a form's current version over the
 * submitted and accepted answers between `since` and `until`: how many
 * submissions, how many passed, the average score as a percentage, and one
 * entry per field.
 *
 * Choice fields (`option`, `bool`, `scale`, `nps`) count each value. A `multi`
 * field counts each chosen value, and a `matrix` field counts the chosen column
 * per row. Numeric fields (`number`, `integer`, `scale`, `nps`) add the
 * average, minimum and maximum. Text fields report only `responses`.
 */
export function formResultsFunction(ctx: BlockSqlContext): string {
  const forms = ctx.table("forms");
  const versions = ctx.table("versions");
  const submissions = ctx.table("submissions");
  const f = (column: string): string => ctx.col("forms", column);
  const v = (column: string): string => ctx.col("versions", column);
  const s = (column: string): string => ctx.col("submissions", column);
  const fn = (name: string): string => ctx.fn(name);
  const review = ctx.permission("review", OPERATIONS["forms.review"]);
  const read = ctx.permission("read", OPERATIONS["forms.read"]);
  const notFound = fail("FORM_NOT_FOUND", "form not found", "P0002");

  const scoring = ["score", "maxScore", "passed"].every((column) =>
    ctx.has("submissions", column),
  );

  const grade = scoring
    ? `, x.${s("score")} as score, x.${s("maxScore")} as max_score, x.${s("passed")} as passed`
    : ", null::numeric as score, null::numeric as max_score, null::boolean as passed";

  return `
-- The survey results of the form's current version over the submitted and
-- accepted answers between since and until: { submissions, passed,
-- averagePercent, fields: [{ key, label, type, responses, counts?, rows?,
-- average?, min?, max? }] }. Choice fields count each value, multi fields each
-- chosen value, matrix fields the chosen column per row, and numeric fields add
-- an average, a minimum and a maximum. Needs forms.review.
create or replace function ${fn("form_results")}(form_id uuid, since timestamptz default null, until timestamptz default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_form ${forms}%rowtype;
  v_result jsonb;
begin
  ${loadRecord(`select * into v_form from ${forms} x where x.${f("id")} = form_results.form_id;`, notFound, hidden(ctx, `v_form.${f("tenant")}`, ctx.can("tenant", `v_form.${f("tenant")}`, read), notFound))}
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", `v_form.${f("tenant")}`, review)}) then
    ${fail("FORM_FORBIDDEN", "not allowed to read this form's results")}
  end if;
  with sub as (
    select x.${s("answers")} as a${grade}
    from ${submissions} x
    where x.${s("form")} = form_results.form_id
      and x.${s("status")} in ('submitted', 'accepted')${ctx.has("submissions", "archivedAt") ? `\n      and x.${s("archivedAt")} is null` : ""}
      and (form_results.since is null or x.${s("submittedAt")} >= form_results.since)
      and (form_results.until is null or x.${s("submittedAt")} < form_results.until)
  ), fields as (
    select q.field, p.step_ord, q.field_ord
    from ${versions} x
    cross join lateral jsonb_array_elements(x.${v("definition")} -> 'steps') with ordinality as p(step, step_ord)
    cross join lateral jsonb_array_elements(p.step -> 'fields') with ordinality as q(field, field_ord)
    where x.${v("id")} = v_form.${f("currentVersion")}
  )
  select jsonb_build_object(
    'submissions', (select count(*) from sub),
    'passed', (select count(*) filter (where sub.passed) from sub),
    'averagePercent', (select round(avg(sub.score * 100.0 / nullif(sub.max_score, 0)), 1) from sub),
    'fields', coalesce((
      select jsonb_agg(jsonb_build_object('key', kt.k, 'label', f.field -> 'label', 'type', kt.t,
        'responses', (select count(*) from sub where sub.a -> kt.k is not null
          and sub.a -> kt.k not in ('null'::jsonb, '""'::jsonb, '[]'::jsonb, '{}'::jsonb)))
        || case
          when kt.t in ('option', 'bool', 'scale', 'nps') then jsonb_build_object('counts', (
            select coalesce(jsonb_object_agg(c.v, c.n), '{}'::jsonb)
            from (select sub.a ->> kt.k as v, count(*) as n from sub
              where jsonb_typeof(sub.a -> kt.k) in ('string', 'number', 'boolean') group by 1) c))
          when kt.t = 'multi' then jsonb_build_object('counts', (
            select coalesce(jsonb_object_agg(c.v, c.n), '{}'::jsonb)
            from (select e.value as v, count(*) as n from sub
              cross join lateral jsonb_array_elements_text(case when jsonb_typeof(sub.a -> kt.k) = 'array' then sub.a -> kt.k else '[]'::jsonb end) as e(value)
              group by 1) c))
          when kt.t = 'matrix' then jsonb_build_object('rows', (
            select coalesce(jsonb_object_agg(r.row_value, r.columns), '{}'::jsonb)
            from (select c.row_value, jsonb_object_agg(c.column_value, c.n) as columns
              from (select e.key as row_value, e.value as column_value, count(*) as n from sub
                cross join lateral jsonb_each_text(case when jsonb_typeof(sub.a -> kt.k) = 'object' then sub.a -> kt.k else '{}'::jsonb end) as e(key, value)
                group by 1, 2) c
              group by c.row_value) r))
          else '{}'::jsonb end
        || case when kt.t in ('number', 'integer', 'scale', 'nps') then (
          select jsonb_build_object('average', round(avg(z.n), 2), 'min', min(z.n), 'max', max(z.n))
          from (select (sub.a ->> kt.k)::numeric as n from sub where jsonb_typeof(sub.a -> kt.k) = 'number') z)
          else '{}'::jsonb end
        order by f.step_ord, f.field_ord)
      from fields f
      cross join lateral (select f.field ->> 'key' as k, f.field ->> 'type' as t) kt), '[]'::jsonb))
  into v_result;
  return v_result;
end;
$$;
${userGrant(`${fn("form_results")}(uuid, timestamptz, timestamptz)`)}
`;
}
