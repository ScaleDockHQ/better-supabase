import type { BlockSqlContext } from "../context.ts";

import { fail, raise, SERVICE_CALLER } from "../shared.ts";
import { columnOf } from "./automations-tables.ts";

/** What the timed and preview functions share with the rest of the module. */
export interface TimedRulesSqlHelpers {
  readonly ctx: BlockSqlContext;
  readonly read: string;
  readonly can: (tenant: string, key: string) => string;
  readonly ruleJson: (row: string) => string;
  readonly columnOr: (
    table: string,
    row: string,
    column: string,
    missing: string,
  ) => string;
}

/**
 * `run_timed_rule` and `timed_rules`: the service-role functions a job calls to
 * fire a timed rule and to list them.
 */
export function timedRulesSql(helpers: TimedRulesSqlHelpers): string {
  const { ctx, ruleJson } = helpers;
  const id = ctx.idType;
  const fn = (name: string): string => ctx.fn(name);
  const t = ctx.table("rules");
  const o = ctx.table("occurrences");
  const r = columnOf(ctx, "rules");
  const ro = columnOf(ctx, "occurrences");

  return `-- For a job (service role, which reads the locked tables itself): fires a timed rule for the records in items, an
-- array of { id, subject }. A record fires when its date plus the rule's offset
-- came due after the rule was turned on (and within timing.catchUpMinutes,
-- default one day), its conditions are true now and no row in the occurrences
-- table says it already fired for that due time. Returns the records that
-- fired: { subjectId, occurrence, due, results }.
create or replace function ${fn("run_timed_rule")}(rule uuid, items jsonb, time_zone text default 'UTC', at timestamptz default now())
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_rule ${t};
  v_fields jsonb;
  v_item jsonb;
  v_due timestamptz;
  v_since timestamptz;
  v_result jsonb;
  v_key text;
  v_inserted integer;
  v_fired jsonb := '[]'::jsonb;
begin
  if not (${SERVICE_CALLER}) then
    ${fail("AUTOMATION_FORBIDDEN", "Only the service role runs timed rules")}
  end if;
  select * into v_rule from ${t} x where x.${r("id")} = run_timed_rule.rule;
  if v_rule.${r("id")} is null then
    ${fail("AUTOMATION_NOT_FOUND", "No rule has this id", "P0002")}
  end if;
  if not v_rule.${r("enabled")} or v_rule.${r("timing")} is null then
    return v_fired;
  end if;
  if jsonb_typeof(run_timed_rule.items) is distinct from 'array' then
    ${fail("AUTOMATION_INVALID", "items must be an array of { id, subject }", "22023")}
  end if;
  v_fields := ${fn("rule_field_map")}(v_rule.${r("subjectType")});
  v_since := greatest(
    coalesce(v_rule.${r("activatedAt")}, '-infinity'::timestamptz),
    run_timed_rule.at - make_interval(mins => coalesce((v_rule.${r("timing")} ->> 'catchUpMinutes')::integer, 1440))
  );
  for v_item in select x.value from jsonb_array_elements(run_timed_rule.items) x loop
    v_due := ${fn("rule_due")}(v_rule.${r("timing")}, v_item -> 'subject', v_fields, coalesce(run_timed_rule.time_zone, 'UTC'));
    if v_due is null or v_due > run_timed_rule.at or v_due <= v_since then
      continue;
    end if;
    v_result := ${fn("rule_evaluate")}(v_rule.${r("conditions")}, v_item -> 'subject', v_fields, coalesce(run_timed_rule.time_zone, 'UTC'), run_timed_rule.at);
    if not (v_result ->> 'matched')::boolean then
      continue;
    end if;
    v_key := to_char(v_due at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"');
    insert into ${o} (${ro("tenant")}, ${ro("rule")}, ${ro("subjectId")}, ${ro("occurrence")})
    values (v_rule.${r("tenant")}, v_rule.${r("id")}, v_item ->> 'id', v_key)
    on conflict do nothing;
    get diagnostics v_inserted = row_count;
    if v_inserted = 0 then
      continue;
    end if;
    perform ${fn("record_rule_evaluation")}(v_rule.${r("id")}, v_item ->> 'id', true, v_result -> 'results', 'live');
    v_fired := v_fired || jsonb_build_array(jsonb_build_object('subjectId', v_item ->> 'id', 'occurrence', v_key, 'due', v_due, 'results', v_result -> 'results'));
  end loop;
  return v_fired;
end;
$$;

-- For a job (service role): the enabled timed rules, of one organization or
-- of all of them when tenant is null.
create or replace function ${fn("timed_rules")}(tenant ${id} default null)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
begin
  if not (${SERVICE_CALLER}) then
    ${fail("AUTOMATION_FORBIDDEN", "Only the service role lists timed rules")}
  end if;
  return (
    select coalesce(jsonb_agg(${ruleJson("x")} order by x.${r("tenant")}, x.${r("rank")} collate "C"), '[]'::jsonb)
    from ${t} x
    where x.${r("enabled")} and x.${r("timing")} is not null
      and (timed_rules.tenant is null or x.${r("tenant")} = timed_rules.tenant)
  );
end;
$$;`;
}

/**
 * `preview_rule`: what a rule would do for a list of records, without running
 * anything.
 */
