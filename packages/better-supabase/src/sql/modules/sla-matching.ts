import type { BlockSqlContext } from "../context.ts";
import type { automationRules } from "./sla-calendars.ts";

import { fail, userGrant } from "../shared.ts";
import { subjectInTenant, subjectTenant } from "../subject-check-sql.ts";

/**
 * The priority matrix lookup and the list of policies that fit a record.
 * `rules` is the automations module when installed, `service` the service role
 * check.
 */
export function matchingSql(
  ctx: BlockSqlContext,
  rules: ReturnType<typeof automationRules>,
  service: string,
): string {
  const fn = (name: string): string => ctx.fn(name);
  const t = (table: string): string => ctx.table(table);
  const p = (column: string): string => ctx.col("policies", column);
  const policyHas = (column: string): boolean => ctx.has("policies", column);

  return `${
    policyHas("priorityMatrix")
      ? `
-- The priority an impact and an urgency give in the priority matrix of the
-- record type's policy. The matrix counts only when exactly one active policy
-- of the type has one; otherwise, or for a pair the matrix doesn't list, null.
create or replace function ${fn("sla_priority_of")}(tenant ${ctx.idType}, subject_type text, impact text, urgency text)
returns text
language sql
stable
security invoker
set search_path = ''
as $$
  select case when count(*) = 1 then (array_agg(x.${p("priorityMatrix")} -> sla_priority_of.impact ->> sla_priority_of.urgency))[1] end
  from ${t("policies")} x
  where x.${p("tenant")} = sla_priority_of.tenant and x.${p("subjectType")} = sla_priority_of.subject_type${policyHas("archivedAt") ? ` and x.${p("archivedAt")} is null` : ""}
    and x.${p("priorityMatrix")} is not null
$$;
${userGrant(`${fn("sla_priority_of")}(${ctx.idType}, text, text, text)`)}
`
      : ""
  }
-- The active policies that fit a record at a priority, best first: the exact
-- priority before the one without, policies with criteria first, by name.
-- With options.autoLink "unique", start_sla_clocks links nothing while more
-- than one is listed; pass the chosen one as its policy argument.
create or replace function ${fn("sla_matching_policies")}(subject_type text, subject_id text, priority text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant text := ${subjectTenant(ctx, "sla_matching_policies.subject_type", "sla_matching_policies.subject_id")};
  v_candidate ${t("policies")};
  v_found jsonb := '[]'::jsonb;${policyHas("criteria") && rules !== undefined ? "\n  v_fields jsonb;\n  v_row jsonb;" : ""}
begin
  if v_tenant is null then
    ${fail("SLA_SUBJECT_INVALID", "unknown record", "P0002")}
  end if;
  if not (${service} or ${subjectInTenant(ctx, "sla_matching_policies.subject_type", "sla_matching_policies.subject_id", "v_tenant")}) then
    ${fail("SLA_FORBIDDEN", "not allowed to read the policies of this record")}
  end if;
  for v_candidate in
    select * from ${t("policies")} x
    where x.${p("tenant")} = better_supabase.try_column_type(v_tenant, (null::${t("policies")}).${p("tenant")}) and x.${p("subjectType")} = sla_matching_policies.subject_type${policyHas("archivedAt") ? ` and x.${p("archivedAt")} is null` : ""}
      and (x.${p("priority")} = sla_matching_policies.priority or x.${p("priority")} is null)
    order by x.${p("priority")} nulls last${policyHas("criteria") ? `, (x.${p("criteria")} is null)` : ""}, x.${p("name")}, x.${p("id")}
  loop${
    policyHas("criteria") && rules !== undefined
      ? `
    if v_candidate.${p("criteria")} is not null then
      if v_row is null then
        v_row := ${fn("sla_subject_row")}(sla_matching_policies.subject_type, sla_matching_policies.subject_id);
        v_fields := ${rules.fn("rule_field_map")}(sla_matching_policies.subject_type);
      end if;
      if not ${rules.fn("rule_matches")}(v_candidate.${p("criteria")}, coalesce(v_row, '{}'::jsonb), v_fields, 'UTC', now()) then
        continue;
      end if;
    end if;`
      : ""
  }
    v_found := v_found || jsonb_build_array(jsonb_build_object('id', v_candidate.${p("id")}, 'name', v_candidate.${p("name")}, 'priority', v_candidate.${p("priority")}));
  end loop;
  return v_found;
end;
$$;
${userGrant(`${fn("sla_matching_policies")}(text, text, text)`)}`;
}

/**
 * The attribute checks of `upsert_sla_policy`, between its permission check and
 * its write. `unsupported` lists the attributes the app's table can't keep.
 */
