import type { BlockSqlContext } from "../context.ts";

import {
  activeMembership,
  fail,
  SERVICE_CALLER,
  userGrant,
} from "../shared.ts";
import { subjectInTenant } from "../subject-check-sql.ts";
import { moduleOperations } from "./permissions-model.ts";
import {
  holderTypes,
  qualificationLevels,
  recordRequirements,
  sqlList,
} from "./qualifications-shared.ts";

/** The most holders one `check_qualification_requirements` call checks. */
const MAX_HOLDERS = 500;

/**
 * `check_qualification_requirements`, with `options.records`: what each of a
 * list of holders lacks for the requirements of one record, such as a task.
 */
export function qualificationRecordFunctions(ctx: BlockSqlContext): string {
  if (!recordRequirements(ctx)) {
    return "";
  }

  const types = ctx.table("types");
  const requirements = ctx.table("requirements");
  const holdings = ctx.table("qualifications");
  const t = (column: string): string => ctx.col("types", column);
  const r = (column: string): string => ctx.col("requirements", column);
  const q = (column: string): string => ctx.col("qualifications", column);
  const fn = ctx.fn("check_qualification_requirements");
  const read = ctx.permission("read", moduleOperations("qualifications").read);
  const members = ctx.of("memberships");
  const m = (column: string): string => members.col("memberships", column);
  const levels = qualificationLevels(ctx);
  const name = "check_qualification_requirements";
  const tenant = `${name}.tenant`;
  const type = `${name}.subject_type`;
  const id = `${name}.subject_id`;

  const invalid = (message: string): string =>
    fail("QUALIFICATION_INVALID", message, "22023");

  const minLevel = levels ? `rq.${r("minLevel")}` : "null::integer";
  const level = levels ? `x.${q("level")}` : "null::integer";

  const belowLevel = levels
    ? `
        when rq.min_level is not null and coalesce(h.level, 0) < rq.min_level then 'below_level'`
    : "";

  return `
-- What each holder in holder_ids lacks for the requirements of one record
-- (target type record, <subject type>:<id>), such as a task, on on_date:
-- [{ holderId, qualified, missing: [{ qualificationTypeId, typeKey, typeName,
-- status (missing, expired or below_level), requiredLevel, level, expiresOn }] }]
-- in the order of holder_ids. A record without requirements qualifies
-- everyone. Members of the organization who can read the record may call it.
create or replace function ${fn}(tenant ${ctx.idType}, subject_type text, subject_id text, holder_type text default 'member', holder_ids text[] default null, on_date date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_on date := coalesce(${name}.on_date, current_date);
  v_result jsonb;
begin
  if not (${SERVICE_CALLER} or ${ctx.can("tenant", tenant, read)} or exists (select 1 from ${members.table("memberships")} mm where mm.${m("tenant")} = ${tenant} and mm.${m("user")} = (select auth.uid())${activeMembership(members, "mm")})) then
    ${fail("QUALIFICATION_FORBIDDEN", "not allowed to read qualifications")}
  end if;
  if ${type} is null or ${id} is null or not (${SERVICE_CALLER} or ${subjectInTenant(ctx, type, id, tenant)}) then
    ${invalid("the record isn't in this organization")}
  end if;
  if ${name}.holder_type is null or ${name}.holder_type not in ${sqlList(holderTypes(ctx))} then
    ${invalid(`holder_type is one of ${holderTypes(ctx).join(", ")}`)}
  end if;
  if coalesce(cardinality(${name}.holder_ids), 0) not between 1 and ${MAX_HOLDERS} then
    ${invalid(`holder_ids takes 1 to ${MAX_HOLDERS} holders`)}
  end if;
  with required as materialized (
    select y.${t("id")} as type_id, y.${t("key")} as type_key, y.${t("name")} as type_name, ${minLevel} as min_level
    from ${requirements} rq
    join ${types} y on y.${t("id")} = rq.${r("type")}
    where rq.${r("tenant")} = ${tenant}
      and rq.${r("targetType")} = 'record'
      and rq.${r("targetValue")} = ${type} || ':' || ${id}
      and y.${t("archivedAt")} is null
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'holderId', c.holder_id,
    'qualified', g.missing is null,
    'missing', coalesce(g.missing, '[]'::jsonb)
  ) order by c.ord), '[]'::jsonb)
  into v_result
  from unnest(${name}.holder_ids) with ordinality c (holder_id, ord)
  cross join lateral (
    select jsonb_agg(jsonb_build_object(
      'qualificationTypeId', s.type_id,
      'typeKey', s.type_key,
      'typeName', s.type_name,
      'status', s.status,
      'requiredLevel', s.min_level,
      'level', s.level,
      'expiresOn', s.expires_on
    ) order by s.type_name, s.type_key) as missing
    from (
      select rq.type_id, rq.type_key, rq.type_name, rq.min_level, h.level, h.expires_on, case
        when h.valid is null then 'missing'
        when not h.valid and h.expires_on is not null and h.expires_on < v_on then 'expired'
        when not h.valid then 'missing'${belowLevel}
      end as status
      from required rq
      left join lateral (
        select ${level} as level, x.${q("expiresOn")} as expires_on,
          (x.${q("grantedOn")} <= v_on and (x.${q("expiresOn")} is null or x.${q("expiresOn")} >= v_on)) as valid
        from ${holdings} x
        where x.${q("tenant")} = ${tenant} and x.${q("type")} = rq.type_id
          and x.${q("holderType")} = ${name}.holder_type and x.${q("holderId")} = c.holder_id
          and (x.${q("revokedAt")} is null or x.${q("revokedAt")}::date > v_on)
        order by 3 desc, 1 desc nulls last, x.${q("expiresOn")} desc nulls first
        limit 1
      ) h on true
    ) s
    where s.status is not null
  ) g;
  return v_result;
end;
$$;
${userGrant(`${fn}(${ctx.idType}, text, text, text, text[], date)`)}
`;
}