export function previewRuleSql(helpers: TimedRulesSqlHelpers): string {
  const { ctx, read, can, columnOr } = helpers;
  const id = ctx.idType;
  const fn = (name: string): string => ctx.fn(name);
  const t = ctx.table("rules");
  const o = ctx.table("occurrences");
  const r = columnOf(ctx, "rules");
  const ro = columnOf(ctx, "occurrences");

  return `-- Which of the records in items a rule would fire for, without running anything
-- (needs the read permission). rule is { id } for a stored rule or a draft
-- { subjectType, conditions, fromConditions, timing }; items is an array of { id,
-- subject, previous }. Each entry has a status: fires (a run now fires it),
-- scheduled (a timed rule comes due later), expired (it came due before the rule
-- was turned on, or longer ago than the catch-up window, so it never fires),
-- fired (it fired for this due time), no_match (the conditions or the
-- transition are false) and no_date (the record lacks the date). A draft or a
-- disabled rule counts as turned on at "at".
create or replace function ${fn("preview_rule")}(tenant ${id}, rule jsonb, items jsonb, time_zone text default 'UTC', at timestamptz default now())
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_rule ${t};
  v_subject_type text;
  v_conditions jsonb;
  v_from jsonb;
  v_timing jsonb;
  v_since timestamptz;
  v_fields jsonb;
  v_item jsonb;
  v_result jsonb;
  v_transition jsonb;
  v_due timestamptz;
  v_key text;
  v_status text;
  v_out jsonb := '[]'::jsonb;
  v_zone text := coalesce(preview_rule.time_zone, 'UTC');
begin
  if not ${can("preview_rule.tenant", read)} then
    ${fail("AUTOMATION_FORBIDDEN", "You may not read this organization's rules")}
  end if;
  if jsonb_typeof(preview_rule.rule) is distinct from 'object' or jsonb_typeof(preview_rule.items) is distinct from 'array' then
    ${fail("AUTOMATION_INVALID", "rule must be an object and items an array of { id, subject }", "22023")}
  end if;
  if preview_rule.rule ? 'id' then
    select * into v_rule from ${t} x where x.${r("id")} = (preview_rule.rule ->> 'id')::uuid and x.${r("tenant")} = preview_rule.tenant;
    if v_rule.${r("id")} is null then
      ${fail("AUTOMATION_NOT_FOUND", "No rule in this organization has this id", "P0002")}
    end if;
    v_subject_type := v_rule.${r("subjectType")};
    v_conditions := v_rule.${r("conditions")};
    v_from := ${columnOr("rules", "v_rule", "fromConditions", "null::jsonb")};
    v_timing := ${columnOr("rules", "v_rule", "timing", "null::jsonb")};
    v_since := case when v_rule.${r("enabled")} then ${columnOr("rules", "v_rule", "activatedAt", "null::timestamptz")} end;
  else
    v_subject_type := preview_rule.rule ->> 'subjectType';
    v_conditions := coalesce(preview_rule.rule -> 'conditions', '{"id": "root", "type": "group", "combinator": "and", "rules": []}'::jsonb);
    v_from := nullif(preview_rule.rule -> 'fromConditions', 'null'::jsonb);
    v_timing := nullif(preview_rule.rule -> 'timing', 'null'::jsonb);
  end if;
  v_fields := ${fn("rule_field_map")}(v_subject_type);
  if v_fields = '{}'::jsonb then
    ${raise("No rule fields for %; sync them first", "22023", "RULE_SUBJECT_UNKNOWN", "v_subject_type")}
  end if;
  perform ${fn("rule_check")}(v_conditions, v_fields, 1);
  if v_from is not null then
    perform ${fn("rule_check")}(v_from, v_fields, 1);
  end if;
  v_since := greatest(
    coalesce(v_since, preview_rule.at),
    preview_rule.at - make_interval(mins => coalesce((v_timing ->> 'catchUpMinutes')::integer, 1440))
  );
  for v_item in select x.value from jsonb_array_elements(preview_rule.items) x loop
    v_result := ${fn("rule_evaluate")}(v_conditions, v_item -> 'subject', v_fields, v_zone, preview_rule.at);
    v_transition := ${fn("rule_from_evaluate")}(v_from, v_item -> 'previous', v_fields, v_zone, preview_rule.at);
    v_due := null;
    v_key := null;
    if v_timing is null then
      v_status := case when (v_result ->> 'matched')::boolean and (v_transition ->> 'matched')::boolean then 'fires' else 'no_match' end;
    else
      v_due := ${fn("rule_due")}(v_timing, v_item -> 'subject', v_fields, v_zone);
      if v_due is not null then
        v_key := to_char(v_due at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"');
      end if;
      v_status := case
        when v_due is null then 'no_date'
        when not (v_result ->> 'matched')::boolean then 'no_match'
        when v_rule.${r("id")} is not null and exists (
          select 1 from ${o} y
          where y.${ro("rule")} = v_rule.${r("id")} and y.${ro("subjectId")} = v_item ->> 'id' and y.${ro("occurrence")} = v_key
        ) then 'fired'
        when v_due <= v_since then 'expired'
        when v_due > preview_rule.at then 'scheduled'
        else 'fires'
      end;
    end if;
    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'subjectId', v_item ->> 'id',
      'status', v_status,
      'due', v_due,
      'occurrence', v_key,
      'results', (v_result -> 'results') || (v_transition -> 'results')
    ));
  end loop;
  return v_out;
end;
$$;`;
}