export function policyChecksSql(
  ctx: BlockSqlContext,
  rules: ReturnType<typeof automationRules>,
  unsupported: readonly string[],
): string {
  const t = (table: string): string => ctx.table(table);
  const p = (column: string): string => ctx.col("policies", column);
  const c = (column: string): string => ctx.col("calendars", column);
  const policyHas = (column: string): boolean => ctx.has("policies", column);

  return `${
    unsupported.length === 0
      ? ""
      : `
  if upsert_sla_policy.attrs ?| array[${unsupported.join(", ")}] then
    ${fail("SLA_POLICY_UNSUPPORTED", "this policies table doesn't keep every attribute passed", "0A000")}
  end if;`
  }
  ${
    policyHas("criteria")
      ? `if upsert_sla_policy.attrs ? 'criteria' and upsert_sla_policy.attrs -> 'criteria' <> 'null'::jsonb then${
          rules === undefined
            ? `
    ${fail("SLA_CRITERIA_UNSUPPORTED", "criteria need the automations block, which holds the rule fields", "0A000")}`
            : `
    v_type := coalesce(upsert_sla_policy.attrs ->> 'subjectType', (select x.${p("subjectType")} from ${t("policies")} x where x.${p("id")} = v_id and x.${p("tenant")} = upsert_sla_policy.tenant));
    v_fields := ${rules.fn("rule_field_map")}(v_type);
    if v_fields is null or v_fields = '{}'::jsonb then
      ${fail("SLA_FIELDS_MISSING", "no rule fields for this record type; sync them first", "22023")}
    end if;
    perform ${rules.fn("rule_check")}(upsert_sla_policy.attrs -> 'criteria', v_fields, 1);`
        }
  end if;
  `
      : ""
  }${
    policyHas("targets")
      ? `if upsert_sla_policy.attrs ? 'targets' and upsert_sla_policy.attrs -> 'targets' <> 'null'::jsonb and (
    jsonb_typeof(upsert_sla_policy.attrs -> 'targets') <> 'object'
    or exists (
      select 1 from jsonb_each(upsert_sla_policy.attrs -> 'targets') t
      where jsonb_typeof(t.value) <> 'object'
        or exists (
          select 1 from jsonb_each(t.value) m
          where m.key not in ('firstResponseMinutes', 'nextResponseMinutes', 'resolutionMinutes')
            or jsonb_typeof(m.value) <> 'number' or m.value::text !~ '^[1-9][0-9]{0,8}$'
        )
    )
  ) then
    ${fail("SLA_TARGETS_INVALID", "targets are minutes per priority: firstResponseMinutes, nextResponseMinutes and resolutionMinutes", "22023")}
  end if;
  `
      : ""
  }${
    policyHas("priorityMatrix")
      ? `if upsert_sla_policy.attrs ? 'priorityMatrix' and upsert_sla_policy.attrs -> 'priorityMatrix' <> 'null'::jsonb and (
    jsonb_typeof(upsert_sla_policy.attrs -> 'priorityMatrix') <> 'object'
    or exists (
      select 1 from jsonb_each(upsert_sla_policy.attrs -> 'priorityMatrix') i
      where jsonb_typeof(i.value) <> 'object'
        or exists (
          select 1 from jsonb_each(i.value) u
          where jsonb_typeof(u.value) <> 'string' or length(u.value #>> '{}') not between 1 and 64
        )
    )
  ) then
    ${fail("SLA_MATRIX_INVALID", "priorityMatrix maps each impact to an object that maps each urgency to a priority name", "22023")}
  end if;
  `
      : ""
  }${
    policyHas("calendar")
      ? `if nullif(upsert_sla_policy.attrs ->> 'calendarId', '') is not null and not exists (
    select 1 from ${t("calendars")} c where c.${c("id")} = (upsert_sla_policy.attrs ->> 'calendarId')::uuid and c.${c("tenant")} = upsert_sla_policy.tenant
  ) then
    ${fail("SLA_CALENDAR_NOT_FOUND", "calendar not found", "P0002")}
  end if;
  `
      : ""
  }${
    policyHas("escalations")
      ? `if upsert_sla_policy.attrs ? 'escalations' and upsert_sla_policy.attrs -> 'escalations' <> 'null'::jsonb and (
    jsonb_typeof(upsert_sla_policy.attrs -> 'escalations') <> 'array'
    or exists (
      select 1 from jsonb_array_elements(upsert_sla_policy.attrs -> 'escalations') s
      where jsonb_typeof(s) <> 'object'
        or not coalesce(case when s ->> 'atBps' ~ '^[0-9]{1,5}$' then (s ->> 'atBps')::integer between 1 and 50000 end, false)
        or coalesce(s ->> 'action', '') not in ('notify', 'reassign', 'page')
        or (s ->> 'action' = 'reassign' and coalesce(s ->> 'target', '') = '')
    )
  ) then
    ${fail("SLA_ESCALATION_INVALID", "escalations are steps of atBps (1 to 50000 basis points), action (notify, reassign or page) and a target for reassign", "22023")}
  end if;
  `
      : ""
  }`;
}
